-- Disparo em massa pelo WhatsApp oficial (contas BM da Meta) via Messaging Million (05/12/2026).
--
-- Decisão do dono (05/12/2026): revoga a regra de 26/10 ("o número oficial não entra no disparo
-- em massa"). O número oficial com a finalidade "disparo" pode enviar campanhas com template
-- aprovado. O envio não sai da Eva: a Eva confere tudo que já confere no disparo (opt-out,
-- blacklist, cliente, teto de contato, janela 8-20, meta diária) e entrega o contato ao
-- Messaging Million, que cuida da fila, da velocidade por número e do teto diário por BM.
-- Começa com cerca de 4 mil por dia e sobe conforme a Meta libera.
--
--   1. Flag eva.disparo_oficial (desligada).
--   2. Número oficial: finalidade "disparo" e bm_key (qual BM, e portanto qual token no
--      Messaging Million). O token nunca fica na Eva.
--   3. Campanha: dispatch_channel ('uazapi' padrão ou 'meta_official'), template aprovado, variáveis e
--      números escolhidos. Campanha oficial nunca vai para o eva-queue (queue_kernel_enabled
--      falso), só para o blast-processor.
--   4. Contato: id da mensagem no Messaging Million e status oficial (fila, aceito, enviado,
--      entregue, lido, falhou, expirou).
--   5. RPCs: configuração para o processador e para o webhook (service_role) e configuração
--      da campanha pela tela (dono na Diretoria).
--
-- Não toca provedor nem segredo. O channel legado continua 'whatsapp'; toda campanha atual
-- recebe dispatch_channel = 'uazapi', sem mudar o contrato do gestor de campanhas.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: Diretoria (liga o disparo oficial por empresa, depois do piloto no Messaging Million).
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.disparo_oficial',
  false,
  jsonb_build_object(
    'description', 'Disparo em massa pelo número oficial (contas BM) via Messaging Million.',
    'release', 'eva_disparo_oficial_bm_20261205'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Número oficial: finalidade "disparo" e BM ─────────────────────────────────────────
alter table private.eva_whatsapp_official_numbers
  drop constraint if exists eva_whatsapp_official_numbers_purposes_check;
alter table private.eva_whatsapp_official_numbers
  add constraint eva_whatsapp_official_numbers_purposes_check check (
    cardinality(purposes) between 1 and 4
    and purposes <@ array['atendimento', 'otp', 'cobranca', 'disparo']::text[]);

alter table private.eva_whatsapp_official_numbers
  add column if not exists bm_key text
    check (bm_key is null or bm_key ~ '^[a-z0-9][a-z0-9_-]{0,63}$');

create or replace function pg_temp.eva_disparo_oficial_patch(
  p_function regprocedure, p_pattern text, p_replacement text, p_expected integer)
returns void
language plpgsql
as $$
declare
  v_definition text := pg_get_functiondef(p_function);
  v_count integer := regexp_count(v_definition, p_pattern);
begin
  if v_count <> p_expected then
    raise exception 'eva_disparo_oficial: % expected % match(es) of %, found %',
      p_function, p_expected, p_pattern, v_count;
  end if;
  execute regexp_replace(v_definition, p_pattern, p_replacement, 'g');
end;
$$;

-- Cadastro e troca de finalidade aceitam "disparo".
select pg_temp.eva_disparo_oficial_patch(
  'public.eva_whatsapp_official_register(uuid,text,text,text,text,text[],text,text)'::regprocedure,
  'not between 1 and 3', 'not between 1 and 4', 1);
select pg_temp.eva_disparo_oficial_patch(
  'public.eva_whatsapp_official_register(uuid,text,text,text,text,text[],text,text)'::regprocedure,
  'array\[''atendimento'', ''otp'', ''cobranca''\]::text\[\]',
  'array[''atendimento'', ''otp'', ''cobranca'', ''disparo'']::text[]', 1);
select pg_temp.eva_disparo_oficial_patch(
  'public.eva_whatsapp_official_set_purposes(uuid,text[],text)'::regprocedure,
  'not between 1 and 3', 'not between 1 and 4', 1);
select pg_temp.eva_disparo_oficial_patch(
  'public.eva_whatsapp_official_set_purposes(uuid,text[],text)'::regprocedure,
  'array\[''atendimento'', ''otp'', ''cobranca''\]::text\[\]',
  'array[''atendimento'', ''otp'', ''cobranca'', ''disparo'']::text[]', 1);
-- A visão geral mostra a BM de cada número.
select pg_temp.eva_disparo_oficial_patch(
  'public.eva_whatsapp_official_overview(uuid)'::regprocedure,
  '''messagingLimitTier'', n\.messaging_limit_tier,',
  '''messagingLimitTier'', n.messaging_limit_tier, ''bmKey'', n.bm_key,', 1);

drop function pg_temp.eva_disparo_oficial_patch(regprocedure, text, text, integer);

-- BM do número (dono C-Level). O bm_key é o mesmo nome usado em META_BM_TOKENS no Messaging Million.
-- SECURITY DEFINER (justificativa): altera o número em private; só o dono na Diretoria, conferido por dentro.
create or replace function public.eva_whatsapp_official_set_bm(
  p_device_id uuid, p_bm_key text, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_number private.eva_whatsapp_official_numbers;
  v_bm text := nullif(lower(btrim(coalesce(p_bm_key, ''))), '');
begin
  select * into v_number from private.eva_whatsapp_official_numbers n where n.device_id = p_device_id;
  if v_number.device_id is null then
    raise exception 'official_number_not_found' using errcode = 'P0002';
  end if;
  v_user := private.eva_chip_pipeline_require_owner(v_number.empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'official_reason_required' using errcode = '22023';
  end if;
  if v_bm is not null and v_bm !~ '^[a-z0-9][a-z0-9_-]{0,63}$' then
    raise exception 'official_bm_key_invalid' using errcode = '22023';
  end if;

  update private.eva_whatsapp_official_numbers
     set bm_key = v_bm, updated_by = v_user, updated_at = now()
   where device_id = p_device_id;

  insert into public.channel_audit_logs (empresa_id, actor_user_id, action, subject_type, subject_id, metadata)
  values (v_number.empresa_id, v_user, 'whatsapp_official_bm', 'device', p_device_id,
          jsonb_build_object('previous', v_number.bm_key, 'bmKey', v_bm, 'reason', btrim(p_reason)));

  return public.eva_whatsapp_official_overview(v_number.empresa_id);
end;
$$;
revoke all on function public.eva_whatsapp_official_set_bm(uuid, text, text) from public, anon;
grant execute on function public.eva_whatsapp_official_set_bm(uuid, text, text) to authenticated;

-- Para sincronizar templates de várias BMs pelo Messaging Million: um número com BM por WABA.
-- Mesmas condições de eva_whatsapp_official_sync_targets (dono C-Level e flag eva.whatsapp_cloud).
-- SECURITY DEFINER (justificativa): lista os números em private; confere a permissão por dentro.
create or replace function public.eva_whatsapp_official_sync_senders(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  perform private.eva_chip_pipeline_require_owner(p_empresa_id);
  if not private.eva_chips_flag(p_empresa_id, 'eva.whatsapp_cloud') then
    raise exception 'official_whatsapp_disabled' using errcode = '55000';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'wabaId', x.waba_id, 'phoneNumberId', x.phone_number_id, 'bmKey', x.bm_key)
      order by x.waba_id), '[]'::jsonb)
      from (
        select distinct on (n.waba_id) n.waba_id, n.phone_number_id, n.bm_key
          from private.eva_whatsapp_official_numbers n
         where n.empresa_id = p_empresa_id and n.bm_key is not null
         order by n.waba_id, n.created_at) x);
end;
$$;
revoke all on function public.eva_whatsapp_official_sync_senders(uuid) from public, anon;
grant execute on function public.eva_whatsapp_official_sync_senders(uuid) to authenticated;

-- ── 3. Campanha: canal oficial ────────────────────────────────────────────────────────────
alter table public.blast_campaigns
  add column if not exists dispatch_channel text not null default 'uazapi',
  add column if not exists official_template_id uuid
    references private.eva_whatsapp_official_templates(id) on delete restrict,
  add column if not exists official_variables jsonb not null default '[]'::jsonb,
  add column if not exists official_device_ids uuid[];

alter table public.blast_campaigns drop constraint if exists blast_campaigns_dispatch_channel_check;
alter table public.blast_campaigns
  add constraint blast_campaigns_dispatch_channel_check check (dispatch_channel in ('uazapi', 'meta_official'));
alter table public.blast_campaigns drop constraint if exists blast_campaigns_official_shape_check;
alter table public.blast_campaigns
  add constraint blast_campaigns_official_shape_check check (
    jsonb_typeof(official_variables) = 'array'
    and jsonb_array_length(official_variables) <= 20
    and (dispatch_channel <> 'meta_official'
         or (official_template_id is not null and not queue_kernel_enabled)));

-- Motivo de pausa da campanha oficial (flag desligada, template, números ou Messaging Million).
-- NOT VALID: não reconfere linhas antigas, só as novas gravações.
alter table public.blast_campaigns drop constraint if exists blast_campaigns_pause_code_check;
alter table public.blast_campaigns add constraint blast_campaigns_pause_code_check
  check (pause_code is null or pause_code in ('no_healthy_device', 'delivery_unknown', 'authorization',
    'membership_revoked', 'manual', 'optout_spike', 'lote_janela', 'lote_proporcao', 'lote_ddd',
    'message_invalid', 'lgpd_basis_missing', 'official_config')) not valid;

-- ── 4. Contato: mensagem no Messaging Million ────────────────────────────────────────────
alter table public.blast_contacts
  add column if not exists official_message_id uuid,
  add column if not exists official_status text
    check (official_status is null or official_status in (
      'queued', 'accepted', 'sent', 'delivered', 'read', 'failed', 'expired', 'unknown')),
  add column if not exists official_status_at timestamptz,
  add column if not exists official_error text
    check (official_error is null or char_length(official_error) <= 200);
create unique index if not exists blast_contacts_official_message_id_key
  on public.blast_contacts (official_message_id) where official_message_id is not null;
create index if not exists blast_contacts_official_pending_idx
  on public.blast_contacts (campaign_id, official_status_at)
  where official_status in ('queued', 'accepted');

-- ── 5. RPCs ──────────────────────────────────────────────────────────────────────────────

-- Variável do template: {"source": "primeiro_nome" | "nome" | "nome_fantasia" | "razao_social"
-- | "cidade", "fallback": "texto se faltar"} ou {"source": "fixed", "value": "texto"}.
create or replace function private.eva_blast_official_variables_valid(p_variables jsonb)
returns boolean
language sql
immutable
set search_path = pg_catalog
as $$
  select jsonb_typeof(p_variables) = 'array'
     and jsonb_array_length(p_variables) <= 20
     and not exists (
       select 1 from jsonb_array_elements(p_variables) v
        where jsonb_typeof(v) <> 'object'
           or coalesce(v->>'source', '') not in (
                'primeiro_nome', 'nome', 'nome_fantasia', 'razao_social', 'cidade', 'fixed')
           or (v->>'source' = 'fixed' and char_length(btrim(coalesce(v->>'value', ''))) not between 1 and 60)
           or (v->>'source' <> 'fixed' and char_length(btrim(coalesce(v->>'fallback', ''))) not between 1 and 60));
$$;

-- Configuração do disparo oficial de uma campanha, para o blast-processor.
-- SECURITY DEFINER (justificativa): lê template e números em private; só service_role.
create or replace function public.eva_blast_official_config(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_campaign public.blast_campaigns;
  v_template private.eva_whatsapp_official_templates;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id;
  if v_campaign.id is null then
    raise exception 'campaign_not_found' using errcode = 'P0002';
  end if;
  select * into v_template from private.eva_whatsapp_official_templates
   where id = v_campaign.official_template_id and empresa_id = v_campaign.empresa_id;
  return jsonb_build_object(
    'campaignId', v_campaign.id,
    'channel', v_campaign.dispatch_channel,
    'enabled', private.eva_chips_flag(v_campaign.empresa_id, 'eva.disparo_oficial')
      and private.eva_chips_flag(v_campaign.empresa_id, 'eva.whatsapp_cloud'),
    'variables', v_campaign.official_variables,
    'template', case when v_template.id is null then null else jsonb_build_object(
      'id', v_template.id,
      'empresaId', v_template.empresa_id,
      'wabaId', v_template.waba_id,
      'name', v_template.name,
      'language', v_template.language,
      'category', v_template.category,
      'status', v_template.status,
      'variablesCount', v_template.variables_count) end,
    'senders', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'deviceId', n.device_id,
        'phoneNumberId', n.phone_number_id,
        'wabaId', n.waba_id,
        'bmKey', n.bm_key) order by n.created_at, n.device_id), '[]'::jsonb)
        from private.eva_whatsapp_official_numbers n
       where n.empresa_id = v_campaign.empresa_id
         and 'disparo' = any (n.purposes)
         and n.bm_key is not null
         and n.waba_id = v_template.waba_id
         and (v_campaign.official_device_ids is null
              or n.device_id = any (v_campaign.official_device_ids)))
  );
