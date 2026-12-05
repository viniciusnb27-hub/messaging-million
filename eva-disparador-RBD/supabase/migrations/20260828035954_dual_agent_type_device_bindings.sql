-- A device may have one active prospecting binding and one active receptive
-- binding for the same empresa.  Draining bindings remain historical only and
-- never participate in active-pool conflict detection or inbound fallback.
--
-- agent_devices already has a per-(agent, device) uniqueness constraint.  The
-- application-level pool command was the remaining exclusive-device gate, so
-- replace it with a tenant- and type-aware implementation.
create or replace function private.eva_enforce_active_agent_device_type_scope()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_agent_type public.agent_type;
  v_empresa_id uuid;
begin
  if new.lifecycle <> 'active' then
    return new;
  end if;

  -- The device row serializes concurrent direct writes and pool-command calls.
  perform 1
    from public.devices device
   where device.id = new.device_id
   for update;

  select agent.type, agent.empresa_id
    into v_agent_type, v_empresa_id
    from public.agents agent
   where agent.id = new.agent_id;

  if v_agent_type is null then
    raise exception using
      errcode = '22023',
      message = 'agent_device_empresa_mismatch';
  end if;

  -- Preserve legacy bindings created before device-company assignment existed.
  -- Such bindings cannot become an inbound fallback, because the resolver
  -- requires an active assignment. Once an assignment exists, enforce its
  -- tenant boundary for every newly active binding.
  if not exists (
    select 1
      from public.device_empresa_assignments assignment
     where assignment.device_id = new.device_id
       and assignment.released_at is null
  ) then
    return new;
  end if;

  if v_empresa_id is null
    or not exists (
      select 1
        from public.device_empresa_assignments assignment
       where assignment.device_id = new.device_id
         and assignment.empresa_id = v_empresa_id
         and assignment.released_at is null
    ) then
    raise exception using
      errcode = '22023',
      message = 'agent_device_empresa_mismatch';
  end if;

  if exists (
    select 1
      from public.agent_devices binding
      join public.agents other_agent on other_agent.id = binding.agent_id
     where binding.device_id = new.device_id
       and binding.id <> new.id
       and binding.lifecycle = 'active'
       and other_agent.status = 'active'
       and other_agent.empresa_id is not distinct from v_empresa_id
       and other_agent.type = v_agent_type
  ) then
    raise exception using
      errcode = '23505',
      message = 'active_agent_device_type_binding_conflict';
  end if;

  return new;
end;
$$;

revoke all on function private.eva_enforce_active_agent_device_type_scope()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_enforce_active_agent_device_type_scope on public.agent_devices;
create trigger eva_enforce_active_agent_device_type_scope
before insert or update of agent_id, device_id, lifecycle on public.agent_devices
for each row execute function private.eva_enforce_active_agent_device_type_scope();

