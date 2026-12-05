-- Governed Salvy -> WhatsApp activation intent bridge.
--
-- This is deliberately a control-plane command only: it creates no provider
-- instance, QR/pair code, webhook configuration, SMS/OTP handling or outbound
-- network request.  A provider confirmation adapter and separate external GO
-- remain prerequisites for any real pairing.

begin;

alter table private.eva_salvy_activation_sessions
  add column if not exists command_id uuid references public.eva_commands(id) on delete restrict;

create unique index if not exists eva_salvy_activation_session_command_idx
  on private.eva_salvy_activation_sessions(command_id)
  where command_id is not null;

-- The historic dispatch path is retained.  This private bridge records only
-- identifiers and reconciliation state; it never manufactures a legacy row or
-- treats a central allocation as dispatch-ready.
create table if not exists private.eva_salvy_legacy_bridges (
  id uuid primary key default gen_random_uuid(),
  allocation_id uuid not null unique references private.eva_salvy_number_allocations(id) on delete restrict,
  activation_session_id uuid unique references private.eva_salvy_activation_sessions(id) on delete restrict,
  legacy_salvy_number_id text,
  legacy_channel_activation_session_id text,
  bridge_status text not null default 'pending_legacy_reconciliation'
    check (bridge_status in ('pending_legacy_reconciliation', 'linked', 'not_applicable', 'conflict')),
  reconciliation_reason text not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists eva_salvy_legacy_bridges_status_idx
  on private.eva_salvy_legacy_bridges(bridge_status, updated_at desc);

revoke all on private.eva_salvy_legacy_bridges from public, anon, authenticated;
grant all on private.eva_salvy_legacy_bridges to service_role;

-- Keep the command in the critical/external-effect class.  The specialized
-- RPC below records a fail-closed receipt rather than bypassing Command Bus.
insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'salvy.whatsapp.activation.start', 'INTEGRATIONS', 'salvy_activation',
  'COMPLETE_ACTION', 'integrations.salvy.manage', 'CRITICAL', true, true
)
on conflict (command_type) do update set
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = excluded.external_effect,
  active = true;

