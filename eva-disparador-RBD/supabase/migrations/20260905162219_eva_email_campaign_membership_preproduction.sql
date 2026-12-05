begin;

-- SECURITY DEFINER action boundaries must make the same live, tenant-scoped
-- membership decision as dispatch. Ownership alone is not sufficient after a
-- membership revocation. Lock the campaign before the membership row so both
-- this action and a concurrent revocation serialize on the current membership.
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
  if not found then
    raise exception 'email campaign not found' using errcode = 'P0002';
  end if;
  if campaign_row.approval_status <> 'approved' then raise exception 'Campaign approval is required before sending' using errcode = '42501'; end if;
  if campaign_row.status in ('completed', 'cancelled') then raise exception 'email campaign cannot be restarted' using errcode = '22023'; end if;
  update public.email_campaign_recipients recipient set status = 'suppressed' where recipient.campaign_id = campaign_row.id and (exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) or (campaign_row.category = 'marketing' and (recipient.consented_at is null or recipient.consent_source is null or exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email) or not exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))));
  insert into public.email_delivery_outbox (user_id, campaign_id, recipient_id, category, recipient_email, idempotency_key, next_attempt_at)
  select campaign_row.user_id, campaign_row.id, recipient.id, campaign_row.category, recipient.email, 'email:' || campaign_row.id::text || ':' || recipient.id::text, greatest(now(), coalesce(campaign_row.scheduled_at, now())) from public.email_campaign_recipients recipient where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and not exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) and (campaign_row.category = 'transactional' or (recipient.consented_at is not null and recipient.consent_source is not null and not exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email) and exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))) on conflict (campaign_id, recipient_id) do nothing;
  with ordered as (select outbox.id, row_number() over (order by recipient.created_at, recipient.id) - 1 as position from public.email_delivery_outbox outbox join public.email_campaign_recipients recipient on recipient.id = outbox.recipient_id where outbox.campaign_id = campaign_row.id and outbox.status = 'pending') update public.email_delivery_outbox outbox set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now())) + ((ordered.position::numeric * 60) / campaign_row.rate_per_minute) * interval '1 second' from ordered where outbox.id = ordered.id;
  update public.email_campaign_recipients recipient set status = 'queued' where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and exists (select 1 from public.email_delivery_outbox outbox where outbox.recipient_id = recipient.id);
  update public.email_campaigns set status = 'running', started_at = coalesce(started_at, now()), completed_at = null, error_message = case when not exists (select 1 from public.email_delivery_outbox outbox where outbox.campaign_id = campaign_row.id and outbox.status in ('pending', 'sending')) then 'Nenhum destinatário elegível está disponível para esta campanha.' else null end where id = campaign_row.id returning * into campaign_row;
  if campaign_row.error_message is not null then update public.email_campaigns set status = 'paused' where id = campaign_row.id returning * into campaign_row; end if;
  return campaign_row;
end $$;

revoke all on function public.start_email_campaign(uuid) from public, anon;
grant execute on function public.start_email_campaign(uuid) to authenticated;

create or replace function public.control_email_campaign(p_campaign_id uuid, p_action text)
returns public.email_campaigns
language plpgsql
security definer
set search_path = ''
as $$
declare campaign_row public.email_campaigns;
begin
  if p_action not in ('pause', 'cancel') then raise exception 'invalid email campaign action' using errcode = '22023'; end if;
  select * into campaign_row from public.email_campaigns where id = p_campaign_id for update;
  if auth.uid() is null or campaign_row.id is null or campaign_row.user_id <> auth.uid() then
    raise exception 'email campaign not found' using errcode = 'P0002';
  end if;
  perform 1 from public.crm_empresa_members member
    where member.empresa_id = campaign_row.empresa_id and member.user_id = auth.uid() and member.active
    for share;
  if not found then
    raise exception 'email campaign not found' using errcode = 'P0002';
  end if;
  if p_action = 'pause' then
    update public.email_campaigns set status = 'paused', error_message = null where id = p_campaign_id and status in ('scheduled', 'running') returning * into campaign_row;
  else
    update public.email_delivery_outbox set status = 'cancelled', next_attempt_at = null, claimed_at = null, claim_token = null, last_error = 'Cancelado pelo usuário' where campaign_id = p_campaign_id and status = 'pending';
    update public.email_campaign_recipients set status = 'cancelled' where campaign_id = p_campaign_id and status in ('pending', 'queued');
    update public.email_campaigns set status = 'cancelled', completed_at = now(), error_message = 'Campanha cancelada pelo usuário.' where id = p_campaign_id returning * into campaign_row;
  end if;
  if campaign_row.id is null then raise exception 'email campaign cannot transition from its current status' using errcode = '22023'; end if;
  return campaign_row;
end $$;

revoke all on function public.control_email_campaign(uuid, text) from public, anon;
grant execute on function public.control_email_campaign(uuid, text) to authenticated;

create or replace function public.resolve_email_delivery(p_outbox_id uuid, p_resolution text)
returns public.email_delivery_outbox
language plpgsql
security definer
set search_path = ''
as $$
declare
  outbox_row public.email_delivery_outbox;
  campaign_row public.email_campaigns;
  result public.email_delivery_outbox;