create or replace function public.save_agent_device_pool(
  p_agent_id uuid,
  p_devices jsonb
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_agent public.agents;
begin
  if jsonb_typeof(coalesce(p_devices, '[]'::jsonb)) <> 'array' then
    raise exception 'Devices must be an array';
  end if;

  select agent.*
    into v_agent
    from public.agents agent
   where agent.id = p_agent_id
   for update;

  if v_agent.id is null or v_agent.user_id <> (select auth.uid()) then
    raise exception 'Agent not found';
  end if;

  if exists (
    select 1
      from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
        as requested(device_id uuid, weight numeric, daily_limit integer)
      left join public.devices device on device.id = requested.device_id
     where requested.device_id is null
       or device.id is null
       or device.user_id <> v_agent.user_id
       or coalesce(requested.weight, 1) <= 0
       or coalesce(requested.daily_limit, 200) < 1
  ) then
    raise exception 'Invalid device pool';
  end if;

  -- Serialise edits that target the same device before examining active peers.
  perform device.id
    from public.devices device
    join jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
      as requested(device_id uuid, weight numeric, daily_limit integer)
      on requested.device_id = device.id
   order by device.id
   for update of device;

  if exists (
    select 1
      from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
        as requested(device_id uuid, weight numeric, daily_limit integer)
      join public.agent_devices binding on binding.device_id = requested.device_id
      join public.agents other_agent on other_agent.id = binding.agent_id
     where binding.agent_id <> p_agent_id
       and binding.lifecycle = 'active'
       and other_agent.status = 'active'
       and not (
         other_agent.type <> v_agent.type
         and other_agent.empresa_id is not distinct from v_agent.empresa_id
       )
  ) then
    raise exception 'Device already belongs to another active agent';
  end if;

  update public.agent_devices binding
     set lifecycle = 'draining',
         updated_at = now()
   where binding.agent_id = p_agent_id
     and binding.lifecycle = 'active'
     and not exists (
       select 1
         from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
           as requested(device_id uuid, weight numeric, daily_limit integer)
        where requested.device_id = binding.device_id
     )
     and (
       exists (
         select 1
           from public.conversations conversation
          where conversation.agent_id = p_agent_id
            and conversation.device_id = binding.device_id
            and conversation.status in ('active', 'paused', 'transferred')
       )
       or exists (
         select 1
           from public.blast_contacts contact
           join public.blast_campaigns campaign on campaign.id = contact.campaign_id
          where campaign.agent_id = p_agent_id
            and contact.sent_device_id = binding.device_id
            and contact.status in ('sent', 'replied', 'delivery_unknown')
       )
     );

  delete from public.agent_devices binding
   where binding.agent_id = p_agent_id
     and not exists (
       select 1
         from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
           as requested(device_id uuid, weight numeric, daily_limit integer)
        where requested.device_id = binding.device_id
     )
     and binding.lifecycle = 'active';

  insert into public.agent_devices (
    agent_id, device_id, weight, daily_limit, lifecycle, updated_at
  )
  select
    p_agent_id,
    requested.device_id,
    coalesce(requested.weight, 1),
    coalesce(requested.daily_limit, 200),
    'active',
    now()
  from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
    as requested(device_id uuid, weight numeric, daily_limit integer)
  on conflict (agent_id, device_id) do update
    set weight = excluded.weight,
        daily_limit = excluded.daily_limit,
        lifecycle = 'active',
        updated_at = now();

  update public.agents agent
     set status = case
       when exists (
         select 1
           from public.agent_devices binding
          where binding.agent_id = p_agent_id
            and binding.lifecycle in ('active', 'draining')
       ) then 'active'::public.agent_status
       else 'paused'::public.agent_status
     end
   where agent.id = p_agent_id;
end;
$$;

revoke all on function public.save_agent_device_pool(uuid, jsonb)
  from public, anon;
grant execute on function public.save_agent_device_pool(uuid, jsonb)
  to authenticated;

create or replace function public.resolve_inbound_route(
  p_device_id uuid,
  p_phone text
)
returns table (
  conversation_id uuid,
  agent_id uuid,
  route_reason text,
  routing_conflict boolean
)
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public', 'private'
as $$
declare
  canonical_phone text;
  fallback_count integer;
  fallback_agent_id uuid;
begin
  canonical_phone := regexp_replace(coalesce(p_phone, ''), '\\D', '', 'g');
  if canonical_phone !~ '^55[1-9][0-9]9[0-9]{8}$' then
    return query
    select null::uuid, null::uuid, 'invalid_inbound_phone'::text, false;
    return;
  end if;

  -- Existing active conversations always retain their owner.
  return query
  select conversation.id, conversation.agent_id, 'conversation'::text, false
    from public.conversations conversation
    join public.agents agent
      on agent.id = conversation.agent_id
     and agent.status = 'active'
   where conversation.device_id = p_device_id
     and regexp_replace(conversation.contact_number, '\\D', '', 'g') = canonical_phone
     and conversation.status in ('active', 'paused', 'transferred')
   order by conversation.is_waiting_reply desc, conversation.last_message_at desc nulls last
   limit 1;
  if found then return; end if;

  -- A proven campaign/contact/device route retains the prospecting owner.
  return query
  select null::uuid, campaign.agent_id, 'blast'::text, false
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
    join public.agents agent
      on agent.id = campaign.agent_id
     and agent.status = 'active'
   where contact.sent_device_id = p_device_id
     and contact.status in ('sent', 'replied', 'delivery_unknown')
     and regexp_replace(contact.phone, '\\D', '', 'g') = canonical_phone
   order by contact.sent_at desc nulls last, contact.last_attempt_at desc nulls last
   limit 1;
  if found then return; end if;

  -- Spontaneous inbound uses only the active receptive binding.  A draining
  -- binding cannot absorb a new inbound message.
  select count(*), (array_agg(binding.agent_id order by binding.created_at))[1]
    into fallback_count, fallback_agent_id
    from public.agent_devices binding
    join public.agents agent
      on agent.id = binding.agent_id
    join public.device_empresa_assignments assignment
      on assignment.device_id = binding.device_id
     and assignment.empresa_id = agent.empresa_id
     and assignment.released_at is null
   where binding.device_id = p_device_id
     and binding.lifecycle = 'active'
     and agent.status = 'active'
     and agent.type = 'receptive';

  if fallback_count = 1 then
    return query select null::uuid, fallback_agent_id, 'spontaneous_receptive_fallback'::text, false;
    return;
  elsif fallback_count > 1 then
    return query select null::uuid, null::uuid, 'conflict'::text, true;
    return;
  end if;

  return query select null::uuid, null::uuid, 'inactive_conversation_no_active_agent'::text, false;
end;
$$;

revoke all on function public.resolve_inbound_route(uuid, text)
  from public, anon, authenticated;
grant execute on function public.resolve_inbound_route(uuid, text)
  to service_role;
