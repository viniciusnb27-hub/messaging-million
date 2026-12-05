-- Exclusão de conta do paciente (regra aprovada pelo dono, app e site, em configurações).
--
-- O pedido é sempre aceito e nunca travado por dívida (Apple, Google, LGPD). Conclusão, envio e
-- cobrança ficam atrás da flag NOVA eva.patient_erasure_auto (nasce desligada, por empresa):
--   * Desligada: o pedido só é registrado, como antes. Nada é anonimizado, cobrado ou enviado, a
--     conta segue ativa, o aviso mostra o valor quando há débito e a equipe recebe a pendência
--     em eva_data_quality_issues. A conclusão é irreversível e a anonimização é parcial
--     (conversas de WhatsApp, LSX e Asaas não são tocadas).
--   * Ligada, sem débito e sem plano vivo: conclui na hora. Encerra as sessões do app (mesmo
--     efeito do revoke_user) e do portal, apaga o push, anonimiza o que a Política permite e fecha
--     o pedido por resolve_privacy_request_for_service.
--   * Ligada, com débito: aceita, devolve o valor e mantém a conta e os dados da dívida. O plano
--     vivo entra no cancelamento que já existe (private.eva_finance_contract_cancel_apply, fila
--     do Asaas) e cada parcela em aberto ganha o passo ERASURE_NOTICE na régua de cobrança, que
--     continua atrás de eva.billing_dunning, do horário, do opt-out e do portão de WhatsApp.
--     Nada aqui chama provedor.
--
-- Fica guardado: prontuário e registros de atendimento (20 anos, Lei 13.787/2018; nenhuma tabela
-- clínica é tocada), nome e documento do cliente financeiro (prazo fiscal), trilha de auditoria.
-- Uma falha ao calcular, cobrar ou anonimizar nunca recusa o pedido: a parte que falhou volta
-- atrás e o pedido fica aberto para a equipe.
--
-- public.eva_patient_erasure_tick (service_role) reavalia os pedidos abertos; o paciente que
-- repete o pedido depois de pagar tem o mesmo efeito. O tick ainda não tem agendador.
--
-- SECURITY DEFINER (justificativa): as funções leem e gravam o schema private (sessões, aparelhos,
-- contratos, régua) e auth, que nenhum papel da API alcança. search_path vazio. A RPC do paciente
-- age só para auth.uid() com a prova do aparelho (private.eva_patient_privacy_actor) e tem GRANT
-- só para authenticated; o tick confere auth.role() e tem GRANT só para service_role; os helpers
-- private não têm EXECUTE para nenhum papel da API.
-- Migration só aditiva: funções novas, duas checagens ampliadas e a RPC de 20261106110000 trocada
-- com a mesma assinatura e os mesmos GRANTs.
begin;

-- ── 1. Flag e régua ───────────────────────────────────────────────────────────────────────
-- dono: Ederson (Diretoria) liga e desliga eva.patient_erasure_auto por empresa, com o financeiro.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.patient_erasure_auto', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

alter table private.eva_billing_dunning_messages
  drop constraint if exists eva_billing_dunning_messages_step_check,
  add constraint eva_billing_dunning_messages_step_check
    check (step in ('D_MINUS_3','D0','D_PLUS_1','D_PLUS_3','PRE_SUSPENSION','D_PLUS_7','D_PLUS_25',
      'ERASURE_NOTICE'));
alter table private.eva_billing_message_templates
  drop constraint if exists eva_billing_message_templates_template_key_check,
  add constraint eva_billing_message_templates_template_key_check
    check (template_key in ('dunning.D_MINUS_3','dunning.D0','dunning.D_PLUS_1','dunning.D_PLUS_3',
      'dunning.PRE_SUSPENSION','dunning.D_PLUS_7','dunning.D_PLUS_25','dunning.ERASURE_NOTICE',
      'retention.offer'));
insert into private.eva_billing_message_templates(empresa_id, template_key, body) values
  (null, 'dunning.ERASURE_NOTICE', 'Oi, {{nome}}. Recebemos seu pedido de exclusão da conta MobiMedical. Ficou em aberto {{valor}} (vencimento {{vencimento}}). Para pagar: {{link}}. Seu pedido segue valendo.')
on conflict (empresa_id, template_key) do nothing;

