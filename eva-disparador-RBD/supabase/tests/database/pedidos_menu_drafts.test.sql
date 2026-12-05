-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_menu_drafts.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- R2-E menu editor (draft -> publish) certification.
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

-- Tenant A (restaurant e3100...01) and tenant B (e3100...02).
insert into pedidos.tenants (id, name, slug) values
  ('e3000000-0000-4000-8000-000000000001', 'R2E Tenant A', 'r2e-tenant-a'),
  ('e3000000-0000-4000-8000-000000000002', 'R2E Tenant B', 'r2e-tenant-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('e3100000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'R2E Loja A', 'r2e-loja-a'),
  ('e3100000-0000-4000-8000-000000000002', 'e3000000-0000-4000-8000-000000000002', 'R2E Loja B', 'r2e-loja-b');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'e3900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'e3900000-0000-4000-8000-000000000002', 'merchant_admin'),
  ('e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'e3900000-0000-4000-8000-000000000003', 'manager'),
  ('e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'e3900000-0000-4000-8000-000000000004', 'kitchen'),
  ('e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'e3900000-0000-4000-8000-000000000005', 'viewer'),
  ('e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'e3900000-0000-4000-8000-000000000006', 'operator'),
  ('e3000000-0000-4000-8000-000000000002', 'e3100000-0000-4000-8000-000000000002', 'e3900000-0000-4000-8000-000000000007', 'merchant_owner');

-- Version 1 through the round-1 JSON publication.
set local role service_role;
select pedidos.mobipedidos_publish_menu('e3100000-0000-4000-8000-000000000001', '{
  "name": "Cardapio A",
  "categories": [
    {"name": "Lanches", "products": [
      {"name": "X-Salada", "price_cents": 2200,
       "modifier_groups": [{"name": "Molho", "min_selections": 0, "max_selections": 2, "required": false,
         "options": [{"name": "Barbecue", "price_adjustment_cents": 0}, {"name": "Mostarda", "price_adjustment_cents": 100}]}]}
    ]},
    {"name": "Bebidas", "products": [{"name": "Agua", "price_cents": 500}]}
  ]
}'::jsonb);
reset role;

do $$
declare
  c_a constant uuid := 'e3100000-0000-4000-8000-000000000001';
  c_b constant uuid := 'e3100000-0000-4000-8000-000000000002';
  c_owner constant uuid := 'e3900000-0000-4000-8000-000000000001';
  c_admin constant uuid := 'e3900000-0000-4000-8000-000000000002';
  c_manager constant uuid := 'e3900000-0000-4000-8000-000000000003';
  c_kitchen constant uuid := 'e3900000-0000-4000-8000-000000000004';
  c_viewer constant uuid := 'e3900000-0000-4000-8000-000000000005';
  c_operator constant uuid := 'e3900000-0000-4000-8000-000000000006';
  c_owner_b constant uuid := 'e3900000-0000-4000-8000-000000000007';
  c_new_product constant uuid := 'e3500000-0000-4000-8000-000000000001';
  c_new_group constant uuid := 'e3500000-0000-4000-8000-000000000002';
  v_v1 uuid := pedidos_private.mobipedidos_current_menu_version('e3100000-0000-4000-8000-000000000001');
  v_v1_product uuid;
  v_state jsonb;
  v_rev integer;
  v_draft uuid;
  v_lanches uuid;
  v_bebidas uuid;
  v_xsalada uuid;
  v_receipt jsonb;
  v_store jsonb;
  v_b_category uuid;
  v_audit_before bigint;
begin
  select p.id into v_v1_product from pedidos.products p where p.menu_version_id = v_v1 and p.name = 'X-Salada';
  select count(*) into v_audit_before from pedidos_private.audit_log where restaurant_id = c_a;

  -- Role denial: kitchen, viewer and operator cannot read or open the editor.
  foreach v_draft in array array[c_kitchen, c_viewer, c_operator] loop
    perform pg_temp.login(v_draft);
    perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_editor_state(%L)', c_a), 'MP-MENU-403-FORBIDDEN');
    perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_open_draft(%L)', c_a), 'MP-MENU-403-FORBIDDEN');
    perform pg_temp.logout();
  end loop;
  v_draft := null;

  -- Cross-tenant denial: owner of B cannot touch A.
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_editor_state(%L)', c_a), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_open_draft(%L)', c_a), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_publish_draft(%L, 0)', c_a), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Anonymous and anon role.
  execute 'set local role authenticated';
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_open_draft(%L)', c_a), 'MP-MENU-403-FORBIDDEN');
  execute 'reset role';
  execute 'set local role anon';
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_open_draft(%L)', c_a), '42501');
  execute 'reset role';

  -- Manager: no draft yet, then opens one copied from version 1.
  perform pg_temp.login(c_manager);
  v_state := pedidos.mobipedidos_menu_editor_state(c_a);
  perform pg_temp.ok(v_state -> 'draft' = 'null'::jsonb and (v_state #>> '{published,menu_version_id}')::uuid = v_v1, 'state without draft');
  perform pg_temp.ok((v_state ->> 'can_publish')::boolean = false, 'manager cannot publish');

  v_state := pedidos.mobipedidos_menu_open_draft(c_a);
  v_draft := (v_state #>> '{draft,menu_version_id}')::uuid;
  v_rev := (v_state #>> '{draft,revision}')::integer;
  perform pg_temp.ok(v_draft is not null and v_draft <> v_v1 and v_rev = 0, 'draft opened');
  perform pg_temp.ok((v_state #>> '{draft,base_menu_version_id}')::uuid = v_v1 and (v_state ->> 'stale_base')::boolean = false, 'draft based on v1');
  perform pg_temp.ok(jsonb_array_length(v_state #> '{draft,tree,categories}') = 2, 'categories copied');
  perform pg_temp.ok((v_state #>> '{draft,tree,categories,0,products,0,origin_id}')::uuid = v_v1_product, 'product origin kept');
  perform pg_temp.ok(jsonb_array_length(v_state #> '{draft,tree,modifier_groups}') = 1
    and jsonb_array_length(v_state #> '{draft,tree,modifier_groups,0,options}') = 2, 'modifier group cloned');
  perform pg_temp.ok((select count(*) from pedidos.modifier_groups g where g.menu_version_id = v_draft) = 1, 'clone tagged to the draft');
  perform pg_temp.ok(jsonb_array_length(v_state #> '{draft,tree,categories,0,products,0,modifier_group_ids}') = 1, 'link cloned');
  -- Opening again returns the same draft.
  perform pg_temp.ok((pedidos.mobipedidos_menu_open_draft(c_a) #>> '{draft,menu_version_id}')::uuid = v_draft, 'single draft');

  v_lanches := (v_state #>> '{draft,tree,categories,0,id}')::uuid;
  v_bebidas := (v_state #>> '{draft,tree,categories,1,id}')::uuid;
  v_xsalada := (v_state #>> '{draft,tree,categories,0,products,0,id}')::uuid;

  -- Optimistic concurrency.
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_category(%L, 7, %L::jsonb)', c_a, '{"name": "X"}'), 'MP-MENU-409-VERSION_CONFLICT');

  -- Price validation (integer cents only).
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, %s, %L::jsonb)', c_a, v_rev,
    jsonb_build_object('category_id', v_lanches, 'name', 'Neg', 'price_cents', -1)), 'MP-MENU-400-PRICE');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, %s, %L::jsonb)', c_a, v_rev,
    jsonb_build_object('category_id', v_lanches, 'name', 'Dec', 'price_cents', 10.5)), 'MP-MENU-400-PRICE');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, %s, %L::jsonb)', c_a, v_rev,
    jsonb_build_object('category_id', v_lanches, 'name', 'Str', 'price_cents', '10')), 'MP-MENU-400-PRICE');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, %s, %L::jsonb)', c_a, v_rev,
    jsonb_build_object('category_id', v_lanches, 'name', 'Huge', 'price_cents', 10000000000)), 'MP-MENU-400-PRICE');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, %s, %L::jsonb)', c_a, v_rev,
    jsonb_build_object('category_id', v_lanches, 'name', 'Img', 'price_cents', 100, 'image_url', 'http://x.test/a.png')), 'MP-MENU-400-IMAGE_URL');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, %s, %L::jsonb)', c_a, v_rev,
    jsonb_build_object('category_id', v_lanches, 'name', '', 'price_cents', 100)), 'MP-MENU-400-PAYLOAD');
  perform pg_temp.ok((select draft_revision from pedidos.menu_versions where id = v_draft) = 0, 'failed commands do not bump revision');

  -- Edits.
  v_state := pedidos.mobipedidos_menu_upsert_product(c_a, v_rev, jsonb_build_object(
    'id', v_xsalada, 'category_id', v_lanches, 'name', 'X-Salada', 'price_cents', 2500,
    'image_url', 'https://cdn.example.test/x-salada.png', 'description', 'Pão, carne e salada'));
  v_rev := (v_state #>> '{draft,revision}')::integer;
  perform pg_temp.ok(v_rev = 1 and (v_state #>> '{draft,tree,categories,0,products,0,price_cents}')::bigint = 2500, 'price updated in draft');
  perform pg_temp.ok((select price_cents from pedidos.products where id = v_v1_product) = 2200, 'published product untouched');

  v_state := pedidos.mobipedidos_menu_upsert_product(c_a, v_rev, jsonb_build_object(
    'id', c_new_product, 'category_id', v_bebidas, 'name', 'Suco', 'price_cents', 900, 'available', false));
  v_rev := (v_state #>> '{draft,revision}')::integer;
  perform pg_temp.ok(v_rev = 2 and exists (select 1 from pedidos.products where id = c_new_product and menu_version_id = v_draft and not available), 'product created with client id');

  v_state := pedidos.mobipedidos_menu_upsert_category(c_a, v_rev, '{"name": "Sobremesas", "description": "Doces"}'::jsonb);
  v_rev := (v_state #>> '{draft,revision}')::integer;
  perform pg_temp.ok(jsonb_array_length(v_state #> '{draft,tree,categories}') = 3, 'category created');

  -- Modifier rules.
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_modifier_group(%L, %s, %L::jsonb)', c_a, v_rev,
    '{"name": "Ponto", "min_selections": 2, "max_selections": 2, "required": true, "options": [{"name": "Mal passado"}]}'), 'MP-MENU-422-MODIFIER_RULES');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_modifier_group(%L, %s, %L::jsonb)', c_a, v_rev,
    '{"name": "Ponto", "min_selections": 2, "max_selections": 1, "options": [{"name": "A"}, {"name": "B"}]}'), 'MP-MENU-422-MODIFIER_RULES');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_modifier_group(%L, %s, %L::jsonb)', c_a, v_rev,
    '{"name": "Extra", "options": [{"name": "Bacon", "price_adjustment_cents": 1.5}]}'), 'MP-MENU-400-PRICE');
  v_state := pedidos.mobipedidos_menu_upsert_modifier_group(c_a, v_rev, jsonb_build_object(
    'id', c_new_group, 'name', 'Ponto', 'min_selections', 1, 'max_selections', 1, 'required', true,
    'options', jsonb_build_array(jsonb_build_object('name', 'Mal passado'), jsonb_build_object('name', 'Bem passado', 'price_adjustment_cents', 0))));
  v_rev := (v_state #>> '{draft,revision}')::integer;
  v_state := pedidos.mobipedidos_menu_set_product_groups(c_a, v_rev, v_xsalada,
    array[c_new_group, (v_state #>> '{draft,tree,categories,0,products,0,modifier_group_ids,0}')::uuid]);
  v_rev := (v_state #>> '{draft,revision}')::integer;
  perform pg_temp.ok((v_state #>> '{draft,tree,categories,0,products,0,modifier_group_ids,0}')::uuid = c_new_group, 'groups attached in order');

  -- Reorder: Bebidas first.
  v_state := pedidos.mobipedidos_menu_reorder(c_a, v_rev, 'categories', null, array[v_bebidas, v_lanches]);
  v_rev := (v_state #>> '{draft,revision}')::integer;
  perform pg_temp.ok((v_state #>> '{draft,tree,categories,0,id}')::uuid = v_bebidas, 'categories reordered');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_reorder(%L, %s, %L, %L, %L::uuid[])', c_a, v_rev, 'products', v_lanches,
    array[c_new_product]::text), 'MP-MENU-404-NOT_FOUND');

  -- Archive the new empty category (it is excluded from the snapshot).
  v_state := pedidos.mobipedidos_menu_set_archived(c_a, v_rev, 'category',
    (select id from pedidos.categories where menu_version_id = v_draft and name = 'Sobremesas'), true);
  v_rev := (v_state #>> '{draft,revision}')::integer;

  -- Manager cannot publish.
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_publish_draft(%L, %s)', c_a, v_rev), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Cross-tenant ids: B's draft cannot reference A's rows.
  perform pg_temp.login(c_owner_b);
  v_state := pedidos.mobipedidos_menu_open_draft(c_b);
  perform pg_temp.ok(v_state #>> '{draft,base_menu_version_id}' is null and (v_state #>> '{draft,revision}')::integer = 0, 'B draft starts empty');
  v_state := pedidos.mobipedidos_menu_upsert_category(c_b, 0, '{"name": "B"}'::jsonb);
  v_b_category := (v_state #>> '{draft,tree,categories,0,id}')::uuid;
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, 1, %L::jsonb)', c_b,
    jsonb_build_object('category_id', v_lanches, 'name', 'Intruso', 'price_cents', 1)), 'MP-MENU-404-NOT_FOUND');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_product(%L, 1, %L::jsonb)', c_b,
    jsonb_build_object('id', v_xsalada, 'category_id', v_b_category, 'name', 'Intruso', 'price_cents', 1)), 'MP-MENU-409-ID_CONFLICT');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_set_product_groups(%L, 1, %L, %L::uuid[])', c_b, v_xsalada,
    array[c_new_group]::text), 'MP-MENU-404-NOT_FOUND');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_delete_modifier_group(%L, 1, %L)', c_b, c_new_group), 'MP-MENU-404-NOT_FOUND');
  -- Empty menu cannot be published.
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_publish_draft(%L, 1)', c_b), 'MP-MENU-422-EMPTY_MENU');
  perform pg_temp.logout();
  perform pg_temp.ok((select price_cents from pedidos.products where id = v_xsalada) = 2500, 'A draft untouched by B');

  -- Owner publishes.
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_publish_draft(%L, %s)', c_a, v_rev + 1), 'MP-MENU-409-VERSION_CONFLICT');
  v_receipt := pedidos.mobipedidos_menu_publish_draft(c_a, v_rev);
  perform pg_temp.logout();

  perform pg_temp.ok((v_receipt ->> 'menu_version_id')::uuid = v_draft and (v_receipt ->> 'version')::integer = 2
    and length(v_receipt ->> 'etag') = 64 and (v_receipt ->> 'previous_menu_version_id')::uuid = v_v1, 'publish receipt');
  perform pg_temp.ok((select status from pedidos.menu_versions where id = v_v1) = 'archived', 'v1 archived');
  perform pg_temp.ok((select status = 'published' and snapshot_etag = v_receipt ->> 'etag' from pedidos.menu_versions where id = v_draft), 'draft is now published');
  perform pg_temp.ok((select count(*) from pedidos.menu_versions where restaurant_id = c_a and status = 'published') = 1, 'one published version');

  -- Storefront reflects the new version.
  execute 'set local role anon';
  v_store := pedidos.mobipedidos_public_storefront('r2e-loja-a');
  execute 'reset role';
  perform pg_temp.ok((v_store #>> '{menu,menu_version_id}')::uuid = v_draft and v_store #>> '{menu,etag}' = v_receipt ->> 'etag', 'storefront serves the published draft');
  perform pg_temp.ok(jsonb_array_length(v_store #> '{menu,categories}') = 2, 'archived category hidden');
  perform pg_temp.ok(v_store #>> '{menu,categories,0,name}' = 'Bebidas', 'storefront order follows the reorder');
  perform pg_temp.ok((v_store #>> '{menu,categories,1,products,0,price_cents}')::bigint = 2500
    and v_store #>> '{menu,categories,1,products,0,image_url}' = 'https://cdn.example.test/x-salada.png', 'storefront price and image');
  perform pg_temp.ok(v_store #>> '{menu,categories,1,products,0,modifier_groups,0,name}' = 'Ponto', 'storefront modifier order');
  perform pg_temp.ok((v_store #>> '{menu,categories,0,products,1,available}')::boolean = false, 'unavailable product listed');

  -- Published version is immutable.
  perform pg_temp.expect_error(format('update pedidos.products set price_cents = 1 where id = %L', v_xsalada), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('update pedidos.menu_versions set snapshot = %L::jsonb where id = %L', '{}', v_draft), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('update pedidos.modifier_groups set name = %L where id = %L', 'X', c_new_group), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_publish_draft(%L, %s)', c_a, v_rev), 'MP-MENU-404-NO_DRAFT');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_upsert_category(%L, %s, %L::jsonb)', c_a, v_rev, '{"name": "Y"}'), 'MP-MENU-404-NO_DRAFT');
  perform pg_temp.ok(pedidos.mobipedidos_menu_editor_state(c_a) -> 'draft' = 'null'::jsonb, 'no draft after publish');
  perform pg_temp.logout();

  -- Evidence: audit trail and outbox event.
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where restaurant_id = c_a) >= v_audit_before + 9, 'audit entries written');
  perform pg_temp.ok(exists (select 1 from pedidos_private.audit_log where restaurant_id = c_a and action = 'menu.draft.publish'
    and actor_user_id = c_owner and entity_id = v_draft), 'publish audited');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where restaurant_id = c_a
    and event_type = 'mobipedidos.menu.published.v1' and aggregate_id = v_draft) = 1, 'outbox event enqueued');

  -- Next draft copies version 2; a JSON publication in between makes it stale.
  perform pg_temp.login(c_admin);
  v_state := pedidos.mobipedidos_menu_open_draft(c_a);
  perform pg_temp.ok((v_state #>> '{draft,base_menu_version_id}')::uuid = v_draft
    and (v_state #>> '{draft,version}')::integer = 3, 'second draft based on version 2');
  perform pg_temp.ok((select count(*) from pedidos.modifier_groups g where g.menu_version_id = (v_state #>> '{draft,menu_version_id}')::uuid) = 2, 'both groups cloned');
  perform pg_temp.logout();

  execute 'set local role service_role';
  perform pedidos.mobipedidos_publish_menu(c_a, '{"categories": [{"name": "Unica", "products": [{"name": "Prato", "price_cents": 100}]}]}'::jsonb);
  execute 'reset role';

  perform pg_temp.login(c_admin);
  v_state := pedidos.mobipedidos_menu_editor_state(c_a);
  perform pg_temp.ok((v_state ->> 'stale_base')::boolean, 'draft marked stale');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_menu_publish_draft(%L, 0)', c_a), 'MP-MENU-409-STALE_DRAFT');
  v_state := pedidos.mobipedidos_menu_discard_draft(c_a, 0);
  perform pg_temp.ok(v_state -> 'draft' = 'null'::jsonb, 'draft discarded');
  perform pg_temp.ok((select count(*) from pedidos.menu_versions where restaurant_id = c_a and status = 'draft') = 0, 'draft rows removed');
  v_state := pedidos.mobipedidos_menu_open_draft(c_a);
  perform pg_temp.ok((v_state #>> '{draft,version}')::integer = 5 and (v_state ->> 'stale_base')::boolean = false, 'fresh draft after discard');
  perform pg_temp.logout();
end;
$$;

select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_menu_open_draft(uuid)', 'execute'), 'anon cannot open drafts');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_menu_publish_draft(uuid, integer)', 'execute'), 'anon cannot publish drafts');
select pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_menu_publish_draft(uuid, integer)', 'execute'), 'authenticated may call (role checked inside)');
select pg_temp.ok(not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_menu_state(uuid)', 'execute'), 'internal helpers are not exposed');

select pass('pedidos_menu_drafts: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_menu_drafts_ok' as result;
