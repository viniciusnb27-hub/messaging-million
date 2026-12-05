-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170002_asaas_webhook_inbox.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- Frente 2: webhook do Asaas no EVA Flow.
--
-- Modelo da EVA principal (supabase/migrations/20260905005132_eva_finance_asaas_event_inbox.sql):
-- evidência durável e idempotente pelo id do evento, gravada pelo webhook com
-- service_role e processada depois, de forma assíncrona, pelo integration-worker.
--
-- A baixa usa o mesmo caminho o gateway manual: command_record_asset_payment para
-- parcelas de veículo/imóvel e command_record_universal_payment (com alocação
-- em cascata) para recebíveis universais. Valor pago acima do saldo vira
-- encargo (multa e mora) antes da baixa. Estorno, exclusão e atraso seguem a
-- EVA: estorno só reverte recebimento integral verificado, exclusão nunca
-- desfaz pagamento e atraso nunca desfaz quitação.
--
-- Depende do contrato da frente 3 (migration 202610170001), pelos wrappers
-- públicos só para service_role (com fallback para gestor_private.*):
-- gestor.asaas_credentials_for(uuid) -> {apiKey, webhookToken, environment} | null;
-- gestor.mark_asaas_webhook_configured(uuid).
--
-- Resolução do externalReference flow:<org>:<id> (frente 4): <id> é a parcela
-- (receivable_installments); senão, a obrigação universal (receivable_obligations);
-- senão, a cobrança por charges.external_id = payment.id. Tudo dentro da org.
begin;

create table if not exists gestor.asaas_webhook_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  event_id text not null check (length(event_id) between 1 and 255),
  event_type text not null check (event_type ~ '^PAYMENT_[A-Z0-9_]+$'),
  category text not null
    check (category in (
      'PAYMENT', 'REVERSAL', 'CHARGEBACK', 'REVIEW', 'OVERDUE', 'CANCELLED', 'RESTORED', 'OBSERVE'
    )),
  payment_id text not null check (length(payment_id) between 1 and 255),
  payment_status text not null,
  receivable_id uuid not null,
  value_cents bigint not null check (value_cents >= 0),
  normalized_event jsonb not null,
  integration_inbox_id uuid references gestor.integration_inbox(id),
  status text not null default 'RECEIVED'
    check (status in ('RECEIVED', 'PROCESSED', 'HELD', 'IGNORED')),
  outcome text,
  hold_reason text,
  charge_id uuid references gestor.charges(id),
  payment_transaction_id uuid references gestor.payment_transactions(id),
  late_fee_cents bigint not null default 0 check (late_fee_cents >= 0),
  interest_cents bigint not null default 0 check (interest_cents >= 0),
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  received_at timestamptz not null default timezone('utc', now()),
  processed_at timestamptz,
  constraint asaas_webhook_events_event_id_key unique (event_id)
);

create index if not exists asaas_webhook_events_payment_idx
  on gestor.asaas_webhook_events(organization_id, payment_id, received_at);
create index if not exists asaas_webhook_events_status_idx
  on gestor.asaas_webhook_events(organization_id, status, received_at);

alter table gestor.asaas_webhook_events enable row level security;
revoke all on gestor.asaas_webhook_events from public, anon, authenticated;
grant select on gestor.asaas_webhook_events to authenticated;
grant all on gestor.asaas_webhook_events to service_role;

drop policy if exists asaas_webhook_events_member_read on gestor.asaas_webhook_events;
create policy asaas_webhook_events_member_read
on gestor.asaas_webhook_events for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

-- Mesma classificação de classifyAsaasEvent em _shared/asaas-webhook.ts, com o
-- mapeamento do AsaasProvider (frente 1): PAYMENT_CONFIRMED -> PAYMENT_CONFIRMED,
-- PAYMENT_RECEIVED(_IN_CASH) -> PAYMENT_SETTLED; status CONFIRMED/RECEIVED = PAID.
-- A baixa acontece no que chegar primeiro, com status PAID.
create or replace function gestor_private.asaas_webhook_category(event_type text, payment_status text)
returns text
language sql
immutable
set search_path = pg_catalog
as $$
  select case
    when event_type in ('PAYMENT_CONFIRMED', 'PAYMENT_RECEIVED', 'PAYMENT_RECEIVED_IN_CASH') then
      case when payment_status in (
        'CONFIRMED', 'RECEIVED', 'RECEIVED_IN_CASH', 'DUNNING_RECEIVED',
        'REFUND_REQUESTED', 'REFUND_IN_PROGRESS'
      ) then 'PAYMENT' else 'REVIEW' end
    when event_type in ('PAYMENT_REFUNDED', 'PAYMENT_RECEIVED_IN_CASH_UNDONE') then 'REVERSAL'
    when event_type ~ 'CHARGEBACK' then 'CHARGEBACK'
    when event_type ~ 'REFUND' then 'REVIEW'
    when event_type = 'PAYMENT_OVERDUE' then 'OVERDUE'
    when event_type = 'PAYMENT_DELETED' then 'CANCELLED'
    when event_type = 'PAYMENT_RESTORED' then 'RESTORED'
    else 'OBSERVE'
  end;
