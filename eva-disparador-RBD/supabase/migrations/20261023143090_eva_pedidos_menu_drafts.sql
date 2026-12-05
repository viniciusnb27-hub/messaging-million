-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261019120000_mobipedidos_menu_drafts.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- R2-E / round 2: menu editor with draft and publication.
--
-- Model
-- * One editor draft per restaurant: a `menu_versions` row with
--   status = 'draft' in the restaurant's active menu. It is opened by
--   `mobipedidos_menu_open_draft`, which copies the current published version
--   (categories, products, modifier groups/options and links) into new rows.
--   Every copied row keeps `origin_id` = the id of the published row it came
--   from, so the editor can show a diff (added / changed / removed).
-- * Modifier groups are restaurant-level rows; draft groups are tagged with
--   `modifier_groups.menu_version_id` so a command can only touch groups of
--   the draft. Published groups stay frozen by the append-only guards
--   (20261018100200).
-- * Optimistic concurrency: `menu_versions.draft_revision`. Every command takes
--   `p_expected_revision`, locks the draft row and bumps the revision.
-- * Publication (`mobipedidos_menu_publish_draft`) validates the draft, builds
--   the same snapshot/etag as `mobipedidos_publish_menu`, archives the
--   previous published version and flips the draft to published. The
--   published row and its catalog rows become immutable through the existing
--   guards. It enqueues `mobipedidos.menu.published.v1` in the outbox (no PII).
-- * `mobipedidos_publish_menu` (contract §5, JSON import) is unchanged. If it
--   publishes while an editor draft exists, the draft becomes stale
--   (`base_menu_version_id` differs from the current published version) and
--   must be discarded before publishing (MP-MENU-409-STALE_DRAFT).
-- * Products gain an optional `image_url` (https only), included in the
--   storefront snapshot as an additive key.
--
-- Commands are SECURITY DEFINER with search_path = '', executable by
-- authenticated only. Editing: merchant_owner, merchant_admin, manager.
-- Publishing: merchant_owner, merchant_admin (same as contract §5).
-- Every command writes pedidos_private.audit_log.
--
-- Rollback (no data to migrate; drafts are disposable):
--   drop function pedidos.mobipedidos_menu_editor_state(uuid),
--     pedidos.mobipedidos_menu_open_draft(uuid),
--     pedidos.mobipedidos_menu_upsert_category(uuid, integer, jsonb),
--     pedidos.mobipedidos_menu_upsert_product(uuid, integer, jsonb),
--     pedidos.mobipedidos_menu_upsert_modifier_group(uuid, integer, jsonb),
--     pedidos.mobipedidos_menu_delete_modifier_group(uuid, integer, uuid),
--     pedidos.mobipedidos_menu_set_archived(uuid, integer, text, uuid, boolean),
--     pedidos.mobipedidos_menu_set_product_groups(uuid, integer, uuid, uuid[]),
--     pedidos.mobipedidos_menu_reorder(uuid, integer, text, uuid, uuid[]),
--     pedidos.mobipedidos_menu_discard_draft(uuid, integer),
--     pedidos.mobipedidos_menu_publish_draft(uuid, integer);
--   drop function pedidos_private.mobipedidos_menu_tree(uuid),
--     pedidos_private.mobipedidos_menu_state(uuid),
--     pedidos_private.mobipedidos_menu_authorize(uuid, pedidos.membership_role[]),
--     pedidos_private.mobipedidos_menu_lock_draft(uuid, integer, pedidos.membership_role[]),
--     pedidos_private.mobipedidos_menu_touch(pedidos.menu_versions, uuid, text, text, uuid, jsonb, jsonb),
--     pedidos_private.mobipedidos_menu_text(jsonb, text, integer, boolean),
--     pedidos_private.mobipedidos_menu_cents(jsonb, boolean),
--     pedidos_private.mobipedidos_menu_small_int(jsonb, integer, integer, integer),
--     pedidos_private.mobipedidos_menu_uuid(jsonb, text);
--   delete the remaining draft rows (status = 'draft'), then
--   alter table pedidos.products drop column image_url, drop column origin_id;
--   alter table pedidos.categories drop column origin_id;
--   alter table pedidos.modifier_options drop column origin_id;
--   alter table pedidos.modifier_groups drop column origin_id, drop column menu_version_id;
--   alter table pedidos.menu_versions drop column draft_revision, drop column base_menu_version_id;
--   and re-create pedidos_private.mobipedidos_menu_categories from 20261018100100.

begin;

-- ---------------------------------------------------------------------------
-- Schema (additive, nullable or defaulted).
-- ---------------------------------------------------------------------------
alter table pedidos.menu_versions
  add column if not exists draft_revision integer not null default 0 check (draft_revision >= 0),
  add column if not exists base_menu_version_id uuid references pedidos.menu_versions(id);

alter table pedidos.categories add column if not exists origin_id uuid;
alter table pedidos.products add column if not exists origin_id uuid;
alter table pedidos.products add column if not exists image_url text;
alter table pedidos.products
  add constraint products_image_url_check
  check (image_url is null or (length(image_url) <= 2048 and image_url ~ '^https://[^[:space:]]+$'));
alter table pedidos.modifier_groups add column if not exists origin_id uuid;
alter table pedidos.modifier_groups add column if not exists menu_version_id uuid references pedidos.menu_versions(id);
alter table pedidos.modifier_options add column if not exists origin_id uuid;

-- Covering (non-partial) indexes for the new FKs (required by v2_pii_scope.sql, R2-C).
create index if not exists menu_versions_base_menu_version_idx
  on pedidos.menu_versions (base_menu_version_id);
