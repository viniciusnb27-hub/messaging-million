-- MobiPedidos: apps de pedido no padrão Open Delivery como canais externos (OD-F1).
--
-- Papel Open Delivery: o MobiPedidos é o Software Service e consome a Order API do app.
-- Um adaptador genérico (supabase/functions/pedidos-channels/adapters/opendelivery.ts);
-- cada parceiro é uma linha de configuração, nunca código copiado.
--   * orders.channel e channel_connections.channel_code aceitam os códigos dos parceiros.
--   * pedidos_private.channel_od_partners: base URL, URL do token, modo de auth, modo de
--     eventos e peculiaridades (quirks). URL de produção só quando a doc pública mostra;
--     o resto fica nulo e o parceiro não roda.
--   * Credencial no cofre (Vault) por loja e canal, pelas funções channel_secret_* de
--     20261110120000. Credencial do app inteiro (modo app_token) usa a loja nula
--     00000000-0000-0000-0000-000000000000 como escopo.
--   * mobipedidos_channel_connect passa a aceitar os parceiros cadastrados.
--
-- Flags: od_channels_enabled nasce false e toda linha de parceiro nasce enabled = false.
-- Continua valendo channels_ingest_enabled e EVA_PEDIDOS_CHANNELS_ENABLED da edge.
-- dono: Ederson (dono do MobiPedidos) liga e desliga od_channels_enabled e cada parceiro.
--
-- Não aplicar em produção sem o dono pedir.
--
-- Rollback (nenhum pedido de parceiro OD gravado):
--   drop function pedidos.mobipedidos_od_partner_list(), pedidos.mobipedidos_od_credentials(text, text),
--     pedidos.mobipedidos_od_put_credentials(uuid, text, jsonb);
--   drop table pedidos_private.channel_od_partners;
--   recriar orders_channel_check e channel_connections_code_check com ('ifood', '99food')
--   e mobipedidos_channel_connect de 20261110220000.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): a tabela de parceiros e o cofre são privados; o acesso é só por estas funções, com EXECUTE restrito ao service_role (e o connect ao lojista com papel na loja).
begin;

-- ---------------------------------------------------------------------------
-- 1. Códigos de canal. 99food já existia; os demais são parceiros Open Delivery.
-- ---------------------------------------------------------------------------
alter table pedidos.orders drop constraint orders_channel_check;
alter table pedidos.orders add constraint orders_channel_check
  check (channel in (
    'own_site', 'pdv', 'ifood', '99food', 'whatsapp', 'keeta', 'aiqfome', 'deliverydireto',
    'foodtosave', 'accon', 'goomer', 'deliveryvip', 'meucardapio', 'meupedido'
  ));

alter table pedidos.channel_connections drop constraint channel_connections_code_check;
alter table pedidos.channel_connections add constraint channel_connections_code_check
  check (channel_code in (
    'ifood', '99food', 'keeta', 'aiqfome', 'deliverydireto', 'foodtosave',
    'accon', 'goomer', 'deliveryvip', 'meucardapio', 'meupedido'
  ));

