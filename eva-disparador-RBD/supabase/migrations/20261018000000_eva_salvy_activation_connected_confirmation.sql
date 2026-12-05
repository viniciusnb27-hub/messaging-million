-- Salvy -> UAZAPI activation: provider-evidence confirmation and dispatch readiness.
--
-- UAZAPI (2.6.7) has no endpoint that accepts the WhatsApp SMS verification
-- code: /instance/connect only links an already registered WhatsApp account by
-- QR code or pair code. The SMS code a Salvy number receives is typed into the
-- WhatsApp app by an operator, and Eva never stores it.
--
-- The provider confirmation Eva can obtain is UAZAPI reporting the instance as
-- connected with an owner phone equal to the allocated Salvy number. This
-- migration records that evidence as the activation's completion, exposes one
-- server-side readiness check for every send path, lets a stale open activation
-- expire so the number can be retried, and repairs eva_salvy_allocate_number,
-- whose ledger insert listed eight columns and seven values.
--
-- It enables no external effect, sends nothing and changes no policy.

begin;

create or replace function private.eva_salvy_canonical_phone(p_value text)
returns text
language sql
immutable
set search_path = pg_catalog
as $$
  -- Brazilian WhatsApp JIDs often omit the mobile ninth digit; restore it the
  -- same way supabase/functions/_shared/phone.ts canonicalPhone() does.
  select case
    when digits ~ '^55[0-9]{10}$' then substr(digits, 1, 4) || '9' || substr(digits, 5)
    else digits
  end
  from (
    select regexp_replace(regexp_replace(coalesce(p_value, ''), '@.*$', ''), '[^0-9]', '', 'g') as digits
  ) normalized
$$;

create or replace function private.eva_salvy_phones_match(p_left text, p_right text)
returns boolean
language sql
immutable
set search_path = pg_catalog, private
as $$
  select length(private.eva_salvy_canonical_phone(p_left)) >= 10
     and private.eva_salvy_canonical_phone(p_left) = private.eva_salvy_canonical_phone(p_right)
$$;

revoke all on function private.eva_salvy_canonical_phone(text) from public, anon, authenticated;
revoke all on function private.eva_salvy_phones_match(text, text) from public, anon, authenticated;

-- An open activation older than its window no longer blocks a new attempt for
-- the same number (eva_salvy_one_open_activation_idx allows one open session).
create or replace function private.eva_salvy_expire_stale_open_activation()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  if new.status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator') then
    update private.eva_salvy_activation_sessions
       set status = 'expired',
           last_error_code = coalesce(last_error_code, 'activation_window_expired'),
           updated_at = now()
     where inventory_item_id = new.inventory_item_id
       and status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator')
       and expires_at <= now();
  end if;
  return new;
end;
$$;

revoke all on function private.eva_salvy_expire_stale_open_activation() from public, anon, authenticated;

drop trigger if exists eva_salvy_expire_stale_open_activation on private.eva_salvy_activation_sessions;
create trigger eva_salvy_expire_stale_open_activation
before insert on private.eva_salvy_activation_sessions
for each row execute function private.eva_salvy_expire_stale_open_activation();

