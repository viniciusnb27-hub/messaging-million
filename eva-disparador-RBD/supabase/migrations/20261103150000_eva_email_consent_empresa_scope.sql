begin;

-- Forward-fix: consentimento e supressão de e-mail por empresa.
--
-- 20260803051254 tornou email_subscriptions.empresa_id e email_suppressions.empresa_id
-- NOT NULL e trocou as chaves únicas para (empresa_id, email, topic) e (empresa_id, email).
-- Duas funções continuaram no modelo antigo, por user_id:
--   * eva_import_email_campaign_recipients gravava a inscrição sem empresa_id e com
--     ON CONFLICT (user_id, email, topic), chave que não existe mais: toda importação de
--     campanha de marketing falhava em produção.
--   * start_email_campaign conferia inscrição e supressão por user_id: uma supressão gravada
--     por outro usuário da mesma empresa (descadastro, bounce, reclamação) não bloqueava o envio.
-- E-mail segue desligado por flag; esta migration só deixa os dois caminhos válidos.
--
-- Corpos copiados da definição atual de produção, com a troca user_id -> empresa_id.
-- Assinatura, SECURITY DEFINER, search_path e grants mantidos.
-- padrao-eva: nome-livre funções existentes chamadas pela Edge; renomear quebraria o contrato.

-- SECURITY DEFINER (justificativa): grava inscrição e destinatários em nome do dono da campanha
-- depois de revalidar o vínculo com a empresa na mesma transação; EXECUTE só para service_role.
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
    -- do nothing: quem já se descadastrou na empresa continua descadastrado.
    insert into public.email_subscriptions (empresa_id, user_id, email, topic, status, consent_source, consented_at)
    select campaign_row.empresa_id, p_user_id, incoming.email, campaign_row.topic, 'subscribed',
      incoming.consent_source, incoming.consented_at
    from incoming
    where campaign_row.category = 'marketing'
    on conflict (empresa_id, email, topic) do nothing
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

-- SECURITY DEFINER (justificativa): enfileira na outbox, que o cliente não grava; confere dono
-- e vínculo ativo com a empresa antes; EXECUTE só para authenticated.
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
        or exists (select 1 from public.email_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.email = recipient.email)
        or not exists (select 1 from public.email_subscriptions subscription where subscription.empresa_id = campaign_row.empresa_id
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
        and not exists (select 1 from public.email_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.email = recipient.email)
        and exists (select 1 from public.email_subscriptions subscription where subscription.empresa_id = campaign_row.empresa_id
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

revoke all on function public.start_email_campaign(uuid) from public, anon;
grant execute on function public.start_email_campaign(uuid) to authenticated;

commit;
