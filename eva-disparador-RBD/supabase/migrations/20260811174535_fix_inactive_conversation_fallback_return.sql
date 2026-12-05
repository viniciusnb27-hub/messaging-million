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
  resolved record;
  fallback_count integer;
  fallback_agent_id uuid;
begin
  select *
    into resolved
  from public.resolve_inbound_route_legacy_v1(p_device_id, p_phone)
  limit 1;

  if resolved.conversation_id is null then
    return query
    select resolved.conversation_id, resolved.agent_id, resolved.route_reason, resolved.routing_conflict;
    return;
  end if;

  if exists (
    select 1
    from public.agents agent
    where agent.id = resolved.agent_id
      and agent.status = 'active'
  ) then
    return query
    select resolved.conversation_id, resolved.agent_id, resolved.route_reason, resolved.routing_conflict;
    return;
  end if;

  select
    count(*),
    (array_agg(binding.agent_id order by binding.created_at))[1]
  into fallback_count, fallback_agent_id
  from public.agent_devices binding
  join public.agents agent on agent.id = binding.agent_id
  join public.device_empresa_assignments assignment
    on assignment.device_id = binding.device_id
   and assignment.empresa_id = agent.empresa_id
   and assignment.released_at is null
  where binding.device_id = p_device_id
    and binding.lifecycle in ('active', 'draining')
    and agent.status = 'active';

  if fallback_count = 1 then
    return query
    select null::uuid, fallback_agent_id, 'inactive_conversation_fallback'::text, false;
    return;
  elsif fallback_count > 1 then
    return query
    select null::uuid, null::uuid, 'conflict'::text, true;
    return;
  end if;

  return query
  select null::uuid, null::uuid, 'inactive_conversation_no_active_agent'::text, false;
end;
$$;
