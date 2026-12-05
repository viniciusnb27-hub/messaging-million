-- Revisão 25/10/2026 (Fable), itens 3, 4, 12, 13, 14 e 22: quem pediu para sair não recebe mensagem.
--
-- Produção (MobiMedical) está com eva.lead_capture_ads e eva.ad_lead_approach LIGADAS. Esta
-- migration fecha os caminhos pelos quais um descadastro era perdido ou ignorado:
--
--   3. Opt-out pela API (crm-inbound-lead) gravava a supressão com upsert onConflict
--      "empresa_id,lead_id,channel,active", que não casa com o índice único por expressão
--      criado em 20261026190600 (coalesce(product_key,'')): o Postgres devolvia 42P10, a
--      chamada dava 500 e a supressão nunca era gravada. Passa a gravar por RPC
--      (insert ... where not exists), como faz eva_record_inbound_optout_core.
--   4. O motor de follow-up só olhava a blacklist. Agora a lista de candidatos descarta quem
--      tem supressão (por lead e por telefone), preferência "não quero" ou status CANCELADO, e
--      a Edge repete a checagem logo antes do envio (public.eva_whatsapp_contact_blocked).
--   12. O mesmo bloqueio (inclusive o status do cliente) vale para o follow-up genérico
--      (lead sem resposta, proposta, cadastro, pagamento) e para o claim do blast.
--   14. Telefone: o opt-out recebido procurava o lead só por kind = 'phone' com o número
--      normalizado de um jeito; agora procura por 'phone' e 'phone_br' em todas as formas do
--      número (private.eva_phone_variants) e a checagem de bloqueio compara todas as formas.
--   22. Descadastro de e-mail passa a gravar a supressão e a preferência no CRM.
--
-- Todas as funções novas são service_role-only. As SECURITY DEFINER leem tabelas que o
-- service_role não pode ler direto (private.*, financeiro) ou gravam supressão com
-- search_path vazio; cada uma tem revoke de public/anon/authenticated.
-- Nenhuma linha existente muda.

-- SECURITY DEFINER (justificativa): as funções abaixo leem private.*, o financeiro e as supressões de todas as
-- conversas, ou gravam supressão/preferência da empresa, o que o service_role não alcança direto; todas têm
-- search_path vazio ou fixo, conferem service_role (auth.role()) quando públicas e têm REVOKE de
-- public/anon/authenticated.

begin;

-- ── 1. Formas do mesmo telefone ──────────────────────────────────────────────────────────
create or replace function private.eva_phone_variants(p_phone text)
returns text[]
language plpgsql
stable
set search_path = ''
as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_canonical text;
  v_all text[];
begin
  if v_digits = '' then
    return '{}'::text[];
  end if;
  v_canonical := private.eva_phone_br_canonical(v_digits);
  v_all := array[v_digits, private.eva_br_mobile_ninth_digit(v_digits)];
  if v_canonical is not null then
    v_all := v_all || array[v_canonical, substr(v_canonical, 3)];
  end if;
  if v_digits like '55%' then
    v_all := v_all || array[substr(v_digits, 3)];
  end if;
  return coalesce((
    select array_agg(distinct item) from unnest(v_all) as item
    where item is not null and item <> ''
  ), '{}'::text[]);
end;
$$;
revoke all on function private.eva_phone_variants(text) from public, anon, authenticated;
grant execute on function private.eva_phone_variants(text) to service_role;

