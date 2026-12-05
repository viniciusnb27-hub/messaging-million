-- Trem 47 / F8: correções da revisão Opus (rev-franquia-crm.md, seção f47-8). Só aditiva
-- (create or replace com a mesma assinatura, dono e GRANT; trigger novo).
--   IMPORTANTE 1  eva_franquia_distribuir_lead não toma lead que já tem vendedor (de
--                 qualquer origem, inclusive vendedor interno da Yatta sem fila).
--   IMPORTANTE 2  com eva.distribuicao_franquia ligada, a passagem pela IA
--                 (create_crm_lead_for_transfer) usa a escolha da EVA e grava a
--                 atribuição (aviso 14 e redistribuição 15); sem ninguém ativo e
--                 disponível no horário, o lead fica com a EVA (sem vendedor), não no
--                 rodízio da pipeline. Desligada: corpo de produção, sem mudança.
--   MENORES       o aviso de "lead redistribuído" só mostra o nome do lead a quem ainda
--                 é dono dele; linha inativa na equipe só para quem já é da equipe; o
--                 gatilho CLT não conta contrato cancelado; a regra de 200% só é
--                 desativada quando a empresa liga eva.franquia_comissao_regras.
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas privadas da franquia,
-- leads e regras de comissão que o usuário não lê direto; as públicas conferem quem chama
-- (private.eva_franquia_assert_escopo ou auth.uid()) e as de serviço só têm GRANT a service_role.
begin;

-- ── IMPORTANTE 1 ───────────────────────────────────────────────────────────────────────────
create or replace function public.eva_franquia_distribuir_lead(p_empresa_id uuid, p_lead_id uuid, p_origem text default 'flow')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_lead public.crm_leads; v_seller uuid; v_queue uuid; v_unit uuid; v_next timestamptz;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.distribuicao_franquia') then
    return jsonb_build_object('status', 'desligado', 'externalEffects', false);
  end if;
  select * into v_lead from public.crm_leads l where l.id = p_lead_id and l.empresa_id = p_empresa_id for update;
  if not found then raise exception 'franquia_lead_nao_encontrado' using errcode = '22023'; end if;
  -- Já tem vendedor (da franquia ou interno da Yatta): a EVA não toma.
  if v_lead.assigned_seller_id is not null then
    return jsonb_build_object('status', 'ja_atribuido', 'vendedorId', v_lead.assigned_seller_id,
      'externalEffects', false);
  end if;
  select pick.seller_user_id, pick.queue_id, pick.business_unit_id into v_seller, v_queue, v_unit
    from private.eva_franquia_escolher_vendedor(p_empresa_id, now()) pick;
  if v_seller is null then
    select min(private.eva_franquia_proximo_horario(u.id, now())) into v_next
      from private.eva_business_units u
     where u.empresa_id = p_empresa_id and u.active and u.unit_type = 'franchise_external'
       and u.commercial_model = 'mobimedical_revenda_20261004' and u.revenda_sales_ready;
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
    values (p_empresa_id, 'crm.lead', v_lead.id, 'franquia.distribuicao_sem_vendedor',
      jsonb_build_object('origem', left(coalesce(p_origem, 'flow'), 40), 'proximoHorario', v_next,
        'externalEffects', false));
    return jsonb_build_object('status', 'sem_vendedor_disponivel', 'proximoHorario', v_next,
      'opcoes', '["aguardar_horario_comercial","seguir_com_eva"]'::jsonb, 'externalEffects', false);
  end if;
  perform private.eva_franquia_gravar_atribuicao(v_lead, v_seller, v_queue, v_unit, 1, p_origem);
  return jsonb_build_object('status', 'atribuido', 'vendedorId', v_seller, 'businessUnitId', v_unit,
    'queueId', v_queue, 'externalEffects', false);
end; $$;

-- ── IMPORTANTE 2 ───────────────────────────────────────────────────────────────────────────
-- Corpo de produção (conferido em 29/10 contra pg_get_functiondef de produção) e, só com a
-- flag ligada, o desvio da EVA.
-- padrao-eva: nome-livre create_crm_lead_for_transfer é o nome de produção que a IA já chama.
create or replace function public.create_crm_lead_for_transfer(_conversation_id uuid)
returns public.crm_leads
language plpgsql security definer set search_path = '' as $$
declare v_existing boolean; v_lead public.crm_leads; v_previous uuid;
  v_seller uuid; v_queue uuid; v_unit uuid; v_next timestamptz;
