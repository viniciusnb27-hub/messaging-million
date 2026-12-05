-- Revisão 25/10/2026 (Fable), itens 5 e 16: consentimento com evidência e número do formulário
-- confirmado antes da primeira mensagem.
--
-- Item 5. O gatilho eva_enforce_campaign_consent_precedence (20260907123000) trocava toda
-- preferência que não era opt-out por opted_in / consent / "operator_attestation..." e o horário
-- de agora. Isso apagava a evidência real da fonte (consent_at, texto do consentimento, origem) que
-- a captação de anúncios grava, e o gatilho do lead sobrescrevia de novo a cada atualização.
-- Agora:
--   * preferência opted_in com evidência (crm_contact_preferences.evidence preenchida) guarda a
--     fonte, a base legal, o horário e a evidência exatamente como vieram;
--   * lead criado pela captação (routing_source = 'eva_captacao') nasce SEM preferência (unknown):
--     só vira opted_in quando o formulário traz o consentimento, com a evidência;
--   * o gatilho de lead nunca mais sobrescreve uma preferência que já existe (do_nothing).
--   O padrão operacional para os demais leads (atestado do operador, 07/09) continua como está:
--   é decisão de negócio, não bug de gatilho, e está listada como pendente no PR.
--   O opt-out continua com precedência total.
--
-- Item 16. O formulário aceita qualquer telefone digitado e a abordagem mandava a primeira
-- mensagem logo depois. Agora o lead de formulário entra com a 1ª mensagem em
-- 'awaiting_confirmation': a Eva não escreve primeiro; o número se confirma quando o lead manda a
-- primeira mensagem pelo link do WhatsApp (código EVA-XXXXXX, já existente) ou responde. Além do
-- limite por IP e por telefone por hora, o formulário aceita no máximo 3 entradas por telefone por
-- dia. Meta Lead Ads não muda (o telefone vem do formulário verificado da Meta).

-- SECURITY DEFINER (justificativa): os gatilhos de consentimento e a entrada do lead escrevem em private.* e em
-- crm_leads/crm_contact_preferences com os gatilhos existentes; só service_role executa a entrada do lead
-- e os gatilhos têm REVOKE de todos os papéis; search_path fixo.

begin;

-- ── 1. Gatilho de precedência: preserva a evidência ──────────────────────────────────────
-- Mesma função de 20260907123000; muda só o final (o que fazer com opted_in/unknown).
create or replace function private.eva_enforce_campaign_consent_precedence()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_destination_hash text;
  v_routing_source text;
begin
  if tg_op = 'UPDATE' and old.preference = 'opted_out' and new.preference <> 'opted_out' then
    new.preference := old.preference;
    new.legal_basis := old.legal_basis;
    new.source := old.source;
    new.captured_at := old.captured_at;
    return new;
  end if;

  if new.channel = 'whatsapp' then
    begin
      select private.eva_whatsapp_destination_hash(lead.contact_number)
        into v_destination_hash
      from public.crm_leads lead
      where lead.id = new.lead_id
        and lead.empresa_id = new.empresa_id;
    exception when sqlstate '22023' then
      v_destination_hash := null;
    end;
  end if;

  if exists (
    select 1
    from public.crm_contact_suppressions suppression
    where suppression.empresa_id = new.empresa_id
      and suppression.active
      and suppression.channel in ('all', new.channel)
      and (
        suppression.lead_id = new.lead_id
        or (
          new.channel = 'whatsapp'
          and v_destination_hash is not null
          and suppression.destination_hash = v_destination_hash
        )
      )
  ) then
    new.preference := 'opted_out';
    return new;
  end if;

  if new.preference = 'opted_out' then
    return new;
  end if;

  -- Consentimento com evidência da fonte: nada é reescrito.
  if new.preference = 'opted_in' and coalesce(new.evidence, '{}'::jsonb) <> '{}'::jsonb then
    new.captured_at := coalesce(new.captured_at, now());
    return new;
  end if;

  -- Lead da captação sem consentimento comprovado nasce unknown: o atestado do operador
  -- não vale para quem a Eva acabou de captar.
  select lead.routing_source into v_routing_source
  from public.crm_leads lead
  where lead.id = new.lead_id and lead.empresa_id = new.empresa_id;
  if v_routing_source = 'eva_captacao' then
    return new;
  end if;

  new.preference := 'opted_in';
  new.legal_basis := 'consent';
  new.source := 'operator_attestation_eva_ingress_20260907';
  new.captured_at := coalesce(new.captured_at, now());
  return new;