begin
  if p_resolution not in ('mark_accepted', 'retry', 'cancel') then raise exception 'invalid email delivery resolution' using errcode = '22023'; end if;
  select * into outbox_row from public.email_delivery_outbox where id = p_outbox_id;
  if auth.uid() is null or outbox_row.id is null or outbox_row.user_id <> auth.uid() then
    raise exception 'email delivery not found' using errcode = 'P0002';
  end if;
  if outbox_row.campaign_id is not null then
    select * into campaign_row from public.email_campaigns where id = outbox_row.campaign_id for update;
    if campaign_row.id is null or campaign_row.user_id <> auth.uid() then
      raise exception 'email delivery not found' using errcode = 'P0002';
    end if;
    perform 1 from public.crm_empresa_members member
      where member.empresa_id = campaign_row.empresa_id and member.user_id = auth.uid() and member.active
      for share;
    if not found then
      raise exception 'email delivery not found' using errcode = 'P0002';
    end if;
  end if;
  select * into outbox_row from public.email_delivery_outbox where id = p_outbox_id for update;
  if outbox_row.id is null or outbox_row.user_id <> auth.uid()
     or (campaign_row.id is null and outbox_row.campaign_id is not null)
     or (campaign_row.id is not null and outbox_row.campaign_id is distinct from campaign_row.id) then
    raise exception 'email delivery not found' using errcode = 'P0002';
  end if;
  if p_resolution = 'mark_accepted' then
    update public.email_delivery_outbox set status = 'accepted', accepted_at = coalesce(accepted_at, now()), claimed_at = null, claim_token = null, next_attempt_at = null, last_error = null where id = p_outbox_id and status = 'delivery_unknown' returning * into result;
  elsif p_resolution = 'retry' then
    update public.email_delivery_outbox set status = 'pending', claimed_at = null, claim_token = null, next_attempt_at = now(), last_error = null where id = p_outbox_id and status = 'delivery_unknown' returning * into result;
  else
    update public.email_delivery_outbox set status = 'cancelled', claimed_at = null, claim_token = null, next_attempt_at = null, last_error = 'Cancelado pelo usuário' where id = p_outbox_id and status in ('pending', 'sending', 'delivery_unknown', 'failed') returning * into result;
  end if;
  if result.id is null then raise exception 'email delivery cannot be resolved from its current status' using errcode = '22023'; end if;
  return result;
end $$;

revoke all on function public.resolve_email_delivery(uuid, text) from public, anon;
grant execute on function public.resolve_email_delivery(uuid, text) to authenticated;

-- The Edge Function supplies normalized, bounded recipient rows. This RPC owns
-- the tenant authorization and both writes so revocation cannot race a pair of
-- service-client upserts.
create or replace function public.eva_import_email_campaign_recipients(
  p_campaign_id uuid,
  p_user_id uuid,
  p_rows jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  campaign_row public.email_campaigns;
  v_inserted integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_user_id is null or p_rows is null or jsonb_typeof(p_rows) <> 'array'
     or jsonb_array_length(p_rows) not between 1 and 250 then
    raise exception 'invalid_email_campaign_recipients' using errcode = '22023';
  end if;

  select * into campaign_row from public.email_campaigns where id = p_campaign_id for update;
  if campaign_row.id is null or campaign_row.user_id <> p_user_id then
    raise exception 'email campaign not found' using errcode = 'P0002';
  end if;
  perform 1 from public.crm_empresa_members member
    where member.empresa_id = campaign_row.empresa_id and member.user_id = p_user_id and member.active
    for share;
  if not found then
    raise exception 'email campaign not found' using errcode = 'P0002';
  end if;
  if campaign_row.category = 'marketing' and exists (
    select 1
    from jsonb_to_recordset(p_rows) as row(consent_source text, consented_at timestamptz)
    where nullif(btrim(row.consent_source), '') is null or row.consented_at is null
  ) then
    raise exception 'marketing_consent_required' using errcode = '42501';
  end if;

  with incoming as (
    select row.email, row.name, row.phone, row.ddd, row.state, row.macro_region,
      row.custom_vars, row.consent_source, row.consented_at
    from jsonb_to_recordset(p_rows) as row(
      email text, name text, phone text, ddd text, state text, macro_region text,
      custom_vars jsonb, consent_source text, consented_at timestamptz, campaign_id uuid
    )
  ), subscriptions as (
    insert into public.email_subscriptions (user_id, email, topic, status, consent_source, consented_at)
    select p_user_id, incoming.email, campaign_row.topic, 'subscribed', incoming.consent_source, incoming.consented_at
    from incoming
    where campaign_row.category = 'marketing'
    on conflict (user_id, email, topic) do nothing
  ), inserted as (
    insert into public.email_campaign_recipients (
      campaign_id, email, name, phone, ddd, state, macro_region, custom_vars, consent_source, consented_at
    )
    select p_campaign_id, incoming.email, incoming.name, incoming.phone, incoming.ddd,
      incoming.state, incoming.macro_region, incoming.custom_vars,
      case when campaign_row.category = 'marketing' then incoming.consent_source else null end,
      case when campaign_row.category = 'marketing' then incoming.consented_at else null end
    from incoming
    on conflict (campaign_id, email) do nothing
    returning id
  )
  select count(*)::integer into v_inserted from inserted;

  return jsonb_build_object('inserted', coalesce(v_inserted, 0));
end;
$$;

revoke all on function public.eva_import_email_campaign_recipients(uuid, uuid, jsonb)
  from public, anon, authenticated;
grant execute on function public.eva_import_email_campaign_recipients(uuid, uuid, jsonb)
  to service_role;

commit;