end;
$$;
revoke all on function public.eva_blast_official_config(uuid) from public, anon, authenticated;
grant execute on function public.eva_blast_official_config(uuid) to service_role;

-- Status vindo do webhook da Meta (biz_opaque_callback_data = id no Messaging Million) ou da
-- conferência no Messaging Million. Só avança (fila < aceito < enviado < entregue < lido);
-- falha e expiração encerram o contato como erro, a menos que já tenha sido entregue.
-- SECURITY DEFINER (justificativa): chamado pelo webhook e pelo processador com service_role.
create or replace function public.eva_blast_official_record_status(
  p_message_id uuid, p_status text, p_error text default null)
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_status text := lower(btrim(coalesce(p_status, '')));
  v_rank integer;
  v_count integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  v_rank := case v_status
    when 'queued' then 1 when 'accepted' then 2 when 'unknown' then 2 when 'sent' then 3
    when 'delivered' then 4 when 'read' then 5 when 'failed' then 6 when 'expired' then 6
    else null end;
  if v_rank is null or p_message_id is null then
    return 0;
  end if;

  update public.blast_contacts c
     set official_status = v_status,
         official_status_at = now(),
         official_error = case when v_rank = 6 then left(nullif(btrim(coalesce(p_error, '')), ''), 200)
                               else c.official_error end,
         status = case when v_rank = 6 then 'error'::public.contact_status else c.status end,
         error_message = case
           when v_status = 'failed' then 'O WhatsApp oficial não entregou a mensagem.'
           when v_status = 'expired' then 'A mensagem oficial não saiu dentro do horário permitido.'
           else c.error_message end
   where c.official_message_id = p_message_id
     and (case coalesce(c.official_status, 'queued')
            when 'queued' then 1 when 'accepted' then 2 when 'unknown' then 2 when 'sent' then 3
            when 'delivered' then 4 when 'read' then 5 else 6 end) < v_rank
     -- Entregue ou lido não volta para falha.
     and not (v_rank = 6 and c.official_status in ('delivered', 'read'));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function public.eva_blast_official_record_status(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_blast_official_record_status(uuid, text, text) to service_role;

-- Opções para a tela: templates aprovados e números de disparo da empresa da campanha.
-- SECURITY DEFINER (justificativa): lê templates e números em private; confere integrations.read por dentro.
create or replace function public.eva_blast_official_options(p_campaign_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_campaign public.blast_campaigns;
begin
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id;
  if v_campaign.id is null or v_user is null
     or not private.eva_has_capability(v_campaign.empresa_id, 'integrations.read', v_user) then
    raise exception 'Official dispatch access denied' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'campaignId', v_campaign.id,
    'channel', v_campaign.dispatch_channel,
    'enabled', private.eva_chips_flag(v_campaign.empresa_id, 'eva.disparo_oficial')
      and private.eva_chips_flag(v_campaign.empresa_id, 'eva.whatsapp_cloud'),
    'canManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(v_campaign.empresa_id, 'integrations.salvy.manage', v_user),
    'templateId', v_campaign.official_template_id,
    'variables', v_campaign.official_variables,
    'deviceIds', to_jsonb(v_campaign.official_device_ids),
    'templates', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', t.id, 'name', t.name, 'language', t.language, 'category', t.category,
        'wabaId', t.waba_id, 'bodyPreview', t.body_preview, 'variablesCount', t.variables_count)
        order by t.name, t.language), '[]'::jsonb)
        from private.eva_whatsapp_official_templates t
       where t.empresa_id = v_campaign.empresa_id and t.status = 'APPROVED'),
    'numbers', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'deviceId', n.device_id, 'name', d.name, 'wabaId', n.waba_id,
        'displayPhoneNumber', n.display_phone_number, 'bmKey', n.bm_key,
        'qualityRating', n.quality_rating, 'messagingLimitTier', n.messaging_limit_tier)
        order by n.created_at, n.device_id), '[]'::jsonb)
        from private.eva_whatsapp_official_numbers n
        join public.devices d on d.id = n.device_id
       where n.empresa_id = v_campaign.empresa_id
         and 'disparo' = any (n.purposes) and n.bm_key is not null)
  );
