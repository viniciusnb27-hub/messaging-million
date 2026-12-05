-- Trem 47, frente F1 (29/10, dono): caixa de eventos do Asaas sem evento preso e assinatura
-- órfã casada pela venda (C6 e C8 do escopo do MVP; desenho em docs/eva-financeiro-unico.md).
--
-- O que já existia e continua igual: a caixa do Asaas (private.eva_finance_asaas_event_inbox),
-- o processador canônico (public.eva_finance_asaas_payment_inbox_process, com as regras de baixa,
-- recibo, estorno e direito clínico) e o seletor do escopo da MobiMedical
-- (public.eva_finance_asaas_payment_inbox_process_scoped). A conta de cobrança por CNPJ
-- (private.eva_billing_accounts, 20261023130600) e a caixa de eventos de produto
-- (private.eva_event_inbox, 20261023130700) também já estão no banco.
--
-- O que entra aqui (funções novas; nada roda até a migration 20261031230400 ligar os passos no
-- seletor do escopo, e cada passo só age com a flag da empresa ligada):
--   1. Status IGNORED na caixa do Asaas: evento informativo (categoria OBSERVE: PAYMENT_CREATED,
--      PAYMENT_OVERDUE, PAYMENT_DELETED, visualizações) que o processador já registrou. RESTORED e
--      UPDATED seguem HELD com alerta; recusas do cartão (CAPTURE_REFUSED, RISK_ANALYSIS) seguem
--      HELD na caixa para o tick da F10. Os demais informativos
--      (período da assinatura, parcela vencida) deixa de ficar HELD "para revisão" para sempre.
--      Flag eva.asaas_eventos_informativos. OVERDUE/DELETED só saem depois de a marcação da
--      parcela (eva_finance_asaas_installment_events_apply) ter lido o evento; essa função passa a
--      ler também IGNORED. Pagamento (RECEIVED/CONFIRMED) e estorno nunca viram IGNORED.
--   2. Assinatura órfã (C8): evento de uma assinatura que a EVA não reconhece (o checkout falhou
--      depois de o Asaas criar a assinatura, caso sub_1b9sww5by67vwvgp) é casado pelo
--      externalReference exato da venda (eva_sale:<contrato>:...). Só casa quando TUDO confere:
--      mesma empresa, mesmo produto do escopo, mesma conta (accountRef do servidor), assinatura
--      EVA UNKNOWN sem id do Asaas, intent UNKNOWN, contrato da referência, valor igual e
--      contrato não cancelado. Então grava provider_subscription_id, provider_customer_id e
--      account_ref (o mesmo que o checkout grava, comando 'unknown' com subscriptionId) e o evento
--      segue o fluxo normal no mesmo ciclo do worker. Flag eva.asaas_assinatura_orfa.
--   3. Espera crescente, falha visível e reprocessar: evento órfão que não casa espera 1, 2, 4...
--      minutos (até 6 h) em private.eva_finance_asaas_inbox_waits; depois de 7 dias ou 40
--      tentativas vira DEAD com alerta ERROR (asaas_evento_orfao) em eva_data_quality_issues. A
--      Diretoria lista (eva_finance_asaas_event_waits) e manda reprocessar
--      (eva_finance_asaas_event_retry, com motivo e evento no ledger). PROCESSED nunca volta.
--   4. Alerta de cobrança travada: private.eva_cobranca_travada grava uma vez a issue cobranca_travada
--      e o evento cobranca.travada (para a F14 avisar o C-level): órfão DEAD, revisão do cancelamento
--      automático e pagamento HELD que pede uma pessoa (este atrás de eva.asaas_eventos_informativos).
--
-- Nenhum provedor é chamado; nenhum dinheiro é baixado aqui (a baixa continua só no processador
-- canônico). Isolamento: todo passo recebe empresa, produto e conta do seletor do escopo, que já
-- valida a MobiMedical; nenhum dado do payload escolhe a empresa.
--
-- SECURITY DEFINER (justificativa): leem e gravam o schema private (caixa, assinaturas, esperas),
-- sem grant para nenhum papel da API; search_path vazio. As duas RPCs públicas são só da
-- Diretoria (private.eva_patient_principal_assert), com EXECUTE só para authenticated. Os helpers
-- private não têm EXECUTE para nenhum papel da API. Migration só aditiva: tabela e funções
-- novas, uma checagem ampliada (valor novo) e uma linha trocada na leitura de eventos vencidos.
begin;

