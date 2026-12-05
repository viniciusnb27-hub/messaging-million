begin;

-- A recipient can ask to stop before a CRM lead is materialized.  Keep the
-- canonical destination hash as the durable tenant-scoped identity in that
-- case; a mutable campaign row is never an opt-out authority.
create table if not exists public.crm_contact_optout_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid references public.conversations(id) on delete set null,
  channel text not null check (channel in ('whatsapp', 'email', 'sms', 'phone', 'all')),
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  event_key text not null check (char_length(event_key) between 32 and 128),
  reason text not null check (char_length(btrim(reason)) between 2 and 160),
  source text not null check (char_length(btrim(source)) between 2 and 100),
  created_at timestamptz not null default now(),
  unique (empresa_id, event_key)
);
alter table public.crm_contact_optout_audit enable row level security;
revoke all on public.crm_contact_optout_audit from public, anon, authenticated;
grant select, insert on public.crm_contact_optout_audit to service_role;

-- Manual Inbox sends use the same outbox receipt and idempotency authority as
-- automated sends.  The source is additive; it grants no browser write access
-- and still passes the existing global-effect plus destination-allowlist gate.
alter table public.message_delivery_outbox
  drop constraint if exists message_delivery_outbox_source_check;
alter table public.message_delivery_outbox
  add constraint message_delivery_outbox_source_check check (
    source in ('agent', 'followup', 'appointment_reminder', 'transfer', 'clinic_activation', 'seller_distribution', 'manual')
  );

-- This command is intentionally service-only: inbound webhooks have already
-- resolved the conversation tenant.  It serializes audit + suppression before
-- any caller is allowed to close the conversation, making webhook replays a
-- no-op and leaving no provider effect in this path.
create or replace function public.eva_record_inbound_optout(
  p_empresa_id uuid,
  p_conversation_id uuid,
  p_destination text,
  p_reason text,
  p_source text,
  p_event_key text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_destination text := regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
  v_hash text;
  v_lead_id uuid;
  v_inserted boolean := false;
  v_audit_rows integer := 0;
begin
  if v_destination like '55%' and char_length(v_destination) = 12 then
    v_destination := left(v_destination, 4) || '9' || substr(v_destination, 5);
  end if;
  if p_empresa_id is null or p_conversation_id is null
    or char_length(v_destination) < 10 or char_length(v_destination) > 15
    or char_length(btrim(coalesce(p_reason, ''))) < 2
    or char_length(btrim(coalesce(p_source, ''))) < 2
    or char_length(coalesce(p_event_key, '')) < 32 then
    raise exception 'invalid inbound optout command' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.conversations conversation
    where conversation.id = p_conversation_id and conversation.empresa_id = p_empresa_id
  ) then
    raise exception 'inbound optout conversation is outside tenant' using errcode = '42501';
  end if;

  v_hash := encode(extensions.digest(v_destination, 'sha256'), 'hex');
  -- The historical suppression uniqueness key also contains nullable CNPJ
  -- digits, so it cannot serialize anonymous destinations.  Lock the stable
  -- tenant + canonical hash instead; this also makes webhook replay safe on
  -- installations that already contain legacy nullable rows.
  perform pg_advisory_xact_lock(hashtextextended(p_empresa_id::text || ':' || v_hash, 0));
  insert into public.crm_contact_optout_audit
    (empresa_id, conversation_id, channel, destination_hash, event_key, reason, source)
  values
    (p_empresa_id, p_conversation_id, 'all', v_hash, p_event_key, left(btrim(p_reason), 160), left(btrim(p_source), 100))
  on conflict (empresa_id, event_key) do nothing;
  get diagnostics v_audit_rows = row_count;
  v_inserted := v_audit_rows > 0;

  select identity.lead_id into v_lead_id
  from public.crm_lead_identities identity
  where identity.empresa_id = p_empresa_id
    and identity.kind = 'phone'
    and identity.canonical_value = v_destination
  limit 1;

  if v_lead_id is not null then
    insert into public.crm_contact_preferences
      (empresa_id, lead_id, channel, preference, source, captured_at, updated_at)
    values (p_empresa_id, v_lead_id, 'whatsapp', 'opted_out', left(btrim(p_source), 100), now(), now())
    on conflict (empresa_id, lead_id, channel) do update
      set preference = 'opted_out', source = excluded.source, captured_at = excluded.captured_at, updated_at = now();
  end if;

  insert into public.crm_contact_suppressions
    (empresa_id, lead_id, channel, reason, source, active, destination_hash)
  select p_empresa_id, v_lead_id, 'all', left(btrim(p_reason), 160), left(btrim(p_source), 100), true, v_hash
  where not exists (
    select 1 from public.crm_contact_suppressions suppression
    where suppression.empresa_id = p_empresa_id and suppression.channel = 'all'
      and suppression.active and suppression.destination_hash = v_hash
  );

  update public.blast_contacts contact
  set status = 'cancelled', claimed_at = null, claim_token = null, next_attempt_at = null,
      error_message = 'Contato descadastrado por solicitação recebida.'
  from public.blast_campaigns campaign
  where contact.campaign_id = campaign.id and campaign.empresa_id = p_empresa_id
    and contact.status in ('pending', 'processing')
    and encode(
      extensions.digest(
        case
          when regexp_replace(contact.phone, '\D', '', 'g') like '55%'
            and char_length(regexp_replace(contact.phone, '\D', '', 'g')) = 12
          then left(regexp_replace(contact.phone, '\D', '', 'g'), 4) || '9' || substr(regexp_replace(contact.phone, '\D', '', 'g'), 5)
          else regexp_replace(contact.phone, '\D', '', 'g')
        end,
        'sha256'
      ),
      'hex'
    ) = v_hash;

  return jsonb_build_object('recorded', v_inserted, 'destination_hash', v_hash, 'lead_id', v_lead_id);
