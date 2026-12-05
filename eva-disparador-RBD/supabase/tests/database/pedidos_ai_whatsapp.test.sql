-- MobiPedidos: IA de cardápio no WhatsApp (migrations 20261110500000 e 20261110500100).
-- Cotação sem gravar, criação idempotente com canal whatsapp, contato com opt-in implícito, uso do mês,
-- contexto por device, conversa, purge, cardápio compacto, permissões e regressão do create_order do site.
-- Roda no banco local (`supabase db reset`), dados sintéticos, tudo em rollback. Nunca contra projeto remoto.
-- Cada checagem interna lança exceção; o pgTAP registra a suíte inteira.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

create or replace function pg_temp.ok(p_value boolean, p_message text) returns void
language plpgsql as $$
begin
  if p_value is distinct from true then
    raise exception 'ASSERTION FAILED: %', p_message;
  end if;
end;
$$;

create or replace function pg_temp.expect_error(p_sql text, p_code text) returns void
language plpgsql as $$
declare
  v_message text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text;
    if v_message is distinct from p_code then
      raise exception 'ASSERTION FAILED: expected %, got "%" for: %', p_code, v_message, p_sql;
    end if;
    return;
  end;
  raise exception 'ASSERTION FAILED: expected % but the statement succeeded: %', p_code, p_sql;
end;
$$;

create or replace function pg_temp.expect_denied(p_sql text) returns void
language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    return;
  end;
  raise exception 'ASSERTION FAILED: expected an error but the statement succeeded: %', p_sql;
end;
$$;

create or replace function pg_temp.login(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.as_service() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  execute 'set local role service_role';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

create or replace function pg_temp.pickup(p_menu uuid, p_product uuid, p_qty integer default 2, p_consumer boolean default true) returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', p_menu,
    'order_type', 'pickup',
    'payment_method', 'cash',
    'notes', 'Troco para 100',
    'items', jsonb_build_array(jsonb_build_object('product_id', p_product, 'quantity', p_qty, 'notes', null, 'modifiers', '[]'::jsonb))
  ) || case when p_consumer then jsonb_build_object('consumer', jsonb_build_object('name', 'Joana Sintetica')) else '{}'::jsonb end;
$$;

create or replace function pg_temp.delivery(p_menu uuid, p_product uuid, p_zone uuid, p_postal text) returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', p_menu,
    'order_type', 'delivery',
    'payment_method', 'cash',
    'consumer', jsonb_build_object('name', 'Joana Sintetica'),
    'delivery', jsonb_build_object('zone_id', p_zone, 'address', jsonb_build_object(
      'postal_code', p_postal, 'street', 'Rua Sintetica', 'number', '10', 'neighborhood', 'Centro',
      'city', 'Sao Paulo', 'state', 'SP')),
    'items', jsonb_build_array(jsonb_build_object('product_id', p_product, 'quantity', 1, 'modifiers', '[]'::jsonb))
  );
$$;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('c8000000-0000-4000-8000-000000000001', 'IA Tenant A', 'ia-tenant-a'),
  ('c8000000-0000-4000-8000-000000000002', 'IA Tenant B', 'ia-tenant-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c8100000-0000-4000-8000-000000000001', 'c8000000-0000-4000-8000-000000000001', 'IA Loja A', 'ia-loja-a'),
  ('c8100000-0000-4000-8000-000000000002', 'c8000000-0000-4000-8000-000000000002', 'IA Loja B', 'ia-loja-b');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('c8100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb),
  ('c8100000-0000-4000-8000-000000000002', true, 0, 20, '{}'::jsonb);
-- A com IA texto e avisos; B sem nenhuma capability (vazio: o gate do Trem 1 libera, o da IA não).
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status, capabilities) values
  ('c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001', 'sub-ia-a', 'MOBIPEDIDOS', 'active',
   '{"mobipedidos.ai_orders": true, "mobipedidos.whatsapp_notify": true}'),
  ('c8000000-0000-4000-8000-000000000002', 'c8100000-0000-4000-8000-000000000002', 'sub-ia-b', 'MOBIPEDIDOS', 'active', '{}');
