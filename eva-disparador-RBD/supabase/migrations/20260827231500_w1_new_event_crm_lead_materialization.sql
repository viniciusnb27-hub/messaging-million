-- W1: version the previously remote-only CRM materializer and expose one
-- explicit, service-role-only seam for *new inbound message events*.  This is
-- deliberately not a trigger: historical conversations/messages remain
-- untouched until a versioned runtime submits a newly persisted event.

create or replace function public.ensure_crm_lead_for_ai(_conversation_id uuid)
returns public.crm_leads
language plpgsql
security definer
set search_path = public, private
as $$
declare
  conversation_row public.conversations;
  agent_row public.agents;
  existing_lead public.crm_leads;
  v_stage_id uuid;
  position_value integer;
  phone_digits text;
  saved_lead public.crm_leads;
begin
  select * into existing_lead
  from public.crm_leads
  where conversation_id = _conversation_id;
  if found then return existing_lead; end if;

  select * into conversation_row
  from public.conversations
  where id = _conversation_id;
  if not found then raise exception 'Conversation not found'; end if;

  select * into agent_row
  from public.agents
  where id = conversation_row.agent_id;
  if not found or not agent_row.crm_enabled or agent_row.crm_pipeline_id is null then
    return null;
  end if;

  if agent_row.crm_default_stage_id is not null and exists (
    select 1 from public.pipeline_stages
    where id = agent_row.crm_default_stage_id
      and pipeline_id = agent_row.crm_pipeline_id
  ) then
    v_stage_id := agent_row.crm_default_stage_id;
  else
    select id into v_stage_id
    from public.pipeline_stages
    where pipeline_id = agent_row.crm_pipeline_id
    order by position, id
    limit 1;
  end if;
  if v_stage_id is null then raise exception 'CRM pipeline has no stages'; end if;

  phone_digits := regexp_replace(coalesce(conversation_row.contact_number, ''), '\\D', '', 'g');
  select lead.*
  into existing_lead
  from public.crm_lead_identities identity_row
  join public.crm_leads lead on lead.id = identity_row.lead_id
  where identity_row.empresa_id = agent_row.empresa_id
    and identity_row.kind = 'phone'
    and identity_row.canonical_value = phone_digits
    and lead.lifecycle_status = 'active'
  order by lead.updated_at desc, lead.id
  limit 1
  for update of lead;

  if existing_lead.id is not null then
    update public.crm_leads
    set conversation_id = coalesce(conversation_id, conversation_row.id),
        pipeline_id = agent_row.crm_pipeline_id,
        stage_id = v_stage_id,
        routing_status = case
          when assigned_seller_id is not null then 'assigned'
          when lead_queue_id is not null then 'queued'
          else 'unrouted'
        end,
        routing_source = case
          when assigned_seller_id is null and lead_queue_id is null then 'ai_outbound_active'
          else routing_source
        end,
        routing_due_at = case
          when assigned_seller_id is null and lead_queue_id is null then null
          else routing_due_at
        end,
        updated_at = now()
    where id = existing_lead.id
    returning * into saved_lead;
    return saved_lead;
  end if;

  select coalesce(max(position), -1) + 1
  into position_value
  from public.crm_leads
  where pipeline_id = agent_row.crm_pipeline_id
    and stage_id = v_stage_id;

  insert into public.crm_leads (
    empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number,
    position, routing_status, routing_source
  ) values (
    agent_row.empresa_id,
    agent_row.crm_pipeline_id,
    v_stage_id,
    conversation_row.id,
    coalesce(nullif(conversation_row.contact_name, ''), conversation_row.contact_number),
    conversation_row.contact_number,
    position_value,
    'unrouted',
    'ai_outbound_active'
  )
  on conflict (conversation_id)
  do update set updated_at = now()
  returning * into saved_lead;

  return saved_lead;
end;
$$;

revoke all on function public.ensure_crm_lead_for_ai(uuid) from public, anon, authenticated;
grant execute on function public.ensure_crm_lead_for_ai(uuid) to service_role;

