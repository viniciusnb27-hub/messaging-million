-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170011_receivable_operations.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- EVA Flow / Celomar: cobrança avulsa, quitação antecipada e renegociação.
--
-- Depende da migration 202610170003 (frente 6), que cria em
-- gestor.receivable_plans: financing_monthly_rate_basis_points,
-- amortization_method, late_interest_monthly_basis_points,
-- late_interest_mode, charge_terms_locked_at e renomeia
-- early_discount_basis_points para early_payment_discount_basis_points
-- (late_fee_basis_points e grace_days já existem); e em
-- gestor.receivable_installments: principal_cents e interest_cents, com
-- principal_cents + interest_cents = original_amount_cents.
--
-- Regras da 0003 seguidas aqui (planos criados por estes comandos):
--   * termos lidos e validados por gestor_private.resolve_charge_terms;
--   * late_interest_mode = 'MONTHLY_PRO_RATA' e daily_interest_basis_points = 0
--     (a mora legada diária não é aceita em planos novos);
--   * charge_terms_locked_at preenchido: os termos viram snapshot imutável
--     (gestor_private.guard_receivable_plan_charge_terms); renegociar cria plano novo;
--   * toda parcela (inclusive EARLY_PAYOFF e avulsas) grava principal e juros
--     somando o valor original.
--
-- Padrão dos comandos (igual a 202609200021_asset_commands.sql):
--   * idempotencyKey obrigatório, advisory lock e gestor_private.get/save_idempotent_response;
--   * permissão verificada só para usuário autenticado (service_role e testes
--     internos passam), com receivables.read / receivables.write;
--   * histórico imutável em gestor.receivable_operations e linha
--     STATE_TRANSITION em gestor.audit_logs.

-- ---------------------------------------------------------------------------
-- 1. Planos de recebíveis: cobrança avulsa e histórico de renegociação
-- ---------------------------------------------------------------------------

-- Cobrança avulsa pode existir sem contrato (ex.: multa de trânsito de um
-- cliente sem locação ativa). Planos de venda/locação continuam exigindo contrato.
alter table gestor.receivable_plans
  alter column agreement_id drop not null;

-- A renegociação cria um novo plano para o mesmo contrato. A unicidade passa a
-- valer só para o plano vigente do contrato; os planos substituídos ficam no
-- histórico com status RENEGOTIATED.
alter table gestor.receivable_plans
  drop constraint if exists receivable_plans_agreement_id_key;
create unique index if not exists receivable_plans_current_agreement_unique
  on gestor.receivable_plans(agreement_id)
  where agreement_id is not null
    and schedule_type <> 'STANDALONE_CHARGE'
    and status in ('DRAFT', 'ACTIVE', 'SUSPENDED');

alter table gestor.receivable_plans
  drop constraint if exists receivable_plans_schedule_type_check;
alter table gestor.receivable_plans
  add constraint receivable_plans_schedule_type_check
  check (schedule_type in (
    'VEHICLE_SALE',
    'PROPERTY_RENT',
    'VEHICLE_RENT',
    'STANDALONE_CHARGE'
  ));

alter table gestor.receivable_plans
  drop constraint if exists receivable_plans_status_check;
alter table gestor.receivable_plans
  add constraint receivable_plans_status_check
  check (status in (
    'DRAFT',
    'ACTIVE',
    'SUSPENDED',
    'COMPLETED',
    'CANCELLED',
    'RENEGOTIATED'
  ));

alter table gestor.receivable_plans
  add column if not exists asset_id uuid references gestor.business_assets(id),
  add column if not exists charge_category text,
  add column if not exists description text,
  add column if not exists previous_plan_id uuid references gestor.receivable_plans(id);

alter table gestor.receivable_plans
  drop constraint if exists receivable_plans_charge_category_check;
alter table gestor.receivable_plans
  add constraint receivable_plans_charge_category_check
  check (charge_category is null or charge_category in (
    'TRAFFIC_FINE',
    'DAMAGE',
    'TRANSFER_FEE',
    'DOCUMENTATION',
    'MAINTENANCE',
    'DEPOSIT',
    'OTHER'
  ));

alter table gestor.receivable_plans
  drop constraint if exists receivable_plans_origin_check;
alter table gestor.receivable_plans
  add constraint receivable_plans_origin_check
  check (
    (
      schedule_type = 'STANDALONE_CHARGE'
      and charge_category is not null
      and nullif(btrim(description), '') is not null
    )
    or (schedule_type <> 'STANDALONE_CHARGE' and agreement_id is not null)
  );

create index if not exists receivable_plans_counterparty_idx
  on gestor.receivable_plans(organization_id, counterparty_id, schedule_type, status);
create index if not exists receivable_plans_previous_idx
  on gestor.receivable_plans(previous_plan_id)
  where previous_plan_id is not null;

-- ---------------------------------------------------------------------------
-- 2. Histórico imutável das operações
-- ---------------------------------------------------------------------------

create table if not exists gestor.receivable_operations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  number text not null,
  operation_type text not null check (operation_type in (
    'STANDALONE_CHARGE',
    'EARLY_PAYOFF',
    'EARLY_PAYOFF_CANCELLATION',
    'RENEGOTIATION'
  )),
  counterparty_id uuid not null references gestor.counterparties(id),
  agreement_id uuid references gestor.asset_agreements(id),
  source_plan_id uuid references gestor.receivable_plans(id),
  result_plan_id uuid references gestor.receivable_plans(id),
  related_operation_id uuid references gestor.receivable_operations(id),
  amount_cents bigint not null check (amount_cents >= 0),
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  reason text,
  idempotency_key text not null,
  request_snapshot jsonb not null default '{}'::jsonb,
  result_snapshot jsonb not null default '{}'::jsonb,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number),
  unique (organization_id, operation_type, idempotency_key)
);

create index if not exists receivable_operations_plan_idx
  on gestor.receivable_operations(organization_id, source_plan_id, created_at desc);
create index if not exists receivable_operations_counterparty_idx
  on gestor.receivable_operations(organization_id, counterparty_id, created_at desc);

alter table gestor.receivable_installments
  add column if not exists installment_kind text not null default 'REGULAR',
  add column if not exists operation_id uuid references gestor.receivable_operations(id);

alter table gestor.receivable_installments
  drop constraint if exists receivable_installments_kind_check;
alter table gestor.receivable_installments
  add constraint receivable_installments_kind_check
  check (installment_kind in ('REGULAR', 'EARLY_PAYOFF'));

alter table gestor.receivable_operations enable row level security;

drop policy if exists receivable_operations_read on gestor.receivable_operations;
create policy receivable_operations_read
on gestor.receivable_operations for select
to authenticated
using (
  gestor_private.has_permission(organization_id, 'receivables.read')
  or gestor_private.has_permission(organization_id, 'receivables.write')
  or gestor_private.has_permission(organization_id, 'finance.read')
);

drop trigger if exists receivable_operations_immutable on gestor.receivable_operations;
create trigger receivable_operations_immutable
before update or delete on gestor.receivable_operations
for each row execute function gestor_private.prevent_mutation();

drop trigger if exists receivable_operations_audit on gestor.receivable_operations;
create trigger receivable_operations_audit
after insert on gestor.receivable_operations
for each row execute function gestor_private.audit_row_change();