begin
  v_existing := exists(select 1 from public.crm_leads l where l.conversation_id=_conversation_id);
  v_lead := public.create_crm_lead_for_transfer_pipeline_rr(_conversation_id);
  -- Only a lead this handoff created; an existing lead keeps its owner and queue.
  if v_existing or v_lead.id is null or v_lead.lead_queue_id is not null
    or v_lead.claimed_from_queue_id is not null then
    return v_lead;
  end if;
  -- Trem 47 / F8: a EVA escolhe entre ativos e disponíveis no horário e registra a atribuição.
  if private.eva_chips_flag(v_lead.empresa_id, 'eva.distribuicao_franquia') then
    select pick.seller_user_id, pick.queue_id, pick.business_unit_id into v_seller, v_queue, v_unit
      from private.eva_franquia_escolher_vendedor(v_lead.empresa_id, now()) pick;
    if v_seller is null then
      -- Ninguém disponível: o lead fica com a EVA (I11), não com o vendedor da pipeline.
      update public.crm_leads set assigned_seller_id = null, updated_at = now()
       where id = v_lead.id returning * into v_lead;
      select min(private.eva_franquia_proximo_horario(u.id, now())) into v_next
        from private.eva_business_units u
       where u.empresa_id = v_lead.empresa_id and u.active and u.unit_type = 'franchise_external'
         and u.commercial_model = 'mobimedical_revenda_20261004' and u.revenda_sales_ready;
      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
      values (v_lead.empresa_id, 'crm.lead', v_lead.id, 'franquia.distribuicao_sem_vendedor',
        jsonb_build_object('origem', 'ia_handoff', 'proximoHorario', v_next, 'externalEffects', false));
      return v_lead;
    end if;
    perform private.eva_franquia_gravar_atribuicao(v_lead, v_seller, v_queue, v_unit, 1, 'ia_handoff');
    select * into v_lead from public.crm_leads l where l.id = v_lead.id;
    return v_lead;
  end if;
  select pick.seller_user_id,pick.queue_id,pick.business_unit_id into v_seller,v_queue,v_unit
    from private.eva_revenda_pick_handoff_seller(v_lead.empresa_id) pick;
  if v_seller is null then return v_lead; end if;
  v_previous := v_lead.assigned_seller_id;
  perform private.eva_revenda_ensure_pipeline_seller(v_lead.pipeline_id,v_seller);
  update public.crm_leads set assigned_seller_id=v_seller,claimed_from_queue_id=v_queue,
    lead_queue_id=null,claimed_at=now(),updated_at=now()
  where id=v_lead.id
  returning * into v_lead;
  insert into public.crm_lead_audit_events(empresa_id,lead_id,actor_user_id,source,action,metadata)
  values(v_lead.empresa_id,v_lead.id,null,'eva_revenda','ai_handoff_assigned',
    jsonb_build_object('businessUnitId',v_unit,'sellerUserId',v_seller,'pipelineSellerUserId',v_previous));
  return v_lead;
end; $$;
-- Mesmo GRANT do original (20261019130200): só os workers da IA.
revoke all on function public.create_crm_lead_for_transfer(uuid) from public, anon, authenticated;
grant execute on function public.create_crm_lead_for_transfer(uuid) to service_role;

-- ── MENOR: nome do lead só para quem ainda é dono ──────────────────────────────────────────
create or replace function public.eva_franquia_meus_avisos(p_empresa_id uuid, p_somente_nao_lidos boolean default true)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid := private.eva_resolve_profile_user_id(auth.uid()); v_rows jsonb;
begin
  if auth.uid() is null or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'franquia_sem_acesso' using errcode = '42501';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_aviso_vendedor') then
    return jsonb_build_object('enabled', false, 'avisos', '[]'::jsonb, 'externalEffects', false);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('avisoId', a.id, 'tipo', a.tipo,
      'leadId', case when l.assigned_seller_id = v_actor then a.lead_id end,
      'lead', case when l.assigned_seller_id = v_actor then coalesce(l.contact_name, 'Lead') else 'Lead' end,
      'criadoEm', a.criado_em, 'lidoEm', a.lido_em)
    order by a.criado_em desc), '[]'::jsonb) into v_rows
  from (select * from private.eva_franquia_avisos x
         where x.user_id = v_actor and x.empresa_id = p_empresa_id
           and (not coalesce(p_somente_nao_lidos, true) or x.lido_em is null)
         order by x.criado_em desc limit 50) a
  left join public.crm_leads l on l.id = a.lead_id;
  return jsonb_build_object('enabled', true, 'avisos', v_rows, 'externalEffects', false);