-- A materialization is an observation, never a pipeline-transition action.
-- The existing lead trigger stays authoritative for deliberate stage changes;
-- this narrowly scoped transaction-local guard prevents an initial/read-model
-- projection from enqueuing an agent handoff.
do $$
begin
  -- The production baseline owns this trigger and both of its supporting
  -- tables. Some narrow CI schemas intentionally omit the handoff substrate;
  -- do not make the new-lead projection migration depend on that optional
  -- test fixture. On a complete runtime, replace the authoritative function
  -- with the same body plus the transaction-local W1 no-handoff guard.
  if to_regclass('public.agent_links') is not null
    and to_regclass('public.agent_handoff_jobs') is not null then
    execute $function$
      create or replace function private.enqueue_pipeline_agent_handoff()
      returns trigger
      language plpgsql
      security definer
      set search_path = pg_catalog, public, private
      as $body$
      declare
        v_link record;
        v_conversation public.conversations;
      begin
        if current_setting('eva.crm_lead_materialization_no_handoff', true) = 'true' then
          return new;
        end if;

        if new.conversation_id is null
          or (tg_op = 'UPDATE' and new.stage_id is not distinct from old.stage_id) then
          return new;
        end if;

        select * into v_link
        from public.agent_links link
        where link.empresa_id = new.empresa_id
          and link.pipeline_stage_id = new.stage_id
          and link.enabled
        limit 1;
        if not found then return new; end if;

        select * into v_conversation
        from public.conversations conversation
        where conversation.id = new.conversation_id
          and conversation.empresa_id = new.empresa_id;
        if not found or v_conversation.handoff_count >= 5 then return new; end if;

        insert into public.agent_handoff_jobs (
          empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count,
          trigger_source, lead_id, pipeline_stage_id, stage_entered_at, precedence
        ) values (
          new.empresa_id, v_conversation.id, v_conversation.agent_id, v_link.target_agent_id,
          v_conversation.handoff_count + 1, 'pipeline_stage', new.id, new.stage_id,
          coalesce(new.updated_at, now()), 100
        ) on conflict (lead_id, pipeline_stage_id, stage_entered_at)
          where trigger_source = 'pipeline_stage' do nothing;
        return new;
      end;
      $body$;
    $function$;
  end if;
end;
$$;

create table if not exists private.eva_crm_lead_materialization_cutover (
  singleton boolean primary key default true check (singleton),
  new_event_not_before timestamptz not null,
  created_at timestamptz not null default now()
);

insert into private.eva_crm_lead_materialization_cutover (singleton, new_event_not_before)
values (true, clock_timestamp())
on conflict (singleton) do nothing;

create table if not exists private.eva_crm_lead_materialization_events (
  message_id uuid primary key references public.messages(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  lead_id uuid references public.crm_leads(id) on delete restrict,
  outcome text not null check (outcome in ('materialized', 'not_eligible')),
  materialized_at timestamptz not null default now()
);

create index if not exists eva_crm_lead_materialization_events_empresa_created_idx
  on private.eva_crm_lead_materialization_events (empresa_id, materialized_at desc);

revoke all on table private.eva_crm_lead_materialization_cutover from public, anon, authenticated;
revoke all on table private.eva_crm_lead_materialization_events from public, anon, authenticated;
grant select, insert, update, delete on table private.eva_crm_lead_materialization_cutover to service_role;
grant select, insert, update, delete on table private.eva_crm_lead_materialization_events to service_role;

create or replace function public.eva_crm_materialize_lead_for_new_message(p_message_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_message public.messages;
  v_conversation public.conversations;
  v_cutover_at timestamptz;
  v_existing private.eva_crm_lead_materialization_events;
  v_lead public.crm_leads;
begin
  if p_message_id is null then
    raise exception using errcode = '22023', message = 'message id is required';
  end if;

  -- Serialize retries for the exact event before any CRM write/trigger can run.
  perform pg_advisory_xact_lock(hashtextextended(p_message_id::text, 0));

  select * into v_existing
  from private.eva_crm_lead_materialization_events
  where message_id = p_message_id;
  if found then
    return v_existing.lead_id;
  end if;

  select * into v_message from public.messages where id = p_message_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'message not found';
  end if;
  if v_message.role <> 'user'::public.message_role then
    raise exception using errcode = '22023', message = 'only inbound user messages can materialize a CRM lead';
  end if;

  select new_event_not_before into v_cutover_at
  from private.eva_crm_lead_materialization_cutover
  where singleton;
  if v_cutover_at is null or v_message.created_at < v_cutover_at then
    raise exception using errcode = '22023', message = 'message predates CRM lead materialization cutover';
  end if;

  select * into v_conversation
  from public.conversations
  where id = v_message.conversation_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'conversation not found';
  end if;

  -- This setting is local to the transaction and read only by the existing
  -- stage-to-agent-handoff trigger; no global trigger behavior is changed.
  perform set_config('eva.crm_lead_materialization_no_handoff', 'true', true);
  select * into v_lead
  from public.ensure_crm_lead_for_ai(v_conversation.id);

  insert into private.eva_crm_lead_materialization_events (
    message_id, empresa_id, conversation_id, lead_id, outcome
  ) values (
    v_message.id,
    v_conversation.empresa_id,
    v_conversation.id,
    v_lead.id,
    case when v_lead.id is null then 'not_eligible' else 'materialized' end
  );

  return v_lead.id;
end;
$$;

revoke all on function public.eva_crm_materialize_lead_for_new_message(uuid)
  from public, anon, authenticated;
grant execute on function public.eva_crm_materialize_lead_for_new_message(uuid) to service_role;
