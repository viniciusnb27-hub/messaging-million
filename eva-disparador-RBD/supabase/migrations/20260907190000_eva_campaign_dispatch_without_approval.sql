-- Explicit product decision (2026-09-07): campaign execution no longer
-- depends on a separate approval workflow.  This is deliberately narrow:
-- ownership, active tenant membership, effect gates, suppression/opt-out,
-- provider reservations, service-only claims, audit and receipts remain the
-- operational authorities.  Approval history is retained as historical data.
begin;

create or replace function public.start_blast_campaign(p_campaign_id uuid)
returns public.blast_campaigns
language plpgsql
security definer
set search_path = public, private
as $$
declare
  campaign_row public.blast_campaigns;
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
  with ordered_contacts as (
    select contact.id, row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
    from public.blast_contacts contact where contact.campaign_id = p_campaign_id and contact.status = 'pending'
  ) update public.blast_contacts contact
    set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now()))
          + make_interval(secs => ordered_contacts.position::integer * greatest(campaign_row.interval_seconds, 5)),
        claimed_at = null, claim_token = null, error_message = null
    from ordered_contacts where contact.id = ordered_contacts.id;
  update public.blast_campaigns set status = 'running', started_at = coalesce(started_at, now()),
    completed_at = null, error_message = null where id = p_campaign_id returning * into campaign_row;
  return campaign_row;
end;
$$;

create or replace function public.start_email_campaign(p_campaign_id uuid)
returns public.email_campaigns
language plpgsql
security definer
set search_path = ''
as $$
declare campaign_row public.email_campaigns;
begin
  select * into campaign_row from public.email_campaigns where id = p_campaign_id for update;
  if auth.uid() is null or campaign_row.id is null or campaign_row.user_id <> auth.uid() then
    raise exception 'email campaign not found' using errcode = 'P0002';
  end if;
  perform 1 from public.crm_empresa_members member
    where member.empresa_id = campaign_row.empresa_id and member.user_id = auth.uid() and member.active
    for share;
  if not found then raise exception 'email campaign not found' using errcode = 'P0002'; end if;
  if campaign_row.status in ('completed', 'cancelled') then raise exception 'email campaign cannot be restarted' using errcode = '22023'; end if;
  update public.email_campaign_recipients recipient set status = 'suppressed'
    where recipient.campaign_id = campaign_row.id and (
      exists (select 1 from public.crm_contact_suppressions suppression
        where suppression.empresa_id = campaign_row.empresa_id and suppression.active
          and suppression.channel in ('all', 'email') and (
            suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row
              where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id
                and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email)))
      or (campaign_row.category = 'marketing' and (recipient.consented_at is null or recipient.consent_source is null
        or exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email)
        or not exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id
          and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed'
          and subscription.consented_at is not null))));
  insert into public.email_delivery_outbox (user_id, campaign_id, recipient_id, category, recipient_email, idempotency_key, next_attempt_at)
    select campaign_row.user_id, campaign_row.id, recipient.id, campaign_row.category, recipient.email,
      'email:' || campaign_row.id::text || ':' || recipient.id::text,
      greatest(now(), coalesce(campaign_row.scheduled_at, now()))
    from public.email_campaign_recipients recipient
    where recipient.campaign_id = campaign_row.id and recipient.status = 'pending'
      and not exists (select 1 from public.crm_contact_suppressions suppression
        where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email')
          and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row
            where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id
              and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email)))
      and (campaign_row.category = 'transactional' or (recipient.consented_at is not null and recipient.consent_source is not null
        and not exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email)
        and exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id
          and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed'
          and subscription.consented_at is not null)))
    on conflict (campaign_id, recipient_id) do nothing;
  with ordered as (select outbox.id, row_number() over (order by recipient.created_at, recipient.id) - 1 as position
    from public.email_delivery_outbox outbox join public.email_campaign_recipients recipient on recipient.id = outbox.recipient_id
    where outbox.campaign_id = campaign_row.id and outbox.status = 'pending')
  update public.email_delivery_outbox outbox
    set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now()))
      + ((ordered.position::numeric * 60) / campaign_row.rate_per_minute) * interval '1 second'
    from ordered where outbox.id = ordered.id;
  update public.email_campaign_recipients recipient set status = 'queued'
    where recipient.campaign_id = campaign_row.id and recipient.status = 'pending'
      and exists (select 1 from public.email_delivery_outbox outbox where outbox.recipient_id = recipient.id);
  update public.email_campaigns set status = 'running', started_at = coalesce(started_at, now()), completed_at = null,
    error_message = case when not exists (select 1 from public.email_delivery_outbox outbox
      where outbox.campaign_id = campaign_row.id and outbox.status in ('pending', 'sending'))
      then 'Nenhum destinatário elegível está disponível para esta campanha.' else null end
    where id = campaign_row.id returning * into campaign_row;
  if campaign_row.error_message is not null then
    update public.email_campaigns set status = 'paused' where id = campaign_row.id returning * into campaign_row;
  end if;
  return campaign_row;
