-- Gestão MobiPedidos (E3): onboarding, pendências, saúde por loja, gateway e Freemobi por loja,
-- mais os dois defeitos corrigidos em 20261110190000 (loja nova não é parada; plano só com entitlement ativo).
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
language sql as $$
  select set_config('request.jwt.claims',
    case when p_user is null then '' else jsonb_build_object('sub', p_user, 'role', 'authenticated')::text end,
    true);
$$;

insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('ac000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'gs-admin@example.test', now(), now()),
  ('ac000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'gs-seller@example.test', now(), now());
insert into public.profiles (id, name, active) values
  ('ac000000-0000-4000-8000-000000000001', 'Admin GS', true),
  ('ac000000-0000-4000-8000-000000000003', 'Vendedor GS', true)
on conflict (id) do update set active = excluded.active;
insert into public.user_roles (user_id, role) values
  ('ac000000-0000-4000-8000-000000000001', 'admin'),
  ('ac000000-0000-4000-8000-000000000003', 'seller')
on conflict do nothing;

-- Alfa: loja completa e nova (criada agora), com plano COMPLETO suspenso.
-- Beta: criada há 10 dias, sem cardápio, sem horário, sem zona.
-- Gama: loja com Freemobi configurado e despacho com falha.
insert into pedidos.tenants (id, name, slug) values
  ('ac100000-0000-4000-8000-000000000001', 'GS Tenant', 'gs-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug, status, is_active, created_at) values
  ('ac200000-0000-4000-8000-00000000000a', 'ac100000-0000-4000-8000-000000000001', 'Gestao Alfa', 'gs-alfa', 'active', true, now()),
  ('ac200000-0000-4000-8000-00000000000b', 'ac100000-0000-4000-8000-000000000001', 'Gestao Beta', 'gs-beta', 'active', true, now() - interval '10 days'),
  ('ac200000-0000-4000-8000-00000000000c', 'ac100000-0000-4000-8000-000000000001', 'Gestao Gama', 'gs-gama', 'active', true, now() - interval '10 days');
insert into pedidos.store_settings (restaurant_id, accepting_orders) values
  ('ac200000-0000-4000-8000-00000000000a', true),
  ('ac200000-0000-4000-8000-00000000000b', true),
  ('ac200000-0000-4000-8000-00000000000c', true);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status, capabilities, limits) values
  ('ac100000-0000-4000-8000-000000000001', 'ac200000-0000-4000-8000-00000000000a', 'sub-gs-a', 'MOBIPEDIDOS', 'suspended', '{"plan_code": "COMPLETO"}', '{}'),
  ('ac100000-0000-4000-8000-000000000001', 'ac200000-0000-4000-8000-00000000000c', 'sub-gs-c', 'MOBIPEDIDOS', 'active', '{"plan_code": "FREE"}', '{"orders_per_month": 50}');
insert into pedidos.eva_installations (tenant_id, restaurant_id, eva_customer_id, eva_unit_id) values
  ('ac100000-0000-4000-8000-000000000001', 'ac200000-0000-4000-8000-00000000000a',
   'ac300000-0000-4000-8000-000000000001', 'ac300000-0000-4000-8000-0000000000a1');
insert into pedidos.business_hours (restaurant_id, day_of_week, opens_at, closes_at, is_closed) values
  ('ac200000-0000-4000-8000-00000000000a', 1, '11:00', '23:00', false);
insert into pedidos.delivery_zones (restaurant_id, name, fee_cents, min_minutes, max_minutes, is_active) values
  ('ac200000-0000-4000-8000-00000000000a', 'Centro', 500, 20, 40, true);
insert into pedidos.menus (id, restaurant_id, name) values
  ('ac500000-0000-4000-8000-00000000000a', 'ac200000-0000-4000-8000-00000000000a', 'Principal'),
  ('ac500000-0000-4000-8000-00000000000c', 'ac200000-0000-4000-8000-00000000000c', 'Principal');
insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status, snapshot, published_at) values
  ('ac600000-0000-4000-8000-00000000000a', 'ac200000-0000-4000-8000-00000000000a', 'ac500000-0000-4000-8000-00000000000a', 1, 'published', '{}', now()),
  ('ac600000-0000-4000-8000-00000000000c', 'ac200000-0000-4000-8000-00000000000c', 'ac500000-0000-4000-8000-00000000000c', 1, 'published', '{}', now());

-- Um pedido real em Gama, com despacho Freemobi que falhou.
insert into pedidos.orders (
  id, tenant_id, restaurant_id, menu_version_id, tracking_token_hash, order_number,
  status, order_type, payment_method, subtotal_cents, total_cents, customer_display_name)
values (
  'ac900000-0000-4000-8000-00000000000c', 'ac100000-0000-4000-8000-000000000001',
  'ac200000-0000-4000-8000-00000000000c', 'ac600000-0000-4000-8000-00000000000c',
  md5('gs-gama-1'), '0001', 'new', 'pickup', 'pix', 1000, 1000, 'Cliente Sintetico PII');
insert into pedidos.delivery_profiles (restaurant_id, tenant_id, enabled, pickup_address, version) values
  ('ac200000-0000-4000-8000-00000000000c', 'ac100000-0000-4000-8000-000000000001', true,
   '{"street": "Rua Secreta da Coleta", "number": "123"}', 1);
insert into pedidos.delivery_dispatches (tenant_id, restaurant_id, order_id, attempt_no, state, error_code) values
  ('ac100000-0000-4000-8000-000000000001', 'ac200000-0000-4000-8000-00000000000c',
   'ac900000-0000-4000-8000-00000000000c', 1, 'request_failed', 'timeout');

do $$
declare
  v_admin constant uuid := 'ac000000-0000-4000-8000-000000000001';
  v_seller constant uuid := 'ac000000-0000-4000-8000-000000000003';
  v_alfa constant uuid := 'ac200000-0000-4000-8000-00000000000a';
  v_beta constant uuid := 'ac200000-0000-4000-8000-00000000000b';
  v_gama constant uuid := 'ac200000-0000-4000-8000-00000000000c';
  v_o jsonb;
  v_p jsonb;
  v_h jsonb;
  v_c jsonb;
  v_item jsonb;
begin
  -- Gate: quem não é admin nem c_level não lê nada.
  execute 'set local role authenticated';
  perform pg_temp.as_user(v_seller);
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_onboarding()', 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_pendencies()', 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_health_stores()', 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error(
    format('select public.eva_mobipedidos_backoffice_store_channels(%L)', v_alfa), 'MP-BACKOFFICE-403');

  perform pg_temp.as_user(v_admin);

  -- Implantação.
  v_o := public.eva_mobipedidos_backoffice_onboarding();
  perform pg_temp.ok((v_o ->> 'total_steps')::int = 7, 'onboarding: 7 etapas');
  select x into v_item from jsonb_array_elements(v_o -> 'items') x where x ->> 'restaurant_id' = v_alfa::text;
  perform pg_temp.ok((v_item -> 'steps' ->> 'provisioned')::boolean
    and (v_item -> 'steps' ->> 'menu_published')::boolean
    and (v_item -> 'steps' ->> 'hours')::boolean
    and (v_item -> 'steps' ->> 'zone')::boolean
    and not (v_item -> 'steps' ->> 'first_order')::boolean
    and (v_item ->> 'done')::int = 5
    and (v_item ->> 'ready')::boolean
    and v_item ->> 'next_step' = 'first_order', 'onboarding: Alfa pronta, falta o 1º pedido');
  select x into v_item from jsonb_array_elements(v_o -> 'items') x where x ->> 'restaurant_id' = v_beta::text;
  perform pg_temp.ok(not (v_item ->> 'ready')::boolean and v_item ->> 'next_step' = 'provisioned'
    and (v_item ->> 'done')::int = 1, 'onboarding: Beta só aceita pedidos');
  perform pg_temp.ok((v_o -> 'summary' ->> 'stores')::int >= 3 and (v_o -> 'summary' ->> 'ready')::int >= 1,
    'onboarding: resumo');
  perform pg_temp.ok(jsonb_array_length(public.eva_mobipedidos_backoffice_onboarding(1) -> 'items') = 1,
    'onboarding: limite');

  -- Defeitos da visão geral: loja nova (Alfa) e plano suspenso.
  select x into v_item from jsonb_array_elements(public.eva_mobipedidos_backoffice_stores() -> 'items') x
  where x ->> 'restaurant_id' = v_alfa::text;
  perform pg_temp.ok(v_item -> 'plan_code' = 'null'::jsonb, 'plano: suspenso não aparece como COMPLETO');
  perform pg_temp.ok(not exists (
    select 1 from jsonb_array_elements(
      public.eva_mobipedidos_backoffice_stores(null, 'idle_7d') -> 'items') x
    where x ->> 'restaurant_id' = v_alfa::text), 'parada: loja nova não é parada');
  perform pg_temp.ok(exists (
    select 1 from jsonb_array_elements(
      public.eva_mobipedidos_backoffice_stores(null, 'idle_7d') -> 'items') x
    where x ->> 'restaurant_id' = v_beta::text), 'parada: Beta com 10 dias é parada');

  -- Pendências: Beta sem cardápio, Gama com despacho falho.
  v_p := public.eva_mobipedidos_backoffice_pendencies();
  perform pg_temp.ok(exists (
    select 1 from jsonb_array_elements(v_p -> 'items') x
    where x ->> 'restaurant_id' = v_beta::text and x ->> 'kind' = 'no_menu' and x ->> 'severity' = 'warning'),
    'pendências: Beta sem cardápio');
  perform pg_temp.ok(exists (
    select 1 from jsonb_array_elements(v_p -> 'items') x
    where x ->> 'restaurant_id' = v_gama::text and x ->> 'kind' = 'delivery_request_failed'),
    'pendências: Gama com despacho falho');
  perform pg_temp.ok(not exists (
    select 1 from jsonb_array_elements(v_p -> 'items') x
    where x ->> 'restaurant_id' = v_alfa::text and x ->> 'kind' = 'no_menu'),
    'pendências: Alfa tem cardápio');
  perform pg_temp.ok(v_p::text not like '%Cliente Sintetico PII%' and v_p::text not like '%timeout%',
    'pendências: sem PII nem erro cru');

  -- Saúde por loja.
  v_h := public.eva_mobipedidos_backoffice_health_stores();
  select x into v_item from jsonb_array_elements(v_h -> 'items') x where x ->> 'restaurant_id' = v_gama::text;
  perform pg_temp.ok(v_item ->> 'level' = 'attention' and v_item -> 'reasons' ? 'delivery_failed',
    'saúde: Gama em atenção por despacho');
  select x into v_item from jsonb_array_elements(v_h -> 'items') x where x ->> 'restaurant_id' = v_alfa::text;
  perform pg_temp.ok(v_item ->> 'level' = 'no_data', 'saúde: Alfa sem pedido é "sem dado", não verde');

  -- Gateway e Freemobi.
  v_c := public.eva_mobipedidos_backoffice_store_channels(v_gama);
  perform pg_temp.ok(not (v_c -> 'payment' ->> 'ready')::boolean and not (v_c -> 'payment' ->> 'configured')::boolean
    and not (v_c -> 'payment' ->> 'flag_enabled')::boolean, 'canais: Pix desligado e sem conta');
  perform pg_temp.ok((v_c -> 'freemobi' ->> 'configured')::boolean and (v_c -> 'freemobi' ->> 'enabled')::boolean
    and (v_c -> 'freemobi' ->> 'pickup_address_set')::boolean
    and not (v_c -> 'freemobi' ->> 'credentials_set')::boolean
    and not (v_c -> 'freemobi' ->> 'flag_enabled')::boolean
    and (v_c -> 'freemobi' -> 'dispatches_30d' ->> 'request_failed')::int = 1
    and v_c -> 'freemobi' ->> 'last_error_code' = 'timeout', 'canais: Freemobi configurado, sem credencial');
  perform pg_temp.ok(v_c::text not like '%Rua Secreta%', 'canais: endereço de coleta não sai');
  perform pg_temp.expect_error(
    'select public.eva_mobipedidos_backoffice_store_channels(''ac200000-0000-4000-8000-0000000000ff'')',
    'MP-BACKOFFICE-404');

  execute 'reset role';
  perform pg_temp.as_user(null);
end;
$$;

select pass('gestão MobiPedidos E3: gate, implantação, pendências, saúde por loja e canais');
select * from finish();
rollback;