insert into pedidos.delivery_zones (id, restaurant_id, name, fee_cents, min_minutes, max_minutes, is_active, boundary) values
  ('c8200000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001', 'Centro', 700, 30, 50, true, '{"postal_code_prefixes": ["01310"]}');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001', 'c8900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001', 'c8900000-0000-4000-8000-000000000002', 'kitchen'),
  ('c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001', 'c8900000-0000-4000-8000-000000000003', 'manager'),
  ('c8000000-0000-4000-8000-000000000002', 'c8100000-0000-4000-8000-000000000002', 'c8900000-0000-4000-8000-000000000004', 'merchant_owner');
insert into pedidos.whatsapp_connections (restaurant_id, device_id, status, risk_terms_accepted_at) values
  ('c8100000-0000-4000-8000-000000000001', 'c8d00000-0000-4000-8000-000000000001', 'connected', now()),
  ('c8100000-0000-4000-8000-000000000002', 'c8d00000-0000-4000-8000-000000000002', 'connected', now());

-- Só para as leituras de conferência do próprio teste (a transação sofre rollback no fim).
grant usage on schema pedidos_private to service_role;
grant select on pedidos.orders, pedidos.ai_usage_monthly, pedidos.ai_agent_settings,
  pedidos_private.order_notify_contacts, pedidos_private.ai_conversations,
  pedidos_private.command_idempotency, pedidos_private.restaurant_order_counters to service_role;

select pg_temp.as_service();
select pedidos.mobipedidos_publish_menu('c8100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [
     {"name": "Burger", "description": "Pão, carne e queijo", "price_cents": 2500, "available": true,
      "modifier_groups": [{"name": "Molho", "min_selections": 0, "max_selections": 1, "required": false,
        "options": [{"name": "Barbecue", "price_adjustment_cents": 200}]}]},
     {"name": "Esgotado", "price_cents": 1000, "available": false}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('c8100000-0000-4000-8000-000000000002',
  '{"categories": [{"name": "Lanches", "products": [{"name": "Burger", "price_cents": 2500, "available": true}]}]}'::jsonb);
select pg_temp.logout();

do $$
declare
  c_a constant uuid := 'c8100000-0000-4000-8000-000000000001';
  c_b constant uuid := 'c8100000-0000-4000-8000-000000000002';
  c_zone constant uuid := 'c8200000-0000-4000-8000-000000000001';
  c_owner constant uuid := 'c8900000-0000-4000-8000-000000000001';
  c_kitchen constant uuid := 'c8900000-0000-4000-8000-000000000002';
  c_manager constant uuid := 'c8900000-0000-4000-8000-000000000003';
  c_owner_b constant uuid := 'c8900000-0000-4000-8000-000000000004';
  c_dev_a constant uuid := 'c8d00000-0000-4000-8000-000000000001';
  c_dev_b constant uuid := 'c8d00000-0000-4000-8000-000000000002';
  c_phone constant text := '5511987654321';
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = c_a and status = 'published');
  v_menu_b uuid := (select id from pedidos.menu_versions where restaurant_id = c_b and status = 'published');
  v_prod uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Burger');
  v_gone uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Esgotado');
  v_prod_b uuid := (select id from pedidos.products where menu_version_id = v_menu_b and name = 'Burger');
  v jsonb;
  v_receipt jsonb;
  v_order uuid;
  v_n bigint;
  v_n2 bigint;
  v_counter bigint;
  v_c record;
  v_fn text;
  v_key text := 'wa:c8d00000-0000-4000-8000-000000000001:3EB0C767D26A1D8B6E';
