-- MobiPedidos: revisão de segurança de 06/11/2026 (migration 20261110220000).
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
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

create or replace function pg_temp.as_user(p_user uuid) returns void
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

create or replace function pg_temp.as_admin() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

-- Pedido encerrado por padrão: exclusão e retenção só alcançam pedido encerrado.
create or replace function pg_temp.new_order(
  p_id uuid, p_store uuid, p_tenant uuid, p_customer uuid, p_name text default 'Maria Sintetica',
  p_status pedidos.order_status default 'completed'
) returns void
language sql as $$
  insert into pedidos.orders (id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash, order_number,
    status, order_type, payment_method, subtotal_cents, total_cents, customer_display_name, delivery_address, notes)
  select p_id, p_tenant, p_store, mv.id, p_customer, 'fix-hash-' || p_id::text, right(p_id::text, 8), p_status,
    'delivery', 'cash', 1000, 1000, p_name, '{"street":"Rua Sintetica"}'::jsonb, 'portao azul'
  from pedidos.menu_versions mv
  where mv.restaurant_id = p_store and mv.status = 'published'
  limit 1;
$$;

insert into pedidos.tenants (id, name, slug) values
  ('f0000000-0000-4000-8000-00000000000a', 'Fix A', 'fix-a'),
  ('f0000000-0000-4000-8000-00000000000b', 'Fix B', 'fix-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('f1000000-0000-4000-8000-00000000000a', 'f0000000-0000-4000-8000-00000000000a', 'Fix Loja A', 'fix-loja-a'),
  ('f1000000-0000-4000-8000-00000000000b', 'f0000000-0000-4000-8000-00000000000b', 'Fix Loja B', 'fix-loja-b');
insert into pedidos.memberships (id, tenant_id, restaurant_id, user_id, role) values
  ('f2000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-00000000000a', 'f1000000-0000-4000-8000-00000000000a', 'f9000000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('f2000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-00000000000b', 'f1000000-0000-4000-8000-00000000000b', 'f9000000-0000-4000-8000-000000000002', 'merchant_owner'),
  ('f2000000-0000-4000-8000-000000000003', 'f0000000-0000-4000-8000-00000000000a', 'f1000000-0000-4000-8000-00000000000a', 'f9000000-0000-4000-8000-000000000003', 'courier'),
  ('f2000000-0000-4000-8000-000000000004', 'f0000000-0000-4000-8000-00000000000a', 'f1000000-0000-4000-8000-00000000000a', 'f9000000-0000-4000-8000-000000000004', 'courier');
insert into pedidos.couriers (id, tenant_id, restaurant_id, display_name, membership_id) values
  ('f3000000-0000-4000-8000-000000000003', 'f0000000-0000-4000-8000-00000000000a', 'f1000000-0000-4000-8000-00000000000a', 'Moto Um', 'f2000000-0000-4000-8000-000000000003'),
  ('f3000000-0000-4000-8000-000000000004', 'f0000000-0000-4000-8000-00000000000a', 'f1000000-0000-4000-8000-00000000000a', 'Moto Dois', 'f2000000-0000-4000-8000-000000000004');

set local role service_role;
select pedidos.mobipedidos_publish_menu('f1000000-0000-4000-8000-00000000000a',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X", "price_cents": 1000}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('f1000000-0000-4000-8000-00000000000b',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X", "price_cents": 1000}]}]}'::jsonb);
reset role;

-- ---------------------------------------------------------------------------
-- 1. Posse do merchant.
-- ---------------------------------------------------------------------------
do $$
declare
  c_a constant uuid := 'f1000000-0000-4000-8000-00000000000a';
  c_b constant uuid := 'f1000000-0000-4000-8000-00000000000b';
  c_owner_a constant uuid := 'f9000000-0000-4000-8000-000000000001';
  c_owner_b constant uuid := 'f9000000-0000-4000-8000-000000000002';
  v jsonb;
  v_id uuid;
