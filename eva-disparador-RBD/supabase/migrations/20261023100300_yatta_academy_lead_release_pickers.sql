begin;

-- Yatta Academy: seller pickers skip sellers the Academy has not released.
-- Each picker gains one filter, academy.lead_release_allowed(empresa, seller),
-- which is true while the company policy is not 'enforce' (default: no policy).
--
-- Reconstructed from the production catalog (cuzhggjtfamlhdvbzafj) on 2026-10-23
-- because the cutover SQL was applied from another machine and never committed
-- (supabase_migrations.schema_migrations has this version with empty statements).
-- Production already has this version recorded, so this file is never re-applied
-- in production. Function bodies are pg_get_functiondef output, verbatim.
--
-- Scope: private.crm_assign_online_seller_on_insert,
-- private.enforce_online_campaign_handoff, private.eva_revenda_pick_handoff_seller,
-- public.eva_crm_round_robin_assign.
--
-- Note: crm_assign_online_seller_on_insert and enforce_online_campaign_handoff
-- (and their crm_leads triggers crm_assign_online_seller_before_insert and
-- enforce_online_campaign_handoff) come from production-only migrations
-- 20260719055107 and 20260729170110 that are not in this repository. Only the
-- functions are recorded here; the triggers are intentionally not created, so
-- fresh databases keep their current crm_leads behaviour.

CREATE OR REPLACE FUNCTION private.crm_assign_online_seller_on_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private'
AS $function$
declare v_seller_id uuid;
begin
  if new.assigned_seller_id is not null then return new; end if;
  select ps.seller_id into v_seller_id
  from public.pipeline_sellers ps
  join public.seller_presence sp on sp.seller_id=ps.seller_id and sp.empresa_id=new.empresa_id
  join public.crm_empresa_members em on em.user_id=ps.seller_id and em.empresa_id=new.empresa_id and em.active
  where ps.pipeline_id=new.pipeline_id and ps.empresa_id=new.empresa_id
    and sp.status='online' and sp.last_seen_at > now() - interval '2 minutes'
    and academy.lead_release_allowed(new.empresa_id, ps.seller_id) -- Yatta Academy
  order by sp.last_assigned_at nulls first, sp.last_seen_at asc
  limit 1 for update of sp skip locked;
  if v_seller_id is not null then
    new.assigned_seller_id := v_seller_id;
    update public.seller_presence set last_assigned_at=now(),updated_at=now() where empresa_id=new.empresa_id and seller_id=v_seller_id;
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION private.enforce_online_campaign_handoff()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private'
AS $function$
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
      and academy.lead_release_allowed(new.empresa_id, seller.seller_id) -- Yatta Academy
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
    and academy.lead_release_allowed(new.empresa_id, seller.seller_id) -- Yatta Academy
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
$function$;

