-- Provider evidence only: no send, campaign transition, lease or retry mutation.
-- A receipt may precede the worker's contact/attempt commit. Preserve it here
-- and join it at read time; do not introduce racing materialized projections.
begin;

create table private.eva_whatsapp_provider_receipts (
  device_id uuid not null references public.devices(id) on delete restrict,
  provider_message_id text not null,
  delivered_observed_at timestamptz,
  read_observed_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  primary key (device_id, provider_message_id),
  constraint eva_whatsapp_receipt_id_valid check (
    char_length(provider_message_id) between 1 and 512
    and provider_message_id !~ '[[:space:][:cntrl:]]'
  ),
  constraint eva_whatsapp_receipt_observation_required check (
    delivered_observed_at is not null or read_observed_at is not null
  )
);

comment on table private.eva_whatsapp_provider_receipts is
  'Authenticated provider evidence, not a dispatch queue. One row per device/message. Timestamps are the first persisted observation by EVA, not provider delivery times. Read does not invent a delivered timestamp. Exact-identity read-through handles receipts before worker persistence.';

alter table private.eva_whatsapp_provider_receipts enable row level security;
revoke all on private.eva_whatsapp_provider_receipts from public, anon, authenticated, service_role;

create index eva_blast_contact_provider_receipt_idx
  on public.blast_contacts (sent_device_id, provider_message_id)
  where sent_device_id is not null and provider_message_id is not null;
create index eva_blast_attempt_provider_receipt_idx
  on public.blast_delivery_attempts (device_id, provider_message_id)
  where device_id is not null and provider_message_id is not null;

