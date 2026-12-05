-- WhatsApp oficial (WhatsApp Cloud API da Meta) pronto e desligado (26/10/2026).
--
-- Decisão do dono: o disparo em massa continua na UAZAPI (a API oficial é cara para volume).
-- O número oficial fica pronto para atendimento, OTP e cobrança, sem refazer nada depois.
--
--   1. Flag eva.whatsapp_cloud (desligada). Desligada, o webhook oficial confirma o recebimento
--      para a Meta e não grava nada, e a sincronização de templates recusa.
--   2. public.devices aceita provider 'meta_cloud' (constraint e gatilho de identidade). O
--      número oficial é um dispositivo: instance_name guarda o Phone Number ID da Meta.
--   3. private.eva_whatsapp_official_numbers: para que serve o número (atendimento, OTP,
--      cobrança), escolhido pela Diretoria. Não existe a opção "disparo": o número oficial
--      não entra no rodízio de disparo em massa (blast-processor e eva-queue pulam
--      meta_cloud) nem é oferecido pelo roteador de chips a outra conversa
--      (private.eva_chip_router_candidates só devolve o oficial quando ele é o preferido).
--   4. Janela de 24 horas: private.eva_whatsapp_official_contacts guarda a última mensagem do
--      cliente recebida pelo número oficial; public.eva_whatsapp_official_window diz se a
--      janela está aberta. Fora dela só sai template aprovado (a Meta também recusa, 131047).
--   5. Templates (HSM) e status de aprovação: private.eva_whatsapp_official_templates,
--      atualizada pela sincronização (Edge whatsapp-cloud-templates) e pelo webhook
--      (message_template_status_update).
--   6. Custo estimado: private.eva_whatsapp_official_message_costs grava o preço estimado de
--      cada mensagem cobrada pela Meta (status com pricing), pela tabela
--      private.eva_whatsapp_official_prices (estimativa; conferir na tabela da Meta).
--      public.eva_whatsapp_official_costs devolve o custo por conversa para o painel.
--
-- Segurança: as tabelas ficam no schema private, com RLS e só service_role. As RPCs de tela
-- são SECURITY DEFINER porque leem o schema private; cada uma confere a empresa
-- (integrations.read para ler, dono C-Level para mudar) e o GRANT é só authenticated. As
-- RPCs do webhook e da sincronização são só service_role.
--
-- Não toca provedor, segredo nem dado existente. Nenhum chip atual muda.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: Diretoria (o dono liga o número oficial por empresa; o disparo em massa continua na UAZAPI).
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.whatsapp_cloud',
  false,
  jsonb_build_object(
    'description', 'Número oficial do WhatsApp (Cloud API da Meta): webhook, templates e custo.',
    'release', 'eva_whatsapp_oficial_20261026'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Provedor meta_cloud no dispositivo ────────────────────────────────────────────────
alter table public.devices drop constraint if exists devices_provider_check;
alter table public.devices
  add constraint devices_provider_check check (provider in ('evolution', 'uazapi', 'meta_cloud'));

create or replace function pg_temp.eva_whatsapp_oficial_patch(
  p_function regprocedure, p_pattern text, p_replacement text, p_expected integer)
returns void
language plpgsql
as $$
declare
  v_definition text := pg_get_functiondef(p_function);
  v_count integer := regexp_count(v_definition, p_pattern);
begin
  if v_count <> p_expected then
    raise exception 'eva_whatsapp_oficial: % expected % match(es) of %, found %',
      p_function, p_expected, p_pattern, v_count;
  end if;
  execute regexp_replace(v_definition, p_pattern, p_replacement, 'g');
end;
$$;

select pg_temp.eva_whatsapp_oficial_patch(
  'private.normalize_device_identity()'::regprocedure,
  'not in \(''evolution'', ''uazapi''\)',
  'not in (''evolution'', ''uazapi'', ''meta_cloud'')',
  1);

-- O roteador de chips nunca oferece o número oficial para outra conversa. Ele só continua
-- quando já é o chip preferido (a conversa chegou por ele).
select pg_temp.eva_whatsapp_oficial_patch(
  'private.eva_chip_router_candidates(uuid,text,uuid,uuid,text)'::regprocedure,
  '(where \(p_exclude is null or d\.id <> p_exclude\))',
  E'\\1\n     and (d.provider <> ''meta_cloud'' or d.id is not distinct from p_preferred)',
  1);

drop function pg_temp.eva_whatsapp_oficial_patch(regprocedure, text, text, integer);

-- ── 3. Tabelas (schema private, só service_role) ─────────────────────────────────────────
create table if not exists private.eva_whatsapp_official_numbers (
  device_id uuid primary key references public.devices(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  phone_number_id text not null unique check (phone_number_id ~ '^[0-9]{5,32}$'),
  waba_id text not null check (waba_id ~ '^[0-9]{5,32}$'),
  display_phone_number text,
  purposes text[] not null default array['atendimento']::text[]
    check (cardinality(purposes) between 1 and 3
      and purposes <@ array['atendimento', 'otp', 'cobranca']::text[]),
  quality_rating text,
  messaging_limit_tier text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
create index if not exists eva_whatsapp_official_numbers_empresa
  on private.eva_whatsapp_official_numbers (empresa_id);
create index if not exists eva_whatsapp_official_numbers_waba
  on private.eva_whatsapp_official_numbers (waba_id);

create table if not exists private.eva_whatsapp_official_contacts (
  device_id uuid not null references public.devices(id) on delete cascade,
  contact_number text not null check (contact_number ~ '^[0-9]{10,15}$'),
  last_inbound_at timestamptz not null,
  primary key (device_id, contact_number)
);

create table if not exists private.eva_whatsapp_official_templates (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  waba_id text not null,
  meta_template_id text,
  name text not null check (name ~ '^[a-z0-9_]+$' and length(name) <= 512),
  language text not null check (char_length(language) between 2 and 15),
  category text not null check (category in ('MARKETING', 'UTILITY', 'AUTHENTICATION')),
  status text not null check (status in (
    'APPROVED', 'PENDING', 'REJECTED', 'PAUSED', 'DISABLED', 'IN_APPEAL', 'PENDING_DELETION',
    'DELETED', 'LIMIT_EXCEEDED', 'ARCHIVED', 'FLAGGED', 'REINSTATED')),
  rejected_reason text,
  body_preview text check (body_preview is null or char_length(body_preview) <= 1024),
  variables_count integer not null default 0 check (variables_count between 0 and 100),
  synced_at timestamptz not null default now(),
  unique (waba_id, name, language)
);
create index if not exists eva_whatsapp_official_templates_empresa
  on private.eva_whatsapp_official_templates (empresa_id);

-- Preço estimado por mensagem cobrada (modelo por mensagem da Meta, mercado Brasil). É só
-- estimativa para o painel: a fatura da Meta é a fonte da verdade. Atualizar por migration.
create table if not exists private.eva_whatsapp_official_prices (
  category text primary key check (category in ('marketing', 'utility', 'authentication', 'service')),
  currency text not null default 'USD' check (currency ~ '^[A-Z]{3}$'),
  unit_price numeric(12, 6) not null check (unit_price >= 0),
  source text not null,
  effective_from date not null
);
insert into private.eva_whatsapp_official_prices (category, currency, unit_price, source, effective_from)
values
  ('marketing', 'USD', 0.0625, 'Tabela Meta, mercado Brasil (estimativa)', date '2025-07-01'),
  ('utility', 'USD', 0.0068, 'Tabela Meta, mercado Brasil (estimativa)', date '2025-07-01'),
  ('authentication', 'USD', 0.0068, 'Tabela Meta, mercado Brasil (estimativa)', date '2025-07-01'),
  ('service', 'USD', 0, 'Atendimento dentro da janela de 24 horas é gratuito', date '2025-07-01')
on conflict (category) do nothing;

create table if not exists private.eva_whatsapp_official_message_costs (
  provider_message_id text primary key check (char_length(provider_message_id) between 1 and 256),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  device_id uuid references public.devices(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  meta_conversation_id text,
  category text not null,
  billable boolean not null,
  pricing_model text,
  currency text not null,
  estimated_cost numeric(12, 6) not null check (estimated_cost >= 0),
  recorded_at timestamptz not null default now()
);
create index if not exists eva_whatsapp_official_message_costs_empresa_time
  on private.eva_whatsapp_official_message_costs (empresa_id, recorded_at desc);
create index if not exists eva_whatsapp_official_message_costs_conversation
  on private.eva_whatsapp_official_message_costs (conversation_id)
  where conversation_id is not null;
create index if not exists eva_whatsapp_official_message_costs_device
  on private.eva_whatsapp_official_message_costs (device_id)
  where device_id is not null;

do $$
declare
  v_table text;
begin
  foreach v_table in array array[
    'eva_whatsapp_official_numbers', 'eva_whatsapp_official_contacts',
    'eva_whatsapp_official_templates', 'eva_whatsapp_official_prices',
    'eva_whatsapp_official_message_costs']
  loop
    execute format('alter table private.%I enable row level security', v_table);
    execute format('drop policy if exists %I on private.%I', v_table || '_service', v_table);
    execute format(
      'create policy %I on private.%I for all to service_role using (true) with check (true)',
      v_table || '_service', v_table);
    execute format('revoke all on table private.%I from public, anon, authenticated', v_table);
    execute format('grant all on table private.%I to service_role', v_table);
  end loop;
end;
$$;

-- ── 4. Webhook e sincronização (só service_role) ─────────────────────────────────────────
-- Número oficial pelo Phone Number ID do webhook: dispositivo, empresa e flag.
-- Tabelas privadas: sem acesso direto pela API; só as funções DEFINER (donas das tabelas) leem e gravam.
alter table private.eva_whatsapp_official_numbers enable row level security;
alter table private.eva_whatsapp_official_contacts enable row level security;
alter table private.eva_whatsapp_official_templates enable row level security;
alter table private.eva_whatsapp_official_prices enable row level security;
alter table private.eva_whatsapp_official_message_costs enable row level security;

-- SECURITY DEFINER (justificativa): lê o número oficial em private pelo Phone Number ID; EXECUTE só para service_role (webhook).
create or replace function public.eva_whatsapp_official_resolve(p_phone_number_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'deviceId', n.device_id,
    'empresaId', n.empresa_id,
    'wabaId', n.waba_id,
    'instanceName', d.instance_name,
    'enabled', private.eva_chips_flag(n.empresa_id, 'eva.whatsapp_cloud'))
    from private.eva_whatsapp_official_numbers n
    join public.devices d on d.id = n.device_id and d.provider = 'meta_cloud'
    join public.device_empresa_assignments a
      on a.device_id = n.device_id and a.empresa_id = n.empresa_id and a.released_at is null
   where n.phone_number_id = p_phone_number_id;
$$;
revoke all on function public.eva_whatsapp_official_resolve(text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_official_resolve(text) to service_role;

-- Última mensagem do cliente no número oficial (abre a janela de 24 horas).
-- SECURITY DEFINER (justificativa): grava a janela de 24 h do contato em private; EXECUTE só para service_role (webhook).
create or replace function public.eva_whatsapp_official_record_inbound(
  p_device_id uuid, p_contact_number text, p_received_at timestamptz)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into private.eva_whatsapp_official_contacts as c (device_id, contact_number, last_inbound_at)
  select p_device_id, p_contact_number, least(coalesce(p_received_at, now()), now())
   where exists (select 1 from private.eva_whatsapp_official_numbers n where n.device_id = p_device_id)
  on conflict (device_id, contact_number) do update
    set last_inbound_at = greatest(c.last_inbound_at, excluded.last_inbound_at);
$$;
revoke all on function public.eva_whatsapp_official_record_inbound(uuid, text, timestamptz)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_official_record_inbound(uuid, text, timestamptz)
  to service_role;

-- Custo estimado da mensagem cobrada. Uma linha por mensagem (o primeiro status com pricing).
-- SECURITY DEFINER (justificativa): grava o custo da mensagem em private; EXECUTE só para service_role.
create or replace function public.eva_whatsapp_official_record_cost(
  p_device_id uuid,
  p_provider_message_id text,
  p_category text,
  p_billable boolean,
  p_pricing_model text,
  p_meta_conversation_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_number private.eva_whatsapp_official_numbers;
  v_category text := lower(coalesce(nullif(btrim(p_category), ''), 'service'));
  v_price private.eva_whatsapp_official_prices;
  v_conversation uuid;
  v_inserted integer;
begin
  select * into v_number from private.eva_whatsapp_official_numbers n where n.device_id = p_device_id;
  if v_number.device_id is null then
    return jsonb_build_object('recorded', false, 'reason', 'not_official_number');
  end if;
  -- Categorias antigas da Meta (authentication_international, referral_conversion) caem na
  -- mais próxima; desconhecida conta como serviço (custo zero) para não inventar valor.
  if v_category like 'authentication%' then v_category := 'authentication';
  elsif v_category not in ('marketing', 'utility', 'service') then v_category := 'service';
  end if;
  select * into v_price from private.eva_whatsapp_official_prices p where p.category = v_category;

  select m.conversation_id into v_conversation
    from public.messages m
   where m.evolution_message_id = p_provider_message_id
   limit 1;

  insert into private.eva_whatsapp_official_message_costs (
    provider_message_id, empresa_id, device_id, conversation_id, meta_conversation_id, category,
    billable, pricing_model, currency, estimated_cost)
  values (
    p_provider_message_id, v_number.empresa_id, p_device_id, v_conversation,
    nullif(btrim(coalesce(p_meta_conversation_id, '')), ''), v_category,
    coalesce(p_billable, false), nullif(btrim(coalesce(p_pricing_model, '')), ''),
    coalesce(v_price.currency, 'USD'),
    case when coalesce(p_billable, false) then coalesce(v_price.unit_price, 0) else 0 end)
  on conflict (provider_message_id) do nothing;
  get diagnostics v_inserted = row_count;
  return jsonb_build_object('recorded', v_inserted > 0, 'category', v_category);
end;
$$;
revoke all on function public.eva_whatsapp_official_record_cost(uuid, text, text, boolean, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_official_record_cost(uuid, text, text, boolean, text, text)
  to service_role;

-- Status de aprovação vindo do webhook (message_template_status_update).
-- SECURITY DEFINER (justificativa): atualiza o status do template em private; EXECUTE só para service_role.
create or replace function public.eva_whatsapp_official_template_status(
  p_waba_id text, p_name text, p_language text, p_status text, p_reason text,
  p_meta_template_id text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  update private.eva_whatsapp_official_templates t
     set status = upper(p_status),
         rejected_reason = case when upper(p_status) = 'REJECTED' then left(p_reason, 500) else null end,
         meta_template_id = coalesce(t.meta_template_id, nullif(p_meta_template_id, '')),
         synced_at = now()
   where t.waba_id = p_waba_id and t.name = p_name
     and (p_language is null or t.language = p_language)
     and private.eva_chips_flag(t.empresa_id, 'eva.whatsapp_cloud');
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function public.eva_whatsapp_official_template_status(text, text, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_official_template_status(text, text, text, text, text, text)
  to service_role;

-- Lista completa lida da Meta. Template que sumiu da conta fica marcado como DELETED.
-- SECURITY DEFINER (justificativa): grava os templates em private; EXECUTE só para service_role.
create or replace function public.eva_whatsapp_official_templates_upsert(
  p_empresa_id uuid, p_waba_id text, p_templates jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not exists (
    select 1 from private.eva_whatsapp_official_numbers n
     where n.empresa_id = p_empresa_id and n.waba_id = p_waba_id) then
    raise exception 'official_waba_not_registered' using errcode = '22023';
  end if;
  if jsonb_typeof(p_templates) <> 'array' or jsonb_array_length(p_templates) > 2000 then
    raise exception 'official_templates_invalid' using errcode = '22023';
  end if;

  insert into private.eva_whatsapp_official_templates as t (
    empresa_id, waba_id, meta_template_id, name, language, category, status, rejected_reason,
    body_preview, variables_count, synced_at)
  select p_empresa_id, p_waba_id, nullif(item ->> 'metaTemplateId', ''), item ->> 'name',
         item ->> 'language', upper(item ->> 'category'), upper(item ->> 'status'),
         left(nullif(item ->> 'rejectedReason', ''), 500), left(item ->> 'bodyPreview', 1024),
         least(greatest(coalesce((item ->> 'variablesCount')::integer, 0), 0), 100), now()
    from jsonb_array_elements(p_templates) item
  on conflict (waba_id, name, language) do update set
    meta_template_id = excluded.meta_template_id,
    category = excluded.category,
    status = excluded.status,
    rejected_reason = excluded.rejected_reason,
    body_preview = excluded.body_preview,
    variables_count = excluded.variables_count,
    synced_at = now();
  get diagnostics v_count = row_count;

  update private.eva_whatsapp_official_templates t
     set status = 'DELETED', synced_at = now()
   where t.waba_id = p_waba_id and t.empresa_id = p_empresa_id and t.status <> 'DELETED'
     and not exists (
       select 1 from jsonb_array_elements(p_templates) item
        where item ->> 'name' = t.name and item ->> 'language' = t.language);
  return v_count;
end;
$$;
revoke all on function public.eva_whatsapp_official_templates_upsert(uuid, text, jsonb)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_official_templates_upsert(uuid, text, jsonb)
  to service_role;

-- ── 5. Tela da Diretoria ─────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê números, templates e custos em private; confere a permissão da empresa por dentro.
create or replace function public.eva_whatsapp_official_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_since timestamptz := now() - interval '30 days';
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Official WhatsApp access denied' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.whatsapp_cloud'),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user),
    'numbers', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'deviceId', n.device_id,
        'name', d.name,
        'phoneNumberId', n.phone_number_id,
        'wabaId', n.waba_id,
        'displayPhoneNumber', n.display_phone_number,
        'purposes', to_jsonb(n.purposes),
        'qualityRating', n.quality_rating,
        'messagingLimitTier', n.messaging_limit_tier,
        'status', d.status)
        order by n.created_at, n.device_id), '[]'::jsonb)
        from private.eva_whatsapp_official_numbers n
        join public.devices d on d.id = n.device_id
       where n.empresa_id = p_empresa_id),
    'templates', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'name', t.name,
        'language', t.language,
        'category', t.category,
        'status', t.status,
        'rejectedReason', t.rejected_reason,
        'bodyPreview', t.body_preview,
        'variablesCount', t.variables_count,
        'syncedAt', t.synced_at)
        order by (t.status = 'APPROVED') desc, t.name, t.language), '[]'::jsonb)
        from private.eva_whatsapp_official_templates t
       where t.empresa_id = p_empresa_id and t.status <> 'DELETED'),
    'costs', (
      select jsonb_build_object(
        'since', v_since,
        'currency', coalesce(max(c.currency), 'USD'),
        'estimatedTotal', coalesce(sum(c.estimated_cost), 0),
        'billableMessages', count(*) filter (where c.billable),
        'conversations', count(distinct coalesce(c.conversation_id::text, c.meta_conversation_id, c.provider_message_id)),
        'byCategory', jsonb_build_object(
          'marketing', coalesce(sum(c.estimated_cost) filter (where c.category = 'marketing'), 0),
          'utility', coalesce(sum(c.estimated_cost) filter (where c.category = 'utility'), 0),
          'authentication', coalesce(sum(c.estimated_cost) filter (where c.category = 'authentication'), 0),
          'service', coalesce(sum(c.estimated_cost) filter (where c.category = 'service'), 0)))
        from private.eva_whatsapp_official_message_costs c
       where c.empresa_id = p_empresa_id and c.recorded_at >= v_since),
    'prices', (
      select coalesce(jsonb_object_agg(p.category, jsonb_build_object(
        'currency', p.currency, 'unitPrice', p.unit_price, 'source', p.source)), '{}'::jsonb)
        from private.eva_whatsapp_official_prices p)
  );
