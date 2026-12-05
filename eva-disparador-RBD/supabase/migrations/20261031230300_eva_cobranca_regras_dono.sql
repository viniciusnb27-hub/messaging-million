-- Trem 47, frente F1 (29/10, dono): regras de cobrança do manual (docs/empresa/financeiro.md §4)
-- sobre o que já existe, numa régua só. Tudo atrás da flag NOVA eva.cobranca_regras_dono (nasce
-- desligada, por empresa). Desligada, nada muda: o cancelamento automático da S7
-- (20261031210000, já em produção) segue 3/15/30 sem multa, a régua de cobrança
-- (eva.billing_dunning, 20261025150000) segue D-3/D0/D+1/D+3/aviso de suspensão, a carência do
-- status segue 10 dias e o seletor da caixa do Asaas devolve exatamente o mesmo recibo.
--
-- Com a flag ligada na empresa:
--   * Antes do 1º pagamento (C1): 30 dias sem pagar = "não contratou". Cancela a assinatura EVA e,
--     com eva.diretoria_cancel_asaas ligada, a do Asaas pela fila existente; contrato com
--     cancellation_reason NOT_CONTRACTED; sem multa; o lead ganha loss_reason_code NAO_CONTRATOU e
--     o status do cliente NÃO vira CANCELADO (não é cancelamento de cliente): o funil leva para
--     Perdido. Sem a assinatura do Asaas mapeada (caso S1), continua REVIEW, como na S7.
--   * Mensalidade (C3): no 3º dia de atraso, SUSPENSO (status do cliente sem PA: a carência passa a
--     ser prazo de suspensão - 1 = 2 dias, salvo carência gravada pela Diretoria); pagou, libera na
--     hora: o seletor do worker do Asaas (a cada ~60 s) encerra a suspensão logo depois da baixa e
--     devolve o direito de PA que a suspensão cortou; no 30º dia, CANCELADO com a multa de
--     fidelidade da regra que já existe (private.eva_finance_contract_fidelity_quote: 30% da
--     mensalidade × meses restantes), parcela da multa com vencimento em 5 dias úteis, igual ao
--     cancelamento da Diretoria. Cancelar no Asaas continua exigindo eva.diretoria_cancel_asaas.
--   * Prazos contados "no dia N de atraso" (N inclusive). Padrão 30/3/30; a Diretoria pode gravar
--     outros pela RPC da S7 (eva_billing_nonpayment_rules_set).
--   * Reativação (C4): eva_billing_reactivation_quote (só leitura) dá o vencimento escolhido
--     (padrão 30 dias depois do pagamento) e a 1ª cobrança proporcional por dia (mensalidade ×
--     dias / 30). A nova assinatura no Asaas fica para a próxima fase (docs/eva-financeiro-unico.md).
--   * Régua única (G7): aviso 3 dias antes do vencimento (com o PIX) e lembretes nos dias 1, 7 e 25
--     de atraso, só para contrato ativo. Sem desconto, sem D0/D+3/aviso de suspensão. O envio segue
--     pelo caminho que já existe (outbox e portão de WhatsApp do messageDelivery, faixa
--     transacional da frente F7). Antes do 1º pagamento quem fala é o Flow (receitas da F5).
--
-- A liberação da suspensão paga "na hora" é chamada pelo seletor da caixa do Asaas, ligado em
-- 20261031230400 (o seletor fica numa migration só).
--
-- SECURITY DEFINER (justificativa): as funções leem e gravam o schema private (contratos,
-- cancelamentos, assinaturas, ações, régua, caixa Asaas), que nenhum papel da API alcança;
-- search_path vazio. A RPC nova de reativação é só da Diretoria (private.eva_patient_principal_assert),
-- com EXECUTE só para authenticated; as funções private não têm EXECUTE para nenhum papel da API.
-- Migration só aditiva/compensatória: create or replace das funções da S7 e da régua (mesma
-- assinatura), duas checagens ampliadas, uma linha trocada no status do cliente, tabela nova.
begin;

-- ── 0. Flag ──────────────────────────────────────────────────────────────────────────────
-- dono: a Diretoria liga eva.cobranca_regras_dono por empresa, junto com o financeiro, depois de
-- rodar eva_billing_nonpayment_preview e conferir a lista.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.cobranca_regras_dono', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- ── 1. Vocabulário e checagens ampliadas ─────────────────────────────────────────────────
-- Cancelamento automático com multa de fidelidade (mensalidade, regra do dono): a multa entra.
alter table private.eva_finance_contract_cancellations
  drop constraint if exists eva_finance_contract_cancellations_nonpayment_shape,
  add constraint eva_finance_contract_cancellations_nonpayment_shape
    check (channel <> 'SISTEMA_INADIMPLENCIA'
      or (fine_reason = 'NONPAYMENT' and not fee_waived and cancel_reason is not null));

-- Régua: dois passos novos (dias 7 e 25) e seus textos.
-- Remove as checagens antigas de passo/modelo pelo catálogo (o nome pode divergir em produção);
-- as novas são um superconjunto. Sem a checagem antiga, segue (if exists).
do $$
declare v_name text;
begin
  for v_name in select c.conname from pg_catalog.pg_constraint c
   where c.conrelid = 'private.eva_billing_dunning_messages'::regclass and c.contype = 'c'
     and pg_catalog.pg_get_constraintdef(c.oid) like '%PRE_SUSPENSION%' loop
    execute pg_catalog.format('alter table private.eva_billing_dunning_messages drop constraint if exists %I', v_name);
  end loop;
  for v_name in select c.conname from pg_catalog.pg_constraint c
   where c.conrelid = 'private.eva_billing_message_templates'::regclass and c.contype = 'c'
     and pg_catalog.pg_get_constraintdef(c.oid) like '%dunning.PRE_SUSPENSION%' loop
    execute pg_catalog.format('alter table private.eva_billing_message_templates drop constraint if exists %I', v_name);
  end loop;