create or replace function public.eva_salvy_activation_start(
  p_inventory_item_id uuid,
  p_empresa_id uuid,
  p_product_id uuid,
  p_device_id uuid,
  p_target_provider text,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_role text := coalesce(auth.role(), '');
  v_effect_allowed boolean := false;
  v_existing_command public.eva_commands;
  v_command public.eva_commands;
  v_item private.eva_salvy_inventory_items;
  v_allocation private.eva_salvy_number_allocations;
  v_session private.eva_salvy_activation_sessions;
  v_device_provider text;
  v_legacy_number_id text;
begin
  if nullif(btrim(coalesce(p_idempotency_key, '')), '') is null
     or nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Idempotency key and reason are required' using errcode = '22023';
  end if;
  if p_target_provider not in ('uazapi', 'evolution') then
    raise exception 'Supported target provider required' using errcode = '22023';
  end if;
  if v_role <> 'service_role' and (v_user is null or not private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user)) then
    raise exception 'Salvy activation access denied' using errcode = '42501';
  end if;

  select * into v_existing_command
    from public.eva_commands
   where empresa_id = p_empresa_id
     and command_type = 'salvy.whatsapp.activation.start'
     and idempotency_key = btrim(p_idempotency_key);
  if found then
    select * into v_session
      from private.eva_salvy_activation_sessions
     where command_id = v_existing_command.id;
    return jsonb_build_object(
      'commandId', v_existing_command.id,
      'activationSessionId', v_session.id,
      'status', v_existing_command.status,
      'replayed', true,
      'externalEffects', false
    );
  end if;

  -- This database guard is authoritative.  It is intentionally checked before
  -- every session/allocation mutation and before any provider-facing adapter
  -- could ever be added to the Edge Function.
  select coalesce(public.eva_external_effect_allowed('salvy', p_empresa_id), false)
    into v_effect_allowed;

  insert into public.eva_commands(
    empresa_id, product_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class,
    external_effect, dry_run, reason_code, actor_user_id, result
  ) values (
    p_empresa_id, p_product_id, 'salvy.whatsapp.activation.start', 'salvy_activation',
    p_inventory_item_id, btrim(p_idempotency_key),
    jsonb_build_object(
      'inventoryItemId', p_inventory_item_id,
      'deviceId', p_device_id,
      'targetProvider', p_target_provider,
      'reason', left(btrim(p_reason), 500)
    ),
    case when v_effect_allowed then 'PENDING_APPROVAL' else 'BLOCKED' end,
    'integrations.salvy.manage', 'CRITICAL', true, false,
    'SALVY_WHATSAPP_ACTIVATION', v_user,
    case when v_effect_allowed
      then jsonb_build_object('blocked', true, 'reason', 'PROVIDER_CONFIRMATION_ADAPTER_REQUIRED', 'externalEffects', false)
      else jsonb_build_object('blocked', true, 'reason', 'EXTERNAL_EFFECT_DISABLED', 'externalEffects', false)
    end
  ) returning * into v_command;

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, p_product_id, 'salvy_activation', v_command.id,
    case when v_effect_allowed then 'SALVY_WHATSAPP_ACTIVATION_HELD' else 'SALVY_WHATSAPP_ACTIVATION_BLOCKED' end,
    'SALVY_WHATSAPP_ACTIVATION',
    jsonb_build_object('commandId', v_command.id, 'externalEffects', false, 'providerNetworkAttempted', false),
    v_user
  );

  if not v_effect_allowed then
    return jsonb_build_object(
      'commandId', v_command.id,
      'status', 'BLOCKED',
      'reason', 'EXTERNAL_EFFECT_DISABLED',
      'externalEffects', false,
      'providerNetworkAttempted', false
    );
  end if;

  select provider into v_device_provider from public.devices where id = p_device_id;
  if not found or v_device_provider <> p_target_provider then
    raise exception 'Device/provider context does not match activation target' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.device_empresa_assignments
     where device_id = p_device_id and empresa_id = p_empresa_id and released_at is null
  ) then
    raise exception 'Device is not assigned to company' using errcode = '42501';
  end if;
  select * into v_item from private.eva_salvy_inventory_items where id = p_inventory_item_id for update;
  if not found or v_item.lifecycle_status <> 'active' then
    raise exception 'Active Salvy number required' using errcode = '40901';
  end if;

  select * into v_allocation
    from private.eva_salvy_number_allocations
   where inventory_item_id = p_inventory_item_id
     and empresa_id = p_empresa_id and product_id = p_product_id
     and device_id = p_device_id and allocation_status in ('reserved', 'active')
   order by updated_at desc limit 1;
  if not found then
    select * into v_allocation from private.eva_salvy_number_allocations
     where inventory_item_id = p_inventory_item_id and allocation_status in ('reserved', 'active')
     for update;
    if found then raise exception 'Salvy number already allocated to another context' using errcode = '23505'; end if;
    insert into private.eva_salvy_number_allocations(
      inventory_item_id, empresa_id, product_id, device_id, allocation_status,
      idempotency_key, allocated_by, reason
    ) values (
      p_inventory_item_id, p_empresa_id, p_product_id, p_device_id, 'reserved',
      'activation:' || btrim(p_idempotency_key), v_user, left(btrim(p_reason), 500)
    ) returning * into v_allocation;
  end if;

  insert into private.eva_salvy_activation_sessions(
    inventory_item_id, allocation_id, empresa_id, product_id, device_id,
    target_provider, status, command_id, created_by, last_error_code
  ) values (
    p_inventory_item_id, v_allocation.id, p_empresa_id, p_product_id, p_device_id,
    p_target_provider, 'requires_operator', v_command.id, v_user,
    'provider_confirmation_adapter_required'
  ) returning * into v_session;

  -- The legacy structures are optional in a local/current schema.  The bridge
  -- never creates legacy dispatch data and stays pending until reconciliation
  -- proves the existing legacy number represents this exact central allocation.
  if to_regclass('public.salvy_numbers') is not null then
    execute 'select id::text from public.salvy_numbers where empresa_id = $1 and linked_device_id = $2 order by updated_at desc limit 1'
      into v_legacy_number_id using p_empresa_id, p_device_id;
  end if;
  insert into private.eva_salvy_legacy_bridges(
    allocation_id, activation_session_id, legacy_salvy_number_id, bridge_status,
    reconciliation_reason, created_by
  ) values (
    v_allocation.id, v_session.id, v_legacy_number_id,
    case when v_legacy_number_id is null then 'pending_legacy_reconciliation' else 'conflict' end,
    'Activation command never promotes legacy dispatch without explicit reconciliation.', v_user
  );

  update private.eva_salvy_inventory_items
     set lifecycle_status = 'activation_pending', updated_at = now()
   where id = p_inventory_item_id;

  return jsonb_build_object(
    'commandId', v_command.id,
    'activationSessionId', v_session.id,
    'status', 'PENDING_APPROVAL',
    'activationStatus', 'requires_operator',
    'externalEffects', false,
    'providerNetworkAttempted', false
  );
end;
$$;

revoke all on function public.eva_salvy_activation_start(uuid, uuid, uuid, uuid, text, text, text) from public, anon, service_role;
grant execute on function public.eva_salvy_activation_start(uuid, uuid, uuid, uuid, text, text, text) to authenticated;

comment on function public.eva_salvy_activation_start(uuid, uuid, uuid, uuid, text, text, text)
  is 'Governed Salvy activation intent. It never sends OTP, creates QR/provider instances, or enables provider network effects.';

commit;