end;
$$;
revoke all on function public.eva_whatsapp_official_overview(uuid) from public, anon;
grant execute on function public.eva_whatsapp_official_overview(uuid) to authenticated;

-- Custo estimado por conversa oficial (painel de custos).
-- SECURITY DEFINER (justificativa): lê os custos em private; confere a permissão da empresa por dentro.
create or replace function public.eva_whatsapp_official_costs(
  p_empresa_id uuid, p_from timestamptz default null, p_to timestamptz default null)
returns table (
  conversation_id uuid,
  meta_conversation_id text,
  first_message_at timestamptz,
  last_message_at timestamptz,
  billable_messages bigint,
  categories text[],
  currency text,
  estimated_cost numeric)
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Official WhatsApp access denied' using errcode = '42501';
  end if;
  return query
  select c.conversation_id,
         min(c.meta_conversation_id),
         min(c.recorded_at),
         max(c.recorded_at),
         count(*) filter (where c.billable),
         array_agg(distinct c.category order by c.category),
         max(c.currency),
         sum(c.estimated_cost)
    from private.eva_whatsapp_official_message_costs c
   where c.empresa_id = p_empresa_id
     and c.recorded_at >= coalesce(p_from, now() - interval '30 days')
     and c.recorded_at < coalesce(p_to, now() + interval '1 second')
   group by c.conversation_id, coalesce(c.conversation_id::text, c.meta_conversation_id, c.provider_message_id)
   order by max(c.recorded_at) desc
   limit 1000;