end; $$;

-- ── MENOR: linha inativa só para quem já é da equipe ───────────────────────────────────────
create or replace function public.eva_franquia_membro_cadastrar(
  p_empresa_id uuid, p_business_unit_id uuid, p_user_id uuid, p_papel text,
  p_tipo_contrato text, p_disponivel boolean, p_ativo boolean, p_motivo text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid; v_escopo text; v_unit_id uuid; v_unit private.eva_business_units;
  v_tipo text := nullif(upper(btrim(coalesce(p_tipo_contrato, ''))), '');
  v_papel text := lower(btrim(coalesce(p_papel, '')));
  v_payload jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_equipe') then
    raise exception 'franquia_equipe_desligada' using errcode = '42501';
  end if;
  if p_business_unit_id is null or p_user_id is null or p_disponivel is null or p_ativo is null
    or v_papel not in ('supervisor', 'vendedor') or v_tipo is null or v_tipo not in ('CLT', 'PJ', 'MEI')
    or char_length(btrim(coalesce(p_motivo, ''))) not between 5 and 500 then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, true) a;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  if v_unit.source_commercial_team_id is null then
    raise exception 'franquia_sem_equipe' using errcode = '22023';
  end if;
  -- Ninguém pausa ou rebaixa a si mesmo nem o dono da unidade por aqui.
  if p_user_id = v_unit.franchise_owner_user_id and v_escopo <> 'clevel'
    and (not p_ativo or v_papel <> 'supervisor') then
    raise exception 'franquia_dono_protegido' using errcode = '42501';
  end if;
  if p_user_id = v_actor and v_escopo <> 'clevel' and (not p_ativo or v_papel <> 'supervisor') then
    raise exception 'franquia_auto_rebaixamento' using errcode = '42501';
  end if;
  -- Revisão Opus: pausar só quem já é da equipe (não cria linha para gente de outra franquia).
  if not p_ativo and not exists(select 1 from public.commercial_team_members m
      where m.team_id = v_unit.source_commercial_team_id and m.seller_user_id = p_user_id) then
    raise exception 'franquia_membro_fora_da_equipe' using errcode = '22023';
  end if;
  if p_ativo and not private.eva_revenda_seller_eligible(p_empresa_id, v_unit, p_user_id) then
    if exists(select 1 from public.commercial_team_members m
        join private.eva_business_units other on other.source_commercial_team_id = m.team_id
         and other.active and other.commercial_model = 'mobimedical_revenda_20261004' and other.id <> v_unit.id
        where m.seller_user_id = p_user_id and m.active) then
      raise exception 'franquia_membro_em_outra_franquia' using errcode = '23505';
    end if;
    raise exception 'franquia_membro_inelegivel' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('revenda-team:' || v_unit.id::text, 0));
  insert into public.commercial_team_members(team_id, seller_user_id, active, contract_type)
  values (v_unit.source_commercial_team_id, p_user_id, p_ativo, v_tipo)
  on conflict (team_id, seller_user_id) do update set active = excluded.active,
    contract_type = excluded.contract_type, updated_at = now();
  insert into private.eva_franquia_membros(empresa_id, business_unit_id, user_id, papel, disponivel,
    disponivel_atualizado_em, cadastrado_por, atualizado_por)
  values (p_empresa_id, v_unit.id, p_user_id, v_papel, p_disponivel and p_ativo, now(), v_actor, v_actor)
  on conflict (business_unit_id, user_id) do update set papel = excluded.papel,
    disponivel = excluded.disponivel, disponivel_atualizado_em = now(),
    atualizado_por = excluded.atualizado_por, atualizado_em = now();
  perform private.eva_revenda_ensure_intake_queue(v_unit.id);

  v_payload := jsonb_build_object('businessUnitId', v_unit.id, 'userId', p_user_id, 'papel', v_papel,
    'tipoContrato', v_tipo, 'disponivel', p_disponivel and p_ativo, 'ativo', p_ativo,
    'motivo', btrim(p_motivo), 'escopo', v_escopo);
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'commercial.business_unit', v_unit.id, 'franquia.membro_cadastrado',
    case when v_escopo = 'clevel' then 'CLEVEL_DECISION' else 'USER_REQUEST' end, v_payload, v_actor);
  return v_payload || jsonb_build_object('externalEffects', false);
