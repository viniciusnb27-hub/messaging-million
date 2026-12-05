-- Fix the read-only Live Map snapshot query. Both telemetry traces and queue
-- jobs expose created_at; qualify the queue timestamp so PostgreSQL does not
-- reject the RPC with an ambiguous-column error.
create or replace function public.eva_live_map_snapshot(
  p_empresa_id uuid default null,
  p_since timestamptz default (now() - interval '15 minutes'),
  p_limit integer default 100
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 100), 250));
  v_since timestamptz := greatest(coalesce(p_since, now() - interval '15 minutes'), now() - interval '24 hours');
begin
  if p_empresa_id is null then
    raise exception 'eva_live_map_empresa_required' using errcode = '22023';
  end if;
  if not private.eva_live_map_can_read() or not private.eva_live_map_is_enabled(p_empresa_id) then
    raise exception 'eva_live_map_c_level_required' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'mode', 'shadow',
    'components', (select coalesce(jsonb_agg(to_jsonb(c) order by c.component_key), '[]'::jsonb) from public.eva_live_map_components c where c.enabled),
    'connections', (select coalesce(jsonb_agg(to_jsonb(c) order by c.connection_key), '[]'::jsonb) from public.eva_live_map_connections c where c.enabled),
    'traces', (select coalesce(jsonb_agg(to_jsonb(t) order by t.started_at desc), '[]'::jsonb) from (
      select * from public.eva_telemetry_traces
      where started_at >= v_since and empresa_id = p_empresa_id
      order by started_at desc limit v_limit
    ) t),
    'queues', jsonb_build_array((
      select jsonb_build_object(
        'id', 'queue.agent_messages',
        'name', 'Agent messages',
        'pending', count(*) filter (where job.status = 'pending'),
        'processing', count(*) filter (where job.status = 'processing'),
        'failed', count(*) filter (where job.status = 'failed'),
        'health', case
          when count(*) filter (where job.status = 'failed') > 0 then 'error'
          when count(*) filter (where job.status = 'processing') > 0 then 'degraded'
          else 'healthy'
        end,
        'oldest_pending_at', min(job.created_at) filter (where job.status in ('pending', 'failed'))
      )
      from public.agent_message_jobs job
      join public.eva_telemetry_traces trace on trace.id = job.trace_id
      where trace.empresa_id = p_empresa_id
    )),
    'errors', (
      select coalesce(jsonb_agg(to_jsonb(e) order by e.occurred_at desc), '[]'::jsonb)
      from (
        select telemetry_event.* from public.eva_telemetry_events telemetry_event
        join public.eva_telemetry_traces trace on trace.id = telemetry_event.trace_id
        where telemetry_event.occurred_at >= v_since and telemetry_event.severity = 'error'
          and trace.empresa_id = p_empresa_id
        order by telemetry_event.occurred_at desc limit v_limit
      ) e
    )
  );
end;
$$;

revoke all on function public.eva_live_map_snapshot(uuid, timestamptz, integer) from public, anon;
grant execute on function public.eva_live_map_snapshot(uuid, timestamptz, integer) to authenticated;