CREATE OR REPLACE FUNCTION private.eva_revenda_pick_handoff_seller(p_empresa_id uuid)
 RETURNS TABLE(seller_user_id uuid, queue_id uuid, business_unit_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_seller uuid; v_queue uuid; v_unit uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('revenda-handoff:'||p_empresa_id::text,0));
  select pool.member_id,pool.member_queue_id,pool.member_unit_id into v_seller,v_queue,v_unit
  from (
    select m.seller_user_id as member_id,q.id as member_queue_id,u.id as member_unit_id,
      exists(select 1 from private.eva_sales_seller_routing_presence presence
        where presence.empresa_id=p_empresa_id and presence.seller_user_id=m.seller_user_id
          and presence.status='available'
          and (presence.available_until is null or presence.available_until>now())) as present,
      cursor_row.last_assigned_at,unit_cursor.last_assigned_at as unit_last_assigned_at
    from private.eva_business_units u
    join public.commercial_team_members m on m.team_id=u.source_commercial_team_id and m.active
    join public.profiles p on p.id=m.seller_user_id and p.active
    join public.crm_empresa_members em on em.empresa_id=u.empresa_id and em.user_id=m.seller_user_id and em.active
    cross join lateral (select queue.id from public.crm_lead_intake_queues queue
      where queue.empresa_id=u.empresa_id and queue.commercial_team_id=u.source_commercial_team_id and queue.active
      order by queue.created_at,queue.id limit 1) q
    join public.crm_lead_intake_queue_members qm on qm.queue_id=q.id and qm.seller_user_id=m.seller_user_id and qm.active
    left join private.eva_revenda_handoff_cursor cursor_row
      on cursor_row.empresa_id=p_empresa_id and cursor_row.seller_user_id=m.seller_user_id
    left join private.eva_revenda_handoff_unit_cursor unit_cursor
      on unit_cursor.empresa_id=p_empresa_id and unit_cursor.business_unit_id=u.id
    where u.empresa_id=p_empresa_id and u.active and u.unit_type='franchise_external'
      and academy.lead_release_allowed(p_empresa_id, m.seller_user_id) -- Yatta Academy
      and u.commercial_model='mobimedical_revenda_20261004' and u.revenda_sales_ready
      and (select count(*) from private.eva_business_units mapped
        where mapped.empresa_id=u.empresa_id and mapped.source_commercial_team_id=u.source_commercial_team_id)=1
  ) pool
  order by pool.unit_last_assigned_at asc nulls first,pool.member_unit_id,
    pool.present desc,pool.last_assigned_at asc nulls first,pool.member_id
  limit 1;
  if v_seller is null then return; end if;
  insert into private.eva_revenda_handoff_cursor(empresa_id,seller_user_id,last_assigned_at)
  values(p_empresa_id,v_seller,clock_timestamp())
  on conflict on constraint eva_revenda_handoff_cursor_pkey do update set last_assigned_at=excluded.last_assigned_at;
  insert into private.eva_revenda_handoff_unit_cursor(empresa_id,business_unit_id,last_assigned_at)
  values(p_empresa_id,v_unit,clock_timestamp())
  on conflict on constraint eva_revenda_handoff_unit_cursor_pkey do update set last_assigned_at=excluded.last_assigned_at;
  return query select v_seller,v_queue,v_unit;
end; $function$;