-- O aviso da exclusão precisa sair mesmo com o contrato já cancelado: a régua pula contrato
-- inativo e cliente CANCELADO. Só este passo muda; opt-out, horário e chip continuam valendo.
do $patch$
declare
  v_oid oid := 'public.eva_billing_dunning_claim(uuid,integer,timestamp with time zone)'::regprocedure;
  v_acl aclitem[];
  v_def text;
  v_contract text := $m$or m.contract_status <> 'active' or m.cancelled_at is not null$m$;
  v_status text := $m$if private.eva_billing_client_status_excluded(p_empresa_id, v_lead) then$m$;
begin
  select p.proacl into v_acl from pg_catalog.pg_proc p where p.oid = v_oid;
  v_def := pg_catalog.pg_get_functiondef(v_oid);
  if (length(v_def) - length(replace(v_def, v_contract, ''))) / length(v_contract) <> 1
     or (length(v_def) - length(replace(v_def, v_status, ''))) / length(v_status) <> 1 then
    raise exception 'billing_dunning_claim_definition_mismatch';
  end if;
  v_def := replace(v_def, v_contract,
    $n$or (m.step <> 'ERASURE_NOTICE' and (m.contract_status <> 'active' or m.cancelled_at is not null))$n$);
  v_def := replace(v_def, v_status,
    $n$if m.step <> 'ERASURE_NOTICE' and private.eva_billing_client_status_excluded(p_empresa_id, v_lead) then$n$);
  execute v_def;
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = v_oid and p.proacl is not distinct from v_acl) then
    raise exception 'billing_dunning_claim_identity_changed';
  end if;
end;
$patch$;

-- ── 2. Quanto o paciente deve ─────────────────────────────────────────────────────────────
-- Contratos da pessoa: pelo vínculo com o cliente e pelo CPF do cliente financeiro.
create function private.eva_patient_erasure_contracts(p_user uuid)
returns setof public.eva_finance_contracts language sql stable security definer set search_path='' as $$
  select c.*
    from public.eva_finance_contracts c
    join public.eva_finance_customers cu on cu.id = c.customer_id
   where exists (select 1 from public.eva_client_auth_links l
                  where l.user_id = p_user and l.empresa_id = c.empresa_id
                    and l.status in ('ACTIVE', 'SUSPENDED')
                    and l.client_id in (c.source_lead_id, cu.source_lead_id))
      or (cu.person_kind = 'person' and exists (
            select 1 from public.eva_identity_profiles i
             where i.user_id = p_user and nullif(i.cpf_digits, '') is not null
               and i.cpf_digits = pg_catalog.regexp_replace(coalesce(cu.document, ''), '[^0-9]', '', 'g')));
$$;
revoke all on function private.eva_patient_erasure_contracts(uuid) from public, anon, authenticated, service_role;

-- Único lugar da regra de "débito em aberto". Conta como débito: parcela vencida ou que vence
-- hoje, multa de cancelamento, fatura pós-paga e a multa de fidelidade que o cancelamento do plano
-- vivo vai gerar. Mensalidade futura não é débito, mas o plano vivo impede concluir: anonimizar
-- com a assinatura de pé deixaria o Asaas cobrando uma conta que não existe mais.
create function private.eva_patient_erasure_assess(p_user uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := public.eva_today(pg_catalog.now());
  v_open bigint;
  v_fine bigint;
  v_live jsonb;
  v_installments jsonb;
begin
  select coalesce(sum(o.remaining_cents), 0),
         coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'contractId', o.contract_id, 'empresaId', o.empresa_id))
           filter (where o.status in ('pending', 'overdue')), '[]'::jsonb)
    into v_open, v_installments
    from (
      select i.id, i.contract_id, i.empresa_id, i.status,
             greatest(i.amount_cents - coalesce((
               select sum(pay.amount_cents) from public.eva_finance_payments pay
                where pay.installment_id = i.id and pay.status = 'confirmed'), 0), 0) as remaining_cents
        from public.eva_finance_installments i
        join private.eva_patient_erasure_contracts(p_user) c on c.id = i.contract_id
       where i.status in ('pending', 'overdue', 'partial')
         and (i.status <> 'pending' or i.due_date <= v_today
              or i.legacy_source in ('eva_contract_fine', 'eva_postpaid_invoice'))
         -- Ciclo gerado depois do cancelamento não é cobrável (o portal nem mostra o PIX).
         and (c.cancelled_at is null
              or i.legacy_source in ('eva_contract_fine', 'eva_postpaid_invoice')
              or i.due_date <= (c.cancelled_at at time zone 'America/Sao_Paulo')::date)
         and not coalesce(private.eva_patient_plan_annual_covers(i.contract_id, i.due_date), false)
    ) o;

  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'empresaId', c.empresa_id)), '[]'::jsonb),
         coalesce(sum((private.eva_finance_contract_fidelity_quote(c.id, pg_catalog.now())->>'fineCents')::bigint), 0)
    into v_live, v_fine
    from private.eva_patient_erasure_contracts(p_user) c
   where c.cancelled_at is null
     and (c.status in ('active', 'suspended')
          or (c.status = 'draft' and exists (
            select 1 from private.eva_patient_plan_subscriptions s
             where s.contract_id = c.id and s.status <> 'CANCELLED')));

  return jsonb_build_object('debtCents', v_open + v_fine, 'projectedFineCents', v_fine,
    'liveContracts', v_live, 'openInstallments', v_installments);
