-- S7 (28/10, decisão do dono): cliente que não paga é cancelado depois de um prazo.
--
-- Regras (prazos por empresa, padrão 3/15/30, contados em dias corridos de São Paulo depois do
-- vencimento; "depois de N dias" = no dia N+1):
--   1. Compra nova: plano do paciente (assinatura Asaas) sem NENHUM pagamento confirmado e com a
--      1ª parcela (a do checkout) em aberto há mais de new_purchase_cancel_days → cancela.
--   2. Cliente ativo (já pagou alguma vez) com a parcela em aberto mais antiga vencida há mais de
--      suspend_days → suspende (registro + evento + corta direito de PA ainda ativo); há mais de
--      cancel_days → cancela. Pagou → a suspensão é encerrada no ciclo seguinte (evento próprio).
--
-- Cancelar aqui = o mesmo efeito do cancelamento que já existe, pela mesma fila:
--   * registro append-only em private.eva_finance_contract_cancellations (canal NOVO
--     SISTEMA_INADIMPLENCIA, motivo de multa NOVO NONPAYMENT, multa 0: nenhuma cobrança nova é
--     criada; a multa que a regra de fidelidade daria vai só no evento, para o financeiro);
--   * assinatura EVA CANCELLED, contrato cancelled (cancellation_reason NONPAYMENT), dependentes
--     encerrados e PA cortado na hora;
--   * com assinatura Asaas conhecida, provider_cancellation_pending=true: o
--     asaas-payment-inbox-worker (eva_finance_contract_provider_claim/_cancel_finish) faz o DELETE
--     da assinatura com a licença de efeito que já existe. NADA aqui chama o Asaas.
-- Sem id da assinatura no Asaas e sem falha definitiva do checkout (caso S1: UNKNOWN), não
-- cancela: vira REVIEW com alerta em eva_data_quality_issues, porque o Asaas pode seguir cobrando.
--
-- Travas: flag NOVA eva.cobranca_cancelamento_automatico (nasce desligada, por empresa);
-- job do agendador EVA_BILLING_NONPAYMENT_WORKER_ENABLED=false; nunca age sem empresa_id; trava
-- por empresa (advisory lock) e por contrato (FOR UPDATE + rechecagem); nunca cancela nem
-- suspende se houver pagamento confirmado da parcela, período RECEIVED, evento de pagamento
-- recebido ainda não baixado na inbox Asaas ou pagamento recebido visto pela conciliação.
-- Idempotente: uma ação por (contrato, parcela, tipo). Nenhuma mensagem ao paciente: só eventos
-- no eva_event_ledger (billing.nonpayment.*, e status.changed pela função única) para o Flow.
-- Prévia (dry-run) lista o que seria feito, sem gravar nada, mesmo com a flag desligada.
--
-- SECURITY DEFINER (justificativa): as funções leem e gravam o schema private (contratos,
-- cancelamentos, assinaturas, inbox Asaas), que nenhum papel da API alcança. search_path vazio.
-- O tick é só do service_role (o agendador) e confere auth.role(); regras e prévia são só da
-- Diretoria (private.eva_patient_principal_assert) com EXECUTE só para authenticated; os helpers
-- private não têm EXECUTE para nenhum papel da API. Migration só aditiva: tabelas e funções novas,
-- e duas checagens de private.eva_finance_contract_cancellations ampliadas (valores novos).
begin;

-- ── 1. Flag e vocabulário ─────────────────────────────────────────────────────────────────
-- dono: a Diretoria (dono da Eva) liga e desliga eva.cobranca_cancelamento_automatico por empresa, com o financeiro.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.cobranca_cancelamento_automatico', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

insert into public.eva_reason_codes(code, domain, title, risk_class, active)
values ('BILLING_NONPAYMENT', 'FINANCE', 'Suspensão ou cancelamento automático por falta de pagamento', 'HIGH', true)
on conflict (code) do nothing;

-- Canal e motivo novos no registro de cancelamento (ampliação: os valores antigos continuam).
alter table private.eva_finance_contract_cancellations
  drop constraint eva_finance_contract_cancellations_channel_check,
  add constraint eva_finance_contract_cancellations_channel_check
    check (channel in ('PATIENT_PORTAL','DIRETORIA','SISTEMA_INADIMPLENCIA'));
