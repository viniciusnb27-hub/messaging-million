begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Public ERP webhooks must enter the pre-existing transaction as contract v2.
-- Renaming preserves the reviewed transactional body while this wrapper makes
-- tenant, schema and amount mandatory for every external caller.
alter function public.apply_erp_crm_webhook_event(jsonb, text)
  rename to apply_erp_crm_webhook_event_v2_unchecked;
revoke all on function public.apply_erp_crm_webhook_event_v2_unchecked(jsonb, text)
  from public, anon, authenticated, service_role;

create function public.apply_erp_crm_webhook_event(p_event jsonb, p_payload_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if jsonb_typeof(p_event) <> 'object'
     or nullif(btrim(p_event ->> 'crmEmpresaId'), '') is null
     or nullif(btrim(p_event ->> 'tenantId'), '') is null
     or coalesce(p_event ->> 'schemaVersion', '') <> '2'
     or jsonb_typeof(p_event -> 'amountCents') <> 'number'
     or coalesce(p_event ->> 'amountCents', '') !~ '^[1-9][0-9]*$' then
    raise exception 'ERP_EVENT_INVALIDO' using errcode = '22023';
  end if;

  return public.apply_erp_crm_webhook_event_v2_unchecked(p_event, p_payload_hash);
end;
$$;
revoke all on function public.apply_erp_crm_webhook_event(jsonb, text)
  from public, anon, authenticated;
grant execute on function public.apply_erp_crm_webhook_event(jsonb, text) to service_role;

-- A provider message id maps to exactly one tenant outbox. This makes the
-- signed webhook route deterministic before the transactional state update.
create unique index if not exists email_delivery_outbox_provider_message_id_key
  on public.email_delivery_outbox(provider_message_id)
  where provider_message_id is not null;

create or replace function public.apply_resend_delivery_webhook_event(
  p_provider_event_id text,
  p_provider_message_id text,
  p_event_type text,
  p_occurred_at timestamptz,
  p_detail jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_outbox public.email_delivery_outbox;
  v_existing_outbox_id uuid;
  v_existing_event_type text;
  v_existing_occurred_at timestamptz;
  v_existing_provider_message_id text;
  v_reason text;
  v_outbox_updated boolean := false;
begin
  if nullif(btrim(p_provider_event_id), '') is null
     or length(p_provider_event_id) > 255
     or nullif(btrim(p_provider_message_id), '') is null
     or length(p_provider_message_id) > 255
     or p_event_type not in (
       'email.sent', 'email.delivered', 'email.bounced', 'email.complained',
       'email.opened', 'email.clicked', 'email.unsubscribed'
     )
     or p_occurred_at is null
     or jsonb_typeof(coalesce(p_detail, '{}'::jsonb)) <> 'object' then
    raise exception 'RESEND_EVENT_INVALIDO' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_provider_event_id, 0)
  );

  select event_row.outbox_id, event_row.event_type, event_row.occurred_at,
         outbox.provider_message_id
    into v_existing_outbox_id, v_existing_event_type, v_existing_occurred_at,
         v_existing_provider_message_id
    from public.email_delivery_events event_row
    join public.email_delivery_outbox outbox on outbox.id = event_row.outbox_id
   where event_row.provider_event_id = p_provider_event_id;
  if found then
    if v_existing_event_type is distinct from p_event_type
       or v_existing_occurred_at is distinct from p_occurred_at
       or v_existing_provider_message_id is distinct from p_provider_message_id then
      raise exception 'RESEND_EVENT_ID_REUTILIZADO' using errcode = '23505';
    end if;
    return jsonb_build_object(
      'accepted', true,
      'duplicate', true,
      'outboxId', v_existing_outbox_id
    );
  end if;

  select * into v_outbox
    from public.email_delivery_outbox outbox
   where outbox.provider_message_id = p_provider_message_id
   for update;
  if v_outbox.id is null then
    return jsonb_build_object('accepted', false, 'reason', 'delivery_not_found');
  end if;

  insert into public.email_delivery_events(
    outbox_id, provider_event_id, event_type, occurred_at, detail
  ) values (
    v_outbox.id, p_provider_event_id, p_event_type, p_occurred_at,
    coalesce(p_detail, '{}'::jsonb) || jsonb_build_object(
      'provider_message_id', p_provider_message_id,
      'empresa_id', v_outbox.empresa_id
    )
  );

  if p_event_type = 'email.delivered' then
    update public.email_delivery_outbox outbox
       set status = 'delivered',
           delivered_at = p_occurred_at,
           provider_category = 'delivered'
     where outbox.id = v_outbox.id
       and outbox.empresa_id = v_outbox.empresa_id
       and outbox.status in ('accepted', 'sending');
    v_outbox_updated := found;
    if v_outbox.recipient_id is not null and v_outbox.campaign_id is not null then
      update public.email_campaign_recipients recipient
         set status = 'delivered'
       where recipient.id = v_outbox.recipient_id
         and recipient.campaign_id = v_outbox.campaign_id;
    end if;
  elsif p_event_type in ('email.bounced', 'email.complained', 'email.unsubscribed') then
    v_reason := case p_event_type
      when 'email.bounced' then 'bounce'
      when 'email.complained' then 'complaint'
      else 'unsubscribe'
    end;
    update public.email_delivery_outbox outbox
       set status = case
             when p_event_type = 'email.bounced' then 'bounced'
             when p_event_type = 'email.complained' then 'complained'
             else 'suppressed'
           end,
           provider_category = v_reason,
           last_error = case
             when p_event_type = 'email.bounced' then 'O provedor bloqueou novos envios para este endereço.'
             when p_event_type = 'email.complained' then 'O provedor bloqueou novos envios para este endereço.'
             else 'Destinatário cancelou o recebimento de e-mails.'
           end
     where outbox.id = v_outbox.id
       and outbox.empresa_id = v_outbox.empresa_id
       and outbox.status in ('pending', 'sending', 'accepted', 'delivered', 'delivery_unknown', 'failed');
    v_outbox_updated := found;
    if v_outbox.recipient_id is not null and v_outbox.campaign_id is not null then
      update public.email_campaign_recipients recipient
         set status = case
               when p_event_type = 'email.bounced' then 'bounced'
               when p_event_type = 'email.complained' then 'complained'
               else 'suppressed'
             end
       where recipient.id = v_outbox.recipient_id
         and recipient.campaign_id = v_outbox.campaign_id;
    end if;
    insert into public.email_suppressions(
      empresa_id, user_id, email, reason, provider_event_id
    ) values (
      v_outbox.empresa_id, v_outbox.user_id, v_outbox.recipient_email,
      v_reason, p_provider_event_id
    )
    on conflict (empresa_id, email) do update
      set reason = excluded.reason,
          provider_event_id = excluded.provider_event_id;
    update public.email_subscriptions subscription
       set status = 'suppressed',
           updated_at = now()
     where subscription.empresa_id = v_outbox.empresa_id
       and subscription.email = v_outbox.recipient_email;
  end if;

  return jsonb_build_object(
    'accepted', true,
    'duplicate', false,
    'outboxId', v_outbox.id,
    'empresaId', v_outbox.empresa_id,
    'outboxUpdated', v_outbox_updated
  );
end;
$$;
revoke all on function public.apply_resend_delivery_webhook_event(text, text, text, timestamptz, jsonb)
  from public, anon, authenticated;
grant execute on function public.apply_resend_delivery_webhook_event(text, text, text, timestamptz, jsonb)
  to service_role;

commit;
