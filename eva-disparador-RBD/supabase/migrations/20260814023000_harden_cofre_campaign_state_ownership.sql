begin;

-- A tenant membership alone does not authorize lifecycle writes for a campaign
-- owned by another user. Preserve the public contract while enforcing ownership
-- before any privileged company/contact/event write.
create or replace function public.record_cofre_campaign_state(
  p_campaign_kind text,
  p_campaign_id uuid,
  p_product_key text,
  p_cnpj text,
  p_channel text,
  p_contact_key text,
  p_state text,
  p_metadata jsonb default '{}'::jsonb
)
returns public.crm_company_product_contacts
language plpgsql
security definer
set search_path = ''
as $$
declare
  empresa_id_value uuid;
  cnpj_value text := regexp_replace(coalesce(p_cnpj, ''), '[^0-9]', '', 'g');
  product_value text := lower(btrim(coalesce(p_product_key, '')));
  company_ref_value uuid;
  existing_state text;
  result_row public.crm_company_product_contacts;
begin
  if (select auth.uid()) is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if p_campaign_kind = 'whatsapp' then
    select campaign.empresa_id into empresa_id_value
    from public.blast_campaigns campaign
    where campaign.id = p_campaign_id
      and campaign.user_id = (select auth.uid());
  elsif p_campaign_kind = 'email' then
    select campaign.empresa_id into empresa_id_value
    from public.email_campaigns campaign
    where campaign.id = p_campaign_id
      and campaign.user_id = (select auth.uid());
  else
    raise exception 'invalid campaign kind' using errcode = '22023';
  end if;
  if empresa_id_value is null then
    if (p_campaign_kind = 'whatsapp' and exists (
      select 1 from public.blast_campaigns campaign where campaign.id = p_campaign_id
    )) or (p_campaign_kind = 'email' and exists (
      select 1 from public.email_campaigns campaign where campaign.id = p_campaign_id
    )) then
      raise exception 'campaign ownership required' using errcode = '42501';
    end if;
    raise exception 'campaign not found' using errcode = 'P0002';
  end if;
  if not private.crm_can_access_empresa(empresa_id_value) then
    raise exception 'campaign tenant access denied' using errcode = '42501';
  end if;
  if cnpj_value !~ '^[0-9]{14}$'
     or product_value !~ '^[a-z0-9][a-z0-9._-]{0,63}$'
     or p_channel not in ('whatsapp', 'email', 'other')
     or btrim(coalesce(p_contact_key, '')) !~ '^[a-f0-9]{64}$'
     or p_state not in ('new', 'contacted', 'responded', 'qualified', 'sold', 'paid', 'returned')
     or jsonb_typeof(coalesce(p_metadata, '{}'::jsonb)) <> 'object'
     or octet_length(coalesce(p_metadata, '{}'::jsonb)::text) > 8192 then
    raise exception 'invalid lifecycle payload' using errcode = '22023';
  end if;

  insert into public.crm_company_refs (empresa_id, cnpj_digits, source_key, last_seen_at)
  values (empresa_id_value, cnpj_value, 'cofre', now())
  on conflict (empresa_id, cnpj_digits) do update set last_seen_at = now()
  returning id into company_ref_value;

  select contact.lifecycle_state into existing_state
  from public.crm_company_product_contacts contact
  where contact.empresa_id = empresa_id_value
    and contact.product_key = product_value
    and contact.cnpj_digits = cnpj_value
    and contact.channel = p_channel
    and contact.contact_key = btrim(p_contact_key)
  for update;

  if existing_state is not null and p_state <> 'returned' and
     array_position(array['new','contacted','responded','qualified','sold','paid','returned'], p_state) <
     array_position(array['new','contacted','responded','qualified','sold','paid','returned'], existing_state) then
    raise exception 'lifecycle state cannot move backwards' using errcode = '22023';
  end if;

  insert into public.crm_company_product_contacts (
    empresa_id, company_ref_id, cnpj_digits, product_key, channel, contact_key,
    lifecycle_state, last_campaign_kind, last_campaign_id, last_actor_user_id,
    first_contacted_at, last_state_at, metadata
  ) values (
    empresa_id_value, company_ref_value, cnpj_value, product_value, p_channel,
    btrim(p_contact_key), p_state, p_campaign_kind, p_campaign_id, (select auth.uid()),
    case when p_state <> 'new' then now() else null end, now(), coalesce(p_metadata, '{}'::jsonb)
  )
  on conflict (empresa_id, product_key, cnpj_digits, channel, contact_key) do update
  set lifecycle_state = excluded.lifecycle_state,
      last_campaign_kind = excluded.last_campaign_kind,
      last_campaign_id = excluded.last_campaign_id,
      last_actor_user_id = excluded.last_actor_user_id,
      first_contacted_at = coalesce(public.crm_company_product_contacts.first_contacted_at, excluded.first_contacted_at),
      last_state_at = now(),
      metadata = public.crm_company_product_contacts.metadata || excluded.metadata,
      updated_at = now()
  returning * into result_row;

  insert into public.crm_company_events (
    empresa_id, company_ref_id, cnpj_digits, event_type, campaign_id,
    actor_user_id, metadata
  ) values (
    empresa_id_value, company_ref_value, cnpj_value, 'campaign_' || p_state,
    p_campaign_id, (select auth.uid()),
    jsonb_build_object('product_key', product_value, 'channel', p_channel,
      'contact_key', btrim(p_contact_key), 'campaign_kind', p_campaign_kind) || coalesce(p_metadata, '{}'::jsonb)
  );
  return result_row;
end $$;
revoke all on function public.record_cofre_campaign_state(text, uuid, text, text, text, text, text, jsonb)
  from public, anon;
grant execute on function public.record_cofre_campaign_state(text, uuid, text, text, text, text, text, jsonb)
  to authenticated, service_role;

commit;