end $$;
alter table private.eva_billing_dunning_messages
  add constraint eva_billing_dunning_messages_step_check
    check (step in ('D_MINUS_3','D0','D_PLUS_1','D_PLUS_3','PRE_SUSPENSION','D_PLUS_7','D_PLUS_25'));
alter table private.eva_billing_message_templates
  add constraint eva_billing_message_templates_template_key_check
    check (template_key in ('dunning.D_MINUS_3','dunning.D0','dunning.D_PLUS_1','dunning.D_PLUS_3',
      'dunning.PRE_SUSPENSION','dunning.D_PLUS_7','dunning.D_PLUS_25','retention.offer'));
insert into private.eva_billing_message_templates(empresa_id, template_key, body) values
  (null, 'dunning.D_PLUS_7', 'Oi, {{nome}}. Sua mensalidade MobiMedical de {{valor}} (vencida em {{vencimento}}) continua em aberto e o pronto atendimento está suspenso. Pagando pelo PIX, libera na hora: {{link}}.'),
  (null, 'dunning.D_PLUS_25', '{{nome}}, sua mensalidade MobiMedical de {{valor}} está em aberto desde {{vencimento}}. Se não for paga nos próximos dias, o plano será cancelado. Para manter tudo ativo: {{link}}.')
on conflict (empresa_id, template_key) do nothing;

-- ── 2. Prazos: padrão do dono com a flag ligada ──────────────────────────────────────────
create or replace function private.eva_billing_nonpayment_rules(p_empresa uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select (case when private.eva_chips_flag(p_empresa, 'eva.cobranca_regras_dono')
            then jsonb_build_object('ruleSet', 'DONO_20261029', 'inclusive', true)
            else jsonb_build_object('ruleSet', 'S7', 'inclusive', false) end)
    || coalesce(
      (select jsonb_build_object('newPurchaseCancelDays', s.new_purchase_cancel_days, 'suspendDays', s.suspend_days,
         'cancelDays', s.cancel_days, 'configured', true, 'updatedAt', s.updated_at)
         from private.eva_billing_nonpayment_settings s where s.empresa_id = p_empresa),
      case when private.eva_chips_flag(p_empresa, 'eva.cobranca_regras_dono')
        then jsonb_build_object('newPurchaseCancelDays', 30, 'suspendDays', 3, 'cancelDays', 30, 'configured', false)
        else jsonb_build_object('newPurchaseCancelDays', 3, 'suspendDays', 15, 'cancelDays', 30, 'configured', false) end);
$$;
revoke all on function private.eva_billing_nonpayment_rules(uuid) from public, anon, authenticated, service_role;

-- Carência do status (SUSPENSO): com as duas flags ligadas e sem carência gravada, segue o prazo de
-- suspensão (no dia N de atraso = carência N-1). Sem flag: 10, como antes.
create or replace function private.eva_client_status_grace_days(p_empresa uuid)
returns integer language sql stable set search_path='' as $$
  select coalesce(
    (select s.suspension_grace_days from private.eva_client_status_settings s where s.empresa_id = p_empresa),
    case when private.eva_chips_flag(p_empresa, 'eva.cobranca_regras_dono')
           and private.eva_chips_flag(p_empresa, 'eva.cobranca_cancelamento_automatico')
      then greatest(((private.eva_billing_nonpayment_rules(p_empresa))->>'suspendDays')::integer - 1, 0)
      else 10 end);
$$;
revoke all on function private.eva_client_status_grace_days(uuid) from public, anon, authenticated, service_role;

-- "Não contratou" não é cancelamento de cliente: o status único não vira CANCELADO (o lead, com
-- loss_reason_code, vai para Perdido pelo funil). Troca exata de uma linha do texto vivo.
do $patch$
declare v_def text; v_old text := $o$elsif st->>'financialStatus'='CANCELADO' and v_contract.id is not null then$o$;
begin
  v_def := pg_catalog.pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure);
  if strpos(v_def, v_old) = 0 or strpos(substr(v_def, strpos(v_def, v_old) + length(v_old)), v_old) > 0 then
    raise exception 'client_status_resolve_definition_mismatch';
  end if;
  execute replace(v_def, v_old, $n$elsif st->>'financialStatus'='CANCELADO' and v_contract.id is not null
    and v_contract.cancellation_reason is distinct from 'NOT_CONTRACTED' then$n$);
end;
$patch$;

-- ── 3. PA cortado na suspensão (para devolver quando pagar) ──────────────────────────────
create table if not exists private.eva_billing_nonpayment_pa_cuts (
  action_id uuid not null references private.eva_billing_nonpayment_actions(id) on delete restrict,
  entitlement_id uuid not null references public.eva_clinic_entitlements(id) on delete restrict,
  previous_valid_until timestamptz,
  cut_at timestamptz not null default now(),
  restored_at timestamptz,
  primary key (action_id, entitlement_id)
);
alter table private.eva_billing_nonpayment_pa_cuts enable row level security;
drop policy if exists eva_billing_nonpayment_pa_cuts_no_direct_access on private.eva_billing_nonpayment_pa_cuts;
create policy eva_billing_nonpayment_pa_cuts_no_direct_access on private.eva_billing_nonpayment_pa_cuts
  for all using (false) with check (false);
