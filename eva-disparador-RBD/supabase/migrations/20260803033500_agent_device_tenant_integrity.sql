begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed:
-- - INSERT ... SELECT into private.agent_device_integrity_quarantine that copied
--   the inconsistent production public.agent_devices bindings (rows tied to real
--   agents/devices).
-- - DELETE from public.agent_devices of those same draining bindings (data fix).
-- The preflight DO block only reads and raises, and is kept.

-- Keep a non-PII audit trail for legacy bindings removed from every routing
-- surface before the fail-closed constraints are installed.
create table if not exists private.agent_device_integrity_quarantine (
  original_binding_id uuid primary key,
  agent_id uuid not null,
  device_id uuid not null,
  previous_lifecycle text not null,
  reason text not null,
  quarantined_at timestamptz not null default now()
);
revoke all on table private.agent_device_integrity_quarantine from public, anon, authenticated;
grant all on table private.agent_device_integrity_quarantine to service_role;

do $$
begin
  if exists (
    select 1
    from public.agent_devices binding
    join public.agents agent on agent.id = binding.agent_id
    left join public.device_empresa_assignments assignment
      on assignment.device_id = binding.device_id
     and assignment.empresa_id = agent.empresa_id
     and assignment.released_at is null
    where binding.lifecycle in ('active', 'draining')
      and (agent.empresa_id is null or assignment.device_id is null)
  ) then
    raise exception using
      errcode = '23514',
      message = 'agent_device_tenant_integrity_preflight_failed';
  end if;

  if exists (
    select 1
    from public.agent_message_jobs job
    join public.agents agent on agent.id = job.agent_id
    left join public.device_empresa_assignments assignment
      on assignment.device_id = job.device_id
     and assignment.empresa_id = agent.empresa_id
     and assignment.released_at is null
    where job.status in ('pending', 'processing', 'failed')
      and job.device_id is not null
      and (agent.empresa_id is null or assignment.device_id is null)
  ) then
    raise exception using
      errcode = '23514',
      message = 'agent_message_job_tenant_integrity_preflight_failed';
  end if;

  if exists (
    select 1
    from public.blast_campaigns campaign
    join public.agents agent on agent.id = campaign.agent_id
    where campaign.empresa_id is null
       or agent.empresa_id is distinct from campaign.empresa_id
       or (
         campaign.device_id is not null
         and not exists (
           select 1
           from public.device_empresa_assignments assignment
           where assignment.device_id = campaign.device_id
             and assignment.empresa_id = campaign.empresa_id
             and assignment.released_at is null
         )
       )
  ) then
    raise exception using
      errcode = '23514',
      message = 'blast_campaign_device_tenant_integrity_preflight_failed';
  end if;
end;
$$;