begin
  update pedidos_private.runtime_flags set enabled = true where key in ('channels_connect_enabled', 'channels_ingest_enabled');

  perform pg_temp.as_user(c_owner_a);
  v := pedidos.mobipedidos_channel_connect(c_a, 'ifood', 'merchant-da-loja-b');
  perform pg_temp.as_admin();
  v_id := (v ->> 'id')::uuid;
  perform pg_temp.ok(v ->> 'status' = 'pending_approval', 'conexão nova nasce pendente');
  perform pg_temp.ok(
    (pedidos.mobipedidos_channel_list_connections('ifood') @> jsonb_build_array(jsonb_build_object('connection_id', v_id))) is false,
    'pendente não entra em polling');
  perform pg_temp.expect_error(format($f$select pedidos.mobipedidos_channel_receive_event(%L, %L::jsonb)$f$, v_id,
    '{"external_event_id":"e-1","event_type":"order.placed"}'), 'MP-CHANNEL-404-CONNECTION');
  perform pg_temp.expect_error(format($f$select pedidos.mobipedidos_channel_resolve_connection('ifood', %L)$f$, 'merchant-da-loja-b'),
    'MP-CHANNEL-404-CONNECTION');

  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_channel_approve_connection(uuid, text)', 'EXECUTE')
    and has_function_privilege('service_role', 'pedidos.mobipedidos_channel_approve_connection(uuid, text)', 'EXECUTE'),
    'lojista não aprova a própria conexão');
  perform pg_temp.expect_error(format($f$select pedidos.mobipedidos_channel_approve_connection(%L, '  ')$f$, v_id), 'MP-CHANNEL-400-EVIDENCE');
  v := pedidos.mobipedidos_channel_approve_connection(v_id, 'chamado 1234');
  perform pg_temp.ok(v ->> 'status' = 'sandbox', 'aprovada vai para sandbox, nunca para active');
  perform pg_temp.ok(pedidos.mobipedidos_channel_list_connections('ifood') @> jsonb_build_array(jsonb_build_object('connection_id', v_id)),
    'aprovada entra em polling');
  perform pg_temp.expect_error(format($f$select pedidos.mobipedidos_channel_approve_connection(%L, 'de novo')$f$, v_id), 'MP-CHANNEL-404-CONNECTION');

  perform pg_temp.as_user(c_owner_a);
  v := pedidos.mobipedidos_channel_connect(c_a, 'ifood', 'merchant-da-loja-b');
  perform pg_temp.ok(v ->> 'status' = 'sandbox', 'repetir o mesmo merchant não muda o estado');
  v := pedidos.mobipedidos_channel_connect(c_a, 'ifood', 'merchant-outro');
  perform pg_temp.ok(v ->> 'status' = 'pending_approval', 'trocar merchant perde a aprovação');
  perform pg_temp.as_admin();

  update pedidos.channel_connections set status = 'active' where id = v_id;
  perform pg_temp.as_user(c_owner_a);
  perform pg_temp.expect_error(format($f$select pedidos.mobipedidos_channel_connect(%L, 'ifood', 'merchant-terceiro')$f$, c_a),
    'MP-CHANNEL-409-ACTIVE_CONNECTION');
  perform pg_temp.as_admin();
  perform pg_temp.ok((select external_merchant_id = 'merchant-outro' and status = 'active' from pedidos.channel_connections where id = v_id),
    'conexão ativa segue no merchant aprovado');

  perform pg_temp.as_user(c_owner_b);
  perform pg_temp.expect_error(format($f$select pedidos.mobipedidos_channel_connect(%L, 'ifood', 'merchant-outro')$f$, c_b),
    'MP-CHANNEL-409-MERCHANT_TAKEN');
  perform pg_temp.as_admin();
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. client_id único entre lojas.
-- ---------------------------------------------------------------------------
do $$
declare
  c_a constant uuid := 'f1000000-0000-4000-8000-00000000000a';
  c_b constant uuid := 'f1000000-0000-4000-8000-00000000000b';
