begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the DO block that looked up two real people by e-mail and one
-- real tenant and then inserted/updated their user_roles, crm_empresa_members,
-- pipeline_sellers, commercial_team_members, seller_groups,
-- seller_group_members and seller_presence rows. Those rows are production data
-- tied to real users and a real tenant and do not belong in a replay.

-- MobiMedical hybrid sales team and safe online-only AI handoff routing.
-- Supervisors may also sell, but automatic campaign handoffs are assigned only
-- while the person has a fresh online heartbeat. Otherwise the lead stays in
-- the default intake queue.

create or replace function public.crm_set_seller_presence(
  p_empresa_id uuid,
  p_status text default 'online'
)
returns void
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if auth.uid() is null then
    raise exception 'Sessao obrigatoria.' using errcode = '42501';
  end if;
  if p_status not in ('online', 'away', 'offline') then
    raise exception 'Status de presenca invalido.' using errcode = '22023';
  end if;
  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.pipeline_sellers seller
      on seller.empresa_id = member.empresa_id
     and seller.seller_id = member.user_id
    join public.pipelines pipeline
      on pipeline.id = seller.pipeline_id
     and pipeline.empresa_id = member.empresa_id
    where member.empresa_id = p_empresa_id
      and member.user_id = auth.uid()
      and member.active
  ) then
    raise exception 'Usuario nao habilitado para vender nesta operacao.' using errcode = '42501';
  end if;

  insert into public.seller_presence (empresa_id, seller_id, status, last_seen_at, updated_at)
  values (p_empresa_id, auth.uid(), p_status, now(), now())
  on conflict (empresa_id, seller_id) do update
    set status = excluded.status,
        last_seen_at = now(),
        updated_at = now();
end;
$$;

revoke all on function public.crm_set_seller_presence(uuid, text) from public, anon;
grant execute on function public.crm_set_seller_presence(uuid, text) to authenticated, service_role;

create or replace function private.enforce_online_campaign_handoff()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_seller_id uuid;
  v_queue_id uuid;
begin
  if new.routing_source is distinct from 'campaign_qualified_reply' then
    return new;
  end if;

  if new.assigned_seller_id is not null and exists (
    select 1
    from public.pipeline_sellers seller
    join public.crm_empresa_members member
      on member.empresa_id = new.empresa_id
     and member.user_id = seller.seller_id
     and member.active
    join public.commercial_team_members team_member
      on team_member.seller_user_id = seller.seller_id
     and team_member.active
    join public.commercial_teams team
      on team.id = team_member.team_id
     and team.empresa_id = new.empresa_id
     and team.active
    join public.seller_presence presence
      on presence.empresa_id = new.empresa_id
     and presence.seller_id = seller.seller_id
     and presence.status = 'online'
     and presence.last_seen_at >= now() - interval '2 minutes'
    where seller.pipeline_id = new.pipeline_id
      and seller.seller_id = new.assigned_seller_id
  ) then
    return new;
  end if;

  select seller.seller_id
  into v_seller_id
  from public.pipeline_sellers seller
  join public.crm_empresa_members member
    on member.empresa_id = new.empresa_id
   and member.user_id = seller.seller_id
   and member.active
  join public.commercial_team_members team_member
    on team_member.seller_user_id = seller.seller_id
   and team_member.active
  join public.commercial_teams team
    on team.id = team_member.team_id
   and team.empresa_id = new.empresa_id
   and team.active
  join public.seller_presence presence
    on presence.empresa_id = new.empresa_id
   and presence.seller_id = seller.seller_id
   and presence.status = 'online'
   and presence.last_seen_at >= now() - interval '2 minutes'
  join public.profiles profile
    on profile.id = seller.seller_id and profile.active
  where seller.pipeline_id = new.pipeline_id
  order by presence.last_assigned_at nulls first, seller.position, seller.seller_id
  limit 1;

  if v_seller_id is not null then
    new.assigned_seller_id := v_seller_id;
    new.lead_queue_id := null;
    new.routing_status := 'assigned';
    new.routing_due_at := null;
    update public.seller_presence
    set last_assigned_at = now(), updated_at = now()
    where empresa_id = new.empresa_id and seller_id = v_seller_id;
    return new;
  end if;

  select id into v_queue_id
  from public.crm_lead_intake_queues
  where empresa_id = new.empresa_id and is_default_inbound and active
  order by created_at
  limit 1;

  new.assigned_seller_id := null;
  new.lead_queue_id := coalesce(new.lead_queue_id, v_queue_id);
  new.routing_status := case when new.lead_queue_id is null then 'unrouted' else 'queued' end;
  new.routing_due_at := case when new.lead_queue_id is null then null else now() + interval '10 minutes' end;
  return new;
end;
$$;

drop trigger if exists enforce_online_campaign_handoff on public.crm_leads;
create trigger enforce_online_campaign_handoff
before insert or update of assigned_seller_id, pipeline_id, empresa_id, routing_source
on public.crm_leads
for each row execute function private.enforce_online_campaign_handoff();

revoke all on function private.enforce_online_campaign_handoff() from public, anon, authenticated;
grant execute on function private.enforce_online_campaign_handoff() to service_role;

create index if not exists seller_presence_online_fresh_idx
  on public.seller_presence (empresa_id, last_seen_at desc, seller_id)
  where status = 'online';

commit;