end; $$;

-- ── MENOR: gatilho CLT não conta contrato cancelado ────────────────────────────────────────
create or replace function private.eva_franquia_comissao_calc(
  p_empresa_id uuid, p_unit private.eva_business_units, p_seller uuid, p_month date
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_rows jsonb; v_par record;
begin
  select * into v_par from private.eva_franquia_parametros_de(p_unit.id);
  with members as (
    select m.seller_user_id, m.active, m.contract_type, coalesce(pr.name, 'Sem nome') as name
      from public.commercial_team_members m
      left join public.profiles pr on pr.id = m.seller_user_id
     where m.team_id = p_unit.source_commercial_team_id and (p_seller is null or m.seller_user_id = p_seller)
  ), sales as (
    select c.id as contract_id, c.contract_number, c.seller_user_id, fr.paid_at as first_paid_at,
      date_trunc('month', fr.paid_at at time zone 'America/Sao_Paulo')::date as sale_month,
      case when c.billing_interval = 'annual' then round(c.gross_amount_cents / 12.0)::bigint
        else c.gross_amount_cents end as monthly_value,
      case when c.billing_interval = 'annual' then 1 else 3 end as installment_count,
      case when c.cancelled_at is not null
        then date_trunc('month', c.cancelled_at at time zone 'America/Sao_Paulo')::date end as cancel_month
    from public.eva_finance_contracts c
    join members mb on mb.seller_user_id = c.seller_user_id
    cross join lateral (
      select coalesce(p.paid_at, r.available_at) as paid_at, r.status, r.reversed_at,
        p.status as payment_status, p.amount_cents
      from public.eva_finance_receivables r join public.eva_finance_payments p on p.id = r.payment_id
      where r.empresa_id = p_empresa_id and r.source_contract_id = c.id
        and not private.eva_finance_payment_is_contract_fine(r.payment_id)
      order by coalesce(p.paid_at, r.available_at, r.created_at), r.id limit 1
    ) fr
    where c.empresa_id = p_empresa_id and c.business_unit_id = p_unit.id
      and ((c.billing_interval = 'monthly' and c.payment_terms = 'recurring')
        or (c.billing_interval = 'annual' and c.payment_terms = 'upfront'))
      and fr.status = 'available' and fr.reversed_at is null and fr.payment_status = 'confirmed'
      and (c.billing_mode = 'POSTPAID' or fr.amount_cents >= c.gross_amount_cents)
  ), ranked as (
    select s.*, mb.contract_type,
      -- Revisão Opus: contrato cancelado não ajuda a passar o gatilho.
      coalesce(sum(case when s.cancel_month is null then s.monthly_value else 0 end)
        over (partition by s.seller_user_id, s.sale_month
        order by s.first_paid_at, s.contract_id rows between unbounded preceding and 1 preceding), 0)::bigint
        as production_before
    from sales s join members mb on mb.seller_user_id = s.seller_user_id
  ), based as (
    select r.*,
      round(case when r.contract_type in ('PJ', 'MEI') then r.monthly_value
        when r.contract_type = 'CLT'
          then greatest(0, least(r.monthly_value, r.production_before + r.monthly_value - v_par.gatilho_clt_cents))
        else 0 end * v_par.comissao_bps / 10000.0)::bigint as commission_cents
    from ranked r
  ), installments as (
    select b.*, k as installment_number, (b.sale_month + make_interval(months => k - 1))::date as due_month,
      (case when k < b.installment_count then b.commission_cents / b.installment_count
        else b.commission_cents - (b.commission_cents / b.installment_count) * (b.installment_count - 1) end)::bigint
        as amount_cents
    from based b cross join lateral generate_series(1, b.installment_count) k
    where b.commission_cents > 0
  ), statused as (
    select i.*,
      case when i.cancel_month is not null and i.due_month >= i.cancel_month then 'cancelada'
        when i.due_month = p_month then 'a_receber_no_mes'
        when i.due_month > p_month then 'prevista'
        else 'passada' end as status
    from installments i
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'userId', mb.seller_user_id, 'nome', mb.name, 'ativo', mb.active, 'tipoContrato', mb.contract_type,
    'indicador', mb.contract_type in ('PJ', 'MEI'),
    'gatilhoCents', case when mb.contract_type = 'CLT' then v_par.gatilho_clt_cents end,
    'producaoCents', (select coalesce(sum(s.monthly_value), 0)::bigint from sales s
      where s.seller_user_id = mb.seller_user_id and s.sale_month = p_month and s.cancel_month is null),
    'vendasPagasNoMes', (select count(*) from sales s
      where s.seller_user_id = mb.seller_user_id and s.sale_month = p_month),
    'comissaoDoMesCents', (select coalesce(sum(st.amount_cents), 0)::bigint from statused st
      where st.seller_user_id = mb.seller_user_id and st.status = 'a_receber_no_mes'),
    'comissaoPrevistaCents', (select coalesce(sum(st.amount_cents), 0)::bigint from statused st
      where st.seller_user_id = mb.seller_user_id and st.status = 'prevista'),
    'canceladaNoMesCents', (select coalesce(sum(st.amount_cents), 0)::bigint from statused st
      where st.seller_user_id = mb.seller_user_id and st.status = 'cancelada' and st.due_month = p_month),
    'status', case when mb.contract_type is null then 'tipo_contrato_pendente' else 'ok' end,
    'parcelas', (select coalesce(jsonb_agg(jsonb_build_object(
        'contractId', st.contract_id, 'contractNumber', st.contract_number, 'mesVenda', st.sale_month,
        'parcela', st.installment_number, 'deParcelas', st.installment_count,
        'valorCents', st.amount_cents, 'mesVencimento', st.due_month, 'status', st.status)
        order by st.due_month, st.contract_id, st.installment_number), '[]'::jsonb)
      from statused st where st.seller_user_id = mb.seller_user_id
        and (st.due_month = p_month or st.status = 'prevista'))
  ) order by mb.active desc, mb.name, mb.seller_user_id), '[]'::jsonb) into v_rows
  from members mb;
  return v_rows;
