-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_provisioning.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- MobiPedidos na EVA: provisionamento com login único (o admin é o perfil EVA).
-- Synthetic data only; everything is rolled back.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);


create or replace function pg_temp.ok(v boolean, message text) returns void language plpgsql as $$
begin if v is distinct from true then raise exception 'FAILED: %', message; end if; end; $$;

create or replace function pg_temp.raises(p_sql text, p_code text) returns boolean language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when others then
  if sqlerrm <> p_code then
    raise exception 'expected %, got % (%)', p_code, sqlerrm, sqlstate;
  end if;
  return true;
end; $$;

create or replace function pg_temp.raises_privilege(p_sql text) returns boolean language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when insufficient_privilege then
  return true;
end; $$;

-- Store admins are EVA users: active EVA profiles (one login).
insert into public.profiles (id, name, email, active) values
  ('d1000000-0000-4000-8000-000000000001', 'Ana Admin', 'ana@example.invalid', true),
  ('d2000000-0000-4000-8000-000000000001', 'Bruno', 'b@example.invalid', true),
  ('d3000000-0000-4000-8000-000000000001', 'Inativo', 'x@example.invalid', false)
on conflict (id) do update set active = excluded.active;

create temp table ev (name text primary key, payload jsonb);
insert into ev values
('base', jsonb_build_object(
  'request_id', 'a1000000-0000-4000-8000-000000000001',
  'idempotency_key', 'eva-prov-0001-key',
  'customer_id', 'c1000000-0000-4000-8000-000000000001',
  'customer_unit_id', 'c1000000-0000-4000-8000-000000000001',
  'subscription_id', 'b1000000-0000-4000-8000-000000000001',
  'offer_code', 'MOBIPEDIDOS_LIVRE_2026',
  'legal_name', 'Casa do Sabor LTDA',
  'display_name', 'Casa do Sábor',
  'cnpj', '12345678000199',
  'admin', jsonb_build_object('eva_user_id', 'd1000000-0000-4000-8000-000000000001', 'name', 'Ana Admin', 'email', 'ana@example.invalid')
));

-- 1. Provision creates everything ------------------------------------------
create temp table r1 as select pedidos.mobipedidos_apply_eva_provision((select payload from ev where name = 'base')) receipt;

select pg_temp.ok((select receipt->>'status' = 'provisioned' from r1), 'first provision status');
select pg_temp.ok((select receipt->>'action' = 'provision' from r1), 'receipt action');
select pg_temp.ok((select receipt->>'store_slug' = 'casa-do-sabor' from r1), 'slug from display name, accents stripped');
select pg_temp.ok((select receipt->>'entitlement_status' = 'active' from r1), 'receipt entitlement active');
select pg_temp.ok((select receipt ? 'occurred_at' and receipt->>'membership_id' is not null from r1), 'admin membership created at provision');
select pg_temp.ok((select count(*) = 1 from pedidos.restaurants r join r1 on r.id = (r1.receipt->>'restaurant_id')::uuid where r.tenant_id = (r1.receipt->>'tenant_id')::uuid), 'restaurant under tenant');
select pg_temp.ok((select count(*) = 1 from pedidos.eva_installations i join r1 on i.restaurant_id = (r1.receipt->>'restaurant_id')::uuid where i.eva_customer_id = 'c1000000-0000-4000-8000-000000000001' and i.status = 'active'), 'installation active');
select pg_temp.ok((select count(*) = 1 from pedidos.entitlement_cache e join r1 on e.restaurant_id = (r1.receipt->>'restaurant_id')::uuid where e.status = 'active' and e.product_code = 'MOBIPEDIDOS' and e.subscription_id = 'b1000000-0000-4000-8000-000000000001'), 'entitlement active MOBIPEDIDOS');
select pg_temp.ok((select s.config = '{"payment_methods":["cash","pix","credit_card","debit_card"],"delivery_enabled":true,"pickup_enabled":true,"test_mode":false}'::jsonb from pedidos.store_settings s join r1 on s.restaurant_id = (r1.receipt->>'restaurant_id')::uuid), 'default store settings');
select pg_temp.ok((select count(*) = 7 from pedidos.business_hours h join r1 on h.restaurant_id = (r1.receipt->>'restaurant_id')::uuid where h.opens_at = '10:00' and h.closes_at = '23:00' and not h.is_closed), '7 default business hours');
select pg_temp.ok((select count(*) = 1 from pedidos.memberships m join r1 on m.restaurant_id = (r1.receipt->>'restaurant_id')::uuid where m.user_id = 'd1000000-0000-4000-8000-000000000001' and m.role = 'merchant_owner' and m.status = 'active' and m.id = (r1.receipt->>'membership_id')::uuid), 'owner membership is the EVA profile');
select pg_temp.ok((select count(*) = 1 from pedidos_private.integration_inbox where source = 'eva' and event_id = 'a1000000-0000-4000-8000-000000000001' and status = 'processed' and receipt is not null), 'inbox processed');
select pg_temp.ok((select not (payload->'admin' ? 'email') from pedidos_private.integration_inbox where source = 'eva' and event_id = 'a1000000-0000-4000-8000-000000000001'), 'admin email not persisted in inbox');
select pg_temp.ok((select count(*) = 0 from information_schema.columns where table_schema = 'pedidos' and table_name = 'memberships' and column_name ilike '%email%'), 'membership has no email column');

