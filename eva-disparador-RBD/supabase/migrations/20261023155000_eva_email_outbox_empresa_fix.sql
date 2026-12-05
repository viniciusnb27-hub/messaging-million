begin;

-- Forward-fix: public.start_email_campaign queued deliveries without empresa_id.
--
-- Production's email_delivery_outbox.empresa_id is NOT NULL (20260803051254)
-- and private.assert_email_outbox_empresa rejects any campaign row whose
-- empresa_id differs from the campaign's (email_outbox_empresa_mismatch), so
-- starting an e-mail campaign with pending recipients fails in production.
-- E-mail stays disabled by flag; this only makes the start RPC valid again.
--
-- The body is production's current definition (20260907190000) with one
-- change: the outbox insert also writes campaign_row.empresa_id. Signature,
-- SECURITY DEFINER, search_path and grants are unchanged.

create or replace function public.start_email_campaign(p_campaign_id uuid)
 returns public.email_campaigns
 language plpgsql
 security definer
 set search_path to ''
as $function$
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
  insert into public.email_delivery_outbox (user_id, empresa_id, campaign_id, recipient_id, category, recipient_email, idempotency_key, next_attempt_at)
    select campaign_row.user_id, campaign_row.empresa_id, campaign_row.id, recipient.id, campaign_row.category, recipient.email,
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
$function$;

commit;
