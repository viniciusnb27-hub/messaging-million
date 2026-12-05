-- Prontidão da captação de anúncios (Trem 50, Frente B).
--
-- Motivo: em produção a flag eva.lead_capture_ads estava ligada sem nenhuma fonte em
-- private.eva_lead_intake_sources, e 5 jobs GOOGLE ficaram em PENDING para sempre porque o gatilho
-- eva_ads_conversion_on_ledger enfileirava META e GOOGLE, mas o worker só reivindica destinos
-- configurados. Esta migration (aditiva) mostra o que falta e para de enfileirar o que ninguém envia.
--
-- CONTRATO (usado pela tela de Integrações → Anúncios e pela Frente C, alerta ads:prerequisito_faltando)
--
-- 1. public.eva_acquisition_connections(p_empresa_id) — authenticated, gestor da empresa
--    (crm_can_manage_empresa). Devolve jsonb array; cada item:
--      { key, state, secretsConfigured, lastLeadAt, lastError, prerequisites: [{code, ok}] }
--    Itens: meta_lead_ads, meta_pixel, meta_capi, google_ads, landing_page, site, whatsapp_ctwa (novo).
--    O contrato dos 6 itens antigos não muda (só ganham `prerequisites`).
--    whatsapp_ctwa.state: 'connected' se há toque em crm_lead_acquisition_touches com capture_kind
--    em ('whatsapp_link','whatsapp_ctwa') nos últimos 7 dias; senão 'not_configured'.
--    prerequisites: lista de checagens; ok=false é algo ligado que não pode funcionar. Códigos:
--      sem_fonte               eva.lead_capture_ads ligada e nenhuma fonte ativa     (meta_lead_ads, whatsapp_ctwa)
--      sem_pagina_meta         captação ligada e fonte ANUNCIO_META ativa sem meta_page_ids  (meta_lead_ads)
--      sem_campanha_liberada   eva.ad_lead_approach ligada e nenhuma campanha enabled em
--                              eva_ad_lead_campaigns                                  (meta_lead_ads)
--      sem_credencial          eva.ads_conversions ligada sem pixel+token da Meta (meta_capi)
--      Google Ads fica fora desta fase (decisão do dono): sem prerequisites; ligar a flag
--      eva.ads_conversions_google basta para o Google voltar, sem código novo.
--    Item com prerequisites vazio = nada a checar. Nunca devolve valor de segredo.
--
-- 2. public.eva_acquisition_prerequisites_missing(p_empresa_id) — SÓ service_role. Devolve jsonb array
--    [{ item, code }] com os prerequisites ok=false (vazio quando está tudo certo). Não lança erro por
--    empresa sem nada ligado: devolve [].
--
-- 3. Flag eva.ads_conversions_google (OFF). O gatilho passa a enfileirar GOOGLE só com ela ligada;
--    META segue pela eva.ads_conversions. Compensação: jobs GOOGLE em PENDING de empresas com a flag
--    desligada viram SKIPPED com last_code='destination_disabled' (nada foi enviado; fila sem dado pessoal).
--
-- SECURITY DEFINER (justificativa): as funções leem private (credenciais, fontes, fila de conversões), que
-- a API não alcança. A pública para o gestor confere crm_can_manage_empresa; a do alerta exige service_role;
-- o miolo (private) não tem EXECUTE para a API. Nenhum provedor é chamado, nenhum segredo é lido.

begin;

-- dono: Ederson (liga quando a conta de conversão do Google estiver pronta e os tokens no Cofre)
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.ads_conversions_google', false, jsonb_build_object(
  'description', 'Enfileira conversões para o Google Ads (conversão offline por gclid). Sem ela só a Meta recebe.',
  'release', 'eva_aquisicao_prontidao_20261101'))
on conflict (flag_key) do nothing;