revoke all on gestor.receivable_operations from anon;
grant select on gestor.receivable_operations to authenticated;
grant all on gestor.receivable_operations to service_role;

-- ---------------------------------------------------------------------------
-- 3. Fronteira de módulos para planos e parcelas
-- ---------------------------------------------------------------------------

-- Os planos e parcelas passam a ter um guard próprio, com as mesmas regras de
-- gestor_private.guard_vertical_module_write (202610010006) mais a cobrança avulsa, que
-- exige o módulo receivable_schedules. Os nomes dos triggers são mantidos.
create or replace function gestor_private.guard_receivable_module_write()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, auth, extensions, pg_temp
as $$
declare
  v_record jsonb;
  v_organization_id uuid;
  v_schedule_type text;
  v_agreement_id uuid;
  v_agreement_type text;
  v_allowed boolean := false;
begin
  if (auth.jwt() ->> 'role') is distinct from 'authenticated' then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;
  if tg_op = 'DELETE' and pg_trigger_depth() > 1 then
    return old;
  end if;

  if tg_op = 'DELETE' then
    v_record := to_jsonb(old);
  else
    v_record := to_jsonb(new);
  end if;
  v_organization_id := nullif(v_record->>'organization_id', '')::uuid;

  if tg_table_name = 'receivable_plans' then
    v_schedule_type := v_record->>'schedule_type';
    v_agreement_id := nullif(v_record->>'agreement_id', '')::uuid;
  else
    select p.schedule_type, p.agreement_id
      into v_schedule_type, v_agreement_id
    from gestor.receivable_plans p
    where p.id = nullif(v_record->>'receivable_plan_id', '')::uuid
      and p.organization_id = v_organization_id;
  end if;

  if v_agreement_id is not null then
    select agreement_type into v_agreement_type
    from gestor.asset_agreements
    where id = v_agreement_id and organization_id = v_organization_id;
  end if;

  case v_schedule_type
    when 'VEHICLE_SALE' then
      v_allowed := v_agreement_type = 'VEHICLE_SALE'
        and gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales');
    when 'VEHICLE_RENT' then
      v_allowed := v_agreement_type = 'VEHICLE_RENTAL'
        and gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
    when 'PROPERTY_RENT' then
      v_allowed := v_agreement_type = 'PROPERTY_LEASE'
        and gestor_private.tenant_has_module(v_organization_id, 'property_leases');
    when 'STANDALONE_CHARGE' then
      v_allowed := gestor_private.tenant_has_module(v_organization_id, 'receivable_schedules')
        and (v_agreement_id is null or v_agreement_type is not null);
    else
      v_allowed := false;
  end case;

  if not coalesce(v_allowed, false) then
    raise exception 'Tenant vertical module is not enabled for this operation'
      using errcode = '42501';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists receivable_plans_vertical_module_guard on gestor.receivable_plans;
create trigger receivable_plans_vertical_module_guard
before insert or update or delete on gestor.receivable_plans
for each row execute function gestor_private.guard_receivable_module_write();

drop trigger if exists receivable_installments_vertical_module_guard
  on gestor.receivable_installments;
create trigger receivable_installments_vertical_module_guard
before insert or update or delete on gestor.receivable_installments
for each row execute function gestor_private.guard_receivable_module_write();

drop policy if exists receivable_plans_vertical_module_scope on gestor.receivable_plans;
create policy receivable_plans_vertical_module_scope
on gestor.receivable_plans as restrictive
for all to authenticated
using (
  case schedule_type
    when 'VEHICLE_SALE' then gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    when 'VEHICLE_RENT' then gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
    when 'PROPERTY_RENT' then gestor_private.tenant_has_module(organization_id, 'property_leases')
    when 'STANDALONE_CHARGE' then gestor_private.tenant_has_module(organization_id, 'receivable_schedules')
    else false
  end
)
with check (
  case schedule_type
    when 'VEHICLE_SALE' then gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    when 'VEHICLE_RENT' then gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
    when 'PROPERTY_RENT' then gestor_private.tenant_has_module(organization_id, 'property_leases')
    when 'STANDALONE_CHARGE' then gestor_private.tenant_has_module(organization_id, 'receivable_schedules')
    else false
  end
);

-- ---------------------------------------------------------------------------
-- 4. Funções auxiliares
-- ---------------------------------------------------------------------------

-- Valor presente de um saldo `days_ahead` dias antes do vencimento, pela taxa
-- mensal do contrato (CDC art. 52 § 2º). Espelho exato de presentValueCents em
-- apps/web/src/lib/early-payoff.ts: VP = saldo / (1 + i)^(dias/30), arredondado
-- primeiro em micro-centavos e depois meio-para-cima em centavos.
create or replace function gestor_private.early_payoff_present_value_cents(
  balance_cents bigint,
  monthly_rate_basis_points integer,
  days_ahead integer
)
returns bigint
language sql
immutable
strict
set search_path = pg_catalog
as $$
  select case
    when balance_cents <= 0 then 0::bigint
    when monthly_rate_basis_points <= 0 or days_ahead <= 0 then balance_cents
    else round(
      round(
        balance_cents::numeric
        / power(
            1::numeric + monthly_rate_basis_points::numeric / 10000,
            days_ahead::numeric / 30
          )
        * 1000000
      ) / 1000000
    )::bigint
  end;
$$;

-- Há cobrança emitida (local ou no gateway) ainda em aberto para a parcela?
create or replace function gestor_private.receivable_installment_has_open_charge(
  target_installment_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select exists (
    select 1
    from gestor.receivable_installments i
    join gestor.charges c on c.invoice_id = i.invoice_id
    where i.id = target_installment_id
      and i.invoice_id is not null
      and c.status in ('CREATED', 'REGISTERED', 'PENDING')
  )
  or exists (
    select 1
    from gestor.public_payment_copy_requests r
    join gestor.charges c on c.id = r.replacement_charge_id
    where r.receivable_installment_id = target_installment_id
      and c.status in ('CREATED', 'REGISTERED', 'PENDING')
  );
$$;

create or replace function gestor_private.audit_receivable_operation(
  target_organization_id uuid,
  target_table text,
  target_record_id uuid,
  old_state jsonb,
  new_state jsonb,
  details jsonb
)
returns void
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  v_request_id text;
begin
  begin
    v_request_id := current_setting('request.headers', true)::jsonb->>'x-request-id';
  exception when others then
    v_request_id := null;
  end;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, old_data, new_data, metadata
  ) values (
    target_organization_id, auth.uid(), v_request_id, 'RECEIVABLE_OPERATIONS',
    target_table, target_record_id::text, 'STATE_TRANSITION', old_state, new_state,
    coalesce(details, '{}'::jsonb)
  );
end;
$$;

create or replace function gestor_private.assert_receivable_permission(
  target_organization_id uuid,
  permission_code text
)
returns void
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
begin
  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_organization_id, permission_code)
     and not (
       permission_code = 'receivables.read'
       and (
         gestor_private.has_permission(target_organization_id, 'receivables.write')
         or gestor_private.has_permission(target_organization_id, 'finance.read')
       )
     ) then
    raise exception 'Receivables permission required' using errcode = '42501';
  end if;
