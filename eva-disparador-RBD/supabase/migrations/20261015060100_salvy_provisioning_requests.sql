-- Governed Salvy v2 virtual phone account provisioning.
-- This adds request/approval/reconciliation state only. A separate Edge action
-- performs the provider call after approval and a one-shot dispatch claim.

begin;

create table if not exists private.eva_salvy_provisioning_batches (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  idempotency_key text not null,
  command_id uuid not null references public.eva_commands(id) on delete restrict,
  requested_count integer not null check (requested_count between 1 and 20),
  request_payload jsonb not null check (jsonb_typeof(request_payload) = 'array'),
  reason text not null check (length(reason) between 1 and 500),
  status text not null default 'pending_approval'
    check (status in ('pending_approval', 'approved', 'dispatching', 'unknown', 'completed', 'rejected', 'reconciliation_required')),
  requested_by uuid not null references auth.users(id) on delete restrict,
  approved_by uuid references auth.users(id) on delete restrict,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, idempotency_key),
  check ((approved_by is null) = (approved_at is null)),
  check (approved_by is null or approved_by <> requested_by)
);

create table if not exists private.eva_salvy_provisioning_requests (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references private.eva_salvy_provisioning_batches(id) on delete restrict,
  ordinal integer not null check (ordinal between 1 and 20),
  area_code text not null check (area_code ~ '^[0-9]{1,32}$'),
  name text check (name is null or length(name) <= 120),
  cost_center text check (cost_center is null or length(cost_center) <= 120),
  employee_id text check (employee_id is null or length(employee_id) <= 120),
  custom_fields jsonb not null default '{}'::jsonb check (jsonb_typeof(custom_fields) = 'object'),
  reconciliation_marker uuid not null default gen_random_uuid() unique,
  status text not null default 'pending_approval'
    check (status in ('pending_approval', 'approved', 'dispatching', 'created', 'failed', 'unknown', 'reconciled_created', 'reconciled_absent', 'rejected')),
  attempt_count integer not null default 0 check (attempt_count between 0 and 2),
  attempt_key uuid,
  retry_approved_by uuid references auth.users(id) on delete restrict,
  provider_resource_id text,
  reconciliation_checked_at timestamptz,
  safe_error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (batch_id, ordinal),
  check ((status in ('dispatching', 'created', 'failed', 'unknown', 'reconciled_created', 'reconciled_absent')) or attempt_count = 0 or status = 'approved')
);

create index if not exists eva_salvy_provisioning_batch_status_idx
  on private.eva_salvy_provisioning_batches (empresa_id, status, created_at desc);
create index if not exists eva_salvy_provisioning_request_status_idx
  on private.eva_salvy_provisioning_requests (batch_id, status, ordinal);
create unique index if not exists eva_salvy_provisioning_attempt_key_idx
  on private.eva_salvy_provisioning_requests (attempt_key) where attempt_key is not null;

revoke all on private.eva_salvy_provisioning_batches from public, anon, authenticated;
revoke all on private.eva_salvy_provisioning_requests from public, anon, authenticated;
grant all on private.eva_salvy_provisioning_batches to service_role;
grant all on private.eva_salvy_provisioning_requests to service_role;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('SALVY_VIRTUAL_PHONE_PROVISIONING', 'INTEGRATIONS', 'Provisionamento governado de conta Salvy', 'CRITICAL')
on conflict (code) do nothing;

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'salvy.virtual_phone.provision', 'INTEGRATIONS', 'salvy_provisioning',
  'COMPLETE_ACTION', 'integrations.salvy.manage', 'CRITICAL', true, true
)
on conflict (command_type) do update set
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = excluded.external_effect,
  active = true;

