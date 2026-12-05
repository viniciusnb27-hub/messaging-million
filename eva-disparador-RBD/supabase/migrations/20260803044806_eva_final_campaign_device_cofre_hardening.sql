begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final P1 hardening after 20260803041538.  This migration intentionally
-- leaves `agent-media` public: WhatsApp workers need public retrieval URLs.
-- Objects are therefore unguessable, client-validated and never treated as
-- confidential; Portal logout cannot revoke a public download.
-- The operation selector already understands the unified EVA roles, but the
-- original membership CHECK still accepted only the four legacy values.  A
-- sales manager therefore could never receive the campaigns:manage capability
-- mapped below.  Expand the existing constraint as a strict superset so
-- current memberships remain valid and the canonical roles can be assigned.
alter table public.crm_empresa_members
  drop constraint if exists crm_empresa_members_role_check;
alter table public.crm_empresa_members
  add constraint crm_empresa_members_role_check check (role in (
    'admin', 'c_level', 'sales_manager', 'franchise_manager', 'supervisor',
    'operator', 'seller', 'campaign_approver', 'client'
  ));

create or replace function private.eva_assert_empresa_capability(p_empresa_id uuid, p_capability text default 'campaigns:manage')
returns void language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_role text := coalesce(auth.jwt() ->> 'role', '');
begin
  -- Direct pg_cron/maintenance transactions use a postgres session and carry
  -- no JWT. Browser requests always arrive through authenticator and cannot
  -- use this escape hatch; anon remains denied below.
  if v_role = 'service_role'
     or (v_role = '' and session_user in ('postgres', 'supabase_admin')) then return; end if;
  if auth.uid() is null
     or not exists (select 1 from public.crm_empresas where id = p_empresa_id and active)
     or not private.user_has_empresa_capability(auth.uid(), p_empresa_id, p_capability) then
    raise exception 'campaign capability denied' using errcode = '42501';
  end if;
