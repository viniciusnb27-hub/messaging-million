begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create or replace function private.crm_enqueue_campaign_journey(
  p_campaign_id uuid,
  p_contact_id uuid,
  p_event_type text,
  p_response_text text default null,
  p_message_variant text default null,
  p_key_suffix text default null
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private, extensions
as $$
declare
  v_campaign public.blast_campaigns%rowtype;
  v_contact public.blast_contacts%rowtype;
  v_journey_id uuid;
  v_key text;
begin
  select * into v_campaign
  from public.blast_campaigns
  where id = p_campaign_id;

  select * into v_contact
  from public.blast_contacts
  where id = p_contact_id;

  if v_campaign.id is null or v_contact.id is null then
    return;
  end if;

  v_key := concat(
    'campaign:', p_campaign_id::text,
    ':contact:', p_contact_id::text,
    ':', p_event_type,
    ':', coalesce(p_key_suffix, '0')
  );

  insert into public.crm_campaign_lead_journey (
    empresa_id,
    campaign_id,
    contact_id,
    source_system,
    source_lead_id,
    source_cnpj_digits,
    person_type,
    phone_hash,
    event_type,
    offered_product,
    message_variant,
    response_text,
    recorded_by,
    idempotency_key
  )
  values (
    v_campaign.empresa_id,
    p_campaign_id,
    p_contact_id,
    coalesce(
      v_contact.source_system,
      case when v_contact.source_cnpj_digits is not null then 'eva_leads' else 'upload' end
    ),
    v_contact.source_lead_id,
    v_contact.source_cnpj_digits,
    coalesce(
      v_contact.source_person_type,
      case when v_contact.source_cnpj_digits ~ '^[0-9]{14}$' then 'pj' else 'pf' end
    ),
    encode(
      extensions.digest(
        regexp_replace(coalesce(v_contact.phone, ''), '\D', '', 'g'),
        'sha256'
      ),
      'hex'
    ),
    p_event_type,
    v_campaign.offered_product,
    p_message_variant,
    nullif(left(coalesce(p_response_text, ''), 5000), ''),
    v_campaign.user_id,
    v_key
  )
  on conflict (idempotency_key) do update
  set response_text = excluded.response_text
  where public.crm_campaign_lead_journey.response_text is null
    and excluded.response_text is not null
  returning id into v_journey_id;

  if v_journey_id is not null then
    insert into private.crm_campaign_lead_sync_outbox (journey_id)
    values (v_journey_id)
    on conflict (journey_id) do nothing;
  end if;
end;
$$;

revoke all on function private.crm_enqueue_campaign_journey(
  uuid, uuid, text, text, text, text
) from public, anon, authenticated;
grant execute on function private.crm_enqueue_campaign_journey(
  uuid, uuid, text, text, text, text
) to service_role;

commit;
