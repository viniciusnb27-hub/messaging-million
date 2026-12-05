-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261019130000_mobipedidos_store_settings_team.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- R2-F / round 2: store settings (hours, delivery zones, payment and order
-- options) and team management commands.
--
-- Every write is a `security definer set search_path = ''` command RPC
-- executable only by `authenticated`; the caller's role is checked with
-- pedidos_private.has_restaurant_role against pedidos.memberships (pedidos_private.current_user_id()).
-- The browser never writes these tables directly (RLS stays select-only).
--
-- * Store settings (owner/admin/manager): optimistic concurrency on
--   store_settings.version (hours share the same version: one settings
--   aggregate), delivery zones carry their own version. Each change writes
--   pedidos_private.audit_log and one outbox event
--   `mobipedidos.storefront.invalidated.v1` (storefront cache/CDN
--   invalidation; internal routing, never billing).
-- * The public storefront and checkout keep reading the same columns:
--   store_settings.accepting_orders/min_order_cents/avg_preparation_minutes,
--   config.payment_methods/delivery_enabled/pickup_enabled,
--   business_hours (pedidos_private.mobipedidos_store_is_open) and
--   delivery_zones.boundary.postal_code_prefixes. Nothing here changes those
--   read paths. New: delivery_zones.min_order_cents, enforced at checkout by a
--   BEFORE INSERT trigger on orders (MP-ORDER-422-MIN_ORDER).
-- * Team (owner/admin manage, manager reads): memberships are provisioned by
--   EVA (EVA user_id <-> membership through
--   pedidos_private.mobipedidos_eva_subject_mappings). MobiPedidos never creates
--   users or memberships here; it only changes the operational role of an
--   existing membership and suspends/reactivates it locally. merchant_owner
--   is EVA-managed and immutable locally; the last active owner/admin can't
--   be demoted or suspended. The role change is mirrored on the EVA subject
--   mapping and mobipedidos_link_auth_user refuses a locally suspended
--   membership, so the next SSO login keeps the local decision.
--
-- Rollback (no data migration; v2 holds test data only):
--   drop trigger if exists orders_zone_min_order on pedidos.orders;
--   drop function if exists pedidos_private.mobipedidos_enforce_zone_min_order();
--   drop function if exists pedidos.mobipedidos_get_store_settings(uuid);
--   drop function if exists pedidos.mobipedidos_update_store_settings(uuid, integer, jsonb);
--   drop function if exists pedidos.mobipedidos_replace_business_hours(uuid, integer, text, jsonb);
--   drop function if exists pedidos.mobipedidos_upsert_delivery_zone(uuid, uuid, integer, jsonb, text);
--   drop function if exists pedidos.mobipedidos_set_delivery_zone_active(uuid, integer, boolean);
--   drop function if exists pedidos.mobipedidos_list_team(uuid);
--   drop function if exists pedidos.mobipedidos_change_member_role(uuid, integer, pedidos.membership_role);
--   drop function if exists pedidos.mobipedidos_set_member_active(uuid, integer, boolean);
--   drop function if exists pedidos_private.mobipedidos_require_role(uuid, pedidos.membership_role[], text);
--   drop function if exists pedidos_private.mobipedidos_jsonb_int(jsonb, bigint, bigint);
--   drop function if exists pedidos_private.mobipedidos_enqueue_storefront_invalidation(uuid, text, jsonb);
--   alter table pedidos.store_settings drop column if exists version;
--   alter table pedidos.delivery_zones drop column if exists version, drop column if exists min_order_cents;
--   alter table pedidos.memberships drop column if exists version;
--   drop index if exists pedidos.delivery_zones_restaurant_idx;
--   -- and re-apply mobipedidos_link_auth_user from 20261018200000.

begin;

-- ---------------------------------------------------------------------------
-- 1. Schema additions (additive, with defaults).
-- ---------------------------------------------------------------------------
alter table pedidos.store_settings
  add column if not exists version integer not null default 1 check (version > 0);
alter table pedidos.delivery_zones
  add column if not exists version integer not null default 1 check (version > 0);
alter table pedidos.delivery_zones
  add column if not exists min_order_cents bigint not null default 0 check (min_order_cents >= 0);
alter table pedidos.memberships
  add column if not exists version integer not null default 1 check (version > 0);

create index if not exists delivery_zones_restaurant_idx
  on pedidos.delivery_zones (restaurant_id, is_active);

-- ---------------------------------------------------------------------------
-- 2. Internal helpers.
-- ---------------------------------------------------------------------------

-- Returns pedidos_private.current_user_id() when it has one of the roles in the restaurant; raises
-- MP-<area>-403-FORBIDDEN otherwise (also for unknown restaurants, so the
-- caller cannot probe other tenants).
create or replace function pedidos_private.mobipedidos_require_role(
  p_restaurant_id uuid,
  p_roles pedidos.membership_role[],
  p_area text
) returns uuid
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
begin
  if v_uid is null or p_restaurant_id is null
    or not pedidos_private.has_restaurant_role(p_restaurant_id, p_roles) then
    raise exception using errcode = 'P0001', message = 'MP-' || p_area || '-403-FORBIDDEN';
  end if;
  return v_uid;
end;
$$;

-- Integer JSON value within [min, max]; null when absent or invalid.
create or replace function pedidos_private.mobipedidos_jsonb_int(p_value jsonb, p_min bigint, p_max bigint)
returns bigint
language plpgsql immutable set search_path = ''
as $$
declare
  v_number bigint;