-- ── 2. Bloqueio de WhatsApp: supressão, preferência e status do cliente ──────────────────
-- Fecha para o lado seguro: qualquer erro de leitura devolve "bloqueado".
-- Uma supressão por produto também bloqueia aqui (quem lê sem saber o produto trata qualquer
-- linha como bloqueio, regra de 20261026190600).
create or replace function private.eva_contact_whatsapp_blocked(p_empresa_id uuid, p_phone text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_variants text[];
  v_hashes text[];
  v_leads uuid[];
begin
  v_variants := private.eva_phone_variants(p_phone);
  if p_empresa_id is null or cardinality(v_variants) = 0 then
    return true;
  end if;
  select coalesce(array_agg(encode(extensions.digest(item, 'sha256'), 'hex')), '{}'::text[])
    into v_hashes
  from unnest(v_variants) as item;
  begin
    v_hashes := v_hashes || private.eva_whatsapp_destination_hash(p_phone);
  exception when others then
    null;
  end;

  select coalesce(array_agg(distinct identity_row.lead_id), '{}'::uuid[]) into v_leads
  from public.crm_lead_identities identity_row
  where identity_row.empresa_id = p_empresa_id
    and identity_row.kind in ('phone', 'phone_br')
    and identity_row.canonical_value = any (v_variants);

  if exists (
    select 1 from public.crm_contact_suppressions suppression
    where suppression.empresa_id = p_empresa_id and suppression.active
      and suppression.channel in ('all', 'whatsapp')
      and (suppression.lead_id = any (v_leads) or suppression.destination_hash = any (v_hashes))
  ) then
    return true;
  end if;

  if exists (
    select 1 from public.crm_contact_preferences preference_row
    where preference_row.empresa_id = p_empresa_id
      and preference_row.lead_id = any (v_leads)
      and preference_row.channel = 'whatsapp'
      and preference_row.preference = 'opted_out'
  ) then
    return true;
  end if;

  -- Contrato da coordenação: CANCELADO (tinha plano pago e cancelou) não recebe nada.
  return coalesce(private.eva_ad_lead_client_status(p_empresa_id, p_phone), '') = 'CANCELADO';
exception when others then
  return true;
end;
$$;
revoke all on function private.eva_contact_whatsapp_blocked(uuid, text)
  from public, anon, authenticated;
grant execute on function private.eva_contact_whatsapp_blocked(uuid, text) to service_role;

-- SECURITY DEFINER: lê crm_lead_identities, supressões, preferências e o adaptador de status
-- (private/financeiro), que o service_role não alcança direto. Só service_role chama.
create or replace function public.eva_whatsapp_contact_blocked(p_empresa_id uuid, p_phone text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_contact_blocked_denied' using errcode = '42501';
  end if;
  return private.eva_contact_whatsapp_blocked(p_empresa_id, p_phone);
end;
$$;
revoke all on function public.eva_whatsapp_contact_blocked(uuid, text)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_contact_blocked(uuid, text) to service_role;

-- ── 3. Follow-up: candidatos sem quem pediu para sair ────────────────────────────────────
-- A função de 20261026270000 passa a ser a "bruta" (privada); a pública, com a mesma
-- assinatura, descarta os bloqueados e devolve até p_limit.
do $$
begin
  if to_regprocedure('private.eva_followup_candidates_raw(integer)') is null then
    alter function public.eva_followup_candidates(integer) rename to eva_followup_candidates_raw;
    alter function public.eva_followup_candidates_raw(integer) set schema private;
  end if;
end $$;
revoke all on function private.eva_followup_candidates_raw(integer)
  from public, anon, authenticated;
grant execute on function private.eva_followup_candidates_raw(integer) to service_role;

-- SECURITY DEFINER: a bruta lê private.* e conversas de todas as empresas.
create or replace function public.eva_followup_candidates(p_limit integer default 50)
returns table (
  touch_kind text, step_no integer, subject_ref text, tenant_id uuid, conv_id uuid,
  anchor_ts timestamptz, body_template text, vars jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'followup_engine_denied' using errcode = '42501';
  end if;
  return query
  select raw.touch_kind, raw.step_no, raw.subject_ref, raw.tenant_id, raw.conv_id,
         raw.anchor_ts, raw.body_template, raw.vars
  from private.eva_followup_candidates_raw(least(v_limit * 3, 200)) as raw
  join public.conversations conversation_row on conversation_row.id = raw.conv_id
  where not private.eva_contact_whatsapp_blocked(raw.tenant_id, conversation_row.contact_number)
  order by raw.anchor_ts
  limit v_limit;
end;
$$;
revoke all on function public.eva_followup_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_followup_candidates(integer) to service_role;

-- ── 4. Opt-out pela API: gravação sem ON CONFLICT ────────────────────────────────────────
-- SECURITY DEFINER: grava em crm_contact_suppressions/preferences da empresa informada, depois
-- de conferir que o lead pertence a ela. Só service_role (a Edge crm-inbound-lead já validou a
-- chave HMAC da empresa).
create or replace function public.eva_crm_record_api_optout(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_channel text,
  p_reason text,
  p_source text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash text;
  v_reason text := left(btrim(coalesce(p_reason, '')), 160);
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'api_optout_denied' using errcode = '42501';
  end if;
  if p_channel is null or p_channel not in ('whatsapp', 'email') then
    raise exception 'invalid optout channel' using errcode = '22023';
  end if;
  if char_length(v_reason) < 2 then
    v_reason := 'descadastro recebido pela API';
  end if;
  if not exists (
    select 1 from public.crm_leads lead_row
    where lead_row.id = p_lead_id and lead_row.empresa_id = p_empresa_id
  ) then
    raise exception 'optout lead is outside tenant' using errcode = '42501';
  end if;

  if p_channel = 'whatsapp' then
    begin
      select private.eva_whatsapp_destination_hash(lead_row.contact_number) into v_hash
      from public.crm_leads lead_row where lead_row.id = p_lead_id;
    exception when others then
      v_hash := null;
    end;
  end if;

  insert into public.crm_contact_suppressions
    (empresa_id, lead_id, channel, reason, source, active, destination_hash)
  select p_empresa_id, p_lead_id, p_channel, v_reason, left(btrim(coalesce(p_source, 'api')), 100),
         true, v_hash
  where not exists (
    select 1 from public.crm_contact_suppressions suppression
    where suppression.empresa_id = p_empresa_id and suppression.lead_id = p_lead_id
      and suppression.channel = p_channel and suppression.active
      and suppression.product_key is null
  )
  on conflict do nothing;

  insert into public.crm_contact_preferences
    (empresa_id, lead_id, channel, preference, source, captured_at, updated_at)
  values (p_empresa_id, p_lead_id, p_channel, 'opted_out', left(btrim(coalesce(p_source, 'api')), 100),
          now(), now())
  on conflict (empresa_id, lead_id, channel) do update
    set preference = 'opted_out', source = excluded.source, captured_at = excluded.captured_at,
        updated_at = now();
end;
$$;
revoke all on function public.eva_crm_record_api_optout(uuid, uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_crm_record_api_optout(uuid, uuid, text, text, text)
  to service_role;

-- ── 5. Descadastro de e-mail chega ao CRM ────────────────────────────────────────────────
-- SECURITY DEFINER: grava supressão e preferência de e-mail na empresa do envio. O lead vem
-- do destinatário da campanha; leads com o mesmo e-mail na empresa também são cobertos.
create or replace function public.eva_email_unsubscribe_to_crm(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_email text,
  p_source text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_lead uuid;
  v_count integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'email_unsubscribe_denied' using errcode = '42501';
  end if;
  if p_empresa_id is null then
    return 0;
  end if;
  for v_lead in
    select lead_row.id from public.crm_leads lead_row
    where lead_row.empresa_id = p_empresa_id and lead_row.id = p_lead_id
    union
    select identity_row.lead_id from public.crm_lead_identities identity_row
    where v_email <> '' and identity_row.empresa_id = p_empresa_id
      and identity_row.kind = 'email' and identity_row.canonical_value = v_email
  loop
    insert into public.crm_contact_suppressions
      (empresa_id, lead_id, channel, reason, source, active)
    select p_empresa_id, v_lead, 'email', 'descadastro de e-mail',
           left(btrim(coalesce(p_source, 'email_unsubscribe')), 100), true
    where not exists (
      select 1 from public.crm_contact_suppressions suppression
      where suppression.empresa_id = p_empresa_id and suppression.lead_id = v_lead
        and suppression.channel in ('email', 'all') and suppression.active
        and suppression.product_key is null
    )
    on conflict do nothing;

    insert into public.crm_contact_preferences
      (empresa_id, lead_id, channel, preference, source, captured_at, updated_at)
    values (p_empresa_id, v_lead, 'email', 'opted_out',
            left(btrim(coalesce(p_source, 'email_unsubscribe')), 100), now(), now())
    on conflict (empresa_id, lead_id, channel) do update
      set preference = 'opted_out', source = excluded.source, captured_at = excluded.captured_at,
          updated_at = now();
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke all on function public.eva_email_unsubscribe_to_crm(uuid, uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_email_unsubscribe_to_crm(uuid, uuid, text, text)
  to service_role;

-- ── 6. Opt-out recebido pelo WhatsApp acha o lead em todas as formas do telefone ─────────
-- Mesma função de 20261026190600; muda só a busca do lead (kind phone/phone_br e todas as
-- formas do número). Assinatura, SECURITY DEFINER, search_path e grants não mudam.
create or replace function private.eva_record_inbound_optout_core(
  p_empresa_id uuid,
  p_conversation_id uuid,
  p_device_id uuid,
  p_destination text,
  p_reason text,
  p_source text,
  p_event_key text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_destination text := private.eva_br_mobile_ninth_digit(
    regexp_replace(coalesce(p_destination, ''), '\D', '', 'g'));
  v_device_id uuid := p_device_id;
  v_product text;
  v_scope_product text;
  v_hash text;
  v_lead_id uuid;
  v_audit_rows integer := 0;
begin
  if p_empresa_id is null
    or (p_conversation_id is null and p_device_id is null)
    or char_length(v_destination) < 10 or char_length(v_destination) > 15
    or char_length(btrim(coalesce(p_reason, ''))) < 2
    or char_length(btrim(coalesce(p_source, ''))) < 2
    or char_length(coalesce(p_event_key, '')) < 32 then
    raise exception 'invalid inbound optout command' using errcode = '22023';
  end if;

  if p_conversation_id is not null then
    select coalesce(v_device_id, conversation.device_id) into v_device_id
      from public.conversations conversation
     where conversation.id = p_conversation_id and conversation.empresa_id = p_empresa_id;
    if not found then
      raise exception 'inbound optout conversation is outside tenant' using errcode = '42501';
    end if;
  elsif not exists (
    select 1 from public.device_empresa_assignments assignment
     where assignment.device_id = p_device_id and assignment.empresa_id = p_empresa_id
       and assignment.released_at is null
  ) then
    raise exception 'inbound optout device is outside tenant' using errcode = '42501';
  end if;

  if v_device_id is not null then
    v_product := private.eva_chip_device_product(p_empresa_id, v_device_id);
  end if;
  if v_product is not null and private.eva_chips_flag(p_empresa_id, 'eva.optout_por_produto') then
    v_scope_product := v_product;
  end if;

  v_hash := encode(extensions.digest(v_destination, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(p_empresa_id::text || ':' || v_hash, 0));
  insert into public.crm_contact_optout_audit
    (empresa_id, conversation_id, channel, destination_hash, event_key, reason, source,
     product_key, device_id)
  values
    (p_empresa_id, p_conversation_id, 'all', v_hash, p_event_key, left(btrim(p_reason), 160),
     left(btrim(p_source), 100), v_product, v_device_id)
  on conflict (empresa_id, event_key) do nothing;
  get diagnostics v_audit_rows = row_count;

  -- O telefone pode estar gravado só com dígitos ('phone') ou na forma canônica ('phone_br'),
  -- com ou sem 55 e com ou sem o nono dígito: procura por todas as formas.
  select identity.lead_id into v_lead_id
  from public.crm_lead_identities identity
  where identity.empresa_id = p_empresa_id
    and identity.kind in ('phone', 'phone_br')
    and identity.canonical_value = any (private.eva_phone_variants(v_destination))
  order by identity.last_seen_at desc nulls last, identity.lead_id
  limit 1;

  -- A preferência do lead vale para a empresa toda: só o opt-out de todos os produtos a altera.
  if v_lead_id is not null and v_scope_product is null then
    insert into public.crm_contact_preferences
      (empresa_id, lead_id, channel, preference, source, captured_at, updated_at)
    values (p_empresa_id, v_lead_id, 'whatsapp', 'opted_out', left(btrim(p_source), 100), now(), now())
    on conflict (empresa_id, lead_id, channel) do update
      set preference = 'opted_out', source = excluded.source, captured_at = excluded.captured_at, updated_at = now();
  end if;

  insert into public.crm_contact_suppressions
    (empresa_id, lead_id, channel, reason, source, active, destination_hash, product_key)
  select p_empresa_id, v_lead_id, 'all', left(btrim(p_reason), 160), left(btrim(p_source), 100),
         true, v_hash, v_scope_product
  where not exists (
    select 1 from public.crm_contact_suppressions suppression
    where suppression.empresa_id = p_empresa_id and suppression.channel = 'all'
      and suppression.active and suppression.destination_hash = v_hash
      and (suppression.product_key is null
        or suppression.product_key is not distinct from v_scope_product)
  )
  and not exists (
    select 1 from public.crm_contact_suppressions suppression
    where v_lead_id is not null
      and suppression.empresa_id = p_empresa_id and suppression.lead_id = v_lead_id
      and suppression.channel = 'all' and suppression.active
      and (suppression.product_key is null
        or suppression.product_key is not distinct from v_scope_product)
  );

  update public.blast_contacts contact
  set status = 'cancelled', claimed_at = null, claim_token = null, next_attempt_at = null,
      error_message = 'Contato descadastrado por solicitação recebida.'
  from public.blast_campaigns campaign
  left join public.agents agent on agent.id = campaign.agent_id
  left join public.pipelines pipeline on pipeline.id = agent.crm_pipeline_id
  where contact.campaign_id = campaign.id and campaign.empresa_id = p_empresa_id
    and contact.status in ('pending', 'processing')
    and (v_scope_product is null or pipeline.product_key is not distinct from v_scope_product)
    and encode(
      extensions.digest(
        private.eva_br_mobile_ninth_digit(regexp_replace(contact.phone, '\D', '', 'g')),
        'sha256'
      ),
      'hex'
    ) = v_hash;

  return jsonb_build_object(
    'recorded', v_audit_rows > 0,
    'destination_hash', v_hash,
    'lead_id', v_lead_id,
    'product_key', v_scope_product,
    'scope', case when v_scope_product is null then 'all_products' else 'product' end);
end;
$$;
revoke all on function private.eva_record_inbound_optout_core(uuid, uuid, uuid, text, text, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_record_inbound_optout_core(uuid, uuid, uuid, text, text, text, text)
  to service_role;

notify pgrst, 'reload schema';
commit;