do $$
declare v_name text;
begin
  select c.conname into strict v_name from pg_catalog.pg_constraint c
   where c.conrelid = 'private.eva_finance_contract_cancellations'::regclass and c.contype = 'c'
     and pg_catalog.pg_get_constraintdef(c.oid) like '%fine_reason%NO_FIDELITY%';
  execute pg_catalog.format('alter table private.eva_finance_contract_cancellations drop constraint %I', v_name);
end $$;
alter table private.eva_finance_contract_cancellations
  add constraint eva_finance_contract_cancellations_fine_reason_check
    check (fine_reason in ('NO_FIDELITY','FIDELITY_COMPLETED','WITHDRAWAL_PERIOD','LAST_CYCLE','EARLY_CANCELLATION','NONPAYMENT')),
  add constraint eva_finance_contract_cancellations_nonpayment_shape
    check (channel <> 'SISTEMA_INADIMPLENCIA'
      or (fine_reason = 'NONPAYMENT' and fine_cents = 0 and not fee_waived and cancel_reason is not null));

-- ── 2. Prazos por empresa ─────────────────────────────────────────────────────────────────
-- Sem linha = 3/15/30.
create table private.eva_billing_nonpayment_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete restrict,
  new_purchase_cancel_days integer not null default 3 check (new_purchase_cancel_days between 1 and 60),
  suspend_days integer not null default 15 check (suspend_days between 1 and 90),
  cancel_days integer not null default 30 check (cancel_days between 2 and 180),
  reason text not null check (length(btrim(reason)) between 3 and 500),
  updated_by_user_id uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  check (suspend_days < cancel_days)
);
alter table private.eva_billing_nonpayment_settings enable row level security;
create policy eva_billing_nonpayment_settings_no_direct_access on private.eva_billing_nonpayment_settings
  for all using (false) with check (false);
revoke all on private.eva_billing_nonpayment_settings from public, anon, authenticated, service_role;

-- ── 3. Ações feitas (uma por contrato, parcela e tipo: é a idempotência) ──────────────────
create table private.eva_billing_nonpayment_actions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  installment_id uuid not null references public.eva_finance_installments(id) on delete restrict,
  kind text not null check (kind in ('NEW_PURCHASE_CANCEL','SUSPEND','CANCEL')),
  -- DONE: feito. LIFTED: suspensão encerrada porque pagou. REVIEW: precisa de uma pessoa.
  status text not null check (status in ('DONE','LIFTED','REVIEW')),
  due_date date not null,
  days_overdue integer not null check (days_overdue >= 0),
  review_reason text check (review_reason is null or review_reason ~ '^[a-z0-9_]{1,80}$'),
  cancellation_id uuid references private.eva_finance_contract_cancellations(id) on delete restrict,
  provider_cancellation_pending boolean not null default false,
  event_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  lifted_at timestamptz,
  unique (contract_id, installment_id, kind),
  check ((status = 'REVIEW') = (review_reason is not null)),
  check ((status = 'LIFTED') = (lifted_at is not null)),
  check (status <> 'LIFTED' or kind = 'SUSPEND')
);
create index eva_billing_nonpayment_actions_open_idx
  on private.eva_billing_nonpayment_actions(empresa_id, kind) where status = 'DONE';
alter table private.eva_billing_nonpayment_actions enable row level security;
create policy eva_billing_nonpayment_actions_no_direct_access on private.eva_billing_nonpayment_actions
  for all using (false) with check (false);
revoke all on private.eva_billing_nonpayment_actions from public, anon, authenticated, service_role;

