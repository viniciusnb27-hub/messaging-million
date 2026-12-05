-- Opt-out pelo WhatsApp: registro sempre, valendo por produto (G5, 26/10/2026).
--
-- CRM-02: o opt-out recebido gravava supressão da empresa inteira. Com a MobiMedical vendendo
-- mais de um produto (Telemedicina, MobiPedidos, FreeMobi), quem pede para sair das mensagens
-- de um produto não pediu para sair dos outros. A partir daqui:
--   * a supressão ganha product_key (nulo = todos os produtos, como todas as linhas de hoje);
--   * o opt-out recebido pelo chip de um produto grava a supressão daquele produto quando a
--     flag eva.optout_por_produto estiver ligada na empresa. Desligada (padrão), continua
--     valendo para a empresa toda, como hoje;
--   * o produto do chip é o de public.device_empresa_assignments.product_key
--     (private.eva_chip_device_product). Chip sem produto grava para todos os produtos;
--   * uma supressão de todos os produtos sempre cobre a de um produto.
--
-- CRM-13 (LGPD): o opt-out passa a ser registrado também quando o chip não tem agente
-- (mensagem que cai em "Sem atendente"). public.eva_record_unrouted_inbound_optout resolve a
-- empresa pelo chip e grava auditoria e supressão sem precisar de conversa. A auditoria guarda
-- o chip e o produto em todos os casos.
--
-- Quem lê a supressão sem saber o produto continua tratando qualquer linha como bloqueio
-- (lado seguro da LGPD). O worker de campanha (workers/eva-queue) filtra pelo produto da
-- campanha.
--
-- Não toca provedor, segredo nem Edge Function. Nenhum dado existente muda.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.optout_por_produto',
  false,
  jsonb_build_object(
    'description', 'Opt-out recebido pelo WhatsApp vale só para o produto do chip que recebeu.',
    'release', 'eva_whatsapp_entrada_g5_20261026'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Colunas (aditivas) ────────────────────────────────────────────────────────────────
alter table public.crm_contact_suppressions
  add column if not exists product_key text;
alter table public.crm_contact_optout_audit
  add column if not exists product_key text,
  add column if not exists device_id uuid references public.devices(id) on delete set null;

-- Uma supressão ativa por lead/canal/produto (antes: por lead/canal).
create unique index if not exists crm_contact_suppressions_lead_product_unique
  on public.crm_contact_suppressions (empresa_id, lead_id, channel, active, coalesce(product_key, ''))
  where lead_id is not null;
drop index if exists public.crm_contact_suppressions_lead_unique;
create unique index if not exists crm_contact_suppressions_external_product_unique
  on public.crm_contact_suppressions
    (empresa_id, channel, active, cnpj_digits, destination_hash, coalesce(product_key, ''))
  where lead_id is null;
drop index if exists public.crm_contact_suppressions_external_unique;

-- ── 3. Núcleo do registro ────────────────────────────────────────────────────────────────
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

  select identity.lead_id into v_lead_id
  from public.crm_lead_identities identity
  where identity.empresa_id = p_empresa_id
    and identity.kind = 'phone'
    and identity.canonical_value = v_destination
  limit 1;

  -- The lead preference is company-wide: only an opt-out for every product sets it.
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

-- ── 4. Entrada com conversa (assinatura de sempre) ───────────────────────────────────────
create or replace function public.eva_record_inbound_optout(
  p_empresa_id uuid,
  p_conversation_id uuid,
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
begin
  if p_conversation_id is null then
    raise exception 'invalid inbound optout command' using errcode = '22023';
  end if;
  return private.eva_record_inbound_optout_core(
    p_empresa_id, p_conversation_id, null, p_destination, p_reason, p_source, p_event_key);
end;
$$;
revoke all on function public.eva_record_inbound_optout(uuid, uuid, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_record_inbound_optout(uuid, uuid, text, text, text, text)
  to service_role;

-- ── 5. Entrada sem agente ("Sem atendente") ──────────────────────────────────────────────
-- A empresa vem do chip. Chip sem empresa: nada a gravar (devolve recorded=false), a
-- mensagem continua na fila de não roteadas.
create or replace function public.eva_record_unrouted_inbound_optout(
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
  v_empresa_id uuid;
begin
  if p_device_id is null then
    raise exception 'invalid inbound optout command' using errcode = '22023';
  end if;
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa_id is null then
    return jsonb_build_object('recorded', false, 'reason', 'device_without_tenant');
  end if;
  return private.eva_record_inbound_optout_core(
    v_empresa_id, null, p_device_id, p_destination, p_reason, p_source, p_event_key);
end;
$$;
revoke all on function public.eva_record_unrouted_inbound_optout(uuid, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_record_unrouted_inbound_optout(uuid, text, text, text, text)
  to service_role;

notify pgrst, 'reload schema';
commit;