-- 2. Replay: same request + payload returns the same receipt, no duplicates --
select pg_temp.ok((select pedidos.mobipedidos_apply_eva_provision((select payload from ev where name = 'base')) = (select receipt from r1)), 'replay returns identical receipt');
select pg_temp.ok((select count(*) = 1 from pedidos.eva_installations where eva_customer_id = 'c1000000-0000-4000-8000-000000000001'), 'no duplicate installation');
select pg_temp.ok((select count(*) = 1 from pedidos.restaurants r join r1 on r.tenant_id = (r1.receipt->>'tenant_id')::uuid), 'no duplicate restaurant');
select pg_temp.ok((select count(*) = 7 from pedidos.business_hours h join r1 on h.restaurant_id = (r1.receipt->>'restaurant_id')::uuid), 'no duplicate hours');

-- 3. Same request id with a different payload -> 409 --------------------------
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select payload || '{"display_name":"Outro Nome"}' from ev where name = 'base')), 'MP-PROV-409-IDEMPOTENCY'), 'changed payload same request id');

-- 4. Re-provision with a new request id -> already_provisioned -----------------
select pg_temp.ok((select pedidos.mobipedidos_apply_eva_provision(payload || '{"request_id":"a1000000-0000-4000-8000-000000000002"}')->>'status' = 'already_provisioned' from ev where name = 'base'), 're-provision is already_provisioned');

-- 5. Validation -----------------------------------------------------------------
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select payload || '{"request_id":"a1000000-0000-4000-8000-000000000003","offer_code":"OTHER"}' from ev where name = 'base')), 'MP-PROV-400-PAYLOAD'), 'wrong offer');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select (payload - 'admin') || '{"request_id":"a1000000-0000-4000-8000-000000000003"}' from ev where name = 'base')), 'MP-PROV-400-PAYLOAD'), 'provision without admin');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select payload || '{"request_id":"a1000000-0000-4000-8000-000000000003","unexpected":1}' from ev where name = 'base')), 'MP-PROV-400-PAYLOAD'), 'unknown key');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select payload || '{"request_id":"a1000000-0000-4000-8000-000000000003","slug":"Bad Slug"}' from ev where name = 'base')), 'MP-PROV-400-PAYLOAD'), 'invalid slug');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select payload || '{"request_id":"a1000000-0000-4000-8000-000000000003","action":"delete"}' from ev where name = 'base')), 'MP-PROV-400-PAYLOAD'), 'invalid action');
select pg_temp.ok(pg_temp.raises('select pedidos.mobipedidos_apply_eva_provision(''[]''::jsonb)', 'MP-PROV-400-PAYLOAD'), 'non-object');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select payload || '{"request_id":"a1000000-0000-4000-8000-000000000004","action":"suspend","customer_unit_id":"c1000000-0000-4000-8000-0000000000ff"}' from ev where name = 'base')), 'MP-PROV-404-INSTALLATION'), 'suspend unknown unit');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select payload || '{"request_id":"a1000000-0000-4000-8000-000000000005","customer_id":"c2000000-0000-4000-8000-000000000009"}' from ev where name = 'base')), 'MP-PROV-409-UNIT_CONFLICT'), 'unit owned by another customer');

-- 6. Slug uniqueness and explicit slug ----------------------------------------
create temp table r2 as select pedidos.mobipedidos_apply_eva_provision(jsonb_build_object(
  'request_id', 'a2000000-0000-4000-8000-000000000001', 'idempotency_key', 'eva-prov-0002-key',
  'customer_id', 'c2000000-0000-4000-8000-000000000001', 'customer_unit_id', 'c2000000-0000-4000-8000-000000000001',
  'subscription_id', 'b2000000-0000-4000-8000-000000000001', 'offer_code', 'MOBIPEDIDOS_LIVRE_2026',
  'display_name', 'Casa do Sabor',
  'admin', jsonb_build_object('eva_user_id', 'd2000000-0000-4000-8000-000000000001', 'name', 'Bruno', 'email', 'b@example.invalid'))) receipt;