end; $$;

-- ── MENOR: regra de 200% sai só quando a empresa liga eva.franquia_comissao_regras ────────
-- (antes era um UPDATE solto na 20261031235920, retirado de lá; produção: 0 alocações).
create function private.eva_franquia_desativar_regra_200() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.flag_key = 'eva.franquia_comissao_regras' and new.enabled then
    update public.eva_finance_commission_rules
       set active = false, active_until = greatest(active_from, current_date), updated_at = now()
     where empresa_id = new.empresa_id and beneficiary_role = 'franchise' and rate_bps = 20000 and active;
  end if;
  return new;
end; $$;
create trigger trg_eva_franquia_desativar_regra_200
  after insert or update of enabled on private.eva_feature_flag_overrides
  for each row when (new.flag_key = 'eva.franquia_comissao_regras' and new.enabled)
  execute function private.eva_franquia_desativar_regra_200();

revoke all on function private.eva_franquia_desativar_regra_200() from public, anon, authenticated, service_role;
-- Mesmos GRANTs de antes (create or replace mantém; repetidos aqui por clareza).
revoke all on function public.eva_franquia_distribuir_lead(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.eva_franquia_distribuir_lead(uuid, uuid, text) to service_role;
revoke all on function public.eva_franquia_meus_avisos(uuid, boolean) from public, anon, service_role;
grant execute on function public.eva_franquia_meus_avisos(uuid, boolean) to authenticated;
revoke all on function public.eva_franquia_membro_cadastrar(uuid, uuid, uuid, text, text, boolean, boolean, text) from public, anon, service_role;
grant execute on function public.eva_franquia_membro_cadastrar(uuid, uuid, uuid, text, text, boolean, boolean, text) to authenticated;
revoke all on function private.eva_franquia_comissao_calc(uuid, private.eva_business_units, uuid, date) from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