end; $$;
revoke all on function private.eva_patient_erasure_assess(uuid) from public, anon, authenticated, service_role;

-- ── 3. Cobrança e cancelamento (só com a flag) ────────────────────────────────────────────
create function private.eva_patient_erasure_start_billing(p_user uuid)
returns void language plpgsql security definer set search_path='' as $$
declare
  v_assess jsonb := private.eva_patient_erasure_assess(p_user);
  r record;
begin
  for r in select x.id, x."empresaId" as empresa_id
             from jsonb_to_recordset(v_assess->'liveContracts') as x(id uuid, "empresaId" uuid) loop
    if private.eva_chips_flag(r.empresa_id, 'eva.patient_erasure_auto') then
      perform private.eva_finance_contract_cancel_apply(r.id, p_user, 'PATIENT_PORTAL',
        private.eva_finance_contract_fidelity_quote(r.id, pg_catalog.now()), true, false, true,
        'Exclusão de conta pedida pelo paciente', null, null, null);
    end if;
  end loop;
  -- De novo: o cancelamento pode ter criado a parcela da multa.
  v_assess := private.eva_patient_erasure_assess(p_user);
  insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for)
  select x."empresaId", x.id, x."contractId", 'ERASURE_NOTICE', public.eva_today(pg_catalog.now())
    from jsonb_to_recordset(v_assess->'openInstallments') as x(id uuid, "contractId" uuid, "empresaId" uuid)
   where private.eva_chips_flag(x."empresaId", 'eva.patient_erasure_auto')
  on conflict (installment_id, step) do nothing;
end; $$;
revoke all on function private.eva_patient_erasure_start_billing(uuid) from public, anon, authenticated, service_role;