begin
  if p_value is null or jsonb_typeof(p_value) <> 'number' or (p_value #>> '{}') !~ '^-?[0-9]{1,15}$' then
    return null;
  end if;
  v_number := (p_value #>> '{}')::bigint;
  if v_number < p_min or v_number > p_max then
    return null;
  end if;
  return v_number;
end;
$$;

create or replace function pedidos_private.mobipedidos_enqueue_storefront_invalidation(
  p_restaurant_id uuid,
  p_reason text,
  p_details jsonb
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_payload jsonb;
  v_id uuid;
begin
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  v_payload := jsonb_build_object(
    'tenant_id', v_restaurant.tenant_id,
    'restaurant_id', v_restaurant.id,
    'slug', v_restaurant.slug,
    'reason', p_reason,
    'details', coalesce(p_details, '{}'::jsonb),
    'event_version', 1
  );
  insert into pedidos_private.outbox_events (
    tenant_id, restaurant_id, event_type, aggregate_type, aggregate_id, payload, payload_hash
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, 'mobipedidos.storefront.invalidated.v1', 'restaurant',
    v_restaurant.id, v_payload, pedidos_private.mobipedidos_sha256(v_payload::text)
  )
  returning id into v_id;
  return v_id;
end;
$$;

-- Ensures the restaurant has a store_settings row (provisioning creates it;
-- this only covers stores created before provisioning seeded settings).
create or replace function pedidos_private.mobipedidos_ensure_store_settings(p_restaurant_id uuid)
returns void
language sql security definer set search_path = ''
as $$
  insert into pedidos.store_settings (restaurant_id, config)
  values (p_restaurant_id, jsonb_build_object(
    'payment_methods', jsonb_build_array('cash', 'pix', 'credit_card', 'debit_card'),
    'delivery_enabled', true,
    'pickup_enabled', true,
    'test_mode', false))
  on conflict (restaurant_id) do nothing;
$$;

-- ---------------------------------------------------------------------------
-- 3. Read model for the settings screen (owner/admin/manager).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_get_store_settings(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_settings pedidos.store_settings%rowtype;
  v_config jsonb;
  v_hours jsonb;
  v_zones jsonb;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'SETTINGS');

  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  select s.* into v_settings from pedidos.store_settings s where s.restaurant_id = p_restaurant_id;
  v_config := coalesce(v_settings.config, '{}'::jsonb);

  select coalesce(jsonb_agg(jsonb_build_object(
    'day_of_week', h.day_of_week,
    'opens_at', left(h.opens_at::text, 5),
    'closes_at', left(h.closes_at::text, 5),
    'is_closed', h.is_closed
  ) order by h.day_of_week), '[]'::jsonb)
  into v_hours
  from pedidos.business_hours h
  where h.restaurant_id = p_restaurant_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', z.id,
    'name', z.name,
    'fee_cents', z.fee_cents,
    'min_order_cents', z.min_order_cents,
    'min_minutes', z.min_minutes,
    'max_minutes', z.max_minutes,
    'postal_code_prefixes', case
      when jsonb_typeof(z.boundary -> 'postal_code_prefixes') = 'array' then z.boundary -> 'postal_code_prefixes'
      else '[]'::jsonb
    end,
    'is_active', z.is_active,
    'version', z.version,
    'updated_at', z.updated_at
  ) order by z.is_active desc, z.name, z.id), '[]'::jsonb)
  into v_zones
  from pedidos.delivery_zones z
  where z.restaurant_id = p_restaurant_id;

  return jsonb_build_object(
    'restaurant', jsonb_build_object(
      'id', v_restaurant.id,
      'slug', v_restaurant.slug,
      'name', v_restaurant.name,
      'timezone', v_restaurant.timezone
    ),
    'settings', jsonb_build_object(
      -- version 0 = no settings row yet (the first write creates it).
      'version', coalesce(v_settings.version, 0),
      'accepting_orders', coalesce(v_settings.accepting_orders, true),
      'min_order_cents', coalesce(v_settings.min_order_cents, 0),
      'avg_preparation_minutes', coalesce(v_settings.avg_preparation_minutes, 30),
      'delivery_enabled', pedidos_private.mobipedidos_config_flag(v_config, 'delivery_enabled', true),
      'pickup_enabled', pedidos_private.mobipedidos_config_flag(v_config, 'pickup_enabled', true),
      'payment_methods', pedidos_private.mobipedidos_payment_methods(v_config),
      'test_mode', pedidos_private.mobipedidos_config_flag(v_config, 'test_mode', false),
      'updated_at', v_settings.updated_at
    ),
    'open_now', pedidos_private.mobipedidos_store_is_open(p_restaurant_id, now()),
    'entitlement_active', pedidos_private.mobipedidos_entitlement_active(p_restaurant_id),
    'hours', v_hours,
    'delivery_zones', v_zones
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Store settings command: pause/resume, min order, prep time, order types
--    and accepted (offline) payment methods. No online gateway here.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_update_store_settings(
  p_restaurant_id uuid,
  p_expected_version integer,
  p_patch jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_allowed constant text[] := array[
    'accepting_orders', 'min_order_cents', 'avg_preparation_minutes',
    'delivery_enabled', 'pickup_enabled', 'payment_methods'
  ];
  c_methods constant text[] := array['cash', 'pix', 'credit_card', 'debit_card'];
  v_uid uuid;
  v_restaurant pedidos.restaurants%rowtype;
  v_before pedidos.store_settings%rowtype;
  v_after pedidos.store_settings%rowtype;
  v_config jsonb;
  v_accepting boolean;
  v_min_order bigint;
  v_prep bigint;
  v_methods jsonb;
  v_key text;
begin
  v_uid := pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'SETTINGS');

  if p_expected_version is null or p_patch is null or jsonb_typeof(p_patch) <> 'object'
    or p_patch = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
  end if;
  for v_key in select k from jsonb_object_keys(p_patch) as k loop
    if not (v_key = any (c_allowed)) then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
  end loop;
  foreach v_key in array array['accepting_orders', 'delivery_enabled', 'pickup_enabled'] loop
    if p_patch ? v_key and jsonb_typeof(p_patch -> v_key) <> 'boolean' then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
  end loop;

  if not pedidos_private.mobipedidos_entitlement_active(p_restaurant_id) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-402-ENTITLEMENT';
  end if;

  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  perform pedidos_private.mobipedidos_ensure_store_settings(p_restaurant_id);
  select s.* into v_before from pedidos.store_settings s where s.restaurant_id = p_restaurant_id for update;
  if v_before.version <> p_expected_version and not (p_expected_version = 0 and v_before.version = 1) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-409-VERSION_CONFLICT';
  end if;

  v_config := coalesce(v_before.config, '{}'::jsonb);
  v_accepting := v_before.accepting_orders;
  v_min_order := v_before.min_order_cents;
  v_prep := v_before.avg_preparation_minutes;

  if p_patch ? 'accepting_orders' then
    v_accepting := (p_patch ->> 'accepting_orders')::boolean;
  end if;
  if p_patch ? 'min_order_cents' then
    -- Up to R$ 100.000,00.
    v_min_order := pedidos_private.mobipedidos_jsonb_int(p_patch -> 'min_order_cents', 0, 10000000);
    if v_min_order is null then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
  end if;
  if p_patch ? 'avg_preparation_minutes' then
    v_prep := pedidos_private.mobipedidos_jsonb_int(p_patch -> 'avg_preparation_minutes', 1, 1440);
    if v_prep is null then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
  end if;
  if p_patch ? 'delivery_enabled' then
    v_config := v_config || jsonb_build_object('delivery_enabled', (p_patch ->> 'delivery_enabled')::boolean);
  end if;
  if p_patch ? 'pickup_enabled' then
    v_config := v_config || jsonb_build_object('pickup_enabled', (p_patch ->> 'pickup_enabled')::boolean);
  end if;
  if p_patch ? 'payment_methods' then
    if jsonb_typeof(p_patch -> 'payment_methods') <> 'array'
      or jsonb_array_length(p_patch -> 'payment_methods') not between 1 and 4
      or exists (
        select 1 from jsonb_array_elements(p_patch -> 'payment_methods') as m(value)
        where jsonb_typeof(m.value) <> 'string' or not ((m.value #>> '{}') = any (c_methods))
      ) then
      -- Only the offline methods modelled by checkout; 'online' (gateway) is not accepted here.
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
    select jsonb_agg(m.method order by array_position(c_methods, m.method))
    into v_methods
    from (select distinct e.value #>> '{}' as method from jsonb_array_elements(p_patch -> 'payment_methods') as e(value)) m;
    v_config := v_config || jsonb_build_object('payment_methods', v_methods);
  end if;

  if not pedidos_private.mobipedidos_config_flag(v_config, 'delivery_enabled', true)
    and not pedidos_private.mobipedidos_config_flag(v_config, 'pickup_enabled', true) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-422-NO_ORDER_TYPE';
  end if;

  update pedidos.store_settings
  set accepting_orders = v_accepting,
      min_order_cents = v_min_order,
      avg_preparation_minutes = v_prep::integer,
      config = v_config,
      version = version + 1
  where id = v_before.id
  returning * into v_after;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_restaurant.tenant_id, p_restaurant_id, v_uid, 'store.settings.update', 'store_settings', v_after.id,
    jsonb_build_object('version', v_before.version, 'accepting_orders', v_before.accepting_orders,
      'min_order_cents', v_before.min_order_cents, 'avg_preparation_minutes', v_before.avg_preparation_minutes,
      'config', v_before.config),
    jsonb_build_object('version', v_after.version, 'accepting_orders', v_after.accepting_orders,
      'min_order_cents', v_after.min_order_cents, 'avg_preparation_minutes', v_after.avg_preparation_minutes,
      'config', v_after.config)
  );

  perform pedidos_private.mobipedidos_enqueue_storefront_invalidation(
    p_restaurant_id, 'store_settings', jsonb_build_object('settings_version', v_after.version));

  return jsonb_build_object(
    'version', v_after.version,
    'accepting_orders', v_after.accepting_orders,
    'min_order_cents', v_after.min_order_cents,
    'avg_preparation_minutes', v_after.avg_preparation_minutes,
    'delivery_enabled', pedidos_private.mobipedidos_config_flag(v_after.config, 'delivery_enabled', true),
    'pickup_enabled', pedidos_private.mobipedidos_config_flag(v_after.config, 'pickup_enabled', true),
    'payment_methods', pedidos_private.mobipedidos_payment_methods(v_after.config)
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Weekly schedule: replaces the 7 days atomically (+ optional timezone).
--    One window per day (unique restaurant/day in the baseline). Semantics
--    match pedidos_private.mobipedidos_store_is_open: opens_at = closes_at is open
--    24h; opens_at > closes_at continues into the next day.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_replace_business_hours(
  p_restaurant_id uuid,
  p_expected_version integer,
  p_timezone text,
  p_hours jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_time constant text := '^([01][0-9]|2[0-3]):[0-5][0-9]$';
  v_uid uuid;
  v_restaurant pedidos.restaurants%rowtype;
  v_before pedidos.store_settings%rowtype;
  v_after_version integer;
  v_before_hours jsonb;
  v_after_hours jsonb;
  v_day jsonb;
  v_dow integer;
  v_seen boolean[] := array[false, false, false, false, false, false, false];
  v_closed boolean[] := array[false, false, false, false, false, false, false];
  v_opens time[] := array[null, null, null, null, null, null, null]::time[];
  v_closes time[] := array[null, null, null, null, null, null, null]::time[];
  v_next integer;
  v_timezone text;
  v_key text;
begin
  v_uid := pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'SETTINGS');

  if p_expected_version is null or p_hours is null or jsonb_typeof(p_hours) <> 'array'
    or jsonb_array_length(p_hours) <> 7 then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
  end if;

  for v_day in select d.value from jsonb_array_elements(p_hours) as d(value) loop
    if jsonb_typeof(v_day) <> 'object' then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
    for v_key in select k from jsonb_object_keys(v_day) as k loop
      if v_key not in ('day_of_week', 'is_closed', 'opens_at', 'closes_at') then
        raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
      end if;
    end loop;
    v_dow := pedidos_private.mobipedidos_jsonb_int(v_day -> 'day_of_week', 0, 6)::integer;
    if v_dow is null or v_seen[v_dow + 1] or jsonb_typeof(v_day -> 'is_closed') is distinct from 'boolean' then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
    v_seen[v_dow + 1] := true;
    v_closed[v_dow + 1] := (v_day ->> 'is_closed')::boolean;
    if not v_closed[v_dow + 1] then
      if jsonb_typeof(v_day -> 'opens_at') is distinct from 'string'
        or jsonb_typeof(v_day -> 'closes_at') is distinct from 'string'
        or (v_day ->> 'opens_at') !~ c_time or (v_day ->> 'closes_at') !~ c_time then
        raise exception using errcode = 'P0001', message = 'MP-SETTINGS-422-HOURS_INVALID';
      end if;
      v_opens[v_dow + 1] := (v_day ->> 'opens_at')::time;
      v_closes[v_dow + 1] := (v_day ->> 'closes_at')::time;
    end if;
  end loop;

  -- An overnight window must end before the next day's window starts.
  for v_d in 0..6 loop
    v_next := (v_d + 1) % 7;
    if not v_closed[v_d + 1] and v_opens[v_d + 1] > v_closes[v_d + 1]
      and not v_closed[v_next + 1]
      and (v_opens[v_next + 1] = v_closes[v_next + 1] or v_opens[v_next + 1] < v_closes[v_d + 1]) then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-422-HOURS_OVERLAP';
    end if;
  end loop;

  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id for update;
  v_timezone := v_restaurant.timezone;
  if p_timezone is not null and p_timezone is distinct from v_restaurant.timezone then
    if length(p_timezone) > 64
      or not exists (select 1 from pg_catalog.pg_timezone_names tz where tz.name = p_timezone) then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-422-TIMEZONE';
    end if;
    v_timezone := p_timezone;
  end if;

  if not pedidos_private.mobipedidos_entitlement_active(p_restaurant_id) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-402-ENTITLEMENT';
  end if;

  perform pedidos_private.mobipedidos_ensure_store_settings(p_restaurant_id);
  select s.* into v_before from pedidos.store_settings s where s.restaurant_id = p_restaurant_id for update;
  if v_before.version <> p_expected_version and not (p_expected_version = 0 and v_before.version = 1) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-409-VERSION_CONFLICT';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'day_of_week', h.day_of_week, 'opens_at', left(h.opens_at::text, 5),
    'closes_at', left(h.closes_at::text, 5), 'is_closed', h.is_closed
  ) order by h.day_of_week), '[]'::jsonb)
  into v_before_hours
  from pedidos.business_hours h where h.restaurant_id = p_restaurant_id;

  insert into pedidos.business_hours (restaurant_id, day_of_week, opens_at, closes_at, is_closed)
  select p_restaurant_id, d::smallint,
         case when v_closed[d + 1] then null else v_opens[d + 1] end,
         case when v_closed[d + 1] then null else v_closes[d + 1] end,
         v_closed[d + 1]
  from generate_series(0, 6) as d
  on conflict (restaurant_id, day_of_week) do update
  set opens_at = excluded.opens_at, closes_at = excluded.closes_at, is_closed = excluded.is_closed;

  if v_timezone is distinct from v_restaurant.timezone then
    update pedidos.restaurants set timezone = v_timezone, version = version + 1 where id = p_restaurant_id;
  end if;

  update pedidos.store_settings set version = version + 1 where id = v_before.id
  returning version into v_after_version;

  select coalesce(jsonb_agg(jsonb_build_object(
    'day_of_week', h.day_of_week, 'opens_at', left(h.opens_at::text, 5),
    'closes_at', left(h.closes_at::text, 5), 'is_closed', h.is_closed
  ) order by h.day_of_week), '[]'::jsonb)
  into v_after_hours
  from pedidos.business_hours h where h.restaurant_id = p_restaurant_id;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_restaurant.tenant_id, p_restaurant_id, v_uid, 'store.hours.replace', 'restaurant', p_restaurant_id,
    jsonb_build_object('version', v_before.version, 'timezone', v_restaurant.timezone, 'hours', v_before_hours),
    jsonb_build_object('version', v_after_version, 'timezone', v_timezone, 'hours', v_after_hours)
  );

  perform pedidos_private.mobipedidos_enqueue_storefront_invalidation(
    p_restaurant_id, 'business_hours', jsonb_build_object('settings_version', v_after_version));

  return jsonb_build_object(
    'version', v_after_version,
    'timezone', v_timezone,
    'hours', v_after_hours,
    'open_now', pedidos_private.mobipedidos_store_is_open(p_restaurant_id, now())
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Delivery zones: create (idempotent) / update (versioned) and
--    archive/reactivate. Zones are never deleted (orders reference them).
--    Coverage is by CEP prefix (the only boundary checkout understands).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_upsert_delivery_zone(
  p_restaurant_id uuid,
  p_zone_id uuid,
  p_expected_version integer,
  p_zone jsonb,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid;
  v_restaurant pedidos.restaurants%rowtype;
  v_before pedidos.delivery_zones%rowtype;
  v_after pedidos.delivery_zones%rowtype;
  v_name text;
  v_fee bigint;
  v_min_order bigint;
  v_min_minutes bigint;
  v_max_minutes bigint;
  v_prefixes jsonb;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_receipt jsonb;
  v_key text;
begin
  v_uid := pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'SETTINGS');

  if p_zone is null or jsonb_typeof(p_zone) <> 'object' then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
  end if;
  for v_key in select k from jsonb_object_keys(p_zone) as k loop
    if v_key not in ('name', 'fee_cents', 'min_order_cents', 'min_minutes', 'max_minutes', 'postal_code_prefixes') then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
  end loop;
  if p_zone_id is null then
    if p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
      or p_idempotency_key !~ '^[A-Za-z0-9._:-]+$' then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
  elsif p_expected_version is null then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
  end if;

  v_name := btrim(p_zone ->> 'name');
  v_fee := pedidos_private.mobipedidos_jsonb_int(p_zone -> 'fee_cents', 0, 100000);
  v_min_order := pedidos_private.mobipedidos_jsonb_int(coalesce(p_zone -> 'min_order_cents', '0'::jsonb), 0, 10000000);
  v_min_minutes := pedidos_private.mobipedidos_jsonb_int(p_zone -> 'min_minutes', 1, 600);
  v_max_minutes := pedidos_private.mobipedidos_jsonb_int(p_zone -> 'max_minutes', 1, 600);
  if jsonb_typeof(p_zone -> 'name') is distinct from 'string' or length(v_name) not between 1 and 80
    or v_fee is null or v_min_order is null or v_min_minutes is null or v_max_minutes is null
    or jsonb_typeof(p_zone -> 'postal_code_prefixes') is distinct from 'array'
    or jsonb_array_length(p_zone -> 'postal_code_prefixes') not between 1 and 100
    or exists (
      select 1 from jsonb_array_elements(p_zone -> 'postal_code_prefixes') as p(value)
      where jsonb_typeof(p.value) <> 'string' or (p.value #>> '{}') !~ '^[0-9]{1,5}-?[0-9]{0,3}$'
        or length(regexp_replace(p.value #>> '{}', '[^0-9]', '', 'g')) not between 1 and 8
    ) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
  end if;
  if v_max_minutes < v_min_minutes then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-422-ZONE_ETA';
  end if;

  -- Canonical prefixes: digits only, unique, sorted.
  select jsonb_agg(x.prefix order by x.prefix)
  into v_prefixes
  from (
    select distinct regexp_replace(p.value #>> '{}', '[^0-9]', '', 'g') as prefix
    from jsonb_array_elements(p_zone -> 'postal_code_prefixes') as p(value)
  ) x;

  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;

  if p_zone_id is null then
    v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object('restaurant_id', p_restaurant_id, 'zone', p_zone)::text);
    insert into pedidos_private.command_idempotency (
      tenant_id, restaurant_id, idempotency_key, command_name, request_hash
    ) values (
      v_restaurant.tenant_id, p_restaurant_id, p_idempotency_key, /* not a secret */ 'upsert_delivery_zone.v1', v_hash
    )
    on conflict (restaurant_id, idempotency_key) do nothing;
    if not found then
      select c.* into v_command
      from pedidos_private.command_idempotency c
      where c.restaurant_id = p_restaurant_id and c.idempotency_key = p_idempotency_key
      for update;
      if v_command.command_name is distinct from 'upsert_delivery_zone.v1'
        or v_command.request_hash is distinct from v_hash
        or v_command.status is distinct from 'succeeded'
        or v_command.response_body is null then
        raise exception using errcode = 'P0001', message = 'MP-SETTINGS-409-IDEMPOTENCY';
      end if;
      return v_command.response_body || jsonb_build_object('idempotent_replay', true);
    end if;
  end if;

  if not pedidos_private.mobipedidos_entitlement_active(p_restaurant_id) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-402-ENTITLEMENT';
  end if;

  if p_zone_id is not null then
    select z.* into v_before from pedidos.delivery_zones z
    where z.id = p_zone_id and z.restaurant_id = p_restaurant_id
    for update;
    if not found then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-404-ZONE';
    end if;
    if v_before.version <> p_expected_version then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-409-VERSION_CONFLICT';
    end if;
  end if;

  -- Serialise zone writes of the restaurant so the prefix check is reliable.
  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-zones:' || p_restaurant_id::text, 0));

  -- The same CEP prefix in two active zones would make coverage ambiguous.
  if (p_zone_id is null or v_before.is_active) and exists (
    select 1
    from pedidos.delivery_zones z
    cross join lateral jsonb_array_elements_text(
      case when jsonb_typeof(z.boundary -> 'postal_code_prefixes') = 'array'
        then z.boundary -> 'postal_code_prefixes' else '[]'::jsonb end) as p(prefix)
    where z.restaurant_id = p_restaurant_id and z.is_active
      and z.id is distinct from p_zone_id
      and v_prefixes ? regexp_replace(p.prefix, '[^0-9]', '', 'g')
  ) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-409-ZONE_PREFIX_CONFLICT';
  end if;

  if p_zone_id is null then
    insert into pedidos.delivery_zones (
      restaurant_id, name, fee_cents, min_order_cents, min_minutes, max_minutes, is_active, boundary
    ) values (
      p_restaurant_id, v_name, v_fee, v_min_order, v_min_minutes::integer, v_max_minutes::integer, true,
      jsonb_build_object('postal_code_prefixes', v_prefixes)
    )
    returning * into v_after;
  else
    update pedidos.delivery_zones
    set name = v_name,
        fee_cents = v_fee,
        min_order_cents = v_min_order,
        min_minutes = v_min_minutes::integer,
        max_minutes = v_max_minutes::integer,
        boundary = coalesce(boundary, '{}'::jsonb) || jsonb_build_object('postal_code_prefixes', v_prefixes),
        version = version + 1
    where id = v_before.id
    returning * into v_after;
  end if;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (
    v_restaurant.tenant_id, p_restaurant_id, v_uid,
    case when p_zone_id is null then 'store.zone.create' else 'store.zone.update' end,
    'delivery_zone', v_after.id,
    case when p_zone_id is null then null else to_jsonb(v_before) end,
    to_jsonb(v_after),
    p_idempotency_key
  );

  perform pedidos_private.mobipedidos_enqueue_storefront_invalidation(
    p_restaurant_id, 'delivery_zones', jsonb_build_object('zone_id', v_after.id, 'zone_version', v_after.version));

  v_receipt := jsonb_build_object(
    'id', v_after.id,
    'version', v_after.version,
    'is_active', v_after.is_active,
    'postal_code_prefixes', v_prefixes,
    'idempotent_replay', false
  );

  if p_zone_id is null then
    update pedidos_private.command_idempotency
    set status = 'succeeded', response_code = 201, response_body = v_receipt, completed_at = now()
    where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;
  end if;

  return v_receipt;
end;
$$;

create or replace function pedidos.mobipedidos_set_delivery_zone_active(
  p_zone_id uuid,
  p_expected_version integer,
  p_active boolean
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid;
  v_zone pedidos.delivery_zones%rowtype;
  v_after pedidos.delivery_zones%rowtype;
  v_tenant_id uuid;
begin
  if p_zone_id is null or p_expected_version is null or p_active is null then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
  end if;
  select z.* into v_zone from pedidos.delivery_zones z where z.id = p_zone_id;
  -- Unknown zone and foreign zone answer the same (no cross-tenant probing).
  v_uid := pedidos_private.mobipedidos_require_role(
    v_zone.restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'SETTINGS');

  if not pedidos_private.mobipedidos_entitlement_active(v_zone.restaurant_id) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-402-ENTITLEMENT';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-zones:' || v_zone.restaurant_id::text, 0));
  select z.* into v_zone from pedidos.delivery_zones z where z.id = p_zone_id for update;
  if v_zone.version <> p_expected_version then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-409-VERSION_CONFLICT';
  end if;
  if v_zone.is_active = p_active then
    return jsonb_build_object('id', v_zone.id, 'version', v_zone.version, 'is_active', v_zone.is_active);
  end if;

  if p_active and exists (
    select 1
    from pedidos.delivery_zones z
    cross join lateral jsonb_array_elements_text(
      case when jsonb_typeof(z.boundary -> 'postal_code_prefixes') = 'array'
        then z.boundary -> 'postal_code_prefixes' else '[]'::jsonb end) as p(prefix)
    where z.restaurant_id = v_zone.restaurant_id and z.is_active and z.id <> v_zone.id
      and jsonb_typeof(v_zone.boundary -> 'postal_code_prefixes') = 'array'
      and exists (
        select 1 from jsonb_array_elements_text(v_zone.boundary -> 'postal_code_prefixes') as mine(prefix)
        where regexp_replace(mine.prefix, '[^0-9]', '', 'g') = regexp_replace(p.prefix, '[^0-9]', '', 'g')
      )
  ) then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-409-ZONE_PREFIX_CONFLICT';
  end if;

  update pedidos.delivery_zones set is_active = p_active, version = version + 1
  where id = v_zone.id
  returning * into v_after;

  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = v_zone.restaurant_id;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_tenant_id, v_zone.restaurant_id, v_uid,
    case when p_active then 'store.zone.reactivate' else 'store.zone.archive' end,
    'delivery_zone', v_zone.id,
    jsonb_build_object('is_active', v_zone.is_active, 'version', v_zone.version),
    jsonb_build_object('is_active', v_after.is_active, 'version', v_after.version)
  );

  perform pedidos_private.mobipedidos_enqueue_storefront_invalidation(
    v_zone.restaurant_id, 'delivery_zones', jsonb_build_object('zone_id', v_zone.id, 'zone_version', v_after.version));

  return jsonb_build_object('id', v_after.id, 'version', v_after.version, 'is_active', v_after.is_active);
end;
$$;

-- Zone minimum order, enforced in the checkout transaction (the order row is
-- written by pedidos.mobipedidos_create_order; the error rolls it back).
create or replace function pedidos_private.mobipedidos_enforce_zone_min_order()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.delivery_zone_id is not null and exists (
    select 1 from pedidos.delivery_zones z
    where z.id = new.delivery_zone_id and new.subtotal_cents < z.min_order_cents
  ) then
    raise exception using errcode = 'P0001', message = 'MP-ORDER-422-MIN_ORDER';
  end if;
  return new;
end;
$$;

drop trigger if exists orders_zone_min_order on pedidos.orders;
create trigger orders_zone_min_order
  before insert on pedidos.orders
  for each row execute function pedidos_private.mobipedidos_enforce_zone_min_order();

-- ---------------------------------------------------------------------------
-- 7. Team (memberships provisioned by EVA).
-- ---------------------------------------------------------------------------

-- Lists the restaurant's memberships for owner/admin/manager. Exposes only a
-- display name (EVA-provided), role and status: no e-mail, phone or EVA ids.
create or replace function pedidos.mobipedidos_list_team(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid;
  v_can_manage boolean;
  v_members jsonb;
begin
  v_uid := pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'TEAM');
  v_can_manage := pedidos_private.has_restaurant_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);

  select coalesce(jsonb_agg(jsonb_build_object(
    'membership_id', m.id,
    'role', m.role,
    'status', m.status,
    'version', m.version,
    'display_name', coalesce(
      nullif(btrim(u.raw_user_meta_data ->> 'full_name'), ''),
      nullif(btrim(u.raw_user_meta_data ->> 'name'), ''),
      nullif(btrim(i.payload #>> '{admin,name}'), '')
    ),
    'eva_managed', s.id is not null,
    'is_self', m.user_id = v_uid,
    'created_at', m.created_at,
    'updated_at', m.updated_at
  ) order by
    (m.status = 'active') desc,
    array_position(array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'cashier', 'kitchen', 'courier', 'viewer']::pedidos.membership_role[], m.role),
    m.created_at, m.id), '[]'::jsonb)
  into v_members
  from pedidos.memberships m
  left join auth.users u on u.id = m.user_id
  left join lateral (
    select sm.id, sm.source_request_id
    from pedidos_private.mobipedidos_eva_subject_mappings sm
    where sm.restaurant_id = m.restaurant_id and sm.auth_user_id = m.user_id
    order by sm.updated_at desc
    limit 1
  ) s on true
  left join pedidos_private.integration_inbox i on i.source = 'eva' and i.event_id = s.source_request_id
  where m.restaurant_id = p_restaurant_id;

  return jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'can_manage', v_can_manage,
    'assignable_roles', case when v_can_manage
      then '["manager", "operator", "kitchen", "cashier", "courier", "viewer"]'::jsonb
      else '[]'::jsonb end,
    'members', v_members
  );
end;
$$;

-- At least one active owner/admin must remain after the change.
create or replace function pedidos_private.mobipedidos_assert_admin_remains(p_restaurant_id uuid, p_excluding uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (
    select 1 from pedidos.memberships m
    where m.restaurant_id = p_restaurant_id and m.id <> p_excluding
      and m.status = 'active' and m.role in ('merchant_owner', 'merchant_admin')
  ) then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-LAST_ADMIN';
  end if;
end;
$$;

create or replace function pedidos.mobipedidos_change_member_role(
  p_membership_id uuid,
  p_expected_version integer,
  p_role pedidos.membership_role
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid;
  v_target pedidos.memberships%rowtype;
  v_after pedidos.memberships%rowtype;
begin
  if p_membership_id is null or p_expected_version is null or p_role is null then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-400-PAYLOAD';
  end if;
  select m.* into v_target from pedidos.memberships m where m.id = p_membership_id;
  v_uid := pedidos_private.mobipedidos_require_role(
    v_target.restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[], 'TEAM');

  if p_role not in ('manager', 'operator', 'kitchen', 'cashier', 'courier', 'viewer') then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-422-ROLE';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-team:' || v_target.restaurant_id::text, 0));
  select m.* into v_target from pedidos.memberships m where m.id = p_membership_id for update;

  if v_target.role = 'merchant_owner' then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-OWNER_MANAGED';
  end if;
  if v_target.status <> 'active' then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-INACTIVE';
  end if;
  if v_target.version <> p_expected_version then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-VERSION_CONFLICT';
  end if;
  if v_target.role = p_role then
    return jsonb_build_object('membership_id', v_target.id, 'role', v_target.role,
      'status', v_target.status, 'version', v_target.version, 'changed', false);
  end if;
  if v_target.role = 'merchant_admin' then
    perform pedidos_private.mobipedidos_assert_admin_remains(v_target.restaurant_id, v_target.id);
  end if;

  update pedidos.memberships set role = p_role, version = version + 1
  where id = v_target.id
  returning * into v_after;

  -- Keep the EVA identity mapping in line so the next SSO login keeps the role.
  update pedidos_private.mobipedidos_eva_subject_mappings
  set role = p_role, updated_at = now()
  where restaurant_id = v_target.restaurant_id and auth_user_id = v_target.user_id;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_target.tenant_id, v_target.restaurant_id, v_uid, 'team.member.role', 'membership', v_target.id,
    jsonb_build_object('role', v_target.role, 'version', v_target.version),
    jsonb_build_object('role', v_after.role, 'version', v_after.version)
  );

  return jsonb_build_object('membership_id', v_after.id, 'role', v_after.role,
    'status', v_after.status, 'version', v_after.version, 'changed', true);