begin
  perform pg_temp.as_service();
  perform pedidos.od_service_put_credentials(c_a, 'cid-compartilhado', 'k-k-k-k-k-k');
  perform pedidos.od_service_put_credentials(c_a, 'cid-compartilhado', 'k-k-k-k-k-k');
  perform pg_temp.expect_error(format($f$select pedidos.od_service_put_credentials(%L, 'cid-compartilhado', 'k-k-k-k-k-k')$f$, c_b),
    'MP-DELIVERY-409-CLIENT_ID_TAKEN');
  perform pedidos.od_service_put_credentials(c_b, 'cid-proprio', 'k-k-k-k-k-k');
  perform pg_temp.ok(pedidos.od_service_get_credentials(c_b) ->> 'client_id' = 'cid-proprio', 'a recusa não sujou o cofre da loja B');
  perform pg_temp.as_admin();
  perform pg_temp.ok((select count(*) = 2 and bool_and(client_id_hash !~ 'cid') from pedidos_private.delivery_client_id_owners),
    'só o hash fica na tabela');
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Cotação presa ao endereço cotado.
-- ---------------------------------------------------------------------------
do $$
declare
  c_a constant uuid := 'f1000000-0000-4000-8000-00000000000a';
  c_tenant constant uuid := 'f0000000-0000-4000-8000-00000000000a';
  c_addr constant jsonb := '{"postal_code":"50030-000","street":"Rua B","number":"99","neighborhood":"Boa Vista","city":"Recife","state":"PE"}';
  v_q uuid;
  v_blank uuid;
begin
  insert into pedidos.delivery_profiles (restaurant_id, tenant_id, enabled) values (c_a, c_tenant, true);
  update pedidos_private.runtime_flags set enabled = true where key = 'od_logistics_enabled';
  perform pg_temp.as_service();
  v_q := (pedidos.od_service_store_quote(c_a, c_addr, 500, 30, 'CAR', 300) ->> 'delivery_quote_id')::uuid;
  v_blank := (pedidos.od_service_store_quote(c_a, c_addr || '{"neighborhood":""}', 500, 30, 'CAR', 300) ->> 'delivery_quote_id')::uuid;
  perform pg_temp.as_admin();

  perform pg_temp.ok(pedidos_private.mobipedidos_resolve_delivery_fee(c_a, 900, jsonb_build_object('delivery_quote_id', v_q,
    'delivery', jsonb_build_object('address', c_addr || '{"postal_code":"50030000","street":"  RUA   b ","state":"pe","complement":"ap 2"}'))) = 500,
    'mesmo endereço, escrita diferente e complemento novo: vale a cotação');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 900, %L::jsonb)$f$, c_a,
    jsonb_build_object('delivery_quote_id', v_q, 'delivery', jsonb_build_object('address', c_addr || '{"street":"Rua Longe"}'))::text),
    'MP-DELIVERY-409-QUOTE_INVALID');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 900, %L::jsonb)$f$, c_a,
    jsonb_build_object('delivery_quote_id', v_q, 'delivery', jsonb_build_object('address', c_addr || '{"city":"Olinda"}'))::text),
    'MP-DELIVERY-409-QUOTE_INVALID');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 900, %L::jsonb)$f$, c_a,
    jsonb_build_object('delivery_quote_id', v_q, 'delivery', jsonb_build_object('address', c_addr || '{"neighborhood":"Outro"}'))::text),
    'MP-DELIVERY-409-QUOTE_INVALID');
  perform pg_temp.ok(pedidos_private.mobipedidos_resolve_delivery_fee(c_a, 900, jsonb_build_object('delivery_quote_id', v_blank,
    'delivery', jsonb_build_object('address', c_addr))) = 500, 'cotação sem bairro aceita o bairro preenchido depois');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 900, %L::jsonb)$f$, c_a,
    jsonb_build_object('delivery_quote_id', v_blank, 'delivery', jsonb_build_object('address', c_addr || '{"street":"Rua Longe"}'))::text),
    'MP-DELIVERY-409-QUOTE_INVALID');
  perform pg_temp.ok(to_regprocedure('pedidos.od_service_store_quote(uuid, text, text, bigint, integer, text, integer)') is null,
    'a assinatura antiga, de hash fraco, saiu');
