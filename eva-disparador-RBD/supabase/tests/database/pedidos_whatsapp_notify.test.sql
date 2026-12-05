-- MobiPedidos: robô WhatsApp básico (migrations 20261110395000 e 20261110395100).
-- Opt-in no checkout, vitrine, claim/finish, opt-out, cardápio 1x por janela, purge, grants e regressão do create_order.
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

create or replace function pg_temp.pickup_payload(p_menu uuid, p_product uuid, p_opt_in jsonb default null,
  p_phone text default '(11) 98765-4321') returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', p_menu,
    'order_type', 'pickup',
    'payment_method', 'cash',
    'consumer', jsonb_build_object('name', 'Maria Sintetica Silva', 'phone', p_phone)
      || case when p_opt_in is null then '{}'::jsonb else jsonb_build_object('whatsapp_opt_in', p_opt_in) end,
    'notes', null,
    'items', jsonb_build_array(jsonb_build_object('product_id', p_product, 'quantity', 1, 'notes', null, 'modifiers', '[]'::jsonb))
  );
$$;

-- Avança o pedido como dono da loja e devolve a nova versão.
create or replace function pg_temp.advance(p_owner uuid, p_order uuid, p_version integer, p_command text) returns integer
language plpgsql as $$
declare
  v jsonb;
begin
  perform pg_temp.login(p_owner);
  v := pedidos.mobipedidos_transition_order(p_order, p_version, p_command, 'wa-' || p_command || '-' || p_order::text);
  perform pg_temp.logout();
  return (v ->> 'version')::integer;