create function public.eva_whatsapp_receipt_record(
  p_device_id uuid, p_provider_message_id text, p_status text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_observed_at timestamptz := clock_timestamp();
  v_new_observation boolean;
  v_contacts bigint;
  v_attempts bigint;
  v_outbox bigint;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'receipt_service_role_required' using errcode = '42501';
  end if;
  if p_device_id is null or p_provider_message_id is null
    or char_length(p_provider_message_id) not between 1 and 512
    or p_provider_message_id ~ '[[:space:][:cntrl:]]'
    or p_status is null or p_status not in ('delivered', 'read') then
    raise exception 'receipt_invalid_request' using errcode = '22023';
  end if;
  -- The Edge boundary authenticates this exact device; never infer one from
  -- a payload phone, campaign, current binding or user-supplied company.
  if not exists (
    select 1 from public.devices device
    where device.id = p_device_id and lower(device.provider) = 'uazapi'
  ) then
    raise exception 'receipt_provider_device_invalid' using errcode = '22023';
  end if;

  insert into private.eva_whatsapp_provider_receipts as existing (
    device_id, provider_message_id, delivered_observed_at, read_observed_at
  ) values (
    p_device_id, p_provider_message_id,
    case when p_status = 'delivered' then v_observed_at end,
    case when p_status = 'read' then v_observed_at end
  )
  on conflict (device_id, provider_message_id) do update
    set delivered_observed_at = coalesce(existing.delivered_observed_at, excluded.delivered_observed_at),
        read_observed_at = coalesce(existing.read_observed_at, excluded.read_observed_at)
    where (p_status = 'delivered' and existing.delivered_observed_at is null)
       or (p_status = 'read' and existing.read_observed_at is null);
  v_new_observation := found;

  -- These are contemporaneous match counts, not materialized delivery states.
  -- Zero matches remains durably available for a future authorized read.
  select count(*) into v_contacts from public.blast_contacts contact
    where contact.sent_device_id = p_device_id and contact.provider_message_id = p_provider_message_id;
  select count(*) into v_attempts from public.blast_delivery_attempts attempt
    where attempt.device_id = p_device_id and attempt.provider_message_id = p_provider_message_id;
  select count(*) into v_outbox from public.message_delivery_outbox outbox
    where outbox.device_id = p_device_id and outbox.provider_message_id = p_provider_message_id;
  return jsonb_build_object(
    'persisted', true, 'new_observation', v_new_observation,
    'matched_contacts', v_contacts, 'matched_attempts', v_attempts,
    'matched_outbox', v_outbox,
    'pending', v_contacts + v_attempts + v_outbox = 0
  );
end;
$$;

revoke all on function public.eva_whatsapp_receipt_record(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_receipt_record(uuid, text, text) to service_role;

create function public.eva_blast_receipts_read(p_campaign_id uuid, p_contact_ids uuid[])
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
declare
  v_campaign public.blast_campaigns;
  v_result jsonb;
begin
  if auth.uid() is null
    or public.eva_assert_active_profile() is not true
    or public.eva_assert_portal_session_if_enforced() is not true then
    raise exception 'receipt_read_not_authorized' using errcode = '42501';
  end if;
  if p_campaign_id is null or p_contact_ids is null
    or cardinality(p_contact_ids) > 1000 or array_position(p_contact_ids, null) is not null then
    raise exception 'receipt_read_invalid_request' using errcode = '22023';
  end if;
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id;
  -- Preserve the existing campaign/contact authority, including its explicit
  -- audited single-owner exception. Company ID is resolved on the server.
  if not found
    or private.crm_has_empresa_access(v_campaign.empresa_id) is not true
    or not (
      v_campaign.user_id = auth.uid()
      or private.eva_can_select_blast_contacts_as_single_owner(p_campaign_id) is true
    ) then
    raise exception 'receipt_read_not_authorized' using errcode = '42501';
  end if;

  with contact_rows as (
    select contact.id as contact_id, receipt.device_id, receipt.provider_message_id,
      case when receipt.device_id is not null then
        encode(extensions.digest(receipt.device_id::text || ':' || receipt.provider_message_id, 'sha256'), 'hex')
      end as receipt_key,
      receipt.delivered_observed_at, receipt.read_observed_at
    from public.blast_contacts contact
    left join private.eva_whatsapp_provider_receipts receipt
      on receipt.device_id = contact.sent_device_id
     and receipt.provider_message_id = contact.provider_message_id
    where contact.campaign_id = p_campaign_id and contact.id = any(p_contact_ids)
  ), attempt_rows as (
    select attempt.id as attempt_id, attempt.contact_id, attempt.created_at,
      case when receipt.device_id is not null then
        encode(extensions.digest(receipt.device_id::text || ':' || receipt.provider_message_id, 'sha256'), 'hex')
      end as receipt_key,
      receipt.delivered_observed_at, receipt.read_observed_at
    from public.blast_delivery_attempts attempt
    join contact_rows contact on contact.contact_id = attempt.contact_id
    left join private.eva_whatsapp_provider_receipts receipt
      on receipt.device_id = attempt.device_id
     and receipt.provider_message_id = attempt.provider_message_id
    where attempt.campaign_id = p_campaign_id
    order by attempt.created_at desc, attempt.id
    limit 2001
  )
  select jsonb_build_object(
    'contacts', coalesce((select jsonb_agg(jsonb_build_object(
      'contact_id', contact_id, 'receipt_key', receipt_key,
      'delivered_observed_at', delivered_observed_at, 'read_observed_at', read_observed_at
    ) order by contact_id) from contact_rows), '[]'::jsonb),
    'attempts', coalesce((select jsonb_agg(jsonb_build_object(
      'attempt_id', attempt_id, 'contact_id', contact_id, 'receipt_key', receipt_key,
      'delivered_observed_at', delivered_observed_at, 'read_observed_at', read_observed_at
    ) order by created_at desc, attempt_id) from (
      select * from attempt_rows order by created_at desc, attempt_id limit 2000
    ) visible_attempts), '[]'::jsonb),
    'attempts_truncated', (select count(*) > 2000 from attempt_rows),
    'unique_delivered_messages', (select count(distinct (device_id, provider_message_id))
      filter (where delivered_observed_at is not null) from contact_rows),
    'unique_read_messages', (select count(distinct (device_id, provider_message_id))
      filter (where read_observed_at is not null) from contact_rows),
    'observed_at', statement_timestamp()
  ) into v_result;
  return v_result;
end;
$$;

revoke all on function public.eva_blast_receipts_read(uuid, uuid[]) from public, anon, service_role;
grant execute on function public.eva_blast_receipts_read(uuid, uuid[]) to authenticated;
comment on function public.eva_blast_receipts_read(uuid, uuid[]) is
  'Authorized read-through of provider observations for at most 1000 displayed contacts. Current contacts and historical attempts use their own exact device/message identity. Distinct-message counts do not turn duplicate contacts into extra deliveries. No state mutation or inferred sale.';

commit;
