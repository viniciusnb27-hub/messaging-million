-- Site/landing MobiMedical ligados à Eva: sinais de anúncio do navegador e estado real das conexões.
--
-- 1. public.eva_lead_intake_ads_signals (service_role, chamada pela Edge lead-intake depois de
--    aceitar o formulário): grava fbp/fbc/fbclid/gclid/gbraid/wbraid e o aceite LGPD de anúncios
--    (texto + versão) do lead em private.eva_ads_lead_attribution, e alinha o event_id do Lead
--    pendente da Conversions API com o eventID do Pixel do navegador (deduplicação).
-- 2. public.eva_acquisition_connections (authenticated, gestor da empresa): estado das seis
--    conexões da tela de Aquisição (meta_lead_ads, meta_pixel, meta_capi, google_ads,
--    landing_page, site), no formato AcquisitionConnectionStatus. Nunca devolve valor de segredo.
--
-- Nenhuma flag nova ou ligada, nenhum provedor chamado, nenhum envio externo.
-- SECURITY DEFINER (justificativa): as duas leem/gravam em private (credenciais, fontes, fila de
-- conversões), que a API não alcança; a primeira só executa para service_role e a segunda confere
-- crm_can_manage_empresa; ambas com revoke from public.

begin;

create or replace function public.eva_lead_intake_ads_signals(
  p_source_key text, p_lead_id uuid, p_payload jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_source private.eva_lead_intake_sources;
  v_p jsonb := case when jsonb_typeof(p_payload) = 'object' then p_payload else '{}'::jsonb end;
  v_signals jsonb := '{}'::jsonb;
  v_consent jsonb := null;
  v_version text;
  v_event text;
  v_key text;
  v_value text;
  v_updated integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_source from private.eva_lead_intake_sources
   where source_key = lower(btrim(coalesce(p_source_key, ''))) and active;
  if not found or p_lead_id is null
     or not exists (select 1 from public.crm_leads l
                     where l.id = p_lead_id and l.empresa_id = v_source.empresa_id) then
    return jsonb_build_object('recorded', false, 'code', 'lead_not_found');
  end if;

  -- Só valores no formato esperado entram (o resto é descartado, nunca derruba o lead).
  foreach v_key in array array['fbclid', 'gclid', 'gbraid', 'wbraid'] loop
    v_value := btrim(coalesce(v_p ->> v_key, ''));
    if v_value ~ '^[A-Za-z0-9_-]+$' and char_length(v_value) between 8 and 500 then
      v_signals := v_signals || jsonb_build_object(v_key, v_value);
    end if;
  end loop;
  v_value := btrim(coalesce(v_p ->> 'fbc', ''));
  if v_value ~ '^fb\.[0-9]\.[0-9]{10,16}\.[A-Za-z0-9_-]+$' and char_length(v_value) <= 540 then
    v_signals := v_signals || jsonb_build_object('fbc', v_value);
  end if;
  v_value := btrim(coalesce(v_p ->> 'fbp', ''));
  if v_value ~ '^fb\.[0-9]\.[0-9]{10,16}\.[0-9]{5,24}$' then
    v_signals := v_signals || jsonb_build_object('fbp', v_value);
  end if;
  foreach v_key in array array['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'] loop
    v_value := left(btrim(coalesce(v_p ->> v_key, '')), 200);
    if v_value <> '' then
      v_signals := v_signals || jsonb_build_object(v_key, v_value);
    end if;
  end loop;

  -- Aceite próprio para anúncios (separado do aceite de contato). Ausente = nada muda.
  v_version := left(btrim(coalesce(v_p ->> 'ads_consent_version', '')), 40);
  if lower(coalesce(v_p ->> 'ads_consent', '')) in ('true', 'on', '1')
     and v_version ~ '^[A-Za-z0-9._:-]{1,40}$' then
    v_consent := jsonb_build_object('granted', true, 'version', v_version);
  end if;

  if v_signals <> '{}'::jsonb or v_consent is not null then
    perform public.eva_ads_lead_attribution_record(
      v_source.empresa_id, p_lead_id, v_signals, v_consent, 'SITE_FORM');
  end if;

  -- Mesmo event_id do Pixel (eventID = submission_id): a Meta conta um Lead só.
  v_event := lower(left(regexp_replace(btrim(coalesce(v_p ->> 'event_id', '')),
                                       '[^A-Za-z0-9:_.-]', '', 'g'), 100));
  if v_event <> '' then
    update private.eva_ads_conversion_jobs
       set event_key = v_event, updated_at = now()
     where empresa_id = v_source.empresa_id and lead_id = p_lead_id
       and conversion = 'Lead' and status = 'PENDING';
    get diagnostics v_updated = row_count;
  end if;

  return jsonb_build_object('recorded', true, 'ads_consent', v_consent is not null,
    'signals', (select count(*) from jsonb_object_keys(v_signals)), 'event_aligned', v_updated);
end;
$$;
revoke all on function public.eva_lead_intake_ads_signals(text, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.eva_lead_intake_ads_signals(text, uuid, jsonb) to service_role;

create or replace function public.eva_acquisition_connections(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_capture boolean;
  v_conv boolean;
  v_google boolean;
  v_pixel_id boolean;
  v_capi_creds boolean;
  v_google_creds boolean;
  v_pixel_seen timestamptz;
  v_capi_sent timestamptz;
  v_capi_err text;
  v_google_err text;
  v_meta_src boolean;
  v_meta_last timestamptz;
  v_site_src boolean;
  v_site_last timestamptz;
  v_land_src boolean;
  v_land_last timestamptz;
begin
  if p_empresa_id is null or not coalesce(private.crm_can_manage_empresa(p_empresa_id), false) then
    raise exception 'acquisition_connections_forbidden' using errcode = '42501';
  end if;
  v_capture := private.eva_chips_flag(p_empresa_id, 'eva.lead_capture_ads');
  v_conv := private.eva_chips_flag(p_empresa_id, 'eva.ads_conversions');
  v_google := private.eva_chips_flag(p_empresa_id, 'eva.google_ads_sync');

  select coalesce(bool_or(c.secret_name = 'META_CAPI_PIXEL_ID'), false),
         coalesce(bool_or(c.secret_name = 'META_CAPI_PIXEL_ID'), false)
           and coalesce(bool_or(c.secret_name = 'META_CAPI_ACCESS_TOKEN'), false)
    into v_pixel_id, v_capi_creds
    from private.eva_ads_integration_credentials c where c.empresa_id = p_empresa_id;
  select count(*) filter (where k.required and s.secret_name is not null) = count(*) filter (where k.required)
    into v_google_creds
    from private.eva_ads_credential_catalog() k
    left join private.eva_ads_integration_credentials s
      on s.empresa_id = p_empresa_id and s.secret_name = k.secret_name
   where k.channel = 'google_ads';

  select max(a.updated_at) into v_pixel_seen
    from private.eva_ads_lead_attribution a where a.empresa_id = p_empresa_id and a.fbp is not null;
  select max(j.finished_at) into v_capi_sent
    from private.eva_ads_conversion_jobs j
   where j.empresa_id = p_empresa_id and j.destination = 'META' and j.status = 'SUCCEEDED';
  select coalesce(
           (select j.last_code from private.eva_ads_conversion_jobs j
             where j.empresa_id = p_empresa_id and j.destination = 'META' and j.status = 'FAILED'
               and j.updated_at > now() - interval '7 days'
               and not exists (select 1 from private.eva_ads_conversion_jobs ok
                                where ok.empresa_id = j.empresa_id and ok.destination = 'META'
                                  and ok.status = 'SUCCEEDED' and ok.finished_at > j.updated_at)
             order by j.updated_at desc limit 1),
           (select c.reason from private.eva_ads_integration_checks c
             where c.empresa_id = p_empresa_id and c.channel = 'conversions' and c.state = 'error'))
    into v_capi_err;
  select c.reason into v_google_err from private.eva_ads_integration_checks c
   where c.empresa_id = p_empresa_id and c.channel = 'google_ads' and c.state = 'error';

  select coalesce(bool_or(cardinality(s.meta_page_ids) > 0), false) into v_meta_src
    from private.eva_lead_intake_sources s where s.empresa_id = p_empresa_id and s.active;
  select max(t.received_at) into v_meta_last from public.crm_lead_acquisition_touches t
   where t.empresa_id = p_empresa_id and t.capture_kind = 'meta_lead_ads';
  select coalesce(bool_or(s.default_channel = 'SITE' and cardinality(s.allowed_origins) > 0), false),
         coalesce(bool_or(s.default_channel = 'LANDING' and cardinality(s.allowed_origins) > 0), false)
    into v_site_src, v_land_src
    from private.eva_lead_intake_sources s where s.empresa_id = p_empresa_id and s.active;
  select max(t.received_at) filter (where s.default_channel = 'SITE'),
         max(t.received_at) filter (where s.default_channel = 'LANDING')
    into v_site_last, v_land_last
    from public.crm_lead_acquisition_touches t
    join private.eva_lead_intake_sources s on s.id = t.source_id
   where t.empresa_id = p_empresa_id and t.capture_kind in ('form', 'whatsapp_link');

  return jsonb_build_array(
    jsonb_build_object('key', 'meta_lead_ads', 'secretsConfigured', null,
      'state', case when not (v_meta_src and v_capture) then 'not_configured'
                    when v_meta_last is not null then 'connected' else 'unknown' end,
      'lastLeadAt', v_meta_last, 'lastError', null),
    jsonb_build_object('key', 'meta_pixel', 'secretsConfigured', v_pixel_id,
      'state', case when v_pixel_seen is not null then 'connected'
                    when v_pixel_id then 'unknown' else 'not_configured' end,
      'lastLeadAt', v_pixel_seen, 'lastError', null),
    jsonb_build_object('key', 'meta_capi', 'secretsConfigured', v_capi_creds,
      'state', case when not v_capi_creds or not v_conv then 'not_configured'
                    when v_capi_err is not null then 'error' else 'connected' end,
      'lastLeadAt', v_capi_sent, 'lastError', case when v_capi_creds and v_conv then v_capi_err end),
    jsonb_build_object('key', 'google_ads', 'secretsConfigured', coalesce(v_google_creds, false),
      'state', case when not coalesce(v_google_creds, false) or not v_google then 'not_configured'
                    when v_google_err is not null then 'error' else 'connected' end,
      'lastLeadAt', null,
      'lastError', case when coalesce(v_google_creds, false) and v_google then v_google_err end),
    jsonb_build_object('key', 'landing_page', 'secretsConfigured', v_land_src,
      'state', case when v_land_src and v_capture then 'connected' else 'not_configured' end,
      'lastLeadAt', v_land_last, 'lastError', null),
    jsonb_build_object('key', 'site', 'secretsConfigured', v_site_src,
      'state', case when v_site_src and v_capture then 'connected' else 'not_configured' end,
      'lastLeadAt', v_site_last, 'lastError', null));
end;
$$;
revoke all on function public.eva_acquisition_connections(uuid) from public, anon;
grant execute on function public.eva_acquisition_connections(uuid) to authenticated;

commit;
