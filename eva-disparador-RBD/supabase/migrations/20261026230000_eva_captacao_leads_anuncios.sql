-- Captação: leads de anúncio, site e landing page entram no CRM (26/10/2026).
--
-- Entrada pública (Edge lead-intake), webhook do Meta Lead Ads (Edge meta-leads-webhook) e
-- link de WhatsApp com código de origem. Tudo atrás de duas flags por empresa, desligadas:
--   * eva.lead_capture_ads: aceita o lead no CRM (sem ela a Edge responde "desligado").
--   * eva.ad_lead_approach (flag da frente Abordagem, #823): depois de criar o lead, a captação
--     abre a conversa no chip e no agente receptivo da fonte e chama
--     public.eva_ad_lead_opening_register, que decide e envia a abertura (A/B, oferta da
--     degustação, cliente/opt-out/cancelado). A captação não envia nada por conta própria; se a
--     função da Abordagem não existe, nada é enviado (first_touch skipped_no_approach).
--
--   1. private.eva_lead_intake_sources: fonte por site/landing/página do Meta (empresa,
--      funil, domínios permitidos, número do WhatsApp, campanha da primeira mensagem).
--   2. public.crm_lead_acquisition_touches: cada entrada (toque) com canal, UTM, campanha,
--      centro de custo, dono (EVA_INTERNO), consentimento LGPD e o que houve com a 1ª mensagem.
--      RLS: leitura de quem lê o CRM da empresa; escrita só pelas RPCs abaixo.
--   3. private.eva_lead_intake_rate_hits: rate limit por IP (hash) e por telefone (hash).
--   4. private.eva_lead_intake_whatsapp_refs: código EVA-XXXXXX do link de WhatsApp; a
--      primeira mensagem do cliente com o código liga a conversa à origem.
--   5. RPCs service_role (SECURITY DEFINER: escrevem em private e em crm_leads com os
--      gatilhos existentes; nenhuma é exposta a anon/authenticated) e a leitura
--      public.eva_crm_lead_acquisition (SECURITY INVOKER, RLS) para a tela do lead.
--
-- Idempotência: um telefone = um lead por empresa (crm_lead_identities). Lead existente é
-- atualizado (nome/e-mail só quando vazios), nunca duplicado. A mesma entrada repetida
-- (external_key) devolve o resultado anterior. Lead arquivado não é tocado.
-- lead.created no eva_event_ledger (aggregate client = crm_leads.id) com canal, dono, UTM,
-- campaign_id e fonte, sem nome, CPF ou telefone. A origem também vai para crm_lead_origins
-- (source = source_key), que a frente Painéis lê para eva_lead_attribution; o centro de custo
-- segue o padrão dela: <CANAL>/<utm_campaign>.
-- Não toca provedor, segredo nem scheduler. Não muda nenhuma linha existente.

begin;

-- ── 1. Flags (desligadas) ────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values
  ('eva.lead_capture_ads', false, jsonb_build_object(
    'description', 'Aceita leads de site, landing page, Meta Lead Ads e link de WhatsApp no CRM.',
    'release', 'eva_captacao_leads_20261026')),
  ('eva.ad_lead_approach', false, jsonb_build_object(
    'description', 'A Eva manda a primeira mensagem (template) ao lead com consentimento, pela campanha da fonte.',
    'release', 'eva_captacao_leads_20261026'))
on conflict (flag_key) do nothing;

-- ── 2. Fontes ────────────────────────────────────────────────────────────────────────────
create table if not exists private.eva_lead_intake_sources (
  id uuid primary key default gen_random_uuid(),
  source_key text not null unique
    check (source_key ~ '^[a-z0-9][a-z0-9-]{2,62}$'),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_key text not null default 'MOBIMEDICAL',
  default_channel text not null default 'SITE'
    check (default_channel in ('ANUNCIO_META', 'ANUNCIO_GOOGLE', 'SITE', 'LANDING', 'REDES', 'WHATSAPP')),
  pipeline_id uuid not null references public.pipelines(id) on delete restrict,
  stage_id uuid references public.pipeline_stages(id) on delete set null,
  allowed_origins text[] not null default '{}'
    check (array_position(allowed_origins, '*') is null),
  meta_page_ids text[] not null default '{}',
  whatsapp_number text
    check (whatsapp_number is null or whatsapp_number ~ '^55[1-9][0-9]9[0-9]{8}$'),
  whatsapp_greeting text not null default 'Olá! Quero saber mais sobre a MobiMedical.'
    check (char_length(whatsapp_greeting) between 2 and 300),
  opening_agent_id uuid references public.agents(id) on delete set null,
  opening_device_id uuid references public.devices(id) on delete set null,
  active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

comment on table private.eva_lead_intake_sources is
  'Fonte de captação (site, landing, página do Meta). Cadastro pelo dono via SQL; ver docs/operations/captacao-leads-anuncios.md.';

create index if not exists eva_lead_intake_sources_empresa_idx
  on private.eva_lead_intake_sources (empresa_id);
create index if not exists eva_lead_intake_sources_pipeline_idx
  on private.eva_lead_intake_sources (pipeline_id);
create index if not exists eva_lead_intake_sources_stage_idx
  on private.eva_lead_intake_sources (stage_id);
create index if not exists eva_lead_intake_sources_agent_idx
  on private.eva_lead_intake_sources (opening_agent_id);
create index if not exists eva_lead_intake_sources_device_idx
  on private.eva_lead_intake_sources (opening_device_id);
create index if not exists eva_lead_intake_sources_meta_pages_idx
  on private.eva_lead_intake_sources using gin (meta_page_ids);

alter table private.eva_lead_intake_sources enable row level security;
drop policy if exists eva_lead_intake_sources_service on private.eva_lead_intake_sources;
create policy eva_lead_intake_sources_service on private.eva_lead_intake_sources
  for all to service_role using (true) with check (true);
revoke all on private.eva_lead_intake_sources from public, anon, authenticated;

-- ── 3. Toques de aquisição ───────────────────────────────────────────────────────────────
create table if not exists public.crm_lead_acquisition_touches (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid references public.crm_leads(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  source_id uuid references private.eva_lead_intake_sources(id) on delete set null,
  source_key text not null,
  capture_kind text not null check (capture_kind in ('form', 'meta_lead_ads', 'whatsapp_link')),
  channel text not null
    check (channel in ('ANUNCIO_META', 'ANUNCIO_GOOGLE', 'SITE', 'LANDING', 'REDES', 'WHATSAPP')),
  owner_key text not null default 'EVA_INTERNO',
  generates_commission boolean not null default false,
  cost_center_key text check (char_length(cost_center_key) <= 200),
  product_key text,
  utm_source text check (char_length(utm_source) <= 200),
  utm_medium text check (char_length(utm_medium) <= 200),
  utm_campaign text check (char_length(utm_campaign) <= 200),
  utm_content text check (char_length(utm_content) <= 200),
  utm_term text check (char_length(utm_term) <= 200),
  gclid text check (char_length(gclid) <= 300),
  fbclid text check (char_length(fbclid) <= 300),
  page_url text check (char_length(page_url) <= 1000),
  referrer text check (char_length(referrer) <= 1000),
  meta_page_id text,
  meta_form_id text,
  meta_leadgen_id text,
  meta_ad_id text,
  meta_adset_id text,
  meta_campaign_id text,
  consent_text text check (char_length(consent_text) <= 2000),
  consent_at timestamptz,
  external_key text not null check (char_length(external_key) between 3 and 200),
  outcome text not null
    check (outcome in ('created', 'updated', 'archived_lead', 'pending_conversation')),
  is_first_touch boolean not null default false,
  first_touch_status text not null default 'not_applicable'
    check (first_touch_status in (
      'queued', 'skipped_flag_off', 'skipped_no_consent', 'skipped_no_approach',
      'skipped_existing_conversation', 'skipped_opted_out', 'skipped_duplicate',
      'skipped_by_approach', 'not_applicable')),
  first_touch_detail text check (char_length(first_touch_detail) <= 100),
  received_at timestamptz not null default now(),
  unique (empresa_id, external_key)
);

comment on table public.crm_lead_acquisition_touches is
  'Origem do lead (canal, UTM, campanha, centro de custo, dono, consentimento). Escrita só pelas RPCs eva_lead_intake_*.';

create index if not exists crm_lead_acquisition_touches_lead_idx
  on public.crm_lead_acquisition_touches (lead_id, received_at);
create index if not exists crm_lead_acquisition_touches_conversation_idx
  on public.crm_lead_acquisition_touches (conversation_id);
create index if not exists crm_lead_acquisition_touches_source_idx
  on public.crm_lead_acquisition_touches (source_id);
create index if not exists crm_lead_acquisition_touches_empresa_received_idx
  on public.crm_lead_acquisition_touches (empresa_id, received_at desc);

alter table public.crm_lead_acquisition_touches enable row level security;
drop policy if exists crm_lead_acquisition_touches_company_read on public.crm_lead_acquisition_touches;
create policy crm_lead_acquisition_touches_company_read on public.crm_lead_acquisition_touches
  for select to authenticated
  using ((select public.crm_actor_has_company_crm_read(empresa_id)));
revoke all on public.crm_lead_acquisition_touches from public, anon, authenticated;
grant select on public.crm_lead_acquisition_touches to authenticated;
-- Trava do portal do paciente, como em toda tabela pública com RLS.
drop policy if exists eva_patient_auth_lock on public.crm_lead_acquisition_touches;
create policy eva_patient_auth_lock on public.crm_lead_acquisition_touches
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- ── 4. Rate limit e códigos do link de WhatsApp ──────────────────────────────────────────
create table if not exists private.eva_lead_intake_rate_hits (
  bucket text not null check (char_length(bucket) between 3 and 120),
  window_start timestamptz not null,
  hits integer not null default 0 check (hits >= 0),
  primary key (bucket, window_start)
);
alter table private.eva_lead_intake_rate_hits enable row level security;
drop policy if exists eva_lead_intake_rate_hits_service on private.eva_lead_intake_rate_hits;
create policy eva_lead_intake_rate_hits_service on private.eva_lead_intake_rate_hits
  for all to service_role using (true) with check (true);
revoke all on private.eva_lead_intake_rate_hits from public, anon, authenticated;

create table if not exists private.eva_lead_intake_whatsapp_refs (
  code text primary key check (code ~ '^EVA-[A-Z0-9]{6}$'),
  source_id uuid not null references private.eva_lead_intake_sources(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  attribution jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '7 days',
  claimed_at timestamptz,
  conversation_id uuid references public.conversations(id) on delete set null,
  touch_id uuid references public.crm_lead_acquisition_touches(id) on delete set null
);
create index if not exists eva_lead_intake_whatsapp_refs_source_idx
  on private.eva_lead_intake_whatsapp_refs (source_id);
create index if not exists eva_lead_intake_whatsapp_refs_empresa_idx
  on private.eva_lead_intake_whatsapp_refs (empresa_id);
create index if not exists eva_lead_intake_whatsapp_refs_conversation_idx
  on private.eva_lead_intake_whatsapp_refs (conversation_id);
create index if not exists eva_lead_intake_whatsapp_refs_touch_idx
  on private.eva_lead_intake_whatsapp_refs (touch_id);
alter table private.eva_lead_intake_whatsapp_refs enable row level security;
drop policy if exists eva_lead_intake_whatsapp_refs_service on private.eva_lead_intake_whatsapp_refs;
create policy eva_lead_intake_whatsapp_refs_service on private.eva_lead_intake_whatsapp_refs
  for all to service_role using (true) with check (true);
revoke all on private.eva_lead_intake_whatsapp_refs from public, anon, authenticated;

-- ── 5. Funções internas ──────────────────────────────────────────────────────────────────

-- Conta um acerto no balde; falso quando passou do limite na janela.
create or replace function private.eva_lead_intake_rate_hit(
  p_bucket text, p_limit integer, p_window_seconds integer
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_window timestamptz;
  v_hits integer;
begin
  if p_bucket is null or p_limit is null or p_window_seconds is null or p_window_seconds < 1 then
    return true;
  end if;
  v_window := to_timestamp(floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds);
  insert into private.eva_lead_intake_rate_hits as hit (bucket, window_start, hits)
  values (p_bucket, v_window, 1)
  on conflict (bucket, window_start) do update set hits = hit.hits + 1
  returning hits into v_hits;
  if random() < 0.02 then
    delete from private.eva_lead_intake_rate_hits where window_start < now() - interval '2 days';
  end if;
  return v_hits <= p_limit;
end;
$$;
revoke all on function private.eva_lead_intake_rate_hit(text, integer, integer)
  from public, anon, authenticated;

-- Canal a partir da fonte e da UTM. Anúncio só com mídia paga ou clique do Google Ads.
create or replace function private.eva_lead_intake_channel(
  p_default text, p_capture_kind text, p_utm_source text, p_utm_medium text,
  p_gclid text, p_fbclid text
)
returns text
language sql
immutable
security invoker
set search_path = ''
as $$
  select case
    when p_capture_kind = 'meta_lead_ads' then 'ANUNCIO_META'
    when nullif(btrim(coalesce(p_gclid, '')), '') is not null then 'ANUNCIO_GOOGLE'
    when lower(coalesce(p_utm_source, '')) in ('google', 'googleads', 'google_ads', 'adwords', 'youtube')
      and lower(coalesce(p_utm_medium, '')) in ('cpc', 'ppc', 'paid', 'ads', 'paid_search', 'display', 'video', 'pmax')
      then 'ANUNCIO_GOOGLE'
    when lower(coalesce(p_utm_source, '')) in ('facebook', 'fb', 'instagram', 'ig', 'meta', 'messenger', 'audience_network')
      and lower(coalesce(p_utm_medium, '')) in ('cpc', 'ppc', 'paid', 'ads', 'paid_social', 'social_paid', 'display', 'video')
      then 'ANUNCIO_META'
    when lower(coalesce(p_utm_source, '')) in ('facebook', 'fb', 'instagram', 'ig', 'meta', 'tiktok', 'linkedin', 'youtube')
      or nullif(btrim(coalesce(p_fbclid, '')), '') is not null
      then 'REDES'
    when p_capture_kind = 'whatsapp_link' and nullif(btrim(coalesce(p_utm_source, '')), '') is null
      then 'WHATSAPP'
    else coalesce(p_default, 'SITE')
  end;
$$;
revoke all on function private.eva_lead_intake_channel(text, text, text, text, text, text)
  from public, anon, authenticated;

create or replace function private.eva_lead_intake_text(p_value jsonb, p_max integer)
returns text
language sql
immutable
security invoker
set search_path = ''
as $$
  select nullif(left(btrim(regexp_replace(coalesce(p_value #>> '{}', ''), '[[:cntrl:]]', ' ', 'g')), p_max), '');
$$;
revoke all on function private.eva_lead_intake_text(jsonb, integer) from public, anon, authenticated;

-- ── 6. RPC: configuração pública da fonte (CORS e link do WhatsApp) ──────────────────────
-- SECURITY DEFINER: lê private. Só service_role (a Edge decide o CORS antes do corpo).
create or replace function public.eva_lead_intake_source_config(p_source_key text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'source_key', source.source_key,
    'enabled', source.active and private.eva_chips_flag(source.empresa_id, 'eva.lead_capture_ads'),
    'allowed_origins', to_jsonb(source.allowed_origins),
    'whatsapp_number', source.whatsapp_number,
    'whatsapp_greeting', source.whatsapp_greeting)
  from private.eva_lead_intake_sources source
  where source.source_key = lower(btrim(p_source_key));
$$;
revoke all on function public.eva_lead_intake_source_config(text) from public, anon, authenticated;
grant execute on function public.eva_lead_intake_source_config(text) to service_role;

-- Fonte de uma página do Meta (webhook do Lead Ads).
create or replace function public.eva_lead_intake_meta_source(p_page_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'source_key', source.source_key,
    'enabled', source.active and private.eva_chips_flag(source.empresa_id, 'eva.lead_capture_ads'))
  from private.eva_lead_intake_sources source
  where p_page_id is not null and p_page_id = any (source.meta_page_ids)
  order by source.active desc, source.created_at
  limit 1;
$$;
revoke all on function public.eva_lead_intake_meta_source(text) from public, anon, authenticated;
grant execute on function public.eva_lead_intake_meta_source(text) to service_role;

-- ── 7. RPC: entrada do lead ──────────────────────────────────────────────────────────────
-- p_capture_kind: 'form' (site/landing) ou 'meta_lead_ads'. p_ip_hash: sha256 do IP (só form).
-- Devolve {accepted, code, lead_id, outcome, first_touch, replay}. A Edge não repassa ids ao
-- navegador. SECURITY DEFINER: escreve em private e em crm_leads/crm_contact_preferences/
-- conversations com os gatilhos existentes; só service_role.
create or replace function public.eva_lead_intake_submit(
  p_source_key text,
  p_capture_kind text,
  p_payload jsonb,
  p_ip_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source private.eva_lead_intake_sources;
  v_payload jsonb := coalesce(p_payload, '{}'::jsonb);
  v_phone text;
  v_name text;
  v_email text;
  v_external_key text;
  v_consent_text text;
  v_consent_at timestamptz;
  v_has_consent boolean;
  v_channel text;
  v_existing_touch public.crm_lead_acquisition_touches;
  v_lead public.crm_leads;
  v_stage_id uuid;
  v_position integer;
  v_outcome text;
  v_first_touch text := 'not_applicable';
  v_first_detail text;
  v_conversation_id uuid;
  v_approach jsonb;
  v_campaign_key text;
  v_opening_source text;
  v_device public.devices;
  v_touch_id uuid;
  v_is_first boolean;
  v_utm jsonb;
  v_cost_center text;
begin
  if p_capture_kind not in ('form', 'meta_lead_ads') then
    raise exception using errcode = '22023', message = 'invalid capture kind';
  end if;

  select * into v_source
  from private.eva_lead_intake_sources
  where source_key = lower(btrim(coalesce(p_source_key, '')));
  if not found or not v_source.active then
    return jsonb_build_object('accepted', false, 'code', 'source_unknown');
  end if;
  if not private.eva_chips_flag(v_source.empresa_id, 'eva.lead_capture_ads') then
    return jsonb_build_object('accepted', false, 'code', 'intake_disabled');
  end if;

  v_phone := private.eva_phone_br_canonical(private.eva_lead_intake_text(v_payload -> 'phone', 40));
  if v_phone is null or v_phone !~ '^55[1-9][0-9]9[0-9]{8}$' then
    return jsonb_build_object('accepted', false, 'code', 'invalid_phone');
  end if;
  v_name := private.eva_lead_intake_text(v_payload -> 'name', 120);
  if v_name is null or char_length(v_name) < 2 then
    return jsonb_build_object('accepted', false, 'code', 'invalid_name');
  end if;
  v_email := lower(private.eva_lead_intake_text(v_payload -> 'email', 254));
  if v_email is not null and v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    return jsonb_build_object('accepted', false, 'code', 'invalid_email');
  end if;

  v_consent_text := private.eva_lead_intake_text(v_payload -> 'consent_text', 2000);
  begin
    v_consent_at := (v_payload ->> 'consent_at')::timestamptz;
  exception when others then
    v_consent_at := null;
  end;
  -- Hora do consentimento vem do navegador/Meta; fora de ±1 dia vale a hora do servidor.
  if v_consent_at is not null and abs(extract(epoch from (now() - v_consent_at))) > 86400 then
    v_consent_at := now();
  end if;
  v_has_consent := v_consent_text is not null and v_consent_at is not null
    and coalesce((v_payload ->> 'consent')::boolean, false);
  if p_capture_kind = 'form' and not v_has_consent then
    return jsonb_build_object('accepted', false, 'code', 'consent_required');
  end if;

  v_external_key := private.eva_lead_intake_text(v_payload -> 'external_key', 200);
  if v_external_key is null or char_length(v_external_key) < 3 then
    v_external_key := p_capture_kind || ':' || gen_random_uuid()::text;
  end if;

  -- Repetição da mesma entrada devolve o resultado anterior (antes do rate limit).
  select * into v_existing_touch
  from public.crm_lead_acquisition_touches
  where empresa_id = v_source.empresa_id and external_key = v_external_key;
  if found then
    return jsonb_build_object('accepted', true, 'replay', true, 'lead_id', v_existing_touch.lead_id,
      'outcome', v_existing_touch.outcome, 'first_touch', v_existing_touch.first_touch_status);
  end if;

  if p_ip_hash is not null
     and not private.eva_lead_intake_rate_hit('ip:' || left(p_ip_hash, 64), 10, 600) then
    return jsonb_build_object('accepted', false, 'code', 'rate_limited');
  end if;
  if not private.eva_lead_intake_rate_hit(
       'phone:' || private.eva_whatsapp_destination_hash(v_phone), 5, 3600) then
    return jsonb_build_object('accepted', false, 'code', 'rate_limited');
  end if;

  -- Um telefone por vez na empresa: duas entradas simultâneas não criam dois leads.
  perform pg_advisory_xact_lock(hashtextextended(v_source.empresa_id::text || ':' || v_phone, 0));

  v_utm := jsonb_build_object(
    'source', private.eva_lead_intake_text(v_payload -> 'utm_source', 200),
    'medium', private.eva_lead_intake_text(v_payload -> 'utm_medium', 200),
    'campaign', private.eva_lead_intake_text(v_payload -> 'utm_campaign', 200),
    'content', private.eva_lead_intake_text(v_payload -> 'utm_content', 200),
    'term', private.eva_lead_intake_text(v_payload -> 'utm_term', 200));
  v_channel := private.eva_lead_intake_channel(
    v_source.default_channel, p_capture_kind, v_utm ->> 'source', v_utm ->> 'medium',
    private.eva_lead_intake_text(v_payload -> 'gclid', 300),
    private.eva_lead_intake_text(v_payload -> 'fbclid', 300));
  -- Mesmo padrão da frente Painéis: <CANAL>/<utm_campaign>, ou só <CANAL>.
  v_cost_center := v_channel || coalesce('/' || (v_utm ->> 'campaign'), '');

  select lead.* into v_lead
  from public.crm_lead_identities identity_row
  join public.crm_leads lead on lead.id = identity_row.lead_id
  where identity_row.empresa_id = v_source.empresa_id
    and identity_row.kind in ('phone', 'phone_br')
    and identity_row.canonical_value = v_phone
  order by (lead.lifecycle_status = 'archived'), lead.updated_at desc, lead.id
  limit 1
  for update of lead;

  -- O gatilho de handoff por etapa não roda nesta transação (mesma regra do materializador).
  perform set_config('eva.crm_lead_materialization_no_handoff', 'true', true);

  if v_lead.id is not null and v_lead.lifecycle_status = 'archived' then
    v_outcome := 'archived_lead';
    v_lead := null;
  elsif v_lead.id is not null then
    update public.crm_leads
    -- Nome só quando vazio ou quando era o próprio telefone (lead nascido do WhatsApp).
    set contact_name = case
          when coalesce(contact_name, '') !~ '[[:alpha:]]' then v_name
          else contact_name end,
        primary_email = coalesce(nullif(btrim(coalesce(primary_email, '')), ''), v_email),
        updated_at = now()
    where id = v_lead.id
    returning * into v_lead;
    v_outcome := 'updated';
  else
    v_stage_id := v_source.stage_id;
    if v_stage_id is null or not exists (
      select 1 from public.pipeline_stages
      where id = v_stage_id and pipeline_id = v_source.pipeline_id
    ) then
      select id into v_stage_id
      from public.pipeline_stages
      where pipeline_id = v_source.pipeline_id
      order by position, id
      limit 1;
    end if;
    if v_stage_id is null then
      raise exception using errcode = '55000', message = 'lead intake pipeline has no stages';
    end if;
    select coalesce(max(position), -1) + 1 into v_position
    from public.crm_leads
    where pipeline_id = v_source.pipeline_id and stage_id = v_stage_id;

    insert into public.crm_leads (
      empresa_id, pipeline_id, stage_id, contact_name, contact_number, primary_email, position,
      routing_status, routing_source, operational_owner, sale_actor, commercial_attribution
    ) values (
      v_source.empresa_id, v_source.pipeline_id, v_stage_id, v_name, v_phone, v_email, v_position,
      'unrouted', 'eva_captacao', 'EVA', 'EVA', 'EVA_DIRECT'
    )
    returning * into v_lead;
    v_outcome := 'created';
  end if;

  -- Consentimento LGPD: evidência da fonte em crm_contact_preferences.evidence; opt-out existente
  -- nunca é sobrescrito. A regra da plataforma (eva_enforce_campaign_consent_precedence) mantém
  -- preference/source padrão de quem não está em opt-out; a trava de envio desta captação é o
  -- consentimento do formulário (sem ele a 1ª mensagem é skipped_no_consent).
  if v_lead.id is not null and v_has_consent then
    insert into public.crm_contact_preferences (
      empresa_id, lead_id, channel, preference, legal_basis, source, captured_at, evidence
    ) values (
      v_source.empresa_id, v_lead.id, 'whatsapp', 'opted_in', 'consent', 'eva_captacao_' || p_capture_kind,
      v_consent_at,
      jsonb_build_object('source_key', v_source.source_key, 'external_key', v_external_key,
        'consent_at', v_consent_at, 'consent_text_sha256',
        encode(extensions.digest(v_consent_text, 'sha256'), 'hex'))
    )
    on conflict (empresa_id, lead_id, channel) do update
      set preference = excluded.preference,
          legal_basis = excluded.legal_basis,
          source = excluded.source,
          captured_at = excluded.captured_at,
          evidence = excluded.evidence,
          updated_at = now()
      where public.crm_contact_preferences.preference <> 'opted_out';
  end if;

  -- Abertura da Eva (frente Abordagem, #823): a conversa nasce no chip e no agente da fonte e
  -- public.eva_ad_lead_opening_register decide e envia. Sem a função, nada é enviado.
  if v_lead.id is not null then
    if not private.eva_chips_flag(v_source.empresa_id, 'eva.ad_lead_approach') then
      v_first_touch := 'skipped_flag_off';
    elsif not v_has_consent then
      v_first_touch := 'skipped_no_consent';
    elsif to_regprocedure('public.eva_ad_lead_opening_register(uuid,text,text,uuid)') is null
          or v_source.opening_agent_id is null or v_source.opening_device_id is null then
      v_first_touch := 'skipped_no_approach';
    elsif exists (
      select 1 from public.crm_contact_preferences pref
      where pref.empresa_id = v_source.empresa_id and pref.lead_id = v_lead.id
        and pref.channel = 'whatsapp' and pref.preference = 'opted_out'
    ) or exists (
      select 1 from public.crm_contact_suppressions suppression
      where suppression.empresa_id = v_source.empresa_id and suppression.active
        and suppression.channel in ('all', 'whatsapp')
        and (suppression.lead_id = v_lead.id
          or suppression.destination_hash = private.eva_whatsapp_destination_hash(v_phone))
    ) then
      v_first_touch := 'skipped_opted_out';
    elsif exists (
      select 1 from public.conversations conversation
      where conversation.empresa_id = v_source.empresa_id
        and regexp_replace(coalesce(conversation.contact_number, ''), '[^0-9]', '', 'g') = v_phone
        and conversation.status in ('active', 'paused')
    ) then
      -- A Eva já conversa com este telefone: não abre outra conversa.
      v_first_touch := 'skipped_existing_conversation';
    else
      v_campaign_key := left(regexp_replace(lower(coalesce(
        v_utm ->> 'campaign', v_source.source_key)), '[^a-z0-9_.:-]', '-', 'g'), 100);
      v_opening_source := case v_channel
        when 'ANUNCIO_META' then 'meta_ads'
        when 'ANUNCIO_GOOGLE' then 'google_ads'
        when 'LANDING' then 'landing_page'
        when 'SITE' then 'landing_page'
        else 'outro' end;
      -- Conversa e registro numa subtransação: se a Abordagem falhar, o lead entra assim mesmo.
      begin
        select * into v_device from public.devices where id = v_source.opening_device_id;
        insert into public.conversations (
          agent_id, device_id, instance_name, contact_number, contact_name, empresa_id
        ) values (
          v_source.opening_agent_id, v_source.opening_device_id, v_device.instance_name, v_phone,
          v_name, v_source.empresa_id
        )
        returning id into v_conversation_id;
        update public.crm_leads set conversation_id = v_conversation_id
        where id = v_lead.id and conversation_id is null;
        execute 'select public.eva_ad_lead_opening_register($1, $2, $3, $4)'
          into v_approach
          using v_conversation_id, v_opening_source, v_campaign_key, v_lead.id;
        v_first_touch := case
          when coalesce((v_approach ->> 'duplicate')::boolean, false) then 'skipped_duplicate'
          when upper(coalesce(v_approach ->> 'status', '')) = 'PENDING' then 'queued'
          else 'skipped_by_approach' end;
        v_first_detail := left(v_approach ->> 'status', 100);
      exception when others then
        v_conversation_id := null;
        v_first_touch := 'skipped_no_approach';
        v_first_detail := 'sqlstate ' || sqlstate;
      end;
    end if;
  end if;

  v_is_first := v_lead.id is null or not exists (
    select 1 from public.crm_lead_acquisition_touches touch
    where touch.empresa_id = v_source.empresa_id
      and (touch.lead_id = v_lead.id
        or (v_lead.conversation_id is not null and touch.conversation_id = v_lead.conversation_id))
  );

  insert into public.crm_lead_acquisition_touches (
    empresa_id, lead_id, source_id, source_key, capture_kind, channel, cost_center_key,
    product_key, utm_source, utm_medium, utm_campaign, utm_content, utm_term, gclid, fbclid,
    page_url, referrer, meta_page_id, meta_form_id, meta_leadgen_id, meta_ad_id, meta_adset_id,
    meta_campaign_id, consent_text, consent_at, external_key, outcome, is_first_touch,
    first_touch_status, first_touch_detail, conversation_id
  ) values (
    v_source.empresa_id, v_lead.id, v_source.id, v_source.source_key, p_capture_kind, v_channel,
    v_cost_center,
    v_source.product_key, v_utm ->> 'source', v_utm ->> 'medium', v_utm ->> 'campaign',
    v_utm ->> 'content', v_utm ->> 'term',
    private.eva_lead_intake_text(v_payload -> 'gclid', 300),
    private.eva_lead_intake_text(v_payload -> 'fbclid', 300),
    private.eva_lead_intake_text(v_payload -> 'page_url', 1000),
    private.eva_lead_intake_text(v_payload -> 'referrer', 1000),
    private.eva_lead_intake_text(v_payload -> 'meta_page_id', 64),
    private.eva_lead_intake_text(v_payload -> 'meta_form_id', 64),
    private.eva_lead_intake_text(v_payload -> 'meta_leadgen_id', 64),
    private.eva_lead_intake_text(v_payload -> 'meta_ad_id', 64),
    private.eva_lead_intake_text(v_payload -> 'meta_adset_id', 64),
    private.eva_lead_intake_text(v_payload -> 'meta_campaign_id', 64),
    case when v_has_consent then v_consent_text end,
    case when v_has_consent then v_consent_at end,
    v_external_key, v_outcome, v_is_first, v_first_touch, v_first_detail, v_conversation_id
  )
  returning id into v_touch_id;

  -- Origem para a frente Painéis (public.eva_lead_attribution lê crm_lead_origins).
  if v_lead.id is not null then
    insert into public.crm_lead_origins (empresa_id, lead_id, source, external_id, attribution)
    values (
      v_source.empresa_id, v_lead.id, v_source.source_key, v_external_key,
      jsonb_strip_nulls(jsonb_build_object(
        'channel', v_channel,
        'utm_source', v_utm ->> 'source', 'utm_medium', v_utm ->> 'medium',
        'utm_campaign', v_utm ->> 'campaign', 'utm_content', v_utm ->> 'content',
        'utm_term', v_utm ->> 'term', 'cost_center', v_cost_center,
        'meta_campaign_id', private.eva_lead_intake_text(v_payload -> 'meta_campaign_id', 64)))
    )
    on conflict (empresa_id, source, external_id) do update set last_seen_at = now();
  end if;

  if v_outcome = 'created' then
    -- Contrato integrado: aggregate client = crm_leads.id; payload sem nome, CPF ou telefone.
    insert into public.eva_event_ledger (
      empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload
    ) values (
      v_source.empresa_id, 'client', v_lead.id, 'lead.created', null,
      jsonb_build_object('empresa_id', v_source.empresa_id, 'client_id', v_lead.id,
        'lead_id', v_lead.id, 'actor', 'EVA_INTERNO', 'owner', 'EVA_INTERNO',
        'channel', v_channel, 'source', v_source.source_key, 'capture_kind', p_capture_kind,
        'utm', jsonb_strip_nulls(v_utm),
        'campaign_id', private.eva_lead_intake_text(v_payload -> 'meta_campaign_id', 64),
        'touch_id', v_touch_id)
    );
  end if;

  return jsonb_build_object('accepted', true, 'replay', false, 'lead_id', v_lead.id,
    'outcome', v_outcome, 'first_touch', v_first_touch);
end;
$$;
revoke all on function public.eva_lead_intake_submit(text, text, jsonb, text)
  from public, anon, authenticated;
grant execute on function public.eva_lead_intake_submit(text, text, jsonb, text) to service_role;

-- ── 8. RPC: link de WhatsApp com código de origem ────────────────────────────────────────
create or replace function public.eva_lead_intake_whatsapp_ref_create(
  p_source_key text, p_payload jsonb, p_ip_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source private.eva_lead_intake_sources;
  v_payload jsonb := coalesce(p_payload, '{}'::jsonb);
  v_code text;
  v_attempt integer := 0;
begin
  select * into v_source
  from private.eva_lead_intake_sources
  where source_key = lower(btrim(coalesce(p_source_key, '')));
  if not found or not v_source.active or v_source.whatsapp_number is null then
    return jsonb_build_object('accepted', false, 'code', 'source_unknown');
  end if;
  -- Flag desligada: o link continua funcionando (cai no WhatsApp), só sem registro de origem.
  if not private.eva_chips_flag(v_source.empresa_id, 'eva.lead_capture_ads') then
    return jsonb_build_object('accepted', false, 'code', 'intake_disabled',
      'whatsapp_number', v_source.whatsapp_number, 'text', v_source.whatsapp_greeting);
  end if;
  if p_ip_hash is not null
     and not private.eva_lead_intake_rate_hit('waip:' || left(p_ip_hash, 64), 30, 600) then
    return jsonb_build_object('accepted', false, 'code', 'rate_limited',
      'whatsapp_number', v_source.whatsapp_number, 'text', v_source.whatsapp_greeting);
  end if;

  loop
    v_attempt := v_attempt + 1;
    v_code := 'EVA-' || upper(substr(translate(encode(extensions.gen_random_bytes(8), 'base64'), '+/=0O1I', ''), 1, 6));
    exit when char_length(v_code) = 10 and not exists (
      select 1 from private.eva_lead_intake_whatsapp_refs where code = v_code);
    if v_attempt > 5 then
      raise exception using errcode = '55000', message = 'whatsapp ref code unavailable';
    end if;
  end loop;

  insert into private.eva_lead_intake_whatsapp_refs (code, source_id, empresa_id, attribution)
  values (v_code, v_source.id, v_source.empresa_id, jsonb_strip_nulls(jsonb_build_object(
    'utm_source', private.eva_lead_intake_text(v_payload -> 'utm_source', 200),
    'utm_medium', private.eva_lead_intake_text(v_payload -> 'utm_medium', 200),
    'utm_campaign', private.eva_lead_intake_text(v_payload -> 'utm_campaign', 200),
    'utm_content', private.eva_lead_intake_text(v_payload -> 'utm_content', 200),
    'utm_term', private.eva_lead_intake_text(v_payload -> 'utm_term', 200),
    'gclid', private.eva_lead_intake_text(v_payload -> 'gclid', 300),
    'fbclid', private.eva_lead_intake_text(v_payload -> 'fbclid', 300),
    'page_url', private.eva_lead_intake_text(v_payload -> 'page_url', 1000),
    'referrer', private.eva_lead_intake_text(v_payload -> 'referrer', 1000))));

  return jsonb_build_object('accepted', true, 'code', v_code,
    'whatsapp_number', v_source.whatsapp_number,
    'text', v_source.whatsapp_greeting || ' (código ' || v_code || ')');
end;
$$;
revoke all on function public.eva_lead_intake_whatsapp_ref_create(text, jsonb, text)
  from public, anon, authenticated;
grant execute on function public.eva_lead_intake_whatsapp_ref_create(text, jsonb, text) to service_role;

-- Mensagem do cliente com o código: liga a conversa à origem. Nunca falha a mensagem.
create or replace function private.eva_lead_intake_claim_whatsapp_ref()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text;
  v_ref private.eva_lead_intake_whatsapp_refs;
  v_source private.eva_lead_intake_sources;
  v_conversation public.conversations;
  v_phone text;
  v_lead_id uuid;
  v_touch_id uuid;
  v_channel text;
begin
  begin
    v_code := upper((regexp_match(new.content, '(?i)\m(EVA-[A-Z0-9]{6})\M'))[1]);
    if v_code is null then
      return null;
    end if;
    select * into v_ref
    from private.eva_lead_intake_whatsapp_refs
    where code = v_code and claimed_at is null and expires_at > now()
    for update skip locked;
    if not found then
      return null;
    end if;
    select * into v_conversation from public.conversations where id = new.conversation_id;
    if v_conversation.id is null or v_conversation.empresa_id is distinct from v_ref.empresa_id
       or not private.eva_chips_flag(v_ref.empresa_id, 'eva.lead_capture_ads') then
      return null;
    end if;
    select * into v_source from private.eva_lead_intake_sources where id = v_ref.source_id;
    v_phone := regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g');

    select lead.id into v_lead_id
    from public.crm_leads lead
    where lead.conversation_id = v_conversation.id and lead.lifecycle_status <> 'archived';
    if v_lead_id is null and v_phone <> '' then
      select lead.id into v_lead_id
      from public.crm_lead_identities identity_row
      join public.crm_leads lead on lead.id = identity_row.lead_id
      where identity_row.empresa_id = v_ref.empresa_id
        and identity_row.kind in ('phone', 'phone_br')
        and identity_row.canonical_value = v_phone
        and lead.lifecycle_status <> 'archived'
      order by lead.updated_at desc, lead.id
      limit 1;
    end if;

    v_channel := private.eva_lead_intake_channel(
      'WHATSAPP', 'whatsapp_link', v_ref.attribution ->> 'utm_source', v_ref.attribution ->> 'utm_medium',
      v_ref.attribution ->> 'gclid', v_ref.attribution ->> 'fbclid');

    insert into public.crm_lead_acquisition_touches (
      empresa_id, lead_id, conversation_id, source_id, source_key, capture_kind, channel,
      cost_center_key, product_key, utm_source, utm_medium, utm_campaign, utm_content, utm_term,
      gclid, fbclid, page_url, referrer, external_key, outcome, is_first_touch, first_touch_status
    ) values (
      v_ref.empresa_id, v_lead_id, v_conversation.id, v_ref.source_id, v_source.source_key,
      'whatsapp_link', v_channel,
      v_channel || coalesce('/' || (v_ref.attribution ->> 'utm_campaign'), ''), v_source.product_key,
      v_ref.attribution ->> 'utm_source', v_ref.attribution ->> 'utm_medium',
      v_ref.attribution ->> 'utm_campaign', v_ref.attribution ->> 'utm_content',
      v_ref.attribution ->> 'utm_term', v_ref.attribution ->> 'gclid', v_ref.attribution ->> 'fbclid',
      v_ref.attribution ->> 'page_url', v_ref.attribution ->> 'referrer',
      'wa:' || v_code,
      case when v_lead_id is null then 'pending_conversation' else 'updated' end,
      not exists (
        select 1 from public.crm_lead_acquisition_touches touch
        where touch.empresa_id = v_ref.empresa_id
          and (touch.conversation_id = v_conversation.id
            or (v_lead_id is not null and touch.lead_id = v_lead_id))),
      'not_applicable'
    )
    on conflict (empresa_id, external_key) do nothing
    returning id into v_touch_id;

    if v_lead_id is not null then
      insert into public.crm_lead_origins (empresa_id, lead_id, source, external_id, attribution)
      values (v_ref.empresa_id, v_lead_id, v_source.source_key, 'wa:' || v_code,
        jsonb_strip_nulls(jsonb_build_object(
          'channel', v_channel,
          'utm_source', v_ref.attribution ->> 'utm_source', 'utm_medium', v_ref.attribution ->> 'utm_medium',
          'utm_campaign', v_ref.attribution ->> 'utm_campaign', 'utm_content', v_ref.attribution ->> 'utm_content',
          'utm_term', v_ref.attribution ->> 'utm_term')))
      on conflict (empresa_id, source, external_id) do update set last_seen_at = now();
    end if;

    update private.eva_lead_intake_whatsapp_refs
    set claimed_at = now(), conversation_id = v_conversation.id, touch_id = v_touch_id
    where code = v_code;
  exception when others then
    raise warning 'eva_lead_intake_whatsapp_ref_skipped: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end;
$$;
revoke all on function private.eva_lead_intake_claim_whatsapp_ref() from public, anon, authenticated;

drop trigger if exists eva_lead_intake_claim_whatsapp_ref on public.messages;
create trigger eva_lead_intake_claim_whatsapp_ref
  after insert on public.messages
  for each row
  when (new.role = 'user'::public.message_role and new.content like '%EVA-%')
  execute function private.eva_lead_intake_claim_whatsapp_ref();

-- ── 9. Leitura para o CRM: origem do lead (primeiro toque) ───────────────────────────────
-- SECURITY INVOKER: RLS de crm_leads e de crm_lead_acquisition_touches decidem o que aparece.
create or replace function public.eva_crm_lead_acquisition(
  p_empresa_id uuid, p_lead_ids uuid[] default null
)
returns table (
  lead_id uuid,
  channel text,
  owner_key text,
  generates_commission boolean,
  cost_center_key text,
  utm_source text,
  utm_medium text,
  utm_campaign text,
  utm_content text,
  utm_term text,
  meta_campaign_id text,
  source_key text,
  capture_kind text,
  first_touch_at timestamptz,
  last_touch_at timestamptz,
  touches integer,
  first_touch_status text,
  has_consent boolean
)
language sql
stable
security invoker
set search_path = ''
as $$
  with matched as (
    select lead.id as for_lead_id, touch.*
    from public.crm_leads lead
    join public.crm_lead_acquisition_touches touch
      on touch.empresa_id = lead.empresa_id
     and (touch.lead_id = lead.id
       or (touch.lead_id is null and lead.conversation_id is not null
         and touch.conversation_id = lead.conversation_id))
    where lead.empresa_id = p_empresa_id
      and (p_lead_ids is null or lead.id = any (p_lead_ids))
  )
  select distinct on (matched.for_lead_id)
    matched.for_lead_id, matched.channel, matched.owner_key, matched.generates_commission,
    matched.cost_center_key, matched.utm_source, matched.utm_medium, matched.utm_campaign,
    matched.utm_content, matched.utm_term, matched.meta_campaign_id, matched.source_key,
    matched.capture_kind, matched.received_at,
    max(matched.received_at) over (partition by matched.for_lead_id),
    (count(*) over (partition by matched.for_lead_id))::integer,
    matched.first_touch_status,
    bool_or(matched.consent_at is not null) over (partition by matched.for_lead_id)
  from matched
  order by matched.for_lead_id, matched.received_at, matched.id;
$$;
revoke all on function public.eva_crm_lead_acquisition(uuid, uuid[]) from public, anon;
grant execute on function public.eva_crm_lead_acquisition(uuid, uuid[]) to authenticated, service_role;

notify pgrst, 'reload schema';
commit;