end;
$$;

-- Data de hoje no fuso da organização (organizations.timezone). Evita que
-- uma quitação feita às 22h em Brasília seja vista como "amanhã" em UTC.
create or replace function gestor_private.organization_today(target_organization_id uuid)
returns date
language sql
stable
security definer
set search_path = gestor, extensions
as $$
  select (timezone(
    coalesce(
      (select o.timezone from gestor.organizations o where o.id = target_organization_id),
      'America/Sao_Paulo'
    ),
    now()
  ))::date;
$$;

-- Cálculo de quitação antecipada usado pela simulação e pela efetivação.
-- Espelho de calculateEarlyPayoff em apps/web/src/lib/early-payoff.ts.
create or replace function gestor_private.receivable_early_payoff_quote(
  target_organization_id uuid,
  target_plan_id uuid,
  target_as_of date,
  target_mode text,
  target_count integer
)
returns jsonb
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_plan gestor.receivable_plans%rowtype;
  v_rate integer;
  v_future_count integer;
  v_selected_count integer;
  v_lines jsonb;
  v_overdue jsonb;
  v_nominal bigint;
  v_present bigint;
  v_overdue_balance bigint;
  v_pending_payoff uuid;
begin
  if target_mode not in ('TOTAL', 'LAST_N') then
    raise exception 'invalid early payoff mode';
  end if;
  if target_as_of is null then raise exception 'asOfDate is required'; end if;

  select * into v_plan
  from gestor.receivable_plans
  where id = target_plan_id
    and organization_id = target_organization_id;
  if v_plan.id is null then raise exception 'receivable plan not found'; end if;
  if v_plan.schedule_type <> 'VEHICLE_SALE' then
    raise exception 'early payoff is only available for installment sales';
  end if;
  if v_plan.status <> 'ACTIVE' then
    raise exception 'receivable plan is not active';
  end if;

  v_rate := coalesce(v_plan.financing_monthly_rate_basis_points, 0);

  select id into v_pending_payoff
  from gestor.receivable_installments
  where receivable_plan_id = v_plan.id
    and installment_kind = 'EARLY_PAYOFF'
    and status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
  limit 1;

  select count(*)::integer into v_future_count
  from gestor.receivable_installments i
  where i.receivable_plan_id = v_plan.id
    and i.installment_kind = 'REGULAR'
    and i.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
    and i.original_amount_cents - i.paid_amount_cents > 0
    and i.due_date > target_as_of;

  if v_future_count = 0 then
    raise exception 'no future installments to prepay';
  end if;

  if target_mode = 'TOTAL' then
    v_selected_count := v_future_count;
  else
    if target_count is null or target_count < 1 or target_count > v_future_count then
      raise exception 'installmentCount must be between 1 and %', v_future_count;
    end if;
    v_selected_count := target_count;
  end if;

  with future as (
    select
      i.id,
      i.sequence,
      i.due_date,
      (i.original_amount_cents - i.paid_amount_cents)::bigint as balance,
      (i.due_date - target_as_of)::integer as days_ahead,
      row_number() over (order by i.sequence desc) as from_end
    from gestor.receivable_installments i
    where i.receivable_plan_id = v_plan.id
      and i.installment_kind = 'REGULAR'
      and i.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
      and i.original_amount_cents - i.paid_amount_cents > 0
      and i.due_date > target_as_of
  ),
  selected as (
    select
      f.*,
      gestor_private.early_payoff_present_value_cents(f.balance, v_rate, f.days_ahead) as present_value
    from future f
    where f.from_end <= v_selected_count
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'installmentId', s.id,
      'sequence', s.sequence,
      'dueDate', s.due_date,
      'daysAhead', s.days_ahead,
      'balanceCents', s.balance,
      'presentValueCents', s.present_value,
      'discountCents', s.balance - s.present_value
    ) order by s.sequence), '[]'::jsonb),
    coalesce(sum(s.balance), 0)::bigint,
    coalesce(sum(s.present_value), 0)::bigint
  into v_lines, v_nominal, v_present
  from selected s;

  select
    coalesce(jsonb_agg(jsonb_build_object(
      'installmentId', i.id,
      'sequence', i.sequence,
      'dueDate', i.due_date,
      'balanceCents', i.original_amount_cents - i.paid_amount_cents
    ) order by i.sequence), '[]'::jsonb),
    coalesce(sum(i.original_amount_cents - i.paid_amount_cents), 0)::bigint
  into v_overdue, v_overdue_balance
  from gestor.receivable_installments i
  where i.receivable_plan_id = v_plan.id
    and i.installment_kind = 'REGULAR'
    and i.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
    and i.original_amount_cents - i.paid_amount_cents > 0
    and i.due_date <= target_as_of;

  return jsonb_build_object(
    'receivablePlanId', v_plan.id,
    'agreementId', v_plan.agreement_id,
    'counterpartyId', v_plan.counterparty_id,
    'asOfDate', target_as_of,
    'mode', target_mode,
    'monthlyRateBasisPoints', v_rate,
    'lines', v_lines,
    'nominalCents', v_nominal,
    'presentValueCents', v_present,
    'discountCents', v_nominal - v_present,
    'remainingFutureInstallments', v_future_count - v_selected_count,
    'overdue', v_overdue,
    'overdueBalanceCents', v_overdue_balance,
    'pendingPayoffInstallmentId', v_pending_payoff
  );
end;
$$;

create or replace function gestor_private.resolve_receivable_plan_id(
  target_organization_id uuid,
  input jsonb
)
returns uuid
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_plan_id uuid := nullif(input->>'receivablePlanId', '')::uuid;
begin
  if v_plan_id is not null then return v_plan_id; end if;
  if nullif(input->>'agreementId', '') is null then
    raise exception 'receivablePlanId or agreementId is required';
  end if;
  select id into v_plan_id
  from gestor.receivable_plans
  where organization_id = target_organization_id
    and agreement_id = (input->>'agreementId')::uuid
    and schedule_type <> 'STANDALONE_CHARGE'
    and status in ('DRAFT', 'ACTIVE', 'SUSPENDED')
  order by created_at desc
  limit 1;
  if v_plan_id is null then raise exception 'receivable plan not found'; end if;
  return v_plan_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Cobrança avulsa
-- ---------------------------------------------------------------------------