revoke all on private.eva_billing_nonpayment_pa_cuts from public, anon, authenticated, service_role;

create function private.eva_billing_nonpayment_cut_pa_recorded(p_contract uuid, p_action uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
  insert into private.eva_billing_nonpayment_pa_cuts(action_id, entitlement_id, previous_valid_until)
  select p_action, ent.id, ent.valid_until
    from public.eva_clinic_entitlements ent
    join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id = ent.id
    join public.eva_finance_payments pay on pay.id = receipt.payment_id and pay.status = 'confirmed'
    join public.eva_finance_installments n on n.id = pay.installment_id and n.contract_id = p_contract
   where ent.entitlement_type = 'PA' and ent.status = 'ACTIVE'
  on conflict do nothing;
  return private.eva_billing_nonpayment_cut_pa(p_contract);
end; $$;
revoke all on function private.eva_billing_nonpayment_cut_pa_recorded(uuid, uuid) from public, anon, authenticated, service_role;

-- Encerra a suspensão de quem já pagou: nenhuma parcela em aberto vencida há suspendDays (ou mais).
-- Devolve o PA cortado ainda dentro da validade. Chamado pela rodada e pelo seletor do worker.
create function private.eva_billing_nonpayment_lift_paid(p_empresa uuid, p_today date)
returns integer language plpgsql security definer set search_path='' as $$
declare r record; v_suspend integer; v_off integer; v_lifted integer := 0; v_restored integer;
begin
  if p_empresa is null or p_today is null then raise exception 'billing_nonpayment_invalid_input' using errcode='22023'; end if;
  v_suspend := ((private.eva_billing_nonpayment_rules(p_empresa))->>'suspendDays')::integer;
  v_off := case when ((private.eva_billing_nonpayment_rules(p_empresa))->>'inclusive')::boolean then 1 else 0 end;
  for r in
    select act.id, act.contract_id, act.installment_id, s.product_id
      from private.eva_billing_nonpayment_actions act
      join public.eva_finance_contracts c on c.id = act.contract_id and c.empresa_id = p_empresa
      join private.eva_patient_plan_subscriptions s on s.contract_id = c.id and s.empresa_id = p_empresa
     where act.empresa_id = p_empresa and act.kind = 'SUSPEND' and act.status = 'DONE'
       and c.cancelled_at is null
       -- Só PAGOU libera: a parcela da suspensão está paga com pagamento confirmado (não apagada).
       and exists (select 1 from public.eva_finance_installments paid
                    join public.eva_finance_payments pay on pay.installment_id = paid.id and pay.status = 'confirmed'
                   where paid.id = act.installment_id and paid.empresa_id = p_empresa and paid.status = 'paid')
       and not exists (select 1 from public.eva_finance_installments n
                        where n.contract_id = c.id and n.empresa_id = p_empresa and n.status in ('pending','overdue')
                          and n.legacy_source is distinct from 'eva_patient_plan_upgrade'
                          and n.legacy_source is distinct from 'eva_contract_fine'
                          and n.legacy_source is distinct from 'eva_patient_plan_annual'
                          and n.legacy_source is distinct from 'eva_clinic_paid_consultation'
                          and p_today - n.due_date + v_off > v_suspend)
     for update of act skip locked
  loop
    update private.eva_billing_nonpayment_actions set status = 'LIFTED', lifted_at = now(), updated_at = now()
     where id = r.id and status = 'DONE';
    update public.eva_clinic_entitlements ent
       set status = 'ACTIVE', valid_until = cut.previous_valid_until, updated_at = now()
      from private.eva_billing_nonpayment_pa_cuts cut
     where cut.action_id = r.id and cut.entitlement_id = ent.id and cut.restored_at is null
       and ent.status = 'EXPIRED' and cut.previous_valid_until > now();
    get diagnostics v_restored = row_count;
    update private.eva_billing_nonpayment_pa_cuts set restored_at = now() where action_id = r.id and restored_at is null;
    perform private.eva_billing_nonpayment_event(p_empresa, r.product_id, r.contract_id, 'billing.nonpayment.suspension_lifted',
      jsonb_build_object('installment_id', r.installment_id, 'action_id', r.id, 'pa_restored', v_restored));
    v_lifted := v_lifted + 1;
  end loop;
  return v_lifted;
end; $$;
revoke all on function private.eva_billing_nonpayment_lift_paid(uuid, date) from public, anon, authenticated, service_role;

-- ── 4. Cancelar (S7 + regras do dono) ────────────────────────────────────────────────────
create or replace function private.eva_billing_nonpayment_cancel(p_empresa uuid, p_contract uuid, p_installment uuid,
  p_kind text, p_days integer, p_at timestamptz)
returns private.eva_billing_nonpayment_actions
language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions;
  i private.eva_finance_accepted_sale_checkout_intents; n public.eva_finance_installments;
  a private.eva_billing_nonpayment_actions; x private.eva_finance_contract_cancellations;
  q jsonb; v_signal text; v_pending boolean; v_event uuid; v_before text; v_cut integer;
  v_id uuid := gen_random_uuid();
  v_dono boolean; v_not_contracted boolean; v_fine bigint := 0; v_fine_installment uuid;
begin
  if p_empresa is null or p_contract is null or p_installment is null or p_at is null
     or p_kind not in ('NEW_PURCHASE_CANCEL','CANCEL') then
    raise exception 'billing_nonpayment_invalid_input' using errcode='22023';
  end if;
  v_dono := private.eva_chips_flag(p_empresa, 'eva.cobranca_regras_dono');
  v_not_contracted := v_dono and p_kind = 'NEW_PURCHASE_CANCEL';
  select * into c from public.eva_finance_contracts where id = p_contract and empresa_id = p_empresa for update;
  if c.id is null or c.cancelled_at is not null or c.status not in ('draft','active') then return null; end if;
  select * into s from private.eva_patient_plan_subscriptions where contract_id = c.id and empresa_id = p_empresa for update;
  if s.id is null or s.status = 'CANCELLED' then return null; end if;
  select * into i from private.eva_finance_accepted_sale_checkout_intents where id = s.intent_id and empresa_id = p_empresa;
  select * into n from public.eva_finance_installments where id = p_installment and contract_id = c.id and empresa_id = p_empresa for update;
  if n.id is null then return null; end if;
  v_signal := private.eva_billing_nonpayment_payment_signal(p_empresa, c.id, s.id, n.id);
  if v_signal is not null then return null; end if;
  if p_kind = 'NEW_PURCHASE_CANCEL' and exists (
      select 1 from public.eva_finance_payments p join public.eva_finance_installments n2 on n2.id = p.installment_id
       where n2.contract_id = c.id and p.status = 'confirmed') then
    return null;
  end if;

  -- Sem a assinatura do Asaas mapeada e sem falha definitiva do checkout, o Asaas pode estar
  -- cobrando: não cancela às cegas (caso S1). Uma pessoa decide. Idem com a assinatura conhecida mas
  -- eva.diretoria_cancel_asaas desligada: cancelar só na EVA deixaria o Asaas cobrando.
  if (s.provider_subscription_id is null and not (s.status = 'FAILED' and coalesce(i.status, 'FAILED') = 'FAILED'))
     or (s.provider_subscription_id is not null
         and not coalesce(private.eva_patient_plan_flag(p_empresa, 'eva.diretoria_cancel_asaas'), false)) then
    insert into private.eva_billing_nonpayment_actions(empresa_id, contract_id, installment_id, kind, status, due_date,
      days_overdue, review_reason)
    values (p_empresa, c.id, n.id, p_kind, 'REVIEW', n.due_date, p_days, case when s.provider_subscription_id is null then 'provider_subscription_unknown' else 'asaas_cancel_disabled' end)
    on conflict (contract_id, installment_id, kind) do nothing
    returning * into a;
    if a.id is not null then
      v_event := private.eva_billing_nonpayment_event(p_empresa, s.product_id, c.id, 'billing.nonpayment.review',
        jsonb_build_object('kind', p_kind, 'installment_id', n.id, 'due_date', n.due_date, 'days_overdue', p_days,
          'reason', case when s.provider_subscription_id is null then 'provider_subscription_unknown' else 'asaas_cancel_disabled' end, 'subscription_status', s.status, 'intent_status', i.status));
      update private.eva_billing_nonpayment_actions set event_id = v_event where id = a.id returning * into a;
      insert into public.eva_data_quality_issues(empresa_id, product_id, entity_type, entity_id, issue_code, severity, evidence)
      values (p_empresa, s.product_id, 'finance.contract', c.id, 'cobranca_cancelamento_revisar', 'WARNING',
        jsonb_build_object('contractId', c.id, 'installmentId', n.id, 'kind', p_kind, 'daysOverdue', p_days,
          'reason', case when s.provider_subscription_id is null then 'provider_subscription_unknown' else 'asaas_cancel_disabled' end, 'subscriptionStatus', s.status, 'intentStatus', i.status))
      on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing;
      -- Cobrança travada (evento para a F14): o Asaas pode seguir cobrando sem a EVA agir.
      perform private.eva_cobranca_travada(p_empresa, s.product_id, 'finance.contract', c.id, 'cancelamento_revisar',
        jsonb_build_object('kind', p_kind, 'reason', case when s.provider_subscription_id is null
          then 'provider_subscription_unknown' else 'asaas_cancel_disabled' end));
    end if;
    return a;
  end if;

  insert into private.eva_billing_nonpayment_actions(empresa_id, contract_id, installment_id, kind, status, due_date, days_overdue)
  values (p_empresa, c.id, n.id, p_kind, 'DONE', n.due_date, p_days)
  on conflict (contract_id, installment_id, kind) do nothing
  returning * into a;
  if a.id is null then return null; end if;

  if c.source_lead_id is not null then
    v_before := public.eva_client_status_resolve(p_empresa, c.source_lead_id)->>'status';
  end if;
  q := private.eva_finance_contract_fidelity_quote(c.id, p_at);
  v_pending := s.provider_subscription_id is not null;
  -- Regra do dono: a multa de fidelidade vale no cancelamento por falta de pagamento (mensalidade).
  if v_dono and p_kind = 'CANCEL' then
    v_fine := greatest(coalesce((q->>'fineCents')::bigint, 0), 0);
    if v_fine > 0 then
      insert into public.eva_finance_installments(empresa_id, contract_id, installment_number, due_date, amount_cents, status,
        legacy_source, legacy_id)
      values (c.empresa_id, c.id, coalesce((select max(installment_number) from public.eva_finance_installments where contract_id = c.id), 0) + 1,
        private.eva_br_add_business_days((p_at at time zone 'America/Sao_Paulo')::date, 5), v_fine, 'pending',
        'eva_contract_fine', v_id::text)
      returning id into v_fine_installment;
    end if;
  end if;
  insert into private.eva_finance_contract_cancellations(id, empresa_id, contract_id, requested_by_user_id, channel,
    cancelled_at, access_until, as_of_date, billing_mode, fidelity_starts_on, fidelity_ends_on, months_used,
    remaining_months, monthly_amount_cents, fine_bps, fine_cents, fine_reason, fine_installment_id, quote_sha256,
    terms_version_id, provider_cancellation_pending, fee_waived, cancel_reason)
  values (v_id, p_empresa, c.id, '00000000-0000-0000-0000-000000000000', 'SISTEMA_INADIMPLENCIA',
    now(), now(), (q->>'asOf')::date, c.billing_mode, c.fidelity_starts_on, c.fidelity_ends_on,
    (q->>'monthsUsed')::integer, (q->>'remainingMonths')::integer, c.monthly_amount_cents, 3000, v_fine, 'NONPAYMENT',
    v_fine_installment, q->>'quoteSha256', c.terms_version_id, v_pending, false,
    case when v_not_contracted then
      pg_catalog.format('Não contratou: PIX da compra de %s sem pagamento há %s dias.',
        pg_catalog.to_char(n.due_date, 'DD/MM/YYYY'), p_days)
    else pg_catalog.format('Falta de pagamento: parcela de %s em aberto há %s dias (%s).',
      pg_catalog.to_char(n.due_date, 'DD/MM/YYYY'), p_days,
      case p_kind when 'NEW_PURCHASE_CANCEL' then 'compra nova' else 'mensalidade' end) end)
  returning * into x;

  update private.eva_patient_plan_subscriptions set status = 'CANCELLED', version = version + 1, updated_at = now()
   where id = s.id;
  update public.eva_finance_contracts set status = 'cancelled', cancelled_at = coalesce(cancelled_at, x.cancelled_at),
    cancellation_reason = coalesce(cancellation_reason, case when v_not_contracted then 'NOT_CONTRACTED' else 'NONPAYMENT' end),
    updated_at = now()
   where id = c.id;
  update public.eva_client_relationships set status = 'ENDED', valid_until = x.access_until
   where empresa_id = c.empresa_id and product_id = s.product_id and responsible_client_id = c.source_lead_id
     and relationship_type = 'DEPENDENT' and status = 'ACTIVE' and metadata->>'patientPlanContractId' = c.id::text;
  v_cut := private.eva_billing_nonpayment_cut_pa(c.id);
  perform private.eva_patient_plan_subscription_record(s.id, 'cancelled', jsonb_build_object(
    'providerCancellationPending', x.provider_cancellation_pending, 'cancellationId', x.id, 'fineCents', x.fine_cents,
    'accessUntil', x.access_until, 'channel', 'SISTEMA_INADIMPLENCIA'));
  -- "Não contratou": motivo em Perdido (o lead nunca foi cliente).
  if v_not_contracted and c.source_lead_id is not null then
    update public.crm_leads set loss_reason_code = 'NAO_CONTRATOU'
     where id = c.source_lead_id and empresa_id = p_empresa and loss_reason_code is null;
  end if;

  v_event := private.eva_billing_nonpayment_event(p_empresa, s.product_id, c.id,
    case when v_not_contracted then 'billing.nonpayment.not_contracted' else 'billing.nonpayment.cancelled' end,
    jsonb_build_object('kind', p_kind, 'installment_id', n.id, 'due_date', n.due_date, 'days_overdue', p_days,
      'cancellation_id', x.id, 'subscription_id', s.id, 'intent_id', s.intent_id, 'client_id', c.source_lead_id,
      'provider_cancellation_pending', x.provider_cancellation_pending, 'pa_cut', v_cut,
      'rule_set', case when v_dono then 'DONO_20261029' else 'S7' end, 'fine_cents', x.fine_cents,
      'fine_installment_id', x.fine_installment_id,
      -- S7: a multa que a regra de fidelidade daria não é cobrada; fica para o financeiro decidir.
      'fidelity_fine_cents_not_charged', case when v_dono and p_kind = 'CANCEL' then 0
        when v_not_contracted then 0 else coalesce((q->>'fineCents')::bigint, 0) end,
      'fidelity_fine_reason', q->>'fineReason'));
  update private.eva_billing_nonpayment_actions
     set cancellation_id = x.id, provider_cancellation_pending = x.provider_cancellation_pending, event_id = v_event,
         updated_at = now()
   where id = a.id returning * into a;
  if c.source_lead_id is not null then
    perform private.eva_client_status_record_change(p_empresa, c.source_lead_id, v_before, v_event, 'cobranca_inadimplencia');
  end if;
  return a;
end; $$;
revoke all on function private.eva_billing_nonpayment_cancel(uuid, uuid, uuid, text, integer, timestamptz)
  from public, anon, authenticated, service_role;

-- ── 5. Rodada (S7 + regras do dono) ──────────────────────────────────────────────────────
create or replace function private.eva_billing_nonpayment_run(p_empresa uuid, p_at timestamptz, p_dry_run boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := public.eva_today(p_at);
  v_rules jsonb; v_new integer; v_suspend integer; v_cancel integer;
  v_flag boolean; v_dono boolean; v_off integer;
  r record; a private.eva_billing_nonpayment_actions;
  v_items jsonb := '[]'::jsonb; v_decision text; v_signal text; v_kind text;
  v_done integer := 0; v_review integer := 0; v_skipped integer := 0; v_lifted integer := 0; v_errors integer := 0;
  v_event uuid; v_client uuid; v_cut integer;
begin
  if p_empresa is null or p_at is null or p_dry_run is null then
    raise exception 'billing_nonpayment_invalid_input' using errcode='22023';
  end if;
  v_flag := private.eva_chips_flag(p_empresa, 'eva.cobranca_cancelamento_automatico');
  if not p_dry_run and not v_flag then
    return jsonb_build_object('empresaId', p_empresa, 'dryRun', false, 'reason', 'flag_off', 'items', '[]'::jsonb,
      'externalEffects', false);
  end if;
  v_dono := private.eva_chips_flag(p_empresa, 'eva.cobranca_regras_dono');
  v_rules := private.eva_billing_nonpayment_rules(p_empresa);
  v_new := (v_rules->>'newPurchaseCancelDays')::integer;
  v_suspend := (v_rules->>'suspendDays')::integer;
  v_cancel := (v_rules->>'cancelDays')::integer;
  -- S7: "depois de N dias" (dia N+1). Dono: "no dia N de atraso".
  v_off := case when (v_rules->>'inclusive')::boolean then 1 else 0 end;
  if not p_dry_run then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-billing-nonpayment:'||p_empresa::text, 0));
  end if;

  -- Suspensões encerradas: a parcela que suspendeu foi paga e nada mais passou do prazo.
  if v_dono then
    if not p_dry_run then v_lifted := private.eva_billing_nonpayment_lift_paid(p_empresa, v_today); end if;
  else
  for r in
    select act.id, act.contract_id, act.installment_id, s.product_id
      from private.eva_billing_nonpayment_actions act
      join public.eva_finance_contracts c on c.id = act.contract_id and c.empresa_id = p_empresa
      join private.eva_patient_plan_subscriptions s on s.contract_id = c.id and s.empresa_id = p_empresa
     where act.empresa_id = p_empresa and act.kind = 'SUSPEND' and act.status = 'DONE'
       and c.cancelled_at is null
       and not exists (select 1 from public.eva_finance_installments n
                        where n.contract_id = c.id and n.empresa_id = p_empresa and n.status in ('pending','overdue')
                          and n.legacy_source is distinct from 'eva_patient_plan_upgrade'
                          and n.legacy_source is distinct from 'eva_contract_fine'
                          and n.legacy_source is distinct from 'eva_patient_plan_annual'
                          and n.legacy_source is distinct from 'eva_clinic_paid_consultation'
                          and v_today - n.due_date > v_suspend)
  loop
    v_items := v_items || jsonb_build_array(jsonb_build_object('contractId', r.contract_id, 'installmentId', r.installment_id,
      'decision', 'LIFT_SUSPENSION'));
    if not p_dry_run then
      update private.eva_billing_nonpayment_actions set status = 'LIFTED', lifted_at = now(), updated_at = now()
       where id = r.id and status = 'DONE';
      perform private.eva_billing_nonpayment_event(p_empresa, r.product_id, r.contract_id, 'billing.nonpayment.suspension_lifted',
        jsonb_build_object('installment_id', r.installment_id, 'action_id', r.id));
      v_lifted := v_lifted + 1;
    end if;
  end loop;
  end if;

  -- Candidatos: planos do paciente (assinatura) não cancelados desta empresa, com a parcela que
  -- decide: compra nova = a do checkout; cliente ativo = a em aberto mais antiga.
  for r in
    with base as (
      select c.id as contract_id, c.status as contract_status, s.id as subscription_id, s.product_id,
             s.provider_subscription_id, s.status as subscription_status, it.status as intent_status,
             it.installment_id as first_installment_id,
             exists (select 1 from public.eva_finance_payments p
                       join public.eva_finance_installments n2 on n2.id = p.installment_id
                      where n2.contract_id = c.id and p.status = 'confirmed') as ever_paid
        from public.eva_finance_contracts c
        join private.eva_patient_plan_subscriptions s on s.contract_id = c.id and s.empresa_id = p_empresa
        join private.eva_finance_accepted_sale_checkout_intents it on it.id = s.intent_id and it.empresa_id = p_empresa
       where c.empresa_id = p_empresa and c.cancelled_at is null and c.status in ('draft','active')
         and s.status <> 'CANCELLED'
    ), pick as (
      select b.*, n.id as installment_id, n.due_date, v_today - n.due_date as days_overdue
        from base b
        join lateral (
          select n.* from public.eva_finance_installments n
           where n.contract_id = b.contract_id and n.empresa_id = p_empresa and n.status in ('pending','overdue')
             and n.legacy_source is distinct from 'eva_patient_plan_upgrade'
             and n.legacy_source is distinct from 'eva_contract_fine'
             and n.legacy_source is distinct from 'eva_patient_plan_annual'
             and n.legacy_source is distinct from 'eva_clinic_paid_consultation'
             and not private.eva_patient_plan_annual_covers(b.contract_id, n.due_date)
             and (b.ever_paid or n.id = b.first_installment_id)
           order by n.due_date, n.installment_number, n.id
           limit 1) n on true
    )
    select pk.* from pick pk
     where (not pk.ever_paid and pk.days_overdue + v_off > v_new)
        or (pk.ever_paid and pk.contract_status = 'active' and pk.days_overdue + v_off > v_suspend)
     order by pk.due_date, pk.contract_id
  loop
    v_kind := case when not r.ever_paid then 'NEW_PURCHASE_CANCEL'
                   when r.days_overdue + v_off > v_cancel then 'CANCEL' else 'SUSPEND' end;
    v_signal := private.eva_billing_nonpayment_payment_signal(p_empresa, r.contract_id, r.subscription_id, r.installment_id);
    -- Mês posterior já pago com um mais antigo em aberto: caso estranho, não corta acesso pago.
    if v_signal is null and r.ever_paid and exists (
        select 1 from public.eva_finance_installments n
         where n.contract_id = r.contract_id and n.empresa_id = p_empresa and n.status = 'paid' and n.due_date > r.due_date) then
      v_signal := 'later_period_paid';
    end if;
    v_decision := case
      when v_signal is not null then 'SKIP'
      when exists (select 1 from private.eva_billing_nonpayment_actions act
                    where act.contract_id = r.contract_id and act.installment_id = r.installment_id and act.kind = v_kind)
        then 'ALREADY_DONE'
      when v_kind <> 'SUSPEND' and r.provider_subscription_id is null
           and not (r.subscription_status = 'FAILED' and r.intent_status = 'FAILED') then 'REVIEW'
      when v_kind = 'SUSPEND' then 'SUSPEND'
      else 'CANCEL' end;
    if v_decision = 'ALREADY_DONE' then continue; end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('contractId', r.contract_id, 'installmentId', r.installment_id,
      'kind', v_kind, 'decision', v_decision, 'reason', v_signal, 'dueDate', r.due_date, 'daysOverdue', r.days_overdue,
      'asaasCancelQueued', v_decision = 'CANCEL' and r.provider_subscription_id is not null));
    if v_decision = 'SKIP' then v_skipped := v_skipped + 1; continue; end if;
    if p_dry_run then continue; end if;

    begin
      if v_kind = 'SUSPEND' then
        perform 1 from public.eva_finance_contracts where id = r.contract_id and empresa_id = p_empresa
          and status = 'active' and cancelled_at is null for update;
        if not found or private.eva_billing_nonpayment_payment_signal(p_empresa, r.contract_id, r.subscription_id,
            r.installment_id) is not null then
          continue;
        end if;
        insert into private.eva_billing_nonpayment_actions(empresa_id, contract_id, installment_id, kind, status, due_date, days_overdue)
        values (p_empresa, r.contract_id, r.installment_id, 'SUSPEND', 'DONE', r.due_date, r.days_overdue)
        on conflict (contract_id, installment_id, kind) do nothing
        returning * into a;
        if a.id is null then continue; end if;
        select c.source_lead_id into v_client from public.eva_finance_contracts c where c.id = r.contract_id;
        v_cut := case when v_dono then private.eva_billing_nonpayment_cut_pa_recorded(r.contract_id, a.id)
                      else private.eva_billing_nonpayment_cut_pa(r.contract_id) end;
        v_event := private.eva_billing_nonpayment_event(p_empresa, r.product_id, r.contract_id, 'billing.nonpayment.suspended',
          jsonb_build_object('installment_id', r.installment_id, 'due_date', r.due_date, 'days_overdue', r.days_overdue,
            'cancel_on', r.due_date + v_cancel + 1 - v_off, 'pa_cut', v_cut, 'action_id', a.id, 'client_id', v_client));
        update private.eva_billing_nonpayment_actions set event_id = v_event where id = a.id;
        v_done := v_done + 1;
      else
        a := private.eva_billing_nonpayment_cancel(p_empresa, r.contract_id, r.installment_id, v_kind, r.days_overdue, p_at);
        if a.status = 'DONE' then v_done := v_done + 1; elsif a.status = 'REVIEW' then v_review := v_review + 1; end if;
      end if;
    exception when others then
      -- Um contrato com problema não para os outros; o resto da transação continua.
      v_errors := v_errors + 1;
      v_items := v_items || jsonb_build_array(jsonb_build_object('contractId', r.contract_id, 'decision', 'ERROR',
        'sqlstate', sqlstate));
    end;
  end loop;

  return jsonb_build_object('empresaId', p_empresa, 'dryRun', p_dry_run, 'flagEnabled', v_flag, 'rules', v_rules,
    'today', v_today, 'items', v_items, 'done', v_done, 'review', v_review, 'skipped', v_skipped,
    'lifted', v_lifted, 'errors', v_errors, 'externalEffects', false);
end; $$;
revoke all on function private.eva_billing_nonpayment_run(uuid, timestamptz, boolean)
  from public, anon, authenticated, service_role;

-- ── 6. Reativação: vencimento escolhido e 1ª cobrança proporcional por dia ───────────────
-- Mensalidade × dias / 30, arredondado ao centavo (padrão de 30 dias = uma mensalidade).
create function private.eva_billing_reactivation_amount(p_monthly_cents bigint, p_paid_on date, p_due_on date)
returns bigint language sql immutable set search_path='' as $$
  select case when p_monthly_cents is null or p_monthly_cents < 0 or p_paid_on is null or p_due_on is null
              or p_due_on <= p_paid_on then null
         else (p_monthly_cents * (p_due_on - p_paid_on) * 2 + 30) / 60 end;
$$;
revoke all on function private.eva_billing_reactivation_amount(bigint, date, date) from public, anon, authenticated, service_role;

create function public.eva_billing_reactivation_quote(p_empresa uuid, p_contract uuid, p_due_on date default null,
  p_paid_on date default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.eva_finance_contracts; v_paid date; v_due date;
begin
  perform private.eva_patient_principal_assert(p_empresa);
  select * into c from public.eva_finance_contracts where id = p_contract and empresa_id = p_empresa;
  if c.id is null then raise exception 'billing_reactivation_contract_not_found' using errcode='P0002'; end if;
  if c.cancelled_at is null and c.status <> 'cancelled' then
    raise exception 'billing_reactivation_contract_not_cancelled' using errcode='22023';
  end if;
  v_paid := coalesce(p_paid_on, public.eva_today());
  v_due := coalesce(p_due_on, v_paid + 30);
  if v_due <= v_paid or v_due > v_paid + 60 then
    raise exception 'billing_reactivation_due_invalid' using errcode='22023';
  end if;
  return jsonb_build_object('contractId', c.id, 'monthlyAmountCents', c.monthly_amount_cents, 'paidOn', v_paid,
    'dueOn', v_due, 'days', v_due - v_paid,
    'firstChargeCents', private.eva_billing_reactivation_amount(c.monthly_amount_cents, v_paid, v_due),
    'ruleSet', 'DONO_20261029', 'externalEffects', false);
end $$;
revoke all on function public.eva_billing_reactivation_quote(uuid, uuid, date, date) from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_reactivation_quote(uuid, uuid, date, date) to authenticated;

-- ── 7. Régua única (dono): aviso antes do vencimento e lembretes 1/7/25 ──────────────────
-- Os passos do dono. Mesmas exclusões da régua viva (PIX avulso de upgrade, anual e consulta paga;
-- ano pago cobre; multa), só contrato ativo, nada depois do dia do cancelamento.
create function private.eva_billing_dunning_plan_dono(p_empresa_id uuid, p_at timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := public.eva_today(p_at);
  v_cancel_days integer := ((private.eva_billing_nonpayment_rules(p_empresa_id))->>'cancelDays')::integer;
  v_planned integer := 0; v_cancelled integer := 0; v_old integer := 0;
begin
  update private.eva_billing_dunning_messages m
     set status='CANCELLED', skip_reason='installment_closed', updated_at=pg_catalog.now()
    from public.eva_finance_installments i
   where m.installment_id=i.id and m.empresa_id=p_empresa_id
     and m.status='PLANNED' and i.status not in ('pending','overdue');
  get diagnostics v_cancelled = row_count;
  -- Passos da régua antiga que ainda não saíram deixam de valer.
  update private.eva_billing_dunning_messages
     set status='CANCELLED', skip_reason='rule_set_changed', updated_at=pg_catalog.now()
   where empresa_id=p_empresa_id and status='PLANNED' and step in ('D0','D_PLUS_3','PRE_SUSPENSION');
  get diagnostics v_old = row_count;
  insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for)
  select p_empresa_id, i.id, i.contract_id, s.step, s.on_date
    from public.eva_finance_installments i
    join public.eva_finance_contracts c on c.id=i.contract_id and c.empresa_id=p_empresa_id
    cross join lateral (values
      ('D_MINUS_3', i.due_date - 3),
      ('D_PLUS_1', i.due_date + 1),
      ('D_PLUS_7', i.due_date + 7),
      ('D_PLUS_25', i.due_date + 25)) as s(step, on_date)
   where i.empresa_id=p_empresa_id and i.status in ('pending','overdue')
     and c.status='active' and c.cancelled_at is null
     and i.due_date between v_today - 70 and v_today + 3
     and i.legacy_source is distinct from 'eva_patient_plan_upgrade'
     and i.legacy_source is distinct from 'eva_clinic_paid_consultation'
     and i.legacy_source is distinct from 'eva_patient_plan_annual'
     and i.legacy_source is distinct from 'eva_contract_fine'
     and not private.eva_patient_plan_annual_covers(c.id, i.due_date)
     and s.on_date between v_today - 1 and v_today
     and s.on_date < i.due_date + v_cancel_days
  on conflict (installment_id, step) do nothing;
  get diagnostics v_planned = row_count;
  return jsonb_build_object('planned', v_planned, 'cancelled', v_cancelled + v_old, 'ruleSet', 'DONO_20261029',
    'externalEffects', false);
end; $$;
revoke all on function private.eva_billing_dunning_plan_dono(uuid, timestamptz) from public, anon, authenticated, service_role;

-- A régua viva (20261025150000 + 20261026650000 + 20261027200000) desvia para os passos do dono
-- só com a flag ligada. Inserção exata de um trecho no texto vivo; mesma identidade e GRANT.
do $patch$
declare v_def text; v_marker text := $m$  v_settings := private.eva_billing_settings_for(p_empresa_id);$m$;
  v_oid oid := 'public.eva_billing_dunning_plan(uuid,timestamp with time zone)'::regprocedure;
  v_acl aclitem[];
begin
  select p.proacl into v_acl from pg_catalog.pg_proc p where p.oid = v_oid;
  v_def := pg_catalog.pg_get_functiondef(v_oid);
  if strpos(v_def, v_marker) = 0 or strpos(substr(v_def, strpos(v_def, v_marker) + length(v_marker)), v_marker) > 0
     or strpos(v_def, 'eva_billing_dunning_plan_dono') > 0 then
    raise exception 'billing_dunning_plan_definition_mismatch';
  end if;
  execute replace(v_def, v_marker, v_marker || $n$
  -- 20261031230300: régua única do dono (aviso D-3 e lembretes 1/7/25), atrás da flag.
  if private.eva_chips_flag(p_empresa_id, 'eva.cobranca_regras_dono') then
    return private.eva_billing_dunning_plan_dono(p_empresa_id, p_at);
  end if;$n$);
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = v_oid and p.proacl is not distinct from v_acl) then
    raise exception 'billing_dunning_plan_identity_changed';
  end if;
end;
$patch$;

notify pgrst, 'reload schema';
commit;