-- ---------------------------------------------------------------------------
-- 2. Configuração por parceiro. Sem segredo: segredo só no cofre.
-- ---------------------------------------------------------------------------
create table pedidos_private.channel_od_partners (
  channel_code text primary key check (channel_code ~ '^[a-z0-9]{2,20}$'),
  display_name text not null check (length(display_name) between 2 and 80),
  docs_url text check (docs_url is null or docs_url ~ '^https://'),
  -- Prefixo antes de /v1 (ex.: https://host/open-delivery-api). Nulo = não documentado.
  base_url text check (base_url is null or base_url ~ '^https://[^\s]+[^/]$'),
  -- URL completa do token. A spec permite base de auth diferente da base das rotas.
  auth_url text check (auth_url is null or auth_url ~ '^https://[^\s]+$'),
  -- client_credentials: um clientId/secret por loja (spec 1.7.1).
  -- app_token: uma credencial do app cobre todas as lojas autorizadas (x-polling-merchants).
  -- shop_token: token fixo por loja entregue pelo app, sem rota de token.
  auth_mode text not null default 'client_credentials'
    check (auth_mode in ('client_credentials', 'app_token', 'shop_token')),
  events_mode text not null default 'polling' check (events_mode in ('polling', 'webhook', 'both')),
  -- AppId do Ordering Application (X-App-Id do webhook). Nulo = não confere o cabeçalho.
  app_id text check (app_id is null or length(app_id) between 1 and 100),
  quirks jsonb not null default '{}'::jsonb check (jsonb_typeof(quirks) = 'object'),
  enabled boolean not null default false,
  updated_at timestamptz not null default now(),
  constraint channel_od_partners_no_secret_check check (not (quirks ?| array[
    'access_token', 'refresh_token', 'client_secret', 'client_id', 'secret', 'token', 'password', 'api_key'
  ])),
  constraint channel_od_partners_ready_check check (
    not enabled or (base_url is not null and (auth_mode = 'shop_token' or auth_url is not null))
  )
);
alter table pedidos_private.channel_od_partners enable row level security;
alter table pedidos_private.channel_od_partners force row level security;
revoke all on pedidos_private.channel_od_partners from public, anon, authenticated, service_role;
create policy channel_od_partners_service_role_only on pedidos_private.channel_od_partners
  for all to service_role using (true) with check (true);

-- Lidas em 2026-11-08. Só o que a doc pública mostra; o resto fica nulo.
insert into pedidos_private.channel_od_partners
  (channel_code, display_name, docs_url, base_url, auth_url, auth_mode, events_mode, quirks)
values
  ('99food', '99Food', 'https://developer-food.99app.com/pt-BR/home', null, null,
   'client_credentials', 'polling',
   '{"docs_unread": "portal SPA; base, token e eventos não confirmados"}'::jsonb),
  ('keeta', 'Keeta', 'https://api-docs.mykeeta.com/apis/opendelivery/section/general-info',
   'https://open.mykeeta.com/api/open/opendelivery',
   'https://open.mykeeta.com/api/open/opendelivery/oauth/token',
   'app_token', 'polling',
   '{"token_body": "json", "token_grant_type": "app_level_token", "polling_merchants_header": true,
     "send_preparing": false, "repeat_status_conflict_ok": true, "event_metadata_json_string": true,
     "request_signature": "keeta_url_query_body_hmac_base64", "merchant_onboarding_required": true,
     "customer_data_encrypted": "usar POST /v1/batchDecrypt; não implementado",
     "cancellation_by_app": "acceptRefund/rejectRefund no lugar de accept/denyCancellation"}'::jsonb),
  ('aiqfome', 'Aiqfome', 'https://developer.aiqfome.com/', null, null,
   'client_credentials', 'polling',
   '{"docs_unread": "portal SPA; base, token e eventos não confirmados"}'::jsonb),
  ('deliverydireto', 'Delivery Direto', 'https://developers.deliverydireto.com.br/open-delivery-api/docs',
   'https://deliverydireto.com.br/open-delivery-api',
   'https://deliverydireto.com.br/open-delivery-api/v1/oauth/token',
   'client_credentials', 'polling',
   '{"token_body": "json", "send_preparing": false, "repeat_status_conflict_ok": true,
     "rate_limit_per_minute": 30, "webhook": "não documentado na Order API",
     "merchant_header_unconfirmed": "X-DeliveryDireto-ID (só nas APIs Admin/Store)",
     "sandbox_url": "não documentada"}'::jsonb),
  ('foodtosave', 'Food To Save', null, null, null, 'client_credentials', 'polling',
   '{"docs_unread": "sem doc pública lida"}'::jsonb),
  ('accon', 'Accon', null, null, null, 'client_credentials', 'polling',
   '{"docs_unread": "sem doc pública lida"}'::jsonb),
  ('goomer', 'Goomer', null, null, null, 'client_credentials', 'polling',
   '{"docs_unread": "sem doc pública lida"}'::jsonb),
  ('deliveryvip', 'DeliveryVip', null, null, null, 'client_credentials', 'polling',
   '{"docs_unread": "sem doc pública lida"}'::jsonb),
  ('meucardapio', 'Meu Cardápio', null, null, null, 'client_credentials', 'polling',
   '{"docs_unread": "sem doc pública lida"}'::jsonb),
  ('meupedido', 'MeuPedido', null, null, null, 'client_credentials', 'polling',
   '{"docs_unread": "sem doc pública lida"}'::jsonb)
on conflict (channel_code) do nothing;

insert into pedidos_private.runtime_flags (key, enabled) values ('od_channels_enabled', false)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 3. Funções de serviço (edge pedidos-channels).
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_od_require_enabled()
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();
  if not coalesce(
    (select f.enabled from pedidos_private.runtime_flags f where f.key = 'od_channels_enabled'), false
  ) then
    raise exception 'MP-CHANNEL-503-DISABLED' using errcode = 'P0001';
  end if;
end;
$$;
revoke all on function pedidos_private.mobipedidos_od_require_enabled() from public, anon, authenticated, service_role;

-- Parceiros ligados e prontos. Com a flag desligada devolve lista vazia (a edge segue com os demais canais).
create or replace function pedidos.mobipedidos_od_partner_list()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-CHANNEL-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if not coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'od_channels_enabled'), false)
    or not coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'channels_ingest_enabled'), false) then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'channel_code', p.channel_code,
      'base_url', p.base_url,
      'auth_url', p.auth_url,
      'auth_mode', p.auth_mode,
      'events_mode', p.events_mode,
      'app_id', p.app_id,
      'quirks', p.quirks
    ) order by p.channel_code)
    from pedidos_private.channel_od_partners p
    where p.enabled
  ), '[]'::jsonb);
