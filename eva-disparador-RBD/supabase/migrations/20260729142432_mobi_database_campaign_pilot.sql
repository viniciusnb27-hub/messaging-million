begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed:
-- - INSERT into public.crm_contact_preferences that backfilled an owner
--   attestation of WhatsApp consent for the leads of one real tenant (data
--   backfill tied to real leads).
-- - DO block that prepared the pilot route of one real tenant: added its
--   supervisor to a commercial team, pipeline sellers and the inbound queue,
--   activated a named agent and rewrote its agent_config messages (rows tied
--   to real users and tenants).

-- Database-backed campaigns reuse the CRM lead master.  The browser never
-- supplies executable SQL; it only chooses from the bounded source presets
-- accepted by the RPCs below.
alter table public.crm_contact_preferences
  add column if not exists evidence jsonb not null default '{}'::jsonb
    check (jsonb_typeof(evidence) = 'object'),
  add column if not exists captured_by uuid references auth.users(id) on delete set null;

alter table public.blast_campaigns
  add column if not exists source_type text not null default 'upload',
  add column if not exists source_query jsonb not null default '{}'::jsonb,
  add column if not exists source_snapshot jsonb not null default '{}'::jsonb,
  add column if not exists offered_product text,
  add column if not exists estimated_duration_seconds integer,
  add column if not exists product_key text not null default 'default';

alter table public.crm_campaign_segments
  add column if not exists product_key text not null default 'default';
alter table public.crm_campaign_snapshots
  add column if not exists product_key text not null default 'default',
  add column if not exists finalized_at timestamptz,
  add column if not exists content_hash text;
alter table public.crm_campaign_snapshot_recipients
  add column if not exists product_key text not null default 'default',
  add column if not exists contact_key text;
alter table public.blast_contacts
  add column if not exists source_system text,
  add column if not exists source_lead_id bigint,
  add column if not exists source_cnpj_digits text,
  add column if not exists source_person_type text not null default 'pf',
  add column if not exists destination_hash text;

alter table public.crm_leads
  add column if not exists routing_status text not null default 'unrouted'
    check (routing_status in ('unrouted', 'assigned', 'queued', 'claimed', 'overdue')),
  add column if not exists routing_source text,
  add column if not exists routing_due_at timestamptz;
create index if not exists crm_leads_routing_sla_idx
  on public.crm_leads (empresa_id, routing_status, routing_due_at)
  where routing_status in ('queued', 'overdue');