end;
$$;
revoke all on function public.eva_record_inbound_optout(uuid, uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_record_inbound_optout(uuid, uuid, text, text, text, text) to service_role;

-- Campaign ownership alone is not an operational authority: a revoked owner
-- must not be able to put a campaign back into a runnable state.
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
    where member.empresa_id = campaign_row.empresa_id
      and member.user_id = auth.uid()
      and member.active
    for share;
  if not found then
    raise exception 'Campaign not found' using errcode = 'P0002';
  end if;
  if campaign_row.approval_status is distinct from 'approved' then raise exception 'Campaign approval is required before sending'; end if;
  if campaign_row.status = 'completed' then raise exception 'Completed campaigns cannot be restarted'; end if;
  if campaign_row.error_message like 'Cancelamento em andamento%' then raise exception 'Campaign cancellation is still in progress'; end if;
  if exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id and status = 'delivery_unknown') then raise exception 'Resolve unknown deliveries before restarting the campaign'; end if;
  with ordered_contacts as (
    select contact.id, row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
    from public.blast_contacts contact where contact.campaign_id = p_campaign_id and contact.status = 'pending'
  )
  update public.blast_contacts contact
  set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now()))
        + make_interval(secs => ordered_contacts.position::integer * greatest(campaign_row.interval_seconds, 5)),
      claimed_at = null, claim_token = null, error_message = null
  from ordered_contacts where contact.id = ordered_contacts.id;
  update public.blast_campaigns
  set status = 'running', started_at = coalesce(started_at, now()), completed_at = null, error_message = null
  where id = p_campaign_id returning * into campaign_row;
  return campaign_row;
end $$;
revoke all on function public.start_blast_campaign(uuid) from public, anon;
grant execute on function public.start_blast_campaign(uuid) to authenticated;

