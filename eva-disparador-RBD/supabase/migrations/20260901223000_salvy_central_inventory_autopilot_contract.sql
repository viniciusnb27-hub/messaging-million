-- Salvy central inventory and WhatsApp autopilot contract.
-- Inventory discovery is separated from tenant allocation and provider effects.
-- This migration does not enable any external effect.

begin;

create schema if not exists private;

create table if not exists private.eva_salvy_inventory_sync_runs (
  id uuid primary key default gen_random_uuid(),
  source text not null default 'salvy_api_v2',
  status text not null default 'running'
    check (status in ('running', 'completed', 'partial', 'failed', 'unknown')),
  snapshot_sha256 text,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  received_count integer not null default 0 check (received_count >= 0),
  created_count integer not null default 0 check (created_count >= 0),
  updated_count integer not null default 0 check (updated_count >= 0),
  unchanged_count integer not null default 0 check (unchanged_count >= 0),
  conflict_count integer not null default 0 check (conflict_count >= 0),
  not_seen_count integer not null default 0 check (not_seen_count >= 0),
  safe_error_code text,
  triggered_by text not null default 'scheduler'
    check (triggered_by in ('scheduler', 'operator', 'recovery')),
  created_at timestamptz not null default now(),
  unique (source, snapshot_sha256)
);

create table if not exists private.eva_salvy_inventory_items (
  id uuid primary key default gen_random_uuid(),
  provider_account_ref text not null default 'salvy-primary',
  provider_resource_id text not null,
  e164 text,
  provider_status text not null,
  lifecycle_status text not null default 'discovered'
    check (lifecycle_status in ('discovered', 'available', 'reserved', 'allocated', 'activation_pending', 'active', 'quarantined', 'not_seen', 'cancelled', 'unknown')),
  name text,
  cost_center text,
  employee_id text,
  custom_fields jsonb not null default '{}'::jsonb check (jsonb_typeof(custom_fields) = 'object'),
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz,
  last_provider_updated_at timestamptz,
  last_sync_run_id uuid references private.eva_salvy_inventory_sync_runs(id),
  missing_full_sync_count integer not null default 0 check (missing_full_sync_count >= 0),
  quarantine_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (provider_account_ref, provider_resource_id)
);

create unique index if not exists eva_salvy_inventory_e164_unique_idx
  on private.eva_salvy_inventory_items (e164) where e164 is not null;
create index if not exists eva_salvy_inventory_lifecycle_idx
  on private.eva_salvy_inventory_items (lifecycle_status, updated_at desc);