end;
$$;

-- ---------------------------------------------------------------------------
-- 3 e 5. Limpeza com todas as flags desligadas.
-- ---------------------------------------------------------------------------
do $$
declare
  c_a constant uuid := 'f1000000-0000-4000-8000-00000000000a';
  c_tenant constant uuid := 'f0000000-0000-4000-8000-00000000000a';
  c_old constant uuid := 'f4000000-0000-4000-8000-000000000001';
  c_live constant uuid := 'f4000000-0000-4000-8000-000000000002';
  v jsonb;
begin
  update pedidos_private.runtime_flags set enabled = false
  where key in ('od_logistics_enabled', 'channels_ingest_enabled', 'channels_connect_enabled');
  perform pg_temp.new_order(c_old, c_a, c_tenant, null);
  perform pg_temp.new_order(c_live, c_a, c_tenant, null);
  insert into pedidos_private.order_contacts (order_id, tenant_id, restaurant_id, phone, expires_at) values
    (c_old, c_tenant, c_a, '81999990001', now() - interval '1 minute'),
    (c_live, c_tenant, c_a, '81999990002', now() + interval '1 hour');
  insert into pedidos_private.channel_order_contacts (order_id, tenant_id, restaurant_id, channel_code, phone, purge_after) values
    (c_old, c_tenant, c_a, 'ifood', '81999990001', now() - interval '1 minute'),
    (c_live, c_tenant, c_a, 'ifood', '81999990002', now() + interval '1 hour');
  delete from pedidos.delivery_quotes where restaurant_id = c_a;
  insert into pedidos.delivery_quotes (tenant_id, restaurant_id, address_hash, fee_cents, expires_at, consumed_order_id) values
    (c_tenant, c_a, repeat('a', 64), 1, now() - interval '2 hours', null),
    (c_tenant, c_a, repeat('b', 64), 1, now() - interval '2 hours', c_old),
    (c_tenant, c_a, repeat('c', 64), 1, now() + interval '2 hours', null);

  v := pedidos_private.mobipedidos_purge_transient_data();
  perform pg_temp.ok((v ->> 'order_contacts')::int = 1 and (v ->> 'channel_contacts')::int = 1 and (v ->> 'quotes')::int = 1,
    format('limpeza roda com a flag desligada: %s', v));
  perform pg_temp.ok((select count(*) = 1 from pedidos_private.order_contacts where order_id = c_live), 'contato dentro do prazo fica');
  perform pg_temp.ok((select count(*) = 1 from pedidos_private.channel_order_contacts where order_id = c_live), 'contato de canal dentro do prazo fica');
  perform pg_temp.ok((select count(*) = 2 from pedidos.delivery_quotes where restaurant_id = c_a), 'fica a cotação usada e a válida');

  perform pg_temp.expect_error($q$select pedidos_private.mobipedidos_schedule_purge()$q$,
    'pg_cron não está ligado neste projeto (Database > Extensions)');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_purge_transient_data()', 'EXECUTE')
    and not has_function_privilege('service_role', 'pedidos_private.mobipedidos_schedule_purge(text)', 'EXECUTE'),
    'limpeza e agendamento fora da API');
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Exclusão e retenção.
-- ---------------------------------------------------------------------------
do $$
declare
  c_a constant uuid := 'f1000000-0000-4000-8000-00000000000a';
  c_b constant uuid := 'f1000000-0000-4000-8000-00000000000b';
  c_ta constant uuid := 'f0000000-0000-4000-8000-00000000000a';
  c_tb constant uuid := 'f0000000-0000-4000-8000-00000000000b';
  c_owner_a constant uuid := 'f9000000-0000-4000-8000-000000000001';
  c_owner_b constant uuid := 'f9000000-0000-4000-8000-000000000002';
  c_no_customer constant uuid := 'f4000000-0000-4000-8000-000000000010';
  c_first constant uuid := 'f4000000-0000-4000-8000-000000000011';
  c_second constant uuid := 'f4000000-0000-4000-8000-000000000012';
  c_other_store constant uuid := 'f4000000-0000-4000-8000-000000000013';
  c_contact_only constant uuid := 'f4000000-0000-4000-8000-000000000014';
  c_old constant uuid := 'f4000000-0000-4000-8000-000000000015';
  c_cust1 constant uuid := 'f5000000-0000-4000-8000-000000000001';
  c_cust2 constant uuid := 'f5000000-0000-4000-8000-000000000002';
  c_cust3 constant uuid := 'f5000000-0000-4000-8000-000000000003';
  c_phone constant text := '81988887777';
  v_product uuid;
  v jsonb;
  v_hash text;