select pg_temp.ok((select receipt->>'store_slug' = 'casa-do-sabor-2' from r2), 'duplicate display name gets suffixed slug');
select pg_temp.ok((select receipt->>'tenant_id' <> (select receipt->>'tenant_id' from r1) from r2), 'different customer, different tenant');

select pg_temp.ok((select pedidos.mobipedidos_apply_eva_provision(jsonb_build_object(
  'request_id', 'a3000000-0000-4000-8000-000000000001', 'idempotency_key', 'eva-prov-0003-key',
  'customer_id', 'c2000000-0000-4000-8000-000000000001', 'customer_unit_id', 'c3000000-0000-4000-8000-000000000002',
  'subscription_id', 'b2000000-0000-4000-8000-000000000001', 'offer_code', 'MOBIPEDIDOS_LIVRE_2026',
  'display_name', 'Unidade Centro', 'slug', 'casa-do-sabor',
  'admin', jsonb_build_object('eva_user_id', 'd2000000-0000-4000-8000-000000000001', 'name', 'Bruno', 'email', 'b@example.invalid'))) ->>'store_slug' = 'casa-do-sabor-3'), 'explicit taken slug is deduplicated');
select pg_temp.ok((select count(distinct tenant_id) = 1 and count(*) = 2 from pedidos.eva_installations where eva_customer_id = 'c2000000-0000-4000-8000-000000000001'), 'second unit reuses customer tenant');
select pg_temp.ok((select count(*) = (select count(distinct slug) from pedidos.restaurants) from pedidos.restaurants), 'restaurant slugs unique');

-- 7. One login: the EVA profile is the store user ------------------------------
select pg_temp.ok((select (pedidos.mobipedidos_apply_eva_provision(payload || '{"request_id":"a1000000-0000-4000-8000-000000000006"}')->>'membership_id') = (select receipt->>'membership_id' from r1) from ev where name = 'base'), 're-provision reports the same membership');
select pg_temp.ok((select count(*) = 1 from pedidos.memberships m where m.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1)), 're-provision does not duplicate the owner');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select jsonb_set(payload || '{"request_id":"a1000000-0000-4000-8000-000000000007","customer_unit_id":"c1000000-0000-4000-8000-000000000077"}', '{admin,eva_user_id}', '"d3000000-0000-4000-8000-000000000001"') from ev where name = 'base')), 'MP-PROV-422-ADMIN'), 'inactive EVA profile cannot own a store');
select pg_temp.ok(pg_temp.raises(format('select pedidos.mobipedidos_apply_eva_provision(%L::jsonb)',
  (select jsonb_set(payload || '{"request_id":"a1000000-0000-4000-8000-000000000008","customer_unit_id":"c1000000-0000-4000-8000-000000000078"}', '{admin,eva_user_id}', '"d9000000-0000-4000-8000-000000000001"') from ev where name = 'base')), 'MP-PROV-422-ADMIN'), 'unknown EVA profile cannot own a store');

-- The owner reads the store through RLS with the EVA login.
grant select on r1 to authenticated;
select set_config('request.jwt.claims', json_build_object('sub', 'd1000000-0000-4000-8000-000000000001', 'role', 'authenticated')::text, true);
set local role authenticated;
select pg_temp.ok((select count(*) = 1 from pedidos.restaurants where id = (select (receipt->>'restaurant_id')::uuid from r1)), 'owner sees the store with the EVA login');
reset role;
select set_config('request.jwt.claims', '', true);

-- 8. Suspend and revoke ---------------------------------------------------------
create temp table rs as select pedidos.mobipedidos_apply_eva_provision(jsonb_build_object(
  'request_id', 'a1000000-0000-4000-8000-000000000010', 'idempotency_key', 'eva-susp-0001-key', 'action', 'suspend',
  'customer_id', 'c1000000-0000-4000-8000-000000000001', 'customer_unit_id', 'c1000000-0000-4000-8000-000000000001',
  'subscription_id', 'b1000000-0000-4000-8000-000000000001', 'offer_code', 'MOBIPEDIDOS_LIVRE_2026')) receipt;
select pg_temp.ok((select receipt->>'status' = 'suspended' and receipt->>'entitlement_status' = 'suspended' from rs), 'suspend receipt');
select pg_temp.ok((select e.status = 'suspended' from pedidos.entitlement_cache e where e.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1)), 'entitlement suspended');
select pg_temp.ok((select i.status = 'suspended' from pedidos.eva_installations i where i.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1)), 'installation suspended');
select pg_temp.ok((select count(*) = 1 from pedidos.memberships m where m.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1) and m.status = 'active'), 'suspend preserves memberships');

