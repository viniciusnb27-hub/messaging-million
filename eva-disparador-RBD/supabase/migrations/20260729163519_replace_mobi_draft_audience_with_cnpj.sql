begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.
-- Note: the regex literals '\\D' and '\\1' are kept byte-for-byte as recorded in
-- production (double backslash). A later version redefines these functions.

create or replace function private.crm_is_valid_cnpj(p_value text)
returns boolean
language plpgsql
immutable
strict
set search_path = ''
as $$
declare
  v_digits text := regexp_replace(p_value, '\\D', '', 'g');
  v_sum integer := 0;
  v_mod integer;
  v_digit_1 integer;
  v_digit_2 integer;
  v_weights_1 integer[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  v_weights_2 integer[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
  i integer;
begin
  if v_digits !~ '^[0-9]{14}$' or v_digits ~ '^([0-9])\\1{13}$' then
    return false;
  end if;

  for i in 1..12 loop
    v_sum := v_sum + substr(v_digits, i, 1)::integer * v_weights_1[i];
  end loop;
  v_mod := v_sum % 11;
  v_digit_1 := case when v_mod < 2 then 0 else 11 - v_mod end;
  if v_digit_1 <> substr(v_digits, 13, 1)::integer then
    return false;
  end if;

  v_sum := 0;
  for i in 1..13 loop
    v_sum := v_sum + substr(v_digits, i, 1)::integer * v_weights_2[i];
  end loop;
  v_mod := v_sum % 11;
  v_digit_2 := case when v_mod < 2 then 0 else 11 - v_mod end;
  return v_digit_2 = substr(v_digits, 14, 1)::integer;
end;
$$;

revoke all on function private.crm_is_valid_cnpj(text) from public, anon, authenticated;
grant execute on function private.crm_is_valid_cnpj(text) to service_role;

create or replace function public.replace_draft_blast_audience_from_cofre(
  p_campaign_id uuid,
  p_contacts jsonb,
  p_expected_count integer default 50
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_campaign public.blast_campaigns%rowtype;
  v_pipeline_id uuid;
  v_stage_id uuid;
  v_old_snapshot_id uuid;
  v_new_snapshot_id uuid;
  v_old_hashes text[] := array[]::text[];
  v_item jsonb;
  v_cnpj text;
  v_phone text;
  v_hash text;
  v_name text;
  v_email text;
  v_source_ref text;
  v_source_updated_at timestamptz;
  v_company_ref_id uuid;
  v_lead_id uuid;
  v_cnpj_lead_id uuid;
  v_phone_lead_id uuid;
  v_origin_lead_id uuid;
  v_preference text;
  v_recipient_id uuid;
  v_selected integer := 0;
  v_rejected integer := 0;
  v_content_hash text;
begin
  if p_expected_count not between 1 and 1000 then
    raise exception 'expected_count must be between 1 and 1000' using errcode = '22023';
  end if;
  if jsonb_typeof(p_contacts) <> 'array' or jsonb_array_length(p_contacts) < p_expected_count then
    raise exception 'candidate payload does not contain enough rows' using errcode = '22023';
  end if;

  select * into v_campaign
  from public.blast_campaigns
  where id = p_campaign_id
  for update;

  if v_campaign.id is null
     or v_campaign.status <> 'pending'
     or v_campaign.approval_status <> 'draft'
     or coalesce(v_campaign.sent_count, 0) <> 0
     or v_campaign.started_at is not null then
    raise exception 'campaign must be an untouched pending draft' using errcode = '55000';
  end if;
  if exists (
    select 1 from public.blast_contacts
    where campaign_id = p_campaign_id
      and (sent_at is not null or claimed_at is not null or attempt_count > 0 or status <> 'pending')
  ) then
    raise exception 'campaign contacts are no longer safe to replace' using errcode = '55000';
  end if;

  select agent.crm_pipeline_id, agent.crm_default_stage_id
    into v_pipeline_id, v_stage_id
  from public.agents agent
  where agent.id = v_campaign.agent_id
    and agent.empresa_id = v_campaign.empresa_id
    and agent.status = 'active';
  if v_pipeline_id is null or v_stage_id is null then
    raise exception 'campaign agent has no active CRM route' using errcode = '55000';
  end if;

  select coalesce(array_agg(destination_hash), array[]::text[])
    into v_old_hashes
  from public.blast_contacts
  where campaign_id = p_campaign_id;

  v_old_snapshot_id := v_campaign.snapshot_id;
  insert into public.crm_campaign_snapshots (
    empresa_id, segment_id, campaign_kind, campaign_id, captured_by,
    filters, recipient_count, product_key
  ) values (
    v_campaign.empresa_id,
    v_campaign.segment_id,
    'whatsapp',
    v_campaign.id,
    v_campaign.user_id,
    jsonb_build_object(
      'source', 'cofre_ifood_curitiba_cnpj',
      'city', 'Curitiba',
      'state', 'PR',
      'active_only', true,
      'cnpj_required', true,
      'consent', 'owner_attestation',
      'exclude_previously_contacted', true,
      'limit', p_expected_count
    ),
    0,
    coalesce(v_campaign.product_key, 'mobi_telemedicina_empresarial')
  ) returning id into v_new_snapshot_id;

  for v_item in select value from jsonb_array_elements(p_contacts) loop
    exit when v_selected >= p_expected_count;

    v_cnpj := regexp_replace(coalesce(v_item ->> 'cnpj_digits', ''), '\\D', '', 'g');
    v_phone := regexp_replace(coalesce(v_item ->> 'phone_digits', ''), '\\D', '', 'g');
    v_name := nullif(btrim(coalesce(v_item ->> 'name', '')), '');
    v_email := nullif(lower(btrim(coalesce(v_item ->> 'email', ''))), '');
    v_source_ref := nullif(btrim(coalesce(v_item ->> 'source_lead_ref', '')), '');
    v_source_updated_at := coalesce((v_item ->> 'source_updated_at')::timestamptz, now());

    if length(v_phone) in (10, 11) then v_phone := '55' || v_phone; end if;
    if not private.crm_is_valid_cnpj(v_cnpj)
       or v_phone !~ '^55[0-9]{10,11}$'
       or v_name is null
       or v_source_ref is null
       or lower(coalesce(v_item ->> 'city', '')) <> 'curitiba'
       or upper(coalesce(v_item ->> 'state_code', '')) <> 'PR'
       or coalesce(v_item ->> 'registration_status', '') <> '02' then
      v_rejected := v_rejected + 1;
      continue;
    end if;

    v_hash := encode(extensions.digest(v_phone, 'sha256'), 'hex');
    if v_hash = any(v_old_hashes)
       or exists (
         select 1 from public.crm_campaign_snapshot_recipients recipient
         where recipient.snapshot_id = v_new_snapshot_id
           and (recipient.cnpj_digits = v_cnpj or recipient.destination_hash = v_hash)
       )
       or exists (
         select 1
         from public.blast_contacts previous_contact
         join public.blast_campaigns previous_campaign on previous_campaign.id = previous_contact.campaign_id
         where previous_campaign.empresa_id = v_campaign.empresa_id
           and previous_contact.campaign_id <> p_campaign_id
           and previous_contact.status in ('sent', 'replied', 'delivery_unknown')
           and (previous_contact.destination_hash = v_hash or previous_contact.cnpj_digits = v_cnpj)
       )
       or exists (
         select 1 from public.crm_contact_suppressions suppression
         where suppression.empresa_id = v_campaign.empresa_id
           and suppression.active
           and suppression.channel in ('all', 'whatsapp')
           and (suppression.cnpj_digits = v_cnpj or suppression.destination_hash = v_hash)
       ) then
      v_rejected := v_rejected + 1;
      continue;
    end if;

    v_cnpj_lead_id := null;
    v_phone_lead_id := null;
    v_origin_lead_id := null;
    select identity_row.lead_id into v_cnpj_lead_id
    from public.crm_lead_identities identity_row
    where identity_row.empresa_id = v_campaign.empresa_id
      and identity_row.kind = 'cnpj'
      and identity_row.canonical_value = v_cnpj;
    select identity_row.lead_id into v_phone_lead_id
    from public.crm_lead_identities identity_row
    where identity_row.empresa_id = v_campaign.empresa_id
      and identity_row.kind = 'phone'
      and identity_row.canonical_value = v_phone;
    select origin.lead_id into v_origin_lead_id
    from public.crm_lead_origins origin
    where origin.empresa_id = v_campaign.empresa_id
      and origin.source = 'cofre_ifood_curitiba_cnpj'
      and origin.external_id = v_source_ref;

    if (v_cnpj_lead_id is not null and v_phone_lead_id is not null and v_cnpj_lead_id <> v_phone_lead_id)
       or (v_origin_lead_id is not null and v_cnpj_lead_id is not null and v_origin_lead_id <> v_cnpj_lead_id)
       or (v_origin_lead_id is not null and v_phone_lead_id is not null and v_origin_lead_id <> v_phone_lead_id) then
      v_rejected := v_rejected + 1;
      continue;
    end if;
    v_lead_id := coalesce(v_cnpj_lead_id, v_phone_lead_id, v_origin_lead_id);

    insert into public.crm_company_refs (
      empresa_id, cnpj_digits, source_key, source_lead_ref, display_name,
      source_updated_at, last_seen_at
    ) values (
      v_campaign.empresa_id, v_cnpj, 'cofre', v_source_ref, v_name,
      v_source_updated_at, now()
    )
    on conflict (empresa_id, cnpj_digits) do update
      set source_lead_ref = coalesce(public.crm_company_refs.source_lead_ref, excluded.source_lead_ref),
          display_name = coalesce(public.crm_company_refs.display_name, excluded.display_name),
          source_updated_at = greatest(public.crm_company_refs.source_updated_at, excluded.source_updated_at),
          last_seen_at = now()
    returning id into v_company_ref_id;

    if v_lead_id is null then
      insert into public.crm_leads (
        pipeline_id, stage_id, contact_name, contact_number, primary_email,
        empresa_id, company_ref_id, lifecycle_status, routing_status, routing_source
      ) values (
        v_pipeline_id, v_stage_id, v_name, v_phone, v_email,
        v_campaign.empresa_id, v_company_ref_id, 'active', 'unrouted', 'cofre_campaign_import'
      ) returning id into v_lead_id;
    else
      update public.crm_leads
      set company_ref_id = coalesce(company_ref_id, v_company_ref_id),
          contact_number = coalesce(nullif(contact_number, ''), v_phone),
          primary_email = coalesce(nullif(primary_email, ''), v_email),
          lifecycle_status = 'active',
          updated_at = now()
      where id = v_lead_id and empresa_id = v_campaign.empresa_id;
    end if;

    if exists (
      select 1 from public.crm_contact_suppressions suppression
      where suppression.empresa_id = v_campaign.empresa_id
        and suppression.active
        and suppression.channel in ('all', 'whatsapp')
        and suppression.lead_id = v_lead_id
    ) then
      v_rejected := v_rejected + 1;
      continue;
    end if;

    insert into public.crm_lead_identities (
      empresa_id, lead_id, kind, canonical_value, display_value, verified_at, last_seen_at
    ) values (
      v_campaign.empresa_id, v_lead_id, 'cnpj', v_cnpj, v_cnpj, v_source_updated_at, now()
    ) on conflict (empresa_id, kind, canonical_value) do update
      set last_seen_at = now(), verified_at = greatest(public.crm_lead_identities.verified_at, excluded.verified_at);
    insert into public.crm_lead_identities (
      empresa_id, lead_id, kind, canonical_value, display_value, verified_at, last_seen_at
    ) values (
      v_campaign.empresa_id, v_lead_id, 'phone', v_phone, v_phone, v_source_updated_at, now()
    ) on conflict (empresa_id, kind, canonical_value) do update
      set last_seen_at = now(), verified_at = greatest(public.crm_lead_identities.verified_at, excluded.verified_at);

    insert into public.crm_lead_origins (
      empresa_id, lead_id, source, external_id, attribution, last_seen_at
    ) values (
      v_campaign.empresa_id,
      v_lead_id,
      'cofre_ifood_curitiba_cnpj',
      v_source_ref,
      jsonb_build_object(
        'city', 'Curitiba', 'state', 'PR', 'cnpj', v_cnpj,
        'cnae', v_item ->> 'cnae', 'source', 'eva_master_leads'
      ),
      v_source_updated_at
    ) on conflict (empresa_id, source, external_id) do update
      set last_seen_at = greatest(public.crm_lead_origins.last_seen_at, excluded.last_seen_at),
          attribution = public.crm_lead_origins.attribution || excluded.attribution;

    select preference.preference into v_preference
    from public.crm_contact_preferences preference
    where preference.empresa_id = v_campaign.empresa_id
      and preference.lead_id = v_lead_id
      and preference.channel = 'whatsapp';
    if v_preference is null then
      insert into public.crm_contact_preferences (
        empresa_id, lead_id, channel, preference, legal_basis, source, captured_at, evidence
      ) values (
        v_campaign.empresa_id,
        v_lead_id,
        'whatsapp',
        'opted_in',
        'consent',
        'owner_attestation:cofre_ifood_curitiba_cnpj',
        now(),
        jsonb_build_object(
          'attestation_date', current_date,
          'scope', 'Base iFood autorizada para contato WhatsApp da Mobi Medical',
          'original_opt_in_timestamp_available', false,
          'cnpj_required', true
        )
      );
    elsif v_preference <> 'opted_in' then
      v_rejected := v_rejected + 1;
      continue;
    end if;

    insert into public.crm_campaign_snapshot_recipients (
      snapshot_id, empresa_id, lead_id, channel, destination,
      company_ref_id, cnpj_digits, source_lead_ref, source_updated_at,
      destination_normalized, destination_hash, product_key, contact_key
    ) values (
      v_new_snapshot_id, v_campaign.empresa_id, v_lead_id, 'whatsapp', v_phone || '@s.whatsapp.net',
      v_company_ref_id, v_cnpj, v_source_ref, v_source_updated_at,
      v_phone, v_hash, coalesce(v_campaign.product_key, 'mobi_telemedicina_empresarial'), v_hash
    ) returning id into v_recipient_id;

    insert into public.blast_contacts (
      campaign_id, phone, name, custom_vars, metadata, lead_id,
      snapshot_recipient_id, source_system, source_lead_id, source_cnpj_digits,
      source_person_type, company_ref_id, cnpj_digits, destination_hash
    ) values (
      v_campaign.id,
      v_phone || '@s.whatsapp.net',
      v_name,
      jsonb_build_object(
        'origem', 'cofre_ifood_curitiba_cnpj', 'cidade', 'Curitiba',
        'uf', 'PR', 'cnpj', v_cnpj, 'cnae', v_item ->> 'cnae',
        'oferta', v_campaign.offered_product
      ),
      jsonb_build_object('audience_version', 2, 'security_validated', true),
      v_lead_id,
      v_recipient_id,
      'eva_master_leads',
      case when v_source_ref ~ '^[0-9]+$' then v_source_ref::bigint else null end,
      v_cnpj,
      'pj',
      v_company_ref_id,
      v_cnpj,
      v_hash
    );

    insert into public.crm_company_events (
      empresa_id, company_ref_id, cnpj_digits, event_type, campaign_id, metadata
    ) values (
      v_campaign.empresa_id, v_company_ref_id, v_cnpj,
      'campaign_selected', v_campaign.id,
      jsonb_build_object('source', 'cofre_ifood_curitiba_cnpj', 'snapshot_id', v_new_snapshot_id)
    );

    v_selected := v_selected + 1;
  end loop;

  if v_selected <> p_expected_count then
    raise exception 'only % eligible contacts remained after validation; expected %', v_selected, p_expected_count
      using errcode = 'P0002';
  end if;

  delete from public.blast_contacts
  where campaign_id = p_campaign_id
    and snapshot_recipient_id in (
      select recipient.id from public.crm_campaign_snapshot_recipients recipient
      where recipient.snapshot_id = v_old_snapshot_id
    );

  select encode(
    extensions.digest(
      string_agg(concat_ws(':', recipient.cnpj_digits, recipient.destination_hash), '|' order by recipient.cnpj_digits),
      'sha256'
    ),
    'hex'
  ) into v_content_hash
  from public.crm_campaign_snapshot_recipients recipient
  where recipient.snapshot_id = v_new_snapshot_id;

  update public.crm_campaign_snapshots
  set recipient_count = v_selected,
      content_hash = v_content_hash,
      finalized_at = now()
  where id = v_new_snapshot_id;

  update public.blast_campaigns
  set name = 'Piloto Mobi Empresas - Curitiba - 50 CNPJs - ' || current_date::text,
      total_contacts = v_selected,
      sent_count = 0,
      error_count = 0,
      batch_size = 1,
      interval_seconds = 180,
      scheduled_at = null,
      snapshot_id = v_new_snapshot_id,
      source_type = 'eva_master_leads',
      source_query = jsonb_build_object(
        'source', 'cofre_ifood_curitiba_cnpj', 'city', 'Curitiba', 'state', 'PR',
        'active_only', true, 'cnpj_required', true, 'limit', v_selected
      ),
      source_snapshot = jsonb_build_object(
        'snapshot_id', v_new_snapshot_id, 'previous_snapshot_id', v_old_snapshot_id,
        'recipient_count', v_selected, 'captured_at', now(), 'immutable', true,
        'security_validated', true
      ),
      estimated_duration_seconds = greatest(v_selected - 1, 0) * 180,
      error_message = null
  where id = p_campaign_id;

  return jsonb_build_object(
    'campaign_id', p_campaign_id,
    'previous_snapshot_id', v_old_snapshot_id,
    'snapshot_id', v_new_snapshot_id,
    'recipient_count', v_selected,
    'rejected_candidates', v_rejected,
    'status', 'pending',
    'approval_status', 'draft',
    'sent_count', 0
  );
end;
$$;

revoke all on function public.replace_draft_blast_audience_from_cofre(uuid, jsonb, integer)
  from public, anon, authenticated;
grant execute on function public.replace_draft_blast_audience_from_cofre(uuid, jsonb, integer)
  to service_role;

commit;