begin
  insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4) values
    (c_cust1, c_ta, c_a, 'Maria Sintetica', '7777'),
    (c_cust2, c_ta, c_a, 'Maria Sintetica', '7777'),
    (c_cust3, c_tb, c_b, 'Maria Sintetica', '7777');
  perform pg_temp.new_order(c_no_customer, c_a, c_ta, null);
  perform pg_temp.new_order(c_first, c_a, c_ta, c_cust1);
  perform pg_temp.new_order(c_second, c_a, c_ta, c_cust2);
  perform pg_temp.new_order(c_other_store, c_b, c_tb, c_cust3);
  perform pg_temp.new_order(c_contact_only, c_a, c_ta, null);

  select p.id into v_product from pedidos.products p where p.restaurant_id = c_a limit 1;
  insert into pedidos.order_items (tenant_id, restaurant_id, order_id, product_id, product_name, quantity, unit_price_cents, total_price_cents, notes) values
    (c_ta, c_a, c_no_customer, v_product, 'X', 1, 1000, 1000, 'sem cebola, alergia da Maria'),
    (c_ta, c_a, c_first, v_product, 'X', 1, 1000, 1000, 'entregar para a Maria');
  insert into pedidos_private.order_contacts (order_id, tenant_id, restaurant_id, phone, expires_at) values
    (c_no_customer, c_ta, c_a, '81977776666', now() + interval '1 hour'),
    (c_first, c_ta, c_a, c_phone, now() + interval '1 hour'),
    (c_contact_only, c_ta, c_a, c_phone, now() + interval '1 hour'),
    (c_other_store, c_tb, c_b, c_phone, now() + interval '1 hour');

  -- O hash nasce no pedido, por loja: o mesmo telefone não liga lojas diferentes.
  perform pedidos_private.mobipedidos_after_order_created(c_first, jsonb_build_object('consumer', jsonb_build_object('phone', '(81) 98888-7777')));
  perform pedidos_private.mobipedidos_after_order_created(c_second, jsonb_build_object('consumer', jsonb_build_object('phone', c_phone)));
  perform pedidos_private.mobipedidos_after_order_created(c_other_store, jsonb_build_object('consumer', jsonb_build_object('phone', c_phone)));
  select phone_hash into v_hash from pedidos.customers where id = c_cust1;
  perform pg_temp.ok(v_hash ~ '^[0-9a-f]{64}$' and v_hash = (select phone_hash from pedidos.customers where id = c_cust2), 'mesmo telefone, mesmo hash na loja');
  perform pg_temp.ok(v_hash <> (select phone_hash from pedidos.customers where id = c_cust3), 'hash não cruza lojas');

  -- Pedido sem customer_id.
  perform pg_temp.as_user(c_owner_a);
  v := pedidos.mobipedidos_erase_customer_data(c_a, c_no_customer);
  perform pg_temp.as_admin();
  perform pg_temp.ok((v ->> 'orders')::int = 1, 'pedido sem cliente é anonimizado');
  perform pg_temp.ok((select customer_display_name = 'Cliente removido' and notes is null and delivery_address = '{"anonymized":true}'::jsonb
    from pedidos.orders where id = c_no_customer), 'nome, observação e endereço saem');
  perform pg_temp.ok((select count(*) = 0 from pedidos.order_items where order_id = c_no_customer and notes is not null), 'observação do item sai');
  perform pg_temp.ok((select count(*) = 0 from pedidos_private.order_contacts where order_id = c_no_customer), 'telefone completo sai');

  -- Outra loja não exclui, e telefone de outra loja não alcança pedido alheio.
  perform pg_temp.as_user(c_owner_b);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_erase_customer_by_phone(%L, %L)', c_a, c_phone), 'MP-PRIVACY-403-FORBIDDEN');
  perform pg_temp.as_admin();

  -- Pedido aberto bloqueia.
  update pedidos.orders set status = 'preparing' where id = c_second;
  perform pg_temp.as_user(c_owner_a);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_erase_customer_by_phone(%L, %L)', c_a, c_phone), 'MP-PRIVACY-409-OPEN_ORDER');
  perform pg_temp.as_admin();
  update pedidos.orders set status = 'completed' where id = c_second;

  perform pg_temp.as_user(c_owner_a);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_erase_customer_by_phone(%L, %L)', c_a, '123'), 'MP-PRIVACY-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_erase_customer_by_phone(%L, %L)', c_a, '81900000000'), 'MP-PRIVACY-404-ORDER');
  v := pedidos.mobipedidos_erase_customer_by_phone(c_a, '(81) 98888-7777');
  perform pg_temp.as_admin();
  perform pg_temp.ok((v ->> 'orders')::int = 3, format('telefone alcança os dois clientes e o contato: %s', v));
  perform pg_temp.ok((select bool_and(customer_display_name = 'Cliente removido') from pedidos.orders where id in (c_first, c_second, c_contact_only)),
    'todos os pedidos do telefone anonimizados');
  perform pg_temp.ok((select bool_and(phone_hash is null and phone_last4 is null) from pedidos.customers where id in (c_cust1, c_cust2)), 'hash e final do telefone saem');
  perform pg_temp.ok((select count(*) = 0 from pedidos_private.order_contacts where order_id in (c_first, c_contact_only)), 'contato do telefone sai');
  perform pg_temp.ok((select customer_display_name = 'Maria Sintetica' from pedidos.orders where id = c_other_store), 'pedido da outra loja não muda');
  perform pg_temp.ok((select count(*) = 1 from pedidos_private.order_contacts where order_id = c_other_store), 'contato da outra loja não muda');
  perform pg_temp.ok((select phone_hash is not null from pedidos.customers where id = c_cust3), 'cliente da outra loja não muda');

  -- Exclusão pelo hash.
  v_hash := (select phone_hash from pedidos.customers where id = c_cust3);
  perform pg_temp.as_user(c_owner_b);
  v := pedidos.mobipedidos_erase_customer_by_phone(c_b, null, v_hash);
  perform pg_temp.as_admin();
  perform pg_temp.ok((select customer_display_name = 'Cliente removido' from pedidos.orders where id = c_other_store), 'exclusão por hash');
  perform pg_temp.ok((select count(*) = 0 from pedidos_private.audit_log where after_data::text ~ c_phone), 'auditoria sem telefone');

  -- Retenção alcança pedido sem cliente.
  perform pg_temp.new_order(c_old, c_a, c_ta, null);
  update pedidos_private.runtime_flags set enabled = true, value = '{"days": 30}' where key = 'pii_retention';
  set local session_replication_role = replica;
  update pedidos.orders set updated_at = now() - interval '40 days' where id = c_old;
  set local session_replication_role = origin;
  v := pedidos.mobipedidos_pii_retention_run(10);
  perform pg_temp.ok((v ->> 'orders')::int = 1, format('retenção alcança pedido sem cliente: %s', v));
  perform pg_temp.ok((select customer_display_name = 'Cliente removido' from pedidos.orders where id = c_old), 'pedido antigo anonimizado');
  perform pg_temp.ok((pedidos.mobipedidos_pii_retention_run(10) ->> 'orders')::int = 0, 'segunda rodada é idempotente');
  update pedidos_private.runtime_flags set enabled = false, value = '{"days": null}' where key = 'pii_retention';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Telefone só para o entregador do pedido, enquanto entrega.