$$;

-- Compara o token recebido com o webhookToken do Vault (frente 3) em tempo
-- constante, sobre os digests. O segredo nunca sai do banco.
create or replace function gestor.asaas_webhook_verify_token(
  target_organization_id uuid,
  supplied_token text
)
returns text
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_credentials jsonb;
  v_expected text;
  v_left bytea;
  v_right bytea;
  v_difference integer := 0;
begin
  if target_organization_id is null or supplied_token is null or length(supplied_token) = 0 then
    return 'MISMATCH';
  end if;
  -- A organização do externalReference precisa existir antes de qualquer gravação.
  if not exists (select 1 from gestor.organizations where id = target_organization_id) then
    return 'UNKNOWN_ORGANIZATION';
  end if;
  -- Wrapper público da frente 3 (só service_role); sem ele, cai no fallback de ambiente.
  if to_regprocedure('gestor.asaas_credentials_for(uuid)') is not null then
    execute 'select gestor.asaas_credentials_for($1)' into v_credentials using target_organization_id;
  elsif to_regprocedure('gestor_private.asaas_credentials_for(uuid)') is not null then
    execute 'select gestor_private.asaas_credentials_for($1)' into v_credentials using target_organization_id;
  else
    return 'NOT_CONFIGURED';
  end if;
  v_expected := nullif(v_credentials->>'webhookToken', '');
  if v_expected is null then
    return 'NOT_CONFIGURED';
  end if;
  v_left := sha256(convert_to(supplied_token, 'UTF8'));
  v_right := sha256(convert_to(v_expected, 'UTF8'));
  for i in 0..31 loop
    v_difference := v_difference | (get_byte(v_left, i) # get_byte(v_right, i));
  end loop;
  return case when v_difference = 0 then 'MATCH' else 'MISMATCH' end;
end;
$$;

-- Marca o webhook como configurado (frente 3) sem nunca impedir a gravação do
-- evento: falha vira só um aviso no log, sem token nem payload.
create or replace function gestor_private.asaas_webhook_mark_configured(target_organization_id uuid)
returns boolean
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_configured boolean;
begin
  if to_regprocedure('gestor.mark_asaas_webhook_configured(uuid)') is null
     and to_regprocedure('gestor_private.mark_asaas_webhook_configured(uuid)') is null then
    raise warning 'asaas_webhook_mark_configured_unavailable';
    return false;
  end if;
  begin
    if to_regclass('gestor.organization_payment_settings') is not null then
      execute 'select asaas_webhook_configured from gestor.organization_payment_settings where organization_id = $1'
        into v_configured using target_organization_id;
      if coalesce(v_configured, false) then
        return true;
      end if;
    end if;
    if to_regprocedure('gestor.mark_asaas_webhook_configured(uuid)') is not null then
      execute 'select gestor.mark_asaas_webhook_configured($1)' using target_organization_id;
    else
      execute 'select gestor_private.mark_asaas_webhook_configured($1)' using target_organization_id;
    end if;
    return true;
  exception when others then
    raise warning 'asaas_webhook_mark_configured_failed sqlstate=%', sqlstate;
    return false;
  end;
end;
$$;

-- Gravação idempotente do evento normalizado. Chamado só pela Edge Function
-- asaas-webhook, depois da autenticação. Também enfileira no integration_inbox
-- para o integration-worker (provider ASAAS).
create or replace function gestor.command_receive_asaas_webhook(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid;
  v_event jsonb := input->'event';
  v_row gestor.asaas_webhook_events%rowtype;
  v_category text;
  v_receivable_id uuid;
  v_value bigint;
  v_inbox_id uuid;
  v_key text;
begin
  if input is null or jsonb_typeof(input) <> 'object'
     or v_event is null or jsonb_typeof(v_event) <> 'object'
     or coalesce(input->>'organizationId', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'Invalid normalized Asaas event' using errcode = '22023';
  end if;
  target_org_id := (input->>'organizationId')::uuid;

  foreach v_key in array array['eventId', 'eventType', 'paymentId', 'paymentStatus',
    'externalReference', 'organizationId', 'receivableId', 'category'] loop
    if jsonb_typeof(v_event->v_key) is distinct from 'string'
       or length(v_event->>v_key) not between 1 and 255
       or (v_event->>v_key) ~ '[[:space:][:cntrl:]]' then
      raise exception 'Invalid normalized Asaas event' using errcode = '22023';
    end if;
  end loop;
  if (v_event->>'eventType') !~ '^PAYMENT_[A-Z0-9_]+$'
     or (v_event->>'paymentStatus') !~ '^[A-Z][A-Z0-9_]*$'
     or jsonb_typeof(v_event->'valueCents') is distinct from 'number'
     or (v_event->>'valueCents') !~ '^(0|[1-9][0-9]{0,15})$'
     or (v_event->>'receivableId') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'Invalid normalized Asaas event' using errcode = '22023';
  end if;
  v_receivable_id := (v_event->>'receivableId')::uuid;
  v_value := (v_event->>'valueCents')::bigint;

  -- A referência da cobrança é a autoridade de organização; precisa bater.
  if (v_event->>'organizationId')::uuid is distinct from target_org_id
     or v_event->>'externalReference' <> concat('flow:', target_org_id, ':', v_receivable_id) then
    raise exception 'Asaas event organization mismatch' using errcode = '22023';
  end if;

  v_category := gestor_private.asaas_webhook_category(v_event->>'eventType', v_event->>'paymentStatus');
  if v_event->>'category' is distinct from v_category then
    raise exception 'Invalid normalized Asaas event' using errcode = '22023';
  end if;

  if not exists (select 1 from gestor.organizations where id = target_org_id) then
    return jsonb_build_object('duplicate', false, 'ignored', true);
  end if;

  insert into gestor.asaas_webhook_events (
    organization_id, event_id, event_type, category, payment_id, payment_status,
    receivable_id, value_cents, normalized_event, status, outcome, processed_at
  ) values (
    target_org_id, v_event->>'eventId', v_event->>'eventType', v_category,
    v_event->>'paymentId', v_event->>'paymentStatus', v_receivable_id, v_value, v_event,
    case when v_category = 'OBSERVE' then 'IGNORED' else 'RECEIVED' end,
    case when v_category = 'OBSERVE' then 'observed' end,
    case when v_category = 'OBSERVE' then timezone('utc', now()) end
  )
  on conflict (event_id) do nothing
  returning * into v_row;

  if not found then
    select * into v_row
    from gestor.asaas_webhook_events
    where event_id = v_event->>'eventId'
    for update;
    if not found
       or v_row.organization_id <> target_org_id
       or v_row.event_type <> v_event->>'eventType'
       or v_row.payment_id <> v_event->>'paymentId'
       or v_row.value_cents <> v_value then
      raise exception 'Asaas event identity conflict' using errcode = '23505';
    end if;
    return jsonb_build_object('id', v_row.id, 'duplicate', true, 'ignored', v_row.status = 'IGNORED');
  end if;

  -- Primeiro evento autêntico da organização: marca o webhook como configurado
  -- na tela de Integrações (gestor_private.mark_asaas_webhook_configured, frente 3).
  perform gestor_private.asaas_webhook_mark_configured(target_org_id);

  if v_category <> 'OBSERVE' then
    insert into gestor.integration_inbox (
      organization_id, provider, event_id, event_type, aggregate_external_id,
      occurred_at, payload, headers, status
    ) values (
      target_org_id, 'ASAAS', v_row.event_id, v_row.event_type, v_row.payment_id,
      null, v_event, '{}'::jsonb, 'RECEIVED'
    )
    on conflict (provider, event_id) do nothing
    returning id into v_inbox_id;

    update gestor.asaas_webhook_events
    set integration_inbox_id = v_inbox_id
    where id = v_row.id;
  end if;

  return jsonb_build_object('id', v_row.id, 'duplicate', false, 'ignored', v_category = 'OBSERVE');
end;
$$;

-- Marca o resultado final do evento e devolve o recibo para o worker.
create or replace function gestor_private.asaas_webhook_finish(
  target_event_id uuid,
  target_status text,
  target_outcome text,
  extra jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_row gestor.asaas_webhook_events%rowtype;
begin
  update gestor.asaas_webhook_events
  set status = target_status,
      outcome = case when target_status = 'HELD' then null else target_outcome end,
      hold_reason = case when target_status = 'HELD' then target_outcome end,
      charge_id = coalesce(nullif(extra->>'chargeId', '')::uuid, charge_id),
      payment_transaction_id = coalesce(
        nullif(extra->>'paymentTransactionId', '')::uuid, payment_transaction_id
      ),
      late_fee_cents = coalesce((extra->>'lateFeeCents')::bigint, late_fee_cents),
      interest_cents = coalesce((extra->>'interestCents')::bigint, interest_cents),
      discount_cents = coalesce((extra->>'discountCents')::bigint, discount_cents),
      processed_at = timezone('utc', now())
  where id = target_event_id
  returning * into v_row;

  return jsonb_build_object(
    'duplicate', false,
    'eventId', v_row.event_id,
    'organizationId', v_row.organization_id,
    'status', v_row.status,
    'outcome', target_outcome,
    'receivableId', v_row.receivable_id,
    'externalChargeId', v_row.payment_id,
    'amountCents', v_row.value_cents::text
  ) || coalesce(extra, '{}'::jsonb);
end;
$$;

-- Processamento assíncrono de um evento (integration-worker, caso ASAAS).
create or replace function gestor.command_process_asaas_webhook_event(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_event gestor.asaas_webhook_events%rowtype;
  v_installment gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_obligation gestor.receivable_obligations%rowtype;
  v_billing gestor.billing_agreements%rowtype;
  v_charge gestor.charges%rowtype;
  v_invoice gestor.invoices%rowtype;
  v_payment gestor.payment_transactions%rowtype;
  v_path text;
  v_invoice_id uuid;
  v_candidates integer;
  v_posting_key text;
  v_reversal_key text;
  v_paid_at timestamptz;
  v_balance bigint;
  v_excess bigint := 0;
  v_shortfall bigint := 0;
  v_late_fee bigint := 0;
  v_interest bigint := 0;
  v_discount bigint := 0;
  v_late_fee_bp integer := 0;
  v_result jsonb;
  v_reversal_id uuid;
  v_new_paid bigint;
  v_allocation record;
begin
  if target_org_id is null or nullif(input->>'eventId', '') is null then
    raise exception 'organizationId and eventId are required' using errcode = '22023';
  end if;

  select * into v_event
  from gestor.asaas_webhook_events
  where organization_id = target_org_id
    and event_id = input->>'eventId'
  for update;
  if v_event.id is null then raise exception 'asaas webhook event not found'; end if;
  if v_event.status <> 'RECEIVED' then
    return jsonb_build_object(
      'duplicate', true, 'eventId', v_event.event_id, 'status', v_event.status,
      'outcome', coalesce(v_event.outcome, v_event.hold_reason)
    );
  end if;

  if v_event.category = 'OBSERVE' then
    return gestor_private.asaas_webhook_finish(v_event.id, 'IGNORED', 'observed');
  end if;
  if v_event.category = 'REVIEW' then
    return gestor_private.asaas_webhook_finish(v_event.id, 'HELD', 'review_required');
  end if;

  -- Recebível referenciado no externalReference, sempre dentro da organização.
  select * into v_installment
  from gestor.receivable_installments
  where id = v_event.receivable_id and organization_id = target_org_id
  for update;
  if v_installment.id is not null then
    v_path := 'ASSET';
    v_invoice_id := v_installment.invoice_id;
    select * into v_plan from gestor.receivable_plans where id = v_installment.receivable_plan_id;
    v_late_fee_bp := coalesce(v_plan.late_fee_basis_points, 0);
  else
    select * into v_obligation
    from gestor.receivable_obligations
    where id = v_event.receivable_id and organization_id = target_org_id
    for update;
    if v_obligation.id is null then
      -- Fallback: a cobrança da própria organização pelo id do pagamento Asaas.
      select ri.* into v_installment
      from gestor.charges c
      join gestor.receivable_installments ri
        on ri.invoice_id = c.invoice_id and ri.organization_id = c.organization_id
      where c.organization_id = target_org_id and c.external_id = v_event.payment_id
      order by (c.provider = 'ASAAS') desc, c.created_at desc
      limit 1;
      if v_installment.id is null then
        select ro.* into v_obligation
        from gestor.charges c
        join gestor.invoice_items ii on ii.invoice_id = c.invoice_id
        join gestor.receivable_obligations ro
          on ro.id = ii.receivable_obligation_id and ro.organization_id = c.organization_id
        where c.organization_id = target_org_id and c.external_id = v_event.payment_id
        order by (c.provider = 'ASAAS') desc, c.created_at desc
        limit 1;
      end if;
    end if;
    if v_installment.id is not null then
      perform 1 from gestor.receivable_installments where id = v_installment.id for update;
      v_path := 'ASSET';
      v_invoice_id := v_installment.invoice_id;
      select * into v_plan from gestor.receivable_plans where id = v_installment.receivable_plan_id;
      v_late_fee_bp := coalesce(v_plan.late_fee_basis_points, 0);
    elsif v_obligation.id is not null then
      perform 1 from gestor.receivable_obligations where id = v_obligation.id for update;
      v_path := 'UNIVERSAL';
      v_invoice_id := v_obligation.invoice_id;
      select * into v_billing from gestor.billing_agreements where id = v_obligation.billing_agreement_id;
      v_late_fee_bp := coalesce(v_billing.late_fee_basis_points, 0);
    else
      return gestor_private.asaas_webhook_finish(v_event.id, 'HELD', 'receivable_not_found');
    end if;
  end if;

  -- Cobrança local do pagamento Asaas: pelo id externo; na falta, a única
  -- cobrança aberta e ainda sem id externo da fatura do recebível.
  select * into v_charge
  from gestor.charges
  where organization_id = target_org_id and external_id = v_event.payment_id
  order by (provider = 'ASAAS') desc, created_at desc
  limit 1
  for update;
  if v_charge.id is null and v_invoice_id is not null and v_event.category = 'PAYMENT' then
    select count(*) into v_candidates
    from gestor.charges
    where organization_id = target_org_id
      and invoice_id = v_invoice_id
      and external_id is null
      and status in ('CREATED', 'REGISTERED', 'PENDING');
    if v_candidates = 1 then
      update gestor.charges
      set provider = 'ASAAS', external_id = v_event.payment_id, status = 'PENDING',
          updated_at = timezone('utc', now())
      where organization_id = target_org_id
        and invoice_id = v_invoice_id
        and external_id is null
        and status in ('CREATED', 'REGISTERED', 'PENDING')
      returning * into v_charge;
    end if;
  end if;

  if v_charge.id is not null then
    -- O pagamento precisa ser do mesmo recebível do externalReference.
    if (v_path = 'ASSET' and v_charge.invoice_id is distinct from v_installment.invoice_id)
       or (v_path = 'UNIVERSAL' and not exists (
         select 1 from gestor.invoice_items ii
         where ii.invoice_id = v_charge.invoice_id
           and ii.receivable_obligation_id = v_obligation.id
       )) then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'reference_mismatch', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;
  end if;

  v_posting_key := 'ASAAS:' || v_event.payment_id;
  v_reversal_key := 'ASAAS:' || v_event.payment_id || ':REVERSAL';
  v_paid_at := coalesce(
    ((v_event.normalized_event->>'paymentDate')::date::timestamp at time zone 'America/Sao_Paulo'),
    now()
  );

  ---------------------------------------------------------------------------
  -- Atraso: só marca o que ainda está em aberto. Nunca desfaz quitação.
  ---------------------------------------------------------------------------
  if v_event.category = 'OVERDUE' then
    -- Atraso de cobrança já cancelada (reemissão) não mexe no recebível.
    if v_charge.status = 'CANCELLED' then
      return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'overdue_not_applicable');
    end if;
    if v_path = 'ASSET' then
      update gestor.receivable_installments
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_installment.id
        and status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID')
        and paid_amount_cents < original_amount_cents;
      if not found then
        return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'overdue_not_applicable');
      end if;
      update gestor.invoices
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_installment.invoice_id and status = 'OPEN';
      update gestor.asset_agreements
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_plan.agreement_id and organization_id = target_org_id and status = 'ACTIVE';
    else
      update gestor.receivable_obligations
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_obligation.id
        and status in ('OPEN', 'PARTIALLY_PAID')
        and paid_amount_cents < original_amount_cents + correction_cents - waived_amount_cents;
      if not found then
        return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'overdue_not_applicable');
      end if;
      update gestor.invoices
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_obligation.invoice_id and status = 'OPEN';
    end if;
    return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'marked_overdue', jsonb_build_object(
      'path', v_path, 'chargeId', v_charge.id
    ));
  end if;

  if v_charge.id is null then
    if v_event.category in ('CANCELLED', 'RESTORED') then
      return gestor_private.asaas_webhook_finish(v_event.id, 'IGNORED', 'charge_not_found');
    end if;
    return gestor_private.asaas_webhook_finish(v_event.id, 'HELD', 'charge_not_found');
  end if;

  ---------------------------------------------------------------------------
  -- Chargeback: cobrança local vira CHARGEBACK (mapeamento da frente 1), mas o
  -- razão não é revertido automaticamente; fica retido para revisão, como na EVA.
  ---------------------------------------------------------------------------
  if v_event.category = 'CHARGEBACK' then
    update gestor.charges
    set status = 'CHARGEBACK', updated_at = timezone('utc', now())
    where id = v_charge.id and status in ('PAID', 'SETTLED', 'PENDING', 'CHARGEBACK');
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'chargeback_review_required', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;

  ---------------------------------------------------------------------------
  -- Restauração no Asaas: cobrança cancelada volta a PENDING (CHARGE_PENDING).
  ---------------------------------------------------------------------------
  if v_event.category = 'RESTORED' then
    -- Não ressuscita cobrança se a parcela já tem outra cobrança viva.
    update gestor.charges
    set status = 'PENDING', updated_at = timezone('utc', now())
    where id = v_charge.id and status = 'CANCELLED'
      and not exists (
        select 1 from gestor.charges other
        where other.invoice_id = v_charge.invoice_id
          and other.id <> v_charge.id
          and other.status in ('CREATED', 'REGISTERED', 'PENDING', 'PAID', 'SETTLED')
      );
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'PROCESSED',
      case when found then 'charge_restored' else 'restore_not_applicable' end,
      jsonb_build_object('path', v_path, 'chargeId', v_charge.id)
    );
  end if;

  ---------------------------------------------------------------------------
  -- Exclusão da cobrança no Asaas: cancela a cobrança local, a parcela segue
  -- devida. Cobrança já paga nunca é cancelada por este caminho.
  ---------------------------------------------------------------------------
  if v_event.category = 'CANCELLED' then
    if v_charge.status in ('PAID', 'SETTLED')
       or exists (select 1 from gestor.payment_transactions where provider_event_id = v_posting_key) then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'deleted_after_payment', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;
    -- Só a cobrança muda; a parcela segue devida. Cobrança já cancelada pela
    -- reemissão (uma única cobrança viva por parcela) não altera nada.
    update gestor.charges
    set status = 'CANCELLED', updated_at = timezone('utc', now())
    where id = v_charge.id and status in ('CREATED', 'REGISTERED', 'PENDING', 'EXPIRED', 'FAILED');
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'PROCESSED',
      case when found then 'charge_cancelled' else 'charge_already_cancelled' end,
      jsonb_build_object('path', v_path, 'chargeId', v_charge.id)
    );
  end if;

  ---------------------------------------------------------------------------
  -- Estorno: reverte só um recebimento integral já baixado por este pagamento.
  ---------------------------------------------------------------------------
  if v_event.category = 'REVERSAL' then
    select * into v_payment
    from gestor.payment_transactions
    where provider_event_id = v_posting_key and transaction_type = 'PAYMENT';
    if v_payment.id is null then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'reversal_requires_recorded_payment', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;
    if exists (select 1 from gestor.payment_transactions where provider_event_id = v_reversal_key) then
      return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'duplicate_reversal', jsonb_build_object(
        'chargeId', v_charge.id
      ));
    end if;
    if v_event.value_cents <> v_payment.amount_cents then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'reversal_requires_full_receipt', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;

    insert into gestor.payment_transactions (
      organization_id, charge_id, provider_event_id, transaction_type,
      amount_cents, occurred_at, provider_payload
    ) values (
      target_org_id, v_charge.id, v_reversal_key,
      case when v_event.event_type = 'PAYMENT_REFUNDED' then 'REFUND' else 'REVERSAL' end,
      v_payment.amount_cents, timezone('utc', now()), v_event.normalized_event
    ) returning id into v_reversal_id;

    update gestor.charges
    set status = case when v_event.event_type = 'PAYMENT_REFUNDED' then 'REFUNDED' else 'PENDING' end,
        paid_at = null,
        settled_at = null,
        updated_at = timezone('utc', now())
    where id = v_charge.id;

    update gestor.invoices
    set paid_cents = greatest(paid_cents - v_payment.amount_cents, 0),
        status = case
          when greatest(paid_cents - v_payment.amount_cents, 0) > 0 then 'PARTIALLY_PAID'
          when due_date < current_date then 'OVERDUE'
          else 'OPEN'
        end,
        updated_at = timezone('utc', now())
    where id = v_charge.invoice_id;

    if v_path = 'ASSET' then
      v_new_paid := greatest(v_installment.paid_amount_cents - v_payment.amount_cents, 0);
      update gestor.receivable_installments
      set paid_amount_cents = v_new_paid,
          status = case
            when v_new_paid >= original_amount_cents then 'PAID'
            when v_new_paid > 0 then 'PARTIALLY_PAID'
            when due_date < current_date then 'OVERDUE'
            else 'OPEN'
          end,
          paid_at = case when v_new_paid >= original_amount_cents then paid_at end,
          updated_at = timezone('utc', now())
      where id = v_installment.id;

      update gestor.receivable_plans
      set status = 'ACTIVE'
      where id = v_plan.id and status = 'COMPLETED';
      update gestor.asset_agreements ag
      set status = case
            when exists (
              select 1 from gestor.receivable_installments ri
              where ri.receivable_plan_id = v_plan.id and ri.status = 'OVERDUE'
            ) then 'OVERDUE'
            else 'ACTIVE'
          end,
          updated_at = timezone('utc', now())
      where ag.id = v_plan.agreement_id and ag.status in ('ACTIVE', 'COMPLETED');
    else
      for v_allocation in
        select pa.*
        from gestor.payment_allocations pa
        where pa.payment_transaction_id = v_payment.id and pa.reversal_of_id is null
        order by pa.allocation_order
      loop
        insert into gestor.payment_allocations (
          organization_id, payment_transaction_id, receivable_obligation_id,
          amount_cents, allocation_order, allocation_snapshot, reversal_of_id
        ) values (
          target_org_id, v_reversal_id, v_allocation.receivable_obligation_id,
          v_allocation.amount_cents, v_allocation.allocation_order,
          jsonb_build_object('reason', 'ASAAS_' || v_event.event_type), v_allocation.id
        );
        update gestor.receivable_obligations
        set paid_amount_cents = greatest(paid_amount_cents - v_allocation.amount_cents, 0),
            status = case
              when greatest(paid_amount_cents - v_allocation.amount_cents, 0) > 0 then 'PARTIALLY_PAID'
              when due_date < current_date then 'OVERDUE'
              else 'OPEN'
            end,
            updated_at = timezone('utc', now())
        where id = v_allocation.receivable_obligation_id;
      end loop;
    end if;

    return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'payment_reversed', jsonb_build_object(
      'path', v_path, 'chargeId', v_charge.id, 'paymentTransactionId', v_reversal_id
    ));
  end if;

  ---------------------------------------------------------------------------
  -- Pagamento (PAYMENT_CONFIRMED / PAYMENT_RECEIVED). Uma baixa por pagamento
  -- Asaas: CONFIRMED e depois RECEIVED do mesmo pagamento não baixam duas vezes.
  ---------------------------------------------------------------------------
  select * into v_payment
  from gestor.payment_transactions
  where provider_event_id = v_posting_key;
  if v_payment.id is not null then
    if v_event.event_type = 'PAYMENT_RECEIVED' then
      update gestor.charges
      set settled_at = coalesce(settled_at, v_paid_at), updated_at = timezone('utc', now())
      where id = v_charge.id;
    end if;
    return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'duplicate_payment', jsonb_build_object(
      'path', v_path, 'chargeId', v_charge.id, 'paymentTransactionId', v_payment.id
    ));
  end if;
  if exists (select 1 from gestor.payment_transactions where provider_event_id = v_reversal_key) then
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'payment_after_reversal', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;

  select * into v_invoice from gestor.invoices where id = v_charge.invoice_id for update;
  v_balance := coalesce(v_invoice.balance_cents, 0);
  if v_event.value_cents <= 0 then
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'invalid_payment_amount', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;
  if v_balance <= 0 then
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'invoice_already_paid', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;

  if v_event.value_cents > v_balance then
    -- Valor acima do saldo: encargo cobrado pelo Asaas (fine/interest nativos).
    -- Multa pelo percentual do cadastro, limitada ao excedente; o resto é mora.
    v_excess := v_event.value_cents - v_balance;
    v_late_fee := least(v_excess, round((v_balance::numeric * v_late_fee_bp::numeric) / 10000)::bigint);
    v_interest := v_excess - v_late_fee;

    update gestor.invoices
    set fine_cents = fine_cents + v_late_fee,
        interest_cents = interest_cents + v_interest,
        total_cents = total_cents + v_excess,
        updated_at = timezone('utc', now())
    where id = v_invoice.id;

    if v_path = 'ASSET' then
      update gestor.receivable_installments
      set updated_amount_snapshot = coalesce(updated_amount_snapshot, '{}'::jsonb)
            || jsonb_build_object(
              'asaasPaymentId', v_event.payment_id,
              'asaasLateFeeCents', v_late_fee,
              'asaasInterestCents', v_interest
            ),
          updated_at = timezone('utc', now())
      where id = v_installment.id;
    else
      if v_late_fee > 0 then
        insert into gestor.receivable_adjustments (
          organization_id, receivable_obligation_id, adjustment_type, amount_cents,
          reason, calculation_snapshot
        ) values (
          target_org_id, v_obligation.id, 'LATE_FEE', v_late_fee,
          'Multa cobrada pelo Asaas no pagamento',
          jsonb_build_object('asaasPaymentId', v_event.payment_id, 'lateFeeBasisPoints', v_late_fee_bp)
        );
      end if;
      if v_interest > 0 then
        insert into gestor.receivable_adjustments (
          organization_id, receivable_obligation_id, adjustment_type, amount_cents,
          reason, calculation_snapshot
        ) values (
          target_org_id, v_obligation.id, 'INTEREST', v_interest,
          'Juros de mora cobrados pelo Asaas no pagamento',
          jsonb_build_object('asaasPaymentId', v_event.payment_id)
        );
      end if;
    end if;
  elsif v_event.value_cents < v_balance and v_path = 'ASSET'
        and v_plan.early_payment_discount_basis_points > 0
        and v_paid_at::date <= v_installment.due_date - v_plan.early_discount_days_before_due then
    -- Desconto de pontualidade do cadastro aplicado pelo Asaas.
    v_shortfall := v_balance - v_event.value_cents;
    if v_shortfall <= round(
      (v_balance::numeric * v_plan.early_payment_discount_basis_points::numeric) / 10000
    )::bigint then
      v_discount := v_shortfall;
      update gestor.invoices
      set discount_cents = discount_cents + v_discount,
          total_cents = total_cents - v_discount,
          updated_at = timezone('utc', now())
      where id = v_invoice.id;
    end if;
  end if;

  if v_path = 'ASSET' then
    v_result := gestor.command_record_asset_payment(jsonb_build_object(
      'organizationId', target_org_id,
      'provider', v_charge.provider,
      'providerEventId', v_posting_key,
      'externalChargeId', v_event.payment_id,
      'amountCents', v_event.value_cents::text,
      'paidAt', v_paid_at,
      'rawPayload', v_event.normalized_event
    ));
    -- Parcela em dia de novo: contrato volta de OVERDUE para ACTIVE.
    update gestor.asset_agreements ag
    set status = 'ACTIVE', updated_at = timezone('utc', now())
    where ag.id = v_plan.agreement_id
      and ag.status = 'OVERDUE'
      and not exists (
        select 1 from gestor.receivable_installments ri
        where ri.receivable_plan_id = v_plan.id and ri.status = 'OVERDUE'
      );
  else
    v_result := gestor.command_record_universal_payment(jsonb_build_object(
      'organizationId', target_org_id,
      'provider', v_charge.provider,
      'providerEventId', v_posting_key,
      'externalChargeId', v_event.payment_id,
      'amountCents', v_event.value_cents::text,
      'paidAt', v_paid_at,
      'rawPayload', v_event.normalized_event
    ));
  end if;

  if v_event.event_type = 'PAYMENT_RECEIVED' then
    update gestor.charges
    set settled_at = coalesce(settled_at, v_paid_at), updated_at = timezone('utc', now())
    where id = v_charge.id;
  end if;

  return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'payment_recorded', jsonb_build_object(
    'path', v_path,
    'chargeId', v_charge.id,
    'paymentTransactionId', v_result->>'paymentTransactionId',
    'receivableObligationId', case when v_path = 'UNIVERSAL' then v_obligation.id end,
    'lateFeeCents', v_late_fee,
    'interestCents', v_interest,
    'discountCents', v_discount
  ));
end;
$$;

revoke all on function gestor_private.asaas_webhook_category(text, text) from public, anon, authenticated;
revoke all on function gestor.asaas_webhook_verify_token(uuid, text) from public, anon, authenticated;
revoke all on function gestor.command_receive_asaas_webhook(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.asaas_webhook_finish(uuid, text, text, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.asaas_webhook_mark_configured(uuid) from public, anon, authenticated;
revoke all on function gestor.command_process_asaas_webhook_event(jsonb) from public, anon, authenticated;

grant execute on function gestor_private.asaas_webhook_category(text, text) to service_role;
grant execute on function gestor.asaas_webhook_verify_token(uuid, text) to service_role;
grant execute on function gestor.command_receive_asaas_webhook(jsonb) to service_role;
grant execute on function gestor.command_process_asaas_webhook_event(jsonb) to service_role;

commit;

reset search_path;