end;
$$;

create or replace function public.claim_blast_contacts(p_campaign_id uuid, p_limit integer, p_worker_id uuid)
returns setof public.blast_contacts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare campaign_row public.blast_campaigns;
begin
  if p_limit is null or p_limit < 1 or p_limit > 50 or p_worker_id is null then raise exception 'invalid claim request' using errcode = '22023'; end if;
  select * into campaign_row from public.blast_campaigns where id = p_campaign_id;
  if campaign_row.id is null or campaign_row.queue_kernel_enabled
     or private.eva_external_effect_allowed_internal('whatsapp', campaign_row.empresa_id) is not true then return; end if;
  if not public.blast_send_window_open(campaign_row.send_timezone, campaign_row.send_window_start, campaign_row.send_window_end, campaign_row.send_weekdays, now()) then return; end if;
  return query with candidates as (
    select contact.id from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
    where campaign.id = p_campaign_id and campaign.status = 'running' and not campaign.queue_kernel_enabled
      and (not campaign.warmup_enabled or (contact.warmup_state = 'ready' and contact.warmup_simulated_at is not null
        and contact.warmup_added_at <= now() - interval '24 hours' and (campaign.warmup_mode = 'single' or contact.dispatch_released_at is not null)))
      and ((contact.status = 'pending' and coalesce(contact.next_attempt_at, now()) <= now())
        or (contact.status = 'processing' and contact.claimed_at < now() - interval '10 minutes'))
      and not exists (select 1 from public.crm_contact_suppressions suppression
        where suppression.empresa_id = campaign.empresa_id and suppression.active and suppression.channel in ('all', 'whatsapp')
          and (suppression.lead_id = contact.lead_id or suppression.destination_hash = private.eva_whatsapp_destination_hash(contact.phone)))
      and not exists (select 1 from public.blacklist blacklist
        where blacklist.user_id = campaign.user_id
          and (case
            when regexp_replace(blacklist.phone, '\D', '', 'g') like '55%'
              and char_length(regexp_replace(blacklist.phone, '\D', '', 'g')) = 12
            then left(regexp_replace(blacklist.phone, '\D', '', 'g'), 4)
              || '9' || substr(regexp_replace(blacklist.phone, '\D', '', 'g'), 5)
            else regexp_replace(blacklist.phone, '\D', '', 'g')
          end) = (case
            when regexp_replace(contact.phone, '\D', '', 'g') like '55%'
              and char_length(regexp_replace(contact.phone, '\D', '', 'g')) = 12
            then left(regexp_replace(contact.phone, '\D', '', 'g'), 4)
              || '9' || substr(regexp_replace(contact.phone, '\D', '', 'g'), 5)
            else regexp_replace(contact.phone, '\D', '', 'g')
          end))
    order by coalesce(contact.next_attempt_at, contact.claimed_at, campaign.created_at), contact.id
    for update of contact skip locked limit p_limit
  ) update public.blast_contacts contact set status = 'processing', claimed_at = now(), claim_token = p_worker_id,
    attempt_count = contact.attempt_count + 1, last_attempt_at = now(), error_message = null
    from candidates where contact.id = candidates.id returning contact.*;
end;
$$;