-- ── 4. Conclusão ──────────────────────────────────────────────────────────────────────────
-- A linha de auth.users e de profiles fica (muitas chaves estrangeiras com restrict e o pedido
-- aponta para ela), sem nenhum dado pessoal. Sem tabela clínica: o prontuário segue pelo id do lead.
create function private.eva_patient_erasure_apply(p_user uuid, p_request_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare
  v_hashes text[];
  v_phone text;
  v_cpf text;
  r record;
begin
  -- Mesmo efeito de revoke_user em eva_patient_mobile_session_command, que só aceita service_role.
  -- Fica aqui para morrer na mesma transação da conta: o pote guarda CPF e PIN selados.
  with u as (
    update private.eva_patient_mobile_sessions s set
      jar = 'revoked', revoked_at = pg_catalog.now(), revoked_reason = 'account_deleted',
      updated_at = pg_catalog.now()
    where s.user_id = p_user and s.revoked_at is null
    returning s.device_hash)
  select array_agg(distinct u.device_hash) into v_hashes from u;
  perform private.eva_patient_mobile_unlink_push(v_hashes);
  delete from private.eva_patient_push_devices d where d.user_id = p_user;

  update private.eva_patient_auth_devices d set
    revoked_at = coalesce(d.revoked_at, pg_catalog.now()), ciphertext = null, pin_hash = null,
    unlocked_until = pg_catalog.now(), version = d.version + 1, refresh_lease = null,
    refresh_lease_until = null
  where d.user_id = p_user;
  update private.eva_patient_auth_challenges c set
    status = 'FAILED', verify_lease = null, verify_lease_until = null
  where c.user_id = p_user and c.status not in ('FAILED', 'CONSUMED');

  select nullif(i.cpf_digits, ''), i.phone into v_cpf, v_phone
    from public.eva_identity_profiles i where i.user_id = p_user;

  for r in select l.empresa_id, l.client_id, ld.contact_number
             from public.eva_client_auth_links l
             left join public.crm_leads ld on ld.id = l.client_id and ld.empresa_id = l.empresa_id
            where l.user_id = p_user loop
    -- Nada de oferta depois da exclusão. Só o hash do telefone fica, para o opt-out valer.
    insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source, destination_hash)
    values (r.empresa_id, r.client_id, 'all', 'Exclusão de conta pedida pelo titular', 'patient_account_erasure',
      pg_catalog.encode(extensions.digest(
        coalesce(private.eva_billing_canonical_phone(coalesce(r.contact_number, v_phone)), r.client_id::text), 'sha256'), 'hex'))
    on conflict do nothing;
    delete from public.crm_lead_identities ident
     where ident.lead_id = r.client_id and ident.kind in ('phone', 'email');
    update public.crm_leads ld set
      contact_name = 'Paciente excluído', contact_number = null, primary_email = null
    where ld.id = r.client_id and ld.empresa_id = r.empresa_id;
    -- Data de nascimento e sexo ficam: identificam o prontuário.
    update public.eva_customer_profiles p set address = null, nationality = null
     where p.lead_id = r.client_id;
    -- Nome e documento ficam pelo prazo fiscal; contato não é dado fiscal.
    update public.eva_finance_customers cu set email = null, phone = null
     where cu.person_kind = 'person' and cu.empresa_id = r.empresa_id
       and (cu.source_lead_id = r.client_id
            or (v_cpf is not null and pg_catalog.regexp_replace(coalesce(cu.document, ''), '[^0-9]', '', 'g') = v_cpf));
  end loop;
  update public.eva_client_auth_links l set status = 'REVOKED', updated_at = pg_catalog.now()
   where l.user_id = p_user;

  update public.eva_identity_profiles i set
    display_name = null, email = 'excluido+' || p_user::text || '@anon.invalid', phone = null,
    cpf_digits = null, cnpj_digits = null, login_name = null, status = 'suspended'
  where i.user_id = p_user;
  update public.profiles p set active = false, name = null, email = null, avatar_url = null
   where p.id = p_user;

  delete from auth.sessions s where s.user_id = p_user;
  delete from auth.identities ai where ai.user_id = p_user;
  update auth.users u set
    email = null, phone = null, email_confirmed_at = null, phone_confirmed_at = null,
    encrypted_password = '', raw_user_meta_data = '{}'::jsonb,
    banned_until = pg_catalog.now() + interval '100 years', deleted_at = pg_catalog.now(),
    updated_at = pg_catalog.now()
  where u.id = p_user;

  perform public.resolve_privacy_request_for_service(p_request_id, 'completed',
    jsonb_build_object('stage', 'completed', 'retained', jsonb_build_array('medical_record', 'fiscal')));
  update public.eva_data_quality_issues q set status = 'RESOLVED', resolved_at = pg_catalog.now()
   where q.entity_type = 'privacy.request' and q.entity_id = p_request_id
     and q.issue_code = 'patient_erasure_pending' and q.status = 'OPEN';
end; $$;
revoke all on function private.eva_patient_erasure_apply(uuid, uuid) from public, anon, authenticated, service_role;