-- Single readiness answer for blast-processor and messageDelivery. A device
-- with no Salvy link is ready; a Salvy-backed device is ready only with an
-- active allocation, a number the provider still vouches for, a completed
-- activation and no activation still open.
create or replace function public.eva_salvy_device_dispatch_readiness(p_device_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_allocation_count integer;
  v_allocation private.eva_salvy_number_allocations;
  v_lifecycle text;
  v_completed boolean;
  v_open boolean;
  v_legacy_id text;
  v_legacy_status text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;

  select count(*) into v_allocation_count
    from private.eva_salvy_number_allocations
   where device_id = p_device_id and allocation_status in ('reserved', 'active');

  if v_allocation_count > 0 then
    if v_allocation_count > 1 then
      return jsonb_build_object('ready', false, 'salvyLinked', true, 'code', 'salvy_activation_incomplete');
    end if;
    select * into v_allocation
      from private.eva_salvy_number_allocations
     where device_id = p_device_id and allocation_status in ('reserved', 'active');
    if v_allocation.allocation_status <> 'active' then
      return jsonb_build_object('ready', false, 'salvyLinked', true, 'code', 'salvy_activation_incomplete');
    end if;
    select lifecycle_status into v_lifecycle
      from private.eva_salvy_inventory_items where id = v_allocation.inventory_item_id;
    if v_lifecycle is null or v_lifecycle in ('quarantined', 'cancelled', 'not_seen', 'unknown') then
      return jsonb_build_object('ready', false, 'salvyLinked', true, 'code', 'salvy_number_not_active');
    end if;
    select coalesce(bool_or(status = 'completed'), false),
           coalesce(bool_or(status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator')), false)
      into v_completed, v_open
      from private.eva_salvy_activation_sessions
     where allocation_id = v_allocation.id and device_id = p_device_id;
    if not v_completed or v_open then
      return jsonb_build_object('ready', false, 'salvyLinked', true, 'code', 'salvy_activation_incomplete');
    end if;
    return jsonb_build_object('ready', true, 'salvyLinked', true);
  end if;

  -- Legacy dispatch path; these tables exist only in older production schemas.
  if to_regclass('public.salvy_numbers') is not null then
    execute 'select id::text, lifecycle_status::text from public.salvy_numbers
              where linked_device_id::text = $1::text limit 1'
      into v_legacy_id, v_legacy_status using p_device_id;
    if v_legacy_id is not null then
      if v_legacy_status is distinct from 'active' then
        return jsonb_build_object('ready', false, 'salvyLinked', true, 'code', 'salvy_number_not_active');
      end if;
      if to_regclass('public.channel_activation_sessions') is null then
        return jsonb_build_object('ready', false, 'salvyLinked', true, 'code', 'salvy_activation_incomplete');
      end if;
      execute 'select coalesce(bool_or(status = ''completed''), false),
                      coalesce(bool_or(status in (''pending'', ''pairing_required'', ''sms_requested'', ''sms_received'', ''requires_operator'')), false)
                 from public.channel_activation_sessions
                where salvy_number_id::text = $1
                  and (whatsapp_device_id is null or whatsapp_device_id::text = $2::text)'
        into v_completed, v_open using v_legacy_id, p_device_id;
      if not v_completed or v_open then
        return jsonb_build_object('ready', false, 'salvyLinked', true, 'code', 'salvy_activation_incomplete');
      end if;
      return jsonb_build_object('ready', true, 'salvyLinked', true);
    end if;
  end if;

  return jsonb_build_object('ready', true, 'salvyLinked', false);
end;
$$;

revoke all on function public.eva_salvy_device_dispatch_readiness(uuid) from public, anon, authenticated;
grant execute on function public.eva_salvy_device_dispatch_readiness(uuid) to service_role;

-- Called by device-connect and salvy-reconnect after UAZAPI reports the
-- instance connected. The connected owner phone must equal the allocated
-- Salvy number; a mismatch is recorded and never completes the activation.
create or replace function public.eva_salvy_activation_confirm_connected(
  p_device_id uuid,
  p_connected_phone text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_allocation private.eva_salvy_number_allocations;
  v_item private.eva_salvy_inventory_items;
  v_session private.eva_salvy_activation_sessions;
  v_provider text;
  v_created boolean := false;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;

  select * into v_allocation
    from private.eva_salvy_number_allocations
   where device_id = p_device_id and allocation_status in ('reserved', 'active')
   order by updated_at desc
   limit 1
   for update;
  if not found then
    return jsonb_build_object('salvyLinked', false, 'confirmed', false);
  end if;

  select * into v_item
    from private.eva_salvy_inventory_items
   where id = v_allocation.inventory_item_id
   for update;
  if v_item.lifecycle_status in ('quarantined', 'cancelled', 'not_seen', 'unknown') then
    return jsonb_build_object('salvyLinked', true, 'confirmed', false, 'reason', 'salvy_number_not_active');
  end if;

  if not private.eva_salvy_phones_match(v_item.e164, p_connected_phone) then
    update private.eva_salvy_activation_sessions
       set last_error_code = 'connected_phone_mismatch', updated_at = now()
     where allocation_id = v_allocation.id
       and status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator');
    insert into public.eva_event_ledger(
      empresa_id, product_id, aggregate_type, aggregate_id, event_type,
      reason_code, payload, actor_user_id
    ) values (
      v_allocation.empresa_id, v_allocation.product_id, 'salvy_number_allocation', v_allocation.id,
      'SALVY_WHATSAPP_ACTIVATION_PHONE_MISMATCH', 'SALVY_WHATSAPP_ACTIVATION',
      jsonb_build_object('deviceId', p_device_id, 'connectedPhonePresent', nullif(btrim(coalesce(p_connected_phone, '')), '') is not null,
        'externalEffects', false),
      null
    );
    return jsonb_build_object('salvyLinked', true, 'confirmed', false, 'reason', 'connected_phone_mismatch');
  end if;

  select * into v_session
    from private.eva_salvy_activation_sessions
   where allocation_id = v_allocation.id and device_id = p_device_id
     and status in ('pending', 'sms_requested', 'sms_received', 'pairing_required', 'requires_operator')
   order by created_at desc
   limit 1
   for update;

  if found then
    update private.eva_salvy_activation_sessions
       set status = 'completed', last_error_code = null, updated_at = now()
     where id = v_session.id
     returning * into v_session;
    update public.eva_commands
       set status = 'EXECUTED',
           result = jsonb_build_object('status', 'completed', 'evidence', 'PROVIDER_CONNECTED_PHONE_MATCH',
             'externalEffects', false),
           updated_at = now()
     where id = v_session.command_id and status in ('PENDING_APPROVAL', 'EXECUTING');
  else
    select * into v_session
      from private.eva_salvy_activation_sessions
     where allocation_id = v_allocation.id and device_id = p_device_id and status = 'completed'
     order by updated_at desc
     limit 1;
    if found and v_allocation.allocation_status = 'active' then
      return jsonb_build_object('salvyLinked', true, 'confirmed', true, 'replayed', true,
        'activationSessionId', v_session.id);
    end if;
    if not found then
      -- Allocated without an activation command (eva_salvy_allocate_number):
      -- the provider evidence itself is the activation receipt.
      select provider into v_provider from public.devices where id = p_device_id;
      if v_provider is null or v_provider not in ('uazapi', 'evolution') then
        return jsonb_build_object('salvyLinked', true, 'confirmed', false, 'reason', 'unsupported_provider');
      end if;
      insert into private.eva_salvy_activation_sessions(
        inventory_item_id, allocation_id, empresa_id, product_id, device_id,
        target_provider, status, expires_at
      ) values (
        v_allocation.inventory_item_id, v_allocation.id, v_allocation.empresa_id,
        v_allocation.product_id, p_device_id, v_provider, 'completed', now()
      ) returning * into v_session;
      v_created := true;
    end if;
  end if;

  update private.eva_salvy_number_allocations
     set allocation_status = 'active', updated_at = now()
   where id = v_allocation.id and allocation_status = 'reserved';
  update private.eva_salvy_inventory_items
     set lifecycle_status = 'allocated', updated_at = now()
   where id = v_item.id
     and lifecycle_status in ('discovered', 'available', 'reserved', 'activation_pending', 'active');

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_allocation.empresa_id, v_allocation.product_id, 'salvy_activation', v_session.id,
    'SALVY_WHATSAPP_ACTIVATION_CONFIRMED', 'SALVY_WHATSAPP_ACTIVATION',
    jsonb_build_object('allocationId', v_allocation.id, 'deviceId', p_device_id,
      'evidence', 'provider_connected_phone_match', 'sessionCreated', v_created,
      'externalEffects', false),
    null
  );

  return jsonb_build_object('salvyLinked', true, 'confirmed', true, 'replayed', false,
    'activationSessionId', v_session.id);
end;
$$;

revoke all on function public.eva_salvy_activation_confirm_connected(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_salvy_activation_confirm_connected(uuid, text) to service_role;

-- Same contract as 20260901223000; only the ledger insert changes, which listed
-- reason_code without a value and so failed every allocation.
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
    'SALVY_NUMBER_ALLOCATED', 'SALVY_NUMBER_ALLOCATION',
    jsonb_build_object('inventoryItemId', p_inventory_item_id, 'deviceId', p_device_id),
    v_user
  );

  return jsonb_build_object('allocationId', v_allocation.id, 'status', v_allocation.allocation_status, 'idempotent', false);
end;
$$;

revoke all on function public.eva_salvy_allocate_number(uuid, uuid, uuid, uuid, text, text) from public, anon, service_role;
grant execute on function public.eva_salvy_allocate_number(uuid, uuid, uuid, uuid, text, text) to authenticated;

comment on function public.eva_salvy_activation_confirm_connected(uuid, text)
  is 'Completes a Salvy WhatsApp activation only on provider evidence: UAZAPI connected with an owner phone equal to the allocated Salvy number. Never handles the SMS code.';
comment on function public.eva_salvy_device_dispatch_readiness(uuid)
  is 'Fail-closed send readiness for Salvy-backed devices; devices without a Salvy link are ready.';

commit;