-- ---------------------------------------------------------------------------
do $$
declare
  c_a constant uuid := 'f1000000-0000-4000-8000-00000000000a';
  c_ta constant uuid := 'f0000000-0000-4000-8000-00000000000a';
  c_owner constant uuid := 'f9000000-0000-4000-8000-000000000001';
  c_owner_b constant uuid := 'f9000000-0000-4000-8000-000000000002';
  c_courier constant uuid := 'f9000000-0000-4000-8000-000000000003';
  c_other_courier constant uuid := 'f9000000-0000-4000-8000-000000000004';
  c_order constant uuid := 'f4000000-0000-4000-8000-000000000020';
  v jsonb;
begin
  perform pg_temp.new_order(c_order, c_a, c_ta, null, 'Maria Sintetica', 'out_for_delivery');
  insert into pedidos_private.channel_order_contacts (order_id, tenant_id, restaurant_id, channel_code, phone, purge_after)
  values (c_order, c_ta, c_a, 'ifood', '81966665555', now() + interval '1 hour');
  insert into pedidos.deliveries (tenant_id, restaurant_id, order_id, courier_id, status)
  values (c_ta, c_a, c_order, 'f3000000-0000-4000-8000-000000000003', 'assigned');

  perform pg_temp.as_user(c_other_courier);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_channel_order_contact(%L)', c_order), 'MP-CHANNEL-404-CONTACT');
  perform pg_temp.as_user(c_courier);
  v := pedidos.mobipedidos_channel_order_contact(c_order);
  perform pg_temp.ok(v ->> 'phone' = '81966665555', 'entregador do pedido lê o telefone');
  perform pg_temp.as_user(c_owner);
  v := pedidos.mobipedidos_channel_order_contact(c_order);
  perform pg_temp.ok(v ->> 'phone' = '81966665555', 'dono da loja segue lendo');
  perform pg_temp.as_user(c_owner_b);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_channel_order_contact(%L)', c_order), 'MP-CHANNEL-403-FORBIDDEN');
  perform pg_temp.as_admin();

  update pedidos.deliveries set status = 'delivered', delivered_at = now() where order_id = c_order;
  perform pg_temp.as_user(c_courier);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_channel_order_contact(%L)', c_order), 'MP-CHANNEL-404-CONTACT');
  perform pg_temp.as_admin();

  update pedidos.deliveries set status = 'in_transit', delivered_at = null where order_id = c_order;
  update pedidos.orders set status = 'cancelled' where id = c_order;
  perform pg_temp.as_user(c_courier);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_channel_order_contact(%L)', c_order), 'MP-CHANNEL-404-CONTACT');
  perform pg_temp.as_admin();
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. tracking_url.
-- ---------------------------------------------------------------------------
do $$
declare
  c_a constant uuid := 'f1000000-0000-4000-8000-00000000000a';
  c_ta constant uuid := 'f0000000-0000-4000-8000-00000000000a';
  c_order constant uuid := 'f4000000-0000-4000-8000-000000000030';
  v_dispatch uuid;
  v_good constant text := 'https://rastreio.exemplo.test/entrega/1?x=2#mapa';