-- ── 5. Avanço do pedido ───────────────────────────────────────────────────────────────────
-- Devolve {state, debt, chargeDelivery}. Cada etapa é uma subtransação: uma falha não recusa o
-- pedido, só o deixa aberto.
create function private.eva_patient_erasure_advance(p_user uuid, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_assess jsonb;
  v_debt bigint;
  v_live integer;
  v_error text;
  v_empresa uuid;
  v_auto boolean;
  v_delivery text := 'NOT_SENT';
  v_state text := 'PENDING_REVIEW';
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-erasure:' || p_user::text, 0));
  select a.empresa_id into v_empresa from private.eva_patient_auth_accounts a where a.user_id = p_user;
  v_auto := private.eva_chips_flag(v_empresa, 'eva.patient_erasure_auto');

  begin
    v_assess := private.eva_patient_erasure_assess(p_user);
    v_debt := (v_assess->>'debtCents')::bigint;
    v_live := jsonb_array_length(v_assess->'liveContracts');
  exception when others then
    v_assess := null;
    v_error := 'assess_' || sqlstate;
  end;

  if v_assess is not null and (v_debt > 0 or v_live > 0) then
    begin
      perform private.eva_patient_erasure_start_billing(p_user);
      v_assess := private.eva_patient_erasure_assess(p_user);
      v_debt := (v_assess->>'debtCents')::bigint;
      v_live := jsonb_array_length(v_assess->'liveContracts');
    exception when others then
      -- Volta atrás e mantém o último valor calculado.
      v_error := 'billing_' || sqlstate;
    end;
  end if;

  if v_auto and v_assess is not null and v_debt = 0 and v_live = 0 then
    if exists (select 1 from private.privacy_legal_holds h where h.user_id = p_user and h.released_at is null) then
      perform public.resolve_privacy_request_for_service(p_request_id, 'blocked_legal_hold',
        jsonb_build_object('stage', 'legal_hold'));
    else
      begin
        perform private.eva_patient_erasure_apply(p_user, p_request_id);
        return jsonb_build_object('state', 'COMPLETED', 'debt', null, 'chargeDelivery', null);
      exception when others then
        v_error := 'apply_' || sqlstate;
      end;
    end if;
  end if;

  if v_assess is not null and v_debt > 0 then
    v_state := 'PENDING_DEBT';
    if exists (
      select 1 from private.eva_billing_dunning_messages m
        join jsonb_to_recordset(v_assess->'openInstallments') as x(id uuid) on x.id = m.installment_id
       where m.step = 'ERASURE_NOTICE' and m.status in ('PLANNED', 'CLAIMED', 'SENT')) then
      v_delivery := 'WHATSAPP_QUEUED';
    end if;
  end if;

  update public.privacy_requests r set
    status_detail = r.status_detail || jsonb_strip_nulls(jsonb_build_object(
      'stage', lower(v_state), 'debtCents', v_debt, 'liveContracts', v_live, 'error', v_error)),
    last_status_at = pg_catalog.now()
  where r.id = p_request_id;
  if v_empresa is not null then
    insert into public.eva_data_quality_issues(empresa_id, entity_type, entity_id, issue_code, severity, evidence)
    values (v_empresa, 'privacy.request', p_request_id, 'patient_erasure_pending',
      case when v_error is null then 'WARNING' else 'ERROR' end,
      jsonb_strip_nulls(jsonb_build_object('debtCents', v_debt, 'liveContracts', v_live, 'error', v_error)))
    on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing;
  end if;

  return jsonb_build_object('state', v_state,
    'debt', case when v_state = 'PENDING_DEBT' then jsonb_build_object('amountCents', v_debt,
      'projectedFineCents', (v_assess->>'projectedFineCents')::bigint) end,
    'chargeDelivery', case when v_state = 'PENDING_DEBT' then v_delivery end);
end; $$;
revoke all on function private.eva_patient_erasure_advance(uuid, uuid) from public, anon, authenticated, service_role;

-- O texto diz só o que aconteceu: sem a flag, nada foi enviado e nada promete envio.
create function private.eva_patient_erasure_notice(p_resolution jsonb)
returns text language plpgsql immutable set search_path='' as $$
declare
  v_keep constant text := 'O prontuário e os registros de atendimento ficam guardados por 20 anos, como a '
    || 'lei exige para dados de saúde.';
  v_amount bigint := (p_resolution#>>'{debt,amountCents}')::bigint;
  v_fine bigint := (p_resolution#>>'{debt,projectedFineCents}')::bigint;
  v_money constant text := 'FM999,999,990.00';
begin
  if p_resolution->>'state' = 'COMPLETED' then
    return 'Sua conta foi excluída e o acesso foi encerrado. ' || v_keep
      || ' Os registros financeiros e fiscais ficam guardados pelo prazo legal. Os demais dados '
      || 'pessoais foram anonimizados.';
  end if;
  if p_resolution->>'state' = 'PENDING_DEBT' then
    return 'Recebemos seu pedido de exclusão da conta. Há R$ '
      || pg_catalog.translate(pg_catalog.to_char(v_amount / 100.0, v_money), ',.', '.,') || ' em aberto'
      || case when v_fine > 0 then ', incluindo R$ '
           || pg_catalog.translate(pg_catalog.to_char(v_fine / 100.0, v_money), ',.', '.,')
           || ' de multa de cancelamento do plano' else '' end
      || '. O valor não impede o pedido. '
      || case when p_resolution->>'chargeDelivery' = 'WHATSAPP_QUEUED'
           then 'Vamos enviar a cobrança para o seu WhatsApp. '
           else 'Nossa equipe vai falar com você sobre o pagamento. ' end
      || 'Os dados da dívida ficam guardados pelo tempo necessário para a cobrança. ' || v_keep
      || ' Os demais dados pessoais serão anonimizados quando o pedido for concluído. Sua conta segue '
      || 'ativa até lá.';
  end if;
  return 'Recebemos seu pedido de exclusão da conta. ' || v_keep || ' Os demais dados pessoais serão '
    || 'anonimizados ou apagados quando o pedido for tratado, no prazo da Política de Privacidade. '
    || 'Sua conta segue ativa até lá. Você pode ser contatado para confirmar sua identidade.';
end; $$;
revoke all on function private.eva_patient_erasure_notice(jsonb) from public, anon, authenticated, service_role;

-- ── 6. RPC do paciente (mesma assinatura e mesmos GRANTs) ─────────────────────────────────
-- status continua RECEIVED | ALREADY_OPEN para o app v1; o resultado novo vai em resolution.
create or replace function public.eva_patient_account_delete_request(p_reason text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := private.eva_patient_privacy_actor();
  v_existing public.privacy_requests;
  v_row public.privacy_requests;
  v_reason text := nullif(left(btrim(coalesce(p_reason, '')), 500), '');
  v_resolution jsonb;
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-erasure:' || v_user::text, 0));
  select * into v_existing from public.privacy_requests r
    where r.user_id = v_user and r.request_type = 'erasure'
      and r.idempotency_key = 'patient-account-delete'
      and r.status in ('requested', 'processing', 'blocked_legal_hold')
    order by r.requested_at desc limit 1;
  if v_existing.id is not null then
    v_row := v_existing;
  else
    v_row := public.submit_privacy_request(
      'erasure',
      jsonb_strip_nulls(jsonb_build_object('source', 'patient_account', 'reason', v_reason)),
      'patient-account-delete');
  end if;
  v_resolution := private.eva_patient_erasure_advance(v_user, v_row.id);
  return jsonb_build_object(
    'requestId', v_row.id,
    'status', case when v_existing.id is not null then 'ALREADY_OPEN' else 'RECEIVED' end,
    'retentionNotice', private.eva_patient_erasure_notice(v_resolution),
    'resolution', v_resolution);
end; $$;
revoke all on function public.eva_patient_account_delete_request(text) from public, anon, service_role;
grant execute on function public.eva_patient_account_delete_request(text) to authenticated;

-- ── 7. Reavaliação dos pedidos abertos ────────────────────────────────────────────────────
create function public.eva_patient_erasure_tick(p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  r record;
  v_seen integer := 0;
  v_completed integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 200 then
    raise exception 'patient_erasure_invalid_input' using errcode = '22023';
  end if;
  for r in select q.id, q.user_id from public.privacy_requests q
            where q.request_type = 'erasure' and q.idempotency_key = 'patient-account-delete'
              and q.status = 'requested'
            order by q.last_status_at limit p_limit for update skip locked loop
    v_seen := v_seen + 1;
    if private.eva_patient_erasure_advance(r.user_id, r.id)->>'state' = 'COMPLETED' then
      v_completed := v_completed + 1;
    end if;
  end loop;
  return jsonb_build_object('seen', v_seen, 'completed', v_completed, 'externalEffects', false);
end; $$;
revoke all on function public.eva_patient_erasure_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_patient_erasure_tick(integer) to service_role;

notify pgrst, 'reload schema';
commit;