-- Claim-time filtering narrows work; this final, locked reservation check closes
-- the race where an opt-out/blacklist row appears after a contact was claimed.
create or replace function public.eva_reserve_authorized_whatsapp_dispatch(
  p_empresa_id uuid,
  p_campaign_id uuid,
  p_delivery_id uuid,
  p_claim_token uuid,
  p_destination text,
  p_attempt_key uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_phone text;
  v_campaign_owner_id uuid;
  v_authorization jsonb;
  v_reason text := 'authorization_unavailable';
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  select contact.phone, campaign.user_id into v_phone, v_campaign_owner_id
    from public.blast_contacts contact join public.blast_campaigns campaign on campaign.id = contact.campaign_id
    where contact.id = p_delivery_id and contact.campaign_id = p_campaign_id and campaign.empresa_id = p_empresa_id
      and contact.status = 'processing' and contact.claim_token = p_claim_token
    for update of contact;
  if not found or p_attempt_key is null then return jsonb_build_object('allowed', false, 'reason', 'dispatch_not_authorized'); end if;
  if exists (select 1 from public.blacklist blacklist
    where blacklist.user_id = v_campaign_owner_id
      and (case when regexp_replace(blacklist.phone, '\D', '', 'g') like '55%'
          and char_length(regexp_replace(blacklist.phone, '\D', '', 'g')) = 12
        then left(regexp_replace(blacklist.phone, '\D', '', 'g'), 4) || '9' || substr(regexp_replace(blacklist.phone, '\D', '', 'g'), 5)
        else regexp_replace(blacklist.phone, '\D', '', 'g') end)
        = (case when regexp_replace(v_phone, '\D', '', 'g') like '55%'
          and char_length(regexp_replace(v_phone, '\D', '', 'g')) = 12
        then left(regexp_replace(v_phone, '\D', '', 'g'), 4) || '9' || substr(regexp_replace(v_phone, '\D', '', 'g'), 5)
        else regexp_replace(v_phone, '\D', '', 'g') end)) then
    return jsonb_build_object('allowed', false, 'reason', 'dispatch_not_authorized');
  end if;
  begin
    if private.eva_whatsapp_destination_hash(v_phone) is distinct from private.eva_whatsapp_destination_hash(p_destination) then
      return jsonb_build_object('allowed', false, 'reason', 'dispatch_not_authorized');
    end if;
    v_reason := 'reservation_unavailable';
    if public.eva_reserve_whatsapp_destination(p_empresa_id, p_campaign_id, p_destination, p_attempt_key) is distinct from true then
      raise exception 'dispatch_reservation_denied';
    end if;
    if public.eva_whatsapp_destination_reservation_valid(p_empresa_id, p_campaign_id, p_destination, p_attempt_key) is distinct from true then
      raise exception 'dispatch_reservation_denied';
    end if;
    v_reason := 'authorization_unavailable';
    v_authorization := public.eva_campaign_dispatch_authorize('whatsapp', p_campaign_id, p_delivery_id, p_claim_token);
    if (v_authorization -> 'allowed') is distinct from 'true'::jsonb then
      v_reason := 'dispatch_not_authorized';
      raise exception 'dispatch_reservation_denied';
    end if;
    return jsonb_build_object('allowed', true, 'reason', 'authorized');
  exception when others then
    return jsonb_build_object('allowed', false, 'reason', v_reason);
  end;
end;
$$;

create or replace function private.eva_campaign_dispatch_ready(p_campaign_kind text, p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_empresa_id uuid; v_owner_id uuid; v_status text; v_effect text;
begin
  if p_campaign_kind = 'whatsapp' then
    select empresa_id, user_id, status::text into v_empresa_id, v_owner_id, v_status from public.blast_campaigns where id = p_campaign_id;
    v_effect := 'whatsapp';
  elsif p_campaign_kind = 'email' then
    select empresa_id, user_id, status::text into v_empresa_id, v_owner_id, v_status from public.email_campaigns where id = p_campaign_id;
    v_effect := 'email';
  else return jsonb_build_object('allowed', false, 'reason', 'invalid_campaign_kind'); end if;
  if v_empresa_id is null then return jsonb_build_object('allowed', false, 'reason', 'campaign_missing'); end if;
  if v_status is distinct from 'running' then return jsonb_build_object('allowed', false, 'reason', 'campaign_not_running'); end if;
  if private.eva_external_effect_allowed_internal(v_effect, v_empresa_id) is not true then
    return jsonb_build_object('allowed', false, 'reason', 'external_effect_disabled');
  end if;
  if not exists (select 1 from public.crm_empresa_members member
    where member.empresa_id = v_empresa_id and member.user_id = v_owner_id and member.active) then
    return jsonb_build_object('allowed', false, 'reason', 'owner_membership_inactive');
  end if;
  return jsonb_build_object('allowed', true);
end;
$$;

revoke all on function public.start_blast_campaign(uuid) from public, anon;
grant execute on function public.start_blast_campaign(uuid) to authenticated;
revoke all on function public.start_email_campaign(uuid) from public, anon;
grant execute on function public.start_email_campaign(uuid) to authenticated;
revoke all on function public.claim_blast_contacts(uuid, integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_blast_contacts(uuid, integer, uuid) to service_role;
revoke all on function public.eva_reserve_authorized_whatsapp_dispatch(uuid, uuid, uuid, uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.eva_reserve_authorized_whatsapp_dispatch(uuid, uuid, uuid, uuid, text, uuid) to service_role;
revoke all on function private.eva_campaign_dispatch_ready(text, uuid) from public, anon, authenticated, service_role;
commit;