-- Gatilho: GOOGLE só com a flag própria.
create or replace function private.eva_ads_conversion_on_ledger()
returns trigger language plpgsql security definer set search_path='' as $$
declare m private.eva_ads_conversion_event_map; r jsonb; d text; v_lead uuid; v_dest text[];
begin
 begin
  select * into m from private.eva_ads_conversion_event_map where event_type=new.event_type and enabled;
  if m.event_type is null or not private.eva_patient_plan_flag(new.empresa_id,'eva.ads_conversions') then
   return null;
  end if;
  r:=private.eva_ads_conversion_resolve(new,m.conversion);
  if r is null then return null; end if;
  v_lead:=(r->>'leadId')::uuid;
  -- O mesmo PIX pode chegar pelo evento canônico e pelo do Asaas: um Purchase igual do mesmo lead
  -- em 15 minutos é o mesmo pagamento.
  if m.conversion='Purchase' and exists(select 1 from private.eva_ads_conversion_jobs j
    where j.empresa_id=new.empresa_id and j.lead_id=v_lead and j.conversion='Purchase'
     and j.value_cents is not distinct from (r->>'valueCents')::bigint
     and j.dedupe_ref<>r->>'dedupeRef'
     and j.event_time between new.occurred_at-interval '15 minutes' and new.occurred_at+interval '15 minutes') then
   return null;
  end if;
  v_dest:=case when private.eva_patient_plan_flag(new.empresa_id,'eva.ads_conversions_google')
    then array['META','GOOGLE'] else array['META'] end;
  foreach d in array v_dest loop
   insert into private.eva_ads_conversion_jobs(empresa_id,lead_id,destination,conversion,dedupe_ref,ledger_event_id,
    source_event_type,event_key,event_time,value_cents)
   values(new.empresa_id,v_lead,d,m.conversion,r->>'dedupeRef',new.id,new.event_type,
    lower(m.conversion)||':'||lower(r->>'dedupeRef'),new.occurred_at,(r->>'valueCents')::bigint)
   on conflict(empresa_id,destination,conversion,dedupe_ref) do nothing;
  end loop;
 exception when others then
  raise warning 'ads_conversion_enqueue_failed: %',sqlstate;
 end;
 return null;
end; $$;
revoke all on function private.eva_ads_conversion_on_ledger() from public,anon,authenticated,service_role;

-- Compensação: o que ficou preso para um destino desligado deixa de esperar.
update private.eva_ads_conversion_jobs
   set status='SKIPPED', last_code='destination_disabled', finished_at=now(), updated_at=now()
 where destination='GOOGLE' and status='PENDING'
   and not private.eva_patient_plan_flag(empresa_id,'eva.ads_conversions_google');

-- Miolo: o estado de cada item e os prerequisites. Sem checagem de acesso (quem chama confere).
create or replace function private.eva_acquisition_connections_core(p_empresa_id uuid)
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
  v_approach boolean;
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
  v_any_src boolean;
  v_meta_no_page boolean;
  v_campaign boolean;
  v_ctwa_last timestamptz;