-- ── 4. Helpers ───────────────────────────────────────────────────────────────────────────
create function private.eva_billing_nonpayment_rules(p_empresa uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select coalesce(
    (select jsonb_build_object('newPurchaseCancelDays', s.new_purchase_cancel_days, 'suspendDays', s.suspend_days,
       'cancelDays', s.cancel_days, 'configured', true, 'updatedAt', s.updated_at)
       from private.eva_billing_nonpayment_settings s where s.empresa_id = p_empresa),
    jsonb_build_object('newPurchaseCancelDays', 3, 'suspendDays', 15, 'cancelDays', 30, 'configured', false));
$$;
revoke all on function private.eva_billing_nonpayment_rules(uuid) from public, anon, authenticated, service_role;

-- Motivo para NÃO agir: algum sinal de que o dinheiro chegou (ou pode ter chegado) para a
-- parcela. Nulo = nenhum sinal. "Último minuto": o PIX pago e ainda não baixado aparece na inbox
-- (webhook) ou na conciliação (GET do Asaas) antes de virar pagamento confirmado.
create function private.eva_billing_nonpayment_payment_signal(p_empresa uuid, p_contract uuid, p_subscription uuid,
  p_installment uuid)
returns text language plpgsql stable security definer set search_path='' as $$
declare s private.eva_patient_plan_subscriptions; v_refs text[]; v_payment_ids text[];
begin
  if p_empresa is null then raise exception 'billing_nonpayment_empresa_required' using errcode='22023'; end if;
  select * into s from private.eva_patient_plan_subscriptions where id = p_subscription and empresa_id = p_empresa;
  if exists (select 1 from public.eva_finance_installments n
              where n.id = p_installment and n.empresa_id = p_empresa and n.status not in ('pending','overdue')) then
    return 'installment_not_open';
  end if;
  if exists (select 1 from public.eva_finance_payments p
              where p.installment_id = p_installment and p.empresa_id = p_empresa and p.status = 'confirmed') then
    return 'payment_confirmed';
  end if;
  if exists (select 1 from private.eva_patient_plan_subscription_periods pp
              where pp.installment_id = p_installment and pp.status = 'RECEIVED') then
    return 'period_received';
  end if;
  v_refs := array_remove(array[s.external_reference,
    (select i.external_reference from private.eva_finance_accepted_sale_checkout_intents i where i.id = s.intent_id)], null);
  v_payment_ids := array(
    select n.external_charge_id from public.eva_finance_installments n
     where n.contract_id = p_contract and n.empresa_id = p_empresa and n.external_charge_id is not null
    union
    select pp.provider_payment_id from private.eva_patient_plan_subscription_periods pp where pp.subscription_id = s.id);
  -- Pagamento recebido na inbox e ainda não baixado (ou retido): o dinheiro pode já ter chegado.
  if exists (select 1 from private.eva_finance_asaas_event_inbox e
              where e.empresa_id = p_empresa and e.status <> 'PROCESSED'
                and (e.normalized_event->>'eventType' in ('PAYMENT_RECEIVED','PAYMENT_CONFIRMED','PAYMENT_RECEIVED_IN_CASH')
                  or e.normalized_event->>'paymentStatus' in ('RECEIVED','CONFIRMED','RECEIVED_IN_CASH'))
                and (e.normalized_event->>'externalReference' = any(v_refs)
                  or e.normalized_event->>'paymentId' = any(v_payment_ids))
                and not exists (select 1 from public.eva_finance_payments p
                                 where p.empresa_id = p_empresa and p.status = 'confirmed'
                                   and p.provider_payment_id = e.normalized_event->>'paymentId')) then
    return 'payment_in_inbox';
  end if;
  -- O Asaas disse RECEBIDO (conciliação) e a EVA ainda não baixou.
  if exists (select 1 from private.eva_finance_asaas_provider_payments pv
              where pv.empresa_id = p_empresa
                and pv.provider_status in ('RECEIVED','CONFIRMED','RECEIVED_IN_CASH')
                and ((s.provider_subscription_id is not null and pv.subscription_id = s.provider_subscription_id)
                  or pv.external_reference = any(v_refs) or pv.provider_payment_id = any(v_payment_ids))
                and not exists (select 1 from public.eva_finance_payments p
                                 where p.empresa_id = p_empresa and p.status = 'confirmed'
                                   and p.provider_payment_id = pv.provider_payment_id)) then
    return 'payment_seen_at_provider';
  end if;
  return null;
end; $$;
revoke all on function private.eva_billing_nonpayment_payment_signal(uuid, uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

-- Corta o PA ainda ativo pago neste contrato (mesma regra do cancelamento da Diretoria).
create function private.eva_billing_nonpayment_cut_pa(p_contract uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
  update public.eva_clinic_entitlements ent
     set status = 'EXPIRED',
         valid_until = greatest(ent.valid_from, least(coalesce(ent.valid_until, now()), now())),
         updated_at = now()
    from private.eva_clinic_received_entitlements receipt
    join public.eva_finance_payments pay on pay.id = receipt.payment_id and pay.status = 'confirmed'
    join public.eva_finance_installments n on n.id = pay.installment_id and n.contract_id = p_contract
   where receipt.entitlement_id = ent.id and ent.entitlement_type = 'PA' and ent.status = 'ACTIVE';
  get diagnostics v_count = row_count;
  return v_count;
end; $$;
revoke all on function private.eva_billing_nonpayment_cut_pa(uuid) from public, anon, authenticated, service_role;

create function private.eva_billing_nonpayment_event(p_empresa uuid, p_product uuid, p_contract uuid,
  p_event_type text, p_payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (p_empresa, p_product, 'finance.contract', p_contract, p_event_type, 'BILLING_NONPAYMENT',
          p_payload || jsonb_build_object('empresa_id', p_empresa, 'contract_id', p_contract, 'source', 'cobranca_inadimplencia',
            'patientMessage', false, 'externalEffects', false))
  returning id into v_id;
  return v_id;
end; $$;
revoke all on function private.eva_billing_nonpayment_event(uuid, uuid, uuid, text, jsonb)
  from public, anon, authenticated, service_role;

-- Cancela um contrato por falta de pagamento. O chamador já decidiu; aqui tudo é rechecado com
-- o contrato travado. Devolve o registro da ação (status DONE ou REVIEW) ou nulo se não agiu.
create function private.eva_billing_nonpayment_cancel(p_empresa uuid, p_contract uuid, p_installment uuid,
  p_kind text, p_days integer, p_at timestamptz)
returns private.eva_billing_nonpayment_actions
language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions;
  i private.eva_finance_accepted_sale_checkout_intents; n public.eva_finance_installments;
  a private.eva_billing_nonpayment_actions; x private.eva_finance_contract_cancellations;
  q jsonb; v_signal text; v_pending boolean; v_event uuid; v_before text; v_cut integer;
  v_id uuid := gen_random_uuid();
begin
  if p_empresa is null or p_contract is null or p_installment is null or p_at is null
     or p_kind not in ('NEW_PURCHASE_CANCEL','CANCEL') then
    raise exception 'billing_nonpayment_invalid_input' using errcode='22023';
  end if;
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
  insert into private.eva_finance_contract_cancellations(id, empresa_id, contract_id, requested_by_user_id, channel,
    cancelled_at, access_until, as_of_date, billing_mode, fidelity_starts_on, fidelity_ends_on, months_used,
    remaining_months, monthly_amount_cents, fine_bps, fine_cents, fine_reason, fine_installment_id, quote_sha256,
    terms_version_id, provider_cancellation_pending, fee_waived, cancel_reason)
  values (v_id, p_empresa, c.id, '00000000-0000-0000-0000-000000000000', 'SISTEMA_INADIMPLENCIA',
    now(), now(), (q->>'asOf')::date, c.billing_mode, c.fidelity_starts_on, c.fidelity_ends_on,
    (q->>'monthsUsed')::integer, (q->>'remainingMonths')::integer, c.monthly_amount_cents, 3000, 0, 'NONPAYMENT', null,
    q->>'quoteSha256', c.terms_version_id, v_pending, false,
    pg_catalog.format('Falta de pagamento: parcela de %s em aberto há %s dias (%s).',
      pg_catalog.to_char(n.due_date, 'DD/MM/YYYY'), p_days,
      case p_kind when 'NEW_PURCHASE_CANCEL' then 'compra nova' else 'mensalidade' end))
  returning * into x;

  update private.eva_patient_plan_subscriptions set status = 'CANCELLED', version = version + 1, updated_at = now()
   where id = s.id;
  update public.eva_finance_contracts set status = 'cancelled', cancelled_at = coalesce(cancelled_at, x.cancelled_at),
    cancellation_reason = coalesce(cancellation_reason, 'NONPAYMENT'), updated_at = now()
   where id = c.id;
  update public.eva_client_relationships set status = 'ENDED', valid_until = x.access_until
   where empresa_id = c.empresa_id and product_id = s.product_id and responsible_client_id = c.source_lead_id
     and relationship_type = 'DEPENDENT' and status = 'ACTIVE' and metadata->>'patientPlanContractId' = c.id::text;
  v_cut := private.eva_billing_nonpayment_cut_pa(c.id);
  perform private.eva_patient_plan_subscription_record(s.id, 'cancelled', jsonb_build_object(
    'providerCancellationPending', x.provider_cancellation_pending, 'cancellationId', x.id, 'fineCents', 0,
    'accessUntil', x.access_until, 'channel', 'SISTEMA_INADIMPLENCIA'));

  v_event := private.eva_billing_nonpayment_event(p_empresa, s.product_id, c.id, 'billing.nonpayment.cancelled',
    jsonb_build_object('kind', p_kind, 'installment_id', n.id, 'due_date', n.due_date, 'days_overdue', p_days,
      'cancellation_id', x.id, 'subscription_id', s.id, 'intent_id', s.intent_id, 'client_id', c.source_lead_id,
      'provider_cancellation_pending', x.provider_cancellation_pending, 'pa_cut', v_cut,
      -- Multa que a regra de fidelidade daria: não é cobrada; fica para o financeiro decidir.
      'fidelity_fine_cents_not_charged', coalesce((q->>'fineCents')::bigint, 0), 'fidelity_fine_reason', q->>'fineReason'));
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

-- ── 5. Uma rodada por empresa (aplica ou só lista) ───────────────────────────────────────
create function private.eva_billing_nonpayment_run(p_empresa uuid, p_at timestamptz, p_dry_run boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_rules jsonb; v_new integer; v_suspend integer; v_cancel integer;
  v_flag boolean;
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
  v_rules := private.eva_billing_nonpayment_rules(p_empresa);
  v_new := (v_rules->>'newPurchaseCancelDays')::integer;
  v_suspend := (v_rules->>'suspendDays')::integer;
  v_cancel := (v_rules->>'cancelDays')::integer;
  if not p_dry_run then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-billing-nonpayment:'||p_empresa::text, 0));
  end if;

  -- Suspensões encerradas: a parcela que suspendeu foi paga e nada mais passou do prazo.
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
             and (b.ever_paid or n.id = b.first_installment_id)
           order by n.due_date, n.installment_number, n.id
           limit 1) n on true
    )
    select pk.* from pick pk
     where (not pk.ever_paid and pk.days_overdue > v_new)
        or (pk.ever_paid and pk.contract_status = 'active' and pk.days_overdue > v_suspend)
     order by pk.due_date, pk.contract_id
  loop
    v_kind := case when not r.ever_paid then 'NEW_PURCHASE_CANCEL'
                   when r.days_overdue > v_cancel then 'CANCEL' else 'SUSPEND' end;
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
        v_cut := private.eva_billing_nonpayment_cut_pa(r.contract_id);
        v_event := private.eva_billing_nonpayment_event(p_empresa, r.product_id, r.contract_id, 'billing.nonpayment.suspended',
          jsonb_build_object('installment_id', r.installment_id, 'due_date', r.due_date, 'days_overdue', r.days_overdue,
            'cancel_on', r.due_date + v_cancel + 1, 'pa_cut', v_cut, 'action_id', a.id, 'client_id', v_client));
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

-- ── 6. Agendador (service_role) ──────────────────────────────────────────────────────────
-- Aplica só nas empresas com a flag ligada. p_dry_run=true lista, sem gravar, em toda empresa
-- que tem plano do paciente (para conferir antes de ligar).
create function public.eva_billing_nonpayment_tick(p_limit integer default 20, p_at timestamptz default now(),
  p_dry_run boolean default false)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare e record; v_done jsonb := '[]'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_limit is null or p_limit not between 1 and 200 or p_at is null or p_dry_run is null then
    raise exception 'billing_nonpayment_invalid_input' using errcode='22023';
  end if;
  for e in
    select ce.id from public.crm_empresas ce
     where (case when p_dry_run
              then exists (select 1 from private.eva_patient_plan_subscriptions s where s.empresa_id = ce.id)
              else private.eva_chips_flag(ce.id, 'eva.cobranca_cancelamento_automatico') end)
     order by ce.id
     limit p_limit
  loop
    v_done := v_done || jsonb_build_array(private.eva_billing_nonpayment_run(e.id, p_at, p_dry_run));
  end loop;
  return jsonb_build_object('processed', v_done, 'dryRun', p_dry_run, 'externalEffects', false);
end; $$;
revoke all on function public.eva_billing_nonpayment_tick(integer, timestamptz, boolean) from public, anon, authenticated;
grant execute on function public.eva_billing_nonpayment_tick(integer, timestamptz, boolean) to service_role;
comment on function public.eva_billing_nonpayment_tick(integer, timestamptz, boolean) is
  'Cobrança: suspende e cancela por falta de pagamento nas empresas com eva.cobranca_cancelamento_automatico ligada. Só service_role; não chama o Asaas (o cancelamento da assinatura vai para a fila do asaas-payment-inbox-worker) nem envia mensagem.';

-- ── 7. Diretoria: prazos e prévia ────────────────────────────────────────────────────────
create function public.eva_billing_nonpayment_rules_get(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  return private.eva_billing_nonpayment_rules(p_empresa)
    || jsonb_build_object('enabled', private.eva_chips_flag(p_empresa, 'eva.cobranca_cancelamento_automatico'));
end $$;

create function public.eva_billing_nonpayment_rules_set(p_empresa uuid, p_new_purchase_cancel_days integer,
  p_suspend_days integer, p_cancel_days integer, p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid := private.eva_patient_principal_assert(p_empresa); v_before jsonb;
begin
  if p_new_purchase_cancel_days is null or p_new_purchase_cancel_days not between 1 and 60
     or p_suspend_days is null or p_suspend_days not between 1 and 90
     or p_cancel_days is null or p_cancel_days not between 2 and 180 or p_suspend_days >= p_cancel_days then
    raise exception 'billing_nonpayment_rules_invalid' using errcode='22023';
  end if;
  if length(btrim(coalesce(p_reason, ''))) not between 3 and 500 then
    raise exception 'billing_nonpayment_rules_reason_required' using errcode='22023';
  end if;
  v_before := private.eva_billing_nonpayment_rules(p_empresa);
  insert into private.eva_billing_nonpayment_settings(empresa_id, new_purchase_cancel_days, suspend_days, cancel_days,
    reason, updated_by_user_id, updated_at)
  values (p_empresa, p_new_purchase_cancel_days, p_suspend_days, p_cancel_days, btrim(p_reason), auth.uid(), now())
  on conflict (empresa_id) do update set new_purchase_cancel_days = excluded.new_purchase_cancel_days,
    suspend_days = excluded.suspend_days, cancel_days = excluded.cancel_days, reason = excluded.reason,
    updated_by_user_id = excluded.updated_by_user_id, updated_at = now();
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa, v_product, 'finance.billing_rules', p_empresa, 'billing.nonpayment.rules_changed', 'BILLING_NONPAYMENT',
    jsonb_build_object('before', v_before, 'after', private.eva_billing_nonpayment_rules(p_empresa), 'reason', btrim(p_reason),
      'externalEffects', false), auth.uid());
  return private.eva_billing_nonpayment_rules(p_empresa) || jsonb_build_object('ok', true, 'externalEffects', false);
end $$;

-- Prévia do que seria feito agora, sem gravar nada (funciona com a flag desligada).
create function public.eva_billing_nonpayment_preview(p_empresa uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  return private.eva_billing_nonpayment_run(p_empresa, now(), true);
end $$;

revoke all on function public.eva_billing_nonpayment_rules_get(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_nonpayment_rules_get(uuid) to authenticated;
revoke all on function public.eva_billing_nonpayment_rules_set(uuid, integer, integer, integer, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_nonpayment_rules_set(uuid, integer, integer, integer, text) to authenticated;
revoke all on function public.eva_billing_nonpayment_preview(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_billing_nonpayment_preview(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