create or replace function public.eva_salvy_provision_batch(
  p_empresa_id uuid,
  p_product_id uuid,
  p_idempotency_key text,
  p_reason text,
  p_requests jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_role text := coalesce(auth.role(), '');
  v_batch private.eva_salvy_provisioning_batches;
  v_command public.eva_commands;
  v_item jsonb;
  v_field record;
  v_ordinal integer := 0;
  v_area_code text;
begin
  if v_role = 'service_role' or v_user is null then
    raise exception 'Authenticated requester required' using errcode = '42501';
  end if;
  if nullif(btrim(coalesce(p_idempotency_key, '')), '') is null
     or length(btrim(p_idempotency_key)) > 160
     or nullif(btrim(coalesce(p_reason, '')), '') is null
     or p_requests is null
     or jsonb_typeof(p_requests) <> 'array'
     or jsonb_array_length(p_requests) not between 1 and 20 then
    raise exception 'Invalid Salvy provisioning request' using errcode = '22023';
  end if;
  if not private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user) then
    raise exception 'Salvy provisioning access denied' using errcode = '42501';
  end if;
  if not exists (select 1 from public.crm_empresas where id = p_empresa_id and active)
     or not exists (select 1 from public.eva_products where id = p_product_id and status = 'active') then
    raise exception 'Active company and product required' using errcode = '22023';
  end if;

  -- Serialize duplicate authenticated requests before reading the batch. A
  -- concurrent caller waits for the first transaction, then returns its batch
  -- as an idempotent replay instead of hitting eva_commands' unique index.
  perform pg_advisory_xact_lock(hashtextextended(
    p_empresa_id::text || ':' || length(btrim(p_idempotency_key))::text || ':' || btrim(p_idempotency_key),
    0
  ));

  select * into v_batch
    from private.eva_salvy_provisioning_batches
   where empresa_id = p_empresa_id and idempotency_key = btrim(p_idempotency_key)
   for update;
  if found then
    if v_batch.product_id <> p_product_id
       or v_batch.request_payload <> p_requests
       or v_batch.reason <> left(btrim(p_reason), 500) then
      raise exception 'Idempotency key reused with different Salvy request payload' using errcode = '23505';
    end if;
    return jsonb_build_object('batchId', v_batch.id, 'commandId', v_batch.command_id,
      'requestIds', (select coalesce(jsonb_agg(id order by ordinal), '[]'::jsonb)
        from private.eva_salvy_provisioning_requests where batch_id = v_batch.id),
      'status', v_batch.status, 'replayed', true, 'externalEffects', false);
  end if;

  -- Account-wide by design: the Salvy credential/account is shared across
  -- tenants, so an uncertain create must be reconciled before any new purchase.
  if exists (select 1 from private.eva_salvy_provisioning_requests where status in ('unknown', 'dispatching')) then
    raise exception 'Uncertain Salvy provisioning must be reconciled before a new request' using errcode = '23514';
  end if;

  insert into public.eva_commands(
    empresa_id, product_id, command_type, aggregate_type, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, actor_user_id, result
  ) values (
    p_empresa_id, p_product_id, 'salvy.virtual_phone.provision', 'salvy_provisioning_batch',
    btrim(p_idempotency_key), jsonb_build_object('requestCount', jsonb_array_length(p_requests)),
    'PENDING_APPROVAL', 'integrations.salvy.manage', 'CRITICAL', true, false,
    'SALVY_VIRTUAL_PHONE_PROVISIONING', v_user,
    jsonb_build_object('status', 'pending_approval', 'externalEffects', false)
  ) returning * into v_command;

  insert into private.eva_salvy_provisioning_batches(
    empresa_id, product_id, idempotency_key, command_id, requested_count, request_payload, reason, requested_by
  ) values (
    p_empresa_id, p_product_id, btrim(p_idempotency_key), v_command.id,
    jsonb_array_length(p_requests), p_requests, left(btrim(p_reason), 500), v_user
  ) returning * into v_batch;

  for v_item in select value from jsonb_array_elements(p_requests) loop
    v_ordinal := v_ordinal + 1;
    v_area_code := nullif(btrim(v_item->>'areaCode'), '');
    if v_area_code is null or length(v_area_code) > 32 or v_area_code !~ '^[0-9]+$'
       or (v_item ? 'customFields' and jsonb_typeof(v_item->'customFields') <> 'object') then
      raise exception 'Invalid Salvy request item' using errcode = '22023';
    end if;
    if jsonb_typeof(coalesce(v_item->'customFields', '{}'::jsonb)) <> 'object'
       or (select count(*) from jsonb_object_keys(coalesce(v_item->'customFields', '{}'::jsonb))) > 50 then
      raise exception 'Invalid Salvy custom fields' using errcode = '22023';
    end if;
    for v_field in select key, value from jsonb_each(coalesce(v_item->'customFields', '{}'::jsonb)) loop
      if v_field.key ~* '(token|secret|password|authorization|sms|code|otp|credential)'
         or lower(v_field.key) = 'evaprovisioningrequestid'
         or jsonb_typeof(v_field.value) not in ('string', 'number', 'boolean')
         or (jsonb_typeof(v_field.value) = 'string' and length(v_field.value #>> '{}') > 256) then
        raise exception 'Invalid Salvy custom fields' using errcode = '22023';
      end if;
    end loop;
    insert into private.eva_salvy_provisioning_requests(
      batch_id, ordinal, area_code, name, cost_center, employee_id, custom_fields
    ) values (
      v_batch.id, v_ordinal, v_area_code,
      nullif(left(btrim(v_item->>'name'), 120), ''),
      nullif(left(btrim(v_item->>'costCenter'), 120), ''),
      nullif(left(btrim(v_item->>'employeeId'), 120), ''),
      coalesce(v_item->'customFields', '{}'::jsonb)
    );
  end loop;

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, p_product_id, 'salvy_provisioning_batch', v_batch.id,
    'SALVY_VIRTUAL_PHONE_PROVISIONING_REQUESTED', 'SALVY_VIRTUAL_PHONE_PROVISIONING',
    jsonb_build_object('commandId', v_command.id, 'requestCount', v_batch.requested_count,
      'status', 'pending_approval', 'externalEffects', false), v_user
  );

  return jsonb_build_object('batchId', v_batch.id, 'commandId', v_command.id,
    'requestIds', (select coalesce(jsonb_agg(id order by ordinal), '[]'::jsonb)
      from private.eva_salvy_provisioning_requests where batch_id = v_batch.id),
    'status', v_batch.status, 'requestCount', v_batch.requested_count,
    'replayed', false, 'externalEffects', false);
end;
$$;

create or replace function public.eva_salvy_provision_batch_approve(
  p_batch_id uuid,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_batch private.eva_salvy_provisioning_batches;
begin
  if v_user is null or not coalesce(private.eva_is_c_level_owner(v_user), false) then
    raise exception 'Salvy provisioning requires C-Level owner' using errcode = '42501';
  end if;
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Approval reason required' using errcode = '22023';
  end if;
  select * into v_batch from private.eva_salvy_provisioning_batches
   where id = p_batch_id for update;
  if not found then raise exception 'Salvy provisioning batch not found' using errcode = 'P0002'; end if;
  if not private.eva_has_capability(v_batch.empresa_id, 'integrations.salvy.manage', v_user) then
    raise exception 'Salvy provisioning approval capability denied' using errcode = '42501';
  end if;
  if v_batch.requested_by = v_user then
    raise exception 'Independent C-Level approval required' using errcode = '42501';
  end if;
  if v_batch.approved_by = v_user and v_batch.approved_at is not null
     and v_batch.status <> 'rejected' then
    return jsonb_build_object('batchId', v_batch.id,
      'requestIds', (select coalesce(jsonb_agg(id order by ordinal), '[]'::jsonb)
        from private.eva_salvy_provisioning_requests where batch_id = v_batch.id),
      'status', v_batch.status, 'replayed', true);
  end if;
  if v_batch.status <> 'pending_approval' then
    raise exception 'Salvy provisioning batch is not approvable' using errcode = '23514';
  end if;
  update private.eva_salvy_provisioning_batches
     set status = 'approved', approved_by = v_user, approved_at = now(), updated_at = now()
   where id = v_batch.id returning * into v_batch;
  update private.eva_salvy_provisioning_requests
     set status = 'approved', updated_at = now()
   where batch_id = v_batch.id and status = 'pending_approval';
  update public.eva_commands
     set approved_by = v_user, approved_at = now(), updated_at = now(),
         result = jsonb_build_object('status', 'approved', 'externalEffects', false)
   where id = v_batch.command_id and status = 'PENDING_APPROVAL';
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_batch.empresa_id, v_batch.product_id, 'salvy_provisioning_batch', v_batch.id,
    'SALVY_VIRTUAL_PHONE_PROVISIONING_APPROVED', 'SALVY_VIRTUAL_PHONE_PROVISIONING',
    jsonb_build_object('commandId', v_batch.command_id, 'requestCount', v_batch.requested_count,
      'approvalReason', left(btrim(p_reason), 500), 'externalEffects', false), v_user
  );
  update public.eva_commands set status = 'EXECUTING', updated_at = now()
   where id = v_batch.command_id and status = 'PENDING_APPROVAL';
  return jsonb_build_object('batchId', v_batch.id,
    'requestIds', (select coalesce(jsonb_agg(id order by ordinal), '[]'::jsonb)
      from private.eva_salvy_provisioning_requests where batch_id = v_batch.id),
    'status', v_batch.status, 'requestCount', v_batch.requested_count, 'replayed', false);
end;
$$;

-- A service-role Edge worker claims each provider POST once. The claim and
-- effect lock persist before network I/O; any interrupted/ambiguous request
-- must be reconciled and cannot be automatically retried.
create or replace function public.eva_salvy_provision_claim(
  p_request_id uuid,
  p_attempt_key uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_request private.eva_salvy_provisioning_requests;
  v_batch private.eva_salvy_provisioning_batches;
  v_lock jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_attempt_key is null then
    raise exception 'Service role and attempt key required' using errcode = '42501';
  end if;
  select * into v_request from private.eva_salvy_provisioning_requests
   where id = p_request_id for update;
  if not found then raise exception 'Salvy provisioning request not found' using errcode = 'P0002'; end if;
  select * into v_batch from private.eva_salvy_provisioning_batches where id = v_request.batch_id for update;
  if v_batch.status not in ('approved', 'dispatching') or v_request.status <> 'approved' or v_request.attempt_count <> 0 then
    raise exception 'Salvy provisioning request is not dispatchable' using errcode = '23514';
  end if;
  if not coalesce(public.eva_external_effect_allowed('salvy', v_batch.empresa_id), false) then
    raise exception 'Salvy external effect disabled' using errcode = '42501';
  end if;
  select public.eva_external_effect_begin('salvy.virtual_phone_account.create', v_request.id,
    v_batch.empresa_id, p_attempt_key) into v_lock;
  if coalesce((v_lock->>'allowed')::boolean, false) is not true then
    raise exception 'Salvy provider request already claimed or uncertain' using errcode = '23505';
  end if;
  update private.eva_salvy_provisioning_requests
     set status = 'dispatching', attempt_count = 1, attempt_key = p_attempt_key, updated_at = now()
   where id = v_request.id returning * into v_request;
  update private.eva_salvy_provisioning_batches set status = 'dispatching', updated_at = now()
   where id = v_batch.id;
  update public.eva_commands set status = 'EXECUTING', updated_at = now()
   where id = v_batch.command_id and status in ('PENDING_APPROVAL', 'FAILED');
  return jsonb_build_object(
    'requestId', v_request.id, 'batchId', v_batch.id,
    'areaCode', v_request.area_code, 'name', v_request.name,
    'costCenter', v_request.cost_center, 'employeeId', v_request.employee_id,
    'customFields', v_request.custom_fields,
    'reconciliationMarker', v_request.reconciliation_marker,
    'attemptKey', v_request.attempt_key
  );
end;
$$;

create or replace function public.eva_salvy_provision_finish(
  p_request_id uuid,
  p_attempt_key uuid,
  p_status text,
  p_provider_resource_id text default null,
  p_safe_error_code text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_request private.eva_salvy_provisioning_requests;
  v_batch private.eva_salvy_provisioning_batches;
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_status is null or p_status not in ('created', 'failed', 'unknown') then
    raise exception 'Invalid Salvy provisioning result' using errcode = '42501';
  end if;
  update private.eva_salvy_provisioning_requests
     set status = p_status,
         provider_resource_id = nullif(left(btrim(coalesce(p_provider_resource_id, '')), 200), ''),
         safe_error_code = nullif(left(btrim(coalesce(p_safe_error_code, '')), 100), ''),
         updated_at = now()
   where id = p_request_id and status = 'dispatching' and attempt_key = p_attempt_key
   returning * into v_request;
  if not found then raise exception 'Salvy provisioning claim mismatch' using errcode = '23514'; end if;
  select * into v_batch from private.eva_salvy_provisioning_batches where id = v_request.batch_id for update;
  perform public.eva_external_effect_finish(
    'salvy.virtual_phone_account.create', v_request.id, p_attempt_key,
    case when p_status = 'created' then 'confirmed' when p_status = 'failed' then 'rejected' else 'unknown' end,
    v_request.provider_resource_id, v_request.safe_error_code
  );
  if exists (select 1 from private.eva_salvy_provisioning_requests where batch_id = v_batch.id and status in ('unknown', 'dispatching')) then
    update private.eva_salvy_provisioning_batches set status = 'unknown', updated_at = now() where id = v_batch.id returning * into v_batch;
  elsif exists (select 1 from private.eva_salvy_provisioning_requests where batch_id = v_batch.id and status = 'approved') then
    update private.eva_salvy_provisioning_batches set status = 'approved', updated_at = now() where id = v_batch.id returning * into v_batch;
  elsif not exists (select 1 from private.eva_salvy_provisioning_requests where batch_id = v_batch.id and status in ('approved', 'dispatching')) then
    update private.eva_salvy_provisioning_batches set status = 'completed', updated_at = now() where id = v_batch.id returning * into v_batch;
  end if;
  update public.eva_commands
     set status = case
           when v_batch.status in ('unknown', 'reconciliation_required') then 'FAILED'
           when v_batch.status <> 'completed' then 'EXECUTING'
           when exists (select 1 from private.eva_salvy_provisioning_requests
             where batch_id = v_batch.id and status in ('failed', 'reconciled_absent')) then 'FAILED'
           else 'EXECUTED' end,
         result = jsonb_build_object('status', v_batch.status, 'requestId', v_request.id,
           'providerResourceId', v_request.provider_resource_id, 'externalEffects', p_status = 'created'),
         updated_at = now()
   where id = v_batch.command_id;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_batch.empresa_id, v_batch.product_id, 'salvy_provisioning_request', v_request.id,
    'SALVY_VIRTUAL_PHONE_PROVISIONING_' || upper(p_status), 'SALVY_VIRTUAL_PHONE_PROVISIONING',
    jsonb_build_object('batchId', v_batch.id, 'providerResourceId', v_request.provider_resource_id,
      'safeErrorCode', v_request.safe_error_code, 'externalEffects', p_status = 'created'), v_batch.approved_by
  );
  return jsonb_build_object('requestId', v_request.id, 'status', v_request.status,
    'batchId', v_batch.id, 'batchStatus', (select status from private.eva_salvy_provisioning_batches where id = v_batch.id));
end;
$$;

create or replace function public.eva_salvy_provision_reconciled(
  p_request_id uuid,
  p_status text,
  p_provider_resource_id text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_request private.eva_salvy_provisioning_requests;
  v_batch private.eva_salvy_provisioning_batches;
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_status is null or p_status not in ('reconciled_created', 'reconciled_absent') then
    raise exception 'Invalid Salvy reconciliation result' using errcode = '42501';
  end if;
  select * into v_request from private.eva_salvy_provisioning_requests
   where id = p_request_id for update;
  if not found or v_request.status not in ('unknown', 'dispatching') then
    raise exception 'Salvy request is not awaiting reconciliation' using errcode = '23514';
  end if;
  if v_request.status = 'dispatching' and v_request.updated_at > now() - interval '2 minutes' then
    raise exception 'Salvy dispatch is still inside its reconciliation safety window' using errcode = '23514';
  end if;
  update private.eva_salvy_provisioning_requests
     set status = p_status,
         provider_resource_id = coalesce(nullif(left(btrim(coalesce(p_provider_resource_id, '')), 200), ''), provider_resource_id),
         reconciliation_checked_at = now(), updated_at = now()
   where id = p_request_id and status in ('unknown', 'dispatching')
   returning * into v_request;
  if not found then raise exception 'Salvy request is not awaiting reconciliation' using errcode = '23514'; end if;
  select * into v_batch from private.eva_salvy_provisioning_batches where id = v_request.batch_id for update;
  if exists (select 1 from private.eva_salvy_provisioning_requests where batch_id = v_batch.id and status in ('unknown', 'dispatching')) then
    update private.eva_salvy_provisioning_batches set status = 'unknown', updated_at = now() where id = v_batch.id returning * into v_batch;
  elsif exists (select 1 from private.eva_salvy_provisioning_requests where batch_id = v_batch.id and status = 'approved') then
    update private.eva_salvy_provisioning_batches set status = 'approved', updated_at = now() where id = v_batch.id returning * into v_batch;
  elsif exists (select 1 from private.eva_salvy_provisioning_requests where batch_id = v_batch.id and status in ('failed', 'reconciled_absent')) then
    update private.eva_salvy_provisioning_batches set status = 'reconciliation_required', updated_at = now() where id = v_batch.id returning * into v_batch;
  else
    update private.eva_salvy_provisioning_batches set status = 'completed', updated_at = now() where id = v_batch.id returning * into v_batch;
  end if;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_batch.empresa_id, v_batch.product_id, 'salvy_provisioning_request', v_request.id,
    'SALVY_VIRTUAL_PHONE_PROVISIONING_RECONCILED', 'SALVY_VIRTUAL_PHONE_PROVISIONING',
    jsonb_build_object('batchId', v_batch.id, 'status', p_status,
      'providerResourceId', v_request.provider_resource_id, 'retryAllowed', false), v_batch.approved_by
  );
  update public.eva_commands
     set status = case when v_batch.status = 'completed' then 'EXECUTED'
       when v_batch.status = 'approved' then 'EXECUTING' else 'FAILED' end,
         result = jsonb_build_object('status', v_batch.status, 'requestId', v_request.id,
           'providerResourceId', v_request.provider_resource_id, 'retryAllowed', false),
         updated_at = now()
   where id = v_batch.command_id;
  return jsonb_build_object('requestId', v_request.id, 'status', v_request.status,
    'batchId', v_batch.id, 'retryAllowed', false);
end;
$$;

revoke all on function public.eva_salvy_provision_batch(uuid, uuid, text, text, jsonb) from public, anon, service_role;
revoke all on function public.eva_salvy_provision_batch_approve(uuid, text) from public, anon, service_role;
revoke all on function public.eva_salvy_provision_claim(uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_salvy_provision_finish(uuid, uuid, text, text, text) from public, anon, authenticated;
revoke all on function public.eva_salvy_provision_reconciled(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_salvy_provision_batch(uuid, uuid, text, text, jsonb) to authenticated;
grant execute on function public.eva_salvy_provision_batch_approve(uuid, text) to authenticated;
grant execute on function public.eva_salvy_provision_claim(uuid, uuid) to service_role;
grant execute on function public.eva_salvy_provision_finish(uuid, uuid, text, text, text) to service_role;
grant execute on function public.eva_salvy_provision_reconciled(uuid, text, text) to service_role;

comment on table private.eva_salvy_provisioning_batches is
  'C-Level-approved Salvy v2 provisioning batches; at most 20 requested numbers per batch.';
comment on table private.eva_salvy_provisioning_requests is
  'Private Salvy v2 request state. Provider calls are one-shot; unknown outcomes require list reconciliation before any manually approved new command.';

commit;