create or replace function private.user_has_empresa_capability(
  p_user_id uuid,
  p_empresa_id uuid,
  p_capability text
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and p_user_id = (select auth.uid())
    and exists (
      select 1
      from public.crm_empresa_members member
      join public.crm_empresas empresa
        on empresa.id = member.empresa_id
       and empresa.active
      where member.empresa_id = p_empresa_id
        and member.user_id = p_user_id
        and member.active
        and (
          member.role::text = 'admin'
          or coalesce(member.permissions -> 'capabilities', '[]'::jsonb) ? p_capability
          or (p_capability = 'campaigns:manage' and member.role::text = 'sales_manager')
        )
    );
$$;
revoke all on function private.user_has_empresa_capability(uuid, uuid, text)
  from public, anon;
grant execute on function private.user_has_empresa_capability(uuid, uuid, text)
  to authenticated, service_role;

create or replace function private.user_can_read_agent_device(
  p_user_id uuid,
  p_agent_id uuid,
  p_device_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and p_user_id = (select auth.uid())
    and exists (
      select 1
      from public.agents agent
      join public.crm_empresa_members member
        on member.empresa_id = agent.empresa_id
       and member.user_id = p_user_id
       and member.active
      join public.crm_empresas empresa
        on empresa.id = agent.empresa_id
       and empresa.active
      join public.device_empresa_assignments assignment
        on assignment.device_id = p_device_id
       and assignment.empresa_id = agent.empresa_id
       and assignment.released_at is null
      where agent.id = p_agent_id
    );
$$;
revoke all on function private.user_can_read_agent_device(uuid, uuid, uuid)
  from public, anon;
grant execute on function private.user_can_read_agent_device(uuid, uuid, uuid)
  to authenticated, service_role;

create or replace function private.user_can_manage_agent_device(
  p_user_id uuid,
  p_agent_id uuid,
  p_device_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from public.agents agent
    join public.device_empresa_assignments assignment
      on assignment.device_id = p_device_id
     and assignment.empresa_id = agent.empresa_id
     and assignment.released_at is null
    where agent.id = p_agent_id
      and private.user_has_empresa_capability(p_user_id, agent.empresa_id, 'agents:manage')
      and private.user_has_empresa_capability(p_user_id, agent.empresa_id, 'devices:manage')
  );
$$;
revoke all on function private.user_can_manage_agent_device(uuid, uuid, uuid)
  from public, anon;
grant execute on function private.user_can_manage_agent_device(uuid, uuid, uuid)
  to authenticated, service_role;

-- The pool has a single mutation surface: save_agent_device_pool. Remove every
-- non-SELECT browser policy, including names introduced by intermediate
-- histories, so Data API writes cannot bypass cross-agent exclusivity checks.
do $$
declare
  policy_row record;
begin
  for policy_row in
    select policyname
    from pg_catalog.pg_policies
    where schemaname = 'public'
      and tablename = 'agent_devices'
      and cmd <> 'SELECT'
  loop
    execute format(
      'drop policy if exists %I on public.agent_devices',
      policy_row.policyname
    );
  end loop;
end;
$$;
drop policy if exists "Users manage own agent_devices" on public.agent_devices;
drop policy if exists agent_devices_tenant_select on public.agent_devices;
drop policy if exists agent_devices_tenant_insert on public.agent_devices;
drop policy if exists agent_devices_tenant_update on public.agent_devices;
drop policy if exists agent_devices_tenant_delete on public.agent_devices;
revoke insert, update, delete on public.agent_devices from authenticated;
grant select on public.agent_devices to authenticated;

create policy agent_devices_tenant_select
  on public.agent_devices for select to authenticated
  using (
    private.user_can_read_agent_device(
      (select auth.uid()), agent_id, device_id
    )
  );

-- All device mutations go through service-side functions that validate the
-- active assignment. Browser UPDATE is intentionally unavailable.
drop policy if exists "Tenant members update assigned devices" on public.devices;

drop policy if exists "Users read own device usage" on public.device_daily_usage;
create policy "Tenant members read assigned device usage"
  on public.device_daily_usage for select to authenticated
  using (
    private.user_can_access_device((select auth.uid()), device_id)
  );

drop policy if exists "Users read own agent message jobs" on public.agent_message_jobs;
create policy "Tenant members read agent message jobs"
  on public.agent_message_jobs for select to authenticated
  using (
    exists (
      select 1
      from public.agents agent
      where agent.id = agent_message_jobs.agent_id
        and private.crm_has_empresa_access(agent.empresa_id)
        and (
          agent_message_jobs.device_id is null
          or exists (
            select 1
            from public.device_empresa_assignments assignment
            where assignment.device_id = agent_message_jobs.device_id
              and assignment.empresa_id = agent.empresa_id
              and assignment.released_at is null
          )
        )
    )
  );

create or replace function private.assert_agent_device_tenant_integrity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresa_id uuid;
begin
  if new.lifecycle not in ('active', 'draining') then
    return new;
  end if;

  select agent.empresa_id into v_empresa_id
  from public.agents agent
  where agent.id = new.agent_id;

  if v_empresa_id is null or not exists (
    select 1
    from public.device_empresa_assignments assignment
    where assignment.device_id = new.device_id
      and assignment.empresa_id = v_empresa_id
      and assignment.released_at is null
  ) then
    raise exception using
      errcode = '23514',
      message = 'agent_device_cross_tenant_or_unassigned';
  end if;
  return new;
end;
$$;

drop trigger if exists assert_agent_device_tenant_integrity on public.agent_devices;
create trigger assert_agent_device_tenant_integrity
before insert or update of agent_id, device_id, lifecycle
on public.agent_devices
for each row execute function private.assert_agent_device_tenant_integrity();

create or replace function private.assert_agent_message_job_tenant_integrity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresa_id uuid;
begin
  if new.device_id is null or new.status not in ('pending', 'processing', 'failed') then
    return new;
  end if;
  select agent.empresa_id into v_empresa_id
  from public.agents agent
  where agent.id = new.agent_id;
  if v_empresa_id is null or not exists (
    select 1
    from public.device_empresa_assignments assignment
    where assignment.device_id = new.device_id
      and assignment.empresa_id = v_empresa_id
      and assignment.released_at is null
  ) then
    raise exception using
      errcode = '23514',
      message = 'agent_message_job_cross_tenant_or_unassigned';
  end if;
  return new;
end;
$$;
drop trigger if exists assert_agent_message_job_tenant_integrity
  on public.agent_message_jobs;
create trigger assert_agent_message_job_tenant_integrity
before insert or update of agent_id, device_id, status
on public.agent_message_jobs
for each row execute function private.assert_agent_message_job_tenant_integrity();

create or replace function private.assert_blast_campaign_tenant_integrity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_agent_empresa_id uuid;
begin
  select agent.empresa_id into v_agent_empresa_id
  from public.agents agent
  where agent.id = new.agent_id;

  -- This trigger sorts before the older crm_assign_* trigger. Derive a missing
  -- tenant from the agent so inserts remain compatible while the RLS policy
  -- still requires the caller's campaigns capability for that exact tenant.
  if new.empresa_id is null then
    new.empresa_id := v_agent_empresa_id;
  end if;
  if v_agent_empresa_id is null
     or new.empresa_id is distinct from v_agent_empresa_id then
    raise exception using
      errcode = '23514',
      message = 'blast_campaign_agent_cross_tenant';
  end if;

  if new.device_id is not null and not exists (
    select 1
    from public.device_empresa_assignments assignment
    where assignment.device_id = new.device_id
      and assignment.empresa_id = new.empresa_id
      and assignment.released_at is null
  ) then
    raise exception using
      errcode = '23514',
      message = 'blast_campaign_device_cross_tenant_or_unassigned';
  end if;
  return new;
end;
$$;
drop trigger if exists assert_blast_campaign_tenant_integrity
  on public.blast_campaigns;
create trigger assert_blast_campaign_tenant_integrity
before insert or update of empresa_id, agent_id, device_id
on public.blast_campaigns
for each row execute function private.assert_blast_campaign_tenant_integrity();

create or replace function private.protect_device_assignment_tenant_integrity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_device_id uuid := old.device_id;
  v_assignment_valid boolean := tg_op <> 'DELETE'
    and new.released_at is null
    and new.device_id = old.device_id;
  v_empresa_id uuid;
begin
  if v_assignment_valid then
    v_empresa_id := new.empresa_id;
  end if;

  if exists (
    select 1
    from public.agent_devices binding
    join public.agents agent on agent.id = binding.agent_id
    where binding.device_id = v_device_id
      and binding.lifecycle in ('active', 'draining')
      and (not v_assignment_valid or agent.empresa_id is distinct from v_empresa_id)
  ) then
    raise exception using
      errcode = '23514',
      message = 'assignment_in_use_by_agent_device';
  end if;

  if exists (
    select 1
    from public.agent_message_jobs job
    join public.agents agent on agent.id = job.agent_id
    where job.device_id = v_device_id
      and job.status in ('pending', 'processing', 'failed')
      and (not v_assignment_valid or agent.empresa_id is distinct from v_empresa_id)
  ) then
    raise exception using
      errcode = '23514',
      message = 'assignment_in_use_by_agent_message_job';
  end if;

  if exists (
    select 1
    from public.blast_campaigns campaign
    where campaign.device_id = v_device_id
      and (not v_assignment_valid or campaign.empresa_id is distinct from v_empresa_id)
      and exists (
        select 1
        from public.blast_contacts contact
        where contact.campaign_id = campaign.id
          and contact.status in ('pending', 'processing', 'delivery_unknown')
      )
  ) then
    raise exception using
      errcode = '23514',
      message = 'assignment_in_use_by_blast_campaign';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end;
$$;
drop trigger if exists protect_device_assignment_tenant_integrity
  on public.device_empresa_assignments;
create trigger protect_device_assignment_tenant_integrity
before update of device_id, empresa_id, released_at or delete
on public.device_empresa_assignments
for each row execute function private.protect_device_assignment_tenant_integrity();

create or replace function private.protect_agent_empresa_tenant_integrity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if new.empresa_id is not distinct from old.empresa_id then
    return new;
  end if;
  if new.empresa_id is null or exists (
    select 1
    from public.agent_devices binding
    where binding.agent_id = old.id
      and binding.lifecycle in ('active', 'draining')
      and not exists (
        select 1
        from public.device_empresa_assignments assignment
        where assignment.device_id = binding.device_id
          and assignment.empresa_id = new.empresa_id
          and assignment.released_at is null
      )
  ) or exists (
    select 1
    from public.agent_message_jobs job
    where job.agent_id = old.id
      and job.status in ('pending', 'processing', 'failed')
      and job.device_id is not null
      and not exists (
        select 1
        from public.device_empresa_assignments assignment
        where assignment.device_id = job.device_id
          and assignment.empresa_id = new.empresa_id
          and assignment.released_at is null
      )
  ) or exists (
    select 1
    from public.blast_campaigns campaign
    where campaign.agent_id = old.id
      and campaign.empresa_id is distinct from new.empresa_id
  ) then
    raise exception using
      errcode = '23514',
      message = 'agent_empresa_change_breaks_device_integrity';
  end if;
  return new;
end;
$$;
drop trigger if exists protect_agent_empresa_tenant_integrity on public.agents;
create trigger protect_agent_empresa_tenant_integrity
before update of empresa_id on public.agents
for each row execute function private.protect_agent_empresa_tenant_integrity();

create or replace function public.save_agent_device_pool(
  p_agent_id uuid,
  p_devices jsonb
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private, pg_temp
as $$
declare
  v_empresa_id uuid;
  v_user_id uuid := (select auth.uid());
begin
  if jsonb_typeof(coalesce(p_devices, '[]'::jsonb)) <> 'array' then
    raise exception 'Devices must be an array' using errcode = '22023';
  end if;

  select agent.empresa_id into v_empresa_id
  from public.agents agent
  where agent.id = p_agent_id
  for update;

  if v_empresa_id is null
     or not private.user_has_empresa_capability(v_user_id, v_empresa_id, 'agents:manage')
     or not private.user_has_empresa_capability(v_user_id, v_empresa_id, 'devices:manage') then
    raise exception 'Agent not found or operation forbidden' using errcode = '42501';
  end if;

  if exists (
    select requested.device_id
    from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
      as requested(device_id uuid, weight numeric, daily_limit integer)
    group by requested.device_id
    having requested.device_id is null or count(*) > 1
  ) or exists (
    select 1
    from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
      as requested(device_id uuid, weight numeric, daily_limit integer)
    left join public.device_empresa_assignments assignment
      on assignment.device_id = requested.device_id
     and assignment.empresa_id = v_empresa_id
     and assignment.released_at is null
    where assignment.device_id is null
       or coalesce(requested.weight, 1) <= 0
       or coalesce(requested.daily_limit, 200) < 1
  ) then
    raise exception 'Invalid, unassigned, or cross-tenant device pool' using errcode = '23514';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
      as requested(device_id uuid, weight numeric, daily_limit integer)
    join public.agent_devices binding on binding.device_id = requested.device_id
    join public.agents other_agent on other_agent.id = binding.agent_id
    where binding.agent_id <> p_agent_id
      and binding.lifecycle = 'active'
      and other_agent.status = 'active'
  ) then
    raise exception 'Device already belongs to another active agent' using errcode = '23514';
  end if;

  update public.agent_devices binding
  set lifecycle = 'draining', updated_at = now()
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
        select 1 from public.conversations conversation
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
    and binding.lifecycle = 'active'
    and not exists (
      select 1
      from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
        as requested(device_id uuid, weight numeric, daily_limit integer)
      where requested.device_id = binding.device_id
    );

  insert into public.agent_devices (
    agent_id, device_id, weight, daily_limit, lifecycle, updated_at
  )
  select p_agent_id, requested.device_id,
    coalesce(requested.weight, 1), coalesce(requested.daily_limit, 200),
    'active', now()
  from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
    as requested(device_id uuid, weight numeric, daily_limit integer)
  on conflict (agent_id, device_id) do update
  set weight = excluded.weight,
      daily_limit = excluded.daily_limit,
      lifecycle = 'active',
      updated_at = now();

  update public.agents
  set status = case
    when exists (
      select 1 from public.agent_devices binding
      where binding.agent_id = p_agent_id
        and binding.lifecycle in ('active', 'draining')
    ) then 'active'::public.agent_status
    else 'paused'::public.agent_status
  end
  where id = p_agent_id;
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
set search_path = pg_catalog, public, private
as $$
declare
  canonical_phone text;
  candidate_count integer;
  candidate_agent_id uuid;
begin
  canonical_phone := regexp_replace(coalesce(p_phone, ''), E'\\D', '', 'g');
  if canonical_phone like '55%' and length(canonical_phone) = 12 then
    canonical_phone := substring(canonical_phone from 1 for 4)
      || '9' || substring(canonical_phone from 5);
  end if;

  return query
  select conversation.id, conversation.agent_id, 'conversation'::text, false
  from public.conversations conversation
  join public.agents agent on agent.id = conversation.agent_id
  join public.device_empresa_assignments assignment
    on assignment.device_id = p_device_id
   and assignment.empresa_id = agent.empresa_id
   and assignment.empresa_id = conversation.empresa_id
   and assignment.released_at is null
  where conversation.device_id = p_device_id
    and (
      case
        when regexp_replace(conversation.contact_number, E'\\D', '', 'g') like '55%'
          and length(regexp_replace(conversation.contact_number, E'\\D', '', 'g')) = 12
        then substring(regexp_replace(conversation.contact_number, E'\\D', '', 'g') from 1 for 4)
          || '9' || substring(regexp_replace(conversation.contact_number, E'\\D', '', 'g') from 5)
        else regexp_replace(conversation.contact_number, E'\\D', '', 'g')
      end
    ) = canonical_phone
    and conversation.status in ('active', 'paused', 'transferred')
  order by conversation.is_waiting_reply desc, conversation.last_message_at desc nulls last
  limit 1;
  if found then return; end if;

  return query
  select null::uuid, campaign.agent_id, 'blast'::text, false
  from public.blast_contacts contact
  join public.blast_campaigns campaign on campaign.id = contact.campaign_id
  join public.agents agent on agent.id = campaign.agent_id
  join public.device_empresa_assignments assignment
    on assignment.device_id = p_device_id
   and assignment.empresa_id = campaign.empresa_id
   and assignment.empresa_id = agent.empresa_id
   and assignment.released_at is null
  where contact.sent_device_id = p_device_id
    and contact.status in ('sent', 'replied', 'delivery_unknown')
    and (
      case
        when regexp_replace(contact.phone, E'\\D', '', 'g') like '55%'
          and length(regexp_replace(contact.phone, E'\\D', '', 'g')) = 12
        then substring(regexp_replace(contact.phone, E'\\D', '', 'g') from 1 for 4)
          || '9' || substring(regexp_replace(contact.phone, E'\\D', '', 'g') from 5)
        else regexp_replace(contact.phone, E'\\D', '', 'g')
      end
    ) = canonical_phone
  order by contact.sent_at desc nulls last, contact.last_attempt_at desc nulls last
  limit 1;
  if found then return; end if;

  select count(*), (array_agg(binding.agent_id order by binding.created_at))[1]
  into candidate_count, candidate_agent_id
  from public.agent_devices binding
  join public.agents agent on agent.id = binding.agent_id
  join public.device_empresa_assignments assignment
    on assignment.device_id = binding.device_id
   and assignment.empresa_id = agent.empresa_id
   and assignment.released_at is null
  where binding.device_id = p_device_id
    and binding.lifecycle in ('active', 'draining')
    and agent.status = 'active';

  if candidate_count = 1 then
    return query select null::uuid, candidate_agent_id, 'binding'::text, false;
  elsif candidate_count > 1 then
    return query select null::uuid, null::uuid, 'conflict'::text, true;
  end if;
end;
$$;
revoke all on function public.resolve_inbound_route(uuid, text)
  from public, anon, authenticated;
grant execute on function public.resolve_inbound_route(uuid, text)
  to service_role;

drop policy if exists "Users can manage own campaigns" on public.blast_campaigns;
drop policy if exists blast_campaigns_tenant_select on public.blast_campaigns;
drop policy if exists blast_campaigns_tenant_insert on public.blast_campaigns;
drop policy if exists blast_campaigns_tenant_update on public.blast_campaigns;
drop policy if exists blast_campaigns_tenant_delete on public.blast_campaigns;
create policy blast_campaigns_tenant_select
  on public.blast_campaigns for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy blast_campaigns_tenant_insert
  on public.blast_campaigns for insert to authenticated
  with check (
    private.user_has_empresa_capability(
      (select auth.uid()), empresa_id, 'campaigns:manage'
    )
  );
create policy blast_campaigns_tenant_update
  on public.blast_campaigns for update to authenticated
  using (
    private.user_has_empresa_capability(
      (select auth.uid()), empresa_id, 'campaigns:manage'
    )
  )
  with check (
    private.user_has_empresa_capability(
      (select auth.uid()), empresa_id, 'campaigns:manage'
    )
  );
create policy blast_campaigns_tenant_delete
  on public.blast_campaigns for delete to authenticated
  using (
    private.user_has_empresa_capability(
      (select auth.uid()), empresa_id, 'campaigns:manage'
    )
  );

create or replace function public.start_blast_campaign(p_campaign_id uuid)
returns public.blast_campaigns
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  campaign_row public.blast_campaigns;
  dispatch_row public.blast_dispatch_settings;
  effective_interval integer;
  concurrent_count integer;
begin
  select * into campaign_row
  from public.blast_campaigns
  where id = p_campaign_id
  for update;

  if campaign_row.id is null
     or not private.user_has_empresa_capability(
       (select auth.uid()), campaign_row.empresa_id, 'campaigns:manage'
     ) then
    raise exception 'Campaign not found';
  end if;
  if not exists (
    select 1 from public.agents agent
    where agent.id = campaign_row.agent_id
      and agent.empresa_id = campaign_row.empresa_id
  ) then
    raise exception 'Campaign agent belongs to another operation' using errcode = '23514';
  end if;
  if campaign_row.device_id is not null and not exists (
    select 1
    from public.agent_devices binding
    join public.device_empresa_assignments assignment
      on assignment.device_id = binding.device_id
     and assignment.empresa_id = campaign_row.empresa_id
     and assignment.released_at is null
    where binding.agent_id = campaign_row.agent_id
      and binding.device_id = campaign_row.device_id
      and binding.lifecycle = 'active'
  ) then
    raise exception 'Campaign device is not an active same-tenant pool device'
      using errcode = '23514';
  end if;
  if not exists (
    select 1
    from public.agent_devices binding
    join public.device_empresa_assignments assignment
      on assignment.device_id = binding.device_id
     and assignment.empresa_id = campaign_row.empresa_id
     and assignment.released_at is null
    where binding.agent_id = campaign_row.agent_id
      and binding.lifecycle = 'active'
  ) then
    raise exception 'Campaign has no active same-tenant device pool' using errcode = '23514';
  end if;
  if campaign_row.approval_status <> 'approved' then
    raise exception 'Campaign approval is required before sending';
  end if;
  if campaign_row.status = 'completed' then
    raise exception 'Completed campaigns cannot be restarted';
  end if;
  if campaign_row.error_message like 'Cancelamento em andamento%' then
    raise exception 'Campaign cancellation is still in progress';
  end if;
  if exists (
    select 1 from public.blast_contacts
    where campaign_id = p_campaign_id and status = 'delivery_unknown'
  ) then
    raise exception 'Resolve unknown deliveries before restarting the campaign';
  end if;

  select * into dispatch_row
  from public.blast_dispatch_settings
  where empresa_id = campaign_row.empresa_id;
  effective_interval := greatest(
    coalesce(campaign_row.interval_seconds, 5),
    coalesce(dispatch_row.min_interval_seconds, 180),
    5
  );
  select count(*)::integer into concurrent_count
  from public.blast_campaigns running
  where running.empresa_id = campaign_row.empresa_id
    and running.status = 'running'
    and running.id <> campaign_row.id;
  if concurrent_count >= coalesce(dispatch_row.max_concurrent_campaigns, 1)
     and campaign_row.status <> 'running' then
    raise exception 'Limite global de campanhas simultâneas atingido';
  end if;

  with ordered_contacts as (
    select contact.id,
      row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
    from public.blast_contacts contact
    where contact.campaign_id = p_campaign_id
      and contact.status = 'pending'
  )
  update public.blast_contacts contact
  set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now()))
        + make_interval(secs => ordered_contacts.position::integer * effective_interval),
      claimed_at = null,
      claim_token = null,
      error_message = null
  from ordered_contacts
  where contact.id = ordered_contacts.id;

  update public.blast_campaigns
  set status = 'running',
      started_at = coalesce(started_at, now()),
      completed_at = null,
      error_message = null
  where id = p_campaign_id
  returning * into campaign_row;
  return campaign_row;
end;
$$;
revoke all on function public.start_blast_campaign(uuid) from public, anon;
grant execute on function public.start_blast_campaign(uuid) to authenticated;

commit;
