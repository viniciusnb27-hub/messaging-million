-- MobiPedidos E1: capabilities, token HMAC, recibo sem token, perfil, store-media, relatórios e
-- limite com Pix. Dados sintéticos, tudo em rollback. Nunca rodar em projeto remoto.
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
  execute 'reset role';
  if p_user is null then
    perform set_config('request.jwt.claims', '', true);
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
    execute 'set local role authenticated';
  end if;
end;
$$;

create or replace function pg_temp.order_payload(p_restaurant uuid) returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', mv.id,
    'order_type', 'pickup',
    'payment_method', 'pix',
    'consumer', jsonb_build_object('name', 'Cliente Sintetico', 'phone', '(11) 98765-4321'),
    'notes', null,
    'items', jsonb_build_array(jsonb_build_object(
      'product_id', p.id, 'quantity', 1, 'notes', null, 'modifiers', '[]'::jsonb)))
  from pedidos.menu_versions mv
  join pedidos.products p on p.menu_version_id = mv.id
  where mv.restaurant_id = p_restaurant and mv.status = 'published'
  limit 1;
$$;

-- Pedido gravado direto, para os estados que só o Pix e os canais produzem.
create or replace function pg_temp.raw_order(
  p_restaurant uuid,
  p_number text,
  p_status pedidos.order_status,
  p_payment_status pedidos.payment_status,
  p_expires timestamptz,
  p_channel text default 'own_site'
) returns uuid
language plpgsql as $$
declare
  v_id uuid := gen_random_uuid();
begin
  insert into pedidos.orders (
    id, tenant_id, restaurant_id, menu_version_id, tracking_token_hash, order_number,
    status, order_type, payment_method, payment_status, subtotal_cents, total_cents,
    customer_display_name, payment_expires_at, channel)
  select v_id, r.tenant_id, r.id, mv.id, md5('e1-' || p_number), p_number,
    p_status, 'pickup', 'online', p_payment_status, 5000, 5000,
    'Cliente Sintetico', p_expires, p_channel
  from pedidos.restaurants r
  join pedidos.menu_versions mv on mv.restaurant_id = r.id and mv.status = 'published'
  where r.id = p_restaurant;
  return v_id;
end;
$$;

insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('e1900000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'e1-perfil@example.test', now(), now()),
  ('e1900000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'e1-central@example.test', now(), now());
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
insert into public.profiles (id, name, active, central_user_id) values
  ('e1900000-0000-4000-8000-000000000001', 'Perfil E1', true, 'e1900000-0000-4000-8000-000000000002')
on conflict (id) do update set active = excluded.active, central_user_id = excluded.central_user_id;
select set_config('request.jwt.claims', '', true);

insert into pedidos.tenants (id, name, slug) values
  ('e1000000-0000-4000-8000-000000000001', 'E1 Tenant', 'e1-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('e1100000-0000-4000-8000-000000000001', 'e1000000-0000-4000-8000-000000000001', 'E1 Loja', 'e1-loja'),
  ('e1100000-0000-4000-8000-000000000002', 'e1000000-0000-4000-8000-000000000001', 'E1 Cota', 'e1-cota');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('e1100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb),
  ('e1100000-0000-4000-8000-000000000002', true, 0, 20, '{}'::jsonb);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('e1000000-0000-4000-8000-000000000001', 'e1100000-0000-4000-8000-000000000001', 'sub-e1-a', 'MOBIPEDIDOS', 'active'),
  ('e1000000-0000-4000-8000-000000000001', 'e1100000-0000-4000-8000-000000000002', 'sub-e1-b', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('e1000000-0000-4000-8000-000000000001', 'e1100000-0000-4000-8000-000000000001', 'e1900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('e1000000-0000-4000-8000-000000000001', 'e1100000-0000-4000-8000-000000000002', 'e1900000-0000-4000-8000-000000000003', 'merchant_owner');

set local role service_role;
select pedidos.mobipedidos_publish_menu('e1100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X", "price_cents": 1000}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('e1100000-0000-4000-8000-000000000002',
  '{"categories": [{"name": "Lanches", "products": [{"name": "Y", "price_cents": 1000}]}]}'::jsonb);
reset role;

-- Catálogo, token e recibo.
do $$
declare
  v_store constant uuid := 'e1100000-0000-4000-8000-000000000001';
  v_caps jsonb;
  v_receipt jsonb;
  v_replay jsonb;
  v_token text;
  v_key text;
begin
  select e.capabilities into v_caps from pedidos.entitlement_cache e where e.restaurant_id = v_store;
  perform pg_temp.ok(v_caps @> '{"plan_code": "FREE", "mobipedidos.pdv": true, "mobipedidos.cashier": true, "mobipedidos.kds": true, "mobipedidos.dispatch": true}'::jsonb,
    'loja nova nasce no Free com as 4 capabilities');
  perform pg_temp.ok((select count(*) from public.eva_product_plans pl
      join public.eva_products p on p.id = pl.product_id
      where p.code = 'MOBIPEDIDOS'
        and pl.metadata -> 'featureFlags' @> '{"mobipedidos.pdv": true, "mobipedidos.cashier": true, "mobipedidos.kds": true, "mobipedidos.dispatch": true}'::jsonb) = 3,
    'os três planos têm as 4 capabilities');
  perform pedidos.mobipedidos_apply_plan(v_store, 'COMPLETO');
  select e.capabilities into v_caps from pedidos.entitlement_cache e where e.restaurant_id = v_store;
  perform pg_temp.ok(v_caps ->> 'plan_code' = 'COMPLETO' and (v_caps ->> 'mobipedidos.kds')::boolean, 'troca de plano mantém capability');

  v_receipt := pedidos.mobipedidos_create_order('e1-loja', 'e1-key-token-000001', pg_temp.order_payload(v_store));
  v_token := v_receipt ->> 'tracking_token';
  perform pg_temp.ok(v_token ~ '^[A-Za-z0-9_-]{43}$', 'token base64url de 43 caracteres');
  perform pg_temp.ok(v_token = pedidos_private.mobipedidos_tracking_token((v_receipt ->> 'order_id')::uuid), 'token é o HMAC do pedido');
  perform pg_temp.ok((select o.tracking_token_hash from pedidos.orders o where o.id = (v_receipt ->> 'order_id')::uuid)
    = encode(extensions.digest(v_token, 'sha256'), 'hex'), 'pedido guarda só o sha256');

  select c.response_body::text into v_key from pedidos_private.command_idempotency c
  where c.restaurant_id = v_store and c.idempotency_key = 'e1-key-token-000001';
  perform pg_temp.ok(v_key is not null and position(v_token in v_key) = 0 and position('tracking_token' in v_key) = 0, 'recibo gravado sem o token');

  v_replay := pedidos.mobipedidos_create_order('e1-loja', 'e1-key-token-000001', pg_temp.order_payload(v_store));
  perform pg_temp.ok((v_replay ->> 'idempotent_replay')::boolean and v_replay ->> 'tracking_token' = v_token, 'replay devolve o mesmo token');
  perform pg_temp.ok(pedidos.mobipedidos_track_order(v_token) ->> 'order_number' = v_receipt ->> 'order_number', 'rastreio aceita o token');

  perform pg_temp.ok(pedidos_private.mobipedidos_with_tracking_token(jsonb_build_object(
      'idempotent_replay', true, 'order_id', gen_random_uuid())) -> 'tracking_token' = 'null'::jsonb,
    'replay de pedido antigo devolve token nulo, nunca um token errado');
  perform pg_temp.ok(not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname like 'pedidos%' and c.relname like '%secret%' and c.relkind = 'r'), 'nenhuma tabela de segredo no schema pedidos');
end;
$$;

-- Grants.
do $$
begin
  perform pg_temp.ok(has_function_privilege('service_role', 'pedidos.mobipedidos_create_order(text, text, jsonb)', 'execute')
    and not has_function_privilege('authenticated', 'pedidos.mobipedidos_create_order(text, text, jsonb)', 'execute')
    and not has_function_privilege('anon', 'pedidos.mobipedidos_create_order(text, text, jsonb)', 'execute'), 'checkout só por service_role');
  perform pg_temp.ok(has_function_privilege('service_role', 'pedidos.mobipedidos_public_storefront(text)', 'execute')
    and has_function_privilege('service_role', 'pedidos.mobipedidos_track_order(text)', 'execute'), 'a edge segue lendo vitrine e rastreio');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_create_order_core(text, text, jsonb)', 'execute')
    and not has_function_privilege('service_role', 'pedidos_private.mobipedidos_create_order_core(text, text, jsonb)', 'execute')
    and not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_pdv_create_order_core(uuid, text, jsonb)', 'execute')
    and not has_function_privilege('service_role', 'pedidos_private.mobipedidos_tracking_token(uuid)', 'execute'), 'núcleos e token fechados');
  perform pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_has_capability(uuid, text)', 'execute')
    and not has_function_privilege('anon', 'pedidos.mobipedidos_has_capability(uuid, text)', 'execute'), 'só membro logado pergunta capability');
end;
$$;

-- Gate de capability. O login central resolve para o perfil que está no membership.
do $$
declare
  v_store constant uuid := 'e1100000-0000-4000-8000-000000000001';
  v_central constant uuid := 'e1900000-0000-4000-8000-000000000002';
  v_outsider constant uuid := 'e1900000-0000-4000-8000-0000000000ff';
  v_all constant text := '{"plan_code": "COMPLETO", "mobipedidos.pdv": true, "mobipedidos.cashier": true, "mobipedidos.kds": true, "mobipedidos.dispatch": true}';
begin
  perform pg_temp.as_user(v_central);
  perform pg_temp.ok(pedidos.mobipedidos_has_capability(v_store, 'mobipedidos.kds'), 'membro por login central enxerga a capability');

  perform pg_temp.as_user(null);
  update pedidos.entitlement_cache set capabilities = '{"plan_code": "COMPLETO", "mobipedidos.pdv": false}' where restaurant_id = v_store;
  perform pg_temp.as_user(v_central);
  perform pg_temp.ok(not pedidos.mobipedidos_has_capability(v_store, 'mobipedidos.pdv'), 'false nega');
  perform pg_temp.ok(not pedidos.mobipedidos_has_capability(v_store, 'mobipedidos.kds'), 'chave ausente nega');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_pdv_create_order(%L, %L, %L::jsonb)',
    v_store, 'e1-key-pdv-00000001', '{}'), 'MP-PLAN-402-CAPABILITY');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_cashier_open_session(%L, %L, 0, %L)',
    v_store, 'principal', 'e1-key-caixa-000001'), 'MP-PLAN-402-CAPABILITY');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_courier(%L, %L, null, %L)',
    v_store, 'Moto', 'e1-key-moto-0000001'), 'MP-PLAN-402-CAPABILITY');

  -- Quem não é da loja recebe a resposta de sempre e nada sobre o plano.
  perform pg_temp.as_user(v_outsider);
  perform pg_temp.ok(not pedidos.mobipedidos_has_capability(v_store, 'mobipedidos.kds'), 'fora da loja não sabe');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_cashier_open_session(%L, %L, 0, %L)',
    v_store, 'principal', 'e1-key-caixa-000002'), 'MP-CASHIER-403-FORBIDDEN');

  perform pg_temp.as_user(null);
  update pedidos.entitlement_cache set capabilities = '{}' where restaurant_id = v_store;
  perform pg_temp.as_user(v_central);
  perform pg_temp.ok(pedidos.mobipedidos_has_capability(v_store, 'mobipedidos.kds'), 'capabilities vazio libera, como no MP');

  perform pg_temp.as_user(null);
  update pedidos.entitlement_cache set capabilities = v_all::jsonb where restaurant_id = v_store;
  perform pg_temp.as_user(v_central);
  perform pg_temp.ok((pedidos.mobipedidos_cashier_open_session(v_store, 'principal', 0, 'e1-key-caixa-000003') ->> 'status') = 'open',
    'com a capability o caixa abre pelo wrapper');
  perform pg_temp.as_user(null);