end $$;
revoke all on function private.eva_assert_empresa_capability(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_assert_empresa_capability(uuid, text) to service_role;

-- Campaign review is a separate duty from campaign creation/execution.  Keep
-- the legacy campaign_approver role narrowly scoped instead of granting it the
-- broader campaigns:manage capability merely to satisfy the mutation guard.
create or replace function private.eva_can_review_campaign(p_empresa_id uuid)
returns boolean language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare
  v_role text := coalesce(auth.jwt() ->> 'role', '');
  v_user_id uuid := auth.uid();
begin
  if v_role = 'service_role'
     or (v_role = '' and session_user in ('postgres', 'supabase_admin')) then
    return true;
  end if;
  return v_user_id is not null
    and private.eva_profile_is_active(v_user_id)
    and exists (
      select 1
      from public.crm_empresa_members member
      join public.crm_empresas empresa
        on empresa.id = member.empresa_id and empresa.active
      where member.empresa_id = p_empresa_id
        and member.user_id = v_user_id
        and member.active
        and member.role in ('admin', 'campaign_approver')
    );
end $$;
revoke all on function private.eva_can_review_campaign(uuid)
  from public, anon, authenticated;
grant execute on function private.eva_can_review_campaign(uuid) to service_role;

-- Existing review_campaign_approval() remains the public API, but its legacy
-- predicate now delegates to the active-profile, active-tenant review duty.
create or replace function private.crm_can_approve_campaign(p_empresa_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, private as $$
  select private.eva_can_review_campaign(p_empresa_id);
$$;
revoke all on function private.crm_can_approve_campaign(uuid) from public, anon;
grant execute on function private.crm_can_approve_campaign(uuid)
  to authenticated, service_role;

create or replace function private.eva_guard_campaign_mutation()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_empresa_id uuid;
begin
  if tg_table_name in ('blast_campaigns','email_campaigns') then
    v_empresa_id := coalesce(new.empresa_id, old.empresa_id);
  elsif tg_table_name = 'blast_contacts' then
    select empresa_id into v_empresa_id from public.blast_campaigns where id = coalesce(new.campaign_id, old.campaign_id);
  elsif tg_table_name = 'email_delivery_outbox' then
    select campaign.empresa_id into v_empresa_id from public.email_campaigns campaign where campaign.id = coalesce(new.campaign_id, old.campaign_id);
  elsif tg_table_name = 'crm_campaign_approvals' then
    v_empresa_id := coalesce(new.empresa_id, old.empresa_id);
  end if;

  -- A reviewer may change only the approval decision fields on the campaign.
  -- Any status, audience, scheduling or delivery mutation still falls through
  -- to campaigns:manage below.
  if tg_op = 'UPDATE'
     and tg_table_name in ('blast_campaigns', 'email_campaigns') then
    if new.approval_status is distinct from old.approval_status
       and new.approval_status in ('approved', 'rejected', 'revoked') then
      if (
           (new.approval_status in ('approved', 'rejected') and old.approval_status = 'requested')
           or (new.approval_status = 'revoked' and old.approval_status = 'approved')
         )
         and (
           (new.approval_status = 'approved'
             and new.approved_by is not distinct from auth.uid()
             and new.approved_at is not null)
           or (new.approval_status in ('rejected', 'revoked')
             and new.approved_by is null and new.approved_at is null)
         )
         and (to_jsonb(new) - array['approval_status','approved_at','approved_by','updated_at']::text[])
           = (to_jsonb(old) - array['approval_status','approved_at','approved_by','updated_at']::text[])
         and exists (
           select 1
           from public.crm_campaign_approvals approval
           where approval.empresa_id = v_empresa_id
             and approval.campaign_id = new.id
             and approval.campaign_kind = case
               when tg_table_name = 'blast_campaigns' then 'whatsapp'
               else 'email'
             end
             and approval.status = case
               when new.approval_status = 'revoked' then 'approved'
               else 'requested'
             end
         )
         and private.eva_can_review_campaign(v_empresa_id) then
        return new;
      end if;
      raise exception 'campaign review authorization denied' using errcode = '42501';
    end if;
  end if;

  -- The approval journal follows the same separation of duties.  Identity and
  -- request fields are immutable during a review; only the decision payload may
  -- change, and its campaign must belong to the recorded empresa.
  if tg_op in ('INSERT', 'UPDATE')
     and tg_table_name = 'crm_campaign_approvals' then
    if new.status in ('approved', 'rejected', 'revoked') then
      if tg_op = 'UPDATE'
         and (
           (new.status in ('approved', 'rejected') and old.status = 'requested')
           or (new.status = 'revoked' and old.status = 'approved')
         )
         and new.reviewed_by is not distinct from auth.uid()
         and new.reviewed_at is not null
         and (
           (new.campaign_kind = 'whatsapp' and exists (
             select 1 from public.blast_campaigns campaign
             where campaign.id = new.campaign_id and campaign.empresa_id = new.empresa_id
           ))
           or (new.campaign_kind = 'email' and exists (
             select 1 from public.email_campaigns campaign
             where campaign.id = new.campaign_id and campaign.empresa_id = new.empresa_id
           ))
         )
         and new.empresa_id is not distinct from old.empresa_id
         and new.campaign_kind is not distinct from old.campaign_kind
         and new.campaign_id is not distinct from old.campaign_id
         and new.requested_by is not distinct from old.requested_by
         and new.requested_at is not distinct from old.requested_at
         and new.created_at is not distinct from old.created_at
         and private.eva_can_review_campaign(v_empresa_id) then
        return new;
      end if;
      raise exception 'campaign review authorization denied' using errcode = '42501';
    end if;
  end if;

  perform private.eva_assert_empresa_capability(v_empresa_id, 'campaigns:manage');
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

drop trigger if exists eva_guard_campaign_mutation on public.blast_campaigns;
create trigger eva_guard_campaign_mutation before insert or update or delete on public.blast_campaigns for each row execute function private.eva_guard_campaign_mutation();
drop trigger if exists eva_guard_campaign_mutation on public.blast_contacts;
create trigger eva_guard_campaign_mutation before insert or update or delete on public.blast_contacts for each row execute function private.eva_guard_campaign_mutation();
drop trigger if exists eva_guard_campaign_mutation on public.email_campaigns;
create trigger eva_guard_campaign_mutation before insert or update or delete on public.email_campaigns for each row execute function private.eva_guard_campaign_mutation();
drop trigger if exists eva_guard_campaign_mutation on public.email_delivery_outbox;
create trigger eva_guard_campaign_mutation before insert or update or delete on public.email_delivery_outbox for each row execute function private.eva_guard_campaign_mutation();
drop trigger if exists eva_guard_campaign_mutation on public.crm_campaign_approvals;
create trigger eva_guard_campaign_mutation before insert or update or delete on public.crm_campaign_approvals for each row execute function private.eva_guard_campaign_mutation();

-- Browser reads never include pairing secrets. Pairing continues only through
-- capability-checked Edge functions using service credentials.
revoke select on public.devices from authenticated;
-- The historical browser grant is column-level, so a table-level REVOKE alone
-- does not remove these two credentials.
revoke select (qr_code, pair_code) on public.devices from authenticated;
grant select (id, user_id, name, provider, instance_name, phone_number, status,
  last_connected_at, created_at, health_score, failure_streak, provider_state,
  last_health_check_at, last_error_code, circuit_open_until) on public.devices to authenticated;
revoke all on function public.crm_account_access_devices(uuid) from authenticated;

create or replace function public.crm_assign_lead_to_seller(p_lead_id uuid, p_seller_id uuid)
returns uuid language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_lead public.crm_leads; v_before uuid;
begin
  select * into v_lead from public.crm_leads where id = p_lead_id for update;
  if not found then raise exception 'Lead não encontrado.' using errcode = 'P0002'; end if;
  perform private.eva_assert_empresa_capability(v_lead.empresa_id, 'campaigns:manage');
  if not exists (select 1 from public.pipeline_sellers ps join public.crm_empresa_members em on em.user_id=ps.seller_id and em.empresa_id=v_lead.empresa_id and em.active where ps.pipeline_id=v_lead.pipeline_id and ps.seller_id=p_seller_id and ps.empresa_id=v_lead.empresa_id) then raise exception 'Vendedor não habilitado neste pipeline.' using errcode='42501'; end if;
  v_before:=v_lead.assigned_seller_id;
  update public.crm_leads set assigned_seller_id=p_seller_id where id=p_lead_id;
  insert into public.crm_lead_audit_events (empresa_id,lead_id,actor_user_id,source,action,metadata) values (v_lead.empresa_id,p_lead_id,auth.uid(),'crm_master','seller_assigned',jsonb_build_object('previous_seller_id',v_before,'seller_id',p_seller_id));
  return p_seller_id;
end $$;
revoke all on function public.crm_assign_lead_to_seller(uuid, uuid) from public, anon;
grant execute on function public.crm_assign_lead_to_seller(uuid, uuid) to authenticated, service_role;

create or replace function public.retry_agent_message_job(p_job_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_empresa_id uuid; v_device_id uuid;
begin
  select agent.empresa_id, job.device_id into v_empresa_id, v_device_id
  from public.agent_message_jobs job join public.agents agent on agent.id = job.agent_id
  where job.id = p_job_id for update;
  if v_empresa_id is null then raise exception 'Job not found' using errcode='P0002'; end if;
  perform private.eva_assert_empresa_capability(v_empresa_id, 'agents:manage');
  if v_device_id is not null then perform private.eva_assert_empresa_capability(v_empresa_id, 'devices:manage'); end if;
  update public.agent_message_jobs set status='pending',attempt_count=0,next_attempt_at=now(),claimed_at=null,claim_token=null,safe_error=null,error_category=null,updated_at=now() where id=p_job_id and status='failed';
  if not found then raise exception 'Job is not retryable'; end if;
end $$;
revoke all on function public.retry_agent_message_job(uuid) from public, anon;
grant execute on function public.retry_agent_message_job(uuid) to authenticated, service_role;

-- Global Cofre blocks are not a tenant-admin power. Keep tenant marks, but
-- reject global creation/reactivation unless performed by the worker service.
create or replace function private.eva_guard_global_cofre_block()
returns trigger language plpgsql security definer set search_path = pg_catalog, private as $$
begin
  if coalesce(auth.jwt() ->> 'role','') <> 'service_role'
     and not (
       coalesce(auth.jwt() ->> 'role','') = ''
       and session_user in ('postgres', 'supabase_admin')
     ) then
    raise exception 'global contact blocks require service authorization' using errcode='42501';
  end if;
  return new;
end $$;
drop trigger if exists eva_guard_global_cofre_block on private.crm_global_contact_blocks;
create trigger eva_guard_global_cofre_block before insert or update of active, reason_code, revoked_at on private.crm_global_contact_blocks for each row execute function private.eva_guard_global_cofre_block();

-- Preserve the proven audience/create bodies, but make authorization happen
-- before either function reads lead data or builds campaign payloads.
alter function public.preview_crm_whatsapp_audience(uuid, text, text, integer)
  rename to preview_crm_whatsapp_audience_unfiltered;
revoke all on function public.preview_crm_whatsapp_audience_unfiltered(uuid, text, text, integer)
  from public, anon, authenticated, service_role;
create function public.preview_crm_whatsapp_audience(
  p_empresa_id uuid,
  p_source text default 'cofre_ifood_curitiba_pilot',
  p_city text default 'Curitiba',
  p_limit integer default 20
)
returns table (lead_id uuid, contact_name text, phone_masked text, source text, city text, consent_source text)
language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_assert_empresa_capability(p_empresa_id, 'campaigns:manage');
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
      join public.blast_campaigns previous_campaign
        on previous_campaign.id = previous_contact.campaign_id
      where previous_campaign.empresa_id = lead.empresa_id
        and previous_contact.status in ('sent', 'replied', 'delivery_unknown')
        and regexp_replace(previous_contact.phone, '\D', '', 'g')
          = regexp_replace(phone.canonical_value, '\D', '', 'g')
    )
  order by lead.created_at, lead.id
  limit p_limit;
end $$;
revoke all on function public.preview_crm_whatsapp_audience(uuid, text, text, integer) from public, anon;
grant execute on function public.preview_crm_whatsapp_audience(uuid, text, text, integer) to authenticated;
drop function public.preview_crm_whatsapp_audience_unfiltered(uuid, text, text, integer);

alter function public.create_crm_whatsapp_campaign_from_leads(uuid, text, uuid, text, text, integer, integer, integer, timestamptz, text)
  rename to create_crm_whatsapp_campaign_from_leads_unfiltered;
revoke all on function public.create_crm_whatsapp_campaign_from_leads_unfiltered(uuid, text, uuid, text, text, integer, integer, integer, timestamptz, text)
  from public, anon, authenticated, service_role;
create function public.create_crm_whatsapp_campaign_from_leads(
  p_empresa_id uuid, p_name text, p_agent_id uuid,
  p_source text default 'cofre_ifood_curitiba_pilot', p_city text default 'Curitiba',
  p_limit integer default 20, p_batch_size integer default 5,
  p_interval_seconds integer default 90, p_scheduled_at timestamptz default null,
  p_offered_product text default 'Telemedicina empresarial'
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user_id uuid := auth.uid();
  v_agent public.agents;
  v_device_id uuid;
  v_segment_id uuid;
  v_campaign_id uuid;
  v_snapshot_id uuid;
  v_recipient_count integer;
begin
  perform private.eva_assert_empresa_capability(p_empresa_id, 'campaigns:manage');
  if v_user_id is null then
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
  join public.device_empresa_assignments assignment
    on assignment.device_id = device.id
   and assignment.empresa_id = p_empresa_id
   and assignment.released_at is null
  where binding.agent_id = p_agent_id
    and binding.lifecycle = 'active'
    and device.status = 'connected'
  order by binding.weight desc, device.health_score desc nulls last, device.id
  limit 1;
  if v_device_id is null then
    raise exception 'The prospecting agent has no connected tenant device' using errcode = 'P0002';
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
        join public.blast_campaigns previous_campaign
          on previous_campaign.id = previous_contact.campaign_id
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
                '|' order by recipient.product_key, recipient.lead_id,
                  recipient.channel, recipient.contact_key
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
end $$;
revoke all on function public.create_crm_whatsapp_campaign_from_leads(uuid, text, uuid, text, text, integer, integer, integer, timestamptz, text) from public, anon;
grant execute on function public.create_crm_whatsapp_campaign_from_leads(uuid, text, uuid, text, text, integer, integer, integer, timestamptz, text) to authenticated;
drop function public.create_crm_whatsapp_campaign_from_leads_unfiltered(uuid, text, uuid, text, text, integer, integer, integer, timestamptz, text);

-- The legacy function performed the tenant marking and global mutation in the
-- same transaction. Split it so an unauthorized global request still records
-- the legitimate tenant event; only the service workflow can set global=true.
alter function public.record_cofre_manual_marking(uuid,text,text,text,text,text,jsonb,boolean,text)
  rename to record_cofre_manual_marking_tenant_unfiltered;
revoke all on function public.record_cofre_manual_marking_tenant_unfiltered(uuid,text,text,text,text,text,jsonb,boolean,text)
  from public, anon, authenticated, service_role;
create function public.record_cofre_manual_marking(
  p_empresa_id uuid, p_cnpj text, p_product_key text, p_channel text,
  p_contact_key text, p_event_type text, p_metadata jsonb default '{}'::jsonb,
  p_create_global_block boolean default false, p_block_reason text default null
)
returns public.crm_company_product_contacts language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_result public.crm_company_product_contacts;
begin
  v_result := public.record_cofre_manual_marking_tenant_unfiltered(p_empresa_id,p_cnpj,p_product_key,p_channel,p_contact_key,p_event_type,p_metadata,false,p_block_reason);
  if p_create_global_block then
    insert into private.operational_audit_events(event_type, actor_user_id, subject_type, detail)
    values ('global_cofre_block_rejected', auth.uid(), 'crm_company_product_contact', jsonb_build_object('empresa_id',p_empresa_id,'reason','service_workflow_required'));
  end if;
  return v_result;
end $$;
revoke all on function public.record_cofre_manual_marking(uuid,text,text,text,text,text,jsonb,boolean,text) from public, anon;
grant execute on function public.record_cofre_manual_marking(uuid,text,text,text,text,text,jsonb,boolean,text) to authenticated, service_role;

create function public.record_cofre_global_block_for_service(
  p_channel text, p_contact_key text, p_reason text, p_metadata jsonb default '{}'::jsonb
) returns void language plpgsql security definer set search_path = pg_catalog, private as $$
begin
  if coalesce(auth.jwt() ->> 'role','') <> 'service_role'
     and not (
       coalesce(auth.jwt() ->> 'role','') = ''
       and session_user in ('postgres', 'supabase_admin')
     ) then
    raise exception 'service authorization required' using errcode='42501';
  end if;
  if p_channel not in ('whatsapp','email','other') or p_contact_key !~ '^[a-f0-9]{64}$'
     or p_reason not in ('opt_out','legal','procon','suppressed') then
    raise exception 'invalid global block payload' using errcode='22023';
  end if;
  insert into private.crm_global_contact_blocks(channel,contact_key,reason_code,created_by)
  values(p_channel,p_contact_key,p_reason,auth.uid())
  on conflict(channel,contact_key) do update set active=true,reason_code=excluded.reason_code,revoked_at=null;
  insert into private.operational_audit_events(event_type, actor_user_id, subject_type, detail)
  values ('global_cofre_block_recorded', auth.uid(), 'crm_global_contact_block', coalesce(p_metadata,'{}'::jsonb));
end $$;
revoke all on function public.record_cofre_global_block_for_service(text,text,text,jsonb) from public, anon, authenticated;
grant execute on function public.record_cofre_global_block_for_service(text,text,text,jsonb) to service_role;

commit;