CREATE OR REPLACE FUNCTION public.eva_crm_round_robin_assign(p_empresa_id uuid, p_lead_id uuid, p_product_id uuid, p_idempotency_key text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_lead public.crm_leads;
  v_product public.eva_products;
  v_last_index integer;
  v_seller_id uuid;
  v_position integer;
  v_command jsonb;
  v_key text;
begin
  if v_actor is null
     or not private.eva_is_member(p_empresa_id,v_actor)
     or not private.eva_has_capability(p_empresa_id,'sales.pipeline.manage',v_actor) then
    raise exception 'Sales pipeline management capability required' using errcode='42501';
  end if;
  if p_product_id is null then
    raise exception 'Product context is required for round-robin assignment' using errcode='22023';
  end if;
  select * into v_product
  from public.eva_products p
  where p.id=p_product_id and p.status='active' and p.sales_enabled;
  if not found then
    raise exception 'Active sellable product context required' using errcode='22023';
  end if;

  select * into v_lead
  from public.crm_leads l
  where l.id=p_lead_id and l.empresa_id=p_empresa_id and l.lifecycle_status in ('active','qualified')
  for update;
  if not found then
    raise exception 'Active CRM lead not found in the company' using errcode='22023';
  end if;
  if v_lead.assigned_seller_id is not null then
    raise exception 'Lead already has an owner; use an authorized transfer instead' using errcode='42501';
  end if;

  insert into public.pipeline_rr_state(pipeline_id,last_index,empresa_id)
  values(v_lead.pipeline_id,-1,p_empresa_id)
  on conflict(pipeline_id) do nothing;
  select last_index into v_last_index
  from public.pipeline_rr_state
  where pipeline_id=v_lead.pipeline_id and empresa_id=p_empresa_id
  for update;
  if not found then
    raise exception 'CRM round-robin state is unavailable' using errcode='55000';
  end if;

  with eligible as (
    select ps.seller_id,ps.position
    from public.pipeline_sellers ps
    join private.eva_sales_seller_profiles profile
      on profile.empresa_id=p_empresa_id
     and profile.seller_user_id=ps.seller_id
     and profile.active
    join private.eva_sales_seller_routing_presence presence
      on presence.empresa_id=p_empresa_id
     and presence.seller_user_id=ps.seller_id
     and presence.status='available'
     and (presence.available_until is null or presence.available_until>now())
    join public.eva_user_product_access product_access
      on product_access.empresa_id=p_empresa_id
     and product_access.user_id=ps.seller_id
     and product_access.product_id=p_product_id
     and product_access.access_status='enabled'
     and product_access.can_sell
     and product_access.valid_from<=now()
     and (product_access.valid_until is null or product_access.valid_until>now())
    where ps.pipeline_id=v_lead.pipeline_id
      and ps.empresa_id=p_empresa_id
      and academy.lead_release_allowed(p_empresa_id, ps.seller_id) -- Yatta Academy
      and (
        select count(*)
        from public.crm_leads open_lead
        where open_lead.empresa_id=p_empresa_id
          and open_lead.assigned_seller_id=ps.seller_id
          and open_lead.lifecycle_status in ('active','qualified')
      ) < profile.max_open_leads
      and (
        select count(*)
        from public.crm_leads new_assignment
        where new_assignment.empresa_id=p_empresa_id
          and new_assignment.assigned_seller_id=ps.seller_id
          and new_assignment.seller_assigned_at>=now()-interval '1 hour'
      ) < profile.max_new_assignments_per_hour
      and not exists(
        select 1
        from public.crm_leads overdue_lead
        where overdue_lead.empresa_id=p_empresa_id
          and overdue_lead.assigned_seller_id=ps.seller_id
          and overdue_lead.lifecycle_status in ('active','qualified')
          and overdue_lead.next_action_at is not null
          and overdue_lead.next_action_at<now()
      )
  )
  select seller_id,position into v_seller_id,v_position
  from eligible
  order by case when position>v_last_index then 0 else 1 end,position,seller_id
  limit 1;

  if v_seller_id is null then
    raise exception 'No seller meets presence, capacity, SLA, and product routing requirements' using errcode='55000';
  end if;

  v_key:=coalesce(nullif(trim(p_idempotency_key),''),'lead-round-robin:'||p_lead_id::text||':'||p_product_id::text);
  v_command:=public.eva_command_submit(
    p_empresa_id,'crm.lead.round-robin.assign','crm.lead',p_lead_id,p_product_id,
    jsonb_build_object(
      'id',p_lead_id,'title','Governed round-robin lead assignment','status','ASSIGNED',
      'ownerUserId',v_seller_id,'customerId',p_lead_id,
      'metadata',jsonb_build_object(
        'sellerUserId',v_seller_id,'position',v_position,'productId',p_product_id,
        'routingRequirements',jsonb_build_array('presence','capacity','sla','product'),
        'externalEffects',false
      )
    ),
    'BUSINESS_RULE',v_key,false
  );

  update public.crm_leads
  set assigned_seller_id=v_seller_id,
      seller_assigned_at=now(),
      lead_queue_id=null,
      routed_product_id=p_product_id,
      updated_at=now()
  where id=v_lead.id
    and empresa_id=p_empresa_id
    and assigned_seller_id is null;
  if not found then
    raise exception 'Lead assignment changed during governed routing' using errcode='40001';
  end if;
  update public.pipeline_rr_state
  set last_index=v_position
  where pipeline_id=v_lead.pipeline_id and empresa_id=p_empresa_id;
  insert into public.crm_lead_audit_events(empresa_id,lead_id,actor_user_id,source,action,metadata)
  values(
    p_empresa_id,v_lead.id,v_actor,'eva_command_bus','lead_round_robin_assigned',
    jsonb_build_object('sellerUserId',v_seller_id,'position',v_position,'productId',p_product_id,'externalEffects',false)
  );

  return jsonb_build_object(
    'command',v_command->'command','leadId',v_lead.id,'sellerUserId',v_seller_id,
    'position',v_position,'externalEffects',false
  );
end;
$function$;

-- Grants exactly as in production (create or replace keeps existing ACLs; they
-- are restated so a fresh database ends identical).
revoke all on function private.crm_assign_online_seller_on_insert() from public, anon, authenticated;
revoke all on function private.enforce_online_campaign_handoff() from public, anon, authenticated;
revoke all on function private.eva_revenda_pick_handoff_seller(uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_crm_round_robin_assign(uuid, uuid, uuid, text) from public, anon;
grant execute on function private.crm_assign_online_seller_on_insert() to service_role;
grant execute on function private.enforce_online_campaign_handoff() to service_role;
grant execute on function public.eva_crm_round_robin_assign(uuid, uuid, uuid, text) to authenticated, service_role;

commit;