end;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('c7000000-0000-4000-8000-000000000001', 'WA Tenant A', 'wa-tenant-a'),
  ('c7000000-0000-4000-8000-000000000002', 'WA Tenant B', 'wa-tenant-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c7100000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000001', 'WA Loja A', 'wa-loja-a'),
  ('c7100000-0000-4000-8000-000000000002', 'c7000000-0000-4000-8000-000000000002', 'WA Loja B', 'wa-loja-b');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('c7100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb),
  ('c7100000-0000-4000-8000-000000000002', true, 0, 20, '{}'::jsonb);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('c7000000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001', 'sub-wa-a', 'MOBIPEDIDOS', 'active'),
  ('c7000000-0000-4000-8000-000000000002', 'c7100000-0000-4000-8000-000000000002', 'sub-wa-b', 'MOBIPEDIDOS', 'active');
insert into pedidos.eva_installations (tenant_id, restaurant_id, eva_customer_id, eva_unit_id, status) values
  ('c7000000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001', 'c7e00000-0000-4000-8000-000000000001', 'wa-unit-a', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('c7000000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001', 'c7900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('c7000000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001', 'c7900000-0000-4000-8000-000000000002', 'kitchen'),
  ('c7000000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001', 'c7900000-0000-4000-8000-000000000003', 'manager'),
  ('c7000000-0000-4000-8000-000000000002', 'c7100000-0000-4000-8000-000000000002', 'c7900000-0000-4000-8000-000000000004', 'merchant_owner');

-- Só para as leituras de conferência do próprio teste (a transação sofre rollback no fim).
grant usage on schema pedidos_private to service_role;
grant select on pedidos.orders, pedidos.whatsapp_connections, pedidos.whatsapp_notifications,
  pedidos_private.order_notify_contacts, pedidos_private.outbox_events to service_role;

select pg_temp.as_service();
select pedidos.mobipedidos_publish_menu('c7100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "Burger", "price_cents": 2500, "available": true}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('c7100000-0000-4000-8000-000000000002',
  '{"categories": [{"name": "Lanches", "products": [{"name": "Burger", "price_cents": 2500, "available": true}]}]}'::jsonb);
select pg_temp.logout();

do $$
declare
  c_a constant uuid := 'c7100000-0000-4000-8000-000000000001';
  c_b constant uuid := 'c7100000-0000-4000-8000-000000000002';
  c_owner constant uuid := 'c7900000-0000-4000-8000-000000000001';
  c_kitchen constant uuid := 'c7900000-0000-4000-8000-000000000002';
  c_manager constant uuid := 'c7900000-0000-4000-8000-000000000003';
  c_owner_b constant uuid := 'c7900000-0000-4000-8000-000000000004';
  c_dev_a constant uuid := 'c7d00000-0000-4000-8000-000000000001';
  c_dev_b constant uuid := 'c7d00000-0000-4000-8000-000000000002';
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = c_a and status = 'published');
  v_menu_b uuid := (select id from pedidos.menu_versions where restaurant_id = c_b and status = 'published');
  v_prod uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Burger');
  v_prod_b uuid := (select id from pedidos.products where menu_version_id = v_menu_b and name = 'Burger');
  v jsonb;
  v_receipt jsonb;
  v_order uuid;
  v_order2 uuid;
  v_order3 uuid;
  v_ver integer;
  v_n integer;
  v_i integer;
  v_c record;
  v_event uuid;
  v_token text;
  v_fn text;
begin
  perform pg_temp.ok(v_menu is not null and v_prod is not null and v_prod_b is not null, 'fixtures publicadas');

  -- ----- Grants -----------------------------------------------------------------------------
  foreach v_fn in array array[
    'pedidos.whatsapp_notify_claim(integer)',
    'pedidos.whatsapp_notify_finish(uuid, boolean, text)',
    'pedidos.whatsapp_opt_out(uuid, text)',
    'pedidos.whatsapp_connection_for_device(uuid)',
    'pedidos.whatsapp_connection_upsert(uuid, uuid, text)',
    'pedidos.whatsapp_connection_get(uuid)',
    'pedidos.whatsapp_menu_reply_claim(uuid, text, integer)',
    'pedidos.whatsapp_purge_expired()'
  ] loop
    perform pg_temp.ok(not has_function_privilege('anon', v_fn, 'EXECUTE')
      and not has_function_privilege('authenticated', v_fn, 'EXECUTE')
      and has_function_privilege('service_role', v_fn, 'EXECUTE'), v_fn || ' só service_role');
  end loop;
  foreach v_fn in array array[
    'public.mobipedidos_whatsapp_settings_get(uuid)',
    'public.mobipedidos_whatsapp_settings_set(boolean, boolean, boolean, uuid)'
  ] loop
    perform pg_temp.ok(not has_function_privilege('anon', v_fn, 'EXECUTE')
      and has_function_privilege('authenticated', v_fn, 'EXECUTE'), v_fn || ' só authenticated');
  end loop;
  perform pg_temp.ok(has_function_privilege('anon', 'pedidos.mobipedidos_public_storefront(text)', 'EXECUTE')
    and not has_function_privilege('anon', 'pedidos_private.mobipedidos_public_storefront_core(text)', 'EXECUTE')
    and not has_function_privilege('service_role', 'pedidos_private.mobipedidos_after_order_created(uuid, jsonb)', 'EXECUTE'),
    'vitrine segue pública; core e gancho fechados');
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_denied('select pedidos.whatsapp_notify_claim(20)');
  perform pg_temp.expect_denied('select count(*) from pedidos.whatsapp_connections');
  perform pg_temp.expect_denied('select count(*) from pedidos.whatsapp_notifications');
  perform pg_temp.expect_denied('select count(*) from pedidos_private.order_notify_contacts');
  perform pg_temp.logout();

  -- ----- Mapeamento e telefone ---------------------------------------------------------------
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.confirmed.v1', 'pickup') = 'received', 'confirmed -> received');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.out_for_delivery.v1', 'delivery') = 'on_the_way', 'saiu para entrega');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.ready.v1', 'pickup') = 'ready_for_pickup', 'pronto para retirada');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.ready.v1', 'delivery') is null, 'ready em delivery não avisa');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.completed.v1', 'delivery') = 'done', 'completed -> done');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.cancelled.v1', 'pickup') = 'cancelled', 'cancelado');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.created.v1', 'pickup') is null
    and pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.preparing.v1', 'pickup') is null, 'created e preparing não avisam');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_normalize_phone('(11) 98765-4321') = '+5511987654321', '11 dígitos ganham +55');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_normalize_phone('1133334444') = '+551133334444', 'fixo com 10 dígitos');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_normalize_phone('5511987654321') = '+5511987654321', 'JID com DDI');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_normalize_phone('551187654321') = '+5511987654321', 'JID sem o nono dígito');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_normalize_phone('+1 415 555 2671') = '+14155552671', 'E.164 de fora');
  perform pg_temp.ok(pedidos_private.mobipedidos_whatsapp_normalize_phone('98765432') is null, 'sem DDD não normaliza');

  -- ----- Settings: só dono/admin -------------------------------------------------------------
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error('select public.mobipedidos_whatsapp_settings_get()', 'MP-WA-403-FORBIDDEN');
  perform pg_temp.expect_error('select public.mobipedidos_whatsapp_settings_set(true, true, true)', 'MP-WA-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_manager);
  perform pg_temp.expect_error('select public.mobipedidos_whatsapp_settings_get()', 'MP-WA-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_error(format('select public.mobipedidos_whatsapp_settings_get(%L)', c_a), 'MP-WA-403-FORBIDDEN');
  perform pg_temp.logout();

  perform pg_temp.login(c_owner);
  v := public.mobipedidos_whatsapp_settings_get();
  perform pg_temp.ok(v ->> 'status' is null and (v ->> 'capability_enabled')::boolean and (v ->> 'bot_enabled')::boolean
    and v ->> 'risk_terms_accepted_at' is null and not v ? 'device_id', 'loja sem conexão: defaults, sem device');
  v := public.mobipedidos_whatsapp_settings_set(null, null, true);
  perform pg_temp.ok(v ->> 'status' = 'disconnected' and v ->> 'risk_terms_accepted_at' is not null, 'aceite do termo cria a linha disconnected');
  perform pg_temp.logout();
  perform pg_temp.ok((select empresa_id from pedidos.whatsapp_connections where restaurant_id = c_a) = 'c7e00000-0000-4000-8000-000000000001',
    'empresa vem da instalação EVA');

  -- ----- Conexão (edge) ------------------------------------------------------------------------
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select pedidos.whatsapp_connection_upsert(%L, %L, %L)', c_b, c_dev_b, 'pending_qr'), 'MP-WA-409-TERMS');
  perform pg_temp.expect_error(format('select pedidos.whatsapp_connection_upsert(%L, null, %L)', c_a, 'online'), 'MP-WA-400-STATUS');
  v := pedidos.whatsapp_connection_upsert(c_a, null, 'pending_qr');
  perform pg_temp.ok(v ->> 'status' = 'pending_qr' and v ->> 'device_id' is null, 'pending_qr sem device');
  v := pedidos.whatsapp_connection_upsert(c_a, c_dev_a, 'connected');
  perform pg_temp.ok(v ->> 'status' = 'connected' and (v ->> 'device_id')::uuid = c_dev_a, 'conectada');
  v := pedidos.whatsapp_connection_upsert(c_b, null, 'disconnected');
  perform pg_temp.ok(v ->> 'status' = 'disconnected', 'disconnected não exige termo');
  perform pg_temp.expect_error(format('select pedidos.whatsapp_connection_upsert(%L, %L, %L)', c_b, c_dev_a, 'disconnected'), 'MP-WA-409-DEVICE');
  v := pedidos.whatsapp_connection_get(c_a);
  perform pg_temp.ok(v ->> 'empresa_id' = 'c7e00000-0000-4000-8000-000000000001' and (v ->> 'capability_enabled')::boolean
    and v ->> 'status' = 'connected', 'connection_get');
  select * into v_c from pedidos.whatsapp_connection_for_device(c_dev_a);
  perform pg_temp.ok(v_c.restaurant_id = c_a and v_c.store_menu_url = 'https://pedidos.yattatecnologia.com/store/wa-loja-a', 'for_device');
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_connection_for_device(c_dev_b)), 'device sem loja: vazio');
  perform pg_temp.logout();

  -- ----- Vitrine ------------------------------------------------------------------------------
  perform pg_temp.ok((pedidos.mobipedidos_public_storefront('wa-loja-a') #>> '{store,whatsapp_notify_available}')::boolean, 'vitrine A: avisos disponíveis');
  perform pg_temp.ok(not (pedidos.mobipedidos_public_storefront('wa-loja-b') #>> '{store,whatsapp_notify_available}')::boolean, 'vitrine B: sem conexão');
  perform pg_temp.ok(pedidos.mobipedidos_public_storefront('wa-loja-a') ? 'menu', 'vitrine mantém o cardápio');
  update pedidos.entitlement_cache set capabilities = '{"mobipedidos.pdv": true}' where restaurant_id = c_a;
  perform pg_temp.ok(not (pedidos.mobipedidos_public_storefront('wa-loja-a') #>> '{store,whatsapp_notify_available}')::boolean, 'plano sem a capability');
  update pedidos.entitlement_cache set capabilities = '{"mobipedidos.pdv": true, "mobipedidos.whatsapp_notify": true}' where restaurant_id = c_a;

  -- ----- Checkout: opt-in ---------------------------------------------------------------------
  perform pg_temp.as_service();
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-order-000001', pg_temp.pickup_payload(v_menu, v_prod, 'true'::jsonb));
  perform pg_temp.logout();
  v_order := (v_receipt ->> 'order_id')::uuid;
  v_token := v_receipt ->> 'tracking_token';
  perform pg_temp.ok(v_order is not null and v_receipt ->> 'tracking_token' is not null and not (v_receipt ->> 'idempotent_replay')::boolean,
    'pedido com opt-in sai normal');
  perform pg_temp.ok((select phone_e164 from pedidos_private.order_notify_contacts where order_id = v_order) = '+5511987654321', 'telefone E.164 gravado');
  perform pg_temp.ok((select purge_after from pedidos_private.order_notify_contacts where order_id = v_order) <= now() + interval '72 hours', 'retenção de 72 h');

  perform pg_temp.as_service();
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-order-000001', pg_temp.pickup_payload(v_menu, v_prod, 'true'::jsonb));
  perform pg_temp.logout();
  perform pg_temp.ok((v_receipt ->> 'idempotent_replay')::boolean and (v_receipt ->> 'order_id')::uuid = v_order, 'replay segue idempotente');
  perform pg_temp.ok((select count(*) from pedidos_private.order_notify_contacts where order_id = v_order) = 1, 'replay não duplica contato');

  perform pg_temp.as_service();
  foreach v_fn in array array['false', 'null', '"true"', 'ausente'] loop
    v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-noopt-' || md5(v_fn),
      pg_temp.pickup_payload(v_menu, v_prod, case when v_fn = 'ausente' then null else v_fn::jsonb end));
    perform pg_temp.ok(v_receipt ->> 'order_id' is not null, 'pedido sem opt-in (' || v_fn || ') sai normal');
    perform pg_temp.ok(not exists (select 1 from pedidos_private.order_notify_contacts where order_id = (v_receipt ->> 'order_id')::uuid),
      'sem opt-in (' || v_fn || ') não grava');
  end loop;
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-b', 'wa-key-order-b00001', pg_temp.pickup_payload(v_menu_b, v_prod_b, 'true'::jsonb));
  perform pg_temp.ok(v_receipt ->> 'order_id' is not null
    and not exists (select 1 from pedidos_private.order_notify_contacts where order_id = (v_receipt ->> 'order_id')::uuid),
    'loja sem conexão: pedido ok, nada gravado');
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-order-shortph', pg_temp.pickup_payload(v_menu, v_prod, 'true'::jsonb, '9876-5432'));
  perform pg_temp.ok(v_receipt ->> 'order_id' is not null
    and not exists (select 1 from pedidos_private.order_notify_contacts where order_id = (v_receipt ->> 'order_id')::uuid),
    'telefone sem DDD: pedido ok, nada gravado');
  perform pg_temp.logout();

  -- Robô desligado no checkout: nada gravado.
  update pedidos.whatsapp_connections set bot_enabled = false where restaurant_id = c_a;
  perform pg_temp.as_service();
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-order-botoff', pg_temp.pickup_payload(v_menu, v_prod, 'true'::jsonb));
  perform pg_temp.logout();
  perform pg_temp.ok(not exists (select 1 from pedidos_private.order_notify_contacts where order_id = (v_receipt ->> 'order_id')::uuid), 'robô desligado: não grava');
  update pedidos.whatsapp_connections set bot_enabled = true where restaurant_id = c_a;

  -- Erro no WhatsApp nunca derruba o pedido.
  alter table pedidos_private.order_notify_contacts add constraint wa_test_force_fail check (false) not valid;
  perform pg_temp.as_service();
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-order-fail01', pg_temp.pickup_payload(v_menu, v_prod, 'true'::jsonb));
  perform pg_temp.logout();
  perform pg_temp.ok(v_receipt ->> 'order_id' is not null
    and exists (select 1 from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid), 'falha ao gravar contato: pedido criado');
  alter table pedidos_private.order_notify_contacts drop constraint wa_test_force_fail;

  -- ----- Claim e finish ------------------------------------------------------------------------
  perform pg_temp.as_service();
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'pedido novo (created) não avisa');
  perform pg_temp.logout();

  v_ver := pg_temp.advance(c_owner, v_order, 1, 'confirm');
  perform pg_temp.as_service();
  select * into v_c from pedidos.whatsapp_notify_claim(20);
  perform pg_temp.ok(v_c.kind = 'received' and v_c.order_id = v_order and v_c.phone_e164 = '+5511987654321'
    and v_c.device_id = c_dev_a and v_c.empresa_id = 'c7e00000-0000-4000-8000-000000000001'
    and v_c.store_name = 'WA Loja A' and v_c.customer_first_name = 'Maria' and v_c.is_first_notice
    and v_c.tracking_url = 'https://pedidos.yattatecnologia.com/pedido/' || v_token
    and v_c.store_menu_url = 'https://pedidos.yattatecnologia.com/store/wa-loja-a', 'claim devolve o aviso received completo');
  v_event := v_c.event_id;
  perform pg_temp.ok(v_event in (select id from pedidos_private.outbox_events where aggregate_id = v_order and event_type = 'mobipedidos.order.confirmed.v1'),
    'event_id é o id do outbox');
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'aviso travado não sai de novo');
  v := pedidos.whatsapp_notify_finish(v_event, true);
  perform pg_temp.ok(v ->> 'state' = 'sent', 'finish ok: sent');
  v := pedidos.whatsapp_notify_finish(v_event, false, 'tarde');
  perform pg_temp.ok(v ->> 'state' = 'sent', 'finish repetido não muda');
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'evento enviado não volta (dedupe)');
  perform pg_temp.ok((select count(*) from pedidos.whatsapp_notifications where order_id = v_order) = 1, 'uma linha por evento');
  perform pg_temp.expect_error(format('select pedidos.whatsapp_notify_finish(%L, true)', gen_random_uuid()), 'MP-WA-404-EVENT');
  perform pg_temp.logout();
  perform pg_temp.expect_denied(format($f$insert into pedidos.whatsapp_notifications (event_id, order_id, restaurant_id, kind)
    select id, %L, %L, 'received' from pedidos_private.outbox_events where aggregate_id = %L and event_type = 'mobipedidos.order.created.v1'$f$,
    v_order, c_a, v_order)); -- só um received por pedido

  -- Pronto para retirada com falhas e retentativa.
  v_ver := pg_temp.advance(c_owner, v_order, v_ver, 'start_preparing');
  v_ver := pg_temp.advance(c_owner, v_order, v_ver, 'mark_ready');
  perform pg_temp.as_service();
  select * into v_c from pedidos.whatsapp_notify_claim(20);
  perform pg_temp.ok(v_c.kind = 'ready_for_pickup' and not v_c.is_first_notice and v_c.attempts = 1, 'ready em pickup avisa');
  v_event := v_c.event_id;
  v := pedidos.whatsapp_notify_finish(v_event, false, 'HTTP 500 para 5511987654321');
  perform pg_temp.ok(v ->> 'state' = 'failed' and (v ->> 'retry_at')::timestamptz > now(), 'falha agenda retentativa');
  perform pg_temp.ok((select last_error from pedidos.whatsapp_notifications where event_id = v_event) !~ '[0-9]{6,}', 'erro sem telefone');
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'backoff respeitado');
  for v_i in 2..5 loop
    perform pg_temp.logout();
    update pedidos.whatsapp_notifications set locked_until = now() - interval '1 second' where event_id = v_event;
    perform pg_temp.as_service();
    select * into v_c from pedidos.whatsapp_notify_claim(20);
    perform pg_temp.ok(v_c.event_id = v_event and v_c.attempts = v_i, 'retentativa ' || v_i);
    v := pedidos.whatsapp_notify_finish(v_event, false, 'timeout');
  end loop;
  perform pg_temp.ok(v ->> 'state' = 'failed' and v ->> 'retry_at' is null and (v ->> 'attempts')::int = 5, '5 falhas: fim');
  perform pg_temp.logout();
  update pedidos.whatsapp_notifications set locked_until = now() - interval '1 second' where event_id = v_event;
  perform pg_temp.as_service();
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'depois de 5 tentativas não volta');

  -- Opt-out (SAIR) pelo JID sem o nono dígito.
  v := pedidos.whatsapp_opt_out(c_dev_a, '551187654321');
  perform pg_temp.ok((v ->> 'ok')::boolean and (v ->> 'restaurant_id')::uuid = c_a, 'opt-out gravado');
  perform pg_temp.ok(not (pedidos.whatsapp_opt_out(c_dev_b, '5511987654321') ->> 'ok')::boolean, 'device sem loja: ignora');
  perform pg_temp.expect_error(format('select pedidos.whatsapp_opt_out(%L, %L)', c_dev_a, 'abc'), 'MP-WA-400-PHONE');
  perform pg_temp.logout();
  v_ver := pg_temp.advance(c_owner, v_order, v_ver, 'complete');
  perform pg_temp.as_service();
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'opt-out: não envia');
  perform pg_temp.ok((select state || ':' || last_error from pedidos.whatsapp_notifications where order_id = v_order and kind = 'done') = 'skipped:opted_out',
    'opt-out: skipped');

  -- Robô desligado e conexão caída na hora do envio.
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-order-000002',
    pg_temp.pickup_payload(v_menu, v_prod, 'true'::jsonb, '(11) 91111-2222'));
  v_order2 := (v_receipt ->> 'order_id')::uuid;
  v_receipt := pedidos.mobipedidos_create_order('wa-loja-a', 'wa-key-order-000003',
    pg_temp.pickup_payload(v_menu, v_prod, 'true'::jsonb, '(11) 93333-4444'));
  v_order3 := (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.logout();
  perform pg_temp.ok((select count(*) from pedidos_private.order_notify_contacts where order_id in (v_order2, v_order3)) = 2, 'contatos 2 e 3');
  perform pg_temp.advance(c_owner, v_order2, 1, 'confirm');
  perform pg_temp.login(c_owner);
  v := public.mobipedidos_whatsapp_settings_set(false, null, null);
  perform pg_temp.ok(not (v ->> 'bot_enabled')::boolean, 'dono desliga o robô');
  perform pg_temp.logout();
  perform pg_temp.as_service();
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'robô desligado: não envia');
  perform pg_temp.ok((select last_error from pedidos.whatsapp_notifications where order_id = v_order2) = 'bot_disabled', 'skipped bot_disabled');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner);
  perform public.mobipedidos_whatsapp_settings_set(true, null, null);
  perform pg_temp.logout();
  perform pg_temp.as_service();
  perform pedidos.whatsapp_connection_upsert(c_a, null, 'disconnected');
  perform pg_temp.logout();
  perform pg_temp.advance(c_owner, v_order3, 1, 'cancel');
  perform pg_temp.as_service();
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notify_claim(20)), 'desconectada: não envia');
  perform pg_temp.ok((select state || ':' || last_error from pedidos.whatsapp_notifications where order_id = v_order3 and kind = 'cancelled') = 'skipped:not_connected',
    'cancelado sem conexão: skipped');
  perform pg_temp.ok(not (pedidos.mobipedidos_public_storefront('wa-loja-a') #>> '{store,whatsapp_notify_available}')::boolean, 'vitrine: desconectada');
  perform pedidos.whatsapp_connection_upsert(c_a, null, 'connected');
  perform pg_temp.ok((select device_id from pedidos.whatsapp_connections where restaurant_id = c_a) = c_dev_a, 'reconectar sem device mantém o device');

  -- ----- Cardápio: 1 vez por janela -------------------------------------------------------------
  perform pg_temp.ok(pedidos.whatsapp_menu_reply_claim(c_dev_a, '5511955556666'), 'primeiro oi: responde');
  perform pg_temp.ok(not pedidos.whatsapp_menu_reply_claim(c_dev_a, '+5511955556666'), 'segundo oi na janela: não responde');
  perform pg_temp.ok(not pedidos.whatsapp_menu_reply_claim(c_dev_b, '5511955556666'), 'device sem loja: não responde');
  perform pg_temp.logout();
  update pedidos_private.whatsapp_menu_replies set replied_at = now() - interval '13 hours', purge_after = now() - interval '1 hour';
  perform pg_temp.as_service();
  perform pg_temp.ok(pedidos.whatsapp_menu_reply_claim(c_dev_a, '5511955556666'), 'depois da janela: responde de novo');
  perform pg_temp.logout();

  -- ----- Purge ---------------------------------------------------------------------------------
  update pedidos_private.whatsapp_menu_replies set purge_after = now() - interval '1 second';
  update pedidos_private.order_notify_contacts set purge_after = now() - interval '1 second' where order_id = v_order2;
  insert into pedidos.order_status_history (tenant_id, restaurant_id, order_id, from_status, to_status, occurred_at)
  select o.tenant_id, o.restaurant_id, o.id, 'new', 'cancelled', now() - interval '25 hours' from pedidos.orders o where o.id = v_order3;
  update pedidos.whatsapp_notifications set created_at = now() - interval '31 days' where order_id = v_order;
  perform pg_temp.as_service();
  v := pedidos.whatsapp_purge_expired();
  perform pg_temp.logout();
  perform pg_temp.ok(not exists (select 1 from pedidos_private.order_notify_contacts where order_id in (v_order2, v_order3)), 'purge: 72 h e 24 h do terminal');
  perform pg_temp.ok(exists (select 1 from pedidos_private.order_notify_contacts where order_id = v_order), 'purge: concluído há pouco fica');
  perform pg_temp.ok(not exists (select 1 from pedidos.whatsapp_notifications where order_id = v_order), 'purge: avisos de mais de 30 dias');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.whatsapp_menu_replies), 'purge: janela do cardápio');
  perform pg_temp.ok((v ->> 'contacts')::int = 2 and (v ->> 'menu_replies')::int = 1, 'purge conta o que apagou');

  -- ----- LGPD: anonimizar apaga o contato -------------------------------------------------------
  v := pedidos_private.mobipedidos_anonymize_orders('c7000000-0000-4000-8000-000000000001', c_a, array[v_order]);
  perform pg_temp.ok(not exists (select 1 from pedidos_private.order_notify_contacts where order_id = v_order)
    and (select customer_display_name from pedidos.orders where id = v_order) = 'Cliente removido', 'anonimizar apaga o contato do aviso');
end;
$$;

select pass('pedidos whatsapp notify: opt-in, vitrine, claim/finish, opt-out, cardápio, purge, grants e regressão');
select * from finish();
rollback;
