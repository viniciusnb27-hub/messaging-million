-- Salvy Edge Functions stop reading the private schema through PostgREST.
--
-- Production PostgREST exposes only public and graphql_public, so every
-- supabase-js `.schema("private")` call answered 406 PGRST106 and the Salvy
-- inventory sync, webhook, provisioning reconciliation and reconnect never
-- reached their tables. The private schema stays unexposed: each business
-- operation gets one public RPC, SECURITY DEFINER with an empty search_path and
-- fully qualified names, executable only by service_role (the Edge Functions).
-- Semantics are the ones the Edge code had: same columns, natural-key
-- idempotency, upserts, counters and error codes. No provider effect, flag,
-- secret or existing table changes.

begin;

-- salvy-inventory-sync: open a run, idempotent by (source, snapshot_sha256).
create or replace function public.eva_salvy_inventory_sync_begin(
  p_snapshot_sha256 text,
  p_triggered_by text default 'scheduler'
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_run_id uuid;
  v_run private.eva_salvy_inventory_sync_runs;
begin
  if p_snapshot_sha256 is null or p_snapshot_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'salvy_inventory_snapshot_invalid' using errcode = '22023';
  end if;

  insert into private.eva_salvy_inventory_sync_runs (snapshot_sha256, triggered_by, status)
  values (
    p_snapshot_sha256,
    case when p_triggered_by = 'operator' then 'operator' else 'scheduler' end,
    'running'
  )
  on conflict (source, snapshot_sha256) do nothing
  returning id into v_run_id;

  if v_run_id is not null then
    return jsonb_build_object('runId', v_run_id, 'duplicateSnapshot', false);
  end if;

  select * into v_run
  from private.eva_salvy_inventory_sync_runs
  where source = 'salvy_api_v2' and snapshot_sha256 = p_snapshot_sha256;
  if not found then
    raise exception 'salvy_inventory_run_not_found' using errcode = 'P0002';
  end if;

  return jsonb_build_object(
    'runId', v_run.id,
    'duplicateSnapshot', true,
    'status', v_run.status,
    'received', v_run.received_count,
    'created', v_run.created_count,
    'updated', v_run.updated_count,
    'conflicts', v_run.conflict_count,
    'notSeen', v_run.not_seen_count
  );
end;
$$;

-- salvy-inventory-sync: upsert the normalized accounts in provider order, mark
-- the rows a complete snapshot did not see and close the run with its counters.
-- p_accounts is the NormalizedSalvyAccount[] produced by normalizeSalvyAccounts.
create or replace function public.eva_salvy_inventory_sync_finish(
  p_run_id uuid,
  p_accounts jsonb,
  p_duplicate_ids text[],
  p_invalid_count integer
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account jsonb;
  v_resource_id text;
  v_lifecycle text;
  v_quarantined boolean;
  v_previous record;
  v_found boolean;
  v_received integer;
  v_created integer := 0;
  v_updated integer := 0;
  v_conflicts integer := coalesce(cardinality(p_duplicate_ids), 0);
  v_invalid integer := coalesce(p_invalid_count, 0);
  v_complete boolean;
  v_not_seen integer := 0;
  v_status text;
begin
  if p_accounts is null or jsonb_typeof(p_accounts) <> 'array' or v_invalid < 0 then
    raise exception 'salvy_inventory_payload_invalid' using errcode = '22023';
  end if;
  perform 1
  from private.eva_salvy_inventory_sync_runs
  where id = p_run_id and status = 'running'
  for update;
  if not found then
    raise exception 'salvy_inventory_run_not_running' using errcode = 'P0002';
  end if;

  v_received := jsonb_array_length(p_accounts);
  v_complete := v_invalid = 0 and v_conflicts = 0;

  for v_account in
    select value from jsonb_array_elements(p_accounts) with ordinality order by ordinality
  loop
    v_resource_id := v_account->>'providerResourceId';
    v_lifecycle := v_account->>'lifecycleStatus';
    v_quarantined := v_resource_id = any(coalesce(p_duplicate_ids, '{}'::text[]));

    select item.provider_status, item.e164, item.lifecycle_status
    into v_previous
    from private.eva_salvy_inventory_items item
    where item.provider_account_ref = 'salvy-primary'
      and item.provider_resource_id = v_resource_id;
    v_found := found;

    insert into private.eva_salvy_inventory_items (
      provider_account_ref, provider_resource_id, e164, provider_status, lifecycle_status,
      name, cost_center, employee_id, custom_fields, last_seen_at, last_sync_run_id,
      missing_full_sync_count, quarantine_reason, updated_at
    ) values (
      'salvy-primary',
      v_resource_id,
      v_account->>'e164',
      v_account->>'providerStatus',
      case when v_quarantined then 'quarantined' else v_lifecycle end,
      v_account->>'name',
      v_account->>'costCenter',
      v_account->>'employeeId',
      case
        when jsonb_typeof(v_account->'customFields') = 'object' then v_account->'customFields'
        else '{}'::jsonb
      end,
      pg_catalog.now(),
      p_run_id,
      0,
      case when v_quarantined then 'duplicate_provider_resource_id' end,
      pg_catalog.now()
    )
    on conflict (provider_account_ref, provider_resource_id) do update set
      e164 = excluded.e164,
      provider_status = excluded.provider_status,
      lifecycle_status = excluded.lifecycle_status,
      name = excluded.name,
      cost_center = excluded.cost_center,
      employee_id = excluded.employee_id,
      custom_fields = excluded.custom_fields,
      last_seen_at = excluded.last_seen_at,
      last_sync_run_id = excluded.last_sync_run_id,
      missing_full_sync_count = excluded.missing_full_sync_count,
      quarantine_reason = excluded.quarantine_reason,
      updated_at = excluded.updated_at;

    -- Same comparison as the Edge code: the provider lifecycle, before quarantine.
    if not v_found then
      v_created := v_created + 1;
    elsif v_previous.provider_status is distinct from v_account->>'providerStatus'
      or v_previous.e164 is distinct from v_account->>'e164'
      or v_previous.lifecycle_status is distinct from v_lifecycle then
      v_updated := v_updated + 1;
    end if;
  end loop;

  if v_complete then
    update private.eva_salvy_inventory_items
    set lifecycle_status = 'not_seen',
        missing_full_sync_count = 1,
        updated_at = pg_catalog.now()
    where last_sync_run_id <> p_run_id
      and not (lifecycle_status = 'cancelled');
    get diagnostics v_not_seen = row_count;
  end if;

  v_status := case when v_complete then 'completed' else 'partial' end;
  update private.eva_salvy_inventory_sync_runs
  set status = v_status,
      received_count = v_received,
      created_count = v_created,
      updated_count = v_updated,
      unchanged_count = greatest(0, v_received - v_created - v_updated - v_conflicts),
      conflict_count = v_conflicts,
      not_seen_count = v_not_seen,
      finished_at = pg_catalog.now(),
      safe_error_code = case
        when v_invalid > 0 then 'invalid_provider_records'
        when v_conflicts > 0 then 'duplicate_provider_resource_id'
      end
  where id = p_run_id;

  return jsonb_build_object(
    'runId', p_run_id,
    'status', v_status,
    'received', v_received,
    'created', v_created,
    'updated', v_updated,
    'conflicts', v_conflicts,
    'notSeen', v_not_seen
  );
end;
$$;

-- salvy-webhook: record one sms.received delivery (idempotent by provider
-- event id) and move the newest open, unexpired activation to sms_received.
-- Outcomes: duplicate | unknown_inventory_item |
-- activation_session_not_found_or_expired | sms_received.
create or replace function public.eva_salvy_webhook_record_sms(
  p_provider_event_id text,
  p_event_type text,
  p_provider_resource_id text,
  p_verification_code_present boolean,
  p_payload_redacted jsonb,
  p_body_sha256 text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inventory_id uuid;
  v_inbox_id uuid;
  v_session_id uuid;
  v_code_present boolean := coalesce(p_verification_code_present, false);
begin
  if nullif(btrim(coalesce(p_provider_event_id, '')), '') is null then
    raise exception 'salvy_webhook_event_id_required' using errcode = '22023';
  end if;

  select item.id into v_inventory_id
  from private.eva_salvy_inventory_items item
  where item.provider_account_ref = 'salvy-primary'
    and item.provider_resource_id = p_provider_resource_id;

  insert into private.eva_salvy_webhook_inbox (
    provider_event_id, event_type, provider_resource_id, inventory_item_id, status,
    verification_code_present, payload_redacted, body_sha256, safe_error_code
  ) values (
    p_provider_event_id,
    p_event_type,
    p_provider_resource_id,
    v_inventory_id,
    case when v_inventory_id is null then 'ignored' else 'received' end,
    v_code_present,
    case
      when jsonb_typeof(p_payload_redacted) = 'object' then p_payload_redacted
      else '{}'::jsonb
    end,
    p_body_sha256,
    case when v_inventory_id is null then 'unknown_inventory_item' end
  )
  on conflict (provider_event_id) do nothing
  returning id into v_inbox_id;

  if v_inbox_id is null then
    return jsonb_build_object('outcome', 'duplicate');
  end if;
  if v_inventory_id is null then
    return jsonb_build_object('outcome', 'unknown_inventory_item');
  end if;

  select session.id into v_session_id
  from private.eva_salvy_activation_sessions session
  where session.inventory_item_id = v_inventory_id
    and session.status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator')
    and session.expires_at > pg_catalog.now()
  order by session.created_at desc
  limit 1
  for update;

  if v_session_id is null then
    update private.eva_salvy_webhook_inbox
    set status = 'ignored',
        safe_error_code = 'activation_session_not_found_or_expired',
        processed_at = pg_catalog.now()
    where id = v_inbox_id;
    return jsonb_build_object('outcome', 'activation_session_not_found_or_expired');
  end if;

  update private.eva_salvy_activation_sessions
  set status = 'sms_received',
      sms_provider_event_id = p_provider_event_id,
      verification_code_present = v_code_present,
      last_error_code = case when v_code_present then null else 'sms_without_whatsapp_code' end,
      updated_at = pg_catalog.now()
  where id = v_session_id;

  update private.eva_salvy_webhook_inbox
  set status = 'processed',
      processed_at = pg_catalog.now()
  where id = v_inbox_id;

  return jsonb_build_object('outcome', 'sms_received');
end;
$$;

-- salvy-provisioning (reconcile): the request state the reconciliation needs.
-- Returns null when the request does not exist.
create or replace function public.eva_salvy_provision_request_state(
  p_request_id uuid
) returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', request.id,
    'status', request.status,
    'reconciliation_marker', request.reconciliation_marker
  )
  from private.eva_salvy_provisioning_requests request
  where request.id = p_request_id;
$$;

-- salvy-reconnect: active allocations with a device, their inventory state and
-- the Salvy tenant control (provider client enabled and kill switch released).
create or replace function public.eva_salvy_reconnect_candidates(
  p_limit integer default 50
) returns table (
  id uuid,
  empresa_id uuid,
  inventory_item_id uuid,
  device_id uuid,
  inventory_e164 text,
  inventory_lifecycle_status text,
  salvy_tenant_enabled boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    allocation.id,
    allocation.empresa_id,
    allocation.inventory_item_id,
    allocation.device_id,
    item.e164,
    item.lifecycle_status,
    coalesce(control.provider_client_enabled = true and control.kill_switch_engaged = false, false)
  from private.eva_salvy_number_allocations allocation
  left join private.eva_salvy_inventory_items item on item.id = allocation.inventory_item_id
  left join private.eva_salvy_tenant_controls control on control.empresa_id = allocation.empresa_id
  where allocation.allocation_status = 'active'
    and allocation.device_id is not null
  order by allocation.updated_at, allocation.id
  limit least(greatest(coalesce(p_limit, 50), 1), 50);
$$;

-- salvy-reconnect: take the per-device lease. False when a running attempt
-- already holds it (partial unique index on device_id where status = running).
create or replace function public.eva_salvy_reconnect_lease(
  p_allocation_id uuid,
  p_device_id uuid
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_attempt_id uuid;
begin
  insert into private.eva_salvy_reconnect_attempts (allocation_id, device_id, status)
  values (p_allocation_id, p_device_id, 'running')
  on conflict do nothing
  returning id into v_attempt_id;
  return v_attempt_id is not null;
end;
$$;

-- salvy-reconnect: close the running attempt with its result.
create or replace function public.eva_salvy_reconnect_finish(
  p_allocation_id uuid,
  p_device_id uuid,
  p_result text
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if p_result is null or p_result not in ('succeeded', 'requires_operator') then
    raise exception 'salvy_reconnect_result_invalid' using errcode = '22023';
  end if;

  update private.eva_salvy_reconnect_attempts
  set status = p_result,
      lease_until = pg_catalog.now(),
      next_attempt_at = case
        when p_result = 'succeeded' then null
        else pg_catalog.now() + interval '5 minutes'
      end,
      safe_error_code = case
        when p_result = 'requires_operator' then 'provider_pairing_or_reconnect_confirmation_required'
      end,
      updated_at = pg_catalog.now()
  where allocation_id = p_allocation_id
    and device_id = p_device_id
    and status = 'running';
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke all on function public.eva_salvy_inventory_sync_begin(text, text) from public, anon, authenticated;
revoke all on function public.eva_salvy_inventory_sync_finish(uuid, jsonb, text[], integer) from public, anon, authenticated;
revoke all on function public.eva_salvy_webhook_record_sms(text, text, text, boolean, jsonb, text) from public, anon, authenticated;
revoke all on function public.eva_salvy_provision_request_state(uuid) from public, anon, authenticated;
revoke all on function public.eva_salvy_reconnect_candidates(integer) from public, anon, authenticated;
revoke all on function public.eva_salvy_reconnect_lease(uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_salvy_reconnect_finish(uuid, uuid, text) from public, anon, authenticated;

grant execute on function public.eva_salvy_inventory_sync_begin(text, text) to service_role;
grant execute on function public.eva_salvy_inventory_sync_finish(uuid, jsonb, text[], integer) to service_role;
grant execute on function public.eva_salvy_webhook_record_sms(text, text, text, boolean, jsonb, text) to service_role;
grant execute on function public.eva_salvy_provision_request_state(uuid) to service_role;
grant execute on function public.eva_salvy_reconnect_candidates(integer) to service_role;
grant execute on function public.eva_salvy_reconnect_lease(uuid, uuid) to service_role;
grant execute on function public.eva_salvy_reconnect_finish(uuid, uuid, text) to service_role;

commit;