end;
$$;

-- Local deactivation ('suspended') and reactivation. 'revoked' comes from EVA
-- (revoke) and is restored only by EVA provisioning + SSO.
create or replace function pedidos.mobipedidos_set_member_active(
  p_membership_id uuid,
  p_expected_version integer,
  p_active boolean
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid;
  v_target pedidos.memberships%rowtype;
  v_after pedidos.memberships%rowtype;
  v_status pedidos.membership_status;
begin
  if p_membership_id is null or p_expected_version is null or p_active is null then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-400-PAYLOAD';
  end if;
  select m.* into v_target from pedidos.memberships m where m.id = p_membership_id;
  v_uid := pedidos_private.mobipedidos_require_role(
    v_target.restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[], 'TEAM');

  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-team:' || v_target.restaurant_id::text, 0));
  select m.* into v_target from pedidos.memberships m where m.id = p_membership_id for update;

  if v_target.role = 'merchant_owner' then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-OWNER_MANAGED';
  end if;
  if v_target.status = 'revoked' then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-REVOKED';
  end if;
  if v_target.version <> p_expected_version then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-VERSION_CONFLICT';
  end if;

  v_status := (case when p_active then 'active' else 'suspended' end)::pedidos.membership_status;
  if v_target.status = v_status then
    return jsonb_build_object('membership_id', v_target.id, 'role', v_target.role,
      'status', v_target.status, 'version', v_target.version, 'changed', false);
  end if;
  if not p_active and v_target.role = 'merchant_admin' then
    perform pedidos_private.mobipedidos_assert_admin_remains(v_target.restaurant_id, v_target.id);
  end if;

  update pedidos.memberships set status = v_status, version = version + 1
  where id = v_target.id
  returning * into v_after;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_target.tenant_id, v_target.restaurant_id, v_uid,
    case when p_active then 'team.member.reactivate' else 'team.member.suspend' end,
    'membership', v_target.id,
    jsonb_build_object('status', v_target.status, 'version', v_target.version),
    jsonb_build_object('status', v_after.status, 'version', v_after.version)
  );

  return jsonb_build_object('membership_id', v_after.id, 'role', v_after.role,
    'status', v_after.status, 'version', v_after.version, 'changed', true);
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. SSO link keeps local team decisions (supersedes 20261018200000 body;
--    same signature, grants and receipt). Differences:
--    * a membership suspended locally is not reactivated by a login
--      (MP-SSO-403-MEMBERSHIP_SUSPENDED); a revoked one (EVA revoke) is;
--    * memberships.version is bumped when role or status changes.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_link_auth_user(
  p_eva_subject text,
  p_restaurant_id uuid,
  p_auth_user_id uuid,
  p_role pedidos.membership_role default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_subject text := lower(btrim(coalesce(p_eva_subject, '')));
  v_tenant_id uuid;
  v_mapping pedidos_private.mobipedidos_eva_subject_mappings%rowtype;
  v_membership_id uuid;
begin
  if length(v_subject) not between 1 and 255 or p_restaurant_id is null or p_auth_user_id is null then
    raise exception using errcode = 'P0001', message = 'MP-SSO-400-PAYLOAD';
  end if;

  -- Defence in depth: never link an identity to a store without an active entitlement.
  select r.tenant_id into v_tenant_id
  from pedidos.restaurants r
  join pedidos.eva_installations i on i.restaurant_id = r.id and i.status = 'active'
  join pedidos.entitlement_cache e on e.restaurant_id = r.id and e.status = 'active'
    and (e.valid_until is null or e.valid_until > now())
  where r.id = p_restaurant_id and r.is_active and r.status = 'active';
  if v_tenant_id is null then
    raise exception using errcode = 'P0001', message = 'MP-SSO-403-ENTITLEMENT';
  end if;

  insert into pedidos_private.mobipedidos_eva_subject_mappings (tenant_id, restaurant_id, eva_subject_id, role)
  values (v_tenant_id, p_restaurant_id, v_subject, coalesce(p_role, 'merchant_admin'::pedidos.membership_role))
  on conflict (restaurant_id, eva_subject_id) do nothing;

  select * into v_mapping from pedidos_private.mobipedidos_eva_subject_mappings s
  where s.restaurant_id = p_restaurant_id and s.eva_subject_id = v_subject
  for update;

  -- A store admin suspended this person locally: the login does not undo it.
  if exists (
    select 1 from pedidos.memberships m
    where m.restaurant_id = p_restaurant_id and m.status = 'suspended'
      and m.user_id in (p_auth_user_id, coalesce(v_mapping.auth_user_id, p_auth_user_id))
  ) then
    raise exception using errcode = 'P0001', message = 'MP-SSO-403-MEMBERSHIP_SUSPENDED';
  end if;

  -- The subject was re-created in Auth: retire the stale user's membership.
  if v_mapping.auth_user_id is not null and v_mapping.auth_user_id <> p_auth_user_id then
    update pedidos.memberships set status = 'revoked', version = version + 1
    where user_id = v_mapping.auth_user_id and restaurant_id = p_restaurant_id and status <> 'revoked';
  end if;

  update pedidos_private.mobipedidos_eva_subject_mappings
  set auth_user_id = p_auth_user_id,
      linked_at = coalesce(linked_at, now()),
      updated_at = now()
  where id = v_mapping.id;

  -- The mapping role is authoritative for EVA-managed identities (local role
  -- changes are mirrored onto the mapping by mobipedidos_change_member_role).
  insert into pedidos.memberships as m (tenant_id, restaurant_id, user_id, role, status)
  values (v_tenant_id, p_restaurant_id, p_auth_user_id, v_mapping.role, 'active')
  on conflict (user_id, restaurant_id) do update
  set status = 'active',
      role = excluded.role,
      tenant_id = excluded.tenant_id,
      version = case
        when m.status is distinct from 'active'::pedidos.membership_status or m.role is distinct from excluded.role
          then m.version + 1
        else m.version
      end
  returning id into v_membership_id;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data)
  values (v_tenant_id, p_restaurant_id, p_auth_user_id, 'eva.sso.link', 'membership', v_membership_id,
          jsonb_build_object('role', v_mapping.role));

  return jsonb_build_object(
    'membership_id', v_membership_id,
    'tenant_id', v_tenant_id,
    'restaurant_id', p_restaurant_id,
    'role', v_mapping.role
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. Grants. Supabase grants EXECUTE on new public functions to anon,
--    authenticated and service_role by default: revoke first.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_require_role(uuid, pedidos.membership_role[], text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_jsonb_int(jsonb, bigint, bigint) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_enqueue_storefront_invalidation(uuid, text, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ensure_store_settings(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_enforce_zone_min_order() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_assert_admin_remains(uuid, uuid) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_get_store_settings(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_update_store_settings(uuid, integer, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_replace_business_hours(uuid, integer, text, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_upsert_delivery_zone(uuid, uuid, integer, jsonb, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_set_delivery_zone_active(uuid, integer, boolean) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_list_team(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_change_member_role(uuid, integer, pedidos.membership_role) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_set_member_active(uuid, integer, boolean) from public, anon, authenticated, service_role;

grant execute on function pedidos.mobipedidos_get_store_settings(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_update_store_settings(uuid, integer, jsonb) to authenticated;
grant execute on function pedidos.mobipedidos_replace_business_hours(uuid, integer, text, jsonb) to authenticated;
grant execute on function pedidos.mobipedidos_upsert_delivery_zone(uuid, uuid, integer, jsonb, text) to authenticated;
grant execute on function pedidos.mobipedidos_set_delivery_zone_active(uuid, integer, boolean) to authenticated;
grant execute on function pedidos.mobipedidos_list_team(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_change_member_role(uuid, integer, pedidos.membership_role) to authenticated;
grant execute on function pedidos.mobipedidos_set_member_active(uuid, integer, boolean) to authenticated;

revoke all on function pedidos.mobipedidos_link_auth_user(text, uuid, uuid, pedidos.membership_role) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_link_auth_user(text, uuid, uuid, pedidos.membership_role) to service_role;

commit;
