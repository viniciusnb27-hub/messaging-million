-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_store_settings_team.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- R2-F store settings (hours, zones, payment/order options) + team certification.
-- Local Supabase database only; synthetic data, rolled back at the end.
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
  v_state text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text, v_state = returned_sqlstate;
    if v_message is distinct from p_code and v_state is distinct from p_code then
      raise exception 'ASSERTION FAILED: expected %, got "%" (%) for: %', p_code, v_message, v_state, p_sql;
    end if;
    return;
  end;
  raise exception 'ASSERTION FAILED: expected % but the statement succeeded: %', p_code, p_sql;
end;
$$;

create or replace function pg_temp.login(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

-- Fixtures ------------------------------------------------------------------
-- Tenant F: restaurant f1 (full team) and f2 (a single admin, no owner).
-- Tenant G: restaurant g1 (foreign owner).
insert into pedidos.tenants (id, name, slug) values
  ('f0000000-0000-4000-8000-000000000001', 'R2F Tenant', 'r2f-tenant'),
  ('f0000000-0000-4000-8000-000000000002', 'R2F Other Tenant', 'r2f-other-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug, timezone) values
  ('f1000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'R2F Loja', 'r2f-loja', 'America/Sao_Paulo'),
  ('f1000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000001', 'R2F Filial', 'r2f-filial', 'America/Sao_Paulo'),
  ('f1000000-0000-4000-8000-000000000003', 'f0000000-0000-4000-8000-000000000002', 'R2F Outra', 'r2f-outra', 'America/Sao_Paulo');
insert into pedidos.store_settings (restaurant_id, config) values
  ('f1000000-0000-4000-8000-000000000001', '{"payment_methods": ["cash", "pix", "credit_card", "debit_card"], "delivery_enabled": true, "pickup_enabled": true}'),
  ('f1000000-0000-4000-8000-000000000003', '{}');
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, status) values
  ('f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'sub-r2f-1', 'active'),
  ('f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'sub-r2f-2', 'active'),
  ('f0000000-0000-4000-8000-000000000002', 'f1000000-0000-4000-8000-000000000003', 'sub-r2f-3', 'active');
insert into pedidos.eva_installations (tenant_id, restaurant_id, eva_customer_id, eva_unit_id, status) values
  ('f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'r2f-eva-customer', 'r2f-eva-unit-1', 'active');
insert into pedidos.business_hours (restaurant_id, day_of_week, opens_at, closes_at, is_closed)
select 'f1000000-0000-4000-8000-000000000001', d, '10:00', '23:00', false from generate_series(0, 6) as d;

insert into pedidos.memberships (id, tenant_id, restaurant_id, user_id, role) values
  ('f2000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'f9000000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('f2000000-0000-4000-8000-000000000002', 'f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'f9000000-0000-4000-8000-000000000002', 'merchant_admin'),
  ('f2000000-0000-4000-8000-000000000003', 'f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'f9000000-0000-4000-8000-000000000003', 'manager'),
  ('f2000000-0000-4000-8000-000000000004', 'f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'f9000000-0000-4000-8000-000000000004', 'operator'),
  ('f2000000-0000-4000-8000-000000000005', 'f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'f9000000-0000-4000-8000-000000000005', 'kitchen'),
  ('f2000000-0000-4000-8000-000000000006', 'f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'f9000000-0000-4000-8000-000000000006', 'merchant_admin'),
  ('f2000000-0000-4000-8000-000000000007', 'f0000000-0000-4000-8000-000000000002', 'f1000000-0000-4000-8000-000000000003', 'f9000000-0000-4000-8000-000000000007', 'merchant_owner');
insert into pedidos.memberships (id, tenant_id, restaurant_id, user_id, role, status) values
  ('f2000000-0000-4000-8000-000000000008', 'f0000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'f9000000-0000-4000-8000-000000000008', 'cashier', 'revoked');

-- One login: team members are EVA profiles; the name shown comes from there.
insert into public.profiles (id, name, email, active) values
  ('f9000000-0000-4000-8000-000000000004', 'Operador R2F', 'op@example.invalid', true)
on conflict (id) do update set name = excluded.name, active = true;

set local role service_role;
select pedidos.mobipedidos_publish_menu('f1000000-0000-4000-8000-000000000001', '{
  "name": "Cardapio R2F",
  "categories": [{"name": "Lanches", "description": null, "products": [
    {"name": "X-Tudo", "description": null, "price_cents": 2000}
  ]}]
}'::jsonb);
reset role;

-- 1. Privileges ----------------------------------------------------------------
select pg_temp.ok(not has_function_privilege(r, f, 'execute'), format('%s must not execute %s', r, f))
from unnest(array['anon', 'public']) r
cross join unnest(array[
  'pedidos.mobipedidos_get_store_settings(uuid)',
  'pedidos.mobipedidos_update_store_settings(uuid,integer,jsonb)',
  'pedidos.mobipedidos_replace_business_hours(uuid,integer,text,jsonb)',
  'pedidos.mobipedidos_upsert_delivery_zone(uuid,uuid,integer,jsonb,text)',
  'pedidos.mobipedidos_set_delivery_zone_active(uuid,integer,boolean)',
  'pedidos.mobipedidos_list_team(uuid)',
  'pedidos.mobipedidos_change_member_role(uuid,integer,pedidos.membership_role)',
  'pedidos.mobipedidos_set_member_active(uuid,integer,boolean)'
]) f;
select pg_temp.ok(has_function_privilege('authenticated', f, 'execute'), format('authenticated executes %s', f))
from unnest(array[
  'pedidos.mobipedidos_get_store_settings(uuid)',
  'pedidos.mobipedidos_update_store_settings(uuid,integer,jsonb)',
  'pedidos.mobipedidos_replace_business_hours(uuid,integer,text,jsonb)',
  'pedidos.mobipedidos_upsert_delivery_zone(uuid,uuid,integer,jsonb,text)',
  'pedidos.mobipedidos_set_delivery_zone_active(uuid,integer,boolean)',
  'pedidos.mobipedidos_list_team(uuid)',
  'pedidos.mobipedidos_change_member_role(uuid,integer,pedidos.membership_role)',
  'pedidos.mobipedidos_set_member_active(uuid,integer,boolean)'
]) f;
select pg_temp.ok(not has_function_privilege('authenticated', f, 'execute'), format('authenticated must not execute %s', f))
from unnest(array[
  'pedidos_private.mobipedidos_require_role(uuid,pedidos.membership_role[],text)',
  'pedidos_private.mobipedidos_enqueue_storefront_invalidation(uuid,text,jsonb)',
  'pedidos_private.mobipedidos_assert_admin_remains(uuid,uuid)'
]) f;
select pg_temp.ok(to_regprocedure('pedidos.mobipedidos_link_auth_user(text,uuid,uuid,pedidos.membership_role)') is null, 'SSO link function removed');

-- 2. Store settings ------------------------------------------------------------
do $$
declare
  c_f1 constant uuid := 'f1000000-0000-4000-8000-000000000001';
  v_settings jsonb;
  v_result jsonb;
  v_version integer;
  v_outbox_before integer;
begin
  select count(*) into v_outbox_before from pedidos_private.outbox_events
  where restaurant_id = c_f1 and event_type = 'mobipedidos.storefront.invalidated.v1';

  -- Denied roles and foreign tenants.
  foreach v_result in array array['"f9000000-0000-4000-8000-000000000004"', '"f9000000-0000-4000-8000-000000000005"', '"f9000000-0000-4000-8000-000000000007"']::jsonb[] loop
    perform pg_temp.login((v_result #>> '{}')::uuid);
    perform pg_temp.expect_error(format('select pedidos.mobipedidos_get_store_settings(%L)', c_f1), 'MP-SETTINGS-403-FORBIDDEN');
    perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 1, %L::jsonb)', c_f1, '{"accepting_orders": false}'), 'MP-SETTINGS-403-FORBIDDEN');
    perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, 1, null, %L::jsonb)', c_f1, '[]'), 'MP-SETTINGS-403-FORBIDDEN');
    perform pg_temp.logout();
  end loop;

  -- Manager reads and pauses the store.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000003');
  v_settings := pedidos.mobipedidos_get_store_settings(c_f1);
  perform pg_temp.ok((v_settings #>> '{settings,version}')::integer = 1, 'initial settings version');
  perform pg_temp.ok(jsonb_array_length(v_settings -> 'hours') = 7, 'hours listed');
  v_result := pedidos.mobipedidos_update_store_settings(c_f1, 1, '{"accepting_orders": false, "min_order_cents": 1500, "avg_preparation_minutes": 25}');
  perform pg_temp.ok((v_result ->> 'version')::integer = 2 and (v_result ->> 'accepting_orders')::boolean = false, 'paused, version 2');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 1, %L::jsonb)', c_f1, '{"accepting_orders": true}'), 'MP-SETTINGS-409-VERSION_CONFLICT');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 2, %L::jsonb)', c_f1, '{"payment_methods": ["online"]}'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 2, %L::jsonb)', c_f1, '{"payment_methods": []}'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 2, %L::jsonb)', c_f1, '{"test_mode": true}'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 2, %L::jsonb)', c_f1, '{"min_order_cents": -1}'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 2, %L::jsonb)', c_f1, '{"min_order_cents": 10.5}'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 2, %L::jsonb)', c_f1, '{"delivery_enabled": false, "pickup_enabled": false}'), 'MP-SETTINGS-422-NO_ORDER_TYPE');
  v_result := pedidos.mobipedidos_update_store_settings(c_f1, 2, '{"payment_methods": ["pix", "cash", "pix"]}');
  perform pg_temp.ok(v_result -> 'payment_methods' = '["cash", "pix"]'::jsonb and (v_result ->> 'version')::integer = 3, 'payment methods canonicalised');
  perform pg_temp.logout();

  -- The public storefront reflects the change immediately.
  v_settings := pedidos.mobipedidos_public_storefront('r2f-loja');
  perform pg_temp.ok((v_settings #>> '{store,accepting_orders}')::boolean = false, 'storefront shows paused store');
  perform pg_temp.ok((v_settings #>> '{store,min_order_cents}')::bigint = 1500, 'storefront min order');
  perform pg_temp.ok((v_settings #>> '{store,avg_preparation_minutes}')::integer = 25, 'storefront prep time');
  perform pg_temp.ok(v_settings #> '{store,payment_methods}' = '["cash", "pix"]'::jsonb, 'storefront payment methods');

  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where restaurant_id = c_f1 and action = 'store.settings.update') = 2, 'settings audited');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where restaurant_id = c_f1
    and event_type = 'mobipedidos.storefront.invalidated.v1') = v_outbox_before + 2, 'storefront invalidation enqueued');

  -- Owner resumes the store.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000001');
  v_result := pedidos.mobipedidos_update_store_settings(c_f1, 3, '{"accepting_orders": true}');
  perform pg_temp.ok((v_result ->> 'version')::integer = 4, 'owner resumes, version 4');
  perform pg_temp.logout();
  perform pg_temp.ok((pedidos.mobipedidos_public_storefront('r2f-loja') #>> '{store,accepting_orders}')::boolean, 'storefront accepting again');

  -- Suspended entitlement blocks settings commands.
  update pedidos.entitlement_cache set status = 'suspended' where restaurant_id = c_f1;
  perform pg_temp.login('f9000000-0000-4000-8000-000000000001');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_update_store_settings(%L, 4, %L::jsonb)', c_f1, '{"accepting_orders": false}'), 'MP-SETTINGS-402-ENTITLEMENT');
  perform pg_temp.logout();
  update pedidos.entitlement_cache set status = 'active' where restaurant_id = c_f1;

  -- A store without a settings row (f2) gets one on the first write.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000006');
  perform pg_temp.ok((pedidos.mobipedidos_get_store_settings('f1000000-0000-4000-8000-000000000002') #>> '{settings,version}')::integer = 0, 'no settings row yet');
  v_result := pedidos.mobipedidos_update_store_settings('f1000000-0000-4000-8000-000000000002', 0, '{"min_order_cents": 0}');
  perform pg_temp.ok((v_result ->> 'version')::integer = 2, 'settings created and updated');
  perform pg_temp.logout();
end;
$$;

-- 3. Business hours ------------------------------------------------------------
do $$
declare
  c_f1 constant uuid := 'f1000000-0000-4000-8000-000000000001';
  v_week jsonb;
  v_result jsonb;
  v_version integer;
begin
  select version into v_version from pedidos.store_settings where restaurant_id = c_f1;
  perform pg_temp.login('f9000000-0000-4000-8000-000000000003');

  -- Friday 18:00-02:00 overlaps Saturday opening at 01:00.
  select jsonb_agg(jsonb_build_object('day_of_week', d, 'is_closed', false,
    'opens_at', case when d = 5 then '18:00' when d = 6 then '01:00' else '10:00' end,
    'closes_at', case when d = 5 then '02:00' else '23:00' end) order by d)
  into v_week from generate_series(0, 6) d;
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, %s, null, %L::jsonb)', c_f1, v_version, v_week), 'MP-SETTINGS-422-HOURS_OVERLAP');

  -- Saturday (6) overnight into a 24h Sunday (0) overlaps too.
  select jsonb_agg(jsonb_build_object('day_of_week', d, 'is_closed', false,
    'opens_at', case when d = 6 then '20:00' when d = 0 then '00:00' else '10:00' end,
    'closes_at', case when d = 6 then '03:00' when d = 0 then '00:00' else '23:00' end) order by d)
  into v_week from generate_series(0, 6) d;
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, %s, null, %L::jsonb)', c_f1, v_version, v_week), 'MP-SETTINGS-422-HOURS_OVERLAP');

  -- Shape errors.
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, %s, null, %L::jsonb)', c_f1, v_version,
    '[{"day_of_week": 0, "is_closed": true}]'), 'MP-SETTINGS-400-PAYLOAD');
  select jsonb_agg(jsonb_build_object('day_of_week', 1, 'is_closed', true)) into v_week from generate_series(0, 6) d;
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, %s, null, %L::jsonb)', c_f1, v_version, v_week), 'MP-SETTINGS-400-PAYLOAD');
  select jsonb_agg(jsonb_build_object('day_of_week', d, 'is_closed', false, 'opens_at', '25:00', 'closes_at', '23:00') order by d) into v_week from generate_series(0, 6) d;
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, %s, null, %L::jsonb)', c_f1, v_version, v_week), 'MP-SETTINGS-422-HOURS_INVALID');

  -- Valid overnight Friday (18:00-02:00, Saturday from 10:00) and an invalid time zone.
  select jsonb_agg(jsonb_build_object('day_of_week', d, 'is_closed', d = 1,
    'opens_at', case when d = 1 then null when d = 5 then '18:00' else '10:00' end,
    'closes_at', case when d = 1 then null when d = 5 then '02:00' else '23:00' end) order by d)
  into v_week from generate_series(0, 6) d;
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, %s, %L, %L::jsonb)', c_f1, v_version, 'Mars/Olympus', v_week), 'MP-SETTINGS-422-TIMEZONE');
  v_result := pedidos.mobipedidos_replace_business_hours(c_f1, v_version, 'America/Manaus', v_week);
  perform pg_temp.ok((v_result ->> 'version')::integer = v_version + 1, 'hours bump the settings version');
  perform pg_temp.ok(v_result ->> 'timezone' = 'America/Manaus', 'timezone updated');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_replace_business_hours(%L, %s, null, %L::jsonb)', c_f1, v_version, v_week), 'MP-SETTINGS-409-VERSION_CONFLICT');
  v_version := v_version + 1;
  perform pg_temp.logout();

  perform pg_temp.ok((select is_closed and opens_at is null from pedidos.business_hours where restaurant_id = c_f1 and day_of_week = 1), 'monday closed');
  perform pg_temp.ok((select opens_at = '18:00' and closes_at = '02:00' from pedidos.business_hours where restaurant_id = c_f1 and day_of_week = 5), 'friday overnight stored');
  perform pg_temp.ok((select timezone from pedidos.restaurants where id = c_f1) = 'America/Manaus', 'restaurant timezone stored');

  -- Every day closed: the storefront shows the store closed.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000002');
  select jsonb_agg(jsonb_build_object('day_of_week', d, 'is_closed', true) order by d) into v_week from generate_series(0, 6) d;
  v_result := pedidos.mobipedidos_replace_business_hours(c_f1, v_version, null, v_week);
  v_version := v_version + 1;
  perform pg_temp.ok((v_result ->> 'open_now')::boolean = false, 'closed week is closed now');
  perform pg_temp.logout();
  perform pg_temp.ok((pedidos.mobipedidos_public_storefront('r2f-loja') #>> '{store,open_now}')::boolean = false, 'storefront closed');
  perform pg_temp.ok((pedidos.mobipedidos_public_storefront('r2f-loja') #> '{store,hours}') @> '[{"day_of_week": 3, "is_closed": true}]'::jsonb, 'storefront hours updated');

  -- Open 24h every day: the storefront shows the store open.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000002');
  select jsonb_agg(jsonb_build_object('day_of_week', d, 'is_closed', false, 'opens_at', '00:00', 'closes_at', '00:00') order by d) into v_week from generate_series(0, 6) d;
  v_result := pedidos.mobipedidos_replace_business_hours(c_f1, v_version, 'America/Sao_Paulo', v_week);
  perform pg_temp.ok((v_result ->> 'open_now')::boolean, '24h week is open now');
  perform pg_temp.logout();
  perform pg_temp.ok((pedidos.mobipedidos_public_storefront('r2f-loja') #>> '{store,open_now}')::boolean, 'storefront open');
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where restaurant_id = c_f1 and action = 'store.hours.replace') = 3, 'hours audited');
end;
$$;

-- 4. Delivery zones ------------------------------------------------------------
do $$
declare
  c_f1 constant uuid := 'f1000000-0000-4000-8000-000000000001';
  c_zone constant jsonb := '{"name": "Paulista", "fee_cents": 700, "min_order_cents": 5000, "min_minutes": 30, "max_minutes": 50, "postal_code_prefixes": ["01310", "01311-", "01310"]}';
  v_first jsonb;
  v_replay jsonb;
  v_zone_id uuid;
  v_result jsonb;
  v_store jsonb;
  v_receipt jsonb;
  v_order jsonb;
begin
  perform pg_temp.login('f9000000-0000-4000-8000-000000000004');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, null, null, %L::jsonb, %L)', c_f1, c_zone, 'r2f-zone-key-000001'), 'MP-SETTINGS-403-FORBIDDEN');
  perform pg_temp.logout();

  perform pg_temp.login('f9000000-0000-4000-8000-000000000003');
  v_first := pedidos.mobipedidos_upsert_delivery_zone(c_f1, null, null, c_zone, 'r2f-zone-key-000001');
  v_zone_id := (v_first ->> 'id')::uuid;
  perform pg_temp.ok(v_first -> 'postal_code_prefixes' = '["01310", "01311"]'::jsonb and (v_first ->> 'version')::integer = 1, 'zone created with canonical prefixes');
  v_replay := pedidos.mobipedidos_upsert_delivery_zone(c_f1, null, null, c_zone, 'r2f-zone-key-000001');
  perform pg_temp.ok((v_replay ->> 'id')::uuid = v_zone_id and (v_replay ->> 'idempotent_replay')::boolean, 'create replay is idempotent');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, null, null, %L::jsonb, %L)', c_f1,
    jsonb_set(c_zone, '{fee_cents}', '800'), 'r2f-zone-key-000001'), 'MP-SETTINGS-409-IDEMPOTENCY');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, null, null, %L::jsonb, %L)', c_f1,
    '{"name": "Centro", "fee_cents": 500, "min_minutes": 20, "max_minutes": 40, "postal_code_prefixes": ["01311"]}', 'r2f-zone-key-000002'), 'MP-SETTINGS-409-ZONE_PREFIX_CONFLICT');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, null, null, %L::jsonb, %L)', c_f1,
    '{"name": "Centro", "fee_cents": 500, "min_minutes": 50, "max_minutes": 40, "postal_code_prefixes": ["01000"]}', 'r2f-zone-key-000003'), 'MP-SETTINGS-422-ZONE_ETA');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, null, null, %L::jsonb, %L)', c_f1,
    '{"name": "Centro", "fee_cents": 500, "min_minutes": 20, "max_minutes": 40, "postal_code_prefixes": ["abc"]}', 'r2f-zone-key-000004'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, null, null, %L::jsonb, %L)', c_f1,
    '{"name": "Centro", "fee_cents": 500, "min_minutes": 20, "max_minutes": 40, "postal_code_prefixes": ["01000"], "radius_km": 3}', 'r2f-zone-key-000005'), 'MP-SETTINGS-400-PAYLOAD');
  perform pg_temp.logout();

  -- Foreign owner cannot touch the zone.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000007');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_set_delivery_zone_active(%L, 1, false)', v_zone_id), 'MP-SETTINGS-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, %L, 1, %L::jsonb, null)', c_f1, v_zone_id, c_zone), 'MP-SETTINGS-403-FORBIDDEN');
  perform pg_temp.logout();

  v_store := pedidos.mobipedidos_public_storefront('r2f-loja');
  perform pg_temp.ok(v_store -> 'delivery_zones' @> jsonb_build_array(jsonb_build_object('id', v_zone_id, 'fee_cents', 700, 'max_minutes', 50)), 'storefront lists the zone');

  -- Zone minimum order is enforced by checkout (store open 24h from section 3).
  execute 'set local role service_role';
  v_order := jsonb_build_object(
    'menu_version_id', v_store #>> '{menu,menu_version_id}',
    'order_type', 'delivery',
    'payment_method', 'pix',
    'consumer', jsonb_build_object('name', 'Ana', 'phone', '11999998888'),
    'delivery', jsonb_build_object('zone_id', v_zone_id, 'address', jsonb_build_object(
      'postal_code', '01310-100', 'street', 'Av. Paulista', 'number', '1000', 'complement', null,
      'neighborhood', 'Bela Vista', 'city', 'Sao Paulo', 'state', 'SP')),
    'notes', null,
    'items', jsonb_build_array(jsonb_build_object('product_id', v_store #>> '{menu,categories,0,products,0,id}', 'quantity', 1))
  );
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)', 'r2f-loja', 'r2f-order-key-00001', v_order), 'MP-ORDER-422-MIN_ORDER');
  v_receipt := pedidos.mobipedidos_create_order('r2f-loja', 'r2f-order-key-00002', jsonb_set(v_order, '{items,0,quantity}', '3'));
  perform pg_temp.ok((v_receipt #>> '{amounts,delivery_fee_cents}')::bigint = 700 and (v_receipt #>> '{amounts,subtotal_cents}')::bigint = 6000, 'order above zone minimum accepted with zone fee');
  execute 'reset role';

  -- Versioned update, archive and reactivation.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000002');
  v_result := pedidos.mobipedidos_upsert_delivery_zone(c_f1, v_zone_id, 1, jsonb_set(c_zone, '{fee_cents}', '900'), null);
  perform pg_temp.ok((v_result ->> 'version')::integer = 2, 'zone updated to version 2');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_upsert_delivery_zone(%L, %L, 1, %L::jsonb, null)', c_f1, v_zone_id, c_zone), 'MP-SETTINGS-409-VERSION_CONFLICT');
  v_result := pedidos.mobipedidos_set_delivery_zone_active(v_zone_id, 2, false);
  perform pg_temp.ok((v_result ->> 'is_active')::boolean = false and (v_result ->> 'version')::integer = 3, 'zone archived');
  -- With the zone archived its prefixes are free for a new zone.
  v_result := pedidos.mobipedidos_upsert_delivery_zone(c_f1, null, null,
    '{"name": "Paulista Nova", "fee_cents": 500, "min_minutes": 20, "max_minutes": 40, "postal_code_prefixes": ["01310"]}', 'r2f-zone-key-000006');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_set_delivery_zone_active(%L, 3, true)', v_zone_id), 'MP-SETTINGS-409-ZONE_PREFIX_CONFLICT');
  perform pg_temp.logout();

  v_store := pedidos.mobipedidos_public_storefront('r2f-loja');
  perform pg_temp.ok(not (v_store -> 'delivery_zones' @> jsonb_build_array(jsonb_build_object('id', v_zone_id))), 'archived zone hidden from storefront');
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where restaurant_id = c_f1 and action like 'store.zone.%') = 4, 'zones audited');
end;
$$;

-- 5. Team --------------------------------------------------------------------
do $$
declare
  c_f1 constant uuid := 'f1000000-0000-4000-8000-000000000001';
  v_team jsonb;
  v_result jsonb;
begin
  -- Operator cannot list; manager lists read-only; foreign owner cannot list.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000004');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_list_team(%L)', c_f1), 'MP-TEAM-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login('f9000000-0000-4000-8000-000000000007');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_list_team(%L)', c_f1), 'MP-TEAM-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 1, %L)', 'f2000000-0000-4000-8000-000000000004', 'viewer'), 'MP-TEAM-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login('f9000000-0000-4000-8000-000000000003');
  v_team := pedidos.mobipedidos_list_team(c_f1);
  perform pg_temp.ok(jsonb_array_length(v_team -> 'members') = 6 and not (v_team ->> 'can_manage')::boolean, 'manager lists six memberships read-only');
  perform pg_temp.ok(v_team -> 'members' -> 0 ->> 'role' = 'merchant_owner', 'owner listed first');
  perform pg_temp.ok(not (v_team::text like '%f9000000%') and not (v_team::text like '%r2f-operator-subject%'), 'no auth user ids or EVA subjects exposed');
  perform pg_temp.ok((select bool_or((m ->> 'eva_managed')::boolean) from jsonb_array_elements(v_team -> 'members') m), 'EVA-linked member flagged');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 1, %L)', 'f2000000-0000-4000-8000-000000000004', 'kitchen'), 'MP-TEAM-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_set_member_active(%L, 1, false)', 'f2000000-0000-4000-8000-000000000004'), 'MP-TEAM-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Admin changes the operator to kitchen; the EVA mapping follows.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000002');
  v_team := pedidos.mobipedidos_list_team(c_f1);
  perform pg_temp.ok((v_team ->> 'can_manage')::boolean and jsonb_array_length(v_team -> 'assignable_roles') = 6, 'admin can manage');
  v_result := pedidos.mobipedidos_change_member_role('f2000000-0000-4000-8000-000000000004', 1, 'kitchen');
  perform pg_temp.ok(v_result ->> 'role' = 'kitchen' and (v_result ->> 'version')::integer = 2, 'role changed');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 1, %L)', 'f2000000-0000-4000-8000-000000000004', 'viewer'), 'MP-TEAM-409-VERSION_CONFLICT');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 2, %L)', 'f2000000-0000-4000-8000-000000000004', 'merchant_owner'), 'MP-TEAM-422-ROLE');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 2, %L)', 'f2000000-0000-4000-8000-000000000004', 'merchant_admin'), 'MP-TEAM-422-ROLE');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 1, %L)', 'f2000000-0000-4000-8000-000000000001', 'manager'), 'MP-TEAM-409-OWNER_MANAGED');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_set_member_active(%L, 1, false)', 'f2000000-0000-4000-8000-000000000001'), 'MP-TEAM-409-OWNER_MANAGED');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_set_member_active(%L, 1, true)', 'f2000000-0000-4000-8000-000000000008'), 'MP-TEAM-409-REVOKED');

  -- Suspend the (now kitchen) EVA member.
  v_result := pedidos.mobipedidos_set_member_active('f2000000-0000-4000-8000-000000000004', 2, false);
  perform pg_temp.ok(v_result ->> 'status' = 'suspended' and (v_result ->> 'version')::integer = 3, 'member suspended');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 3, %L)', 'f2000000-0000-4000-8000-000000000004', 'viewer'), 'MP-TEAM-409-INACTIVE');
  perform pg_temp.logout();


  -- The suspended member loses access.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000004');
  perform pg_temp.ok((select count(*) from pedidos.orders where restaurant_id = c_f1) = 0, 'suspended member reads no orders');
  perform pg_temp.logout();

  -- Reactivate: the locally chosen role is kept.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000001');
  v_result := pedidos.mobipedidos_set_member_active('f2000000-0000-4000-8000-000000000004', 3, true);
  perform pg_temp.ok(v_result ->> 'status' = 'active', 'member reactivated by owner');
  perform pg_temp.logout();
  perform pg_temp.ok((select role = 'kitchen' and status = 'active' from pedidos.memberships where id = 'f2000000-0000-4000-8000-000000000004'), 'membership active as kitchen');

  -- Last owner/admin protection: f2 has a single admin and no owner.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000006');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_change_member_role(%L, 1, %L)', 'f2000000-0000-4000-8000-000000000006', 'manager'), 'MP-TEAM-409-LAST_ADMIN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_set_member_active(%L, 1, false)', 'f2000000-0000-4000-8000-000000000006'), 'MP-TEAM-409-LAST_ADMIN');
  perform pg_temp.logout();
  -- In f1 the owner remains, so the admin may step down.
  perform pg_temp.login('f9000000-0000-4000-8000-000000000002');
  v_result := pedidos.mobipedidos_change_member_role('f2000000-0000-4000-8000-000000000002', 1, 'manager');
  perform pg_temp.ok(v_result ->> 'role' = 'manager', 'admin steps down while an owner remains');
  perform pg_temp.logout();

  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where restaurant_id = c_f1 and action like 'team.member.%') = 4, 'team changes audited');
end;
$$;

-- 6. Direct writes from the browser stay impossible.
set local role authenticated;
select pg_temp.ok(not has_table_privilege('authenticated', t, p), format('authenticated cannot %s %s', p, t))
from unnest(array['pedidos.store_settings', 'pedidos.business_hours', 'pedidos.delivery_zones', 'pedidos.memberships']) t
cross join unnest(array['insert', 'update', 'delete']) p;
reset role;

select pass('pedidos_store_settings_team: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_store_settings_team_ok' as result;
