-- Disparo por capacidade.
--
-- Before: a campaign sent one message per `interval_seconds` no matter how
-- many chips the agent had, because start_blast_campaign staggered every
-- contact by position × interval. With 3 chips at 45 s that is still 80
-- messages per hour for the whole campaign while each chip sits idle.
--
-- Now: the stagger is interval ÷ connected chips (each chip keeps the owner's
-- pace), and the owner gets a read model of today's capacity per agent:
-- connected chips, daily capacity, used, remaining, pending contacts and the
-- estimated time to drain. Daily caps per chip are unchanged
-- (eva_reserve_device_send_capacity); only the pacing between chips changes.

begin;

-- Connected, active chips of the campaign's agent assigned to its company:
-- the same pool blast-processor draws from.
create or replace function private.eva_campaign_connected_chips(p_campaign_id uuid)
returns integer
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select count(*)::integer
    from public.blast_campaigns c
    join public.agent_devices b on b.agent_id = c.agent_id and b.lifecycle = 'active'
    join public.devices d on d.id = b.device_id and d.status = 'connected'
     and (d.circuit_open_until is null or d.circuit_open_until <= now())
    join public.device_empresa_assignments x on x.device_id = d.id and x.empresa_id = c.empresa_id and x.released_at is null
   where c.id = p_campaign_id;
$$;
revoke all on function private.eva_campaign_connected_chips(uuid) from public, anon, authenticated;

create or replace function public.start_blast_campaign(p_campaign_id uuid)
returns public.blast_campaigns
language plpgsql
security definer
set search_path = public, private
as $$
declare
  campaign_row public.blast_campaigns;
  v_chips integer;
  v_pace integer;
begin
  select * into campaign_row from public.blast_campaigns where id = p_campaign_id for update;
  if auth.uid() is null or campaign_row.id is null or campaign_row.user_id is distinct from auth.uid() then
    raise exception 'Campaign not found' using errcode = 'P0002';
  end if;
  perform 1 from public.crm_empresa_members member
    where member.empresa_id = campaign_row.empresa_id and member.user_id = auth.uid() and member.active
    for share;
  if not found then
    raise exception 'Campaign not found' using errcode = 'P0002';
  end if;
  if campaign_row.status = 'completed' then raise exception 'Completed campaigns cannot be restarted'; end if;
  if campaign_row.error_message like 'Cancelamento em andamento%' then raise exception 'Campaign cancellation is still in progress'; end if;
  if exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id and status = 'delivery_unknown') then
    raise exception 'Resolve unknown deliveries before restarting the campaign';
  end if;
  -- Pace per message = owner's interval per chip ÷ connected chips (never under 5 s).
  v_chips := greatest(1, coalesce(private.eva_campaign_connected_chips(p_campaign_id), 0));
  v_pace := greatest(5, ceil(greatest(campaign_row.interval_seconds, 5)::numeric / v_chips)::integer);
  with ordered_contacts as (
    select contact.id, row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
    from public.blast_contacts contact where contact.campaign_id = p_campaign_id and contact.status = 'pending'
  ) update public.blast_contacts contact
    set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now()))
          + make_interval(secs => ordered_contacts.position::integer * v_pace),
        claimed_at = null, claim_token = null, error_message = null
    from ordered_contacts where contact.id = ordered_contacts.id;
  update public.blast_campaigns set status = 'running', started_at = coalesce(started_at, now()),
    completed_at = null, error_message = null, pause_code = null where id = p_campaign_id returning * into campaign_row;
  return campaign_row;
end;
$$;
revoke all on function public.start_blast_campaign(uuid) from public, anon;
grant execute on function public.start_blast_campaign(uuid) to authenticated;

-- Owner read model: today's dispatch capacity per agent of the company.
create or replace function public.eva_dispatch_capacity_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Dispatch capacity access denied' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'day', v_day,
    'agents', (
      select coalesce(jsonb_agg(row_json order by row_json->>'agentName'), '[]'::jsonb) from (
        select jsonb_build_object(
          'agentId', a.id,
          'agentName', a.name,
          'chipsTotal', (select count(*) from public.agent_devices b where b.agent_id = a.id and b.lifecycle = 'active'),
          'chipsConnected', (
            select count(*) from public.agent_devices b
              join public.devices d on d.id = b.device_id and d.status = 'connected'
               and (d.circuit_open_until is null or d.circuit_open_until <= now())
              join public.device_empresa_assignments x on x.device_id = d.id and x.empresa_id = p_empresa_id and x.released_at is null
             where b.agent_id = a.id and b.lifecycle = 'active'),
          'dailyCapacity', coalesce((
            select sum(b.daily_limit) from public.agent_devices b
              join public.devices d on d.id = b.device_id and d.status = 'connected'
              join public.device_empresa_assignments x on x.device_id = d.id and x.empresa_id = p_empresa_id and x.released_at is null
             where b.agent_id = a.id and b.lifecycle = 'active'), 0),
          'usedToday', coalesce((
            select sum(least(u.sent_count, b.daily_limit)) from public.agent_devices b
              join public.device_daily_usage u on u.device_id = b.device_id and u.day = v_day
             where b.agent_id = a.id and b.lifecycle = 'active'), 0),
          'pendingContacts', coalesce((
            select count(*) from public.blast_contacts ct
              join public.blast_campaigns c on c.id = ct.campaign_id
             where c.agent_id = a.id and c.empresa_id = p_empresa_id and c.status = 'running'
               and ct.status in ('pending', 'processing')), 0),
          'runningCampaigns', (
            select count(*) from public.blast_campaigns c
             where c.agent_id = a.id and c.empresa_id = p_empresa_id and c.status = 'running'),
          'pausedForChips', (
            select count(*) from public.blast_campaigns c
             where c.agent_id = a.id and c.empresa_id = p_empresa_id and c.status = 'paused' and c.pause_code = 'no_healthy_device'),
          'intervalSeconds', coalesce((
            select min(greatest(c.interval_seconds, 5)) from public.blast_campaigns c
             where c.agent_id = a.id and c.empresa_id = p_empresa_id and c.status = 'running'), 45)
        ) as row_json
        from public.agents a
        where a.empresa_id = p_empresa_id and a.status = 'active' and a.type = 'prospecting'
      ) rows
    )
  );
end;
$$;
revoke all on function public.eva_dispatch_capacity_overview(uuid) from public, anon, service_role;
grant execute on function public.eva_dispatch_capacity_overview(uuid) to authenticated;

commit;
