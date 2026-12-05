-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261018100100_mobipedidos_storefront_menu_v1.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- WS-3 / round 1: public storefront, order tracking and menu publication.
-- Implements docs/v2/contracts/ROUND1-CONTRACT.md sections 1, 3 and 5.
--
-- Rollback: drop the three public functions and the internal snapshot builder;
-- drop index menu_versions_one_published_idx.

begin;

-- One published version per menu (publish_menu also archives every other
-- published version of the restaurant before publishing the new one).
create unique index if not exists menu_versions_one_published_idx
  on pedidos.menu_versions (menu_id) where status = 'published';

-- ---------------------------------------------------------------------------
-- Snapshot builder: the categories tree of one menu version, in the exact
-- storefront contract shape. Only active categories/products/options appear;
-- products keep their `available` flag so the UI can show "esgotado".
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_menu_categories(p_menu_version_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c.id,
    'name', c.name,
    'description', c.description,
    'sort_order', c.sort_order,
    'products', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id,
        'name', p.name,
        'description', p.description,
        'price_cents', p.price_cents,
        'available', p.available,
        'sort_order', p.sort_order,
        'modifier_groups', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id', g.id,
            'name', g.name,
            'min_selections', g.min_selections,
            'max_selections', g.max_selections,
            'required', g.required,
            'options', (
              select coalesce(jsonb_agg(jsonb_build_object(
                'id', o.id,
                'name', o.name,
                'price_adjustment_cents', o.price_adjustment_cents
              ) order by o.sort_order, o.name, o.id), '[]'::jsonb)
              from pedidos.modifier_options o
              where o.modifier_group_id = g.id and o.active
            )
          ) order by pmg.sort_order, g.name, g.id), '[]'::jsonb)
          from pedidos.product_modifier_groups pmg
          join pedidos.modifier_groups g on g.id = pmg.modifier_group_id
          where pmg.product_id = p.id
        )
      ) order by p.sort_order, p.name, p.id), '[]'::jsonb)
      from pedidos.products p
      where p.category_id = c.id and p.menu_version_id = p_menu_version_id and p.active
    )
  ) order by c.sort_order, c.name, c.id), '[]'::jsonb)
  from pedidos.categories c
  where c.menu_version_id = p_menu_version_id and c.active;
$$;

