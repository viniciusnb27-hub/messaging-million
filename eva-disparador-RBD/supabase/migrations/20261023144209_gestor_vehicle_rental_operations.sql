-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170018_vehicle_rental_operations.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- EVA Flow / Celomar: operação da locação semanal de veículos para motoristas
-- de aplicativo (frente 18).
--
-- O contrato de locação continua nascendo em command_create_vehicle_rental
-- (asset_agreements + vehicle_rentals + receivable_plans). Esta migration
-- acrescenta a operação contínua em volta dele:
--   * calendário semanal: cobranças geradas sempre algumas semanas à frente
--     por job idempotente, inclusive para contrato sem data de fim;
--   * caução: cobrança, compensação, retenção e devolução no acerto final;
--   * vistorias de entrega, troca, periódica e devolução com km, combustível,
--     avarias e fotos em bucket privado;
--   * excedente de km por período ou na devolução;
--   * multas de trânsito repassadas como cobrança avulsa;
--   * bloqueio do contrato após X dias de atraso, sem ação no veículo;
--   * troca de veículo no meio do contrato e encerramento com acerto final.
--
-- Todas as cobranças da locação são parcelas do mesmo plano de recebíveis
-- (receivable_installments). Emissão Pix/boleto, webhook e segunda via
-- continuam no fluxo existente (create-charge). A tabela
-- vehicle_rental_charges classifica cada parcela (aluguel, caução, multa...).
--
-- Escrita somente pelos comandos SECURITY DEFINER abaixo. Leitura por RLS com
-- leases.read/leases.write e módulo vehicle_rentals habilitado.
--
-- As regras de cálculo têm espelho em TypeScript em
-- apps/web/src/components/rentals/rental-rules.ts (testes vitest) e os mesmos
-- números são conferidos em supabase/tests/005_vehicle_rental_operations.test.sql.

-- ---------------------------------------------------------------------------
-- 1. Tabelas
-- ---------------------------------------------------------------------------