-- ── 0. Flags (nascem desligadas, por empresa) ───────────────────────────────────────────
-- dono: a Diretoria liga eva.asaas_eventos_informativos por empresa depois de conferir a caixa.
-- dono: a Diretoria liga eva.asaas_assinatura_orfa por empresa (resolve o caso sub_1b9sww5by67vwvgp).
insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.asaas_eventos_informativos', false, '{}'::jsonb),
  ('eva.asaas_assinatura_orfa', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- ── 1. Status IGNORED (ampliação: os quatro valores antigos continuam) ─────────────────────
alter table private.eva_finance_asaas_event_inbox
  drop constraint if exists eva_finance_asaas_event_inbox_status_check,
  add constraint eva_finance_asaas_event_inbox_status_check
    check (status in ('PENDING_PROCESSING','PROCESSING','PROCESSED','HELD','IGNORED'));

-- A marcação de parcela vencida/apagada também lê o evento IGNORED (mesma regra de "já lido").
do $patch$
declare v_def text; v_old text := $o$ib.status in ('HELD','PROCESSED')$o$;
begin
  v_def := pg_catalog.pg_get_functiondef('public.eva_finance_asaas_installment_events_apply(uuid,integer)'::regprocedure);
  if strpos(v_def, v_old) = 0 or strpos(substr(v_def, strpos(v_def, v_old) + length(v_old)), v_old) > 0 then
    raise exception 'asaas_installment_events_definition_mismatch';
  end if;
  execute replace(v_def, v_old, $n$ib.status in ('HELD','PROCESSED','IGNORED')$n$);
end;
$patch$;

-- ── 2. Esperas (evento órfão) ─────────────────────────────────────────────────────────────
create table if not exists private.eva_finance_asaas_inbox_waits (
  inbox_id uuid primary key references private.eva_finance_asaas_event_inbox(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  account_ref text not null,
  kind text not null default 'ORPHAN_SUBSCRIPTION' check (kind in ('ORPHAN_SUBSCRIPTION')),
  status text not null default 'WAITING' check (status in ('WAITING','RESOLVED','DEAD')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  last_reason text check (last_reason is null or last_reason ~ '^[a-z0-9_]{1,80}$'),
  subscription_id uuid references private.eva_patient_plan_subscriptions(id) on delete restrict,
  first_seen_at timestamptz not null default now(),
  resolved_at timestamptz,
  updated_at timestamptz not null default now(),
  check ((status = 'RESOLVED') = (resolved_at is not null))
);
create index if not exists eva_finance_asaas_inbox_waits_due_idx
  on private.eva_finance_asaas_inbox_waits(empresa_id, account_ref, next_attempt_at) where status = 'WAITING';
alter table private.eva_finance_asaas_inbox_waits enable row level security;
drop policy if exists eva_finance_asaas_inbox_waits_no_direct_access on private.eva_finance_asaas_inbox_waits;
create policy eva_finance_asaas_inbox_waits_no_direct_access on private.eva_finance_asaas_inbox_waits
  for all using (false) with check (false);
revoke all on private.eva_finance_asaas_inbox_waits from public, anon, authenticated, service_role;

-- ── 2b. Alerta de cobrança travada (evento único para a F14 e o /sistema/saude) ───────────
-- Um alerta por item travado: issue cobranca_travada (ERROR) em eva_data_quality_issues e evento
-- cobranca.travada no eva_event_ledger, só na primeira vez (o unique da issue faz a idempotência).
-- Sem mensagem a ninguém: quem avisa é a F14, lendo o evento.
create function private.eva_cobranca_travada(p_empresa uuid, p_product uuid, p_entity_type text, p_entity uuid,
  p_motivo text, p_evidence jsonb)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
  if p_empresa is null or p_entity is null or coalesce(p_motivo, '') !~ '^[a-z0-9_]{1,80}$' then
    raise exception 'cobranca_travada_invalid_input' using errcode='22023';
  end if;
  insert into public.eva_data_quality_issues(empresa_id, product_id, entity_type, entity_id, issue_code, severity, evidence)
  values (p_empresa, p_product, p_entity_type, p_entity, 'cobranca_travada', 'ERROR',
    coalesce(p_evidence, '{}'::jsonb) || jsonb_build_object('motivo', p_motivo, 'externalEffects', false))
  on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing
  returning id into v_id;
  if v_id is null then return false; end if;
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (p_empresa, p_product, p_entity_type, p_entity, 'cobranca.travada', 'FINANCE_CONTROL',
    jsonb_build_object('motivo', p_motivo, 'issueId', v_id, 'patientMessage', false, 'externalEffects', false));
  return true;
end; $$;
revoke all on function private.eva_cobranca_travada(uuid, uuid, text, uuid, text, jsonb)
  from public, anon, authenticated, service_role;

-- Evento de pagamento parado num HELD que pede uma pessoa (dinheiro pode ter chegado).
create function private.eva_finance_asaas_inbox_stuck_alerts(p_empresa uuid, p_product uuid, p_account_ref text)
returns integer language plpgsql security definer set search_path='' as $$
declare r record; v_count integer := 0;
begin
  for r in
    select i.id, i.hold_reason, i.normalized_event->>'eventType' as event_type, i.normalized_event->>'paymentId' as payment_id
      from private.eva_finance_asaas_event_inbox i
     where i.empresa_id = p_empresa and i.account_ref = p_account_ref and i.status = 'HELD'
       and (i.hold_reason like 'processing_failed_%' or i.hold_reason in ('canonical_correlation_missing_or_mismatched',
         'commercial_correlation_not_receivable', 'amount_exceeds_installment_balance', 'partial_receipt_requires_reconciliation',
         'payment_identity_conflict', 'tax_policy_or_provider_net_missing', 'received_after_cancellation_refund_required',
         'refund_requires_verified_full_receipt')
         -- Cobrança restaurada ou alterada no Asaas: uma pessoa confere a parcela.
         or (i.hold_reason = 'event_not_payment_received'
             and i.normalized_event->>'eventType' in ('PAYMENT_RESTORED', 'PAYMENT_UPDATED')))
     order by i.received_at limit 100
  loop
    if private.eva_cobranca_travada(p_empresa, p_product, 'finance.asaas_event_inbox', r.id, 'evento_asaas_retido',
        jsonb_build_object('holdReason', r.hold_reason, 'eventType', r.event_type, 'paymentId', r.payment_id)) then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end; $$;
revoke all on function private.eva_finance_asaas_inbox_stuck_alerts(uuid, uuid, text)
  from public, anon, authenticated, service_role;

-- ── 3. C8: casar a assinatura órfã pela venda ─────────────────────────────────────────────
-- Devolve 'adopted' ou o motivo de não casar. Nunca baixa pagamento; nunca escolhe empresa,
-- produto ou conta pelo payload (vêm do escopo do servidor).
create function private.eva_finance_asaas_orphan_adopt(p_inbox_id uuid, p_empresa uuid, p_product uuid,
  p_account_ref text)
returns text language plpgsql security definer set search_path='' as $$
declare i private.eva_finance_asaas_event_inbox; s private.eva_patient_plan_subscriptions;
  it private.eva_finance_accepted_sale_checkout_intents; c public.eva_finance_contracts;
  v_ref text; v_contract uuid; v_sub text; v_customer text; v_amount bigint;
begin
  if p_inbox_id is null or p_empresa is null or p_product is null or p_account_ref is null then
    raise exception 'asaas_orphan_invalid_input' using errcode='22023';
  end if;
  select * into i from private.eva_finance_asaas_event_inbox
   where id = p_inbox_id and empresa_id = p_empresa and account_ref = p_account_ref for update;
  if i.id is null then return 'inbox_not_found'; end if;
  if i.status not in ('PENDING_PROCESSING','HELD')
     or (i.status = 'HELD' and i.hold_reason is distinct from 'canonical_subscription_missing') then
    return 'inbox_not_waiting';
  end if;
  v_sub := i.normalized_event->>'subscriptionId';
  v_customer := i.normalized_event->>'customerId';
  v_ref := i.normalized_event->>'externalReference';
  if v_sub is null or v_customer is null or v_ref is null then return 'event_without_subscription'; end if;
  -- Já existe assinatura EVA com esse id no Asaas: não é órfã (o processador cuida).
  if exists (select 1 from private.eva_patient_plan_subscriptions x
              where x.account_ref = i.account_ref and x.provider_subscription_id = v_sub) then
    return 'subscription_already_known';
  end if;
  if v_ref !~ '^eva_sale:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:' then
    return 'external_reference_not_eva_sale';
  end if;
  v_contract := substr(v_ref, 10, 36)::uuid;
  begin
    v_amount := (i.normalized_event->>'grossAmountCents')::bigint;
  exception when others then
    return 'amount_invalid';
  end;
  select * into s from private.eva_patient_plan_subscriptions
   where external_reference = v_ref and empresa_id = p_empresa for update;
  if s.id is null then return 'sale_not_found'; end if;
  if s.contract_id is distinct from v_contract then return 'contract_mismatch'; end if;
  if s.product_id is distinct from p_product then return 'product_mismatch'; end if;
  if s.provider_subscription_id is not null then return 'subscription_mapped_elsewhere'; end if;
  if s.status <> 'UNKNOWN' then return 'subscription_not_unknown'; end if;
  if s.amount_cents is distinct from v_amount then return 'amount_mismatch'; end if;
  select * into it from private.eva_finance_accepted_sale_checkout_intents
   where id = s.intent_id and empresa_id = p_empresa;
  if it.status is distinct from 'UNKNOWN' then return 'intent_not_unknown'; end if;
  select * into c from public.eva_finance_contracts where id = s.contract_id and empresa_id = p_empresa for update;
  if c.id is null or c.cancelled_at is not null or c.status not in ('draft','active') then return 'contract_closed'; end if;

  -- Mesmo efeito do checkout que recebeu o id da assinatura sem a 1ª cobrança ('unknown').
  update private.eva_patient_plan_subscriptions
     set provider_subscription_id = v_sub, provider_customer_id = v_customer, account_ref = i.account_ref,
         version = version + 1, updated_at = now()
   where id = s.id and provider_subscription_id is null;
  perform private.eva_patient_plan_subscription_record(s.id, 'mapped', jsonb_build_object(
    'subscriptionId', v_sub, 'accountRef', i.account_ref, 'customerId', v_customer,
    'source', 'asaas_orphan_adoption', 'inboxId', i.id));
  update public.eva_finance_contracts set status = 'active', starts_at = coalesce(starts_at, s.first_due_date),
    updated_at = now() where id = c.id and status = 'draft';
  -- Evento parado por falta da assinatura volta para a fila: o processador baixa com as regras de sempre.
  update private.eva_finance_asaas_event_inbox set status = 'PENDING_PROCESSING', hold_reason = null
   where empresa_id = p_empresa and account_ref = i.account_ref and status = 'HELD'
     and hold_reason = 'canonical_subscription_missing' and normalized_event->>'subscriptionId' = v_sub;
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (p_empresa, s.product_id, 'finance.contract', s.contract_id, 'finance.asaas.orphan_subscription_adopted',
    'FINANCE_CONTROL', jsonb_build_object('subscriptionId', s.id, 'providerSubscriptionId', v_sub,
      'inboxId', i.id, 'externalEffects', false));
  return 'adopted';
end; $$;
revoke all on function private.eva_finance_asaas_orphan_adopt(uuid, uuid, uuid, text)
  from public, anon, authenticated, service_role;

-- Uma rodada: eventos da conta que nenhuma assinatura EVA reconhece. Espera crescente por evento.
create function private.eva_finance_asaas_orphans_run(p_empresa uuid, p_product uuid, p_account_ref text,
  p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r record; v_reason text; w private.eva_finance_asaas_inbox_waits;
  v_adopted integer := 0; v_waiting integer := 0; v_dead integer := 0;
begin
  if p_empresa is null or p_product is null or p_account_ref is null or p_limit is null or p_limit not between 1 and 100 then
    raise exception 'asaas_orphan_invalid_input' using errcode='22023';
  end if;
  if not private.eva_chips_flag(p_empresa, 'eva.asaas_assinatura_orfa') then
    return jsonb_build_object('reason', 'flag_off', 'externalEffects', false);
  end if;
  for r in
    select i.id, i.received_at from private.eva_finance_asaas_event_inbox i
     where i.empresa_id = p_empresa and i.account_ref = p_account_ref
       and (i.status = 'PENDING_PROCESSING' or (i.status = 'HELD' and i.hold_reason = 'canonical_subscription_missing'))
       and i.normalized_event ? 'subscriptionId'
       and not exists (select 1 from private.eva_patient_plan_subscriptions s
                        where s.account_ref = i.account_ref and s.provider_subscription_id = i.normalized_event->>'subscriptionId')
       and not exists (select 1 from private.eva_finance_asaas_payment_correlations k
                        where k.account_ref = i.account_ref and k.provider_payment_id = i.normalized_event->>'paymentId')
       and not exists (select 1 from private.eva_finance_asaas_inbox_waits x
                        where x.inbox_id = i.id and (x.status <> 'WAITING' or x.next_attempt_at > now()))
     order by i.received_at, i.id
     limit p_limit
  loop
    v_reason := private.eva_finance_asaas_orphan_adopt(r.id, p_empresa, p_product, p_account_ref);
    if v_reason = 'adopted' then
      insert into private.eva_finance_asaas_inbox_waits(inbox_id, empresa_id, account_ref, status, attempts, last_reason,
        subscription_id, resolved_at)
      values (r.id, p_empresa, p_account_ref, 'RESOLVED', 1, 'adopted',
        (select s.id from private.eva_patient_plan_subscriptions s join private.eva_finance_asaas_event_inbox i
            on i.id = r.id and s.account_ref = i.account_ref and s.provider_subscription_id = i.normalized_event->>'subscriptionId'),
        now())
      on conflict (inbox_id) do update set status = 'RESOLVED', attempts = private.eva_finance_asaas_inbox_waits.attempts + 1,
        last_reason = 'adopted', subscription_id = excluded.subscription_id, resolved_at = now(), updated_at = now();
      v_adopted := v_adopted + 1;
      continue;
    end if;
    -- Outro evento da mesma assinatura já casou nesta rodada: o processador cuida deste.
    if v_reason in ('subscription_already_known', 'inbox_not_waiting') then
      update private.eva_finance_asaas_inbox_waits set status = 'RESOLVED', last_reason = v_reason,
        resolved_at = now(), updated_at = now()
       where inbox_id = r.id and status = 'WAITING';
      continue;
    end if;
    insert into private.eva_finance_asaas_inbox_waits(inbox_id, empresa_id, account_ref, attempts, last_reason, next_attempt_at)
    values (r.id, p_empresa, p_account_ref, 1, v_reason, now() + interval '1 minute')
    on conflict (inbox_id) do update set attempts = private.eva_finance_asaas_inbox_waits.attempts + 1,
      last_reason = excluded.last_reason,
      next_attempt_at = now() + least(interval '6 hours',
        interval '1 minute' * power(2, least(private.eva_finance_asaas_inbox_waits.attempts, 9))),
      updated_at = now()
    returning * into w;
    if w.attempts >= 40 or r.received_at < now() - interval '7 days' then
      update private.eva_finance_asaas_inbox_waits set status = 'DEAD', updated_at = now() where inbox_id = r.id;
      insert into public.eva_data_quality_issues(empresa_id, product_id, entity_type, entity_id, issue_code, severity, evidence)
      values (p_empresa, p_product, 'finance.asaas_event_inbox', r.id, 'asaas_evento_orfao', 'ERROR',
        jsonb_build_object('inboxId', r.id, 'reason', v_reason, 'attempts', w.attempts, 'externalEffects', false,
          'action', 'Evento do Asaas de uma assinatura que a EVA não reconhece. Conferir a venda e reprocessar.'))
      on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing;
      perform private.eva_cobranca_travada(p_empresa, p_product, 'finance.asaas_event_inbox', r.id, 'assinatura_orfa',
        jsonb_build_object('reason', v_reason, 'attempts', w.attempts));
      v_dead := v_dead + 1;
    else
      v_waiting := v_waiting + 1;
    end if;
  end loop;
  return jsonb_build_object('adopted', v_adopted, 'waiting', v_waiting, 'dead', v_dead, 'externalEffects', false);
end; $$;
revoke all on function private.eva_finance_asaas_orphans_run(uuid, uuid, text, integer)
  from public, anon, authenticated, service_role;

-- ── 4. C6: evento informativo já registrado sai do HELD ────────────────────────────────────
create function private.eva_finance_asaas_inbox_informational(p_empresa uuid, p_account_ref text, p_limit integer)
returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
  if p_empresa is null or p_account_ref is null or p_limit is null or p_limit not between 1 and 500 then
    raise exception 'asaas_informational_invalid_input' using errcode='22023';
  end if;
  if not private.eva_chips_flag(p_empresa, 'eva.asaas_eventos_informativos') then return 0; end if;
  with candidates as (
    select i.id from private.eva_finance_asaas_event_inbox i
     where i.empresa_id = p_empresa and i.account_ref = p_account_ref and i.status = 'HELD'
       and i.hold_reason in ('event_not_payment_received', 'subscription_state_recorded_no_financial_posting')
       and i.normalized_event->>'category' = 'OBSERVE'
       -- RESTORED e UPDATED ficam fora: podem reabrir a cobrança ou trocar valor/vencimento; seguem
       -- HELD e viram alerta de cobrança travada (eva_finance_asaas_inbox_stuck_alerts).
       and i.normalized_event->>'eventType' in ('PAYMENT_CREATED', 'PAYMENT_OVERDUE',
         'PAYMENT_DELETED', 'PAYMENT_BANK_SLIP_VIEWED', 'PAYMENT_CHECKOUT_VIEWED')
       -- Vencida/apagada: só depois de a marcação da parcela ter lido o evento.
       and (i.normalized_event->>'eventType' not in ('PAYMENT_OVERDUE', 'PAYMENT_DELETED')
            or exists (select 1 from private.eva_finance_asaas_installment_events e where e.inbox_id = i.id))
     order by i.received_at, i.id
     for update of i skip locked
     limit p_limit
  )
  update private.eva_finance_asaas_event_inbox i
     set status = 'IGNORED', hold_reason = 'informational:' || i.hold_reason, processed_at = now()
    from candidates where i.id = candidates.id;
  get diagnostics v_count = row_count;
  return v_count;
end; $$;
revoke all on function private.eva_finance_asaas_inbox_informational(uuid, text, integer)
  from public, anon, authenticated, service_role;

-- ── 5. Diretoria: ver e reprocessar ───────────────────────────────────────────────────────
create function public.eva_finance_asaas_event_waits(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  perform private.eva_patient_principal_assert(p_empresa);
  if not (private.eva_chips_flag(p_empresa, 'eva.asaas_eventos_informativos')
          or private.eva_chips_flag(p_empresa, 'eva.asaas_assinatura_orfa')) then
    raise exception 'asaas_event_inbox_flag_off' using errcode='55000';
  end if;
  return jsonb_build_object(
    'byStatus', coalesce((select jsonb_agg(jsonb_build_object('status', s.status, 'holdReason', s.hold_reason,
        'count', s.n, 'oldestReceivedAt', s.oldest) order by s.status, s.hold_reason)
      from (select i.status, i.hold_reason, count(*) as n, min(i.received_at) as oldest
              from private.eva_finance_asaas_event_inbox i where i.empresa_id = p_empresa
               and i.status in ('PENDING_PROCESSING', 'HELD', 'IGNORED')
             group by i.status, i.hold_reason) s), '[]'::jsonb),
    'orphans', coalesce((select jsonb_agg(jsonb_build_object('inboxId', w.inbox_id, 'status', w.status,
        'attempts', w.attempts, 'lastReason', w.last_reason, 'nextAttemptAt', w.next_attempt_at,
        'eventType', i.normalized_event->>'eventType', 'receivedAt', i.received_at) order by i.received_at desc)
      from (select * from private.eva_finance_asaas_inbox_waits x where x.empresa_id = p_empresa
             and x.status in ('WAITING', 'DEAD') order by x.first_seen_at desc limit 50) w
      join private.eva_finance_asaas_event_inbox i on i.id = w.inbox_id), '[]'::jsonb),
    'externalEffects', false);
end; $$;

create function public.eva_finance_asaas_event_retry(p_empresa uuid, p_ids uuid[], p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid := private.eva_patient_principal_assert(p_empresa); v_events integer; v_waits integer;
begin
  if not (private.eva_chips_flag(p_empresa, 'eva.asaas_eventos_informativos')
          or private.eva_chips_flag(p_empresa, 'eva.asaas_assinatura_orfa')) then
    raise exception 'asaas_event_inbox_flag_off' using errcode='55000';
  end if;
  if p_ids is null or cardinality(p_ids) not between 1 and 200 or length(btrim(coalesce(p_reason, ''))) not between 3 and 500 then
    raise exception 'asaas_event_retry_invalid' using errcode='22023';
  end if;
  update private.eva_finance_asaas_inbox_waits set status = 'WAITING', attempts = 0, next_attempt_at = now(),
    resolved_at = null, updated_at = now()
   where empresa_id = p_empresa and inbox_id = any(p_ids) and status in ('WAITING', 'DEAD');
  get diagnostics v_waits = row_count;
  -- Só HELD e IGNORED voltam; PROCESSED nunca é baixado duas vezes.
  update private.eva_finance_asaas_event_inbox set status = 'PENDING_PROCESSING', hold_reason = null, processed_at = null
   where empresa_id = p_empresa and id = any(p_ids) and status in ('HELD', 'IGNORED');
  get diagnostics v_events = row_count;
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa, v_product, 'finance.asaas_event_inbox', p_empresa, 'finance.asaas.events_retried', 'FINANCE_CONTROL',
    jsonb_build_object('ids', to_jsonb(p_ids), 'events', v_events, 'waits', v_waits, 'reason', btrim(p_reason),
      'externalEffects', false), auth.uid());
  return jsonb_build_object('events', v_events, 'waits', v_waits, 'externalEffects', false);
end; $$;

revoke all on function public.eva_finance_asaas_event_waits(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_finance_asaas_event_waits(uuid) to authenticated;
revoke all on function public.eva_finance_asaas_event_retry(uuid, uuid[], text) from public, anon, authenticated, service_role;
grant execute on function public.eva_finance_asaas_event_retry(uuid, uuid[], text) to authenticated;

notify pgrst, 'reload schema';
commit;