end;
$$;
revoke all on function public.eva_blast_official_options(uuid) from public, anon;
grant execute on function public.eva_blast_official_options(uuid) to authenticated;

-- Liga a campanha ao canal oficial (ou devolve para a UAZAPI com p_template_id nulo).
-- Só com a campanha parada (pendente ou pausada) e só o dono na Diretoria.
-- SECURITY DEFINER (justificativa): confere template e números em private; dono conferido por dentro.
create or replace function public.eva_blast_official_configure(
  p_campaign_id uuid,
  p_template_id uuid,
  p_variables jsonb,
  p_device_ids uuid[],
  p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_campaign public.blast_campaigns;
  v_template private.eva_whatsapp_official_templates;
  v_variables jsonb := coalesce(p_variables, '[]'::jsonb);
  v_devices uuid[] := nullif(p_device_ids, array[]::uuid[]);
begin
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then
    raise exception 'campaign_not_found' using errcode = 'P0002';
  end if;
  v_user := private.eva_chip_pipeline_require_owner(v_campaign.empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'official_reason_required' using errcode = '22023';
  end if;
  if v_campaign.status not in ('pending', 'paused') then
    raise exception 'campaign_must_be_stopped' using errcode = '55000';
  end if;

  if p_template_id is null then
    update public.blast_campaigns
       set dispatch_channel = 'uazapi', official_template_id = null,
           official_variables = '[]'::jsonb, official_device_ids = null
     where id = p_campaign_id;
  else
    select * into v_template from private.eva_whatsapp_official_templates where id = p_template_id;
    if v_template.id is null or v_template.empresa_id <> v_campaign.empresa_id
       or v_template.status <> 'APPROVED' then
      raise exception 'official_template_not_approved' using errcode = '22023';
    end if;
    if not private.eva_blast_official_variables_valid(v_variables)
       or jsonb_array_length(v_variables) <> v_template.variables_count then
      raise exception 'official_variables_invalid' using errcode = '22023';
    end if;
    if v_devices is not null and exists (
      select 1 from unnest(v_devices) chosen(device_id)
       where not exists (
         select 1 from private.eva_whatsapp_official_numbers n
          where n.device_id = chosen.device_id and n.empresa_id = v_campaign.empresa_id
            and 'disparo' = any (n.purposes) and n.bm_key is not null
            and n.waba_id = v_template.waba_id)) then
      raise exception 'official_numbers_invalid' using errcode = '22023';
    end if;
    if not exists (
      select 1 from private.eva_whatsapp_official_numbers n
       where n.empresa_id = v_campaign.empresa_id and 'disparo' = any (n.purposes)
         and n.bm_key is not null and n.waba_id = v_template.waba_id
         and (v_devices is null or n.device_id = any (v_devices))) then
      raise exception 'official_numbers_missing' using errcode = '22023';
    end if;
    update public.blast_campaigns
       set dispatch_channel = 'meta_official', official_template_id = v_template.id,
           official_variables = v_variables, official_device_ids = v_devices,
           queue_kernel_enabled = false
     where id = p_campaign_id;
  end if;

  insert into public.channel_audit_logs (empresa_id, actor_user_id, action, subject_type, subject_id, metadata)
  values (v_campaign.empresa_id, v_user, 'blast_official_configured', 'blast_campaign', p_campaign_id,
          jsonb_build_object('templateId', p_template_id, 'variables', v_variables,
                             'deviceIds', to_jsonb(v_devices), 'reason', btrim(p_reason)));

  return public.eva_blast_official_options(p_campaign_id);
end;
$$;
revoke all on function public.eva_blast_official_configure(uuid, uuid, jsonb, uuid[], text) from public, anon;
grant execute on function public.eva_blast_official_configure(uuid, uuid, jsonb, uuid[], text) to authenticated;

commit;