-- Padrões do parceiro. Cada contrato copia os valores no nascimento e pode
-- ser ajustado depois por command_rental_update_settings.
create table if not exists gestor.vehicle_rental_settings (
  organization_id uuid primary key references gestor.organizations(id),
  weeks_ahead integer not null default 4 check (weeks_ahead between 1 and 12),
  block_after_days_late integer not null default 3
    check (block_after_days_late between 1 and 90),
  excess_mileage_mode text not null default 'ON_RETURN'
    check (excess_mileage_mode in ('ON_RETURN', 'PER_PERIOD')),
  fuel_charge_per_eighth_cents bigint not null default 0
    check (fuel_charge_per_eighth_cents >= 0),
  updated_by uuid,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

-- Estado operacional 1:1 com o contrato de locação semanal.
create table if not exists gestor.vehicle_rental_operations (
  agreement_id uuid primary key references gestor.asset_agreements(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  receivable_plan_id uuid not null unique references gestor.receivable_plans(id),
  initial_asset_id uuid not null references gestor.business_assets(id),
  period_days integer not null default 7 check (period_days = 7),
  weekly_amount_cents bigint not null check (weekly_amount_cents > 0),
  weeks_ahead integer not null default 4 check (weeks_ahead between 1 and 12),
  block_after_days_late integer not null default 3
    check (block_after_days_late between 1 and 90),
  excess_mileage_mode text not null default 'ON_RETURN'
    check (excess_mileage_mode in ('ON_RETURN', 'PER_PERIOD')),
  fuel_charge_per_eighth_cents bigint not null default 0
    check (fuel_charge_per_eighth_cents >= 0),
  operational_status text not null default 'AWAITING_DELIVERY'
    check (operational_status in (
      'AWAITING_DELIVERY',
      'ON_RENT',
      'SETTLEMENT_PENDING',
      'CLOSED'
    )),
  delivered_at timestamptz,
  returned_at timestamptz,
  closed_at timestamptz,
  is_blocked boolean not null default false,
  block_source text check (block_source is null or block_source in ('AUTOMATIC', 'MANUAL')),
  blocked_at timestamptz,
  block_reason text,
  unblocked_at timestamptz,
  -- Desbloqueio manual: atrasos de vencimentos anteriores a esta data não
  -- bloqueiam de novo automaticamente.
  manual_unblock_at timestamptz,
  last_generated_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  check (
    (is_blocked and block_source is not null and blocked_at is not null)
    or (not is_blocked and block_source is null)
  )
);

create index if not exists vehicle_rental_operations_status_idx
  on gestor.vehicle_rental_operations(organization_id, operational_status, is_blocked);

-- Classificação de cada parcela do plano da locação.
create table if not exists gestor.vehicle_rental_charges (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  installment_id uuid not null unique
    references gestor.receivable_installments(id) on delete cascade,
  charge_kind text not null check (charge_kind in (
    'RENT',
    'SECURITY_DEPOSIT',
    'EXCESS_MILEAGE',
    'TRAFFIC_FINE',
    'DAMAGE',
    'FUEL',
    'CLEANING',
    'OTHER'
  )),
  period_index integer check (period_index is null or period_index > 0),
  period_start date,
  period_end date,
  asset_id uuid references gestor.business_assets(id),
  source_id uuid,
  description text not null,
  created_by uuid,
  created_at timestamptz not null default timezone('utc', now()),
  check (
    (charge_kind = 'RENT'
      and period_index is not null
      and period_start is not null
      and period_end is not null
      and period_end >= period_start)
    or
    (charge_kind <> 'RENT' and period_index is null)
  )
);

-- Idempotência do calendário: uma única cobrança de aluguel por semana.
create unique index if not exists vehicle_rental_charges_rent_period_uidx
  on gestor.vehicle_rental_charges(agreement_id, period_index)
  where charge_kind = 'RENT';
create index if not exists vehicle_rental_charges_kind_idx
  on gestor.vehicle_rental_charges(organization_id, agreement_id, charge_kind);

-- Vistorias. fuel_level_eighths: 0 = vazio, 8 = cheio.
create table if not exists gestor.vehicle_rental_inspections (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  asset_id uuid not null references gestor.business_assets(id),
  inspection_kind text not null check (inspection_kind in (
    'DELIVERY',
    'RETURN',
    'SWAP_OUT',
    'SWAP_IN',
    'PERIODIC'
  )),
  performed_at timestamptz not null,
  mileage integer not null check (mileage >= 0),
  fuel_level_eighths integer not null check (fuel_level_eighths between 0 and 8),
  damages jsonb not null default '[]'::jsonb check (jsonb_typeof(damages) = 'array'),
  checklist jsonb not null default '{}'::jsonb check (jsonb_typeof(checklist) = 'object'),
  notes text,
  performed_by uuid,
  created_at timestamptz not null default timezone('utc', now())
);

create index if not exists vehicle_rental_inspections_agreement_idx
  on gestor.vehicle_rental_inspections(agreement_id, performed_at);

-- Fotos no bucket privado vehicle-rental-inspections, caminho
-- <organization_id>/<agreement_id>/<inspection_id>/<photo_id>.<ext>.
-- Upload e leitura somente por URL assinada emitida pela Edge Function
-- rental-operations com service role; o bucket não tem política direta.
create table if not exists gestor.vehicle_rental_inspection_photos (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  inspection_id uuid not null references gestor.vehicle_rental_inspections(id) on delete cascade,
  bucket text not null default 'gestor-vehicle-rental-inspections'
    check (bucket = 'gestor-vehicle-rental-inspections'),
  object_path text not null unique,
  mime_type text not null
    check (mime_type in ('image/jpeg', 'image/png', 'image/webp', 'image/heic')),
  byte_size bigint not null check (byte_size > 0 and byte_size <= 10485760),
  caption text,
  status text not null default 'PENDING_UPLOAD'
    check (status in ('PENDING_UPLOAD', 'UPLOADED')),
  created_by uuid,
  created_at timestamptz not null default timezone('utc', now()),
  uploaded_at timestamptz
);

create index if not exists vehicle_rental_inspection_photos_inspection_idx
  on gestor.vehicle_rental_inspection_photos(inspection_id);

-- Leituras de hodômetro do contrato em ordem de registro. Base do excedente.
create table if not exists gestor.vehicle_rental_odometer_readings (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  asset_id uuid not null references gestor.business_assets(id),
  reading_kind text not null check (reading_kind in (
    'DELIVERY',
    'CHECKPOINT',
    'SWAP_OUT',
    'SWAP_IN',
    'RETURN'
  )),
  mileage integer not null check (mileage >= 0),
  read_at timestamptz not null,
  reading_order bigint generated always as identity,
  inspection_id uuid references gestor.vehicle_rental_inspections(id),
  created_by uuid,
  created_at timestamptz not null default timezone('utc', now()),
  unique (reading_order)
);

create index if not exists vehicle_rental_odometer_readings_agreement_idx
  on gestor.vehicle_rental_odometer_readings(agreement_id, reading_order);

-- Apuração do excedente de km. Uma apuração por leitura final (idempotente),
-- inclusive sem excedente, para a janela seguinte começar dali.
create table if not exists gestor.vehicle_rental_mileage_charges (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  from_reading_id uuid not null references gestor.vehicle_rental_odometer_readings(id),
  to_reading_id uuid not null unique references gestor.vehicle_rental_odometer_readings(id),
  -- Valores acumulados desde a primeira leitura do contrato até to_reading.
  days integer not null check (days >= 0),
  periods integer not null check (periods >= 1),
  allowance_km integer check (allowance_km is null or allowance_km >= 0),
  driven_km integer not null check (driven_km >= 0),
  -- km cobrados nesta apuração (acumulado excedente − já cobrado).
  excess_km integer not null check (excess_km >= 0),
  cents_per_km bigint not null default 0 check (cents_per_km >= 0),
  amount_cents bigint not null default 0 check (amount_cents >= 0),
  installment_id uuid references gestor.receivable_installments(id),
  created_at timestamptz not null default timezone('utc', now())
);

-- Multas de trânsito com auto de infração.
create table if not exists gestor.vehicle_rental_traffic_fines (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  asset_id uuid not null references gestor.business_assets(id),
  notice_number text not null check (length(btrim(notice_number)) between 3 and 40),
  infraction_at timestamptz not null,
  infraction_code text,
  description text not null,
  location text,
  authority text,
  amount_cents bigint not null check (amount_cents > 0),
  admin_fee_cents bigint not null default 0 check (admin_fee_cents >= 0),
  driver_share_basis_points integer not null default 10000
    check (driver_share_basis_points between 0 and 10000),
  charged_amount_cents bigint not null default 0 check (charged_amount_cents >= 0),
  due_date date,
  status text not null default 'REGISTERED' check (status in (
    'REGISTERED',
    'CHARGED',
    'OWNER_RESPONSIBILITY',
    'CONTESTED',
    'CANCELLED'
  )),
  installment_id uuid references gestor.receivable_installments(id),
  status_reason text,
  created_by uuid,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, notice_number)
);

create index if not exists vehicle_rental_traffic_fines_agreement_idx
  on gestor.vehicle_rental_traffic_fines(agreement_id, infraction_at);

-- Caução. O valor pago é a soma das parcelas SECURITY_DEPOSIT.
create table if not exists gestor.vehicle_rental_deposits (
  agreement_id uuid primary key references gestor.asset_agreements(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  amount_cents bigint not null default 0 check (amount_cents >= 0),
  status text not null default 'NOT_CHARGED' check (status in (
    'NONE',
    'NOT_CHARGED',
    'CHARGED',
    'SETTLED',
    'CANCELLED'
  )),
  applied_cents bigint not null default 0 check (applied_cents >= 0),
  retained_cents bigint not null default 0 check (retained_cents >= 0),
  refund_cents bigint not null default 0 check (refund_cents >= 0),
  refund_status text not null default 'NOT_APPLICABLE'
    check (refund_status in ('NOT_APPLICABLE', 'ON_HOLD', 'PENDING', 'DONE')),
  refunded_at timestamptz,
  refund_reference text,
  retention_reason text,
  charged_at timestamptz,
  settled_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

-- Troca de veículo no meio do contrato.
create table if not exists gestor.vehicle_rental_vehicle_swaps (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  from_asset_id uuid not null references gestor.business_assets(id),
  to_asset_id uuid not null references gestor.business_assets(id),
  swapped_at timestamptz not null,
  reason text not null,
  out_inspection_id uuid not null references gestor.vehicle_rental_inspections(id),
  in_inspection_id uuid not null references gestor.vehicle_rental_inspections(id),
  previous_weekly_amount_cents bigint not null,
  new_weekly_amount_cents bigint not null check (new_weekly_amount_cents > 0),
  repriced_installments integer not null default 0,
  created_by uuid,
  created_at timestamptz not null default timezone('utc', now()),
  check (from_asset_id <> to_asset_id)
);

create index if not exists vehicle_rental_vehicle_swaps_agreement_idx
  on gestor.vehicle_rental_vehicle_swaps(agreement_id, swapped_at);

-- Acerto final na devolução.
create table if not exists gestor.vehicle_rental_settlements (
  agreement_id uuid primary key references gestor.asset_agreements(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  returned_at timestamptz not null,
  return_inspection_id uuid not null references gestor.vehicle_rental_inspections(id),
  deposit_action text not null check (deposit_action in ('APPLY', 'REFUND_ALL', 'RETAIN_ALL')),
  closing_charges_cents bigint not null default 0 check (closing_charges_cents >= 0),
  open_balance_before_offset_cents bigint not null default 0
    check (open_balance_before_offset_cents >= 0),
  deposit_paid_cents bigint not null default 0 check (deposit_paid_cents >= 0),
  deposit_applied_cents bigint not null default 0 check (deposit_applied_cents >= 0),
  deposit_retained_cents bigint not null default 0 check (deposit_retained_cents >= 0),
  deposit_refund_cents bigint not null default 0 check (deposit_refund_cents >= 0),
  remaining_due_cents bigint not null default 0 check (remaining_due_cents >= 0),
  cancelled_future_rent integer not null default 0,
  lines jsonb not null default '[]'::jsonb,
  warnings jsonb not null default '[]'::jsonb,
  status text not null default 'PENDING_PAYMENT'
    check (status in ('PENDING_PAYMENT', 'SETTLED')),
  created_by uuid,
  created_at timestamptz not null default timezone('utc', now()),
  settled_at timestamptz,
  check (deposit_applied_cents + deposit_retained_cents + deposit_refund_cents = deposit_paid_cents)
);

-- Linha do tempo da locação.
create table if not exists gestor.vehicle_rental_timeline (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id) on delete cascade,
  event_type text not null check (event_type in (
    'OPERATION_STARTED',
    'DELIVERED',
    'INSPECTION',
    'MILEAGE',
    'RENT_SCHEDULED',
    'CHARGE_ADDED',
    'DEPOSIT_CHARGED',
    'DEPOSIT_REFUNDED',
    'EXCESS_MILEAGE',
    'TRAFFIC_FINE',
    'TRAFFIC_FINE_STATUS',
    'VEHICLE_SWAPPED',
    'BLOCKED',
    'UNBLOCKED',
    'SETTINGS_UPDATED',
    'RETURNED',
    'REOPENED',
    'CLOSED'
  )),
  summary text not null,
  payload jsonb not null default '{}'::jsonb,
  occurred_at timestamptz not null default timezone('utc', now()),
  actor_id uuid,
  created_at timestamptz not null default timezone('utc', now())
);

create index if not exists vehicle_rental_timeline_agreement_idx
  on gestor.vehicle_rental_timeline(agreement_id, occurred_at desc);

create trigger vehicle_rental_settings_touch_updated_at
before update on gestor.vehicle_rental_settings
for each row execute function gestor_private.touch_updated_at();
create trigger vehicle_rental_operations_touch_updated_at
before update on gestor.vehicle_rental_operations
for each row execute function gestor_private.touch_updated_at();
create trigger vehicle_rental_traffic_fines_touch_updated_at
before update on gestor.vehicle_rental_traffic_fines
for each row execute function gestor_private.touch_updated_at();
create trigger vehicle_rental_deposits_touch_updated_at
before update on gestor.vehicle_rental_deposits
for each row execute function gestor_private.touch_updated_at();

-- Bucket privado das fotos de vistoria.
do $$
begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values (
      'gestor-vehicle-rental-inspections',
      'gestor-vehicle-rental-inspections',
      false,
      10485760,
      array['image/jpeg', 'image/png', 'image/webp', 'image/heic']
    )
    on conflict (id) do update
    set public = false,
        file_size_limit = excluded.file_size_limit,
        allowed_mime_types = excluded.allowed_mime_types;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Regras puras (espelho de rental-rules.ts)
-- ---------------------------------------------------------------------------

-- Semana n (1..): início = início do contrato + 7 * (n - 1).
create or replace function gestor_private.vehicle_rental_period_start(
  contract_start date,
  period_index integer,
  period_days integer default 7
)
returns date
language sql
immutable
as $$
  select contract_start + (period_days * (period_index - 1));
$$;

-- Vencimento da semana n: primeiro vencimento + 7 * (n - 1). O dia da semana
-- do vencimento fica fixo ("toda segunda").
create or replace function gestor_private.vehicle_rental_period_due_date(
  first_due_date date,
  period_index integer,
  period_days integer default 7
)
returns date
language sql
immutable
as $$
  select first_due_date + (period_days * (period_index - 1));
$$;

-- Data de negócio da locação (fuso do Celomar), usada no lugar de
-- current_date, que segue o fuso da sessão (UTC no Supabase).
create or replace function gestor_private.vehicle_rental_today()
returns date
language sql
stable
as $$
  select (timezone('America/Sao_Paulo', now()))::date;
$$;

-- Semanas de franquia acumuladas desde a primeira leitura do contrato:
-- semana iniciada conta inteira, mínimo de uma.
create or replace function gestor_private.vehicle_rental_allowance_periods(
  elapsed_days integer,
  period_days integer default 7
)
returns integer
language sql
immutable
as $$
  select greatest(1, ceil(greatest(elapsed_days, 0)::numeric / period_days)::integer);
$$;

-- Valor da multa repassada: parte do motorista arredondada + taxa
-- administrativa. Sem repasse quando a parte é zero.
create or replace function gestor_private.vehicle_rental_fine_charge_cents(
  amount_cents bigint,
  driver_share_basis_points integer,
  admin_fee_cents bigint
)
returns bigint
language sql
immutable
as $$
  select case
    when driver_share_basis_points <= 0 then 0::bigint
    else round((amount_cents::numeric * driver_share_basis_points) / 10000)::bigint
      + coalesce(admin_fee_cents, 0)
  end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Apoio interno
-- ---------------------------------------------------------------------------

create or replace function gestor_private.vehicle_rental_assert_access(
  target_organization_id uuid,
  require_write boolean
)
returns void
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
begin
  if target_organization_id is null then
    raise exception 'organizationId is required';
  end if;
  -- Service role e rotinas internas já foram autorizadas por quem chamou.
  if auth.uid() is null or auth.role() = 'service_role' then
    return;
  end if;
  if not gestor_private.tenant_has_module(target_organization_id, 'vehicle_rentals') then
    raise exception 'Tenant vertical module is not enabled for this operation'
      using errcode = '42501';
  end if;
  if require_write then
    if not gestor_private.has_permission(target_organization_id, 'leases.write') then
      raise exception 'Lease permission required' using errcode = '42501';
    end if;
  elsif not (
    gestor_private.has_permission(target_organization_id, 'leases.read')
    or gestor_private.has_permission(target_organization_id, 'leases.write')
  ) then
    raise exception 'Lease permission required' using errcode = '42501';
  end if;
end;
$$;

create or replace function gestor_private.vehicle_rental_begin_idempotent(
  target_scope text,
  target_key text,
  target_request jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_hash text;
  v_response jsonb;
begin
  if target_key is null or length(target_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(target_scope || ':' || target_key, 0));

  select k.request_hash, k.response_body
  into v_hash, v_response
  from gestor.idempotency_keys k
  where k.scope = target_scope
    and k.idempotency_key = target_key
    and (k.expires_at is null or k.expires_at > timezone('utc', now()))
  limit 1;
  if not found then return null; end if;
  if v_hash is distinct from md5(target_request::text) then
    raise exception 'idempotency key reused with a different request';
  end if;
  return v_response;
end;
$$;

-- Grava a resposta idempotente. Usa md5 (nativo) em vez de digest(): no
-- Supabase o pgcrypto fica no schema extensions, fora do search_path destas
-- funções. Os escopos rental:* são exclusivos desta migration.
create or replace function gestor_private.vehicle_rental_save_idempotent(
  target_organization_id uuid,
  target_scope text,
  target_key text,
  target_request jsonb,
  target_response jsonb
)
returns void
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  insert into gestor.idempotency_keys (
    organization_id, scope, idempotency_key, request_hash, response_status,
    response_body, expires_at
  ) values (
    target_organization_id, target_scope, target_key, md5(target_request::text), 200,
    target_response, timezone('utc', now()) + interval '7 days'
  )
  on conflict (scope, idempotency_key) do update
  set request_hash = excluded.request_hash,
      response_body = excluded.response_body,
      response_status = excluded.response_status,
      expires_at = excluded.expires_at
  where gestor.idempotency_keys.request_hash = excluded.request_hash
     or gestor.idempotency_keys.expires_at <= timezone('utc', now());
  if not found then
    raise exception 'idempotency key reused with a different request';
  end if;
end;
$$;

create or replace function gestor_private.vehicle_rental_log(
  target_agreement_id uuid,
  target_event_type text,
  target_summary text,
  target_payload jsonb default '{}'::jsonb,
  target_occurred_at timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_id uuid;
begin
  insert into gestor.vehicle_rental_timeline (
    organization_id, agreement_id, event_type, summary, payload, occurred_at, actor_id
  )
  select
    ag.organization_id,
    ag.id,
    target_event_type,
    target_summary,
    coalesce(target_payload, '{}'::jsonb),
    coalesce(target_occurred_at, timezone('utc', now())),
    auth.uid()
  from gestor.asset_agreements ag
  where ag.id = target_agreement_id
  returning id into v_id;
  return v_id;
end;
$$;

-- Cria o estado operacional para uma locação semanal. Locações diárias e
-- mensais continuam no gerador genérico de recebíveis.
create or replace function gestor_private.vehicle_rental_ensure_operations(target_agreement_id uuid)
returns gestor.vehicle_rental_operations
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_vr gestor.vehicle_rentals%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_settings gestor.vehicle_rental_settings%rowtype;
begin
  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = target_agreement_id;
  if found then return v_ops; end if;

  select * into v_ag
  from gestor.asset_agreements
  where id = target_agreement_id
    and agreement_type = 'VEHICLE_RENTAL';
  if not found then return null; end if;

  select * into v_vr from gestor.vehicle_rentals where agreement_id = v_ag.id;
  select * into v_plan from gestor.receivable_plans where agreement_id = v_ag.id;
  if v_vr.agreement_id is null
     or v_plan.id is null
     or v_vr.rental_frequency <> 'WEEKLY'
     or v_plan.frequency <> 'WEEKLY' then
    return null;
  end if;

  select * into v_settings
  from gestor.vehicle_rental_settings
  where organization_id = v_ag.organization_id;

  insert into gestor.vehicle_rental_operations (
    agreement_id, organization_id, receivable_plan_id, initial_asset_id,
    weekly_amount_cents, weeks_ahead, block_after_days_late,
    excess_mileage_mode, fuel_charge_per_eighth_cents, operational_status, closed_at
  ) values (
    v_ag.id,
    v_ag.organization_id,
    v_plan.id,
    v_ag.asset_id,
    v_vr.rental_amount_cents,
    coalesce(v_settings.weeks_ahead, 4),
    coalesce(v_settings.block_after_days_late, 3),
    coalesce(v_settings.excess_mileage_mode, 'ON_RETURN'),
    coalesce(v_settings.fuel_charge_per_eighth_cents, 0),
    case
      when v_ag.status in ('COMPLETED', 'TERMINATED', 'CANCELLED') then 'CLOSED'
      else 'AWAITING_DELIVERY'
    end,
    case
      when v_ag.status in ('COMPLETED', 'TERMINATED', 'CANCELLED')
        then coalesce(v_ag.terminated_at, timezone('utc', now()))
      else null
    end
  )
  on conflict (agreement_id) do nothing;

  insert into gestor.vehicle_rental_deposits (agreement_id, organization_id, amount_cents, status)
  values (
    v_ag.id,
    v_ag.organization_id,
    v_vr.security_deposit_cents,
    case when v_vr.security_deposit_cents > 0 then 'NOT_CHARGED' else 'NONE' end
  )
  on conflict (agreement_id) do nothing;

  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = target_agreement_id;
  return v_ops;
end;
$$;

-- Trava o contrato e devolve o estado operacional (cria se faltar).
create or replace function gestor_private.vehicle_rental_lock(
  target_organization_id uuid,
  target_agreement_id uuid
)
returns gestor.vehicle_rental_operations
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ag gestor.asset_agreements%rowtype;
  v_ops gestor.vehicle_rental_operations%rowtype;
begin
  select * into v_ag
  from gestor.asset_agreements
  where id = target_agreement_id
    and organization_id = target_organization_id
  for update;
  if not found or v_ag.agreement_type <> 'VEHICLE_RENTAL' then
    raise exception 'rental agreement not found';
  end if;

  v_ops := gestor_private.vehicle_rental_ensure_operations(v_ag.id);
  if v_ops.agreement_id is null then
    raise exception 'only weekly vehicle rentals are supported by rental operations';
  end if;

  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = v_ag.id
  for update;
  return v_ops;
end;
$$;

-- Nova parcela no plano da locação, classificada em vehicle_rental_charges.
-- Quem chama já segura a trava do contrato.
create or replace function gestor_private.vehicle_rental_add_charge(
  target_agreement_id uuid,
  target_kind text,
  target_amount_cents bigint,
  target_due_date date,
  target_description text,
  target_period_index integer default null,
  target_period_start date default null,
  target_period_end date default null,
  target_asset_id uuid default null,
  target_source_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_sequence integer;
  v_installment_id uuid;
begin
  if target_amount_cents is null or target_amount_cents <= 0 then
    raise exception 'charge amount must be positive';
  end if;
  if target_due_date is null then
    raise exception 'charge due date is required';
  end if;
  if nullif(btrim(coalesce(target_description, '')), '') is null then
    raise exception 'charge description is required';
  end if;

  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = target_agreement_id;
  if not found then raise exception 'rental operations not found'; end if;

  select * into v_plan
  from gestor.receivable_plans
  where id = v_ops.receivable_plan_id
  for update;
  if v_plan.status not in ('DRAFT', 'ACTIVE', 'SUSPENDED') then
    raise exception 'receivable plan is not open for new charges';
  end if;

  select coalesce(max(sequence), 0) + 1 into v_sequence
  from gestor.receivable_installments
  where receivable_plan_id = v_plan.id;

  insert into gestor.receivable_installments (
    organization_id, receivable_plan_id, sequence, due_date,
    original_amount_cents, status
  ) values (
    v_plan.organization_id,
    v_plan.id,
    v_sequence,
    target_due_date,
    target_amount_cents,
    case
      when v_plan.status <> 'ACTIVE' then 'PLANNED'
      when target_due_date < gestor_private.vehicle_rental_today() then 'OVERDUE'
      else 'OPEN'
    end
  )
  returning id into v_installment_id;

  insert into gestor.vehicle_rental_charges (
    organization_id, agreement_id, installment_id, charge_kind, period_index,
    period_start, period_end, asset_id, source_id, description, created_by
  ) values (
    v_plan.organization_id,
    target_agreement_id,
    v_installment_id,
    target_kind,
    target_period_index,
    target_period_start,
    target_period_end,
    target_asset_id,
    target_source_id,
    target_description,
    auth.uid()
  );

  return v_installment_id;
end;
$$;

-- Leitura de hodômetro: não pode voltar no mesmo veículo dentro do contrato.
create or replace function gestor_private.vehicle_rental_add_reading(
  target_agreement_id uuid,
  target_asset_id uuid,
  target_kind text,
  target_mileage integer,
  target_read_at timestamptz,
  target_inspection_id uuid default null
)
returns gestor.vehicle_rental_odometer_readings
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_last integer;
  v_row gestor.vehicle_rental_odometer_readings%rowtype;
  v_org uuid;
begin
  if target_mileage is null or target_mileage < 0 then
    raise exception 'invalid mileage';
  end if;

  select organization_id into v_org
  from gestor.asset_agreements
  where id = target_agreement_id;

  select mileage into v_last
  from gestor.vehicle_rental_odometer_readings
  where agreement_id = target_agreement_id
    and asset_id = target_asset_id
  order by reading_order desc
  limit 1;
  if v_last is not null and target_mileage < v_last then
    raise exception 'mileage cannot decrease';
  end if;

  insert into gestor.vehicle_rental_odometer_readings (
    organization_id, agreement_id, asset_id, reading_kind, mileage, read_at,
    inspection_id, created_by
  ) values (
    v_org, target_agreement_id, target_asset_id, target_kind, target_mileage,
    coalesce(target_read_at, timezone('utc', now())), target_inspection_id, auth.uid()
  )
  returning * into v_row;

  update gestor.vehicles
  set mileage = greatest(mileage, target_mileage),
      updated_at = timezone('utc', now())
  where asset_id = target_asset_id;

  insert into gestor.asset_events (
    organization_id, asset_id, agreement_id, event_type, occurred_at, mileage,
    description, metadata
  ) values (
    v_org, target_asset_id, target_agreement_id, 'MILEAGE', v_row.read_at,
    target_mileage, 'Leitura de hodômetro da locação',
    jsonb_build_object('readingKind', target_kind, 'readingId', v_row.id)
  );

  return v_row;
end;
$$;

create or replace function gestor_private.vehicle_rental_add_inspection(
  target_agreement_id uuid,
  target_asset_id uuid,
  target_kind text,
  target_performed_at timestamptz,
  target_mileage integer,
  target_fuel_level_eighths integer,
  target_damages jsonb,
  target_checklist jsonb,
  target_notes text
)
returns uuid
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_id uuid;
  v_org uuid;
begin
  if target_fuel_level_eighths is null or target_fuel_level_eighths not between 0 and 8 then
    raise exception 'fuel level must be between 0 and 8 eighths';
  end if;
  if target_mileage is null or target_mileage < 0 then
    raise exception 'invalid mileage';
  end if;
  if jsonb_typeof(coalesce(target_damages, '[]'::jsonb)) <> 'array' then
    raise exception 'damages must be a list';
  end if;
  if jsonb_typeof(coalesce(target_checklist, '{}'::jsonb)) <> 'object' then
    raise exception 'checklist must be an object';
  end if;

  select organization_id into v_org
  from gestor.asset_agreements
  where id = target_agreement_id;

  insert into gestor.vehicle_rental_inspections (
    organization_id, agreement_id, asset_id, inspection_kind, performed_at,
    mileage, fuel_level_eighths, damages, checklist, notes, performed_by
  ) values (
    v_org, target_agreement_id, target_asset_id, target_kind,
    coalesce(target_performed_at, timezone('utc', now())),
    target_mileage, target_fuel_level_eighths,
    coalesce(target_damages, '[]'::jsonb), coalesce(target_checklist, '{}'::jsonb),
    nullif(btrim(coalesce(target_notes, '')), ''), auth.uid()
  )
  returning id into v_id;

  insert into gestor.asset_events (
    organization_id, asset_id, agreement_id, event_type, occurred_at, mileage,
    description, metadata
  ) values (
    v_org, target_asset_id, target_agreement_id, 'INSPECTION',
    coalesce(target_performed_at, timezone('utc', now())), target_mileage,
    'Vistoria da locação',
    jsonb_build_object(
      'inspectionId', v_id,
      'inspectionKind', target_kind,
      'fuelLevelEighths', target_fuel_level_eighths,
      'damages', jsonb_array_length(coalesce(target_damages, '[]'::jsonb))
    )
  );

  return v_id;
end;
$$;

-- Apura o excedente até a leitura informada com regra cumulativa (espelho de
-- calculateExcessMileage): km rodados desde a primeira leitura do contrato
-- menos a franquia acumulada (semana iniciada conta inteira), menos os km já
-- cobrados em apurações anteriores. Franquia não usada numa semana compensa
-- a seguinte e leituras repetidas não escondem nem duplicam excedente.
create or replace function gestor_private.vehicle_rental_bill_excess_mileage(
  target_agreement_id uuid,
  target_to_reading_id uuid,
  target_due_date date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_vr gestor.vehicle_rentals%rowtype;
  v_to gestor.vehicle_rental_odometer_readings%rowtype;
  v_from gestor.vehicle_rental_odometer_readings%rowtype;
  v_first gestor.vehicle_rental_odometer_readings%rowtype;
  v_existing gestor.vehicle_rental_mileage_charges%rowtype;
  v_driven integer;
  v_days integer;
  v_periods integer;
  v_allowance integer;
  v_excess integer;
  v_billed integer;
  v_cents_per_km bigint;
  v_amount bigint;
  v_charge_id uuid;
  v_installment_id uuid;
begin
  select * into v_existing
  from gestor.vehicle_rental_mileage_charges
  where to_reading_id = target_to_reading_id;
  if found then
    return jsonb_build_object(
      'mileageChargeId', v_existing.id,
      'excessKm', v_existing.excess_km,
      'amountCents', v_existing.amount_cents,
      'installmentId', v_existing.installment_id,
      'duplicate', true
    );
  end if;

  select * into v_ops from gestor.vehicle_rental_operations where agreement_id = target_agreement_id;
  select * into v_vr from gestor.vehicle_rentals where agreement_id = target_agreement_id;
  select * into v_to
  from gestor.vehicle_rental_odometer_readings
  where id = target_to_reading_id
    and agreement_id = target_agreement_id;
  if not found then raise exception 'odometer reading not found'; end if;

  select r.* into v_from
  from gestor.vehicle_rental_mileage_charges mc
  join gestor.vehicle_rental_odometer_readings r on r.id = mc.to_reading_id
  where mc.agreement_id = target_agreement_id
  order by r.reading_order desc
  limit 1;
  select * into v_first
  from gestor.vehicle_rental_odometer_readings
  where agreement_id = target_agreement_id
  order by reading_order
  limit 1;
  if v_from.id is null then
    v_from := v_first;
  end if;

  if v_from.id is null or v_from.reading_order >= v_to.reading_order then
    return jsonb_build_object('billed', false, 'reason', 'NO_WINDOW');
  end if;

  -- km rodados desde a primeira leitura: soma das diferenças entre leituras
  -- consecutivas do mesmo veículo. Saída de um veículo seguida de entrada de
  -- outro (troca) não soma.
  select coalesce(sum(
           case when s.previous_asset_id = s.asset_id
             then s.mileage - s.previous_mileage
             else 0
           end
         ), 0)::integer
  into v_driven
  from (
    select
      r.asset_id,
      r.mileage,
      lag(r.asset_id) over (order by r.reading_order) as previous_asset_id,
      lag(r.mileage) over (order by r.reading_order) as previous_mileage
    from gestor.vehicle_rental_odometer_readings r
    where r.agreement_id = target_agreement_id
      and r.reading_order between v_first.reading_order and v_to.reading_order
  ) s;

  v_days := greatest(
    (v_to.read_at at time zone 'America/Sao_Paulo')::date
      - (v_first.read_at at time zone 'America/Sao_Paulo')::date,
    0
  );
  v_periods := gestor_private.vehicle_rental_allowance_periods(v_days, v_ops.period_days);
  v_cents_per_km := coalesce(v_vr.excess_mileage_amount_cents, 0);

  select coalesce(sum(mc.excess_km), 0)::integer into v_billed
  from gestor.vehicle_rental_mileage_charges mc
  where mc.agreement_id = target_agreement_id;

  if v_vr.mileage_limit_per_period is null or v_cents_per_km = 0 then
    v_allowance := null;
    v_excess := 0;
  else
    v_allowance := v_vr.mileage_limit_per_period * v_periods;
    v_excess := greatest(greatest(v_driven - v_allowance, 0) - v_billed, 0);
  end if;
  v_amount := v_excess::bigint * v_cents_per_km;

  insert into gestor.vehicle_rental_mileage_charges (
    organization_id, agreement_id, from_reading_id, to_reading_id, days, periods,
    allowance_km, driven_km, excess_km, cents_per_km, amount_cents
  ) values (
    v_ops.organization_id, target_agreement_id, v_from.id, v_to.id, v_days, v_periods,
    v_allowance, v_driven, v_excess, v_cents_per_km, v_amount
  )
  returning id into v_charge_id;

  if v_amount > 0 then
    v_installment_id := gestor_private.vehicle_rental_add_charge(
      target_agreement_id,
      'EXCESS_MILEAGE',
      v_amount,
      coalesce(target_due_date, (v_to.read_at at time zone 'America/Sao_Paulo')::date),
      format(
        'Excedente de %s km (%s km rodados, franquia de %s km em %s semana(s))',
        v_excess, v_driven, v_allowance, v_periods
      ),
      null, null, null, v_to.asset_id, v_charge_id
    );
    update gestor.vehicle_rental_mileage_charges
    set installment_id = v_installment_id
    where id = v_charge_id;
    perform gestor_private.vehicle_rental_log(
      target_agreement_id,
      'EXCESS_MILEAGE',
      format('Excedente de %s km cobrado', v_excess),
      jsonb_build_object(
        'mileageChargeId', v_charge_id,
        'drivenKm', v_driven,
        'allowanceKm', v_allowance,
        'excessKm', v_excess,
        'amountCents', v_amount,
        'installmentId', v_installment_id
      ),
      v_to.read_at
    );
  end if;

  return jsonb_build_object(
    'billed', v_amount > 0,
    'mileageChargeId', v_charge_id,
    'days', v_days,
    'periods', v_periods,
    'drivenKm', v_driven,
    'allowanceKm', v_allowance,
    'excessKm', v_excess,
    'amountCents', v_amount,
    'installmentId', v_installment_id,
    'duplicate', false
  );
end;
$$;

-- Veículo que estava com o motorista em uma data (considera trocas).
create or replace function gestor_private.vehicle_rental_asset_at(
  target_agreement_id uuid,
  target_at timestamptz
)
returns uuid
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select coalesce(
    (
      select s.to_asset_id
      from gestor.vehicle_rental_vehicle_swaps s
      where s.agreement_id = target_agreement_id
        and s.swapped_at <= target_at
      order by s.swapped_at desc
      limit 1
    ),
    (
      select o.initial_asset_id
      from gestor.vehicle_rental_operations o
      where o.agreement_id = target_agreement_id
    )
  );
$$;

-- Saldo em aberto do plano (parcelas não quitadas).
create or replace function gestor_private.vehicle_rental_open_balance_cents(target_plan_id uuid)
returns bigint
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  select coalesce(sum(i.original_amount_cents - i.paid_amount_cents), 0)::bigint
  from gestor.receivable_installments i
  where i.receivable_plan_id = target_plan_id
    and i.status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
    and i.paid_amount_cents < i.original_amount_cents;
$$;

-- Encerra contrato sem saldo: contrato e plano concluídos, operação fechada.
create or replace function gestor_private.vehicle_rental_complete(target_agreement_id uuid)
returns void
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
begin
  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = target_agreement_id;

  update gestor.asset_agreements
  set status = 'COMPLETED',
      updated_at = timezone('utc', now())
  where id = target_agreement_id
    and status in ('ACTIVE', 'OVERDUE', 'SUSPENDED');

  update gestor.receivable_plans
  set status = 'COMPLETED',
      updated_at = timezone('utc', now())
  where id = v_ops.receivable_plan_id
    and status in ('DRAFT', 'ACTIVE', 'SUSPENDED');

  update gestor.vehicle_rental_operations
  set operational_status = 'CLOSED',
      closed_at = timezone('utc', now()),
      is_blocked = false,
      block_source = null,
      blocked_at = null,
      block_reason = null,
      unblocked_at = case when is_blocked then timezone('utc', now()) else unblocked_at end
  where agreement_id = target_agreement_id;

  update gestor.vehicle_rental_settlements
  set status = 'SETTLED',
      settled_at = timezone('utc', now())
  where agreement_id = target_agreement_id
    and status = 'PENDING_PAYMENT';

  -- Sobra da caução ficou retida enquanto havia saldo; agora pode devolver.
  update gestor.vehicle_rental_deposits
  set refund_status = 'PENDING'
  where agreement_id = target_agreement_id
    and refund_status = 'ON_HOLD';

  perform gestor_private.vehicle_rental_log(
    target_agreement_id,
    'CLOSED',
    'Contrato encerrado sem saldo em aberto',
    '{}'::jsonb
  );
end;
$$;

-- Cobrança que chega depois do encerramento (multa com auto posterior, por
-- exemplo) reabre a locação em acerto pendente até o pagamento.
create or replace function gestor_private.vehicle_rental_reopen_for_charge(target_agreement_id uuid)
returns void
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
begin
  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = target_agreement_id;
  if v_ops.operational_status <> 'CLOSED' then return; end if;
  if v_ops.returned_at is null then
    raise exception 'rental was closed without return and cannot receive new charges';
  end if;

  update gestor.asset_agreements
  set status = 'ACTIVE',
      updated_at = timezone('utc', now())
  where id = target_agreement_id
    and status = 'COMPLETED';
  update gestor.receivable_plans
  set status = 'ACTIVE',
      updated_at = timezone('utc', now())
  where id = v_ops.receivable_plan_id
    and status = 'COMPLETED';
  update gestor.vehicle_rental_operations
  set operational_status = 'SETTLEMENT_PENDING',
      closed_at = null
  where agreement_id = target_agreement_id;
  update gestor.vehicle_rental_settlements
  set status = 'PENDING_PAYMENT',
      settled_at = null
  where agreement_id = target_agreement_id;

  perform gestor_private.vehicle_rental_log(
    target_agreement_id,
    'REOPENED',
    'Locação reaberta para cobrança posterior ao encerramento',
    '{}'::jsonb
  );
end;
$$;

-- Estado operacional para toda locação semanal nova: o plano nasce depois do
-- vehicle_rentals dentro de command_create_vehicle_rental.
create or replace function gestor_private.vehicle_rental_plan_created()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  if new.schedule_type = 'VEHICLE_RENT' and new.frequency = 'WEEKLY' then
    perform gestor_private.vehicle_rental_ensure_operations(new.agreement_id);
  end if;
  return null;
end;
$$;

-- Contrato encerrado ou cancelado por fora (command_terminate_asset_agreement)
-- fecha a operação para o job não seguir gerando nem bloqueando.
create or replace function gestor_private.vehicle_rental_agreement_ended()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  if new.agreement_type = 'VEHICLE_RENTAL'
     and new.status in ('TERMINATED', 'CANCELLED')
     and old.status is distinct from new.status then
    update gestor.vehicle_rental_operations
    set operational_status = 'CLOSED',
        closed_at = coalesce(closed_at, timezone('utc', now())),
        is_blocked = false,
        block_source = null,
        blocked_at = null,
        block_reason = null
    where agreement_id = new.id
      and operational_status <> 'CLOSED';
    if found then
      perform gestor_private.vehicle_rental_log(
        new.id,
        'CLOSED',
        'Contrato encerrado pelo cadastro do contrato',
        jsonb_build_object('agreementStatus', new.status, 'reason', new.termination_reason)
      );
    end if;
  end if;
  return null;
end;
$$;

drop trigger if exists asset_agreements_vehicle_rental_ended on gestor.asset_agreements;
create trigger asset_agreements_vehicle_rental_ended
after update of status on gestor.asset_agreements
for each row execute function gestor_private.vehicle_rental_agreement_ended();

drop trigger if exists receivable_plans_vehicle_rental_operations on gestor.receivable_plans;
create trigger receivable_plans_vehicle_rental_operations
after insert on gestor.receivable_plans
for each row execute function gestor_private.vehicle_rental_plan_created();

-- ---------------------------------------------------------------------------
-- 4. Job: calendário semanal, bloqueio por atraso e fechamento de acertos
-- ---------------------------------------------------------------------------

-- Gera as cobranças de aluguel até weeks_ahead semanas à frente da data de
-- referência. Idempotente: índice único (contrato, semana) e trava do
-- contrato. Parcela já existente com o mesmo vencimento e sem classificação
-- (a parcela 1 criada no cadastro, ou parcelas do gerador antigo) é adotada
-- em vez de duplicada. Contrato sem data de fim gera indefinidamente.
create or replace function gestor_private.generate_vehicle_rental_charges(
  target_organization_id uuid,
  as_of_date date default gestor_private.vehicle_rental_today(),
  target_agreement_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_index integer;
  v_due date;
  v_start date;
  v_horizon date;
  v_installment_id uuid;
  v_guard integer;
  v_created integer := 0;
  v_adopted integer := 0;
  v_contracts integer := 0;
  v_contract_created integer;
begin
  for v_ops in
    select o.*
    from gestor.vehicle_rental_operations o
    where o.organization_id = target_organization_id
      and (target_agreement_id is null or o.agreement_id = target_agreement_id)
      and o.operational_status in ('AWAITING_DELIVERY', 'ON_RENT')
    order by o.created_at
    for update skip locked
  loop
    select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;
    if v_ag.status not in ('ACTIVE', 'OVERDUE') then continue; end if;

    select * into v_plan
    from gestor.receivable_plans
    where id = v_ops.receivable_plan_id
    for update;
    if v_plan.status <> 'ACTIVE' then continue; end if;

    v_contracts := v_contracts + 1;
    v_contract_created := 0;
    v_horizon := as_of_date + (v_ops.weeks_ahead * v_ops.period_days);

    select coalesce(max(c.period_index), 0) + 1 into v_index
    from gestor.vehicle_rental_charges c
    where c.agreement_id = v_ops.agreement_id
      and c.charge_kind = 'RENT';

    v_guard := 0;
    loop
      v_due := gestor_private.vehicle_rental_period_due_date(v_plan.first_due_date, v_index, v_ops.period_days);
      v_start := gestor_private.vehicle_rental_period_start(
        coalesce(v_ag.starts_at, v_plan.first_due_date),
        v_index,
        v_ops.period_days
      );
      exit when v_due > v_horizon;
      exit when v_ag.ends_at is not null and v_start > v_ag.ends_at;
      -- Proteção: contrato ativado muito depois do início gera no máximo dois
      -- anos por execução; a próxima execução continua de onde parou.
      exit when v_guard >= 104;
      v_guard := v_guard + 1;

      v_installment_id := null;
      select i.id into v_installment_id
      from gestor.receivable_installments i
      where i.receivable_plan_id = v_plan.id
        and i.due_date = v_due
        and i.status not in ('CANCELLED', 'RENEGOTIATED')
        and not exists (
          select 1 from gestor.vehicle_rental_charges c where c.installment_id = i.id
        )
      order by i.sequence
      limit 1;

      if v_installment_id is null then
        v_installment_id := gestor_private.vehicle_rental_add_charge(
          v_ops.agreement_id,
          'RENT',
          v_ops.weekly_amount_cents,
          v_due,
          format(
            'Aluguel semana %s (%s a %s)',
            v_index,
            to_char(v_start, 'DD/MM/YYYY'),
            to_char(v_start + v_ops.period_days - 1, 'DD/MM/YYYY')
          ),
          v_index,
          v_start,
          v_start + v_ops.period_days - 1,
          v_ag.asset_id,
          null
        );
        v_created := v_created + 1;
        v_contract_created := v_contract_created + 1;
      else
        insert into gestor.vehicle_rental_charges (
          organization_id, agreement_id, installment_id, charge_kind, period_index,
          period_start, period_end, asset_id, description
        ) values (
          v_ops.organization_id,
          v_ops.agreement_id,
          v_installment_id,
          'RENT',
          v_index,
          v_start,
          v_start + v_ops.period_days - 1,
          v_ag.asset_id,
          format(
            'Aluguel semana %s (%s a %s)',
            v_index,
            to_char(v_start, 'DD/MM/YYYY'),
            to_char(v_start + v_ops.period_days - 1, 'DD/MM/YYYY')
          )
        );
        v_adopted := v_adopted + 1;
      end if;
      v_index := v_index + 1;
    end loop;

    update gestor.vehicle_rental_operations
    set last_generated_at = timezone('utc', now())
    where agreement_id = v_ops.agreement_id;

    if v_contract_created > 0 then
      perform gestor_private.vehicle_rental_log(
        v_ops.agreement_id,
        'RENT_SCHEDULED',
        format('%s cobrança(s) semanal(is) gerada(s)', v_contract_created),
        jsonb_build_object('created', v_contract_created, 'horizon', v_horizon)
      );
    end if;
  end loop;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'asOfDate', as_of_date,
    'contracts', v_contracts,
    'created', v_created,
    'adopted', v_adopted
  );
end;
$$;

-- Bloqueio do contrato após block_after_days_late dias de atraso da parcela
-- mais antiga em aberto. Apenas marca o contrato; nenhuma ação no veículo.
-- Bloqueio automático sai sozinho quando o atraso cai abaixo do limite;
-- bloqueio manual só sai por comando.
create or replace function gestor_private.evaluate_vehicle_rental_blocks(
  target_organization_id uuid,
  as_of_date date default gestor_private.vehicle_rental_today(),
  target_agreement_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_oldest date;
  v_days integer;
  v_blocked integer := 0;
  v_unblocked integer := 0;
begin
  for v_ops in
    select o.*
    from gestor.vehicle_rental_operations o
    where o.organization_id = target_organization_id
      and (target_agreement_id is null or o.agreement_id = target_agreement_id)
      and o.operational_status <> 'CLOSED'
    order by o.created_at
    for update skip locked
  loop
    -- Só parcelas exigíveis (plano ativo). PLANNED de contrato ainda não
    -- ativado não bloqueia. Depois de um desbloqueio manual, só atrasos de
    -- vencimentos a partir daquela data bloqueiam de novo.
    select min(i.due_date) into v_oldest
    from gestor.receivable_installments i
    where i.receivable_plan_id = v_ops.receivable_plan_id
      and i.status in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID')
      and i.paid_amount_cents < i.original_amount_cents
      and i.due_date < as_of_date
      and (
        v_ops.manual_unblock_at is null
        or i.due_date >= (v_ops.manual_unblock_at at time zone 'America/Sao_Paulo')::date
      );
    v_days := coalesce(as_of_date - v_oldest, 0);

    if not v_ops.is_blocked and v_days >= v_ops.block_after_days_late then
      update gestor.vehicle_rental_operations
      set is_blocked = true,
          block_source = 'AUTOMATIC',
          blocked_at = timezone('utc', now()),
          block_reason = format(
            'Atraso de %s dia(s) desde %s (limite de %s)',
            v_days,
            to_char(v_oldest, 'DD/MM/YYYY'),
            v_ops.block_after_days_late
          ),
          unblocked_at = null
      where agreement_id = v_ops.agreement_id;
      perform gestor_private.vehicle_rental_log(
        v_ops.agreement_id,
        'BLOCKED',
        format('Contrato bloqueado por atraso de %s dia(s)', v_days),
        jsonb_build_object(
          'source', 'AUTOMATIC',
          'daysLate', v_days,
          'oldestDueDate', v_oldest,
          'limit', v_ops.block_after_days_late
        )
      );
      v_blocked := v_blocked + 1;
    elsif v_ops.is_blocked
      and v_ops.block_source = 'AUTOMATIC'
      and v_days < v_ops.block_after_days_late then
      update gestor.vehicle_rental_operations
      set is_blocked = false,
          block_source = null,
          blocked_at = null,
          block_reason = null,
          unblocked_at = timezone('utc', now())
      where agreement_id = v_ops.agreement_id;
      perform gestor_private.vehicle_rental_log(
        v_ops.agreement_id,
        'UNBLOCKED',
        'Desbloqueio automático: atraso regularizado',
        jsonb_build_object('source', 'AUTOMATIC', 'daysLate', v_days)
      );
      v_unblocked := v_unblocked + 1;
    end if;
  end loop;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'asOfDate', as_of_date,
    'blocked', v_blocked,
    'unblocked', v_unblocked
  );
end;
$$;

-- Acerto pendente sem saldo em aberto vira contrato encerrado.
create or replace function gestor_private.finalize_vehicle_rental_settlements(
  target_organization_id uuid
)
returns integer
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_count integer := 0;
begin
  for v_ops in
    select o.*
    from gestor.vehicle_rental_operations o
    where o.organization_id = target_organization_id
      and o.operational_status = 'SETTLEMENT_PENDING'
    for update skip locked
  loop
    if gestor_private.vehicle_rental_open_balance_cents(v_ops.receivable_plan_id) = 0 then
      perform gestor_private.vehicle_rental_complete(v_ops.agreement_id);
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;

-- Rotina diária da locação. A geração respeita o interruptor
-- vehicle_rentals.auto_generate (ligado por padrão: cria parcelas internas,
-- sem emitir cobrança no gateway). Bloqueio e fechamento sempre rodam.
create or replace function gestor_private.run_vehicle_rental_schedule(
  target_organization_id uuid,
  as_of_date date default gestor_private.vehicle_rental_today()
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_enabled boolean;
  v_generation jsonb;
  v_blocks jsonb;
  v_finalized integer;
begin
  v_enabled := coalesce((
    select s.enabled
    from gestor.system_switches s
    where s.organization_id = target_organization_id
      and s.switch_key = 'vehicle_rentals.auto_generate'
  ), true);

  if v_enabled then
    v_generation := gestor_private.generate_vehicle_rental_charges(target_organization_id, as_of_date, null);
  else
    v_generation := jsonb_build_object('disabled', true, 'created', 0);
  end if;
  v_blocks := gestor_private.evaluate_vehicle_rental_blocks(target_organization_id, as_of_date, null);
  v_finalized := gestor_private.finalize_vehicle_rental_settlements(target_organization_id);

  return jsonb_build_object(
    'generation', v_generation,
    'blocks', v_blocks,
    'finalizedSettlements', v_finalized
  );
end;
$$;

-- O job agendado GENERATE_ASSET_RECEIVABLES (diário) passa a acionar a
-- rotina da locação semanal. Planos sob a operação da locação ficam fora do
-- gerador genérico, que ordena por max(due_date) e duplicaria o calendário
-- quando houvesse cobranças avulsas no mesmo plano. Demais planos seguem a
-- regra original de 202609200020 sem alteração.
create or replace function gestor_private.generate_due_asset_receivables(
  target_organization_id uuid,
  target_horizon date default current_date + 31
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  plan_row gestor.receivable_plans%rowtype;
  v_last_due date;
  v_next_due date;
  v_last_sequence integer;
  v_amount bigint;
  v_created integer := 0;
  v_full_schedule_count integer;
  v_agreement_ends_at date;
  v_agreement_status text;
  v_rentals jsonb;
begin
  v_rentals := gestor_private.run_vehicle_rental_schedule(target_organization_id, gestor_private.vehicle_rental_today());

  if not gestor_private.action_enabled(target_organization_id, 'receivables.auto_generate') then
    return jsonb_build_object('created', 0, 'disabled', true, 'vehicleRentals', v_rentals);
  end if;

  for plan_row in
    select p.*
    from gestor.receivable_plans p
    where p.organization_id = target_organization_id
      and p.status = 'ACTIVE'
      and not exists (
        select 1
        from gestor.vehicle_rental_operations o
        where o.receivable_plan_id = p.id
      )
    order by p.created_at
    for update of p skip locked
  loop
    select ends_at, status
    into v_agreement_ends_at, v_agreement_status
    from gestor.asset_agreements
    where id = plan_row.agreement_id
      and organization_id = target_organization_id;

    if v_agreement_status not in ('ACTIVE', 'OVERDUE') then
      continue;
    end if;

    if plan_row.installment_count is not null then
      select count(*)::integer into v_full_schedule_count
      from gestor.receivable_installments
      where receivable_plan_id = plan_row.id;

      if v_full_schedule_count = 0 then
        v_created := v_created + gestor_private.generate_receivable_installments(plan_row.id);
      end if;
      continue;
    end if;

    select max(due_date), coalesce(max(sequence), 0)
      into v_last_due, v_last_sequence
    from gestor.receivable_installments
    where receivable_plan_id = plan_row.id;

    v_amount := plan_row.principal_cents;
    v_next_due := coalesce(v_last_due, plan_row.first_due_date);

    if v_last_due is not null then
      v_next_due := gestor_private.next_receivable_due_date(
        v_last_due,
        plan_row.frequency,
        plan_row.due_day
      );
    end if;

    while v_next_due <= target_horizon
      and (v_agreement_ends_at is null or v_next_due <= v_agreement_ends_at)
    loop
      v_last_sequence := v_last_sequence + 1;
      insert into gestor.receivable_installments (
        organization_id,
        receivable_plan_id,
        sequence,
        due_date,
        original_amount_cents,
        status
      )
      values (
        plan_row.organization_id,
        plan_row.id,
        v_last_sequence,
        v_next_due,
        v_amount,
        'OPEN'
      )
      on conflict (receivable_plan_id, sequence) do nothing;

      if found then v_created := v_created + 1; end if;
      v_next_due := gestor_private.next_receivable_due_date(
        v_next_due,
        plan_row.frequency,
        plan_row.due_day
      );
      if plan_row.frequency = 'ONCE' then exit; end if;
    end loop;
  end loop;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'horizon', target_horizon,
    'created', v_created,
    'vehicleRentals', v_rentals
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Comandos (Edge Function rental-operations)
-- ---------------------------------------------------------------------------

-- Gera agora o calendário de um contrato (mesma regra do job).
create or replace function gestor.command_rental_generate_charges(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_result jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  v_result := gestor_private.generate_vehicle_rental_charges(
    target_org_id,
    coalesce(nullif(input->>'asOfDate', '')::date, gestor_private.vehicle_rental_today()),
    v_ops.agreement_id
  );
  return v_result || jsonb_build_object(
    'blocks',
    gestor_private.evaluate_vehicle_rental_blocks(
      target_org_id,
      coalesce(nullif(input->>'asOfDate', '')::date, gestor_private.vehicle_rental_today()),
      v_ops.agreement_id
    )
  );
end;
$$;

-- Rotina diária para todos os contratos do parceiro (somente service role).
create or replace function gestor.command_rental_run_schedule(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
begin
  if target_org_id is null then raise exception 'organizationId is required'; end if;
  return gestor_private.run_vehicle_rental_schedule(
    target_org_id,
    coalesce(nullif(input->>'asOfDate', '')::date, gestor_private.vehicle_rental_today())
  );
end;
$$;

create or replace function gestor.command_rental_update_settings(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_mode text := nullif(upper(coalesce(input->>'excessMileageMode', '')), '');
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);

  -- Sem agreementId: padrões do parceiro para os próximos contratos.
  if nullif(input->>'agreementId', '') is null then
    insert into gestor.vehicle_rental_settings (
      organization_id, weeks_ahead, block_after_days_late, excess_mileage_mode,
      fuel_charge_per_eighth_cents, updated_by
    ) values (
      target_org_id,
      coalesce(nullif(input->>'weeksAhead', '')::integer, 4),
      coalesce(nullif(input->>'blockAfterDaysLate', '')::integer, 3),
      coalesce(v_mode, 'ON_RETURN'),
      coalesce(nullif(input->>'fuelChargePerEighthCents', '')::bigint, 0),
      auth.uid()
    )
    on conflict (organization_id) do update
    set weeks_ahead = coalesce(nullif(input->>'weeksAhead', '')::integer, gestor.vehicle_rental_settings.weeks_ahead),
        block_after_days_late = coalesce(
          nullif(input->>'blockAfterDaysLate', '')::integer,
          gestor.vehicle_rental_settings.block_after_days_late
        ),
        excess_mileage_mode = coalesce(v_mode, gestor.vehicle_rental_settings.excess_mileage_mode),
        fuel_charge_per_eighth_cents = coalesce(
          nullif(input->>'fuelChargePerEighthCents', '')::bigint,
          gestor.vehicle_rental_settings.fuel_charge_per_eighth_cents
        ),
        updated_by = auth.uid();
    return jsonb_build_object('organizationId', target_org_id, 'scope', 'ORGANIZATION');
  end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  if v_ops.operational_status = 'CLOSED' then
    raise exception 'closed rental cannot be changed';
  end if;

  update gestor.vehicle_rental_operations
  set weeks_ahead = coalesce(nullif(input->>'weeksAhead', '')::integer, weeks_ahead),
      block_after_days_late = coalesce(nullif(input->>'blockAfterDaysLate', '')::integer, block_after_days_late),
      excess_mileage_mode = coalesce(v_mode, excess_mileage_mode),
      fuel_charge_per_eighth_cents = coalesce(
        nullif(input->>'fuelChargePerEighthCents', '')::bigint,
        fuel_charge_per_eighth_cents
      )
  where agreement_id = v_ops.agreement_id
  returning * into v_ops;

  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'SETTINGS_UPDATED',
    'Regras operacionais do contrato atualizadas',
    jsonb_build_object(
      'weeksAhead', v_ops.weeks_ahead,
      'blockAfterDaysLate', v_ops.block_after_days_late,
      'excessMileageMode', v_ops.excess_mileage_mode,
      'fuelChargePerEighthCents', v_ops.fuel_charge_per_eighth_cents
    )
  );

  return jsonb_build_object(
    'agreementId', v_ops.agreement_id,
    'weeksAhead', v_ops.weeks_ahead,
    'blockAfterDaysLate', v_ops.block_after_days_late,
    'excessMileageMode', v_ops.excess_mileage_mode,
    'fuelChargePerEighthCents', v_ops.fuel_charge_per_eighth_cents
  );
end;
$$;

-- Vistoria de entrega: km, combustível e avarias; o carro passa a rodar.
create or replace function gestor.command_rental_record_delivery(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:record_delivery';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_vr gestor.vehicle_rentals%rowtype;
  v_at timestamptz := coalesce(nullif(input->>'deliveredAt', '')::timestamptz, timezone('utc', now()));
  v_mileage integer;
  v_inspection_id uuid;
  v_reading gestor.vehicle_rental_odometer_readings%rowtype;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;
  select * into v_vr from gestor.vehicle_rentals where agreement_id = v_ops.agreement_id;
  if v_ops.operational_status <> 'AWAITING_DELIVERY' then
    raise exception 'vehicle was already delivered for this rental';
  end if;
  if v_ag.status not in ('ACTIVE', 'OVERDUE') then
    raise exception 'agreement must be active before delivery';
  end if;

  v_mileage := coalesce(nullif(input->>'mileage', '')::integer, v_vr.start_mileage);
  v_inspection_id := gestor_private.vehicle_rental_add_inspection(
    v_ops.agreement_id, v_ag.asset_id, 'DELIVERY', v_at, v_mileage,
    (input->>'fuelLevelEighths')::integer,
    coalesce(input->'damages', '[]'::jsonb),
    coalesce(input->'checklist', '{}'::jsonb),
    input->>'notes'
  );
  v_reading := gestor_private.vehicle_rental_add_reading(
    v_ops.agreement_id, v_ag.asset_id, 'DELIVERY', v_mileage, v_at, v_inspection_id
  );

  update gestor.vehicle_rental_operations
  set operational_status = 'ON_RENT',
      delivered_at = v_at
  where agreement_id = v_ops.agreement_id;

  insert into gestor.asset_events (
    organization_id, asset_id, agreement_id, event_type, occurred_at, mileage, description, metadata
  ) values (
    target_org_id, v_ag.asset_id, v_ops.agreement_id, 'HANDOVER', v_at, v_mileage,
    'Entrega do veículo ao motorista', jsonb_build_object('inspectionId', v_inspection_id)
  );
  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'DELIVERED',
    format('Veículo entregue com %s km', v_mileage),
    jsonb_build_object(
      'inspectionId', v_inspection_id,
      'mileage', v_mileage,
      'fuelLevelEighths', (input->>'fuelLevelEighths')::integer
    ),
    v_at
  );

  v_response := jsonb_build_object(
    'agreementId', v_ops.agreement_id,
    'inspectionId', v_inspection_id,
    'readingId', v_reading.id,
    'operationalStatus', 'ON_RENT'
  );
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- Vistoria periódica (com km opcional) durante o contrato.
create or replace function gestor.command_rental_record_inspection(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:record_inspection';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_at timestamptz := coalesce(nullif(input->>'performedAt', '')::timestamptz, timezone('utc', now()));
  v_mileage integer;
  v_inspection_id uuid;
  v_reading gestor.vehicle_rental_odometer_readings%rowtype;
  v_excess jsonb;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;
  if v_ops.operational_status <> 'ON_RENT' then
    raise exception 'periodic inspection requires a delivered rental';
  end if;

  select coalesce(nullif(input->>'mileage', '')::integer, v.mileage) into v_mileage
  from gestor.vehicles v
  where v.asset_id = v_ag.asset_id;

  v_inspection_id := gestor_private.vehicle_rental_add_inspection(
    v_ops.agreement_id, v_ag.asset_id, 'PERIODIC', v_at, v_mileage,
    (input->>'fuelLevelEighths')::integer,
    coalesce(input->'damages', '[]'::jsonb),
    coalesce(input->'checklist', '{}'::jsonb),
    input->>'notes'
  );

  if nullif(input->>'mileage', '') is not null then
    v_reading := gestor_private.vehicle_rental_add_reading(
      v_ops.agreement_id, v_ag.asset_id, 'CHECKPOINT', v_mileage, v_at, v_inspection_id
    );
    if v_ops.excess_mileage_mode = 'PER_PERIOD'
       or coalesce((input->>'chargeExcess')::boolean, false) then
      v_excess := gestor_private.vehicle_rental_bill_excess_mileage(
        v_ops.agreement_id,
        v_reading.id,
        nullif(input->>'chargeDueDate', '')::date
      );
    end if;
  end if;

  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'INSPECTION',
    'Vistoria periódica registrada',
    jsonb_build_object('inspectionId', v_inspection_id, 'mileage', v_mileage),
    v_at
  );

  v_response := jsonb_build_object(
    'agreementId', v_ops.agreement_id,
    'inspectionId', v_inspection_id,
    'readingId', v_reading.id,
    'excessMileage', v_excess
  );
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- Leitura de km. Em modo PER_PERIOD (ou chargeExcess) apura o excedente.
create or replace function gestor.command_rental_record_mileage(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:record_mileage';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_at timestamptz := coalesce(nullif(input->>'readAt', '')::timestamptz, timezone('utc', now()));
  v_reading gestor.vehicle_rental_odometer_readings%rowtype;
  v_excess jsonb;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;
  if v_ops.operational_status <> 'ON_RENT' then
    raise exception 'mileage reading requires a delivered rental';
  end if;

  v_reading := gestor_private.vehicle_rental_add_reading(
    v_ops.agreement_id, v_ag.asset_id, 'CHECKPOINT',
    (input->>'mileage')::integer, v_at, null
  );
  if v_ops.excess_mileage_mode = 'PER_PERIOD'
     or coalesce((input->>'chargeExcess')::boolean, false) then
    v_excess := gestor_private.vehicle_rental_bill_excess_mileage(
      v_ops.agreement_id,
      v_reading.id,
      nullif(input->>'chargeDueDate', '')::date
    );
  end if;

  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'MILEAGE',
    format('Leitura de %s km', v_reading.mileage),
    jsonb_build_object('readingId', v_reading.id, 'mileage', v_reading.mileage),
    v_at
  );

  v_response := jsonb_build_object(
    'agreementId', v_ops.agreement_id,
    'readingId', v_reading.id,
    'mileage', v_reading.mileage,
    'excessMileage', v_excess
  );
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- Registra a foto de uma vistoria e devolve o caminho no bucket privado. A
-- Edge Function emite a URL assinada de upload para esse caminho.
create or replace function gestor.command_rental_register_inspection_photo(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:register_inspection_photo';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_inspection gestor.vehicle_rental_inspections%rowtype;
  v_mime text := lower(coalesce(input->>'mimeType', ''));
  v_size bigint := nullif(input->>'byteSize', '')::bigint;
  v_extension text;
  v_photo_id uuid := gen_random_uuid();
  v_path text;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  select * into v_inspection
  from gestor.vehicle_rental_inspections
  where id = (input->>'inspectionId')::uuid
    and organization_id = target_org_id;
  if not found then raise exception 'inspection not found'; end if;

  v_extension := case v_mime
    when 'image/jpeg' then 'jpg'
    when 'image/png' then 'png'
    when 'image/webp' then 'webp'
    when 'image/heic' then 'heic'
    else null
  end;
  if v_extension is null then raise exception 'invalid photo type'; end if;
  if v_size is null or v_size <= 0 or v_size > 10485760 then
    raise exception 'invalid photo size';
  end if;
  if (
    select count(*)
    from gestor.vehicle_rental_inspection_photos p
    where p.inspection_id = v_inspection.id
  ) >= 40 then
    raise exception 'inspection photo limit reached';
  end if;

  v_path := format(
    '%s/%s/%s/%s.%s',
    target_org_id, v_inspection.agreement_id, v_inspection.id, v_photo_id, v_extension
  );
  insert into gestor.vehicle_rental_inspection_photos (
    id, organization_id, agreement_id, inspection_id, object_path, mime_type,
    byte_size, caption, created_by
  ) values (
    v_photo_id, target_org_id, v_inspection.agreement_id, v_inspection.id, v_path,
    v_mime, v_size, nullif(btrim(coalesce(input->>'caption', '')), ''), auth.uid()
  );

  v_response := jsonb_build_object(
    'photoId', v_photo_id,
    'bucket', 'gestor-vehicle-rental-inspections',
    'objectPath', v_path
  );
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

create or replace function gestor.command_rental_confirm_inspection_photo(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_photo gestor.vehicle_rental_inspection_photos%rowtype;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  update gestor.vehicle_rental_inspection_photos
  set status = 'UPLOADED',
      uploaded_at = coalesce(uploaded_at, timezone('utc', now()))
  where id = (input->>'photoId')::uuid
    and organization_id = target_org_id
  returning * into v_photo;
  if v_photo.id is null then raise exception 'inspection photo not found'; end if;
  return jsonb_build_object('photoId', v_photo.id, 'status', v_photo.status);
end;
$$;

-- Cobrança da caução, em uma ou mais parcelas semanais.
create or replace function gestor.command_rental_charge_deposit(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:charge_deposit';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_deposit gestor.vehicle_rental_deposits%rowtype;
  v_amount bigint;
  v_parts integer := coalesce(nullif(input->>'parts', '')::integer, 1);
  v_first_due date := coalesce(nullif(input->>'firstDueDate', '')::date, gestor_private.vehicle_rental_today());
  v_part_amount bigint;
  v_remainder bigint;
  v_installments jsonb := '[]'::jsonb;
  v_installment_id uuid;
  v_index integer;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  if v_ops.operational_status in ('SETTLEMENT_PENDING', 'CLOSED') then
    raise exception 'deposit cannot be charged after return';
  end if;
  select * into v_deposit
  from gestor.vehicle_rental_deposits
  where agreement_id = v_ops.agreement_id
  for update;
  if v_deposit.status not in ('NONE', 'NOT_CHARGED') then
    raise exception 'deposit was already charged';
  end if;

  v_amount := coalesce(nullif(input->>'amountCents', '')::bigint, v_deposit.amount_cents);
  if v_amount is null or v_amount <= 0 then raise exception 'deposit amount must be positive'; end if;
  if v_parts < 1 or v_parts > 12 then raise exception 'deposit parts must be between 1 and 12'; end if;

  -- Mesma divisão de splitDeposit: centavos que sobram vão para a 1ª parcela.
  v_part_amount := v_amount / v_parts;
  v_remainder := v_amount - (v_part_amount * v_parts);
  for v_index in 1..v_parts loop
    v_installment_id := gestor_private.vehicle_rental_add_charge(
      v_ops.agreement_id,
      'SECURITY_DEPOSIT',
      v_part_amount + case when v_index = 1 then v_remainder else 0 end,
      v_first_due + (7 * (v_index - 1)),
      case
        when v_parts = 1 then 'Caução'
        else format('Caução parcela %s de %s', v_index, v_parts)
      end
    );
    v_installments := v_installments || to_jsonb(v_installment_id);
  end loop;

  update gestor.vehicle_rental_deposits
  set amount_cents = v_amount,
      status = 'CHARGED',
      charged_at = timezone('utc', now())
  where agreement_id = v_ops.agreement_id;

  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'DEPOSIT_CHARGED',
    format('Caução lançada em %s parcela(s)', v_parts),
    jsonb_build_object('amountCents', v_amount, 'parts', v_parts, 'installments', v_installments)
  );

  v_response := jsonb_build_object(
    'agreementId', v_ops.agreement_id,
    'amountCents', v_amount,
    'parts', v_parts,
    'installmentIds', v_installments
  );
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- Confirma a devolução da caução feita pelo parceiro (fora do sistema).
create or replace function gestor.command_rental_confirm_deposit_refund(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_deposit gestor.vehicle_rental_deposits%rowtype;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  select * into v_deposit
  from gestor.vehicle_rental_deposits
  where agreement_id = v_ops.agreement_id
  for update;
  if v_deposit.refund_status = 'DONE' then
    return jsonb_build_object('agreementId', v_ops.agreement_id, 'refundStatus', 'DONE', 'duplicate', true);
  end if;
  if v_deposit.refund_status <> 'PENDING' then
    raise exception 'there is no deposit refund pending';
  end if;

  update gestor.vehicle_rental_deposits
  set refund_status = 'DONE',
      refunded_at = coalesce(nullif(input->>'refundedAt', '')::timestamptz, timezone('utc', now())),
      refund_reference = nullif(btrim(coalesce(input->>'reference', '')), '')
  where agreement_id = v_ops.agreement_id;

  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'DEPOSIT_REFUNDED',
    'Devolução da caução confirmada',
    jsonb_build_object('refundCents', v_deposit.refund_cents)
  );
  return jsonb_build_object(
    'agreementId', v_ops.agreement_id,
    'refundStatus', 'DONE',
    'refundCents', v_deposit.refund_cents,
    'duplicate', false
  );
end;
$$;

-- Cobrança avulsa durante ou depois do contrato (avaria, limpeza, outros).
create or replace function gestor.command_rental_add_charge(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:add_charge';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_kind text := upper(coalesce(input->>'kind', ''));
  v_installment_id uuid;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  if v_kind not in ('DAMAGE', 'FUEL', 'CLEANING', 'OTHER') then
    raise exception 'invalid charge kind';
  end if;
  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  perform gestor_private.vehicle_rental_reopen_for_charge(v_ops.agreement_id);
  select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;

  v_installment_id := gestor_private.vehicle_rental_add_charge(
    v_ops.agreement_id,
    v_kind,
    (input->>'amountCents')::bigint,
    coalesce(nullif(input->>'dueDate', '')::date, gestor_private.vehicle_rental_today()),
    input->>'description',
    null, null, null, v_ag.asset_id, null
  );
  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'CHARGE_ADDED',
    format('Cobrança avulsa: %s', input->>'description'),
    jsonb_build_object('kind', v_kind, 'amountCents', (input->>'amountCents')::bigint, 'installmentId', v_installment_id)
  );

  v_response := jsonb_build_object('agreementId', v_ops.agreement_id, 'installmentId', v_installment_id);
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- Multa de trânsito: auto de infração, data e repasse ao motorista como
-- cobrança avulsa. Idempotente pelo número do auto.
create or replace function gestor.command_rental_register_traffic_fine(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_vr gestor.vehicle_rentals%rowtype;
  v_existing gestor.vehicle_rental_traffic_fines%rowtype;
  v_notice text := upper(btrim(coalesce(input->>'noticeNumber', '')));
  v_at timestamptz := (input->>'infractionAt')::timestamptz;
  v_amount bigint := (input->>'amountCents')::bigint;
  v_admin_fee bigint := coalesce(nullif(input->>'adminFeeCents', '')::bigint, 0);
  v_share integer;
  v_charge_driver boolean;
  v_charge bigint;
  v_asset_id uuid;
  v_fine_id uuid;
  v_installment_id uuid;
  v_status text;
  v_due date := coalesce(nullif(input->>'dueDate', '')::date, gestor_private.vehicle_rental_today() + 7);
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  if length(v_notice) < 3 then raise exception 'infraction notice number is required'; end if;
  if v_at is null then raise exception 'infraction date is required'; end if;
  if v_amount is null or v_amount <= 0 then raise exception 'fine amount must be positive'; end if;
  if v_admin_fee < 0 then raise exception 'invalid admin fee'; end if;
  if nullif(btrim(coalesce(input->>'description', '')), '') is null then
    raise exception 'fine description is required';
  end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);

  select * into v_existing
  from gestor.vehicle_rental_traffic_fines
  where organization_id = target_org_id
    and notice_number = v_notice;
  if found then
    if v_existing.agreement_id <> v_ops.agreement_id then
      raise exception 'infraction notice already registered for another rental';
    end if;
    return jsonb_build_object(
      'fineId', v_existing.id,
      'installmentId', v_existing.installment_id,
      'chargedAmountCents', v_existing.charged_amount_cents,
      'status', v_existing.status,
      'duplicate', true
    );
  end if;

  select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;
  select * into v_vr from gestor.vehicle_rentals where agreement_id = v_ops.agreement_id;

  if v_at > timezone('utc', now()) + interval '1 day' then
    raise exception 'infraction date cannot be in the future';
  end if;
  if v_ag.starts_at is not null
     and (v_at at time zone 'America/Sao_Paulo')::date < v_ag.starts_at then
    raise exception 'infraction happened before the rental started';
  end if;
  if v_ops.returned_at is not null and v_at > v_ops.returned_at then
    raise exception 'infraction happened after the vehicle was returned';
  end if;

  v_share := coalesce(
    nullif(input->>'driverShareBasisPoints', '')::integer,
    case v_vr.traffic_fine_responsibility
      when 'DRIVER' then 10000
      when 'SHARED' then 5000
      else 0
    end
  );
  if v_share < 0 or v_share > 10000 then raise exception 'invalid driver share'; end if;
  v_charge_driver := coalesce((input->>'chargeDriver')::boolean, v_share > 0) and v_share > 0;
  v_charge := case
    when v_charge_driver then gestor_private.vehicle_rental_fine_charge_cents(v_amount, v_share, v_admin_fee)
    else 0
  end;
  v_asset_id := coalesce(
    nullif(input->>'assetId', '')::uuid,
    gestor_private.vehicle_rental_asset_at(v_ops.agreement_id, v_at)
  );
  if not exists (
    select 1
    from gestor.business_assets a
    where a.id = v_asset_id
      and a.organization_id = target_org_id
      and a.asset_type = 'VEHICLE'
  ) then
    raise exception 'vehicle not found';
  end if;

  insert into gestor.vehicle_rental_traffic_fines (
    organization_id, agreement_id, asset_id, notice_number, infraction_at, infraction_code,
    description, location, authority, amount_cents, admin_fee_cents,
    driver_share_basis_points, charged_amount_cents, due_date, status, created_by
  ) values (
    target_org_id, v_ops.agreement_id, v_asset_id, v_notice, v_at,
    nullif(btrim(coalesce(input->>'infractionCode', '')), ''),
    btrim(input->>'description'),
    nullif(btrim(coalesce(input->>'location', '')), ''),
    nullif(btrim(coalesce(input->>'authority', '')), ''),
    v_amount, case when v_charge_driver then v_admin_fee else 0 end,
    v_share, v_charge, v_due,
    case when v_charge > 0 then 'CHARGED' else 'OWNER_RESPONSIBILITY' end,
    auth.uid()
  )
  returning id, status into v_fine_id, v_status;

  if v_charge > 0 then
    perform gestor_private.vehicle_rental_reopen_for_charge(v_ops.agreement_id);
    v_installment_id := gestor_private.vehicle_rental_add_charge(
      v_ops.agreement_id,
      'TRAFFIC_FINE',
      v_charge,
      v_due,
      format(
        'Multa AIT %s de %s: %s',
        v_notice,
        to_char(v_at at time zone 'America/Sao_Paulo', 'DD/MM/YYYY'),
        btrim(input->>'description')
      ),
      null, null, null, v_asset_id, v_fine_id
    );
    update gestor.vehicle_rental_traffic_fines
    set installment_id = v_installment_id
    where id = v_fine_id;
  end if;

  insert into gestor.asset_events (
    organization_id, asset_id, agreement_id, event_type, occurred_at, amount_cents, description, metadata
  ) values (
    target_org_id, v_asset_id, v_ops.agreement_id, 'FINE', v_at, v_amount,
    format('Multa AIT %s', v_notice),
    jsonb_build_object('fineId', v_fine_id, 'chargedAmountCents', v_charge)
  );
  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'TRAFFIC_FINE',
    case
      when v_charge > 0 then format('Multa AIT %s repassada ao motorista', v_notice)
      else format('Multa AIT %s registrada sem repasse', v_notice)
    end,
    jsonb_build_object(
      'fineId', v_fine_id,
      'noticeNumber', v_notice,
      'amountCents', v_amount,
      'chargedAmountCents', v_charge,
      'installmentId', v_installment_id
    ),
    v_at
  );

  return jsonb_build_object(
    'fineId', v_fine_id,
    'installmentId', v_installment_id,
    'chargedAmountCents', v_charge,
    'status', v_status,
    'duplicate', false
  );
end;
$$;

-- Recurso e cancelamento da multa. Cancelar também cancela a cobrança ainda
-- não emitida nem paga; cobrança já emitida precisa ser cancelada no gateway.
create or replace function gestor.command_rental_update_traffic_fine(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_fine gestor.vehicle_rental_traffic_fines%rowtype;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_status text := upper(coalesce(input->>'status', ''));
  v_installment gestor.receivable_installments%rowtype;
  v_installment_cancelled boolean := false;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  if v_status not in ('CONTESTED', 'CHARGED', 'CANCELLED') then
    raise exception 'invalid fine status';
  end if;

  select * into v_fine
  from gestor.vehicle_rental_traffic_fines
  where id = (input->>'fineId')::uuid
    and organization_id = target_org_id;
  if not found then raise exception 'traffic fine not found'; end if;
  v_ops := gestor_private.vehicle_rental_lock(target_org_id, v_fine.agreement_id);
  select * into v_fine from gestor.vehicle_rental_traffic_fines where id = v_fine.id for update;

  if v_fine.status = v_status then
    return jsonb_build_object(
      'fineId', v_fine.id,
      'status', v_status,
      'installmentCancelled', false,
      'gatewayCancellationRequired', false,
      'duplicate', true
    );
  end if;
  if v_fine.status = 'CANCELLED' then raise exception 'cancelled fine cannot change'; end if;
  if v_status = 'CHARGED' and v_fine.installment_id is null then
    raise exception 'fine has no driver charge';
  end if;

  if v_status = 'CANCELLED' and v_fine.installment_id is not null then
    select * into v_installment
    from gestor.receivable_installments
    where id = v_fine.installment_id
    for update;
    if v_installment.paid_amount_cents = 0
       and v_installment.invoice_id is null
       and v_installment.status in ('PLANNED', 'OPEN', 'OVERDUE') then
      update gestor.receivable_installments
      set status = 'CANCELLED',
          updated_at = timezone('utc', now())
      where id = v_installment.id;
      v_installment_cancelled := true;
    end if;
  end if;

  update gestor.vehicle_rental_traffic_fines
  set status = v_status,
      status_reason = nullif(btrim(coalesce(input->>'reason', '')), '')
  where id = v_fine.id;

  perform gestor_private.vehicle_rental_log(
    v_fine.agreement_id,
    'TRAFFIC_FINE_STATUS',
    format('Multa AIT %s: %s', v_fine.notice_number, v_status),
    jsonb_build_object(
      'fineId', v_fine.id,
      'status', v_status,
      'installmentCancelled', v_installment_cancelled
    )
  );
  return jsonb_build_object(
    'fineId', v_fine.id,
    'status', v_status,
    'installmentCancelled', v_installment_cancelled,
    'gatewayCancellationRequired',
      v_status = 'CANCELLED' and v_fine.installment_id is not null and not v_installment_cancelled
  );
end;
$$;

-- Bloqueio e desbloqueio manual. Nenhuma ação automática no veículo.
create or replace function gestor.command_rental_set_block(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_blocked boolean := (input->>'blocked')::boolean;
  v_reason text := nullif(btrim(coalesce(input->>'reason', '')), '');
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  if v_blocked is null then raise exception 'blocked flag is required'; end if;
  if v_reason is null then raise exception 'block reason is required'; end if;
  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  if v_ops.operational_status = 'CLOSED' then raise exception 'closed rental cannot be blocked'; end if;

  if v_blocked then
    update gestor.vehicle_rental_operations
    set is_blocked = true,
        block_source = 'MANUAL',
        blocked_at = coalesce(case when is_blocked then blocked_at end, timezone('utc', now())),
        block_reason = v_reason,
        unblocked_at = null
    where agreement_id = v_ops.agreement_id;
  else
    update gestor.vehicle_rental_operations
    set is_blocked = false,
        block_source = null,
        blocked_at = null,
        block_reason = null,
        unblocked_at = timezone('utc', now()),
        manual_unblock_at = timezone('utc', now())
    where agreement_id = v_ops.agreement_id;
  end if;

  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    case when v_blocked then 'BLOCKED' else 'UNBLOCKED' end,
    case when v_blocked then 'Contrato bloqueado manualmente' else 'Contrato desbloqueado manualmente' end,
    jsonb_build_object('source', 'MANUAL', 'reason', v_reason)
  );
  return jsonb_build_object('agreementId', v_ops.agreement_id, 'blocked', v_blocked);
end;
$$;

-- Troca de veículo no meio do contrato: vistoria de saída do carro antigo,
-- vistoria de entrada do novo, km de cada um e novo valor semanal opcional
-- para as semanas ainda não emitidas.
create or replace function gestor.command_rental_swap_vehicle(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:swap_vehicle';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_new_asset gestor.business_assets%rowtype;
  v_old_asset_id uuid;
  v_at timestamptz := coalesce(nullif(input->>'swappedAt', '')::timestamptz, timezone('utc', now()));
  v_reason text := nullif(btrim(coalesce(input->>'reason', '')), '');
  v_out_inspection uuid;
  v_in_inspection uuid;
  v_in_mileage integer;
  v_new_amount bigint := nullif(input->>'newWeeklyAmountCents', '')::bigint;
  v_previous_amount bigint;
  v_repriced integer := 0;
  v_old_status text := upper(coalesce(input->>'previousVehicleStatus', 'MAINTENANCE'));
  v_swap_id uuid;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  if v_reason is null then raise exception 'swap reason is required'; end if;
  if v_old_status not in ('AVAILABLE', 'MAINTENANCE') then
    raise exception 'invalid status for the previous vehicle';
  end if;
  if v_new_amount is not null and v_new_amount <= 0 then
    raise exception 'weekly amount must be positive';
  end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  if v_ops.operational_status <> 'ON_RENT' then
    raise exception 'vehicle swap requires a delivered rental';
  end if;
  select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;
  v_old_asset_id := v_ag.asset_id;

  select * into v_new_asset
  from gestor.business_assets
  where id = (input->>'newAssetId')::uuid
    and organization_id = target_org_id
  for update;
  if not found or v_new_asset.asset_type <> 'VEHICLE' then raise exception 'vehicle not found'; end if;
  if v_new_asset.id = v_old_asset_id then raise exception 'new vehicle must be different'; end if;
  if v_new_asset.status <> 'AVAILABLE' then raise exception 'vehicle is not available'; end if;

  v_out_inspection := gestor_private.vehicle_rental_add_inspection(
    v_ops.agreement_id, v_old_asset_id, 'SWAP_OUT', v_at,
    (input->>'outMileage')::integer,
    (input->>'outFuelLevelEighths')::integer,
    coalesce(input->'outDamages', '[]'::jsonb), '{}'::jsonb, input->>'notes'
  );
  perform gestor_private.vehicle_rental_add_reading(
    v_ops.agreement_id, v_old_asset_id, 'SWAP_OUT', (input->>'outMileage')::integer, v_at, v_out_inspection
  );

  select coalesce(nullif(input->>'inMileage', '')::integer, v.mileage) into v_in_mileage
  from gestor.vehicles v
  where v.asset_id = v_new_asset.id;
  v_in_inspection := gestor_private.vehicle_rental_add_inspection(
    v_ops.agreement_id, v_new_asset.id, 'SWAP_IN', v_at, v_in_mileage,
    (input->>'inFuelLevelEighths')::integer,
    coalesce(input->'inDamages', '[]'::jsonb), '{}'::jsonb, input->>'notes'
  );
  perform gestor_private.vehicle_rental_add_reading(
    v_ops.agreement_id, v_new_asset.id, 'SWAP_IN', v_in_mileage, v_at, v_in_inspection
  );

  update gestor.asset_agreements
  set asset_id = v_new_asset.id,
      updated_at = timezone('utc', now())
  where id = v_ops.agreement_id;
  update gestor.business_assets
  set status = v_old_status,
      updated_at = timezone('utc', now())
  where id = v_old_asset_id;
  update gestor.business_assets
  set status = 'RENTED',
      updated_at = timezone('utc', now())
  where id = v_new_asset.id;

  v_previous_amount := v_ops.weekly_amount_cents;
  if v_new_amount is not null and v_new_amount <> v_previous_amount then
    update gestor.vehicle_rental_operations
    set weekly_amount_cents = v_new_amount
    where agreement_id = v_ops.agreement_id;
    update gestor.vehicle_rentals
    set rental_amount_cents = v_new_amount
    where agreement_id = v_ops.agreement_id;
    update gestor.asset_agreements
    set recurring_amount_cents = v_new_amount
    where id = v_ops.agreement_id;

    -- Semanas que começam a partir da troca e ainda não foram emitidas nem pagas.
    update gestor.receivable_installments i
    set original_amount_cents = v_new_amount,
        updated_at = timezone('utc', now())
    from gestor.vehicle_rental_charges c
    where c.installment_id = i.id
      and c.agreement_id = v_ops.agreement_id
      and c.charge_kind = 'RENT'
      and c.period_start >= (v_at at time zone 'America/Sao_Paulo')::date
      and i.invoice_id is null
      and i.paid_amount_cents = 0
      and i.status in ('PLANNED', 'OPEN', 'OVERDUE');
    get diagnostics v_repriced = row_count;
  end if;

  update gestor.vehicle_rental_charges c
  set asset_id = v_new_asset.id
  where c.agreement_id = v_ops.agreement_id
    and c.charge_kind = 'RENT'
    and c.period_start >= (v_at at time zone 'America/Sao_Paulo')::date;

  insert into gestor.vehicle_rental_vehicle_swaps (
    organization_id, agreement_id, from_asset_id, to_asset_id, swapped_at, reason,
    out_inspection_id, in_inspection_id, previous_weekly_amount_cents,
    new_weekly_amount_cents, repriced_installments, created_by
  ) values (
    target_org_id, v_ops.agreement_id, v_old_asset_id, v_new_asset.id, v_at, v_reason,
    v_out_inspection, v_in_inspection, v_previous_amount,
    coalesce(v_new_amount, v_previous_amount), v_repriced, auth.uid()
  )
  returning id into v_swap_id;

  insert into gestor.asset_events (
    organization_id, asset_id, agreement_id, event_type, occurred_at, mileage, description, metadata
  ) values
    (
      target_org_id, v_old_asset_id, v_ops.agreement_id, 'RETURN', v_at,
      (input->>'outMileage')::integer, 'Veículo devolvido em troca',
      jsonb_build_object('swapId', v_swap_id)
    ),
    (
      target_org_id, v_new_asset.id, v_ops.agreement_id, 'HANDOVER', v_at,
      v_in_mileage, 'Veículo entregue em troca',
      jsonb_build_object('swapId', v_swap_id)
    );

  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'VEHICLE_SWAPPED',
    format('Troca de veículo: %s', v_reason),
    jsonb_build_object(
      'swapId', v_swap_id,
      'fromAssetId', v_old_asset_id,
      'toAssetId', v_new_asset.id,
      'newWeeklyAmountCents', coalesce(v_new_amount, v_previous_amount),
      'repricedInstallments', v_repriced
    ),
    v_at
  );

  v_response := jsonb_build_object(
    'swapId', v_swap_id,
    'agreementId', v_ops.agreement_id,
    'fromAssetId', v_old_asset_id,
    'toAssetId', v_new_asset.id,
    'outInspectionId', v_out_inspection,
    'inInspectionId', v_in_inspection,
    'repricedInstallments', v_repriced
  );
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- Devolução e acerto final. Mesma regra de buildFinalSettlement:
--   1. vistoria de devolução e leitura final;
--   2. excedente de km desde a última apuração;
--   3. combustível faltante e cobranças de fechamento (avaria, limpeza...);
--   4. semanas que começam depois da devolução são canceladas (sem cobrança
--      emitida nem pagamento); a semana em curso é devida inteira;
--   5. parcelas de caução não quitadas são canceladas; o valor pago é o
--      saldo da caução;
--   6. caução compensa as parcelas em aberto sem cobrança emitida, por
--      ordem de vencimento (APPLY e RETAIN_ALL); o resto é devolvido (APPLY)
--      ou retido (RETAIN_ALL); REFUND_ALL devolve tudo;
--   7. sem saldo: contrato concluído; com saldo: acerto pendente até o
--      pagamento (o job fecha sozinho). Com saldo em aberto, a sobra da
--      caução fica retida (ON_HOLD) e só vira devolução pendente na quitação.
create or replace function gestor.command_rental_close(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'rental:close';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_at timestamptz := coalesce(nullif(input->>'returnedAt', '')::timestamptz, timezone('utc', now()));
  v_return_date date;
  v_due date;
  v_mileage integer := (input->>'mileage')::integer;
  v_fuel integer := (input->>'fuelLevelEighths')::integer;
  v_damages jsonb := coalesce(input->'damages', '[]'::jsonb);
  v_extra jsonb := coalesce(input->'extraCharges', '[]'::jsonb);
  v_deposit_action text := upper(coalesce(nullif(input->>'depositAction', ''), 'APPLY'));
  v_asset_status text;
  v_inspection_id uuid;
  v_reading gestor.vehicle_rental_odometer_readings%rowtype;
  v_excess jsonb;
  v_delivered_fuel integer;
  v_fuel_charge bigint := 0;
  v_item jsonb;
  v_kind text;
  v_amount bigint;
  v_installment_id uuid;
  v_closing_total bigint := 0;
  v_lines jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_cancelled_rent integer := 0;
  v_future_invoiced integer := 0;
  v_deposit_invoiced integer := 0;
  v_deposit_paid bigint := 0;
  v_available bigint;
  v_remaining_deposit bigint;
  v_apply bigint;
  v_applied bigint;
  v_retained bigint;
  v_refund bigint;
  v_open_before bigint;
  v_remaining_due bigint;
  v_open record;
  v_response jsonb;
begin
  perform gestor_private.vehicle_rental_assert_access(target_org_id, true);
  v_cached := gestor_private.vehicle_rental_begin_idempotent(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  if v_deposit_action not in ('APPLY', 'REFUND_ALL', 'RETAIN_ALL') then
    raise exception 'invalid deposit action';
  end if;
  if jsonb_typeof(v_extra) <> 'array' then raise exception 'extraCharges must be a list'; end if;
  if jsonb_typeof(v_damages) <> 'array' then raise exception 'damages must be a list'; end if;

  v_ops := gestor_private.vehicle_rental_lock(target_org_id, (input->>'agreementId')::uuid);
  if v_ops.operational_status <> 'ON_RENT' then
    raise exception 'only a delivered rental can be returned';
  end if;
  select * into v_ag from gestor.asset_agreements where id = v_ops.agreement_id;
  if v_ops.delivered_at is not null and v_at < v_ops.delivered_at then
    raise exception 'return cannot happen before delivery';
  end if;

  v_return_date := (v_at at time zone 'America/Sao_Paulo')::date;
  v_due := coalesce(nullif(input->>'chargesDueDate', '')::date, v_return_date);
  v_asset_status := upper(coalesce(
    nullif(input->>'assetStatusAfterReturn', ''),
    case when jsonb_array_length(v_damages) > 0 then 'MAINTENANCE' else 'AVAILABLE' end
  ));
  if v_asset_status not in ('AVAILABLE', 'MAINTENANCE') then
    raise exception 'invalid vehicle status after return';
  end if;

  -- 1. Vistoria e leitura final.
  v_inspection_id := gestor_private.vehicle_rental_add_inspection(
    v_ops.agreement_id, v_ag.asset_id, 'RETURN', v_at, v_mileage, v_fuel,
    v_damages, coalesce(input->'checklist', '{}'::jsonb), input->>'notes'
  );
  v_reading := gestor_private.vehicle_rental_add_reading(
    v_ops.agreement_id, v_ag.asset_id, 'RETURN', v_mileage, v_at, v_inspection_id
  );

  -- 2. Excedente de km (qualquer modo) desde a última apuração.
  v_excess := gestor_private.vehicle_rental_bill_excess_mileage(v_ops.agreement_id, v_reading.id, v_due);
  if coalesce((v_excess->>'amountCents')::bigint, 0) > 0 then
    v_closing_total := v_closing_total + (v_excess->>'amountCents')::bigint;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'type', 'EXCESS_MILEAGE',
      'description', format('Excedente de %s km', v_excess->>'excessKm'),
      'amountCents', (v_excess->>'amountCents')::bigint,
      'installmentId', v_excess->>'installmentId'
    ));
  end if;

  -- 3a. Combustível: nível da última entrega/troca do veículo atual.
  select i.fuel_level_eighths into v_delivered_fuel
  from gestor.vehicle_rental_inspections i
  where i.agreement_id = v_ops.agreement_id
    and i.asset_id = v_ag.asset_id
    and i.inspection_kind in ('DELIVERY', 'SWAP_IN')
  order by i.performed_at desc, i.created_at desc
  limit 1;
  v_fuel_charge := greatest(coalesce(v_delivered_fuel, v_fuel) - v_fuel, 0)::bigint
    * v_ops.fuel_charge_per_eighth_cents;
  if v_fuel_charge > 0 then
    v_installment_id := gestor_private.vehicle_rental_add_charge(
      v_ops.agreement_id, 'FUEL', v_fuel_charge, v_due,
      format('Combustível: %s/8 na entrega, %s/8 na devolução', v_delivered_fuel, v_fuel),
      null, null, null, v_ag.asset_id, v_inspection_id
    );
    v_closing_total := v_closing_total + v_fuel_charge;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'type', 'FUEL',
      'description', 'Combustível faltante',
      'amountCents', v_fuel_charge,
      'installmentId', v_installment_id
    ));
  end if;

  -- 3b. Cobranças de fechamento informadas.
  for v_item in select value from jsonb_array_elements(v_extra)
  loop
    v_kind := upper(coalesce(v_item->>'kind', ''));
    v_amount := nullif(v_item->>'amountCents', '')::bigint;
    if v_kind not in ('DAMAGE', 'FUEL', 'CLEANING', 'OTHER') then
      raise exception 'invalid closing charge kind';
    end if;
    if v_amount is null or v_amount <= 0 then
      raise exception 'closing charge amount must be positive';
    end if;
    v_installment_id := gestor_private.vehicle_rental_add_charge(
      v_ops.agreement_id, v_kind, v_amount, v_due,
      coalesce(nullif(btrim(coalesce(v_item->>'description', '')), ''), 'Cobrança de devolução'),
      null, null, null, v_ag.asset_id, v_inspection_id
    );
    v_closing_total := v_closing_total + v_amount;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'type', v_kind,
      'description', coalesce(v_item->>'description', 'Cobrança de devolução'),
      'amountCents', v_amount,
      'installmentId', v_installment_id
    ));
  end loop;

  -- 4. Semanas futuras.
  update gestor.receivable_installments i
  set status = 'CANCELLED',
      updated_at = timezone('utc', now())
  from gestor.vehicle_rental_charges c
  where c.installment_id = i.id
    and c.agreement_id = v_ops.agreement_id
    and c.charge_kind = 'RENT'
    and c.period_start > v_return_date
    and i.paid_amount_cents = 0
    and i.invoice_id is null
    and i.status in ('PLANNED', 'OPEN', 'OVERDUE');
  get diagnostics v_cancelled_rent = row_count;

  select count(*)::integer into v_future_invoiced
  from gestor.receivable_installments i
  join gestor.vehicle_rental_charges c on c.installment_id = i.id
  where c.agreement_id = v_ops.agreement_id
    and c.charge_kind = 'RENT'
    and c.period_start > v_return_date
    and i.status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
    and i.paid_amount_cents < i.original_amount_cents;
  if v_future_invoiced > 0 then
    v_warnings := v_warnings || jsonb_build_array(format(
      '%s semana(s) posterior(es) à devolução já têm cobrança emitida ou pagamento parcial; revise e cancele no gateway se for o caso.',
      v_future_invoiced
    ));
  end if;

  -- 5. Caução: valor pago e cancelamento do que não foi quitado.
  select coalesce(sum(i.paid_amount_cents), 0)::bigint into v_deposit_paid
  from gestor.receivable_installments i
  join gestor.vehicle_rental_charges c on c.installment_id = i.id
  where c.agreement_id = v_ops.agreement_id
    and c.charge_kind = 'SECURITY_DEPOSIT';

  select count(*)::integer into v_deposit_invoiced
  from gestor.receivable_installments i
  join gestor.vehicle_rental_charges c on c.installment_id = i.id
  where c.agreement_id = v_ops.agreement_id
    and c.charge_kind = 'SECURITY_DEPOSIT'
    and i.invoice_id is not null
    and i.status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
    and i.paid_amount_cents < i.original_amount_cents;
  if v_deposit_invoiced > 0 then
    v_warnings := v_warnings || jsonb_build_array(format(
      '%s parcela(s) de caução emitida(s) e não paga(s) foram canceladas; cancele a cobrança no gateway.',
      v_deposit_invoiced
    ));
  end if;

  update gestor.receivable_installments i
  set status = 'CANCELLED',
      updated_at = timezone('utc', now())
  from gestor.vehicle_rental_charges c
  where c.installment_id = i.id
    and c.agreement_id = v_ops.agreement_id
    and c.charge_kind = 'SECURITY_DEPOSIT'
    and i.status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
    and i.paid_amount_cents < i.original_amount_cents;

  v_open_before := gestor_private.vehicle_rental_open_balance_cents(v_ops.receivable_plan_id);

  -- 6. Compensação com a caução.
  v_available := case when v_deposit_action = 'REFUND_ALL' then 0 else v_deposit_paid end;
  v_remaining_deposit := v_available;
  for v_open in
    select
      i.id,
      i.sequence,
      i.due_date,
      i.original_amount_cents,
      i.paid_amount_cents,
      (i.original_amount_cents - i.paid_amount_cents) as balance
    from gestor.receivable_installments i
    left join gestor.vehicle_rental_charges c on c.installment_id = i.id
    where i.receivable_plan_id = v_ops.receivable_plan_id
      and coalesce(c.charge_kind, 'OTHER') <> 'SECURITY_DEPOSIT'
      and i.status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
      and i.paid_amount_cents < i.original_amount_cents
      and i.invoice_id is null
    order by i.due_date, i.sequence
    for update of i
  loop
    exit when v_remaining_deposit <= 0;
    v_apply := least(v_remaining_deposit, v_open.balance);
    update gestor.receivable_installments
    set paid_amount_cents = paid_amount_cents + v_apply,
        status = case
          when paid_amount_cents + v_apply >= original_amount_cents then 'PAID'
          else 'PARTIALLY_PAID'
        end,
        paid_at = case
          when paid_amount_cents + v_apply >= original_amount_cents then v_at
          else paid_at
        end,
        updated_amount_snapshot = coalesce(updated_amount_snapshot, '{}'::jsonb)
          || jsonb_build_object('depositOffsetCents', v_apply, 'depositOffsetAt', v_at),
        updated_at = timezone('utc', now())
    where id = v_open.id;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'type', 'DEPOSIT_OFFSET',
      'description', format('Caução compensada na parcela %s', v_open.sequence),
      'amountCents', v_apply,
      'installmentId', v_open.id
    ));
    v_remaining_deposit := v_remaining_deposit - v_apply;
  end loop;

  v_applied := v_available - v_remaining_deposit;
  v_retained := case when v_deposit_action = 'RETAIN_ALL' then v_deposit_paid - v_applied else 0 end;
  v_refund := v_deposit_paid - v_applied - v_retained;
  v_remaining_due := gestor_private.vehicle_rental_open_balance_cents(v_ops.receivable_plan_id);

  update gestor.vehicle_rental_deposits
  set status = case
        when v_deposit_paid > 0 then 'SETTLED'
        when status = 'NONE' then 'NONE'
        else 'CANCELLED'
      end,
      applied_cents = v_applied,
      retained_cents = v_retained,
      refund_cents = v_refund,
      refund_status = case
        when v_refund = 0 then 'NOT_APPLICABLE'
        when v_remaining_due > 0 then 'ON_HOLD'
        else 'PENDING'
      end,
      retention_reason = case
        when v_retained > 0 then coalesce(nullif(btrim(coalesce(input->>'retentionReason', '')), ''), 'Retenção contratual na devolução')
        else null
      end,
      settled_at = timezone('utc', now())
  where agreement_id = v_ops.agreement_id;

  -- 7. Estado final.
  update gestor.vehicle_rental_operations
  set returned_at = v_at,
      operational_status = 'SETTLEMENT_PENDING'
  where agreement_id = v_ops.agreement_id;
  update gestor.asset_agreements
  set ends_at = v_return_date,
      updated_at = timezone('utc', now())
  where id = v_ops.agreement_id;
  update gestor.business_assets
  set status = v_asset_status,
      updated_at = timezone('utc', now())
  where id = v_ag.asset_id;

  insert into gestor.vehicle_rental_settlements (
    agreement_id, organization_id, returned_at, return_inspection_id, deposit_action,
    closing_charges_cents, open_balance_before_offset_cents, deposit_paid_cents,
    deposit_applied_cents, deposit_retained_cents, deposit_refund_cents,
    remaining_due_cents, cancelled_future_rent, lines, warnings, created_by
  ) values (
    v_ops.agreement_id, target_org_id, v_at, v_inspection_id, v_deposit_action,
    v_closing_total, v_open_before, v_deposit_paid,
    v_applied, v_retained, v_refund,
    v_remaining_due, v_cancelled_rent, v_lines, v_warnings, auth.uid()
  );

  insert into gestor.asset_events (
    organization_id, asset_id, agreement_id, event_type, occurred_at, mileage, description, metadata
  ) values (
    target_org_id, v_ag.asset_id, v_ops.agreement_id, 'RETURN', v_at, v_mileage,
    'Devolução do veículo e acerto final',
    jsonb_build_object('inspectionId', v_inspection_id, 'remainingDueCents', v_remaining_due)
  );
  perform gestor_private.vehicle_rental_log(
    v_ops.agreement_id,
    'RETURNED',
    format('Veículo devolvido com %s km', v_mileage),
    jsonb_build_object(
      'inspectionId', v_inspection_id,
      'closingChargesCents', v_closing_total,
      'depositAppliedCents', v_applied,
      'depositRetainedCents', v_retained,
      'depositRefundCents', v_refund,
      'remainingDueCents', v_remaining_due,
      'cancelledFutureRent', v_cancelled_rent
    ),
    v_at
  );

  if v_remaining_due = 0 then
    perform gestor_private.vehicle_rental_complete(v_ops.agreement_id);
  end if;

  v_response := jsonb_build_object(
    'agreementId', v_ops.agreement_id,
    'returnInspectionId', v_inspection_id,
    'closingChargesCents', v_closing_total,
    'openBalanceBeforeOffsetCents', v_open_before,
    'depositPaidCents', v_deposit_paid,
    'depositAppliedCents', v_applied,
    'depositRetainedCents', v_retained,
    'depositRefundCents', v_refund,
    'remainingDueCents', v_remaining_due,
    'cancelledFutureRent', v_cancelled_rent,
    'operationalStatus', case when v_remaining_due = 0 then 'CLOSED' else 'SETTLEMENT_PENDING' end,
    'lines', v_lines,
    'warnings', v_warnings
  );
  perform gestor_private.vehicle_rental_save_idempotent(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Visões para a tela de detalhe
-- ---------------------------------------------------------------------------

create or replace view gestor.app_vehicle_rental_operation_detail
with (security_invoker = true)
as
select
  ag.id,
  ag.organization_id,
  ag.number,
  ag.status as agreement_status,
  ag.starts_at,
  ag.ends_at,
  cp.id as driver_id,
  cp.display_name as driver,
  cp.billing_contact_masked as driver_contact,
  a.id as asset_id,
  a.name as vehicle,
  v.plate_masked,
  v.mileage as current_mileage,
  vr.rental_amount_cents,
  vr.security_deposit_cents,
  vr.start_mileage,
  vr.mileage_limit_per_period,
  vr.excess_mileage_amount_cents,
  vr.traffic_fine_responsibility,
  vr.ride_hailing_platform,
  o.weekly_amount_cents,
  o.weeks_ahead,
  o.block_after_days_late,
  o.excess_mileage_mode,
  o.fuel_charge_per_eighth_cents,
  o.operational_status,
  o.delivered_at,
  o.returned_at,
  o.closed_at,
  o.is_blocked,
  o.block_source,
  o.blocked_at,
  o.block_reason,
  o.manual_unblock_at,
  o.last_generated_at,
  rp.id as receivable_plan_id,
  rp.first_due_date,
  d.status as deposit_status,
  d.amount_cents as deposit_amount_cents,
  coalesce(dep.paid_cents, 0)::bigint as deposit_paid_cents,
  d.applied_cents as deposit_applied_cents,
  d.retained_cents as deposit_retained_cents,
  d.refund_cents as deposit_refund_cents,
  d.refund_status as deposit_refund_status,
  d.refunded_at as deposit_refunded_at,
  coalesce(bal.open_balance_cents, 0)::bigint as open_balance_cents,
  coalesce(bal.overdue_balance_cents, 0)::bigint as overdue_balance_cents,
  bal.oldest_overdue_due_date,
  case
    when bal.oldest_overdue_due_date is null then 0
    else gestor_private.vehicle_rental_today() - bal.oldest_overdue_due_date
  end as days_late
from gestor.asset_agreements ag
join gestor.vehicle_rentals vr on vr.agreement_id = ag.id
join gestor.vehicle_rental_operations o on o.agreement_id = ag.id
join gestor.receivable_plans rp on rp.id = o.receivable_plan_id
join gestor.counterparties cp on cp.id = vr.driver_counterparty_id
join gestor.business_assets a on a.id = ag.asset_id
left join gestor.vehicles v on v.asset_id = a.id
left join gestor.vehicle_rental_deposits d on d.agreement_id = ag.id
left join lateral (
  select sum(i.paid_amount_cents) as paid_cents
  from gestor.receivable_installments i
  join gestor.vehicle_rental_charges c on c.installment_id = i.id
  where c.agreement_id = ag.id
    and c.charge_kind = 'SECURITY_DEPOSIT'
) dep on true
left join lateral (
  select
    sum(i.original_amount_cents - i.paid_amount_cents) as open_balance_cents,
    sum(i.original_amount_cents - i.paid_amount_cents)
      filter (where i.due_date < gestor_private.vehicle_rental_today()) as overdue_balance_cents,
    min(i.due_date) filter (where i.due_date < gestor_private.vehicle_rental_today()) as oldest_overdue_due_date
  from gestor.receivable_installments i
  where i.receivable_plan_id = rp.id
    and i.status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
    and i.paid_amount_cents < i.original_amount_cents
) bal on true
where ag.agreement_type = 'VEHICLE_RENTAL';

create or replace view gestor.app_vehicle_rental_charge_directory
with (security_invoker = true)
as
select
  i.id,
  i.organization_id,
  o.agreement_id,
  i.sequence,
  coalesce(c.charge_kind, 'OTHER') as charge_kind,
  c.period_index,
  c.period_start,
  c.period_end,
  coalesce(c.description, concat('Parcela ', i.sequence)) as description,
  c.source_id,
  i.due_date,
  i.original_amount_cents,
  i.paid_amount_cents,
  i.status,
  i.invoice_id,
  i.paid_at,
  calc.days_late,
  calc.updated_amount_cents
from gestor.vehicle_rental_operations o
join gestor.receivable_installments i on i.receivable_plan_id = o.receivable_plan_id
left join gestor.vehicle_rental_charges c on c.installment_id = i.id
left join lateral gestor_private.calculate_receivable_amount(i.id, gestor_private.vehicle_rental_today()) calc on true;

revoke all on gestor.app_vehicle_rental_operation_detail from anon;
revoke all on gestor.app_vehicle_rental_charge_directory from anon;
grant select on gestor.app_vehicle_rental_operation_detail to authenticated;
grant select on gestor.app_vehicle_rental_charge_directory to authenticated;

-- ---------------------------------------------------------------------------
-- 7. RLS: leitura por permissão de locação e módulo; sem escrita direta.
-- ---------------------------------------------------------------------------

do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'vehicle_rental_settings',
    'vehicle_rental_operations',
    'vehicle_rental_charges',
    'vehicle_rental_inspections',
    'vehicle_rental_inspection_photos',
    'vehicle_rental_odometer_readings',
    'vehicle_rental_mileage_charges',
    'vehicle_rental_traffic_fines',
    'vehicle_rental_deposits',
    'vehicle_rental_vehicle_swaps',
    'vehicle_rental_settlements',
    'vehicle_rental_timeline'
  ]
  loop
    execute format('alter table gestor.%I enable row level security', table_name);
    execute format('drop policy if exists %I on gestor.%I', table_name || '_rental_read', table_name);
    execute format(
      'create policy %I on gestor.%I for select to authenticated using ('
        || '(gestor_private.has_permission(organization_id, ''leases.read'') or gestor_private.has_permission(organization_id, ''leases.write''))'
        || ' and gestor_private.tenant_has_module(organization_id, ''vehicle_rentals''))',
      table_name || '_rental_read',
      table_name
    );
    execute format('revoke all on gestor.%I from anon', table_name);
    execute format('revoke insert, update, delete, truncate on gestor.%I from authenticated', table_name);
    execute format('grant select on gestor.%I to authenticated', table_name);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Permissões de execução
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.vehicle_rental_period_start(date, integer, integer) from public, anon;
revoke all on function gestor_private.vehicle_rental_period_due_date(date, integer, integer) from public, anon;
revoke all on function gestor_private.vehicle_rental_allowance_periods(integer, integer) from public, anon;
revoke all on function gestor_private.vehicle_rental_fine_charge_cents(bigint, integer, bigint) from public, anon;
revoke all on function gestor_private.vehicle_rental_today() from public, anon;
grant execute on function gestor_private.vehicle_rental_today() to authenticated, service_role;
grant execute on function gestor_private.vehicle_rental_period_start(date, integer, integer) to authenticated, service_role;
grant execute on function gestor_private.vehicle_rental_period_due_date(date, integer, integer) to authenticated, service_role;
grant execute on function gestor_private.vehicle_rental_allowance_periods(integer, integer) to authenticated, service_role;
grant execute on function gestor_private.vehicle_rental_fine_charge_cents(bigint, integer, bigint) to authenticated, service_role;

revoke all on function gestor_private.vehicle_rental_assert_access(uuid, boolean) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_begin_idempotent(text, text, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_save_idempotent(uuid, text, text, jsonb, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_log(uuid, text, text, jsonb, timestamptz) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_ensure_operations(uuid) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_lock(uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_add_charge(uuid, text, bigint, date, text, integer, date, date, uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_add_reading(uuid, uuid, text, integer, timestamptz, uuid) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_add_inspection(uuid, uuid, text, timestamptz, integer, integer, jsonb, jsonb, text) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_bill_excess_mileage(uuid, uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_asset_at(uuid, timestamptz) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_open_balance_cents(uuid) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_complete(uuid) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_reopen_for_charge(uuid) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_plan_created() from public, anon, authenticated;
revoke all on function gestor_private.vehicle_rental_agreement_ended() from public, anon, authenticated;
revoke all on function gestor_private.generate_vehicle_rental_charges(uuid, date, uuid) from public, anon, authenticated;
revoke all on function gestor_private.evaluate_vehicle_rental_blocks(uuid, date, uuid) from public, anon, authenticated;
revoke all on function gestor_private.finalize_vehicle_rental_settlements(uuid) from public, anon, authenticated;
revoke all on function gestor_private.run_vehicle_rental_schedule(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.generate_due_asset_receivables(uuid, date) from public, anon, authenticated;

grant execute on function gestor_private.generate_vehicle_rental_charges(uuid, date, uuid) to service_role;
grant execute on function gestor_private.evaluate_vehicle_rental_blocks(uuid, date, uuid) to service_role;
grant execute on function gestor_private.finalize_vehicle_rental_settlements(uuid) to service_role;
grant execute on function gestor_private.run_vehicle_rental_schedule(uuid, date) to service_role;
grant execute on function gestor_private.generate_due_asset_receivables(uuid, date) to service_role;

do $$
declare
  function_name text;
begin
  foreach function_name in array array[
    'command_rental_generate_charges',
    'command_rental_update_settings',
    'command_rental_record_delivery',
    'command_rental_record_inspection',
    'command_rental_record_mileage',
    'command_rental_register_inspection_photo',
    'command_rental_confirm_inspection_photo',
    'command_rental_charge_deposit',
    'command_rental_confirm_deposit_refund',
    'command_rental_add_charge',
    'command_rental_register_traffic_fine',
    'command_rental_update_traffic_fine',
    'command_rental_set_block',
    'command_rental_swap_vehicle',
    'command_rental_close'
  ]
  loop
    execute format('revoke all on function gestor.%I(jsonb) from public, anon', function_name);
    execute format('grant execute on function gestor.%I(jsonb) to authenticated, service_role', function_name);
  end loop;
end;
$$;

revoke all on function gestor.command_rental_run_schedule(jsonb) from public, anon, authenticated;
grant execute on function gestor.command_rental_run_schedule(jsonb) to service_role;

-- ---------------------------------------------------------------------------
-- 9. Locações semanais já cadastradas entram na operação. Locação já ativa
--    é tratada como entregue (a entrega aconteceu fora do sistema), com a
--    leitura inicial no km de início do contrato.
-- ---------------------------------------------------------------------------

do $$
declare
  v_row record;
  v_ops gestor.vehicle_rental_operations%rowtype;
begin
  for v_row in
    select ag.id, ag.asset_id, ag.status, ag.activated_at, vr.start_mileage
    from gestor.asset_agreements ag
    join gestor.vehicle_rentals vr on vr.agreement_id = ag.id
    where ag.agreement_type = 'VEHICLE_RENTAL'
      and vr.rental_frequency = 'WEEKLY'
  loop
    v_ops := gestor_private.vehicle_rental_ensure_operations(v_row.id);
    if v_ops.agreement_id is not null
       and v_ops.operational_status = 'AWAITING_DELIVERY'
       and v_row.status in ('ACTIVE', 'OVERDUE') then
      update gestor.vehicle_rental_operations
      set operational_status = 'ON_RENT',
          delivered_at = coalesce(v_row.activated_at, timezone('utc', now()))
      where agreement_id = v_row.id;
      perform gestor_private.vehicle_rental_add_reading(
        v_row.id,
        v_row.asset_id,
        'DELIVERY',
        v_row.start_mileage,
        coalesce(v_row.activated_at, timezone('utc', now())),
        null
      );
    end if;
  end loop;
end;
$$;

commit;

reset search_path;