create or replace function public.preview_crm_whatsapp_audience(
  p_empresa_id uuid,
  p_source text default 'cofre_ifood_curitiba_pilot',
  p_city text default 'Curitiba',
  p_limit integer default 20
)
returns table (
  lead_id uuid,
  contact_name text,
  phone_masked text,
  source text,
  city text,
  consent_source text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not private.crm_can_manage_empresa(p_empresa_id) then
    raise exception 'Campaign audience access is not allowed' using errcode = '42501';
  end if;
  if p_source <> 'cofre_ifood_curitiba_pilot' then
    raise exception 'Unsupported campaign source' using errcode = '22023';
  end if;
  if p_limit not between 1 and 1000 then
    raise exception 'Audience limit must be between 1 and 1000' using errcode = '22023';
  end if;

  return query
  select
    lead.id,
    lead.contact_name,
    '•••••••••' || right(phone.canonical_value, 4),
    origin.source,
    origin.attribution ->> 'city',
    preference.source
  from public.crm_leads lead
  join lateral (
    select identity_row.canonical_value
    from public.crm_lead_identities identity_row
    where identity_row.empresa_id = lead.empresa_id
      and identity_row.lead_id = lead.id
      and identity_row.kind = 'phone'
    order by identity_row.verified_at desc nulls last, identity_row.last_seen_at desc
    limit 1
  ) phone on true
  join lateral (
    select origin_row.source, origin_row.external_id, origin_row.attribution, origin_row.last_seen_at
    from public.crm_lead_origins origin_row
    where origin_row.empresa_id = lead.empresa_id
      and origin_row.lead_id = lead.id
      and origin_row.source = p_source
    order by origin_row.last_seen_at desc
    limit 1
  ) origin on true
  join public.crm_contact_preferences preference
    on preference.empresa_id = lead.empresa_id
   and preference.lead_id = lead.id
   and preference.channel = 'whatsapp'
   and preference.preference = 'opted_in'
   and preference.legal_basis = 'consent'
  where lead.empresa_id = p_empresa_id
    and lead.lifecycle_status = 'active'
    and (p_city is null or lower(origin.attribution ->> 'city') = lower(p_city))
    and length(regexp_replace(phone.canonical_value, '\D', '', 'g')) between 12 and 13
    and not exists (
      select 1
      from public.crm_contact_suppressions suppression
      where suppression.empresa_id = lead.empresa_id
        and suppression.active
        and suppression.channel in ('all', 'whatsapp')
        and (
          suppression.lead_id = lead.id
          or suppression.destination_hash = encode(
            extensions.digest(regexp_replace(phone.canonical_value, '\D', '', 'g'), 'sha256'),
            'hex'
          )
        )
    )
    and not exists (
      select 1
      from public.blast_contacts previous_contact
      join public.blast_campaigns previous_campaign on previous_campaign.id = previous_contact.campaign_id
      where previous_campaign.empresa_id = lead.empresa_id
        and previous_contact.status in ('sent', 'replied', 'delivery_unknown')
        and regexp_replace(previous_contact.phone, '\D', '', 'g')
          = regexp_replace(phone.canonical_value, '\D', '', 'g')
    )
  order by lead.created_at, lead.id
  limit p_limit;
end;
$$;

revoke all on function public.preview_crm_whatsapp_audience(uuid, text, text, integer)
  from public, anon;
grant execute on function public.preview_crm_whatsapp_audience(uuid, text, text, integer)
  to authenticated, service_role;

create or replace function public.create_crm_whatsapp_campaign_from_leads(
  p_empresa_id uuid,
  p_name text,
  p_agent_id uuid,
  p_source text default 'cofre_ifood_curitiba_pilot',
  p_city text default 'Curitiba',
  p_limit integer default 20,
  p_batch_size integer default 5,
  p_interval_seconds integer default 90,
  p_scheduled_at timestamptz default null,
  p_offered_product text default 'Telemedicina empresarial'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_agent public.agents;
  v_device_id uuid;
  v_segment_id uuid;
  v_campaign_id uuid;
  v_snapshot_id uuid;
  v_recipient_count integer;
begin
  if v_user_id is null or not private.crm_can_manage_empresa(p_empresa_id) then
    raise exception 'Campaign creation is not allowed' using errcode = '42501';
  end if;
  if p_source <> 'cofre_ifood_curitiba_pilot' then
    raise exception 'Unsupported campaign source' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_name, ''))) not between 3 and 160 then
    raise exception 'Campaign name must contain between 3 and 160 characters' using errcode = '22023';
  end if;
  if p_limit not between 1 and 1000 then
    raise exception 'Audience limit must be between 1 and 1000' using errcode = '22023';
  end if;
  if p_batch_size not between 1 and 50 or p_interval_seconds not between 5 and 3600 then
    raise exception 'Invalid campaign cadence' using errcode = '22023';
  end if;

  select agent.*
  into v_agent
  from public.agents agent
  where agent.id = p_agent_id
    and agent.empresa_id = p_empresa_id
    and agent.type = 'prospecting'
    and agent.status = 'active';
  if v_agent.id is null then
    raise exception 'An active prospecting agent is required' using errcode = 'P0002';
  end if;

  select device.id
  into v_device_id
  from public.agent_devices binding
  join public.devices device on device.id = binding.device_id
  where binding.agent_id = p_agent_id
    and device.status = 'connected'
  order by binding.weight desc, device.health_score desc nulls last, device.id
  limit 1;
  if v_device_id is null then
    raise exception 'The prospecting agent has no connected device' using errcode = 'P0002';
  end if;

  insert into public.crm_campaign_segments (
    empresa_id, name, description, channel, filters, source_kind, product_key, created_by
  ) values (
    p_empresa_id,
    btrim(p_name) || ' — público',
    'Público consentido selecionado do CRM mestre de leads.',
    'whatsapp',
    jsonb_build_object(
      'source', p_source,
      'city', p_city,
      'active_only', true,
      'consent', 'opted_in',
      'exclude_previously_contacted', true,
      'limit', p_limit
    ),
    'crm',
    'mobi_telemedicina_empresarial',
    v_user_id
  )
  returning id into v_segment_id;

  insert into public.blast_campaigns (
    agent_id, user_id, empresa_id, name, status, total_contacts,
    batch_size, interval_seconds, scheduled_at, device_id, segment_id,
    approval_status, source_type, source_query, source_snapshot,
    offered_product, product_key
  ) values (
    p_agent_id, v_user_id, p_empresa_id, btrim(p_name), 'pending', 0,
    p_batch_size, p_interval_seconds, p_scheduled_at, v_device_id, v_segment_id,
    'draft', 'eva_leads_ifood',
    jsonb_build_object('source', p_source, 'city', p_city, 'limit', p_limit),
    '{}'::jsonb, nullif(btrim(p_offered_product), ''),
    'mobi_telemedicina_empresarial'
  )
  returning id into v_campaign_id;

  insert into public.crm_campaign_snapshots (
    empresa_id, segment_id, campaign_kind, campaign_id, captured_by,
    filters, product_key
  ) values (
    p_empresa_id, v_segment_id, 'whatsapp', v_campaign_id, v_user_id,
    jsonb_build_object(
      'source', p_source,
      'city', p_city,
      'active_only', true,
      'consent', 'opted_in',
      'exclude_previously_contacted', true,
      'limit', p_limit
    ),
    'mobi_telemedicina_empresarial'
  )
  returning id into v_snapshot_id;

  with eligible as materialized (
    select
      lead.id as lead_id,
      lead.contact_name,
      regexp_replace(phone.canonical_value, '\D', '', 'g') as phone_digits,
      origin.source,
      origin.external_id,
      origin.attribution,
      origin.last_seen_at
    from public.crm_leads lead
    join lateral (
      select identity_row.canonical_value
      from public.crm_lead_identities identity_row
      where identity_row.empresa_id = lead.empresa_id
        and identity_row.lead_id = lead.id
        and identity_row.kind = 'phone'
      order by identity_row.verified_at desc nulls last, identity_row.last_seen_at desc
      limit 1
    ) phone on true
    join lateral (
      select origin_row.source, origin_row.external_id, origin_row.attribution, origin_row.last_seen_at
      from public.crm_lead_origins origin_row
      where origin_row.empresa_id = lead.empresa_id
        and origin_row.lead_id = lead.id
        and origin_row.source = p_source
      order by origin_row.last_seen_at desc
      limit 1
    ) origin on true
    join public.crm_contact_preferences preference
      on preference.empresa_id = lead.empresa_id
     and preference.lead_id = lead.id
     and preference.channel = 'whatsapp'
     and preference.preference = 'opted_in'
     and preference.legal_basis = 'consent'
    where lead.empresa_id = p_empresa_id
      and lead.lifecycle_status = 'active'
      and (p_city is null or lower(origin.attribution ->> 'city') = lower(p_city))
      and length(regexp_replace(phone.canonical_value, '\D', '', 'g')) between 12 and 13
      and not exists (
        select 1
        from public.crm_contact_suppressions suppression
        where suppression.empresa_id = lead.empresa_id
          and suppression.active
          and suppression.channel in ('all', 'whatsapp')
          and (
            suppression.lead_id = lead.id
            or suppression.destination_hash = encode(
              extensions.digest(regexp_replace(phone.canonical_value, '\D', '', 'g'), 'sha256'),
              'hex'
            )
          )
      )
      and not exists (
        select 1
        from public.blast_contacts previous_contact
        join public.blast_campaigns previous_campaign on previous_campaign.id = previous_contact.campaign_id
        where previous_campaign.empresa_id = lead.empresa_id
          and previous_contact.status in ('sent', 'replied', 'delivery_unknown')
          and regexp_replace(previous_contact.phone, '\D', '', 'g')
            = regexp_replace(phone.canonical_value, '\D', '', 'g')
      )
    order by lead.created_at, lead.id
    limit p_limit
  )
  insert into public.crm_campaign_snapshot_recipients (
    snapshot_id, empresa_id, lead_id, channel, destination,
    destination_normalized, destination_hash, source_lead_ref,
    source_updated_at, product_key, contact_key
  )
  select
    v_snapshot_id,
    p_empresa_id,
    eligible.lead_id,
    'whatsapp',
    eligible.phone_digits || '@s.whatsapp.net',
    eligible.phone_digits,
    encode(extensions.digest(eligible.phone_digits, 'sha256'), 'hex'),
    coalesce(eligible.external_id, eligible.attribution ->> 'cofreLeadId'),
    eligible.last_seen_at,
    'mobi_telemedicina_empresarial',
    encode(extensions.digest(eligible.phone_digits, 'sha256'), 'hex')
  from eligible;

  get diagnostics v_recipient_count = row_count;
  if v_recipient_count = 0 then
    raise exception 'No eligible consented recipients were found' using errcode = 'P0002';
  end if;

  update public.crm_campaign_snapshots snapshot
  set recipient_count = v_recipient_count,
      content_hash = (
        select encode(
          extensions.digest(
            coalesce(
              string_agg(
                concat_ws(
                  ':',
                  recipient.product_key,
                  recipient.lead_id::text,
                  recipient.channel,
                  recipient.contact_key
                ),
                '|' order by recipient.product_key, recipient.lead_id, recipient.channel, recipient.contact_key
              ),
              ''
            ),
            'sha256'
          ),
          'hex'
        )
        from public.crm_campaign_snapshot_recipients recipient
        where recipient.snapshot_id = v_snapshot_id
      ),
      finalized_at = now()
  where snapshot.id = v_snapshot_id;

  insert into public.blast_contacts (
    campaign_id, phone, name, custom_vars, lead_id, snapshot_recipient_id,
    source_system, source_lead_id, source_person_type, destination_hash
  )
  select
    v_campaign_id,
    recipient.destination,
    lead.contact_name,
    jsonb_build_object(
      'origem', p_source,
      'cidade', p_city,
      'oferta', p_offered_product
    ),
    recipient.lead_id,
    recipient.id,
    'eva_leads_ifood',
    case
      when recipient.source_lead_ref ~ '^[0-9]+$' then recipient.source_lead_ref::bigint
      else null
    end,
    'pj',
    recipient.destination_hash
  from public.crm_campaign_snapshot_recipients recipient
  join public.crm_leads lead on lead.id = recipient.lead_id
  where recipient.snapshot_id = v_snapshot_id;

  update public.blast_campaigns
  set total_contacts = v_recipient_count,
      snapshot_id = v_snapshot_id,
      source_snapshot = jsonb_build_object(
        'snapshot_id', v_snapshot_id,
        'recipient_count', v_recipient_count,
        'captured_at', now(),
        'immutable', true
      ),
      estimated_duration_seconds = greatest(v_recipient_count - 1, 0) * p_interval_seconds
  where id = v_campaign_id;

  return jsonb_build_object(
    'campaign_id', v_campaign_id,
    'segment_id', v_segment_id,
    'snapshot_id', v_snapshot_id,
    'recipient_count', v_recipient_count,
    'approval_status', 'draft',
    'status', 'pending'
  );
end;
$$;

revoke all on function public.create_crm_whatsapp_campaign_from_leads(
  uuid, text, uuid, text, text, integer, integer, integer, timestamptz, text
) from public, anon;
grant execute on function public.create_crm_whatsapp_campaign_from_leads(
  uuid, text, uuid, text, text, integer, integer, integer, timestamptz, text
) to authenticated, service_role;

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
  select * into _existing
  from public.crm_leads
  where conversation_id = _conversation_id;
  if found then return _existing; end if;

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
  from public.crm_lead_identities identity_row
  join public.crm_leads lead on lead.id = identity_row.lead_id
  where identity_row.empresa_id = _agent.empresa_id
    and identity_row.kind = 'phone'
    and identity_row.canonical_value = _phone_digits
    and lead.lifecycle_status = 'active'
  order by lead.updated_at desc, lead.id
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
  do update set conversation_id = excluded.conversation_id
  returning * into _created;

  return _created;
end;
$$;

revoke all on function public.create_crm_lead_for_transfer(uuid) from public, anon;
grant execute on function public.create_crm_lead_for_transfer(uuid) to authenticated, service_role;

commit;