end;
$$;
revoke all on function public.eva_whatsapp_official_costs(uuid, timestamptz, timestamptz) from public, anon;
grant execute on function public.eva_whatsapp_official_costs(uuid, timestamptz, timestamptz) to authenticated;

-- Janela de 24 horas do cliente no número oficial.
-- SECURITY DEFINER (justificativa): lê a janela de 24 h em private; confere a permissão por dentro.
create or replace function public.eva_whatsapp_official_window(p_device_id uuid, p_contact_number text)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_last timestamptz;
begin
  if coalesce(auth.role(), '') <> 'service_role'
     and not private.user_can_access_device((select auth.uid()), p_device_id) then
    raise exception 'Official WhatsApp access denied' using errcode = '42501';
  end if;
  select c.last_inbound_at into v_last
    from private.eva_whatsapp_official_contacts c
   where c.device_id = p_device_id and c.contact_number = p_contact_number;
  return jsonb_build_object(
    'open', v_last is not null and v_last > now() - interval '24 hours',
    'lastInboundAt', v_last,
    'closesAt', v_last + interval '24 hours',
    'templateRequired', v_last is null or v_last <= now() - interval '24 hours');
end;
$$;
revoke all on function public.eva_whatsapp_official_window(uuid, text) from public, anon;
grant execute on function public.eva_whatsapp_official_window(uuid, text) to authenticated, service_role;