create or replace function gestor.command_create_standalone_charge(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'receivables:create_standalone_charge';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_counterparty_id uuid := nullif(input->>'counterpartyId', '')::uuid;
  v_agreement gestor.asset_agreements%rowtype;
  v_driver_id uuid;
  v_asset_id uuid := nullif(input->>'assetId', '')::uuid;
  v_category text := upper(coalesce(input->>'category', ''));
  v_description text := btrim(coalesce(input->>'description', ''));
  v_amount bigint := nullif(input->>'amountCents', '')::bigint;
  v_due date := nullif(input->>'dueDate', '')::date;
  v_count integer := coalesce(nullif(input->>'installmentCount', '')::integer, 1);
  v_frequency text;
  v_plan_id uuid;
  v_operation_id uuid;
  v_operation_number text;
  v_installments jsonb;
  v_terms jsonb;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  perform gestor_private.assert_receivable_permission(target_org_id, 'receivables.write');

  if v_counterparty_id is null or not exists (
    select 1 from gestor.counterparties
    where id = v_counterparty_id
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active counterparty not found';
  end if;

  if v_category not in (
    'TRAFFIC_FINE', 'DAMAGE', 'TRANSFER_FEE', 'DOCUMENTATION', 'MAINTENANCE', 'DEPOSIT', 'OTHER'
  ) then
    raise exception 'invalid charge category';
  end if;
  if length(v_description) < 3 or length(v_description) > 500 then
    raise exception 'description must have between 3 and 500 characters';
  end if;
  if v_amount is null or v_amount <= 0 or v_amount > 100000000000 then
    raise exception 'invalid charge amount';
  end if;
  if v_due is null then raise exception 'dueDate is required'; end if;
  if v_count < 1 or v_count > 24 then
    raise exception 'installmentCount must be between 1 and 24';
  end if;
  if v_amount < v_count then raise exception 'invalid charge amount'; end if;

  v_frequency := case
    when v_count = 1 then 'ONCE'
    else upper(coalesce(nullif(input->>'frequency', ''), 'MONTHLY'))
  end;
  if v_frequency not in ('ONCE', 'WEEKLY', 'MONTHLY') then
    raise exception 'invalid frequency';
  end if;

  -- Termos de cobrança no formato da 0003 (docs/28 seção 2): cobrança avulsa
  -- não tem juros de parcelamento e usa mora mensal pro rata die.
  if coalesce(gestor_private.charge_term_integer(input, 'financingMonthlyRateBasisPoints', 0, 2000), 0) <> 0 then
    raise exception 'financingMonthlyRateBasisPoints inválido: cobrança avulsa não tem juros de parcelamento.'
      using errcode = '22023';
  end if;
  v_terms := gestor_private.resolve_charge_terms(input - 'financingMonthlyRateBasisPoints', v_frequency, false);
  if v_terms->>'lateInterestMode' <> 'MONTHLY_PRO_RATA' then
    raise exception 'dailyInterestBasisPoints inválido: cobranças novas usam lateInterestMonthlyBasisPoints (mora mensal pro rata die).'
      using errcode = '22023';
  end if;

  if nullif(input->>'agreementId', '') is not null then
    select * into v_agreement
    from gestor.asset_agreements
    where id = (input->>'agreementId')::uuid
      and organization_id = target_org_id;
    if v_agreement.id is null then raise exception 'agreement not found'; end if;
    if v_agreement.status in ('DRAFT', 'CANCELLED') then
      raise exception 'agreement does not accept charges';
    end if;
    select driver_counterparty_id into v_driver_id
    from gestor.vehicle_rentals
    where agreement_id = v_agreement.id;
    if v_counterparty_id is distinct from v_agreement.counterparty_id
       and v_counterparty_id is distinct from v_driver_id then
      raise exception 'counterparty does not belong to the agreement';
    end if;
    if v_asset_id is null then
      v_asset_id := v_agreement.asset_id;
    elsif v_asset_id <> v_agreement.asset_id then
      raise exception 'asset does not belong to the agreement';
    end if;
  end if;

  if v_asset_id is not null and not exists (
    select 1 from gestor.business_assets
    where id = v_asset_id and organization_id = target_org_id
  ) then
    raise exception 'asset not found';
  end if;

  insert into gestor.receivable_plans (
    organization_id, agreement_id, counterparty_id, schedule_type, frequency,
    principal_cents, installment_count, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    early_payment_discount_basis_points, early_discount_days_before_due,
    financing_monthly_rate_basis_points, amortization_method,
    late_interest_monthly_basis_points, late_interest_mode, charge_terms_locked_at,
    correction_mode, status, terms_snapshot,
    asset_id, charge_category, description
  ) values (
    target_org_id, v_agreement.id, v_counterparty_id, 'STANDALONE_CHARGE', v_frequency,
    v_amount, v_count, v_due,
    case when extract(day from v_due)::integer <= 28 then extract(day from v_due)::integer end,
    (v_terms->>'lateFeeBasisPoints')::integer,
    (v_terms->>'dailyInterestBasisPoints')::integer,
    (v_terms->>'graceDays')::integer,
    (v_terms->>'earlyPaymentDiscountBasisPoints')::integer,
    (v_terms->>'earlyDiscountDaysBeforeDue')::integer,
    (v_terms->>'financingMonthlyRateBasisPoints')::integer,
    v_terms->>'amortizationMethod',
    (v_terms->>'lateInterestMonthlyBasisPoints')::integer,
    v_terms->>'lateInterestMode',
    timezone('utc', now()),
    'NONE', 'ACTIVE',
    jsonb_build_object(
      'chargeTerms', v_terms,
      'category', v_category,
      'description', v_description,
      'reference', nullif(input->>'reference', ''),
      'metadata', coalesce(input->'metadata', '{}'::jsonb),
      'createdAt', timezone('utc', now())
    ),
    v_asset_id, v_category, v_description
  ) returning id into v_plan_id;

  -- Cronograma de gestor_private.build_installment_schedule (0003): sem juros, principal =
  -- valor de cada parcela e interest_cents = 0.
  perform gestor_private.generate_receivable_installments(v_plan_id);

  v_operation_number := gestor_private.next_number(target_org_id, 'RECEIVABLE_OPERATION');
  insert into gestor.receivable_operations (
    organization_id, number, operation_type, counterparty_id, agreement_id,
    result_plan_id, amount_cents, reason, idempotency_key,
    request_snapshot, result_snapshot, created_by
  ) values (
    target_org_id, v_operation_number, 'STANDALONE_CHARGE', v_counterparty_id, v_agreement.id,
    v_plan_id, v_amount, v_description, v_key,
    input - 'idempotencyKey', jsonb_build_object('chargeTerms', v_terms), auth.uid()
  ) returning id into v_operation_id;

  update gestor.receivable_installments
  set operation_id = v_operation_id,
      updated_at = timezone('utc', now())
  where receivable_plan_id = v_plan_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'installmentId', i.id,
    'sequence', i.sequence,
    'dueDate', i.due_date,
    'amountCents', i.original_amount_cents,
    'externalReference', concat('flow:', target_org_id, ':', i.id)
  ) order by i.sequence), '[]'::jsonb)
  into v_installments
  from gestor.receivable_installments i
  where i.receivable_plan_id = v_plan_id;

  perform gestor_private.audit_receivable_operation(
    target_org_id, 'receivable_plans', v_plan_id, null,
    jsonb_build_object('status', 'ACTIVE', 'scheduleType', 'STANDALONE_CHARGE'),
    jsonb_build_object('operation', 'STANDALONE_CHARGE', 'operationId', v_operation_id,
      'category', v_category, 'amountCents', v_amount)
  );

  v_response := jsonb_build_object(
    'operationId', v_operation_id,
    'operationNumber', v_operation_number,
    'receivablePlanId', v_plan_id,
    'agreementId', v_agreement.id,
    'assetId', v_asset_id,
    'amountCents', v_amount,
    'chargeTerms', v_terms,
    'installments', v_installments
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Quitação antecipada
-- ---------------------------------------------------------------------------

create or replace function gestor.command_quote_early_payoff(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_plan_id uuid;
begin
  perform gestor_private.assert_receivable_permission(target_org_id, 'receivables.read');
  v_plan_id := gestor_private.resolve_receivable_plan_id(target_org_id, input);
  return gestor_private.receivable_early_payoff_quote(
    target_org_id,
    v_plan_id,
    coalesce(nullif(input->>'asOfDate', '')::date, gestor_private.organization_today(target_org_id)),
    upper(coalesce(nullif(input->>'mode', ''), 'TOTAL')),
    nullif(input->>'installmentCount', '')::integer
  );
end;
$$;

-- Efetiva a quitação: as parcelas antecipadas viram RENEGOTIATED e apontam
-- para uma parcela única EARLY_PAYOFF no valor presente, com vencimento na data
-- da quitação. Em settlementMode CHARGE (padrão) essa parcela segue o fluxo
-- normal de cobrança (Asaas/manual, externalReference flow:<org>:<parcela>);
-- em PAID_OFFLINE o operador confirma pagamento recebido fora do gateway.
create or replace function gestor.command_execute_early_payoff(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'receivables:execute_early_payoff';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_plan gestor.receivable_plans%rowtype;
  v_today date := gestor_private.organization_today(target_org_id);
  v_as_of date := coalesce(nullif(input->>'asOfDate', '')::date, v_today);
  v_mode text := upper(coalesce(nullif(input->>'mode', ''), 'TOTAL'));
  v_settlement text := upper(coalesce(nullif(input->>'settlementMode', ''), 'CHARGE'));
  v_paid_at timestamptz;
  v_quote jsonb;
  v_present bigint;
  v_discount bigint;
  v_selected uuid[];
  v_principal bigint;
  v_sequence integer;
  v_payoff_id uuid;
  v_operation_id uuid;
  v_operation_number text;
  v_completed boolean := false;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  perform gestor_private.assert_receivable_permission(target_org_id, 'receivables.write');

  if v_settlement not in ('CHARGE', 'PAID_OFFLINE') then
    raise exception 'invalid settlement mode';
  end if;
  if v_as_of < v_today then
    raise exception 'asOfDate cannot be in the past';
  end if;
  if v_as_of > v_today + 60 then
    raise exception 'asOfDate must be within 60 days';
  end if;
  if v_settlement = 'PAID_OFFLINE' then
    if nullif(input->>'paymentMethod', '') is null
       or upper(input->>'paymentMethod') not in ('PIX', 'CASH', 'TRANSFER', 'CARD', 'OTHER') then
      raise exception 'paymentMethod is required for offline settlement';
    end if;
    if v_as_of <> v_today then
      raise exception 'offline settlement must be dated today';
    end if;
    v_paid_at := coalesce(nullif(input->>'paidAt', '')::timestamptz, timezone('utc', now()));
  end if;

  select * into v_plan
  from gestor.receivable_plans
  where id = gestor_private.resolve_receivable_plan_id(target_org_id, input)
    and organization_id = target_org_id
  for update;

  perform 1
  from gestor.receivable_installments
  where receivable_plan_id = v_plan.id
  for update;

  v_quote := gestor_private.receivable_early_payoff_quote(
    target_org_id, v_plan.id, v_as_of, v_mode,
    nullif(input->>'installmentCount', '')::integer
  );
  if v_quote->>'pendingPayoffInstallmentId' is not null then
    raise exception 'there is a pending early payoff for this plan';
  end if;
  if v_mode = 'TOTAL' and jsonb_array_length(v_quote->'overdue') > 0 then
    raise exception 'overdue installments must be settled before total early payoff';
  end if;

  v_present := (v_quote->>'presentValueCents')::bigint;
  v_discount := (v_quote->>'discountCents')::bigint;
  if nullif(input->>'expectedPayoffCents', '') is not null
     and (input->>'expectedPayoffCents')::bigint <> v_present then
    raise exception 'early payoff amount changed; simulate again';
  end if;

  select array_agg((line->>'installmentId')::uuid)
  into v_selected
  from jsonb_array_elements(v_quote->'lines') line;

  if exists (
    select 1 from unnest(v_selected) as s(id)
    where gestor_private.receivable_installment_has_open_charge(s.id)
  ) then
    raise exception 'cancel issued charges of the prepaid installments first';
  end if;

  -- Principal remanescente das parcelas antecipadas (pagamentos parciais
  -- abatem juros primeiro). O restante do valor presente é juro residual.
  select coalesce(sum(greatest(
           coalesce(i.principal_cents, i.original_amount_cents)
           - greatest(i.paid_amount_cents - coalesce(i.interest_cents, 0), 0),
           0
         )), 0)::bigint
  into v_principal
  from gestor.receivable_installments i
  where i.id = any(v_selected);
  v_principal := least(v_principal, v_present);

  select coalesce(max(sequence), 0) + 1 into v_sequence
  from gestor.receivable_installments
  where receivable_plan_id = v_plan.id;

  -- O histórico é imutável: o id da parcela de quitação é gerado antes para
  -- já constar no snapshot da operação.
  v_payoff_id := gen_random_uuid();
  v_operation_number := gestor_private.next_number(target_org_id, 'RECEIVABLE_OPERATION');
  insert into gestor.receivable_operations (
    organization_id, number, operation_type, counterparty_id, agreement_id,
    source_plan_id, result_plan_id, amount_cents, discount_cents, reason,
    idempotency_key, request_snapshot, result_snapshot, created_by
  ) values (
    target_org_id, v_operation_number, 'EARLY_PAYOFF', v_plan.counterparty_id, v_plan.agreement_id,
    v_plan.id, v_plan.id, v_present, v_discount, nullif(input->>'reason', ''),
    v_key, input - 'idempotencyKey',
    v_quote || jsonb_build_object(
      'payoffInstallmentId', v_payoff_id,
      'settlementMode', v_settlement,
      'paymentMethod', nullif(upper(input->>'paymentMethod'), ''),
      'legalBasis', 'CDC art. 52 § 2º'
    ),
    auth.uid()
  ) returning id into v_operation_id;

  insert into gestor.receivable_installments (
    id, organization_id, receivable_plan_id, sequence, due_date,
    original_amount_cents, paid_amount_cents, status, paid_at,
    principal_cents, interest_cents, installment_kind, operation_id,
    updated_amount_snapshot
  ) values (
    v_payoff_id, target_org_id, v_plan.id, v_sequence, v_as_of,
    v_present,
    case when v_settlement = 'PAID_OFFLINE' then v_present else 0 end,
    case when v_settlement = 'PAID_OFFLINE' then 'PAID' else 'OPEN' end,
    v_paid_at,
    v_principal, v_present - v_principal, 'EARLY_PAYOFF', v_operation_id,
    jsonb_build_object(
      'earlyPayoff', jsonb_build_object(
        'operationId', v_operation_id,
        'nominalCents', (v_quote->>'nominalCents')::bigint,
        'discountCents', v_discount,
        'replacedInstallmentIds', to_jsonb(v_selected)
      )
    )
  );

  update gestor.receivable_installments i
  set updated_amount_snapshot = coalesce(i.updated_amount_snapshot, '{}'::jsonb)
        || jsonb_build_object('earlyPayoff', jsonb_build_object(
             'operationId', v_operation_id,
             'previousStatus', i.status,
             'payoffInstallmentId', v_payoff_id
           )),
      status = 'RENEGOTIATED',
      replacement_installment_id = v_payoff_id,
      operation_id = v_operation_id,
      updated_at = timezone('utc', now())
  where i.id = any(v_selected);

  if v_settlement = 'PAID_OFFLINE' and not exists (
    select 1 from gestor.receivable_installments
    where receivable_plan_id = v_plan.id
      and status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
  ) then
    update gestor.receivable_plans
    set status = 'COMPLETED', updated_at = timezone('utc', now())
    where id = v_plan.id;
    update gestor.asset_agreements
    set status = 'COMPLETED', updated_at = timezone('utc', now())
    where id = v_plan.agreement_id and agreement_type = 'VEHICLE_SALE';
    v_completed := true;
  end if;

  perform gestor_private.audit_receivable_operation(
    target_org_id, 'receivable_plans', v_plan.id,
    jsonb_build_object('replacedInstallmentIds', to_jsonb(v_selected)),
    jsonb_build_object('payoffInstallmentId', v_payoff_id, 'completed', v_completed),
    jsonb_build_object('operation', 'EARLY_PAYOFF', 'operationId', v_operation_id,
      'presentValueCents', v_present, 'discountCents', v_discount,
      'settlementMode', v_settlement)
  );

  v_response := jsonb_build_object(
    'operationId', v_operation_id,
    'operationNumber', v_operation_number,
    'receivablePlanId', v_plan.id,
    'payoffInstallmentId', v_payoff_id,
    'externalReference', concat('flow:', target_org_id, ':', v_payoff_id),
    'dueDate', v_as_of,
    'payoffAmountCents', v_present,
    'nominalCents', (v_quote->>'nominalCents')::bigint,
    'discountCents', v_discount,
    'replacedInstallmentIds', to_jsonb(v_selected),
    'settlementMode', v_settlement,
    'planCompleted', v_completed
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- Desfaz uma quitação em CHARGE que não foi paga: a parcela de quitação é
-- cancelada e as parcelas antecipadas voltam ao status anterior.
create or replace function gestor.command_cancel_early_payoff(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'receivables:cancel_early_payoff';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_payoff gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_restored uuid[];
  v_operation_id uuid;
  v_operation_number text;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  perform gestor_private.assert_receivable_permission(target_org_id, 'receivables.write');
  if nullif(btrim(input->>'reason'), '') is null then raise exception 'reason is required'; end if;

  select * into v_payoff
  from gestor.receivable_installments
  where id = nullif(input->>'payoffInstallmentId', '')::uuid
    and organization_id = target_org_id
  for update;
  if v_payoff.id is null or v_payoff.installment_kind <> 'EARLY_PAYOFF' then
    raise exception 'early payoff installment not found';
  end if;
  if v_payoff.status not in ('OPEN', 'OVERDUE', 'PLANNED') or v_payoff.paid_amount_cents > 0 then
    raise exception 'early payoff already paid or closed';
  end if;
  if gestor_private.receivable_installment_has_open_charge(v_payoff.id) then
    raise exception 'cancel the issued charge of the early payoff first';
  end if;

  select * into v_plan
  from gestor.receivable_plans
  where id = v_payoff.receivable_plan_id
  for update;

  update gestor.receivable_installments i
  set status = coalesce(i.updated_amount_snapshot #>> '{earlyPayoff,previousStatus}', 'OPEN'),
      replacement_installment_id = null,
      updated_amount_snapshot = i.updated_amount_snapshot - 'earlyPayoff',
      updated_at = timezone('utc', now())
  where i.replacement_installment_id = v_payoff.id
    and i.status = 'RENEGOTIATED';

  select array_agg(id) into v_restored
  from gestor.receivable_installments
  where receivable_plan_id = v_plan.id
    and id in (
      select (value #>> '{}')::uuid
      from jsonb_array_elements(v_payoff.updated_amount_snapshot #> '{earlyPayoff,replacedInstallmentIds}')
    );

  update gestor.receivable_installments
  set status = 'CANCELLED', updated_at = timezone('utc', now())
  where id = v_payoff.id;

  v_operation_number := gestor_private.next_number(target_org_id, 'RECEIVABLE_OPERATION');
  insert into gestor.receivable_operations (
    organization_id, number, operation_type, counterparty_id, agreement_id,
    source_plan_id, result_plan_id, related_operation_id, amount_cents, reason,
    idempotency_key, request_snapshot, result_snapshot, created_by
  ) values (
    target_org_id, v_operation_number, 'EARLY_PAYOFF_CANCELLATION', v_plan.counterparty_id,
    v_plan.agreement_id, v_plan.id, v_plan.id, v_payoff.operation_id,
    v_payoff.original_amount_cents, input->>'reason',
    v_key, input - 'idempotencyKey',
    jsonb_build_object('payoffInstallmentId', v_payoff.id, 'restoredInstallmentIds', to_jsonb(v_restored)),
    auth.uid()
  ) returning id into v_operation_id;

  perform gestor_private.audit_receivable_operation(
    target_org_id, 'receivable_installments', v_payoff.id,
    jsonb_build_object('status', v_payoff.status),
    jsonb_build_object('status', 'CANCELLED'),
    jsonb_build_object('operation', 'EARLY_PAYOFF_CANCELLATION', 'operationId', v_operation_id,
      'restoredInstallmentIds', to_jsonb(v_restored))
  );

  v_response := jsonb_build_object(
    'operationId', v_operation_id,
    'operationNumber', v_operation_number,
    'payoffInstallmentId', v_payoff.id,
    'restoredInstallmentIds', coalesce(to_jsonb(v_restored), '[]'::jsonb)
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Renegociação
-- ---------------------------------------------------------------------------

-- Cancela (RENEGOTIATED) as parcelas em aberto do plano vigente e cria um plano
-- novo com os novos termos em snapshot. O plano anterior fica no histórico,
-- apontado por previous_plan_id. O cronograma do plano novo sai de
-- gestor_private.generate_receivable_installments, que reproduz buildInstallmentSchedule.
create or replace function gestor.command_renegotiate_agreement(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'receivables:renegotiate_agreement';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_plan gestor.receivable_plans%rowtype;
  v_today date := gestor_private.organization_today(target_org_id);
  v_as_of date := coalesce(nullif(input->>'asOfDate', '')::date, v_today);
  v_reason text := btrim(coalesce(input->>'reason', ''));
  v_include_late boolean := coalesce(nullif(input->>'includeLateCharges', '')::boolean, true);
  v_open_ids uuid[];
  v_nominal bigint;
  v_updated bigint;
  v_outstanding bigint;
  v_principal bigint;
  v_count integer := nullif(input->>'installmentCount', '')::integer;
  v_first_due date := nullif(input->>'firstDueDate', '')::date;
  v_frequency text := upper(coalesce(nullif(input->>'frequency', ''), 'MONTHLY'));
  v_rate integer;
  v_terms jsonb;
  v_new_plan_id uuid;
  v_operation_id uuid;
  v_operation_number text;
  v_schedule jsonb;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  perform gestor_private.assert_receivable_permission(target_org_id, 'receivables.write');

  if length(v_reason) < 3 then raise exception 'reason is required'; end if;
  if v_as_of < v_today then raise exception 'asOfDate cannot be in the past'; end if;

  select * into v_plan
  from gestor.receivable_plans
  where id = gestor_private.resolve_receivable_plan_id(target_org_id, input)
    and organization_id = target_org_id
  for update;
  if v_plan.id is null then raise exception 'receivable plan not found'; end if;
  if v_plan.status not in ('ACTIVE', 'SUSPENDED') then
    raise exception 'receivable plan cannot be renegotiated from current status';
  end if;
  if v_plan.installment_count is null then
    raise exception 'recurring plans cannot be renegotiated; register a standalone charge for the debt';
  end if;

  -- Termos novos (mesmos limites de validateChargeTerms em @yatta/domain).
  if v_count is null or v_count < 1 or v_count > 120 then
    raise exception 'installmentCount must be between 1 and 120';
  end if;
  if v_first_due is null or v_first_due < v_as_of then
    raise exception 'firstDueDate must be on or after asOfDate';
  end if;
  if v_count = 1 then v_frequency := 'ONCE'; end if;
  if v_frequency not in ('ONCE', 'WEEKLY', 'MONTHLY') then raise exception 'invalid frequency'; end if;

  -- Termos novos lidos por gestor_private.resolve_charge_terms (0003). Juros de
  -- parcelamento só em venda (constraint
  -- receivable_plans_financing_requires_monthly_price_sale), Tabela Price e
  -- frequência mensal; mora sempre mensal pro rata die no plano novo.
  v_rate := coalesce(gestor_private.charge_term_integer(input, 'financingMonthlyRateBasisPoints', 0, 2000), 0);
  if v_rate > 0 and v_plan.schedule_type <> 'VEHICLE_SALE' then
    raise exception 'financing interest requires an installment sale plan';
  end if;
  if v_rate > 0 and v_frequency <> 'MONTHLY' then
    raise exception 'financing interest requires monthly frequency';
  end if;
  if v_rate > 0 and upper(coalesce(nullif(input->>'amortizationMethod', ''), 'PRICE')) <> 'PRICE' then
    raise exception 'financing interest requires PRICE amortization';
  end if;
  v_terms := gestor_private.resolve_charge_terms(input, v_frequency, v_plan.schedule_type = 'VEHICLE_SALE');
  if v_terms->>'lateInterestMode' <> 'MONTHLY_PRO_RATA' then
    raise exception 'dailyInterestBasisPoints inválido: cobranças novas usam lateInterestMonthlyBasisPoints (mora mensal pro rata die).'
      using errcode = '22023';
  end if;

  perform 1
  from gestor.receivable_installments
  where receivable_plan_id = v_plan.id
  for update;

  select array_agg(i.id order by i.sequence)
  into v_open_ids
  from gestor.receivable_installments i
  where i.receivable_plan_id = v_plan.id
    and i.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
    and i.original_amount_cents - i.paid_amount_cents > 0;

  if v_open_ids is null then raise exception 'no open installments to renegotiate'; end if;

  if exists (
    select 1 from unnest(v_open_ids) as s(id)
    where gestor_private.receivable_installment_has_open_charge(s.id)
  ) then
    raise exception 'cancel issued charges of the open installments first';
  end if;

  select
    coalesce(sum(i.original_amount_cents - i.paid_amount_cents), 0)::bigint,
    coalesce(sum(calc.updated_amount_cents), 0)::bigint
  into v_nominal, v_updated
  from gestor.receivable_installments i
  left join lateral gestor_private.calculate_receivable_amount(i.id, v_as_of) calc on true
  where i.id = any(v_open_ids);

  v_outstanding := case when v_include_late then greatest(v_updated, v_nominal) else v_nominal end;
  v_principal := coalesce(nullif(input->>'principalCents', '')::bigint, v_outstanding);
  if v_principal <= 0 or v_principal > 100000000000 then
    raise exception 'invalid renegotiated principal';
  end if;
  if v_principal < v_count then raise exception 'invalid renegotiated principal'; end if;

  update gestor.receivable_installments
  set status = 'RENEGOTIATED',
      updated_at = timezone('utc', now())
  where id = any(v_open_ids);

  update gestor.receivable_plans
  set status = 'RENEGOTIATED',
      updated_at = timezone('utc', now())
  where id = v_plan.id;

  -- O histórico é imutável: o id da operação é gerado antes, o plano novo é
  -- criado com ele no snapshot e só então a operação é gravada com result_plan_id.
  v_operation_id := gen_random_uuid();

  insert into gestor.receivable_plans (
    organization_id, agreement_id, counterparty_id, schedule_type, frequency,
    principal_cents, installment_count, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    early_payment_discount_basis_points, early_discount_days_before_due,
    financing_monthly_rate_basis_points, amortization_method,
    late_interest_monthly_basis_points, late_interest_mode, charge_terms_locked_at,
    correction_mode, correction_reference, status, terms_snapshot,
    asset_id, charge_category, description, previous_plan_id
  ) values (
    target_org_id, v_plan.agreement_id, v_plan.counterparty_id, v_plan.schedule_type, v_frequency,
    v_principal, v_count, v_first_due,
    case when extract(day from v_first_due)::integer <= 28 then extract(day from v_first_due)::integer end,
    (v_terms->>'lateFeeBasisPoints')::integer,
    (v_terms->>'dailyInterestBasisPoints')::integer,
    (v_terms->>'graceDays')::integer,
    (v_terms->>'earlyPaymentDiscountBasisPoints')::integer,
    (v_terms->>'earlyDiscountDaysBeforeDue')::integer,
    (v_terms->>'financingMonthlyRateBasisPoints')::integer,
    v_terms->>'amortizationMethod',
    (v_terms->>'lateInterestMonthlyBasisPoints')::integer,
    v_terms->>'lateInterestMode',
    timezone('utc', now()),
    'NONE', null, 'ACTIVE',
    jsonb_build_object(
      'chargeTerms', v_terms,
      'renegotiation', jsonb_build_object(
        'operationId', v_operation_id,
        'previousPlanId', v_plan.id,
        'reason', v_reason,
        'asOfDate', v_as_of,
        'outstandingCents', v_outstanding
      ),
      'createdAt', timezone('utc', now())
    ),
    v_plan.asset_id, v_plan.charge_category, v_plan.description, v_plan.id
  ) returning id into v_new_plan_id;

  perform gestor_private.generate_receivable_installments(v_new_plan_id);

  v_operation_number := gestor_private.next_number(target_org_id, 'RECEIVABLE_OPERATION');
  insert into gestor.receivable_operations (
    organization_id, number, operation_type, counterparty_id, agreement_id,
    id, source_plan_id, result_plan_id, amount_cents, discount_cents, reason, idempotency_key,
    request_snapshot, result_snapshot, created_by
  ) values (
    target_org_id, v_operation_number, 'RENEGOTIATION', v_plan.counterparty_id, v_plan.agreement_id,
    v_operation_id, v_plan.id, v_new_plan_id, v_principal, greatest(v_outstanding - v_principal, 0), v_reason, v_key,
    input - 'idempotencyKey',
    jsonb_build_object(
      'asOfDate', v_as_of,
      'renegotiatedInstallmentIds', to_jsonb(v_open_ids),
      'nominalOpenCents', v_nominal,
      'updatedOpenCents', v_updated,
      'outstandingCents', v_outstanding,
      'includeLateCharges', v_include_late,
      -- Termos efetivos do plano anterior (inclui planos legados DAILY_SIMPLE).
      'previousTerms', gestor_private.receivable_plan_charge_terms(v_plan.id),
      'newTerms', v_terms
    ),
    auth.uid()
  );

  update gestor.receivable_installments
  set operation_id = v_operation_id
  where id = any(v_open_ids)
     or receivable_plan_id = v_new_plan_id;

  update gestor.asset_agreements
  set status = 'ACTIVE', updated_at = timezone('utc', now())
  where id = v_plan.agreement_id
    and organization_id = target_org_id
    and status = 'OVERDUE';

  select coalesce(jsonb_agg(jsonb_build_object(
    'installmentId', i.id,
    'sequence', i.sequence,
    'dueDate', i.due_date,
    'amountCents', i.original_amount_cents,
    'principalCents', i.principal_cents,
    'interestCents', i.interest_cents
  ) order by i.sequence), '[]'::jsonb)
  into v_schedule
  from gestor.receivable_installments i
  where i.receivable_plan_id = v_new_plan_id;

  perform gestor_private.audit_receivable_operation(
    target_org_id, 'receivable_plans', v_plan.id,
    jsonb_build_object('status', v_plan.status, 'receivablePlanId', v_plan.id),
    jsonb_build_object('status', 'RENEGOTIATED', 'newReceivablePlanId', v_new_plan_id),
    jsonb_build_object('operation', 'RENEGOTIATION', 'operationId', v_operation_id,
      'outstandingCents', v_outstanding, 'principalCents', v_principal, 'newTerms', v_terms)
  );

  v_response := jsonb_build_object(
    'operationId', v_operation_id,
    'operationNumber', v_operation_number,
    'previousPlanId', v_plan.id,
    'receivablePlanId', v_new_plan_id,
    'renegotiatedInstallmentIds', to_jsonb(v_open_ids),
    'nominalOpenCents', v_nominal,
    'outstandingCents', v_outstanding,
    'principalCents', v_principal,
    'chargeTerms', v_terms,
    'installments', v_schedule
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Leitura para a tela /cobrancas/operacoes
-- ---------------------------------------------------------------------------

create or replace view gestor.app_receivable_operation_plans
with (security_invoker = true)
as
select
  rp.id,
  rp.organization_id,
  rp.schedule_type,
  rp.status,
  rp.agreement_id,
  ag.number as agreement_number,
  ag.agreement_type,
  ag.status as agreement_status,
  rp.counterparty_id,
  cp.display_name as customer,
  coalesce(rp.asset_id, ag.asset_id) as asset_id,
  a.name as asset_name,
  rp.charge_category,
  rp.description,
  rp.frequency,
  rp.principal_cents,
  rp.installment_count,
  rp.first_due_date,
  rp.financing_monthly_rate_basis_points,
  rp.amortization_method,
  rp.late_fee_basis_points,
  rp.late_interest_monthly_basis_points,
  rp.grace_days,
  rp.early_payment_discount_basis_points,
  rp.previous_plan_id,
  coalesce(open_items.open_installments, 0)::integer as open_installments,
  coalesce(open_items.overdue_installments, 0)::integer as overdue_installments,
  coalesce(open_items.open_balance_cents, 0)::bigint as open_balance_cents,
  coalesce(open_items.updated_balance_cents, 0)::bigint as updated_balance_cents,
  open_items.next_due_date,
  rp.created_at
from gestor.receivable_plans rp
join gestor.counterparties cp
  on cp.id = rp.counterparty_id and cp.organization_id = rp.organization_id
left join gestor.asset_agreements ag
  on ag.id = rp.agreement_id and ag.organization_id = rp.organization_id
left join gestor.business_assets a
  on a.id = coalesce(rp.asset_id, ag.asset_id) and a.organization_id = rp.organization_id
left join lateral (
  select
    count(*) as open_installments,
    count(*) filter (where i.due_date < current_date) as overdue_installments,
    sum(i.original_amount_cents - i.paid_amount_cents) as open_balance_cents,
    sum(calc.updated_amount_cents) as updated_balance_cents,
    min(i.due_date) as next_due_date
  from gestor.receivable_installments i
  left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true
  where i.receivable_plan_id = rp.id
    and i.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID', 'OVERDUE')
    and i.original_amount_cents - i.paid_amount_cents > 0
) open_items on true;

create or replace view gestor.app_receivable_operation_installments
with (security_invoker = true)
as
select
  i.id,
  i.organization_id,
  i.receivable_plan_id,
  i.sequence,
  i.due_date,
  i.original_amount_cents,
  i.paid_amount_cents,
  i.principal_cents,
  i.interest_cents,
  i.status,
  i.installment_kind,
  i.operation_id,
  i.replacement_installment_id
from gestor.receivable_installments i;

grant select on gestor.app_receivable_operation_plans to authenticated, service_role;
grant select on gestor.app_receivable_operation_installments to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 9. Permissões de execução
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.guard_receivable_module_write() from public, anon, authenticated;
revoke all on function gestor_private.early_payoff_present_value_cents(bigint, integer, integer) from public, anon;
revoke all on function gestor_private.receivable_installment_has_open_charge(uuid) from public, anon;
revoke all on function gestor_private.audit_receivable_operation(uuid, text, uuid, jsonb, jsonb, jsonb) from public, anon;
revoke all on function gestor_private.assert_receivable_permission(uuid, text) from public, anon;
revoke all on function gestor_private.organization_today(uuid) from public, anon;
revoke all on function gestor_private.receivable_early_payoff_quote(uuid, uuid, date, text, integer) from public, anon;
revoke all on function gestor_private.resolve_receivable_plan_id(uuid, jsonb) from public, anon;
revoke all on function gestor.command_create_standalone_charge(jsonb) from public, anon;
revoke all on function gestor.command_quote_early_payoff(jsonb) from public, anon;
revoke all on function gestor.command_execute_early_payoff(jsonb) from public, anon;
revoke all on function gestor.command_cancel_early_payoff(jsonb) from public, anon;
revoke all on function gestor.command_renegotiate_agreement(jsonb) from public, anon;

grant execute on function gestor_private.early_payoff_present_value_cents(bigint, integer, integer)
  to authenticated, service_role;
grant execute on function gestor_private.receivable_early_payoff_quote(uuid, uuid, date, text, integer)
  to service_role;
grant execute on function gestor.command_create_standalone_charge(jsonb) to authenticated, service_role;
grant execute on function gestor.command_quote_early_payoff(jsonb) to authenticated, service_role;
grant execute on function gestor.command_execute_early_payoff(jsonb) to authenticated, service_role;
grant execute on function gestor.command_cancel_early_payoff(jsonb) to authenticated, service_role;
grant execute on function gestor.command_renegotiate_agreement(jsonb) to authenticated, service_role;

commit;

reset search_path;
