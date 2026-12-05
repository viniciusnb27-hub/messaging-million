-- Origem de anúncio clique-para-WhatsApp (CTWA) no chip UAZAPI.
-- O uazapi-webhook lê o `externalAdReply`/`referral` da mensagem e chama a RPC abaixo, que grava
-- o toque de aquisição (canal ANUNCIO_META, id do anúncio, ctwa_clid) sem o cliente mandar o
-- código EVA-XXXXXX. Aditiva: flag nova desligada, duas colunas e o check de capture_kind ampliado.
-- dono: Ederson

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.whatsapp_ctwa_origem', false)
on conflict (flag_key) do nothing;

-- ── 1. Colunas e check (aditivos) ────────────────────────────────────────────────────────
alter table public.crm_lead_acquisition_touches
  add column if not exists ctwa_clid text check (char_length(ctwa_clid) <= 500),
  add column if not exists source_url text check (char_length(source_url) <= 1000);

alter table public.crm_lead_acquisition_touches
  drop constraint if exists crm_lead_acquisition_touches_capture_kind_check;
alter table public.crm_lead_acquisition_touches
  add constraint crm_lead_acquisition_touches_capture_kind_check
  check (capture_kind in ('form', 'meta_lead_ads', 'whatsapp_link', 'whatsapp_ctwa'));

-- ── 2. Registro do toque CTWA ────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê a empresa do chip, flags e fontes em tabelas private e
-- escreve em crm_lead_acquisition_touches, que só as RPCs eva_lead_intake_* escrevem. Execute só
-- para service_role (o uazapi-webhook). Não devolve nome nem telefone.
create or replace function public.eva_whatsapp_ctwa_touch_record(
  p_device_id uuid, p_contact_number text, p_referral jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
  v_ad_id text;
  v_ctwa_clid text;
  v_source_url text;
  v_phone text;
  v_conversation public.conversations;
  v_source private.eva_lead_intake_sources;
  v_source_key text;
  v_lead_id uuid;
  v_touch_id uuid;
  v_external_key text;
begin
  select assignment.empresa_id into v_empresa_id
  from public.device_empresa_assignments assignment
  where assignment.device_id = p_device_id and assignment.released_at is null
  limit 1;
  if v_empresa_id is null then
    return jsonb_build_object('ok', false, 'code', 'device_without_empresa');
  end if;
  if not private.eva_chips_flag(v_empresa_id, 'eva.whatsapp_ctwa_origem') then
    return jsonb_build_object('ok', false, 'code', 'flag_off');
  end if;

  v_ad_id := btrim(coalesce(p_referral ->> 'adId', p_referral ->> 'ad_id', ''));
  if v_ad_id !~ '^[A-Za-z0-9_.:-]{1,100}$' then
    return jsonb_build_object('ok', false, 'code', 'invalid_referral');
  end if;
  v_ctwa_clid := nullif(left(btrim(coalesce(p_referral ->> 'ctwaClid', '')), 500), '');
  v_source_url := nullif(left(btrim(coalesce(p_referral ->> 'sourceUrl', '')), 1000), '');
  if v_source_url !~* '^https?://' then
    v_source_url := null;
  end if;

  v_phone := regexp_replace(coalesce(p_contact_number, ''), '[^0-9]', '', 'g');
  if v_phone = '' then
    return jsonb_build_object('ok', false, 'code', 'invalid_contact');
  end if;
  select * into v_conversation
  from public.conversations conversation
  where conversation.device_id = p_device_id
    and conversation.contact_number in (p_contact_number, v_phone)
    and conversation.empresa_id = v_empresa_id
  order by conversation.last_message_at desc nulls last, conversation.created_at desc, conversation.id
  limit 1;
  if v_conversation.id is null then
    return jsonb_build_object('ok', false, 'code', 'conversation_not_found');
  end if;

  -- Fonte ativa da empresa; a do próprio chip primeiro.
  select * into v_source
  from private.eva_lead_intake_sources source
  where source.empresa_id = v_empresa_id and source.active
  order by (source.opening_device_id = p_device_id) desc nulls last, source.updated_at desc, source.id
  limit 1;
  v_source_key := coalesce(v_source.source_key, 'whatsapp-ctwa');

  select lead.id into v_lead_id
  from public.crm_leads lead
  where lead.conversation_id = v_conversation.id and lead.lifecycle_status <> 'archived';
  if v_lead_id is null then
    select lead.id into v_lead_id
    from public.crm_lead_identities identity_row
    join public.crm_leads lead on lead.id = identity_row.lead_id
    where identity_row.empresa_id = v_empresa_id
      and identity_row.kind in ('phone', 'phone_br')
      and identity_row.canonical_value = v_phone
      and lead.lifecycle_status <> 'archived'
    order by lead.updated_at desc, lead.id
    limit 1;
  end if;

  v_external_key := 'ctwa:' || v_conversation.id::text || ':' || v_ad_id;

  insert into public.crm_lead_acquisition_touches (
    empresa_id, lead_id, conversation_id, source_id, source_key, capture_kind, channel,
    cost_center_key, product_key, meta_ad_id, ctwa_clid, source_url, external_key, outcome,
    is_first_touch, first_touch_status
  ) values (
    v_empresa_id, v_lead_id, v_conversation.id, v_source.id, v_source_key, 'whatsapp_ctwa',
    'ANUNCIO_META', 'ANUNCIO_META/ad:' || v_ad_id, v_source.product_key, v_ad_id, v_ctwa_clid,
    v_source_url, v_external_key,
    case when v_lead_id is null then 'pending_conversation' else 'updated' end,
    not exists (
      select 1 from public.crm_lead_acquisition_touches touch
      where touch.empresa_id = v_empresa_id
        and (touch.conversation_id = v_conversation.id
          or (v_lead_id is not null and touch.lead_id = v_lead_id))),
    'not_applicable'
  )
  on conflict (empresa_id, external_key) do nothing
  returning id into v_touch_id;

  if v_lead_id is not null then
    insert into public.crm_lead_origins (empresa_id, lead_id, source, external_id, attribution)
    values (v_empresa_id, v_lead_id, v_source_key, v_external_key,
      jsonb_strip_nulls(jsonb_build_object(
        'channel', 'ANUNCIO_META', 'meta_ad_id', v_ad_id, 'ctwa_clid', v_ctwa_clid)))
    on conflict (empresa_id, source, external_id) do update set last_seen_at = now();
  end if;

  return jsonb_build_object(
    'ok', true,
    'code', case when v_touch_id is null then 'duplicate' else 'recorded' end,
    'recorded', v_touch_id is not null,
    'touch_id', v_touch_id,
    'lead_found', v_lead_id is not null);
end;
$$;
revoke all on function public.eva_whatsapp_ctwa_touch_record(uuid, text, jsonb)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_ctwa_touch_record(uuid, text, jsonb) to service_role;