-- Cadastro do número oficial como dispositivo (dono C-Level). Não fala com a Meta.
-- SECURITY DEFINER (justificativa): grava o número oficial em private; só o dono na Diretoria, conferido por dentro.
create or replace function public.eva_whatsapp_official_register(
  p_empresa_id uuid,
  p_name text,
  p_phone_number_id text,
  p_waba_id text,
  p_display_phone_number text,
  p_purposes text[],
  p_product_key text,
  p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_device uuid;
  v_phone_id text := btrim(coalesce(p_phone_number_id, ''));
  v_purposes text[] := coalesce(p_purposes, array['atendimento']::text[]);
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'official_reason_required' using errcode = '22023';
  end if;
  if nullif(btrim(coalesce(p_name, '')), '') is null or length(btrim(p_name)) > 120 then
    raise exception 'official_name_invalid' using errcode = '22023';
  end if;
  if v_phone_id !~ '^[0-9]{5,32}$' or btrim(coalesce(p_waba_id, '')) !~ '^[0-9]{5,32}$' then
    raise exception 'official_meta_ids_invalid' using errcode = '22023';
  end if;
  if cardinality(v_purposes) not between 1 and 3
     or not v_purposes <@ array['atendimento', 'otp', 'cobranca']::text[] then
    raise exception 'official_purposes_invalid' using errcode = '22023';
  end if;
  if exists (select 1 from private.eva_whatsapp_official_numbers n where n.phone_number_id = v_phone_id) then
    raise exception 'official_number_already_registered' using errcode = '23505';
  end if;

  insert into public.devices (user_id, name, provider, instance_name, phone_number)
  values (v_user, btrim(p_name), 'meta_cloud', v_phone_id,
          nullif(regexp_replace(coalesce(p_display_phone_number, ''), '\D', '', 'g'), ''))
  returning id into v_device;

  -- Produto do número (a constraint da tabela valida). Sem produto, o roteamento por produto
  -- fica fechado até a Diretoria classificar (eva_set_device_product), como qualquer chip.
  insert into public.device_empresa_assignments (device_id, empresa_id, assigned_by, product_key)
  values (v_device, p_empresa_id, v_user, nullif(upper(btrim(coalesce(p_product_key, ''))), ''));

  -- Sem token no banco: o envio lê o segredo WHATSAPP_CLOUD_ACCESS_TOKEN.
  insert into private.device_credentials (device_id, api_url)
  values (v_device, 'https://graph.facebook.com')
  on conflict (device_id) do nothing;

  insert into private.eva_whatsapp_official_numbers (
    device_id, empresa_id, phone_number_id, waba_id, display_phone_number, purposes,
    created_by, updated_by)
  values (v_device, p_empresa_id, v_phone_id, btrim(p_waba_id),
          nullif(btrim(coalesce(p_display_phone_number, '')), ''), v_purposes, v_user, v_user);

  insert into public.channel_audit_logs (empresa_id, actor_user_id, action, subject_type, subject_id, metadata)
  values (p_empresa_id, v_user, 'whatsapp_official_registered', 'device', v_device,
          jsonb_build_object('purposes', to_jsonb(v_purposes), 'reason', btrim(p_reason)));

  return public.eva_whatsapp_official_overview(p_empresa_id);
end;
$$;
revoke all on function public.eva_whatsapp_official_register(uuid, text, text, text, text, text[], text, text)
  from public, anon;
grant execute on function public.eva_whatsapp_official_register(uuid, text, text, text, text, text[], text, text)
  to authenticated;

-- Para que serve o número oficial (dono C-Level).
-- SECURITY DEFINER (justificativa): altera os usos do número em private; só o dono na Diretoria, conferido por dentro.
create or replace function public.eva_whatsapp_official_set_purposes(
  p_device_id uuid, p_purposes text[], p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_number private.eva_whatsapp_official_numbers;
begin
  select * into v_number from private.eva_whatsapp_official_numbers n where n.device_id = p_device_id;
  if v_number.device_id is null then
    raise exception 'official_number_not_found' using errcode = 'P0002';
  end if;
  v_user := private.eva_chip_pipeline_require_owner(v_number.empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'official_reason_required' using errcode = '22023';
  end if;
  if p_purposes is null or cardinality(p_purposes) not between 1 and 3
     or not p_purposes <@ array['atendimento', 'otp', 'cobranca']::text[] then
    raise exception 'official_purposes_invalid' using errcode = '22023';
  end if;

  update private.eva_whatsapp_official_numbers
     set purposes = p_purposes, updated_by = v_user, updated_at = now()
   where device_id = p_device_id;

  insert into public.channel_audit_logs (empresa_id, actor_user_id, action, subject_type, subject_id, metadata)
  values (v_number.empresa_id, v_user, 'whatsapp_official_purposes', 'device', p_device_id,
          jsonb_build_object('previous', to_jsonb(v_number.purposes), 'purposes', to_jsonb(p_purposes),
                             'reason', btrim(p_reason)));

  return public.eva_whatsapp_official_overview(v_number.empresa_id);
end;
$$;
revoke all on function public.eva_whatsapp_official_set_purposes(uuid, text[], text) from public, anon;
grant execute on function public.eva_whatsapp_official_set_purposes(uuid, text[], text) to authenticated;

-- Contas (WABA) que o dono pode sincronizar agora: dono C-Level e flag ligada.
-- SECURITY DEFINER (justificativa): lista os números a sincronizar em private; confere a permissão por dentro.
create or replace function public.eva_whatsapp_official_sync_targets(p_empresa_id uuid)
returns text[]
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
  return array(
    select distinct n.waba_id from private.eva_whatsapp_official_numbers n
     where n.empresa_id = p_empresa_id order by n.waba_id);
end;
$$;
revoke all on function public.eva_whatsapp_official_sync_targets(uuid) from public, anon;
grant execute on function public.eva_whatsapp_official_sync_targets(uuid) to authenticated;

commit;
