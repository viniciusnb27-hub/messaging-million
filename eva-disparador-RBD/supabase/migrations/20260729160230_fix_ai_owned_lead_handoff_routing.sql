begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- An AI-owned lead already has conversation_id set. The previous function
-- returned that row before applying round-robin/queue routing, so a later
-- human handoff stayed unrouted. Always run the routing phase.
create or replace function public.create_crm_lead_for_transfer(_conversation_id uuid)
returns public.crm_leads
language plpgsql
security definer
set search_path = public, private
as $$
declare
  _conversation public.conversations;
  _agent public.agents;
  _existing public.crm_leads;
  _stage_id uuid;
  _seller_id uuid;
  _queue_id uuid;
  _seller_count integer;
  _next_index integer;
  _position integer;
  _phone_digits text;
  _created public.crm_leads;
begin
  select * into _conversation
  from public.conversations
  where id = _conversation_id;
  if not found then raise exception 'Conversation not found'; end if;

  select * into _agent
  from public.agents
  where id = _conversation.agent_id;
  if not found or not _agent.crm_enabled or _agent.crm_pipeline_id is null then return null; end if;

  perform pg_advisory_xact_lock(hashtextextended(_agent.crm_pipeline_id::text, 0));

  if _agent.crm_default_stage_id is not null and exists (
    select 1
    from public.pipeline_stages
    where id = _agent.crm_default_stage_id
      and pipeline_id = _agent.crm_pipeline_id
  ) then
    _stage_id := _agent.crm_default_stage_id;
  else
    select id into _stage_id
    from public.pipeline_stages
    where pipeline_id = _agent.crm_pipeline_id
    order by position, id
    limit 1;
  end if;
  if _stage_id is null then raise exception 'CRM pipeline has no stages'; end if;

  if _agent.crm_assignment = 'round_robin' then
    select count(*)
    into _seller_count
    from public.pipeline_sellers seller
    join public.crm_empresa_members company_member
      on company_member.empresa_id = _agent.empresa_id
     and company_member.user_id = seller.seller_id
     and company_member.active
    join public.commercial_team_members team_member
      on team_member.seller_user_id = seller.seller_id
     and team_member.active
    join public.commercial_teams team
      on team.id = team_member.team_id
     and team.empresa_id = _agent.empresa_id
     and team.active
    where seller.pipeline_id = _agent.crm_pipeline_id;

    if _seller_count > 0 then
      insert into public.pipeline_rr_state (pipeline_id, last_index, empresa_id)
      values (_agent.crm_pipeline_id, -1, _agent.empresa_id)
      on conflict (pipeline_id) do nothing;

      select (last_index + 1) % _seller_count
      into _next_index
      from public.pipeline_rr_state
      where pipeline_id = _agent.crm_pipeline_id
      for update;

      select seller.seller_id
      into _seller_id
      from public.pipeline_sellers seller
      join public.crm_empresa_members company_member
        on company_member.empresa_id = _agent.empresa_id
       and company_member.user_id = seller.seller_id
       and company_member.active
      join public.commercial_team_members team_member
        on team_member.seller_user_id = seller.seller_id
       and team_member.active
      join public.commercial_teams team
        on team.id = team_member.team_id
       and team.empresa_id = _agent.empresa_id
       and team.active
      where seller.pipeline_id = _agent.crm_pipeline_id
      order by seller.position, seller.seller_id
      offset _next_index
      limit 1;

      update public.pipeline_rr_state
      set last_index = _next_index
      where pipeline_id = _agent.crm_pipeline_id;
    end if;
  end if;

  if _seller_id is null then
    select queue.id
    into _queue_id
    from public.crm_lead_intake_queues queue
    where queue.empresa_id = _agent.empresa_id
      and queue.is_default_inbound
      and queue.active
    order by queue.created_at
    limit 1;
  end if;

  _phone_digits := regexp_replace(coalesce(_conversation.contact_number, ''), '\D', '', 'g');
  select lead.*
  into _existing
  from public.crm_leads lead
  left join public.crm_lead_identities identity_row
    on identity_row.lead_id = lead.id
   and identity_row.empresa_id = _agent.empresa_id
   and identity_row.kind = 'phone'
  where lead.empresa_id = _agent.empresa_id
    and lead.lifecycle_status = 'active'
    and (
      lead.conversation_id = _conversation_id
      or identity_row.canonical_value = _phone_digits
    )
  order by
    (lead.conversation_id = _conversation_id) desc,
    lead.updated_at desc,
    lead.id
  limit 1
  for update of lead;

  if _existing.id is not null then
    update public.crm_leads
    set conversation_id = coalesce(conversation_id, _conversation.id),
        pipeline_id = _agent.crm_pipeline_id,
        stage_id = _stage_id,
        assigned_seller_id = coalesce(assigned_seller_id, _seller_id),
        lead_queue_id = case
          when coalesce(assigned_seller_id, _seller_id) is not null then null
          else coalesce(lead_queue_id, _queue_id)
        end,
        routing_status = case
          when coalesce(assigned_seller_id, _seller_id) is not null then 'assigned'
          when coalesce(lead_queue_id, _queue_id) is not null then 'queued'
          else 'unrouted'
        end,
        routing_source = 'campaign_qualified_reply',
        routing_due_at = case
          when coalesce(assigned_seller_id, _seller_id) is null
            and coalesce(lead_queue_id, _queue_id) is not null
          then now() + interval '10 minutes'
          else null
        end,
        updated_at = now()
    where id = _existing.id
    returning * into _created;
    return _created;
  end if;

  select coalesce(max(position), -1) + 1
  into _position
  from public.crm_leads
  where pipeline_id = _agent.crm_pipeline_id
    and stage_id = _stage_id;

  insert into public.crm_leads (
    empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number,
    assigned_seller_id, lead_queue_id, position, routing_status, routing_source, routing_due_at
  ) values (
    _agent.empresa_id,
    _agent.crm_pipeline_id,
    _stage_id,
    _conversation.id,
    coalesce(nullif(_conversation.contact_name, ''), _conversation.contact_number),
    _conversation.contact_number,
    _seller_id,
    _queue_id,
    _position,
    case when _seller_id is not null then 'assigned'
         when _queue_id is not null then 'queued'
         else 'unrouted' end,
    'campaign_qualified_reply',
    case when _seller_id is null and _queue_id is not null
         then now() + interval '10 minutes'
         else null end
  )
  on conflict (conversation_id)
  do update set
    pipeline_id = excluded.pipeline_id,
    stage_id = excluded.stage_id,
    assigned_seller_id = coalesce(public.crm_leads.assigned_seller_id, excluded.assigned_seller_id),
    lead_queue_id = case
      when coalesce(public.crm_leads.assigned_seller_id, excluded.assigned_seller_id) is not null
      then null
      else coalesce(public.crm_leads.lead_queue_id, excluded.lead_queue_id)
    end,
    routing_status = case
      when coalesce(public.crm_leads.assigned_seller_id, excluded.assigned_seller_id) is not null
      then 'assigned'
      when coalesce(public.crm_leads.lead_queue_id, excluded.lead_queue_id) is not null
      then 'queued'
      else 'unrouted'
    end,
    routing_source = 'campaign_qualified_reply',
    updated_at = now()
  returning * into _created;

  return _created;
end;
$$;

revoke all on function public.create_crm_lead_for_transfer(uuid)
  from public, anon, authenticated;
grant execute on function public.create_crm_lead_for_transfer(uuid) to service_role;

commit;