end;
$$;
revoke all on function private.eva_enforce_campaign_consent_precedence()
  from public, anon, authenticated, service_role;

-- ── 2. Gatilho do lead: não sobrescreve nem atesta lead da captação ──────────────────────
create or replace function private.eva_default_campaign_consent_for_lead()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  -- Lead da captação de anúncios: o consentimento vem do formulário, com evidência.
  if new.routing_source = 'eva_captacao' then
    return new;
  end if;
  if nullif(btrim(coalesce(new.contact_number, '')), '') is not null then
    insert into public.crm_contact_preferences (empresa_id, lead_id, channel, preference, legal_basis, source)
    values (new.empresa_id, new.id, 'whatsapp', 'opted_in', 'consent', 'operator_attestation_eva_ingress_20260907')
    on conflict (empresa_id, lead_id, channel) do nothing;
  end if;
  if nullif(btrim(coalesce(new.primary_email, '')), '') is not null then
    insert into public.crm_contact_preferences (empresa_id, lead_id, channel, preference, legal_basis, source)
    values (new.empresa_id, new.id, 'email', 'opted_in', 'consent', 'operator_attestation_eva_ingress_20260907')
    on conflict (empresa_id, lead_id, channel) do nothing;
  end if;
  return new;
end;
$$;
revoke all on function private.eva_default_campaign_consent_for_lead()
  from public, anon, authenticated, service_role;

-- ── 3. Novo estado da 1ª mensagem: aguardando confirmação do número ──────────────────────
do $$
declare
  constraint_row record;
begin
  for constraint_row in
    select con.conname
    from pg_constraint con
    where con.conrelid = 'public.crm_lead_acquisition_touches'::regclass
      and con.contype = 'c'
      and pg_get_constraintdef(con.oid) like '%first_touch_status%'
  loop
    execute format('alter table public.crm_lead_acquisition_touches drop constraint %I',
      constraint_row.conname);
  end loop;
end $$;
alter table public.crm_lead_acquisition_touches
  add constraint crm_lead_acquisition_touches_first_touch_status_check
  check (first_touch_status in (
    'queued', 'skipped_flag_off', 'skipped_no_consent', 'skipped_no_approach',
    'skipped_existing_conversation', 'skipped_opted_out', 'skipped_duplicate',
    'skipped_by_approach', 'not_applicable', 'awaiting_confirmation'));

-- ── 4. Entrada do lead: formulário não aciona a abordagem sem confirmar o número ─────────
-- Mesma função de 20261026230000 com três mudanças: limite diário por telefone no formulário,
-- 'awaiting_confirmation' no lugar da abordagem e a evidência marcando phone_confirmed = false.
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
  -- Formulário aceita qualquer número digitado: no máximo 3 entradas por telefone por dia, para
  -- ninguém usar o formulário para acionar a abordagem no número de um terceiro (revisão 25/10, item 16).
  if p_capture_kind = 'form'
     and not private.eva_lead_intake_rate_hit(
       'phoneday:' || private.eva_whatsapp_destination_hash(v_phone), 3, 86400) then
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
        'capture_kind', p_capture_kind, 'phone_confirmed', false,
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
    elsif p_capture_kind = 'form' then
      -- O número do formulário não foi confirmado (pode ser de terceiro). A Eva não escreve primeiro:
      -- o lead fica "aguardando confirmação" até mandar a primeira mensagem pelo link do WhatsApp
      -- (código EVA-XXXXXX) ou responder, o que prova que o número é dele.
      v_first_touch := 'awaiting_confirmation';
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

notify pgrst, 'reload schema';
commit;