begin
  perform pg_temp.ok(v_menu is not null and v_prod is not null and v_gone is not null and v_prod_b is not null, 'fixtures publicadas');

  -- ----- Grants -----------------------------------------------------------------------------
  foreach v_fn in array array[
    'pedidos.ai_context_for_device(uuid, text)',
    'pedidos.ai_menu_compact(uuid)',
    'pedidos.ai_quote(uuid, jsonb)',
    'pedidos.ai_create_order(uuid, text, jsonb, text)',
    'pedidos.ai_conversation_save(uuid, text, text, timestamp with time zone, jsonb, jsonb)',
    'pedidos.ai_usage_add(uuid, integer, integer)',
    'pedidos.ai_purge_expired()'
  ] loop
    perform pg_temp.ok(not has_function_privilege('anon', v_fn, 'EXECUTE')
      and not has_function_privilege('authenticated', v_fn, 'EXECUTE')
      and has_function_privilege('service_role', v_fn, 'EXECUTE'), v_fn || ' só service_role');
  end loop;
  foreach v_fn in array array[
    'public.mobipedidos_ai_settings_get(uuid)',
    'public.mobipedidos_ai_settings_set(uuid, boolean, text, text, text, boolean)',
    'public.mobipedidos_ai_takeover(uuid, text, integer)'
  ] loop
    perform pg_temp.ok(not has_function_privilege('anon', v_fn, 'EXECUTE')
      and has_function_privilege('authenticated', v_fn, 'EXECUTE'), v_fn || ' só authenticated');
  end loop;
  perform pg_temp.ok(not has_function_privilege('service_role', 'pedidos_private.mobipedidos_ai_capability(uuid, text)', 'EXECUTE')
    and not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_ai_usage_bump(uuid, integer, integer, integer)', 'EXECUTE'),
    'helpers fechados');
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_denied(format('select pedidos.ai_quote(%L, %L)', c_a, '{}'));
  perform pg_temp.expect_denied('select count(*) from pedidos.ai_agent_settings');
  perform pg_temp.expect_denied('select count(*) from pedidos.ai_usage_monthly');
  perform pg_temp.expect_denied('select count(*) from pedidos_private.ai_conversations');
  perform pg_temp.logout();

  -- ----- Settings: dono, admin ou gerente ------------------------------------------------------
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_settings_get(%L)', c_a), 'MP-AI-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_settings_set(%L, true, null, null, null, null)', c_a), 'MP-AI-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_takeover(%L, %L)', c_a, c_phone), 'MP-AI-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_settings_get(%L)', c_a), 'MP-AI-403-FORBIDDEN');
  perform pg_temp.expect_error('select public.mobipedidos_ai_settings_get(null)', 'MP-AI-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_settings_set(%L, true, null, null, null, null)', c_b), 'MP-PLAN-402-CAPABILITY');
  v := public.mobipedidos_ai_settings_get(c_b);
  perform pg_temp.ok(not (v ->> 'capability_ai')::boolean and not (v ->> 'enabled')::boolean, 'loja B: capability vazia não libera a IA');
  perform pg_temp.logout();

  perform pg_temp.login(c_manager);
  v := public.mobipedidos_ai_settings_get(c_a);
  perform pg_temp.ok(not (v ->> 'enabled')::boolean and v ->> 'tone' = 'amigavel' and (v ->> 'upsell_enabled')::boolean
    and (v ->> 'capability_ai')::boolean and not (v ->> 'capability_audio')::boolean
    and (v ->> 'fair_use_limit')::int = 1000 and v ->> 'whatsapp_status' = 'connected'
    and (v #>> '{usage_month,ai_orders}')::int = 0, 'gerente lê os defaults');
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_settings_set(%L, null, %L, null, null, null)', c_a, 'grosso'), 'MP-AI-400-PAYLOAD');
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_settings_set(%L, null, null, %L, null, null)', c_a, repeat('x', 301)), 'MP-AI-400-PAYLOAD');
  perform pg_temp.logout();

  -- ----- Contexto sem IA ligada -----------------------------------------------------------------
  perform pg_temp.as_service();
  select * into v_c from pedidos.ai_context_for_device(c_dev_a, c_phone);
  perform pg_temp.ok(v_c.restaurant_id = c_a and v_c.slug = 'ia-loja-a' and not v_c.ai_enabled and not v_c.audio_enabled
    and v_c.conversation ->> 'mode' = 'ai' and (v_c.usage ->> 'ai_orders_month')::int = 0, 'capability sem enabled: linha com ai_enabled false');
  perform pg_temp.ok(not exists (select 1 from pedidos.ai_context_for_device(c_dev_b, c_phone)), 'loja sem capability: vazio');
  perform pg_temp.ok(not exists (select 1 from pedidos.ai_context_for_device(gen_random_uuid(), c_phone)), 'device sem loja: vazio');
  v := pedidos.ai_quote(c_a, pg_temp.pickup(v_menu, v_prod));
  perform pg_temp.ok(not (v ->> 'ok')::boolean and v #>> '{errors,0,code}' = 'MP-AI-402-DISABLED', 'IA desligada: cotação recusada');
  perform pg_temp.expect_error(format('select pedidos.ai_create_order(%L, %L, %L, %L)', c_a, v_key, pg_temp.pickup(v_menu, v_prod), c_phone),
    'MP-AI-402-DISABLED');
  perform pg_temp.logout();

  perform pg_temp.login(c_owner);
  v := public.mobipedidos_ai_settings_set(c_a, true, 'direto', '  Oi! Bem-vindo  ', 'Já chamo alguém.', false);
  perform pg_temp.ok((v ->> 'enabled')::boolean and v ->> 'tone' = 'direto' and v ->> 'greeting' = 'Oi! Bem-vindo'
    and v ->> 'handoff_message' = 'Já chamo alguém.' and not (v ->> 'upsell_enabled')::boolean, 'dono liga a IA');
  v := public.mobipedidos_ai_settings_set(c_a, null, null, null, '', null);
  perform pg_temp.ok((v ->> 'enabled')::boolean and v ->> 'greeting' = 'Oi! Bem-vindo' and v ->> 'handoff_message' is null,
    'null mantém, vazio limpa');
  perform pg_temp.logout();

  perform pg_temp.as_service();
  select * into v_c from pedidos.ai_context_for_device(c_dev_a, '+55 11 98765-4321');
  perform pg_temp.ok(v_c.ai_enabled and v_c.settings ->> 'tone' = 'direto', 'IA ligada no contexto');

  -- ----- Cardápio compacto ---------------------------------------------------------------------
  v := pedidos.ai_menu_compact(c_a);
  perform pg_temp.ok((v ->> 'menu_version_id')::uuid = v_menu and v ->> 'etag' is not null
    and jsonb_array_length(v -> 'items') = 1 and (v #>> '{items,0,id}')::uuid = v_prod
    and v #>> '{items,0,category}' = 'Lanches' and (v #>> '{items,0,price_cents}')::int = 2500
    and v #>> '{items,0,groups,0,name}' = 'Molho' and (v #>> '{items,0,groups,0,options,0,price_cents}')::int = 200
    and (v #>> '{zones,0,fee_cents}')::int = 700 and v #> '{zones,0,postal_code_prefixes}' = '["01310"]'::jsonb
    and v #> '{store,open_now}' is not null and v #> '{store,payment_methods}' is not null, 'cardápio compacto só com itens disponíveis');
  perform pg_temp.expect_error(format('select pedidos.ai_menu_compact(%L)', gen_random_uuid()), 'MP-STORE-404-NOT_FOUND');

  -- ----- Cotação: ok sem gravar nada -------------------------------------------------------------
  select count(*) into v_n from pedidos.orders where restaurant_id = c_a;
  select count(*) into v_n2 from pedidos_private.command_idempotency where restaurant_id = c_a;
  select last_number into v_counter from pedidos_private.restaurant_order_counters where restaurant_id = c_a;
  v := pedidos.ai_quote(c_a, pg_temp.pickup(v_menu, v_prod, 2, false));
  perform pg_temp.ok((v ->> 'ok')::boolean and (v #>> '{amounts,subtotal_cents}')::int = 5000
    and (v #>> '{amounts,delivery_fee_cents}')::int = 0 and (v #>> '{amounts,total_cents}')::int = 5000
    and v -> 'errors' = '[]'::jsonb, 'cotação pickup sem consumidor: total do servidor');
  v := pedidos.ai_quote(c_a, pg_temp.delivery(v_menu, v_prod, c_zone, '01310-100'));
  perform pg_temp.ok((v ->> 'ok')::boolean and (v #>> '{amounts,delivery_fee_cents}')::int = 700
    and (v #>> '{amounts,total_cents}')::int = 3200, 'cotação delivery com taxa da zona');
  perform pg_temp.ok((select count(*) from pedidos.orders where restaurant_id = c_a) = v_n
    and (select count(*) from pedidos_private.command_idempotency where restaurant_id = c_a) = v_n2
    and (select last_number from pedidos_private.restaurant_order_counters where restaurant_id = c_a) is not distinct from v_counter,
    'cotação não grava pedido, idempotência nem número');

  -- ----- Cotação: erros do core ---------------------------------------------------------------
  v := pedidos.ai_quote(c_a, pg_temp.pickup(gen_random_uuid(), v_prod));
  perform pg_temp.ok(not (v ->> 'ok')::boolean and v -> 'amounts' = 'null'::jsonb
    and v #>> '{errors,0,code}' = 'MP-ORDER-409-MENU_VERSION' and v #>> '{errors,0,message_pt}' like 'O cardápio mudou%',
    'cardápio velho: 409-MENU_VERSION');
  v := pedidos.ai_quote(c_a, pg_temp.pickup(v_menu, v_gone));
  perform pg_temp.ok(v #>> '{errors,0,code}' = 'MP-ORDER-422-UNAVAILABLE', 'item indisponível');
  v := pedidos.ai_quote(c_a, pg_temp.delivery(v_menu, v_prod, c_zone, '04000-000'));
  perform pg_temp.ok(v #>> '{errors,0,code}' = 'MP-ORDER-422-DELIVERY_ZONE', 'CEP fora da zona');
  v := pedidos.ai_quote(c_a, '{"order_type": "pickup"}'::jsonb);
  perform pg_temp.ok(v #>> '{errors,0,code}' = 'MP-ORDER-400-PAYLOAD', 'payload incompleto');
  perform pg_temp.logout();
  update pedidos.store_settings set accepting_orders = false where restaurant_id = c_a;
  perform pg_temp.as_service();
  v := pedidos.ai_quote(c_a, pg_temp.pickup(v_menu, v_prod));
  perform pg_temp.ok(v #>> '{errors,0,code}' = 'MP-ORDER-422-STORE_CLOSED', 'loja fechada');
  perform pg_temp.expect_error(format('select pedidos.ai_create_order(%L, %L, %L, %L)', c_a, v_key, pg_temp.pickup(v_menu, v_prod), c_phone),
    'MP-ORDER-422-STORE_CLOSED');
  perform pg_temp.logout();
  update pedidos.store_settings set accepting_orders = true where restaurant_id = c_a;

  -- ----- Criação --------------------------------------------------------------------------------
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select pedidos.ai_create_order(%L, %L, %L, %L)', c_a, 'wa-chave-sem-formato-ok', pg_temp.pickup(v_menu, v_prod), c_phone),
    'MP-AI-400-IDEMPOTENCY_KEY');
  perform pg_temp.expect_error(format('select pedidos.ai_create_order(%L, %L, %L, %L)', c_a,
    'wa:c8d00000-0000-4000-8000-000000000002:3EB0C767D26A1D8B6E', pg_temp.pickup(v_menu, v_prod), c_phone), 'MP-AI-409-DEVICE');
  perform pg_temp.expect_error(format('select pedidos.ai_create_order(%L, %L, %L, %L)', c_a, v_key, pg_temp.pickup(v_menu, v_prod), 'abc'),
    'MP-AI-400-PHONE');

  v_receipt := pedidos.ai_create_order(c_a, v_key, pg_temp.pickup(v_menu, v_prod), c_phone);
  v_order := (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.ok(v_order is not null and not (v_receipt ->> 'idempotent_replay')::boolean
    and (v_receipt #>> '{amounts,total_cents}')::int = 5000 and v_receipt ->> 'channel' = 'whatsapp'
    and v_receipt ->> 'tracking_url' = 'https://pedidos.yattatecnologia.com/pedido/' || (v_receipt ->> 'tracking_token'),
    'pedido criado com recibo e tracking_url');
  perform pg_temp.ok((select channel from pedidos.orders where id = v_order) = 'whatsapp', 'canal whatsapp');
  perform pg_temp.ok((select phone_e164 from pedidos_private.order_notify_contacts where order_id = v_order) = '+5511987654321'
    and (select purge_after from pedidos_private.order_notify_contacts where order_id = v_order) <= now() + interval '72 hours',
    'contato com opt-in implícito e retenção de 72 h');
  perform pg_temp.ok((select ai_orders from pedidos.ai_usage_monthly where restaurant_id = c_a) = 1, 'uso: 1 pedido IA');

  v_receipt := pedidos.ai_create_order(c_a, v_key, pg_temp.pickup(v_menu, v_prod), c_phone);
  perform pg_temp.ok((v_receipt ->> 'idempotent_replay')::boolean and (v_receipt ->> 'order_id')::uuid = v_order
    and v_receipt ->> 'tracking_url' like 'https://pedidos.yattatecnologia.com/pedido/%', 'replay devolve o mesmo pedido');
  perform pg_temp.ok((select ai_orders from pedidos.ai_usage_monthly where restaurant_id = c_a) = 1
    and (select count(*) from pedidos_private.order_notify_contacts where order_id = v_order) = 1, 'replay não conta de novo');
  perform pg_temp.expect_error(format('select pedidos.ai_create_order(%L, %L, %L, %L)', c_a, v_key, pg_temp.pickup(v_menu, v_prod, 3), c_phone),
    'MP-ORDER-409-IDEMPOTENCY');
  perform pg_temp.logout();

  -- Pedido do WhatsApp segue o canal próprio: aviso do Trem 1 e cancelamento pelo lojista.
  perform pg_temp.login(c_owner);
  v := pedidos.mobipedidos_transition_order(v_order, 1, 'confirm', 'ia-confirm-' || v_order::text);
  perform pg_temp.logout();
  perform pg_temp.as_service();
  select * into v_c from pedidos.whatsapp_notify_claim(20);
  perform pg_temp.ok(v_c.order_id = v_order and v_c.kind = 'received' and v_c.phone_e164 = '+5511987654321', 'aviso received pelo WhatsApp');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner);
  v := pedidos.mobipedidos_transition_order(v_order, (v ->> 'version')::int, 'cancel', 'ia-cancel-' || v_order::text);
  perform pg_temp.ok(v ->> 'status' = 'cancelled', 'lojista cancela pedido do WhatsApp');
  perform pg_temp.logout();

  -- ----- Uso, conversa e assumir ---------------------------------------------------------------
  perform pg_temp.as_service();
  v := pedidos.ai_usage_add(c_a, 1, 42);
  perform pg_temp.ok((v ->> 'ai_orders')::int = 1 and (v ->> 'ai_conversations')::int = 1 and (v ->> 'audio_seconds')::int = 42, 'uso somado');
  perform pg_temp.expect_error(format('select pedidos.ai_usage_add(%L, -1, 0)', c_a), 'MP-AI-400-PAYLOAD');
  select * into v_c from pedidos.ai_context_for_device(c_dev_a, c_phone);
  perform pg_temp.ok((v_c.usage ->> 'ai_orders_month')::int = 1, 'contexto traz o uso do mês');

  v := pedidos.ai_conversation_save(c_dev_a, c_phone, 'ai', null, jsonb_build_object('menu_version_id', v_menu, 'items', '[]'::jsonb), '{"ok": true}');
  perform pg_temp.ok(v ->> 'mode' = 'ai' and v ->> 'human_until' is null, 'conversa salva');
  perform pg_temp.ok((select cart_menu_version_id from pedidos_private.ai_conversations where device_id = c_dev_a) = v_menu, 'versão do carrinho');
  select * into v_c from pedidos.ai_context_for_device(c_dev_a, c_phone);
  perform pg_temp.ok(v_c.conversation #>> '{cart,menu_version_id}' = v_menu::text, 'contexto traz o carrinho');
  perform pg_temp.expect_error(format('select pedidos.ai_conversation_save(%L, %L, %L, null, null, null)', c_dev_a, c_phone, 'bot'), 'MP-AI-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.ai_conversation_save(%L, %L, %L, null, null, null)', gen_random_uuid(), c_phone, 'ai'), 'MP-AI-404-DEVICE');
  v := pedidos.ai_conversation_save(c_dev_a, c_phone, 'human', null, null, null);
  perform pg_temp.ok(v ->> 'mode' = 'human' and (v ->> 'human_until')::timestamptz > now() + interval '59 minutes', 'chamar humano: 60 min');
  v := pedidos.ai_conversation_save(c_dev_a, c_phone, 'ai', null, null, null);
  perform pg_temp.ok(v ->> 'mode' = 'human', 'agente não devolve para a IA antes do prazo');
  perform pg_temp.logout();
  update pedidos_private.ai_conversations set human_until = now() - interval '1 minute' where device_id = c_dev_a;
  perform pg_temp.as_service();
  select * into v_c from pedidos.ai_context_for_device(c_dev_a, c_phone);
  perform pg_temp.ok(v_c.conversation ->> 'mode' = 'ai' and v_c.conversation ->> 'human_until' is null, 'prazo vencido: volta para a IA');
  perform pg_temp.logout();

  perform pg_temp.login(c_manager);
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_takeover(%L, %L, 0)', c_a, c_phone), 'MP-AI-400-PAYLOAD');
  v := public.mobipedidos_ai_takeover(c_a, '(11) 91234-5678', 30);
  perform pg_temp.ok(v ->> 'mode' = 'human', 'gerente assume a conversa');
  perform pg_temp.logout();
  perform pg_temp.as_service();
  select * into v_c from pedidos.ai_context_for_device(c_dev_a, '5511912345678');
  perform pg_temp.ok(v_c.conversation ->> 'mode' = 'human', 'modo humano no contexto');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_error(format('select public.mobipedidos_ai_takeover(%L, %L)', c_a, c_phone), 'MP-AI-403-FORBIDDEN');
  perform pg_temp.logout();

  -- ----- Purge ---------------------------------------------------------------------------------
  update pedidos_private.ai_conversations set purge_after = now() - interval '1 second' where phone_e164 = '+5511987654321';
  perform pg_temp.as_service();
  v := pedidos.ai_purge_expired();
  perform pg_temp.ok((v ->> 'conversations')::int = 1, 'purge conta o que apagou');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.ai_conversations where phone_e164 = '+5511987654321')
    and exists (select 1 from pedidos_private.ai_conversations where phone_e164 = '+5511912345678'), 'purge só do vencido');

  -- ----- Regressão: create_order do site ---------------------------------------------------------
  v_receipt := pedidos.mobipedidos_create_order('ia-loja-b', 'ia-site-order-000001',
    jsonb_set(pg_temp.pickup(v_menu_b, v_prod_b, 1), '{consumer,phone}', '"(11) 98765-4321"'));
  perform pg_temp.ok(v_receipt ->> 'order_id' is not null and v_receipt ->> 'tracking_token' is not null
    and not v_receipt ? 'tracking_url', 'site: recibo de sempre');
  perform pg_temp.ok((select channel from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid) = 'own_site'
    and not exists (select 1 from pedidos_private.order_notify_contacts where order_id = (v_receipt ->> 'order_id')::uuid)
    and not exists (select 1 from pedidos.ai_usage_monthly where restaurant_id = c_b), 'site: own_site, sem contato e sem uso IA');
  perform pg_temp.logout();
end;
$$;

select pass('pedidos IA WhatsApp: cotação, criação idempotente, canal, contato, uso, contexto, conversa, purge, grants e regressão');
select * from finish();
rollback;