-- An ambiguous provider response is terminal for a human browser as well.
-- Only cancellation is a safe user action; delivery proof is never invented.
create or replace function public.resolve_blast_contact(p_contact_id uuid, p_resolution text)
returns public.blast_contacts
language plpgsql
security definer
set search_path = public
as $$
declare
  resolved public.blast_contacts;
  resolved_campaign_id uuid;
  current_status text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_resolution not in ('mark_sent', 'retry', 'cancel') then raise exception 'Invalid resolution'; end if;
  select contact.campaign_id, contact.status into resolved_campaign_id, current_status
  from public.blast_contacts contact
  join public.blast_campaigns campaign on campaign.id = contact.campaign_id
  where contact.id = p_contact_id and campaign.user_id = auth.uid();
  if resolved_campaign_id is null then raise exception 'Contact not found' using errcode = 'P0002'; end if;
  perform 1 from public.crm_empresa_members member join public.blast_campaigns campaign on campaign.empresa_id = member.empresa_id
    where campaign.id = resolved_campaign_id and member.user_id = auth.uid() and member.active for share;
  if not found then raise exception 'Contact not found' using errcode = 'P0002'; end if;
  if current_status = 'delivery_unknown' and p_resolution in ('mark_sent', 'retry') then
    raise exception 'Unknown delivery requires provider reconciliation; only cancellation is allowed' using errcode = '22023';
  end if;
  if p_resolution = 'cancel' then
    update public.blast_contacts set status = 'cancelled', sent_at = null, claimed_at = null, claim_token = null,
      next_attempt_at = null, error_message = 'Cancelado pelo usuário'
    where id = p_contact_id and status in ('pending', 'processing', 'delivery_unknown', 'error') returning * into resolved;
  else
    raise exception 'Contact cannot be resolved from its current status' using errcode = '22023';
  end if;
  if resolved.id is null then raise exception 'Contact cannot be resolved from its current status' using errcode = '22023'; end if;
  if not exists (select 1 from public.blast_contacts where campaign_id = resolved_campaign_id and status in ('pending', 'processing', 'delivery_unknown')) then
    update public.blast_campaigns set status = 'completed', completed_at = now(), error_message = null where id = resolved_campaign_id;
  end if;
  return resolved;
end $$;
revoke all on function public.resolve_blast_contact(uuid, text) from public, anon;
grant execute on function public.resolve_blast_contact(uuid, text) to authenticated;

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
  if auth.uid() is null or outbox_row.id is null or outbox_row.user_id is distinct from auth.uid() then raise exception 'email delivery not found' using errcode = 'P0002'; end if;
  if outbox_row.campaign_id is not null then
    select * into campaign_row from public.email_campaigns where id = outbox_row.campaign_id for update;
    if campaign_row.id is null or campaign_row.user_id is distinct from auth.uid() then raise exception 'email delivery not found' using errcode = 'P0002'; end if;
    perform 1 from public.crm_empresa_members member where member.empresa_id = campaign_row.empresa_id and member.user_id = auth.uid() and member.active for share;
    if not found then raise exception 'email delivery not found' using errcode = 'P0002'; end if;
  end if;
  select * into outbox_row from public.email_delivery_outbox where id = p_outbox_id for update;
  if outbox_row.id is null or outbox_row.user_id is distinct from auth.uid()
     or (campaign_row.id is null and outbox_row.campaign_id is not null)
     or (campaign_row.id is not null and outbox_row.campaign_id is distinct from campaign_row.id) then raise exception 'email delivery not found' using errcode = 'P0002'; end if;
  if outbox_row.status = 'delivery_unknown' and p_resolution in ('mark_accepted', 'retry') then
    raise exception 'Unknown delivery requires provider reconciliation; only cancellation is allowed' using errcode = '22023';
  end if;
  if p_resolution = 'cancel' then
    update public.email_delivery_outbox set status = 'cancelled', claimed_at = null, claim_token = null, next_attempt_at = null,
      last_error = 'Cancelado pelo usuário' where id = p_outbox_id and status in ('pending', 'sending', 'delivery_unknown', 'failed') returning * into result;
  else
    raise exception 'email delivery cannot be resolved from its current status' using errcode = '22023';
  end if;
  if result.id is null then raise exception 'email delivery cannot be resolved from its current status' using errcode = '22023'; end if;
  return result;
end $$;
revoke all on function public.resolve_email_delivery(uuid, text) from public, anon;
grant execute on function public.resolve_email_delivery(uuid, text) to authenticated;

commit;