begin
  v_capture := private.eva_chips_flag(p_empresa_id, 'eva.lead_capture_ads');
  v_conv := private.eva_chips_flag(p_empresa_id, 'eva.ads_conversions');
  v_google := private.eva_chips_flag(p_empresa_id, 'eva.google_ads_sync');
  v_approach := private.eva_chips_flag(p_empresa_id, 'eva.ad_lead_approach');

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

  select coalesce(bool_or(cardinality(s.meta_page_ids) > 0), false),
         count(*) > 0,
         coalesce(bool_or(s.default_channel = 'ANUNCIO_META' and cardinality(s.meta_page_ids) = 0), false)
    into v_meta_src, v_any_src, v_meta_no_page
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
  select max(t.received_at) into v_ctwa_last from public.crm_lead_acquisition_touches t
   where t.empresa_id = p_empresa_id and t.capture_kind in ('whatsapp_link', 'whatsapp_ctwa')
     and t.received_at > now() - interval '7 days';
  select exists (select 1 from public.eva_ad_lead_campaigns c
                  where c.empresa_id = p_empresa_id and c.enabled)
    into v_campaign;

  return jsonb_build_array(
    jsonb_build_object('key', 'meta_lead_ads', 'secretsConfigured', null,
      'state', case when not (v_meta_src and v_capture) then 'not_configured'
                    when v_meta_last is not null then 'connected' else 'unknown' end,
      'lastLeadAt', v_meta_last, 'lastError', null,
      'prerequisites', jsonb_build_array(
        jsonb_build_object('code', 'sem_fonte', 'ok', not (v_capture and not v_any_src)),
        jsonb_build_object('code', 'sem_pagina_meta', 'ok', not (v_capture and v_meta_no_page)),
        jsonb_build_object('code', 'sem_campanha_liberada', 'ok', not (v_approach and not v_campaign)))),
    jsonb_build_object('key', 'meta_pixel', 'secretsConfigured', v_pixel_id,
      'state', case when v_pixel_seen is not null then 'connected'
                    when v_pixel_id then 'unknown' else 'not_configured' end,
      'lastLeadAt', v_pixel_seen, 'lastError', null, 'prerequisites', '[]'::jsonb),
    jsonb_build_object('key', 'meta_capi', 'secretsConfigured', v_capi_creds,
      'state', case when not v_capi_creds or not v_conv then 'not_configured'
                    when v_capi_err is not null then 'error' else 'connected' end,
      'lastLeadAt', v_capi_sent, 'lastError', case when v_capi_creds and v_conv then v_capi_err end,
      'prerequisites', jsonb_build_array(
        jsonb_build_object('code', 'sem_credencial', 'ok', not (v_conv and not v_capi_creds)))),
    jsonb_build_object('key', 'google_ads', 'secretsConfigured', coalesce(v_google_creds, false),
      'state', case when not coalesce(v_google_creds, false) or not v_google then 'not_configured'
                    when v_google_err is not null then 'error' else 'connected' end,
      'lastLeadAt', null,
      'lastError', case when coalesce(v_google_creds, false) and v_google then v_google_err end,
      'prerequisites', '[]'::jsonb),
    jsonb_build_object('key', 'landing_page', 'secretsConfigured', v_land_src,
      'state', case when v_land_src and v_capture then 'connected' else 'not_configured' end,
      'lastLeadAt', v_land_last, 'lastError', null, 'prerequisites', '[]'::jsonb),
    jsonb_build_object('key', 'site', 'secretsConfigured', v_site_src,
      'state', case when v_site_src and v_capture then 'connected' else 'not_configured' end,
      'lastLeadAt', v_site_last, 'lastError', null, 'prerequisites', '[]'::jsonb),
    jsonb_build_object('key', 'whatsapp_ctwa', 'secretsConfigured', null,
      'state', case when v_ctwa_last is not null then 'connected' else 'not_configured' end,
      'lastLeadAt', v_ctwa_last, 'lastError', null,
      'prerequisites', jsonb_build_array(
        jsonb_build_object('code', 'sem_fonte', 'ok', not (v_capture and not v_any_src)))));
end;
$$;
revoke all on function private.eva_acquisition_connections_core(uuid) from public, anon, authenticated, service_role;

create or replace function public.eva_acquisition_connections(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if p_empresa_id is null or not coalesce(private.crm_can_manage_empresa(p_empresa_id), false) then
    raise exception 'acquisition_connections_forbidden' using errcode = '42501';
  end if;
  return private.eva_acquisition_connections_core(p_empresa_id);
end;
$$;
revoke all on function public.eva_acquisition_connections(uuid) from public, anon;
grant execute on function public.eva_acquisition_connections(uuid) to authenticated;

create or replace function public.eva_acquisition_prerequisites_missing(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_empresa_id is null then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('item', i ->> 'key', 'code', p ->> 'code') order by i ->> 'key', p ->> 'code')
      from jsonb_array_elements(private.eva_acquisition_connections_core(p_empresa_id)) i,
           jsonb_array_elements(i -> 'prerequisites') p
     where (p ->> 'ok')::boolean is not true), '[]'::jsonb);
end;
$$;
revoke all on function public.eva_acquisition_prerequisites_missing(uuid) from public, anon, authenticated;
grant execute on function public.eva_acquisition_prerequisites_missing(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