end;
$$;
revoke all on function pedidos.mobipedidos_od_partner_list() from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_partner_list() to service_role;

-- Credenciais de uma loja num parceiro, lidas do cofre. Só conexão em operação.
create or replace function pedidos.mobipedidos_od_credentials(
  p_channel_code text,
  p_external_merchant_id text
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_partner pedidos_private.channel_od_partners%rowtype;
  v_conn pedidos.channel_connections%rowtype;
  v_app constant uuid := '00000000-0000-0000-0000-000000000000';
  v_scope uuid;
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-CHANNEL-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  perform pedidos_private.mobipedidos_od_require_enabled();
  select p.* into v_partner from pedidos_private.channel_od_partners p
  where p.channel_code = p_channel_code and p.enabled;
  if not found then
    raise exception 'MP-CHANNEL-404-PARTNER' using errcode = 'P0001';
  end if;
  select c.* into v_conn from pedidos.channel_connections c
  where c.channel_code = p_channel_code
    and c.external_merchant_id = btrim(p_external_merchant_id)
    and c.status in ('sandbox', 'active');
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  v_scope := case when v_partner.auth_mode = 'app_token' then v_app else v_conn.restaurant_id end;
  return jsonb_build_object(
    'connection_id', v_conn.id,
    'restaurant_id', v_conn.restaurant_id,
    'client_id', pedidos_private.channel_secret_get(v_scope, p_channel_code, 'client_id'),
    'client_secret', pedidos_private.channel_secret_get(v_scope, p_channel_code, 'client_secret'),
    'access_token', pedidos_private.channel_secret_get(v_conn.restaurant_id, p_channel_code, 'access_token'),
    'webhook_secret', coalesce(
      pedidos_private.channel_secret_get(v_conn.restaurant_id, p_channel_code, 'webhook_secret'),
      pedidos_private.channel_secret_get(v_app, p_channel_code, 'webhook_secret'))
  );
end;
$$;
revoke all on function pedidos.mobipedidos_od_credentials(text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_credentials(text, text) to service_role;

-- Grava credenciais no cofre. p_restaurant_id nulo = credencial do app (modo app_token).
-- Não depende de flag: o cadastro vem antes de ligar. Nunca devolve o valor.
create or replace function pedidos.mobipedidos_od_put_credentials(
  p_restaurant_id uuid,
  p_channel_code text,
  p_values jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_scope uuid := coalesce(p_restaurant_id, '00000000-0000-0000-0000-000000000000'::uuid);
  v_key text;
  v_value text;
  v_keys text[] := '{}';
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-CHANNEL-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if not exists (select 1 from pedidos_private.channel_od_partners p where p.channel_code = p_channel_code)
    or jsonb_typeof(p_values) is distinct from 'object'
    or (p_restaurant_id is not null and not exists (
      select 1 from pedidos.restaurants r where r.id = p_restaurant_id)) then
    raise exception 'MP-CHANNEL-400-CREDENTIALS' using errcode = 'P0001';
  end if;
  for v_key, v_value in select e.key, e.value from jsonb_each_text(p_values) e loop
    if v_key not in ('client_id', 'client_secret', 'access_token', 'webhook_secret')
      or nullif(btrim(v_value), '') is null then
      raise exception 'MP-CHANNEL-400-CREDENTIALS' using errcode = 'P0001';
    end if;
    perform pedidos_private.channel_secret_put(v_scope, p_channel_code, v_key, btrim(v_value));
    v_keys := v_keys || v_key;
  end loop;
  return jsonb_build_object('channel_code', p_channel_code, 'app_scope', p_restaurant_id is null, 'keys', to_jsonb(v_keys));
end;
$$;
revoke all on function pedidos.mobipedidos_od_put_credentials(uuid, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_put_credentials(uuid, text, jsonb) to service_role;

-- ---------------------------------------------------------------------------
-- 4. Conexão do lojista: igual a 20261110220000, aceitando os parceiros cadastrados.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_channel_connect(
  p_restaurant_id uuid,
  p_channel_code text,
  p_external_merchant_id text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant_id uuid;
  v_current pedidos.channel_connections%rowtype;
  v_merchant text := btrim(p_external_merchant_id);
  v_id uuid;
  v_status text;
begin
  perform pedidos_private.mobipedidos_channel_member(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);
  if not coalesce(
    (select f.enabled from pedidos_private.runtime_flags f where f.key = 'channels_connect_enabled'), false
  ) then
    raise exception 'MP-CHANNEL-503-DISABLED' using errcode = 'P0001';
  end if;
  if (p_channel_code not in ('ifood', '99food')
      and not exists (select 1 from pedidos_private.channel_od_partners p where p.channel_code = p_channel_code))
    or nullif(v_merchant, '') is null or length(p_external_merchant_id) > 120 then
    raise exception 'MP-CHANNEL-400-CONNECTION' using errcode = 'P0001';
  end if;
  if exists (
    select 1 from pedidos.channel_connections c
    where c.channel_code = p_channel_code and c.external_merchant_id = v_merchant
      and c.restaurant_id <> p_restaurant_id
  ) then
    raise exception 'MP-CHANNEL-409-MERCHANT_TAKEN' using errcode = 'P0001';
  end if;

  select c.* into v_current from pedidos.channel_connections c
  where c.restaurant_id = p_restaurant_id and c.channel_code = p_channel_code
  for update;
  if found and v_current.external_merchant_id is not distinct from v_merchant then
    return jsonb_build_object('id', v_current.id, 'status', v_current.status);
  end if;
  if found and v_current.status = 'active' then
    raise exception 'MP-CHANNEL-409-ACTIVE_CONNECTION' using errcode = 'P0001';
  end if;

  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = p_restaurant_id;
  insert into pedidos.channel_connections (tenant_id, restaurant_id, channel_code, status, external_merchant_id)
  values (v_tenant_id, p_restaurant_id, p_channel_code, 'pending_approval', v_merchant)
  on conflict (restaurant_id, channel_code) do update
    set external_merchant_id = excluded.external_merchant_id, status = 'pending_approval',
        store_state = 'unknown', store_state_at = null, last_error = null, updated_at = now()
  returning id, status into v_id, v_status;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_tenant_id, p_restaurant_id, pedidos_private.current_user_id(), 'channel.connect', 'channel_connection', v_id,
    jsonb_build_object('channel_code', p_channel_code, 'status', v_status)
  );
  return jsonb_build_object('id', v_id, 'status', v_status);
end;
$$;

revoke all on function pedidos.mobipedidos_channel_connect(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_connect(uuid, text, text) to authenticated;

commit;