end;
$$;

-- Perfil da loja e store-media.
do $$
declare
  v_store constant uuid := 'e1100000-0000-4000-8000-000000000001';
  v_other constant uuid := 'e1100000-0000-4000-8000-000000000002';
  v_central constant uuid := 'e1900000-0000-4000-8000-000000000002';
  v_outsider constant uuid := 'e1900000-0000-4000-8000-0000000000ff';
  v_token text;
  v_denied boolean := false;
begin
  perform pg_temp.as_user(v_central);
  perform pedidos.mobipedidos_update_store_profile(v_store, jsonb_build_object(
    'logo_url', 'https://cdn.example.test/logo.png', 'description', 'Loja sintetica', 'whatsapp_phone', '(11) 98888-7777'));
  perform pg_temp.ok(pedidos.mobipedidos_get_store_profile(v_store) ->> 'whatsapp_phone' = '11988887777', 'telefone só com dígitos');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_profile(%L, %L::jsonb)', v_store, '{"logo_url": "http://inseguro.test/a.png"}'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_profile(%L, %L::jsonb)', v_store, '{"outro": "x"}'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.as_user(v_outsider);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_get_store_profile(%L)', v_store), 'MP-SETTINGS-403-FORBIDDEN');

  perform pg_temp.as_user(null);
  perform pg_temp.ok(pedidos.mobipedidos_public_storefront('e1-loja') #>> '{restaurant,logo_url}' = 'https://cdn.example.test/logo.png', 'vitrine mostra a logo');
  v_token := pedidos_private.mobipedidos_tracking_token((select o.id from pedidos.orders o where o.restaurant_id = v_store limit 1));
  perform pg_temp.ok(pedidos.mobipedidos_track_order(v_token) #>> '{restaurant,whatsapp_phone}' = '11988887777', 'rastreio mostra o WhatsApp da loja');
  perform pg_temp.ok(pedidos.mobipedidos_track_order(v_token) #>> '{restaurant,logo_url}' = 'https://cdn.example.test/logo.png', 'rastreio mostra a logo da loja');

  perform pg_temp.ok((select b.public and b.file_size_limit = 2097152 from storage.buckets b where b.id = 'store-media'), 'bucket público de 2 MB');
  perform pg_temp.ok((select count(*) from pg_policies p where p.schemaname = 'storage' and p.tablename = 'objects' and p.policyname like 'store_media_%') = 3, 'três policies');

  -- A policy roda como authenticated, que não tem USAGE em pedidos_private.
  perform pg_temp.as_user(v_central);
  insert into storage.objects (bucket_id, name) values ('store-media', v_store::text || '/logo.png');
  begin
    insert into storage.objects (bucket_id, name) values ('store-media', v_other::text || '/logo.png');
  exception when insufficient_privilege then
    v_denied := true;
  end;
  perform pg_temp.ok(v_denied, 'não escreve na pasta de outra loja');
  v_denied := false;
  begin
    insert into storage.objects (bucket_id, name) values ('store-media', 'sem-pasta.png');
  exception when insufficient_privilege then
    v_denied := true;
  end;
  perform pg_temp.ok(v_denied, 'não escreve fora de uma pasta de loja');
  perform pg_temp.as_user(null);
end;
$$;

-- Relatórios ignoram o que só existiu como cobrança Pix.
do $$
declare
  v_store constant uuid := 'e1100000-0000-4000-8000-000000000001';
  v_central constant uuid := 'e1900000-0000-4000-8000-000000000002';
  v_from constant timestamptz := now() - interval '1 day';
  v_to constant timestamptz := now() + interval '1 day';
  v_before jsonb;
  v_after jsonb;
  v_series_before jsonb;
  v_top_before jsonb;
  v_hist_before jsonb;
  v_hist jsonb;
  v_wait uuid;
  v_fail uuid;
  v_paid uuid;
begin
  perform pg_temp.as_user(v_central);
  v_before := pedidos.mobipedidos_report_summary(v_store, v_from, v_to);
  v_series_before := pedidos.mobipedidos_report_timeseries(v_store, v_from, v_to, 'day', 'America/Sao_Paulo');
  v_top_before := pedidos.mobipedidos_report_top_products(v_store, v_from, v_to, 10);
  v_hist_before := pedidos.mobipedidos_report_order_history(v_store, v_from, v_to);
  perform pg_temp.ok((v_before ->> 'orders')::int = 1 and (v_before ->> 'gross_cents')::bigint = 1000, 'base do relatório');

  perform pg_temp.as_user(null);
  v_wait := pg_temp.raw_order(v_store, 'R1', 'awaiting_payment', 'pending', now() + interval '10 minutes');
  v_fail := pg_temp.raw_order(v_store, 'R2', 'cancelled', 'failed', now() - interval '1 minute');
  insert into pedidos.order_items (tenant_id, restaurant_id, order_id, product_name, quantity, unit_price_cents, total_price_cents)
  select o.tenant_id, o.restaurant_id, o.id, 'So Cobranca', 1, 5000, 5000
  from pedidos.orders o where o.id in (v_wait, v_fail);

  perform pg_temp.as_user(v_central);
  v_after := pedidos.mobipedidos_report_summary(v_store, v_from, v_to);
  perform pg_temp.ok(v_after = v_before, 'resumo ignora Pix aberto e Pix expirado, inclusive em cancelados');
  perform pg_temp.ok(pedidos.mobipedidos_report_timeseries(v_store, v_from, v_to, 'day', 'America/Sao_Paulo') = v_series_before, 'série ignora os dois');
  perform pg_temp.ok(pedidos.mobipedidos_report_top_products(v_store, v_from, v_to, 10) = v_top_before, 'mais vendidos ignora os dois');
  v_hist := pedidos.mobipedidos_report_order_history(v_store, v_from, v_to);
  perform pg_temp.ok(v_hist = v_hist_before, 'histórico ignora os dois');

  -- Cancelado por outro motivo continua nos números de cancelados.
  perform pg_temp.as_user(null);
  v_paid := pg_temp.raw_order(v_store, 'R3', 'cancelled', 'pending', null);
  perform pg_temp.as_user(v_central);
  perform pg_temp.ok((pedidos.mobipedidos_report_summary(v_store, v_from, v_to) ->> 'cancelled_orders')::int
    = (v_before ->> 'cancelled_orders')::int + 1, 'cancelado de verdade conta em cancelados');
  perform pg_temp.as_user(null);
end;
$$;

-- Limite do Free com Pix.
do $$
declare
  v_store constant uuid := 'e1100000-0000-4000-8000-000000000002';
  v_owner constant uuid := 'e1900000-0000-4000-8000-000000000003';
  v_waiting uuid;
  v_account uuid;
begin
  update pedidos.entitlement_cache set limits = '{"orders_per_month": 2}' where restaurant_id = v_store;

  perform pg_temp.raw_order(v_store, 'L1', 'awaiting_payment', 'pending', now() - interval '1 minute');
  perform pg_temp.raw_order(v_store, 'L2', 'cancelled', 'failed', now() - interval '1 hour');
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 0, 'Pix vencido e Pix expirado não consomem o limite');

  v_waiting := pg_temp.raw_order(v_store, 'L3', 'awaiting_payment', 'pending', now() + interval '10 minutes');
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 0, 'Pix sem cobrança despachada não consome');

  insert into pedidos_private.store_payment_accounts (
    tenant_id, restaurant_id, gateway, environment, account_ref, legal_document, legal_name,
    api_key_vault_name, webhook_token_vault_name
  )
  select r.tenant_id, r.id, 'asaas', 'production', 'acc-e1-cota', '11111111000111', 'Loja LTDA', 'e1-key', 'e1-hook'
  from pedidos.restaurants r where r.id = v_store
  returning id into v_account;
  insert into pedidos_private.payment_charges (
    tenant_id, restaurant_id, order_id, account_id, gateway, environment, route, amount_cents, provider_charge_id
  )
  select o.tenant_id, o.restaurant_id, o.id, v_account, 'asaas', 'production', '{}'::jsonb, 1000, 'pay_e1_cota'
  from pedidos.orders o where o.id = v_waiting;
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 1, 'Pix despachado dentro do prazo consome');

  perform pedidos.mobipedidos_create_order('e1-cota', 'e1-key-cota-0000001', pg_temp.order_payload(v_store));
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)',
    'e1-cota', 'e1-key-cota-0000002', pg_temp.order_payload(v_store)), 'MP-ORDER-402-PLAN_LIMIT');

  -- Guarda de canal: pedido aceito no iFood entra acima do limite e conta no uso.
  perform pg_temp.raw_order(v_store, 'L4', 'new', 'pending', null, 'ifood');
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 3, 'pedido de canal entra e conta');

  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok((pedidos.mobipedidos_plan_usage(v_store) ->> 'orders_used')::int = 3, 'tela do lojista usa a mesma contagem');
  perform pg_temp.as_user(null);
end;
$$;

select pass('E1: capabilities, token, recibo, perfil, store-media, relatórios e limite');
select * from finish();
rollback;