create index if not exists modifier_groups_menu_version_idx
  on pedidos.modifier_groups (menu_version_id);

-- ---------------------------------------------------------------------------
-- Storefront snapshot builder: same shape as round 1 plus `image_url`.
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
        'image_url', p.image_url,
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
-- Editor tree of one version (draft or published), including archived rows.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_menu_tree(p_menu_version_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'categories', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', c.id,
        'origin_id', c.origin_id,
        'name', c.name,
        'description', c.description,
        'sort_order', c.sort_order,
        'active', c.active,
        'products', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id', p.id,
            'origin_id', p.origin_id,
            'category_id', p.category_id,
            'name', p.name,
            'description', p.description,
            'price_cents', p.price_cents,
            'image_url', p.image_url,
            'available', p.available,
            'active', p.active,
            'sort_order', p.sort_order,
            'modifier_group_ids', (
              select coalesce(jsonb_agg(pmg.modifier_group_id order by pmg.sort_order, pmg.modifier_group_id), '[]'::jsonb)
              from pedidos.product_modifier_groups pmg
              where pmg.product_id = p.id
            )
          ) order by p.sort_order, p.name, p.id), '[]'::jsonb)
          from pedidos.products p
          where p.category_id = c.id and p.menu_version_id = p_menu_version_id
        )
      ) order by c.sort_order, c.name, c.id), '[]'::jsonb)
      from pedidos.categories c
      where c.menu_version_id = p_menu_version_id
    ),
    'modifier_groups', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', g.id,
        'origin_id', g.origin_id,
        'name', g.name,
        'min_selections', g.min_selections,
        'max_selections', g.max_selections,
        'required', g.required,
        'options', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id', o.id,
            'origin_id', o.origin_id,
            'name', o.name,
            'price_adjustment_cents', o.price_adjustment_cents,
            'active', o.active,
            'sort_order', o.sort_order
          ) order by o.sort_order, o.name, o.id), '[]'::jsonb)
          from pedidos.modifier_options o
          where o.modifier_group_id = g.id
        )
      ) order by g.name, g.id), '[]'::jsonb)
      from pedidos.modifier_groups g
      where g.menu_version_id = p_menu_version_id
         or exists (
           select 1
           from pedidos.product_modifier_groups pmg
           join pedidos.products p on p.id = pmg.product_id
           where pmg.modifier_group_id = g.id and p.menu_version_id = p_menu_version_id
         )
    )
  );
$$;