begin
  perform pg_temp.new_order(c_order, c_a, c_ta, null, 'Maria Sintetica', 'ready');
  insert into pedidos.delivery_dispatches (tenant_id, restaurant_id, order_id, attempt_no, state, tracking_url)
  values (c_ta, c_a, c_order, 1, 'pending', 'javascript:alert(1)') returning id into v_dispatch;
  perform pg_temp.ok((select tracking_url is null from pedidos.delivery_dispatches where id = v_dispatch), 'insert descarta URL ruim');

  -- O evento vale; só a URL é descartada.
  perform pg_temp.as_service();
  perform pedidos.od_service_apply_event(c_a, 'fix-event-00000001', jsonb_build_object(
    'orderId', c_order, 'deliveryId', 'ext-1', 'externalTrackingURL', 'javascript:alert(document.domain)',
    'event', jsonb_build_object('type', 'ACCEPTED', 'datetime', now())));
  perform pg_temp.as_admin();
  perform pg_temp.ok((select state = 'accepted' and tracking_url is null from pedidos.delivery_dispatches where id = v_dispatch),
    'evento aplicado sem gravar javascript:');

  perform pg_temp.as_service();
  perform pedidos.od_service_apply_event(c_a, 'fix-event-00000002', jsonb_build_object(
    'orderId', c_order, 'deliveryId', 'ext-1', 'externalTrackingURL', v_good,
    'event', jsonb_build_object('type', 'PICKUP_ONGOING', 'datetime', now())));
  perform pg_temp.as_admin();
  perform pg_temp.ok((select tracking_url = v_good from pedidos.delivery_dispatches where id = v_dispatch), 'https:// é gravado');

  update pedidos.delivery_dispatches set tracking_url = 'http://rastreio.exemplo.test/1' where id = v_dispatch;
  perform pg_temp.ok((select tracking_url = v_good from pedidos.delivery_dispatches where id = v_dispatch), 'http:// mantém a última boa');
  update pedidos.delivery_dispatches set tracking_url = 'https://a.test/"><script>' where id = v_dispatch;
  perform pg_temp.ok((select tracking_url = v_good from pedidos.delivery_dispatches where id = v_dispatch), 'aspas e tags são recusadas');
  perform pg_temp.ok(not pedidos_private.od_is_safe_tracking_url('https://usuario@a.test/')
    and not pedidos_private.od_is_safe_tracking_url('data:text/html,x')
    and not pedidos_private.od_is_safe_tracking_url('HTTPS://a.test')
    and pedidos_private.od_is_safe_tracking_url('https://a.test:8443/x'), 'regra da URL');
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. Fingerprint do erro do SPA.
-- ---------------------------------------------------------------------------
do $$
declare
  v jsonb;
begin
  v := pedidos.mobipedidos_log_client_error('fix-boom', 'stack-1', '/ops', 'window', 'rel-1');
  perform pg_temp.ok((v ->> 'logged')::boolean, 'primeiro erro grava');
  v := pedidos.mobipedidos_log_client_error('fix-boom', 'stack-1', '/ops', 'window', 'rel-1');
  perform pg_temp.ok((v ->> 'deduplicated')::boolean, 'repetição exata deduplica');
  v := pedidos.mobipedidos_log_client_error('fix-boom', 'stack-1', '/ops', 'window', 'rel-2');
  perform pg_temp.ok((v ->> 'logged')::boolean, 'release novo não some na deduplicação');
  v := pedidos.mobipedidos_log_client_error('fix-boom', 'stack-2', '/ops', 'window', 'rel-1');
  perform pg_temp.ok((v ->> 'logged')::boolean, 'stack nova não some na deduplicação');
end;
$$;

select pass('Revisão de segurança: canal, credencial, cotação, limpeza, exclusão, contato, rastreio e erro do SPA');
select * from finish();
rollback;
