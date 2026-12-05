begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.
-- Note: the Portuguese literals in the segment name/description and in the
-- replaced-draft error message are kept byte-for-byte as recorded in production
-- (double-encoded UTF-8), as are the '\\D' regex literals.

create or replace function public.replace_draft_blast_campaign_with_cnpj_queue(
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
  v_old public.blast_campaigns%rowtype;
  v_new_campaign_id uuid;
  v_new_segment_id uuid;
  v_filtered_contacts jsonb;
  v_result jsonb;
begin
  select * into v_old
  from public.blast_campaigns
  where id = p_campaign_id
  for update;

  if v_old.id is null
     or v_old.status <> 'pending'
     or v_old.approval_status <> 'draft'
     or coalesce(v_old.sent_count, 0) <> 0
     or v_old.started_at is not null then
    raise exception 'source campaign must be an untouched pending draft' using errcode = '55000';
  end if;
  if exists (
    select 1 from public.blast_contacts
    where campaign_id = p_campaign_id
      and (sent_at is not null or claimed_at is not null or attempt_count > 0 or status <> 'pending')
  ) then
    raise exception 'source campaign contacts are no longer safe to replace' using errcode = '55000';
  end if;

  select coalesce(jsonb_agg(candidate.item order by candidate.ordinality), '[]'::jsonb)
    into v_filtered_contacts
  from jsonb_array_elements(p_contacts) with ordinality as candidate(item, ordinality)
  where not exists (
    select 1
    from public.blast_contacts old_contact
    where old_contact.campaign_id = p_campaign_id
      and old_contact.destination_hash = encode(
        extensions.digest(
          case
            when length(regexp_replace(coalesce(candidate.item ->> 'phone_digits', ''), '\\D', '', 'g')) in (10, 11)
              then '55' || regexp_replace(coalesce(candidate.item ->> 'phone_digits', ''), '\\D', '', 'g')
            else regexp_replace(coalesce(candidate.item ->> 'phone_digits', ''), '\\D', '', 'g')
          end,
          'sha256'
        ),
        'hex'
      )
  );

  if jsonb_array_length(v_filtered_contacts) < p_expected_count then
    raise exception 'not enough new candidates after excluding the previous queue' using errcode = 'P0002';
  end if;

  insert into public.crm_campaign_segments (
    empresa_id, name, description, channel, filters, source_kind,
    product_key, created_by
  ) values (
    v_old.empresa_id,
    'Mobi Empresas - Curitiba - 50 CNPJs - ' || current_date::text || ' â€” pÃºblico',
    'PÃºblico empresarial ativo, consentido e validado por CNPJ no Cofre.',
    'whatsapp',
    jsonb_build_object(
      'source', 'cofre_ifood_curitiba_cnpj', 'city', 'Curitiba', 'state', 'PR',
      'active_only', true, 'cnpj_required', true,
      'consent', 'owner_attestation', 'exclude_previously_contacted', true,
      'limit', p_expected_count
    ),
    'cofre',
    coalesce(v_old.product_key, 'mobi_telemedicina_empresarial'),
    v_old.user_id
  ) returning id into v_new_segment_id;

  insert into public.blast_campaigns (
    agent_id, user_id, empresa_id, name, status, total_contacts,
    sent_count, error_count, batch_size, interval_seconds, scheduled_at,
    device_id, channel, segment_id, approval_status, source_type,
    source_query, source_snapshot, offered_product, product_key,
    estimated_duration_seconds, estimated_response_rate, estimated_conversion_rate,
    attribution_stage_id
  ) values (
    v_old.agent_id,
    v_old.user_id,
    v_old.empresa_id,
    'Piloto Mobi Empresas - Curitiba - 50 CNPJs - ' || current_date::text,
    'pending',
    0,
    0,
    0,
    1,
    180,
    null,
    v_old.device_id,
    coalesce(v_old.channel, 'whatsapp'),
    v_new_segment_id,
    'draft',
    'eva_master_leads',
    jsonb_build_object(
      'source', 'cofre_ifood_curitiba_cnpj', 'city', 'Curitiba', 'state', 'PR',
      'active_only', true, 'cnpj_required', true, 'limit', p_expected_count
    ),
    '{}'::jsonb,
    v_old.offered_product,
    coalesce(v_old.product_key, 'mobi_telemedicina_empresarial'),
    greatest(p_expected_count - 1, 0) * 180,
    v_old.estimated_response_rate,
    v_old.estimated_conversion_rate,
    v_old.attribution_stage_id
  ) returning id into v_new_campaign_id;

  v_result := public.replace_draft_blast_audience_from_cofre(
    v_new_campaign_id,
    v_filtered_contacts,
    p_expected_count
  );

  delete from public.blast_contacts
  where campaign_id = p_campaign_id;

  update public.blast_campaigns
  set status = 'completed',
      total_contacts = 0,
      completed_at = now(),
      scheduled_at = null,
      error_message = 'Rascunho substituÃ­do com seguranÃ§a pela campanha ' || v_new_campaign_id::text
  where id = p_campaign_id;

  return v_result || jsonb_build_object(
    'previous_campaign_id', p_campaign_id,
    'campaign_id', v_new_campaign_id,
    'previous_contacts_removed', true
  );
end;
$$;

revoke all on function public.replace_draft_blast_campaign_with_cnpj_queue(uuid, jsonb, integer)
  from public, anon, authenticated;
grant execute on function public.replace_draft_blast_campaign_with_cnpj_queue(uuid, jsonb, integer)
  to service_role;

commit;