-- ---------------------------------------------------------------------------
-- 1. pedidos.mobipedidos_public_storefront(p_slug) — anon + authenticated.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_public_storefront(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_settings pedidos.store_settings%rowtype;
  v_config jsonb;
  v_version pedidos.menu_versions%rowtype;
  v_categories jsonb;
  v_etag text;
  v_hours jsonb;
  v_zones jsonb;
begin
  if p_slug is null or length(p_slug) > 120 or p_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select r.* into v_restaurant
  from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.slug = p_slug and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select mv.* into v_version
  from pedidos.menu_versions mv
  where mv.id = pedidos_private.mobipedidos_current_menu_version(v_restaurant.id);
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select s.* into v_settings from pedidos.store_settings s where s.restaurant_id = v_restaurant.id;
  v_config := coalesce(v_settings.config, '{}'::jsonb);

  if jsonb_typeof(v_version.snapshot -> 'categories') = 'array' then
    v_categories := v_version.snapshot -> 'categories';
  else
    v_categories := pedidos_private.mobipedidos_menu_categories(v_version.id);
  end if;
  v_etag := coalesce(v_version.snapshot_etag, pedidos_private.mobipedidos_sha256(v_categories::text));

  select coalesce(jsonb_agg(jsonb_build_object(
    'day_of_week', h.day_of_week,
    'opens_at', left(h.opens_at::text, 5),
    'closes_at', left(h.closes_at::text, 5),
    'is_closed', h.is_closed
  ) order by h.day_of_week), '[]'::jsonb)
  into v_hours
  from pedidos.business_hours h
  where h.restaurant_id = v_restaurant.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', z.id,
    'name', z.name,
    'fee_cents', z.fee_cents,
    'min_minutes', z.min_minutes,
    'max_minutes', z.max_minutes,
    'postal_code_prefixes', case
      when jsonb_typeof(z.boundary -> 'postal_code_prefixes') = 'array' then z.boundary -> 'postal_code_prefixes'
      else '[]'::jsonb
    end
  ) order by z.name, z.id), '[]'::jsonb)
  into v_zones
  from pedidos.delivery_zones z
  where z.restaurant_id = v_restaurant.id and z.is_active;

  return jsonb_build_object(
    'restaurant', jsonb_build_object(
      'id', v_restaurant.id,
      'slug', v_restaurant.slug,
      'name', v_restaurant.name,
      'timezone', v_restaurant.timezone
    ),
    'store', jsonb_build_object(
      -- accepting_orders also reflects the entitlement, because checkout
      -- would reject the order anyway (MP-ORDER-402-ENTITLEMENT).
      'accepting_orders', coalesce(v_settings.accepting_orders, true)
        and pedidos_private.mobipedidos_entitlement_active(v_restaurant.id),
      'open_now', pedidos_private.mobipedidos_store_is_open(v_restaurant.id, now()),
      'min_order_cents', coalesce(v_settings.min_order_cents, 0),
      'avg_preparation_minutes', coalesce(v_settings.avg_preparation_minutes, 30),
      'delivery_enabled', pedidos_private.mobipedidos_config_flag(v_config, 'delivery_enabled', true),
      'pickup_enabled', pedidos_private.mobipedidos_config_flag(v_config, 'pickup_enabled', true),
      'payment_methods', pedidos_private.mobipedidos_payment_methods(v_config),
      'hours', v_hours
    ),
    'menu', jsonb_build_object(
      'menu_version_id', v_version.id,
      'etag', v_etag,
      'categories', v_categories
    ),
    'delivery_zones', v_zones
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. pedidos.mobipedidos_track_order(p_tracking_token) — anon + authenticated.
-- Returns no PII: no customer name, phone, address or notes.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_track_order(p_tracking_token text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_restaurant pedidos.restaurants%rowtype;
  v_items jsonb;
  v_history jsonb;
begin
  if p_tracking_token is null or p_tracking_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception 'MP-TRACK-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select o.* into v_order
  from pedidos.orders o
  where o.tracking_token_hash = pedidos_private.mobipedidos_sha256(p_tracking_token);
  if not found then
    raise exception 'MP-TRACK-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select r.* into v_restaurant from pedidos.restaurants r where r.id = v_order.restaurant_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'name', i.product_name,
    'quantity', i.quantity,
    'modifiers', (
      select coalesce(jsonb_agg(m.option_name order by m.modifier_name, m.option_name), '[]'::jsonb)
      from pedidos.order_item_modifiers m
      where m.order_item_id = i.id
    )
  ) order by i.created_at, i.id), '[]'::jsonb)
  into v_items
  from pedidos.order_items i
  where i.order_id = v_order.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'status', h.to_status,
    'at', h.occurred_at
  ) order by h.event_cursor), '[]'::jsonb)
  into v_history
  from pedidos.order_status_history h
  where h.order_id = v_order.id;

  return jsonb_build_object(
    'order_number', v_order.order_number,
    'status', v_order.status,
    'order_type', v_order.order_type,
    'created_at', v_order.created_at,
    'estimated_minutes', v_order.estimated_minutes,
    'restaurant', jsonb_build_object('name', v_restaurant.name, 'slug', v_restaurant.slug),
    'amounts', jsonb_build_object(
      'subtotal_cents', v_order.subtotal_cents,
      'delivery_fee_cents', v_order.delivery_fee_cents,
      'discount_cents', v_order.discount_cents,
      'total_cents', v_order.total_cents
    ),
    'items', v_items,
    'history', v_history
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Caller check for service-only paths: a service_role JWT (PostgREST sets
-- both the role GUC and the claims) or a superuser session (migrations).
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_is_service_caller()
returns boolean
language sql stable security definer set search_path = ''
as $$
  -- SECURITY DEFINER changes current_user but not the `role` setting, so the
  -- caller's SET ROLE (done by PostgREST) is still visible here.
  select case
    when coalesce(current_setting('role', true), 'none') in ('anon', 'authenticated') then false
    when coalesce(current_setting('role', true), 'none') = 'service_role' then true
    when coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '') = 'service_role' then true
    else exists (select 1 from pg_catalog.pg_roles r where r.rolname = session_user and r.rolsuper)
  end;
$$;