-- ---------------------------------------------------------------------------
-- Editor state: draft (if any) + current published version.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_menu_state(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_menu pedidos.menus%rowtype;
  v_draft pedidos.menu_versions%rowtype;
  v_published pedidos.menu_versions%rowtype;
  v_published_id uuid;
  v_draft_json jsonb := null;
  v_published_json jsonb := null;
begin
  select m.* into v_menu
  from pedidos.menus m
  where m.restaurant_id = p_restaurant_id and m.is_active
  order by m.created_at, m.id
  limit 1;

  v_published_id := pedidos_private.mobipedidos_current_menu_version(p_restaurant_id);
  if v_published_id is not null then
    select mv.* into v_published from pedidos.menu_versions mv where mv.id = v_published_id;
    v_published_json := jsonb_build_object(
      'menu_version_id', v_published.id,
      'version', v_published.version,
      'published_at', v_published.published_at,
      'etag', v_published.snapshot_etag,
      'tree', pedidos_private.mobipedidos_menu_tree(v_published.id)
    );
  end if;

  if v_menu.id is not null then
    select mv.* into v_draft
    from pedidos.menu_versions mv
    where mv.menu_id = v_menu.id and mv.restaurant_id = p_restaurant_id and mv.status = 'draft'
    order by mv.created_at, mv.id
    limit 1;
    if v_draft.id is not null then
      v_draft_json := jsonb_build_object(
        'menu_version_id', v_draft.id,
        'version', v_draft.version,
        'revision', v_draft.draft_revision,
        'base_menu_version_id', v_draft.base_menu_version_id,
        'created_at', v_draft.created_at,
        'tree', pedidos_private.mobipedidos_menu_tree(v_draft.id)
      );
    end if;
  end if;

  return jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'menu', case when v_menu.id is null then null else jsonb_build_object('id', v_menu.id, 'name', v_menu.name) end,
    'draft', v_draft_json,
    'published', v_published_json,
    'stale_base', v_draft.id is not null and v_draft.base_menu_version_id is distinct from v_published_id,
    'can_publish', pedidos_private.has_restaurant_role(
      p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[])
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Helpers.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_menu_authorize(
  p_restaurant_id uuid,
  p_roles pedidos.membership_role[]
) returns pedidos.restaurants
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
begin
  if pedidos_private.current_user_id() is null or p_restaurant_id is null
    or not pedidos_private.has_restaurant_role(p_restaurant_id, p_roles) then
    raise exception 'MP-MENU-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_restaurant.id is null then
    raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  return v_restaurant;
end;
$$;

-- Authorizes, locks the restaurant's draft and checks the expected revision.
create or replace function pedidos_private.mobipedidos_menu_lock_draft(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_roles pedidos.membership_role[]
) returns pedidos.menu_versions
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_draft pedidos.menu_versions%rowtype;
begin
  v_restaurant := pedidos_private.mobipedidos_menu_authorize(p_restaurant_id, p_roles);

  select mv.* into v_draft
  from pedidos.menu_versions mv
  join pedidos.menus m on m.id = mv.menu_id
  where mv.restaurant_id = v_restaurant.id and mv.status = 'draft' and m.is_active
  order by mv.created_at, mv.id
  limit 1
  for update of mv;
  if v_draft.id is null then
    raise exception 'MP-MENU-404-NO_DRAFT' using errcode = 'P0001';
  end if;
  if p_expected_revision is null or p_expected_revision <> v_draft.draft_revision then
    raise exception 'MP-MENU-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;
  return v_draft;
end;
$$;

-- Bumps the draft revision and writes the audit entry.
create or replace function pedidos_private.mobipedidos_menu_touch(
  p_draft pedidos.menu_versions,
  p_tenant_id uuid,
  p_action text,
  p_entity_type text,
  p_entity_id uuid,
  p_before jsonb,
  p_after jsonb
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update pedidos.menu_versions
  set draft_revision = draft_revision + 1
  where id = p_draft.id;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    p_tenant_id, p_draft.restaurant_id, pedidos_private.current_user_id(), p_action, p_entity_type, p_entity_id,
    p_before, coalesce(p_after, '{}'::jsonb) || jsonb_build_object(
      'menu_version_id', p_draft.id, 'revision', p_draft.draft_revision + 1)
  );
end;
$$;

-- Optional/required trimmed text field; '' becomes null.
create or replace function pedidos_private.mobipedidos_menu_text(
  p_payload jsonb,
  p_key text,
  p_max integer,
  p_required boolean
) returns text
language plpgsql immutable set search_path = ''
as $$
declare
  v_value text;
begin
  if p_payload -> p_key is null or jsonb_typeof(p_payload -> p_key) = 'null' then
    v_value := null;
  elsif jsonb_typeof(p_payload -> p_key) <> 'string' then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001', detail = p_key;
  else
    v_value := nullif(btrim(p_payload ->> p_key), '');
  end if;
  if (p_required and v_value is null) or length(v_value) > p_max then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001', detail = p_key;
  end if;
  return v_value;
end;
$$;

-- Integer cents: a JSON integer with at most 9 digits (no decimals/exponent).
create or replace function pedidos_private.mobipedidos_menu_cents(p_value jsonb, p_allow_negative boolean)
returns bigint
language plpgsql immutable set search_path = ''
as $$
begin
  if p_value is null or jsonb_typeof(p_value) <> 'number'
    or not coalesce((p_value #>> '{}') ~ case when p_allow_negative then '^-?[0-9]{1,9}$' else '^[0-9]{1,9}$' end, false) then
    raise exception 'MP-MENU-400-PRICE' using errcode = 'P0001';
  end if;
  return (p_value #>> '{}')::bigint;
end;
$$;

create or replace function pedidos_private.mobipedidos_menu_small_int(
  p_value jsonb,
  p_default integer,
  p_min integer,
  p_max integer
) returns integer
language plpgsql immutable set search_path = ''
as $$
declare
  v_value integer;
begin
  if p_value is null or jsonb_typeof(p_value) = 'null' then
    v_value := p_default;
  elsif jsonb_typeof(p_value) <> 'number' or not coalesce((p_value #>> '{}') ~ '^[0-9]{1,3}$', false) then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  else
    v_value := (p_value #>> '{}')::integer;
  end if;
  if v_value < p_min or v_value > p_max then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;
  return v_value;
end;
$$;

-- Optional uuid field (null when absent).
create or replace function pedidos_private.mobipedidos_menu_uuid(p_payload jsonb, p_key text)
returns uuid
language plpgsql immutable set search_path = ''
as $$
begin
  if p_payload -> p_key is null or jsonb_typeof(p_payload -> p_key) = 'null' then
    return null;
  end if;
  if jsonb_typeof(p_payload -> p_key) <> 'string' or not pedidos_private.mobipedidos_is_uuid(p_payload ->> p_key) then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001', detail = p_key;
  end if;
  return (p_payload ->> p_key)::uuid;
end;
$$;

-- ---------------------------------------------------------------------------
-- Read: editor state (owner, admin, manager).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_editor_state(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_menu_authorize(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  return pedidos_private.mobipedidos_menu_state(p_restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Open (or return) the draft; copies the published version when creating.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_open_draft(p_restaurant_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_menu pedidos.menus%rowtype;
  v_existing uuid;
  v_base uuid;
  v_version integer;
  v_draft_id uuid := gen_random_uuid();
begin
  v_restaurant := pedidos_private.mobipedidos_menu_authorize(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);

  -- Serialize with other draft openings and with publications.
  perform 1 from pedidos.restaurants r where r.id = v_restaurant.id for update;

  select m.* into v_menu
  from pedidos.menus m
  where m.restaurant_id = v_restaurant.id and m.is_active
  order by m.created_at, m.id
  limit 1
  for update;
  if v_menu.id is null then
    insert into pedidos.menus (restaurant_id, name)
    values (v_restaurant.id, 'Cardápio')
    returning * into v_menu;
  end if;

  select mv.id into v_existing
  from pedidos.menu_versions mv
  where mv.menu_id = v_menu.id and mv.status = 'draft'
  limit 1;
  if v_existing is not null then
    return pedidos_private.mobipedidos_menu_state(v_restaurant.id);
  end if;

  v_base := pedidos_private.mobipedidos_current_menu_version(v_restaurant.id);
  select coalesce(max(mv.version), 0) + 1 into v_version
  from pedidos.menu_versions mv
  where mv.menu_id = v_menu.id;

  insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status, base_menu_version_id)
  values (v_draft_id, v_restaurant.id, v_menu.id, v_version, 'draft', v_base);

  if v_base is not null then
    insert into pedidos.categories (restaurant_id, menu_version_id, name, description, sort_order, active, origin_id)
    select c.restaurant_id, v_draft_id, c.name, c.description, c.sort_order, c.active, c.id
    from pedidos.categories c
    where c.menu_version_id = v_base;

    insert into pedidos.products (
      restaurant_id, menu_version_id, category_id, name, description, price_cents, image_url,
      active, available, sort_order, origin_id
    )
    select p.restaurant_id, v_draft_id, nc.id, p.name, p.description, p.price_cents, p.image_url,
      p.active, p.available, p.sort_order, p.id
    from pedidos.products p
    join pedidos.categories nc on nc.menu_version_id = v_draft_id and nc.origin_id = p.category_id
    where p.menu_version_id = v_base;

    insert into pedidos.modifier_groups (
      restaurant_id, name, min_selections, max_selections, required, menu_version_id, origin_id
    )
    select g.restaurant_id, g.name, g.min_selections, g.max_selections, g.required, v_draft_id, g.id
    from pedidos.modifier_groups g
    where g.restaurant_id = v_restaurant.id
      and (
        g.menu_version_id = v_base
        or exists (
          select 1
          from pedidos.product_modifier_groups pmg
          join pedidos.products p on p.id = pmg.product_id
          where pmg.modifier_group_id = g.id and p.menu_version_id = v_base
        )
      );

    insert into pedidos.modifier_options (modifier_group_id, name, price_adjustment_cents, active, sort_order, origin_id)
    select ng.id, o.name, o.price_adjustment_cents, o.active, o.sort_order, o.id
    from pedidos.modifier_options o
    join pedidos.modifier_groups ng on ng.menu_version_id = v_draft_id and ng.origin_id = o.modifier_group_id;

    insert into pedidos.product_modifier_groups (product_id, modifier_group_id, sort_order)
    select np.id, ng.id, pmg.sort_order
    from pedidos.product_modifier_groups pmg
    join pedidos.products op on op.id = pmg.product_id and op.menu_version_id = v_base
    join pedidos.products np on np.menu_version_id = v_draft_id and np.origin_id = pmg.product_id
    join pedidos.modifier_groups ng on ng.menu_version_id = v_draft_id and ng.origin_id = pmg.modifier_group_id;
  end if;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, pedidos_private.current_user_id(), 'menu.draft.open', 'menu_version', v_draft_id,
    null, jsonb_build_object('version', v_version, 'base_menu_version_id', v_base)
  );

  return pedidos_private.mobipedidos_menu_state(v_restaurant.id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Categories.
-- p_category: {"id"?: uuid, "name": text, "description"?: text}
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_upsert_category(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_category jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
  v_id uuid;
  v_name text;
  v_description text;
  v_before pedidos.categories%rowtype;
  v_after pedidos.categories%rowtype;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  if p_category is null or jsonb_typeof(p_category) <> 'object' then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_id := pedidos_private.mobipedidos_menu_uuid(p_category, 'id');
  v_name := pedidos_private.mobipedidos_menu_text(p_category, 'name', 160, true);
  v_description := pedidos_private.mobipedidos_menu_text(p_category, 'description', 1000, false);

  if v_id is not null then
    select c.* into v_before from pedidos.categories c where c.id = v_id for update;
    if v_before.id is not null and v_before.menu_version_id <> v_draft.id then
      raise exception 'MP-MENU-409-ID_CONFLICT' using errcode = 'P0001';
    end if;
  end if;

  if v_before.id is not null then
    update pedidos.categories
    set name = v_name, description = v_description
    where id = v_before.id
    returning * into v_after;
  else
    if (select count(*) from pedidos.categories c where c.menu_version_id = v_draft.id) >= 100 then
      raise exception 'MP-MENU-422-LIMIT' using errcode = 'P0001';
    end if;
    insert into pedidos.categories (id, restaurant_id, menu_version_id, name, description, sort_order)
    values (
      coalesce(v_id, gen_random_uuid()), v_draft.restaurant_id, v_draft.id, v_name, v_description,
      (select coalesce(max(c.sort_order) + 1, 0) from pedidos.categories c where c.menu_version_id = v_draft.id)
    )
    returning * into v_after;
  end if;

  perform pedidos_private.mobipedidos_menu_touch(
    v_draft, v_tenant, case when v_before.id is null then 'menu.draft.category.create' else 'menu.draft.category.update' end,
    'category', v_after.id,
    case when v_before.id is null then null else to_jsonb(v_before) end, to_jsonb(v_after));
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Products.
-- p_product: {"id"?: uuid, "category_id": uuid, "name": text, "description"?: text,
--             "price_cents": integer, "image_url"?: https url, "available"?: boolean}
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_upsert_product(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_product jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
  v_id uuid;
  v_category_id uuid;
  v_name text;
  v_description text;
  v_image_url text;
  v_price bigint;
  v_available boolean;
  v_before pedidos.products%rowtype;
  v_after pedidos.products%rowtype;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  if p_product is null or jsonb_typeof(p_product) <> 'object' then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_id := pedidos_private.mobipedidos_menu_uuid(p_product, 'id');
  v_category_id := pedidos_private.mobipedidos_menu_uuid(p_product, 'category_id');
  v_name := pedidos_private.mobipedidos_menu_text(p_product, 'name', 180, true);
  v_description := pedidos_private.mobipedidos_menu_text(p_product, 'description', 2000, false);
  v_image_url := pedidos_private.mobipedidos_menu_text(p_product, 'image_url', 2048, false);
  if v_image_url is not null and v_image_url !~ '^https://[^[:space:]]+$' then
    raise exception 'MP-MENU-400-IMAGE_URL' using errcode = 'P0001';
  end if;
  v_price := pedidos_private.mobipedidos_menu_cents(p_product -> 'price_cents', false);
  if p_product -> 'available' is null or jsonb_typeof(p_product -> 'available') = 'null' then
    v_available := true;
  elsif jsonb_typeof(p_product -> 'available') = 'boolean' then
    v_available := (p_product ->> 'available')::boolean;
  else
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001', detail = 'available';
  end if;

  if v_category_id is null or not exists (
    select 1 from pedidos.categories c where c.id = v_category_id and c.menu_version_id = v_draft.id
  ) then
    raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001', detail = 'category_id';
  end if;

  if v_id is not null then
    select p.* into v_before from pedidos.products p where p.id = v_id for update;
    if v_before.id is not null and v_before.menu_version_id <> v_draft.id then
      raise exception 'MP-MENU-409-ID_CONFLICT' using errcode = 'P0001';
    end if;
  end if;

  if v_before.id is null or v_before.category_id <> v_category_id then
    if (select count(*) from pedidos.products p where p.category_id = v_category_id) >= 300 then
      raise exception 'MP-MENU-422-LIMIT' using errcode = 'P0001';
    end if;
  end if;

  if v_before.id is not null then
    update pedidos.products
    set category_id = v_category_id,
        name = v_name,
        description = v_description,
        price_cents = v_price,
        image_url = v_image_url,
        available = v_available,
        sort_order = case
          when v_before.category_id = v_category_id then v_before.sort_order
          else (select coalesce(max(p.sort_order) + 1, 0) from pedidos.products p where p.category_id = v_category_id)
        end
    where id = v_before.id
    returning * into v_after;
  else
    insert into pedidos.products (
      id, restaurant_id, menu_version_id, category_id, name, description, price_cents, image_url, available, sort_order
    ) values (
      coalesce(v_id, gen_random_uuid()), v_draft.restaurant_id, v_draft.id, v_category_id, v_name, v_description,
      v_price, v_image_url, v_available,
      (select coalesce(max(p.sort_order) + 1, 0) from pedidos.products p where p.category_id = v_category_id)
    )
    returning * into v_after;
  end if;

  perform pedidos_private.mobipedidos_menu_touch(
    v_draft, v_tenant, case when v_before.id is null then 'menu.draft.product.create' else 'menu.draft.product.update' end,
    'product', v_after.id,
    case when v_before.id is null then null else to_jsonb(v_before) end, to_jsonb(v_after));
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Modifier groups (options are replaced as a set, in payload order).
-- p_group: {"id"?: uuid, "name": text, "min_selections": int, "max_selections": int,
--           "required": bool, "options": [{"id"?: uuid, "name": text,
--           "price_adjustment_cents": int, "active"?: bool}]}
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_upsert_modifier_group(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_group jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
  v_id uuid;
  v_name text;
  v_min integer;
  v_max integer;
  v_required boolean;
  v_option jsonb;
  v_option_index bigint;
  v_option_id uuid;
  v_option_ids uuid[] := array[]::uuid[];
  v_option_name text;
  v_option_price bigint;
  v_option_active boolean;
  v_option_group uuid;
  v_active_count integer := 0;
  v_before pedidos.modifier_groups%rowtype;
  v_after pedidos.modifier_groups%rowtype;
  v_before_options jsonb;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  if p_group is null or jsonb_typeof(p_group) <> 'object'
    or jsonb_typeof(p_group -> 'options') is distinct from 'array'
    or jsonb_array_length(p_group -> 'options') not between 1 and 50 then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_id := pedidos_private.mobipedidos_menu_uuid(p_group, 'id');
  v_name := pedidos_private.mobipedidos_menu_text(p_group, 'name', 160, true);
  v_min := pedidos_private.mobipedidos_menu_small_int(p_group -> 'min_selections', 0, 0, 50);
  v_max := pedidos_private.mobipedidos_menu_small_int(p_group -> 'max_selections', 1, 1, 50);
  if p_group -> 'required' is null or jsonb_typeof(p_group -> 'required') = 'null' then
    v_required := false;
  elsif jsonb_typeof(p_group -> 'required') = 'boolean' then
    v_required := (p_group ->> 'required')::boolean;
  else
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001', detail = 'required';
  end if;

  -- Validate every option before writing.
  for v_option in select o.value from jsonb_array_elements(p_group -> 'options') as o(value) loop
    if jsonb_typeof(v_option) is distinct from 'object' then
      raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
    end if;
    v_option_id := pedidos_private.mobipedidos_menu_uuid(v_option, 'id');
    perform pedidos_private.mobipedidos_menu_text(v_option, 'name', 160, true);
    perform pedidos_private.mobipedidos_menu_cents(coalesce(v_option -> 'price_adjustment_cents', '0'::jsonb), true);
    if v_option ? 'active' and jsonb_typeof(v_option -> 'active') not in ('boolean', 'null') then
      raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001', detail = 'active';
    end if;
    if coalesce((v_option ->> 'active')::boolean, true) then
      v_active_count := v_active_count + 1;
    end if;
    if v_option_id is not null then
      if v_option_id = any (v_option_ids) then
        raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001', detail = 'duplicate option id';
      end if;
      v_option_ids := v_option_ids || v_option_id;
    end if;
  end loop;

  if v_max < v_min or greatest(v_min, case when v_required then 1 else 0 end) > v_active_count then
    raise exception 'MP-MENU-422-MODIFIER_RULES' using errcode = 'P0001';
  end if;

  if v_id is not null then
    select g.* into v_before from pedidos.modifier_groups g where g.id = v_id for update;
    if v_before.id is not null and v_before.menu_version_id is distinct from v_draft.id then
      raise exception 'MP-MENU-409-ID_CONFLICT' using errcode = 'P0001';
    end if;
  end if;

  if v_before.id is not null then
    select coalesce(jsonb_agg(to_jsonb(o) order by o.sort_order, o.id), '[]'::jsonb) into v_before_options
    from pedidos.modifier_options o where o.modifier_group_id = v_before.id;
    update pedidos.modifier_groups
    set name = v_name, min_selections = v_min::smallint, max_selections = v_max::smallint, required = v_required
    where id = v_before.id
    returning * into v_after;
  else
    if (select count(*) from pedidos.modifier_groups g where g.menu_version_id = v_draft.id) >= 200 then
      raise exception 'MP-MENU-422-LIMIT' using errcode = 'P0001';
    end if;
    insert into pedidos.modifier_groups (id, restaurant_id, name, min_selections, max_selections, required, menu_version_id)
    values (
      coalesce(v_id, gen_random_uuid()), v_draft.restaurant_id, v_name, v_min::smallint, v_max::smallint,
      v_required, v_draft.id
    )
    returning * into v_after;
  end if;

  -- Options not in the payload are removed (draft rows only).
  delete from pedidos.modifier_options o
  where o.modifier_group_id = v_after.id and not (o.id = any (v_option_ids));

  for v_option, v_option_index in
    select o.value, o.ordinality from jsonb_array_elements(p_group -> 'options') with ordinality as o(value, ordinality)
  loop
    v_option_id := pedidos_private.mobipedidos_menu_uuid(v_option, 'id');
    v_option_name := pedidos_private.mobipedidos_menu_text(v_option, 'name', 160, true);
    v_option_price := pedidos_private.mobipedidos_menu_cents(coalesce(v_option -> 'price_adjustment_cents', '0'::jsonb), true);
    v_option_active := coalesce((v_option ->> 'active')::boolean, true);
    v_option_group := null;
    if v_option_id is not null then
      select o.modifier_group_id into v_option_group from pedidos.modifier_options o where o.id = v_option_id;
      if v_option_group is not null and v_option_group <> v_after.id then
        raise exception 'MP-MENU-409-ID_CONFLICT' using errcode = 'P0001';
      end if;
    end if;
    if v_option_group is not null then
      update pedidos.modifier_options
      set name = v_option_name, price_adjustment_cents = v_option_price, active = v_option_active,
          sort_order = (v_option_index - 1)::integer
      where id = v_option_id;
    else
      insert into pedidos.modifier_options (id, modifier_group_id, name, price_adjustment_cents, active, sort_order)
      values (
        coalesce(v_option_id, gen_random_uuid()), v_after.id, v_option_name, v_option_price, v_option_active,
        (v_option_index - 1)::integer
      );
    end if;
  end loop;

  perform pedidos_private.mobipedidos_menu_touch(
    v_draft, v_tenant,
    case when v_before.id is null then 'menu.draft.modifier_group.create' else 'menu.draft.modifier_group.update' end,
    'modifier_group', v_after.id,
    case when v_before.id is null then null else to_jsonb(v_before) || jsonb_build_object('options', v_before_options) end,
    to_jsonb(v_after) || jsonb_build_object('options', (
      select coalesce(jsonb_agg(to_jsonb(o) order by o.sort_order, o.id), '[]'::jsonb)
      from pedidos.modifier_options o where o.modifier_group_id = v_after.id
    )));
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

create or replace function pedidos.mobipedidos_menu_delete_modifier_group(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_group_id uuid
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
  v_before pedidos.modifier_groups%rowtype;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  select g.* into v_before
  from pedidos.modifier_groups g
  where g.id = p_group_id and g.menu_version_id = v_draft.id
  for update;
  if v_before.id is null then
    raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  delete from pedidos.product_modifier_groups pmg where pmg.modifier_group_id = v_before.id;
  delete from pedidos.modifier_options o where o.modifier_group_id = v_before.id;
  delete from pedidos.modifier_groups g where g.id = v_before.id;

  perform pedidos_private.mobipedidos_menu_touch(
    v_draft, v_tenant, 'menu.draft.modifier_group.delete', 'modifier_group', v_before.id, to_jsonb(v_before), null);
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Archive / restore a category or product of the draft.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_set_archived(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_entity text,
  p_id uuid,
  p_archived boolean
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
  v_found uuid;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  if p_archived is null or p_entity is null or p_entity not in ('category', 'product') then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;

  if p_entity = 'category' then
    update pedidos.categories c set active = not p_archived
    where c.id = p_id and c.menu_version_id = v_draft.id
    returning c.id into v_found;
  else
    update pedidos.products p set active = not p_archived
    where p.id = p_id and p.menu_version_id = v_draft.id
    returning p.id into v_found;
  end if;
  if v_found is null then
    raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  perform pedidos_private.mobipedidos_menu_touch(
    v_draft, v_tenant, 'menu.draft.' || p_entity || case when p_archived then '.archive' else '.restore' end,
    p_entity, v_found, jsonb_build_object('active', p_archived), jsonb_build_object('active', not p_archived));
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Replace the modifier groups attached to a product (array order = display order).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_set_product_groups(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_product_id uuid,
  p_group_ids uuid[]
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
  v_ids uuid[] := coalesce(p_group_ids, array[]::uuid[]);
  v_before jsonb;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  if not exists (select 1 from pedidos.products p where p.id = p_product_id and p.menu_version_id = v_draft.id) then
    raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if cardinality(v_ids) > 20 or array_position(v_ids, null) is not null
    or cardinality(v_ids) <> (select count(distinct s.id) from unnest(v_ids) as s(id)) then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if exists (
    select 1 from unnest(v_ids) as s(id)
    where not exists (
      select 1 from pedidos.modifier_groups g where g.id = s.id and g.menu_version_id = v_draft.id
    )
  ) then
    raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001', detail = 'modifier_group';
  end if;

  select coalesce(jsonb_agg(pmg.modifier_group_id order by pmg.sort_order), '[]'::jsonb) into v_before
  from pedidos.product_modifier_groups pmg where pmg.product_id = p_product_id;

  delete from pedidos.product_modifier_groups pmg where pmg.product_id = p_product_id;
  insert into pedidos.product_modifier_groups (product_id, modifier_group_id, sort_order)
  select p_product_id, s.id, (s.ordinality - 1)::integer
  from unnest(v_ids) with ordinality as s(id, ordinality);

  perform pedidos_private.mobipedidos_menu_touch(
    v_draft, v_tenant, 'menu.draft.product.modifier_groups', 'product', p_product_id,
    jsonb_build_object('modifier_group_ids', v_before), jsonb_build_object('modifier_group_ids', to_jsonb(v_ids)));
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Reorder categories (p_parent_id ignored) or the products of one category.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_reorder(
  p_restaurant_id uuid,
  p_expected_revision integer,
  p_entity text,
  p_parent_id uuid,
  p_ids uuid[]
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
  v_ids uuid[] := coalesce(p_ids, array[]::uuid[]);
  v_matched integer;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  if p_entity is null or p_entity not in ('categories', 'products')
    or cardinality(v_ids) not between 1 and 300 or array_position(v_ids, null) is not null
    or cardinality(v_ids) <> (select count(distinct s.id) from unnest(v_ids) as s(id)) then
    raise exception 'MP-MENU-400-PAYLOAD' using errcode = 'P0001';
  end if;

  if p_entity = 'categories' then
    select count(*) into v_matched
    from pedidos.categories c where c.id = any (v_ids) and c.menu_version_id = v_draft.id;
    if v_matched <> cardinality(v_ids) then
      raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001';
    end if;
    update pedidos.categories c
    set sort_order = (s.ordinality - 1)::integer
    from unnest(v_ids) with ordinality as s(id, ordinality)
    where c.id = s.id and c.menu_version_id = v_draft.id;
  else
    select count(*) into v_matched
    from pedidos.products p
    where p.id = any (v_ids) and p.menu_version_id = v_draft.id and p.category_id = p_parent_id;
    if p_parent_id is null or v_matched <> cardinality(v_ids) then
      raise exception 'MP-MENU-404-NOT_FOUND' using errcode = 'P0001';
    end if;
    update pedidos.products p
    set sort_order = (s.ordinality - 1)::integer
    from unnest(v_ids) with ordinality as s(id, ordinality)
    where p.id = s.id and p.menu_version_id = v_draft.id;
  end if;

  perform pedidos_private.mobipedidos_menu_touch(
    v_draft, v_tenant, 'menu.draft.reorder.' || p_entity, 'menu_version', v_draft.id,
    null, jsonb_build_object('parent_id', p_parent_id, 'ids', to_jsonb(v_ids)));
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Discard the draft (draft rows are disposable; published rows untouched).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_discard_draft(
  p_restaurant_id uuid,
  p_expected_revision integer
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_draft pedidos.menu_versions%rowtype;
  v_tenant uuid;
begin
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = v_draft.restaurant_id;

  delete from pedidos.product_modifier_groups pmg
  using pedidos.products p
  where p.id = pmg.product_id and p.menu_version_id = v_draft.id;
  delete from pedidos.product_modifier_groups pmg
  using pedidos.modifier_groups g
  where g.id = pmg.modifier_group_id and g.menu_version_id = v_draft.id;
  delete from pedidos.modifier_options o
  using pedidos.modifier_groups g
  where g.id = o.modifier_group_id and g.menu_version_id = v_draft.id;
  delete from pedidos.modifier_groups g where g.menu_version_id = v_draft.id;
  delete from pedidos.products p where p.menu_version_id = v_draft.id;
  delete from pedidos.categories c where c.menu_version_id = v_draft.id;
  delete from pedidos.menu_versions mv where mv.id = v_draft.id;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_tenant, v_draft.restaurant_id, pedidos_private.current_user_id(), 'menu.draft.discard', 'menu_version', v_draft.id,
    jsonb_build_object('version', v_draft.version, 'revision', v_draft.draft_revision), null
  );
  return pedidos_private.mobipedidos_menu_state(v_draft.restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Publish the draft (merchant_owner, merchant_admin).
-- Receipt: {menu_version_id, version, etag, published_at, previous_menu_version_id}
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_menu_publish_draft(
  p_restaurant_id uuid,
  p_expected_revision integer
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_draft pedidos.menu_versions%rowtype;
  v_previous uuid;
  v_categories jsonb;
  v_etag text;
  v_snapshot jsonb;
  v_published_at timestamptz := now();
  v_counts jsonb;
begin
  v_restaurant := pedidos_private.mobipedidos_menu_authorize(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);
  -- Same lock order as mobipedidos_publish_menu: restaurant first.
  perform 1 from pedidos.restaurants r where r.id = v_restaurant.id for update;
  v_draft := pedidos_private.mobipedidos_menu_lock_draft(
    p_restaurant_id, p_expected_revision, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);

  v_previous := pedidos_private.mobipedidos_current_menu_version(v_restaurant.id);
  if v_draft.base_menu_version_id is distinct from v_previous then
    raise exception 'MP-MENU-409-STALE_DRAFT' using errcode = 'P0001';
  end if;

  -- Validation: at least one active product in an active category.
  if not exists (
    select 1
    from pedidos.products p
    join pedidos.categories c on c.id = p.category_id
    where p.menu_version_id = v_draft.id and p.active and c.active
  ) then
    raise exception 'MP-MENU-422-EMPTY_MENU' using errcode = 'P0001';
  end if;

  -- Validation: every group linked to an active product is selectable.
  if exists (
    select 1
    from pedidos.product_modifier_groups pmg
    join pedidos.products p on p.id = pmg.product_id and p.menu_version_id = v_draft.id and p.active
    join pedidos.modifier_groups g on g.id = pmg.modifier_group_id
    cross join lateral (
      select count(*)::integer as active_options
      from pedidos.modifier_options o
      where o.modifier_group_id = g.id and o.active
    ) as opt
    where g.menu_version_id is distinct from v_draft.id
       or g.max_selections < 1
       or opt.active_options < 1
       or greatest(g.min_selections::integer, case when g.required then 1 else 0 end) > opt.active_options
  ) then
    raise exception 'MP-MENU-422-MODIFIER_RULES' using errcode = 'P0001';
  end if;

  v_categories := pedidos_private.mobipedidos_menu_categories(v_draft.id);
  v_etag := pedidos_private.mobipedidos_sha256(v_categories::text);
  v_snapshot := jsonb_build_object(
    'schema_version', 1,
    'menu_version_id', v_draft.id,
    'version', v_draft.version,
    'categories', v_categories
  );

  -- Archive first: the partial unique index allows one published per menu.
  update pedidos.menu_versions
  set status = 'archived', published_at = null
  where restaurant_id = v_restaurant.id and status = 'published';

  update pedidos.menu_versions
  set status = 'published', published_at = v_published_at, snapshot = v_snapshot, snapshot_etag = v_etag
  where id = v_draft.id;

  select jsonb_build_object(
    'categories', jsonb_array_length(v_categories),
    'products', coalesce(sum(jsonb_array_length(c.value -> 'products')), 0)
  ) into v_counts
  from jsonb_array_elements(v_categories) as c(value);

  insert into pedidos_private.outbox_events (
    tenant_id, restaurant_id, event_type, aggregate_type, aggregate_id, payload, payload_hash
  )
  select v_restaurant.tenant_id, v_restaurant.id, 'mobipedidos.menu.published.v1', 'menu_version', v_draft.id,
    e.payload, pedidos_private.mobipedidos_sha256(e.payload::text)
  from (
    select jsonb_build_object(
      'restaurant_id', v_restaurant.id,
      'menu_version_id', v_draft.id,
      'version', v_draft.version,
      'etag', v_etag,
      'previous_menu_version_id', v_previous,
      'published_at', v_published_at
    ) as payload
  ) as e;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, pedidos_private.current_user_id(), 'menu.draft.publish', 'menu_version', v_draft.id,
    jsonb_build_object('status', 'draft', 'revision', v_draft.draft_revision, 'previous_menu_version_id', v_previous),
    jsonb_build_object('status', 'published', 'version', v_draft.version, 'etag', v_etag) || v_counts
  );

  return jsonb_build_object(
    'menu_version_id', v_draft.id,
    'version', v_draft.version,
    'etag', v_etag,
    'published_at', v_published_at,
    'previous_menu_version_id', v_previous,
    'counts', v_counts
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants (revoke Supabase's default EXECUTE first).
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_menu_categories(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_tree(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_state(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_authorize(uuid, pedidos.membership_role[]) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_lock_draft(uuid, integer, pedidos.membership_role[]) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_touch(pedidos.menu_versions, uuid, text, text, uuid, jsonb, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_text(jsonb, text, integer, boolean) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_cents(jsonb, boolean) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_small_int(jsonb, integer, integer, integer) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_uuid(jsonb, text) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_menu_editor_state(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_open_draft(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_upsert_category(uuid, integer, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_upsert_product(uuid, integer, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_upsert_modifier_group(uuid, integer, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_delete_modifier_group(uuid, integer, uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_set_archived(uuid, integer, text, uuid, boolean) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_set_product_groups(uuid, integer, uuid, uuid[]) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_reorder(uuid, integer, text, uuid, uuid[]) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_discard_draft(uuid, integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_menu_publish_draft(uuid, integer) from public, anon, authenticated, service_role;

grant execute on function pedidos.mobipedidos_menu_editor_state(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_menu_open_draft(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_menu_upsert_category(uuid, integer, jsonb) to authenticated;
grant execute on function pedidos.mobipedidos_menu_upsert_product(uuid, integer, jsonb) to authenticated;
grant execute on function pedidos.mobipedidos_menu_upsert_modifier_group(uuid, integer, jsonb) to authenticated;
grant execute on function pedidos.mobipedidos_menu_delete_modifier_group(uuid, integer, uuid) to authenticated;
grant execute on function pedidos.mobipedidos_menu_set_archived(uuid, integer, text, uuid, boolean) to authenticated;
grant execute on function pedidos.mobipedidos_menu_set_product_groups(uuid, integer, uuid, uuid[]) to authenticated;
grant execute on function pedidos.mobipedidos_menu_reorder(uuid, integer, text, uuid, uuid[]) to authenticated;
grant execute on function pedidos.mobipedidos_menu_discard_draft(uuid, integer) to authenticated;
grant execute on function pedidos.mobipedidos_menu_publish_draft(uuid, integer) to authenticated;

commit;