-- Reactivate then revoke.
select pg_temp.ok((select pedidos.mobipedidos_apply_eva_provision(payload || '{"request_id":"a1000000-0000-4000-8000-000000000011"}')->>'entitlement_status' = 'active' from ev where name = 'base'), 'provision reactivates');
create temp table rv as select pedidos.mobipedidos_apply_eva_provision(jsonb_build_object(
  'request_id', 'a1000000-0000-4000-8000-000000000012', 'idempotency_key', 'eva-revk-0001-key', 'action', 'revoke',
  'customer_id', 'c1000000-0000-4000-8000-000000000001', 'customer_unit_id', 'c1000000-0000-4000-8000-000000000001',
  'subscription_id', 'b1000000-0000-4000-8000-000000000001', 'offer_code', 'MOBIPEDIDOS_LIVRE_2026')) receipt;
select pg_temp.ok((select receipt->>'status' = 'revoked' and receipt->>'entitlement_status' = 'cancelled' from rv), 'revoke receipt');
select pg_temp.ok((select e.status = 'cancelled' from pedidos.entitlement_cache e where e.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1)), 'entitlement cancelled');
select pg_temp.ok((select i.status = 'revoked' from pedidos.eva_installations i where i.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1)), 'installation revoked');
select pg_temp.ok((select count(*) = 0 from pedidos.memberships m where m.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1) and m.status = 'active'), 'revoke ends memberships');
select pg_temp.ok((select count(*) = 1 from pedidos.restaurants r where r.id = (select (receipt->>'restaurant_id')::uuid from r1)), 'revoke preserves data');
select pg_temp.ok((select pedidos.mobipedidos_apply_eva_provision(payload || '{"request_id":"a1000000-0000-4000-8000-000000000013"}')->>'entitlement_status' = 'active' from ev where name = 'base'), 'provision after revoke reactivates');
select pg_temp.ok((select status = 'active' and role = 'merchant_owner' from pedidos.memberships m where m.restaurant_id = (select (receipt->>'restaurant_id')::uuid from r1) and m.user_id = 'd1000000-0000-4000-8000-000000000001'), 'provision after revoke restores the owner');

-- 10. Privileges: only service_role may execute --------------------------------
select pg_temp.ok(not has_function_privilege(r, f, 'execute'), format('%s must not execute %s', r, f))
from unnest(array['anon', 'authenticated', 'public']) r
cross join unnest(array[
  'pedidos.mobipedidos_apply_eva_provision(jsonb)'
]) f;
select pg_temp.ok(has_function_privilege('service_role', 'pedidos.mobipedidos_apply_eva_provision(jsonb)', 'execute'), 'service_role executes provisioning');
select pg_temp.ok(to_regprocedure(f) is null, format('SSO function removed: %s', f))
from unnest(array[
  'pedidos.mobipedidos_resolve_sso_context(text,text)',
  'pedidos.mobipedidos_link_auth_user(text,uuid,uuid,pedidos.membership_role)',
  'pedidos.mobipedidos_issue_fake_eva_handoff(text,text,text,integer)',
  'pedidos.mobipedidos_consume_fake_eva_handoff(text)'
]) f;
select pg_temp.ok(to_regclass(t) is null, format('SSO table removed: %s', t))
from unnest(array['pedidos_private.mobipedidos_eva_subject_mappings', 'pedidos_private.mobipedidos_fake_eva_handoffs']) t;
select pg_temp.ok(not has_table_privilege(r, t, 'select'), format('%s cannot read %s', r, t))
from unnest(array['anon', 'authenticated']) r
cross join unnest(array['pedidos_private.integration_inbox']) t;
select pg_temp.ok(to_regclass('pedidos_private.mobipedidos_product_sso_sessions') is null, 'cookie session table retired');
select pg_temp.ok(to_regprocedure('pedidos.mobipedidos_consume_eva_handoff(uuid,text,text,timestamptz,text,text)') is null, 'cookie consume function retired');

-- Anonymous callers are refused by the privilege system itself.
set local role anon;
select pg_temp.ok(pg_temp.raises_privilege('select pedidos.mobipedidos_apply_eva_provision(''{}''::jsonb)'), 'anon call refused');
reset role;

select pass('pedidos_provisioning: todas as checagens passaram');
select * from finish();
rollback;
select 'pedidos_provisioning_ok' as result;