-- ---------------------------------------------------------------------------
-- 5. pedidos.mobipedidos_publish_menu(p_restaurant_id, p_menu)
--    service_role, or authenticated merchant_owner / merchant_admin.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_publish_menu(p_restaurant_id uuid, p_menu jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_restaurant pedidos.restaurants%rowtype;
  v_menu pedidos.menus%rowtype;
  v_menu_name text;
  v_version integer;
  v_version_id uuid := gen_random_uuid();
  v_category jsonb;
  v_category_index bigint;
  v_category_id uuid;
  v_product jsonb;
  v_product_index bigint;
  v_product_id uuid;
  v_group jsonb;
  v_group_index bigint;
  v_group_id uuid;
  v_option jsonb;
  v_option_index bigint;
  v_min integer;
  v_max integer;
  v_categories jsonb;
  v_etag text;
  v_snapshot jsonb;
begin
  -- Authorization.
  if v_uid is not null then
    if not exists (
      select 1 from pedidos.memberships m
      where m.user_id = v_uid and m.restaurant_id = p_restaurant_id and m.status = 'active'
        and m.role in ('merchant_owner', 'merchant_admin')
    ) then
      raise exception 'MP-MENU-403-FORBIDDEN' using errcode = 'P0001';
    end if;
  elsif not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-MENU-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  -- Serialize publications per restaurant.
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id for update;
  if not found then
    raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  -- Validation (whole document before any write).
  if p_menu is null or jsonb_typeof(p_menu) <> 'object'
    or (p_menu ? 'name' and jsonb_typeof(p_menu -> 'name') not in ('string', 'null'))
    or jsonb_typeof(p_menu -> 'categories') is distinct from 'array'
    or jsonb_array_length(p_menu -> 'categories') not between 1 and 100 then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_menu_name := coalesce(nullif(btrim(p_menu ->> 'name'), ''), 'Cardápio');
  if length(v_menu_name) > 160 then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;

  for v_category in select c.value from jsonb_array_elements(p_menu -> 'categories') as c(value) loop
    if jsonb_typeof(v_category) is distinct from 'object'
      or jsonb_typeof(v_category -> 'name') is distinct from 'string'
      or length(btrim(v_category ->> 'name')) not between 1 and 160
      or (v_category ? 'description' and jsonb_typeof(v_category -> 'description') not in ('string', 'null'))
      or length(v_category ->> 'description') > 1000
      or (v_category ? 'products' and jsonb_typeof(v_category -> 'products') not in ('array', 'null'))
      or jsonb_array_length(case when jsonb_typeof(v_category -> 'products') = 'array' then v_category -> 'products' else '[]'::jsonb end) > 300 then
      raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
    end if;
    for v_product in
      select p.value from jsonb_array_elements(
        case when jsonb_typeof(v_category -> 'products') = 'array' then v_category -> 'products' else '[]'::jsonb end
      ) as p(value)
    loop
      if jsonb_typeof(v_product) is distinct from 'object'
        or jsonb_typeof(v_product -> 'name') is distinct from 'string'
        or length(btrim(v_product ->> 'name')) not between 1 and 180
        or (v_product ? 'description' and jsonb_typeof(v_product -> 'description') not in ('string', 'null'))
        or length(v_product ->> 'description') > 2000
        or jsonb_typeof(v_product -> 'price_cents') is distinct from 'number'
        or not coalesce(v_product ->> 'price_cents' ~ '^[0-9]{1,9}$', false)
        or (v_product ? 'available' and jsonb_typeof(v_product -> 'available') not in ('boolean', 'null'))
        or (v_product ? 'modifier_groups' and jsonb_typeof(v_product -> 'modifier_groups') not in ('array', 'null'))
        or jsonb_array_length(case when jsonb_typeof(v_product -> 'modifier_groups') = 'array' then v_product -> 'modifier_groups' else '[]'::jsonb end) > 20 then
        raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
      end if;
      for v_group in
        select g.value from jsonb_array_elements(
          case when jsonb_typeof(v_product -> 'modifier_groups') = 'array' then v_product -> 'modifier_groups' else '[]'::jsonb end
        ) as g(value)
      loop
        if jsonb_typeof(v_group) is distinct from 'object'
          or jsonb_typeof(v_group -> 'name') is distinct from 'string'
          or length(btrim(v_group ->> 'name')) not between 1 and 160
          or (v_group ? 'min_selections' and not coalesce(jsonb_typeof(v_group -> 'min_selections') = 'number' and v_group ->> 'min_selections' ~ '^[0-9]{1,2}$', false))
          or (v_group ? 'max_selections' and not coalesce(jsonb_typeof(v_group -> 'max_selections') = 'number' and v_group ->> 'max_selections' ~ '^[0-9]{1,2}$', false))
          or (v_group ? 'required' and jsonb_typeof(v_group -> 'required') not in ('boolean', 'null'))
          or jsonb_typeof(v_group -> 'options') is distinct from 'array'
          or jsonb_array_length(v_group -> 'options') not between 1 and 50 then
          raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
        end if;
        v_min := coalesce((v_group ->> 'min_selections')::integer, 0);
        v_max := coalesce((v_group ->> 'max_selections')::integer, 1);
        if v_max < v_min or v_max < 1
          or (coalesce((v_group ->> 'required')::boolean, false) and v_max < 1)
          or greatest(v_min, case when coalesce((v_group ->> 'required')::boolean, false) then 1 else 0 end)
             > jsonb_array_length(v_group -> 'options') then
          raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
        end if;
        for v_option in select o.value from jsonb_array_elements(v_group -> 'options') as o(value) loop
          if jsonb_typeof(v_option) is distinct from 'object'
            or jsonb_typeof(v_option -> 'name') is distinct from 'string'
            or length(btrim(v_option ->> 'name')) not between 1 and 160
            or (v_option ? 'price_adjustment_cents' and not coalesce(
              jsonb_typeof(v_option -> 'price_adjustment_cents') = 'number'
              and v_option ->> 'price_adjustment_cents' ~ '^-?[0-9]{1,9}$', false)) then
            raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
          end if;
        end loop;
      end loop;
    end loop;
  end loop;

  -- Menu container: one active menu per restaurant in round 1.
  select m.* into v_menu
  from pedidos.menus m
  where m.restaurant_id = p_restaurant_id and m.is_active
  order by m.created_at, m.id
  limit 1
  for update;
  if not found then
    insert into pedidos.menus (restaurant_id, name)
    values (p_restaurant_id, v_menu_name)
    returning * into v_menu;
  elsif v_menu.name is distinct from v_menu_name then
    update pedidos.menus set name = v_menu_name where id = v_menu.id returning * into v_menu;
  end if;

  select coalesce(max(mv.version), 0) + 1 into v_version
  from pedidos.menu_versions mv
  where mv.menu_id = v_menu.id;

  insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status)
  values (v_version_id, p_restaurant_id, v_menu.id, v_version, 'draft');

  for v_category, v_category_index in
    select c.value, c.ordinality from jsonb_array_elements(p_menu -> 'categories') with ordinality as c(value, ordinality)
  loop
    insert into pedidos.categories (restaurant_id, menu_version_id, name, description, sort_order)
    values (
      p_restaurant_id, v_version_id, btrim(v_category ->> 'name'),
      nullif(btrim(v_category ->> 'description'), ''), (v_category_index - 1)::integer
    )
    returning id into v_category_id;

    for v_product, v_product_index in
      select p.value, p.ordinality from jsonb_array_elements(
        case when jsonb_typeof(v_category -> 'products') = 'array' then v_category -> 'products' else '[]'::jsonb end
      ) with ordinality as p(value, ordinality)
    loop
      insert into pedidos.products (
        restaurant_id, menu_version_id, category_id, name, description, price_cents, available, sort_order
      ) values (
        p_restaurant_id, v_version_id, v_category_id, btrim(v_product ->> 'name'),
        nullif(btrim(v_product ->> 'description'), ''), (v_product ->> 'price_cents')::bigint,
        coalesce((v_product ->> 'available')::boolean, true), (v_product_index - 1)::integer
      )
      returning id into v_product_id;

      for v_group, v_group_index in
        select g.value, g.ordinality from jsonb_array_elements(
          case when jsonb_typeof(v_product -> 'modifier_groups') = 'array' then v_product -> 'modifier_groups' else '[]'::jsonb end
        ) with ordinality as g(value, ordinality)
      loop
        insert into pedidos.modifier_groups (restaurant_id, name, min_selections, max_selections, required)
        values (
          p_restaurant_id, btrim(v_group ->> 'name'),
          coalesce((v_group ->> 'min_selections')::smallint, 0::smallint),
          coalesce((v_group ->> 'max_selections')::smallint, 1::smallint),
          coalesce((v_group ->> 'required')::boolean, false)
        )
        returning id into v_group_id;

        insert into pedidos.product_modifier_groups (product_id, modifier_group_id, sort_order)
        values (v_product_id, v_group_id, (v_group_index - 1)::integer);

        for v_option, v_option_index in
          select o.value, o.ordinality from jsonb_array_elements(v_group -> 'options') with ordinality as o(value, ordinality)
        loop
          insert into pedidos.modifier_options (modifier_group_id, name, price_adjustment_cents, sort_order)
          values (
            v_group_id, btrim(v_option ->> 'name'),
            coalesce((v_option ->> 'price_adjustment_cents')::bigint, 0), (v_option_index - 1)::integer
          );
        end loop;
      end loop;
    end loop;
  end loop;

  v_categories := pedidos_private.mobipedidos_menu_categories(v_version_id);
  v_etag := pedidos_private.mobipedidos_sha256(v_categories::text);
  v_snapshot := jsonb_build_object(
    'schema_version', 1,
    'menu_version_id', v_version_id,
    'version', v_version,
    'categories', v_categories
  );

  -- Archive first: the partial unique index allows one published per menu.
  update pedidos.menu_versions
  set status = 'archived', published_at = null
  where restaurant_id = p_restaurant_id and status = 'published';

  update pedidos.menu_versions
  set status = 'published', published_at = now(), snapshot = v_snapshot, snapshot_etag = v_etag
  where id = v_version_id;

  return jsonb_build_object('menu_version_id', v_version_id, 'version', v_version, 'etag', v_etag);
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants (revoke Supabase's default EXECUTE first).
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_menu_categories(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_is_service_caller() from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_public_storefront(text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_public_storefront(text) to anon, authenticated;

revoke all on function pedidos.mobipedidos_track_order(text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_track_order(text) to anon, authenticated;

revoke all on function pedidos.mobipedidos_publish_menu(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_publish_menu(uuid, jsonb) to authenticated, service_role;

commit;