create table if not exists private.eva_salvy_number_allocations (
  id uuid primary key default gen_random_uuid(),
  inventory_item_id uuid not null references private.eva_salvy_inventory_items(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  device_id uuid references public.devices(id) on delete restrict,
  allocation_status text not null default 'reserved'
    check (allocation_status in ('reserved', 'active', 'released', 'conflict')),
  purpose text not null default 'whatsapp_operation',
  cost_center text,
  idempotency_key text not null,
  allocated_by uuid references auth.users(id) on delete set null,
  allocation_source text not null default 'eva_command'
    check (allocation_source in ('eva_command', 'reconciliation', 'migration')),
  reason text not null,
  valid_from timestamptz not null default now(),
  valid_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (valid_until is null or valid_until >= valid_from),
  unique (empresa_id, product_id, idempotency_key)
);

create unique index if not exists eva_salvy_one_current_allocation_idx
  on private.eva_salvy_number_allocations (inventory_item_id)
  where allocation_status in ('reserved', 'active');
create index if not exists eva_salvy_allocations_empresa_product_idx
  on private.eva_salvy_number_allocations (empresa_id, product_id, allocation_status, updated_at desc);

create table if not exists private.eva_salvy_activation_sessions (
  id uuid primary key default gen_random_uuid(),
  inventory_item_id uuid not null references private.eva_salvy_inventory_items(id) on delete restrict,
  allocation_id uuid not null references private.eva_salvy_number_allocations(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  target_provider text not null check (target_provider in ('uazapi', 'evolution')),
  status text not null default 'pending'
    check (status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator', 'completed', 'expired', 'failed', 'cancelled')),
  provider_instance_ref text,
  sms_provider_event_id text,
  verification_code_present boolean not null default false,
  attempt_count integer not null default 0 check (attempt_count >= 0),
  expires_at timestamptz not null default (now() + interval '15 minutes'),
  last_error_code text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists eva_salvy_one_open_activation_idx
  on private.eva_salvy_activation_sessions (inventory_item_id)
  where status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator');

create table if not exists private.eva_salvy_webhook_inbox (
  id uuid primary key default gen_random_uuid(),
  provider_event_id text not null unique,
  event_type text not null,
  provider_resource_id text,
  inventory_item_id uuid references private.eva_salvy_inventory_items(id) on delete set null,
  status text not null default 'received'
    check (status in ('received', 'processed', 'ignored', 'failed')),
  verification_code_present boolean not null default false,
  payload_redacted jsonb not null default '{}'::jsonb check (jsonb_typeof(payload_redacted) = 'object'),
  body_sha256 text,
  safe_error_code text,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists eva_salvy_webhook_inbox_resource_idx
  on private.eva_salvy_webhook_inbox (provider_resource_id, received_at desc);

create table if not exists private.eva_salvy_reconnect_attempts (
  id uuid primary key default gen_random_uuid(),
  allocation_id uuid not null references private.eva_salvy_number_allocations(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  status text not null default 'running'
    check (status in ('running', 'succeeded', 'requires_operator', 'failed', 'skipped')),
  attempt_count integer not null default 0 check (attempt_count >= 0),
  lease_until timestamptz not null default (now() + interval '2 minutes'),
  next_attempt_at timestamptz,
  safe_error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists eva_salvy_reconnect_running_device_idx
  on private.eva_salvy_reconnect_attempts (device_id) where status = 'running';
create index if not exists eva_salvy_reconnect_due_idx
  on private.eva_salvy_reconnect_attempts (next_attempt_at, updated_at desc)
  where status in ('failed', 'requires_operator');

revoke all on private.eva_salvy_inventory_sync_runs from public, anon, authenticated;
revoke all on private.eva_salvy_inventory_items from public, anon, authenticated;
revoke all on private.eva_salvy_number_allocations from public, anon, authenticated;
revoke all on private.eva_salvy_activation_sessions from public, anon, authenticated;
revoke all on private.eva_salvy_webhook_inbox from public, anon, authenticated;
revoke all on private.eva_salvy_reconnect_attempts from public, anon, authenticated;
grant all on private.eva_salvy_inventory_sync_runs to service_role;
grant all on private.eva_salvy_inventory_items to service_role;
grant all on private.eva_salvy_number_allocations to service_role;
grant all on private.eva_salvy_activation_sessions to service_role;
grant all on private.eva_salvy_webhook_inbox to service_role;
grant all on private.eva_salvy_reconnect_attempts to service_role;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values
  ('SALVY_INVENTORY_SYNC', 'INTEGRATIONS', 'Reconciliação do inventário Salvy', 'MEDIUM'),
  ('SALVY_NUMBER_ALLOCATION', 'INTEGRATIONS', 'Alocação governada de número Salvy', 'HIGH'),
  ('SALVY_WHATSAPP_ACTIVATION', 'INTEGRATIONS', 'Ativação WhatsApp de número Salvy', 'CRITICAL')
on conflict (code) do nothing;

insert into public.eva_command_catalog(command_type, domain, record_type, mutation_mode, required_capability, risk_class, requires_human_approval, external_effect)
values
  ('salvy.inventory.sync', 'INTEGRATIONS', 'salvy_inventory', 'COMPLETE_ACTION', 'integrations.read', 'MEDIUM', false, false),
  ('salvy.number.allocate', 'INTEGRATIONS', 'salvy_number_allocation', 'COMPLETE_ACTION', 'integrations.salvy.manage', 'HIGH', true, false),
  ('salvy.whatsapp.activation.start', 'INTEGRATIONS', 'salvy_activation', 'COMPLETE_ACTION', 'integrations.salvy.manage', 'CRITICAL', true, true),
  ('salvy.whatsapp.reconnect', 'INTEGRATIONS', 'salvy_activation', 'COMPLETE_ACTION', 'integrations.salvy.manage', 'CRITICAL', true, true)
on conflict (command_type) do update set
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = excluded.external_effect,
  active = true;

create or replace function public.eva_salvy_inventory_read(p_empresa_id uuid)
returns jsonb
language plpgsql stable security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_role text := coalesce(auth.role(), '');
  v_rows jsonb;
begin
  if v_role <> 'service_role' and (v_user is null or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user)) then
    raise exception 'Salvy inventory access denied' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', item.id,
    'providerResourceId', item.provider_resource_id,
    'e164', item.e164,
    'providerStatus', item.provider_status,
    'lifecycleStatus', item.lifecycle_status,
    'name', item.name,
    'lastSeenAt', item.last_seen_at,
    'updatedAt', item.updated_at,
    'allocation', case when allocation.id is null then null else jsonb_build_object(
      'id', allocation.id, 'empresaId', allocation.empresa_id,
      'productId', allocation.product_id, 'deviceId', allocation.device_id,
      'status', allocation.allocation_status
    ) end
  ) order by item.updated_at desc), '[]'::jsonb)
    into v_rows
  from private.eva_salvy_inventory_items item
  left join lateral (
    select allocation_row.*
    from private.eva_salvy_number_allocations allocation_row
    where allocation_row.inventory_item_id = item.id
      and allocation_row.empresa_id = p_empresa_id
      and allocation_row.allocation_status in ('reserved', 'active')
    order by allocation_row.updated_at desc
    limit 1
  ) allocation on true
  where allocation.id is not null or not exists (
    select 1 from private.eva_salvy_number_allocations any_allocation
    where any_allocation.inventory_item_id = item.id
      and any_allocation.allocation_status in ('reserved', 'active')
  );

  return jsonb_build_object('empresaId', p_empresa_id, 'items', v_rows, 'source', 'salvy_api_v2', 'readOnly', true);
end;
$$;

revoke all on function public.eva_salvy_inventory_read(uuid) from public, anon, service_role;
grant execute on function public.eva_salvy_inventory_read(uuid) to authenticated;

comment on table private.eva_salvy_inventory_items is 'Central Salvy inventory. Allocation to empresa/product/device is a separate governed command.';
comment on table private.eva_salvy_activation_sessions is 'WhatsApp activation state. Provider confirmation is required before completed; OTP is never stored.';

create or replace function public.eva_salvy_allocate_number(
  p_inventory_item_id uuid,
  p_empresa_id uuid,
  p_product_id uuid,
  p_device_id uuid default null,
  p_idempotency_key text default null,
  p_reason text default null
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_role text := coalesce(auth.role(), '');
  v_item private.eva_salvy_inventory_items;
  v_existing private.eva_salvy_number_allocations;
  v_allocation private.eva_salvy_number_allocations;
begin
  if nullif(btrim(coalesce(p_idempotency_key, '')), '') is null
     or nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Idempotency key and reason are required' using errcode = '22023';
  end if;
  if v_role <> 'service_role' and (v_user is null or not private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user)) then
    raise exception 'Salvy allocation access denied' using errcode = '42501';
  end if;
  if not exists (select 1 from public.crm_empresas where id = p_empresa_id and active) then
    raise exception 'Active company required' using errcode = '22023';
  end if;
  if not exists (select 1 from public.eva_products where id = p_product_id and status = 'active') then
    raise exception 'Active product required' using errcode = '22023';
  end if;
  if p_device_id is not null and not exists (
    select 1 from public.device_empresa_assignments
    where device_id = p_device_id and empresa_id = p_empresa_id and released_at is null
  ) then
    raise exception 'Device is not assigned to company' using errcode = '42501';
  end if;

  select * into v_existing
  from private.eva_salvy_number_allocations
  where empresa_id = p_empresa_id and product_id = p_product_id and idempotency_key = btrim(p_idempotency_key)
  limit 1;
  if found then
    return jsonb_build_object('allocationId', v_existing.id, 'status', v_existing.allocation_status, 'idempotent', true);
  end if;

  select * into v_item
  from private.eva_salvy_inventory_items
  where id = p_inventory_item_id
  for update;
  if not found or v_item.lifecycle_status not in ('active', 'available') then
    raise exception 'Salvy number is not allocatable' using errcode = '40901';
  end if;
  if exists (
    select 1 from private.eva_salvy_number_allocations
    where inventory_item_id = p_inventory_item_id and allocation_status in ('reserved', 'active')
  ) then
    raise exception 'Salvy number already allocated' using errcode = '23505';
  end if;

  insert into private.eva_salvy_number_allocations(
    inventory_item_id, empresa_id, product_id, device_id, allocation_status,
    idempotency_key, allocated_by, reason
  ) values (
    p_inventory_item_id, p_empresa_id, p_product_id, p_device_id, 'active',
    btrim(p_idempotency_key), v_user, btrim(p_reason)
  ) returning * into v_allocation;

  update private.eva_salvy_inventory_items
  set lifecycle_status = 'allocated', updated_at = now()
  where id = p_inventory_item_id;

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, p_product_id, 'salvy_number_allocation', v_allocation.id,
    'SALVY_NUMBER_ALLOCATED',
    jsonb_build_object('inventoryItemId', p_inventory_item_id, 'deviceId', p_device_id),
    v_user
  );

  return jsonb_build_object('allocationId', v_allocation.id, 'status', v_allocation.allocation_status, 'idempotent', false);
end;
$$;

revoke all on function public.eva_salvy_allocate_number(uuid, uuid, uuid, uuid, text, text) from public, anon, service_role;
grant execute on function public.eva_salvy_allocate_number(uuid, uuid, uuid, uuid, text, text) to authenticated;

commit;
