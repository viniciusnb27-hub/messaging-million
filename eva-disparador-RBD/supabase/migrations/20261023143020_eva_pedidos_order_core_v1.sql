-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261018100000_mobipedidos_order_core_v1.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- WS-3 / round 1: production Order Core (checkout + transitions).
-- Implements docs/v2/contracts/ROUND1-CONTRACT.md sections 2 and 4.
--
-- Replaces the local-only commands from 20260830024415 (never applied
-- remotely): they priced without modifiers, broke the delivery_address CHECK,
-- trusted `is_test` from the client and used a global order number sequence.
--
-- Rollback: see docs in the PR. In short, drop the functions/tables created
-- here (`mobipedidos_create_order`, `mobipedidos_transition_order`,
-- `pedidos_private.restaurant_order_counters`, helpers) and the two orders columns.
-- No data migration is involved; the v2 database only holds test data.

begin;

-- ---------------------------------------------------------------------------
-- 1. Retire the local-only command boundary.
-- ---------------------------------------------------------------------------
drop function if exists pedidos.mobipedidos_create_order_local(uuid, uuid, text, jsonb);
drop function if exists pedidos.mobipedidos_transition_order_local(
  uuid, uuid, uuid, pedidos.order_status, integer, text, text
);
drop sequence if exists pedidos_private.order_number_sequence;

-- ---------------------------------------------------------------------------
-- 2. Schema additions.
-- ---------------------------------------------------------------------------
alter table pedidos.orders add column if not exists is_test boolean not null default false;
alter table pedidos.orders add column if not exists estimated_minutes integer;
alter table pedidos.orders drop constraint if exists orders_estimated_minutes_check;
alter table pedidos.orders add constraint orders_estimated_minutes_check
  check (estimated_minutes is null or estimated_minutes between 1 and 2880);

-- Billing meter state (same semantics as the local version: one positive
-- event per order, reversal references it, never deleted).
create table if not exists pedidos_private.order_billable_events (
  order_id uuid primary key references pedidos.orders(id),
  state text not null check (state in ('billable', 'reversed')),
  positive_event_id uuid not null references pedidos_private.outbox_events(id),
  updated_at timestamptz not null default now()
);

-- Per-restaurant order number counter. The upsert takes a row lock, so two
-- concurrent checkouts of the same restaurant serialize only on this row.
create table pedidos_private.restaurant_order_counters (
  restaurant_id uuid primary key references pedidos.restaurants(id),
  last_number bigint not null default 0 check (last_number >= 0),
  updated_at timestamptz not null default now()
);

revoke all on pedidos_private.order_billable_events from public, anon, authenticated;
revoke all on pedidos_private.restaurant_order_counters from public, anon, authenticated;

create index if not exists orders_tracking_lookup_idx on pedidos.orders (tracking_token_hash);
create index if not exists order_items_scope_idx on pedidos.order_items (restaurant_id, order_id);
create index if not exists outbox_aggregate_idx on pedidos_private.outbox_events (aggregate_id, created_at);

-- ---------------------------------------------------------------------------
-- 3. Internal helpers (not exposed: the internal schema has no grants).
-- ---------------------------------------------------------------------------

-- Store open check in the restaurant timezone.
-- Documented rule: a restaurant without any business_hours row is treated as
-- open 24h (provisioning seeds default hours; an empty set must not silently
-- block every order). opens_at = closes_at means open the whole day; opens_at
-- > closes_at is an overnight window that continues into the next day.
create or replace function pedidos_private.mobipedidos_store_is_open(
  p_restaurant_id uuid,
  p_at timestamptz default now()
) returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_timezone text;
  v_local timestamp;
  v_day integer;
  v_time time;
begin
  select r.timezone into v_timezone from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_timezone is null then
    return false;
  end if;
  if not exists (select 1 from pedidos.business_hours h where h.restaurant_id = p_restaurant_id) then
    return true;
  end if;
  begin
    v_local := p_at at time zone v_timezone;
  exception when invalid_parameter_value then
    return false;
  end;
  v_day := extract(dow from v_local)::integer;
  v_time := v_local::time;
  return exists (
    select 1
    from pedidos.business_hours h
    where h.restaurant_id = p_restaurant_id
      and not h.is_closed
      and (
        (h.day_of_week = v_day and (
          h.opens_at = h.closes_at
          or (h.opens_at < h.closes_at and v_time >= h.opens_at and v_time < h.closes_at)
          or (h.opens_at > h.closes_at and v_time >= h.opens_at)
        ))
        or (h.day_of_week = (v_day + 6) % 7 and h.opens_at > h.closes_at and v_time < h.closes_at)
      )
  );
end;
$$;

create or replace function pedidos_private.mobipedidos_entitlement_active(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1
    from pedidos.entitlement_cache e
    where e.restaurant_id = p_restaurant_id
      and e.product_code = 'MOBIPEDIDOS'
      and e.status = 'active'
      and (e.valid_until is null or e.valid_until > now())
  );
$$;

-- The current published menu version of a restaurant (one per restaurant is
-- enforced by publish_menu; the partial unique index enforces one per menu).
create or replace function pedidos_private.mobipedidos_current_menu_version(p_restaurant_id uuid)
returns uuid
language sql stable security definer set search_path = ''
as $$
  select mv.id
  from pedidos.menu_versions mv
  join pedidos.menus m on m.id = mv.menu_id
  where mv.restaurant_id = p_restaurant_id
    and mv.status = 'published'
    and m.is_active
  order by mv.published_at desc, mv.version desc
  limit 1;
$$;

-- Boolean flag from store_settings.config with a default for absent/invalid.
create or replace function pedidos_private.mobipedidos_config_flag(p_config jsonb, p_key text, p_default boolean)
returns boolean
language sql immutable set search_path = ''
as $$
  select case
    when jsonb_typeof(coalesce(p_config, '{}'::jsonb) -> p_key) = 'boolean'
      then (p_config ->> p_key)::boolean
    else p_default
  end;
$$;

-- Accepted payment methods: config.payment_methods filtered to the contract
-- set, defaulting to all four when absent or empty.
create or replace function pedidos_private.mobipedidos_payment_methods(p_config jsonb)
returns jsonb
language sql immutable set search_path = ''
as $$
  with configured as (
    select distinct m.value as method
    from jsonb_array_elements_text(
      case when jsonb_typeof(coalesce(p_config, '{}'::jsonb) -> 'payment_methods') = 'array'
        then p_config -> 'payment_methods' else '[]'::jsonb end
    ) as m(value)
    where m.value in ('cash', 'pix', 'credit_card', 'debit_card')
  )
  select case
    when exists (select 1 from configured)
      then (
        select jsonb_agg(c.method order by array_position(array['cash', 'pix', 'credit_card', 'debit_card'], c.method))
        from configured c
      )
    else '["cash", "pix", "credit_card", "debit_card"]'::jsonb
  end;
$$;

create or replace function pedidos_private.mobipedidos_sha256(p_value text)
returns text
language sql immutable set search_path = ''
as $$
  select encode(extensions.digest(p_value, 'sha256'), 'hex');
$$;

create or replace function pedidos_private.mobipedidos_is_uuid(p_value text)
returns boolean
language sql immutable set search_path = ''
as $$
  select coalesce(p_value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', false);
$$;

create or replace function pedidos_private.mobipedidos_enqueue(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_event_type text,
  p_aggregate_id uuid,
  p_payload jsonb
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
begin
  insert into pedidos_private.outbox_events (
    tenant_id, restaurant_id, event_type, aggregate_type, aggregate_id, payload, payload_hash
  ) values (
    p_tenant_id, p_restaurant_id, p_event_type, 'order', p_aggregate_id, p_payload,
    pedidos_private.mobipedidos_sha256(p_payload::text)
  )
  returning id into v_id;
  return v_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Checkout: pedidos.mobipedidos_create_order (service_role only).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_create_order(
  p_slug text,
  p_idempotency_key text,
  p_payload jsonb
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_settings pedidos.store_settings%rowtype;
  v_config jsonb := '{}'::jsonb;
  v_accepting boolean;
  v_min_order bigint;
  v_prep integer;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_order_type text;
  v_payment_method text;
  v_name text;
  v_phone text;
  v_notes text;
  v_menu_version_id uuid;
  v_item jsonb;
  v_modifier jsonb;
  v_line jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_product pedidos.products%rowtype;
  v_selected uuid[];
  v_violations integer;
  v_adjustment bigint;
  v_modifier_rows jsonb;
  v_quantity integer;
  v_unit bigint;
  v_item_notes text;
  v_subtotal bigint := 0;
  v_fee bigint := 0;
  v_total bigint;
  v_zone_id uuid;
  v_zone pedidos.delivery_zones%rowtype;
  v_address jsonb;
  v_raw_address jsonb;
  v_postal text;
  v_field text;
  v_is_test boolean;
  v_order_id uuid := gen_random_uuid();
  v_item_id uuid;
  v_customer_id uuid := gen_random_uuid();
  v_number bigint;
  v_order_number text;
  v_token text;
  v_estimated integer;
  v_receipt jsonb;
begin
  -- Envelope.
  if p_slug is null or p_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' or length(p_slug) > 120 then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or p_idempotency_key !~ '^[A-Za-z0-9._:-]+$'
    or p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  select r.* into v_restaurant
  from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.slug = p_slug and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  -- Idempotency first, so a replay returns the original receipt even if the
  -- store has since closed or the menu changed.
  v_hash := pedidos_private.mobipedidos_sha256(p_payload::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, p_idempotency_key, /* not a secret */ 'create_order.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_restaurant.id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'create_order.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  -- Payload shape.
  v_order_type := p_payload ->> 'order_type';
  v_payment_method := p_payload ->> 'payment_method';
  if jsonb_typeof(p_payload -> 'order_type') is distinct from 'string'
    or v_order_type not in ('pickup', 'delivery')
    or jsonb_typeof(p_payload -> 'payment_method') is distinct from 'string'
    or v_payment_method not in ('cash', 'pix', 'credit_card', 'debit_card')
    or not pedidos_private.mobipedidos_is_uuid(p_payload ->> 'menu_version_id')
    or jsonb_typeof(p_payload -> 'menu_version_id') is distinct from 'string'
    or jsonb_typeof(p_payload -> 'consumer') is distinct from 'object'
    or jsonb_typeof(p_payload #> '{consumer,name}') is distinct from 'string'
    or jsonb_typeof(p_payload #> '{consumer,phone}') is distinct from 'string'
    or jsonb_typeof(p_payload -> 'items') is distinct from 'array' then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_menu_version_id := (p_payload ->> 'menu_version_id')::uuid;

  v_name := btrim(p_payload #>> '{consumer,name}');
  v_phone := regexp_replace(p_payload #>> '{consumer,phone}', '[^0-9]', '', 'g');
  if length(v_name) not between 1 and 160
    or length(p_payload #>> '{consumer,phone}') > 32
    or p_payload #>> '{consumer,phone}' !~ '^[0-9 ()+.-]+$'
    or length(v_phone) not between 8 and 20 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  if p_payload ? 'notes' and jsonb_typeof(p_payload -> 'notes') not in ('null', 'string') then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_notes := nullif(btrim(p_payload ->> 'notes'), '');
  if length(v_notes) > 500 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  if jsonb_array_length(p_payload -> 'items') not between 1 and 50 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  for v_item in select i.value from jsonb_array_elements(p_payload -> 'items') as i(value) loop
    if jsonb_typeof(v_item) is distinct from 'object'
      or jsonb_typeof(v_item -> 'product_id') is distinct from 'string'
      or not pedidos_private.mobipedidos_is_uuid(v_item ->> 'product_id')
      or jsonb_typeof(v_item -> 'quantity') is distinct from 'number'
      or not coalesce(v_item ->> 'quantity' ~ '^[1-9][0-9]?$', false)
      or (v_item ? 'notes' and jsonb_typeof(v_item -> 'notes') not in ('null', 'string'))
      or length(v_item ->> 'notes') > 500
      or (v_item ? 'modifiers' and jsonb_typeof(v_item -> 'modifiers') not in ('null', 'array')) then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
    if jsonb_typeof(v_item -> 'modifiers') = 'array' then
      if jsonb_array_length(v_item -> 'modifiers') > 50 then
        raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
      end if;
      for v_modifier in select m.value from jsonb_array_elements(v_item -> 'modifiers') as m(value) loop
        if jsonb_typeof(v_modifier) is distinct from 'object'
          or jsonb_typeof(v_modifier -> 'modifier_option_id') is distinct from 'string'
          or not pedidos_private.mobipedidos_is_uuid(v_modifier ->> 'modifier_option_id') then
          raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
        end if;
      end loop;
    end if;
  end loop;

  if v_order_type = 'delivery' then
    v_raw_address := p_payload #> '{delivery,address}';
    if jsonb_typeof(p_payload -> 'delivery') is distinct from 'object'
      or jsonb_typeof(p_payload #> '{delivery,zone_id}') is distinct from 'string'
      or not pedidos_private.mobipedidos_is_uuid(p_payload #>> '{delivery,zone_id}')
      or jsonb_typeof(v_raw_address) is distinct from 'object' then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
    foreach v_field in array array['street', 'number', 'neighborhood', 'city'] loop
      if jsonb_typeof(v_raw_address -> v_field) is distinct from 'string'
        or length(btrim(v_raw_address ->> v_field)) not between 1 and 160 then
        raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
      end if;
    end loop;
    if jsonb_typeof(v_raw_address -> 'postal_code') is distinct from 'string'
      or v_raw_address ->> 'postal_code' !~ '^[0-9]{5}-?[0-9]{3}$'
      or jsonb_typeof(v_raw_address -> 'state') is distinct from 'string'
      or v_raw_address ->> 'state' !~ '^[A-Za-z]{2}$'
      or (v_raw_address ? 'complement' and jsonb_typeof(v_raw_address -> 'complement') not in ('null', 'string'))
      or length(v_raw_address ->> 'complement') > 160 then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
    v_zone_id := (p_payload #>> '{delivery,zone_id}')::uuid;
    v_postal := replace(v_raw_address ->> 'postal_code', '-', '');
    v_address := jsonb_build_object(
      'postal_code', v_postal,
      'street', btrim(v_raw_address ->> 'street'),
      'number', btrim(v_raw_address ->> 'number'),
      'complement', nullif(btrim(v_raw_address ->> 'complement'), ''),
      'neighborhood', btrim(v_raw_address ->> 'neighborhood'),
      'city', btrim(v_raw_address ->> 'city'),
      'state', upper(v_raw_address ->> 'state')
    );
  end if;

  -- Store configuration (server-side only; never from the payload).
  select s.* into v_settings from pedidos.store_settings s where s.restaurant_id = v_restaurant.id;
  v_config := coalesce(v_settings.config, '{}'::jsonb);
  v_accepting := coalesce(v_settings.accepting_orders, true);
  v_min_order := coalesce(v_settings.min_order_cents, 0);
  v_prep := coalesce(v_settings.avg_preparation_minutes, 30);
  v_is_test := pedidos_private.mobipedidos_config_flag(v_config, 'test_mode', false);

  if not (pedidos_private.mobipedidos_payment_methods(v_config) ? v_payment_method) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if v_order_type = 'pickup' and not pedidos_private.mobipedidos_config_flag(v_config, 'pickup_enabled', true) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if v_order_type = 'delivery' and not pedidos_private.mobipedidos_config_flag(v_config, 'delivery_enabled', true) then
    raise exception 'MP-ORDER-422-DELIVERY_ZONE' using errcode = 'P0001';
  end if;

  if not pedidos_private.mobipedidos_entitlement_active(v_restaurant.id) then
    raise exception 'MP-ORDER-402-ENTITLEMENT' using errcode = 'P0001';
  end if;

  if not v_accepting or not pedidos_private.mobipedidos_store_is_open(v_restaurant.id, now()) then
    raise exception 'MP-ORDER-422-STORE_CLOSED' using errcode = 'P0001';
  end if;

  if v_menu_version_id is distinct from pedidos_private.mobipedidos_current_menu_version(v_restaurant.id) then
    raise exception 'MP-ORDER-409-MENU_VERSION' using errcode = 'P0001';
  end if;

  -- Price every line from the database.
  for v_item in select i.value from jsonb_array_elements(p_payload -> 'items') as i(value) loop
    select p.* into v_product
    from pedidos.products p
    join pedidos.categories c on c.id = p.category_id
    where p.id = (v_item ->> 'product_id')::uuid
      and p.restaurant_id = v_restaurant.id
      and p.menu_version_id = v_menu_version_id
      and p.active and p.available and c.active;
    if not found then
      raise exception 'MP-ORDER-422-UNAVAILABLE' using errcode = 'P0001';
    end if;

    v_quantity := (v_item ->> 'quantity')::integer;
    v_item_notes := nullif(btrim(v_item ->> 'notes'), '');
    v_selected := array(
      select (m.value ->> 'modifier_option_id')::uuid
      from jsonb_array_elements(
        case when jsonb_typeof(v_item -> 'modifiers') = 'array' then v_item -> 'modifiers' else '[]'::jsonb end
      ) as m(value)
    );

    if cardinality(v_selected) <> (select count(distinct s.id) from unnest(v_selected) as s(id)) then
      raise exception 'MP-ORDER-422-MODIFIERS' using errcode = 'P0001';
    end if;

    -- Every option must be active and belong to a group linked to the product.
    select count(*) into v_violations
    from unnest(v_selected) as s(id)
    where not exists (
      select 1
      from pedidos.modifier_options o
      join pedidos.modifier_groups g on g.id = o.modifier_group_id
      join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = g.id
      where o.id = s.id
        and o.active
        and pmg.product_id = v_product.id
        and g.restaurant_id = v_restaurant.id
    );
    if v_violations > 0 then
      raise exception 'MP-ORDER-422-UNAVAILABLE' using errcode = 'P0001';
    end if;

    -- Min / max / required per linked group.
    select count(*) into v_violations
    from pedidos.product_modifier_groups pmg
    join pedidos.modifier_groups g on g.id = pmg.modifier_group_id
    cross join lateral (
      select count(*)::integer as selected
      from pedidos.modifier_options o
      where o.modifier_group_id = g.id and o.id = any (v_selected)
    ) as picked
    where pmg.product_id = v_product.id
      and (
        picked.selected < greatest(g.min_selections::integer, case when g.required then 1 else 0 end)
        or picked.selected > g.max_selections
      );
    if v_violations > 0 then
      raise exception 'MP-ORDER-422-MODIFIERS' using errcode = 'P0001';
    end if;

    select
      coalesce(sum(o.price_adjustment_cents), 0)::bigint,
      coalesce(jsonb_agg(jsonb_build_object(
        'modifier_option_id', o.id,
        'modifier_name', g.name,
        'option_name', o.name,
        'price_adjustment_cents', o.price_adjustment_cents
      ) order by g.name, o.sort_order, o.name), '[]'::jsonb)
    into v_adjustment, v_modifier_rows
    from pedidos.modifier_options o
    join pedidos.modifier_groups g on g.id = o.modifier_group_id
    where o.id = any (v_selected);

    v_unit := v_product.price_cents + v_adjustment;
    if v_unit < 0 then
      raise exception 'MP-ORDER-422-MODIFIERS' using errcode = 'P0001';
    end if;

    v_subtotal := v_subtotal + v_unit * v_quantity;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'product_id', v_product.id,
      'product_name', v_product.name,
      'quantity', v_quantity,
      'unit_price_cents', v_unit,
      'notes', v_item_notes,
      'modifiers', v_modifier_rows
    ));
  end loop;

  if v_subtotal < v_min_order then
    raise exception 'MP-ORDER-422-MIN_ORDER' using errcode = 'P0001';
  end if;

  v_estimated := v_prep;
  if v_order_type = 'delivery' then
    select z.* into v_zone
    from pedidos.delivery_zones z
    where z.id = v_zone_id and z.restaurant_id = v_restaurant.id and z.is_active;
    if not found
      or jsonb_typeof(v_zone.boundary -> 'postal_code_prefixes') is distinct from 'array'
      or not exists (
        select 1
        from jsonb_array_elements_text(v_zone.boundary -> 'postal_code_prefixes') as p(prefix)
        where length(regexp_replace(p.prefix, '[^0-9]', '', 'g')) between 1 and 8
          and v_postal like regexp_replace(p.prefix, '[^0-9]', '', 'g') || '%'
      ) then
      raise exception 'MP-ORDER-422-DELIVERY_ZONE' using errcode = 'P0001';
    end if;
    v_fee := v_zone.fee_cents;
    v_estimated := least(v_prep + v_zone.max_minutes, 2880);
  end if;
  v_total := v_subtotal + v_fee;

  -- Per-restaurant order number (row lock on the counter).
  insert into pedidos_private.restaurant_order_counters as c (restaurant_id, last_number)
  values (v_restaurant.id, 1)
  on conflict (restaurant_id) do update
    set last_number = c.last_number + 1, updated_at = now()
  returning c.last_number into v_number;
  v_order_number := case when v_number < 10000 then lpad(v_number::text, 4, '0') else v_number::text end;

  -- Tracking token: 32 random bytes, base64url (43 chars), returned once.
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');

  insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4)
  values (v_customer_id, v_restaurant.tenant_id, v_restaurant.id, v_name, right(v_phone, 4));

  insert into pedidos.orders (
    id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash,
    order_number, status, order_type, payment_method, payment_status, version,
    subtotal_cents, delivery_fee_cents, discount_cents, total_cents,
    customer_display_name, delivery_zone_id, delivery_address, notes,
    is_test, estimated_minutes
  ) values (
    v_order_id, v_restaurant.tenant_id, v_restaurant.id, v_menu_version_id, v_customer_id,
    pedidos_private.mobipedidos_sha256(v_token),
    v_order_number, 'new', v_order_type::pedidos.order_type, v_payment_method::pedidos.payment_method,
    'pending', 1,
    v_subtotal, v_fee, 0, v_total,
    v_name, case when v_order_type = 'delivery' then v_zone.id end, v_address, v_notes,
    v_is_test, v_estimated
  );

  for v_line in select l.value from jsonb_array_elements(v_lines) as l(value) loop
    v_item_id := gen_random_uuid();
    insert into pedidos.order_items (
      id, tenant_id, restaurant_id, order_id, product_id, product_name,
      quantity, unit_price_cents, total_price_cents, notes
    ) values (
      v_item_id, v_restaurant.tenant_id, v_restaurant.id, v_order_id,
      (v_line ->> 'product_id')::uuid, v_line ->> 'product_name',
      (v_line ->> 'quantity')::integer, (v_line ->> 'unit_price_cents')::bigint,
      (v_line ->> 'quantity')::integer * (v_line ->> 'unit_price_cents')::bigint,
      v_line ->> 'notes'
    );
    insert into pedidos.order_item_modifiers (
      tenant_id, restaurant_id, order_item_id, modifier_option_id,
      modifier_name, option_name, price_adjustment_cents
    )
    select
      v_restaurant.tenant_id, v_restaurant.id, v_item_id,
      (m.value ->> 'modifier_option_id')::uuid,
      m.value ->> 'modifier_name', m.value ->> 'option_name',
      (m.value ->> 'price_adjustment_cents')::bigint
    from jsonb_array_elements(v_line -> 'modifiers') as m(value);
  end loop;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, metadata
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, v_order_id, null, 'new', null,
    jsonb_build_object('source', 'checkout', 'command', 'create', 'test', v_is_test)
  );

  insert into pedidos.kitchen_tickets (tenant_id, restaurant_id, order_id, stage)
  values (v_restaurant.tenant_id, v_restaurant.id, v_order_id, 'new');

  perform pedidos_private.mobipedidos_enqueue(
    v_restaurant.tenant_id, v_restaurant.id, 'mobipedidos.order.created.v1', v_order_id,
    jsonb_build_object(
      'tenant_id', v_restaurant.tenant_id,
      'restaurant_id', v_restaurant.id,
      'order_id', v_order_id,
      'order_number', v_order_number,
      'status', 'new',
      'version', 1,
      'order_type', v_order_type,
      'total_cents', v_total,
      'test', v_is_test,
      'event_version', 1
    )
  );

  v_receipt := jsonb_build_object(
    'order_id', v_order_id,
    'order_number', v_order_number,
    'tracking_token', v_token,
    'status', 'new',
    'version', 1,
    'order_type', v_order_type,
    'estimated_minutes', v_estimated,
    'amounts', jsonb_build_object(
      'subtotal_cents', v_subtotal,
      'delivery_fee_cents', v_fee,
      'discount_cents', 0,
      'total_cents', v_total
    ),
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 201, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_restaurant.id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Transition: pedidos.mobipedidos_transition_order (authenticated members).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_transition_order(
  p_order_id uuid,
  p_expected_version integer,
  p_command text,
  p_idempotency_key text,
  p_reason_code text default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order pedidos.orders%rowtype;
  v_role pedidos.membership_role;
  v_allowed pedidos.membership_role[];
  v_from pedidos.order_status;
  v_target pedidos.order_status;
  v_stage pedidos.ticket_stage;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_positive_id uuid;
  v_reversal_reason text;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_order_id is null or p_expected_version is null or p_command is null
    or p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or (p_reason_code is not null and length(p_reason_code) > 80) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if p_command not in ('confirm', 'start_preparing', 'mark_ready', 'dispatch', 'complete', 'cancel') then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not found then
    raise exception 'MP-ORDER-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select m.role into v_role
  from pedidos.memberships m
  where m.user_id = v_uid and m.restaurant_id = v_order.restaurant_id and m.status = 'active';
  if not found then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_allowed := case p_command
    when 'confirm' then array['merchant_owner', 'merchant_admin', 'manager', 'operator']
    when 'cancel' then array['merchant_owner', 'merchant_admin', 'manager', 'operator']
    when 'start_preparing' then array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'kitchen']
    when 'mark_ready' then array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'kitchen']
    else array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'courier']
  end::pedidos.membership_role[];
  if not (v_role = any (v_allowed)) then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'order_id', p_order_id,
    'expected_version', p_expected_version,
    'command', p_command,
    'reason_code', p_reason_code
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_order.tenant_id, v_order.restaurant_id, p_idempotency_key, /* not a secret */ 'transition_order.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_order.restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'transition_order.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  if v_order.version <> p_expected_version then
    raise exception 'MP-ORDER-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  v_from := v_order.status;
  v_target := case
    when p_command = 'confirm' and v_from = 'new' then 'confirmed'
    when p_command = 'start_preparing' and v_from = 'confirmed' then 'preparing'
    when p_command = 'mark_ready' and v_from = 'preparing' then 'ready'
    when p_command = 'dispatch' and v_from = 'ready' and v_order.order_type = 'delivery' then 'out_for_delivery'
    when p_command = 'complete' and v_from = 'ready' and v_order.order_type in ('pickup', 'dine_in') then 'completed'
    when p_command = 'complete' and v_from = 'out_for_delivery' and v_order.order_type = 'delivery' then 'completed'
    when p_command = 'cancel' and v_from in ('new', 'confirmed', 'preparing') then 'cancelled'
  end::pedidos.order_status;

  if p_command = 'cancel' and v_target is not null and v_order.payment_status = 'paid' then
    raise exception 'MP-ORDER-409-PAID' using errcode = 'P0001';
  end if;
  if v_target is null then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  update pedidos.orders
  set status = v_target, version = version + 1
  where id = v_order.id
  returning * into v_order;

  v_stage := case v_target
    when 'preparing' then 'preparing'
    when 'ready' then 'ready'
    when 'out_for_delivery' then 'completed'
    when 'completed' then 'completed'
    when 'cancelled' then 'cancelled'
  end::pedidos.ticket_stage;
  if v_stage is not null then
    update pedidos.kitchen_tickets
    set stage = v_stage, version = version + 1
    where order_id = v_order.id and stage is distinct from v_stage;
  end if;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, reason_code, metadata
  ) values (
    v_order.tenant_id, v_order.restaurant_id, v_order.id, v_from, v_target, v_uid, p_reason_code,
    jsonb_build_object('source', 'transition', 'command', p_command, 'version', v_order.version, 'test', v_order.is_test)
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_order.tenant_id, v_order.restaurant_id, v_uid, 'order.transition.' || p_command, 'order', v_order.id,
    jsonb_build_object('status', v_from, 'version', p_expected_version),
    jsonb_build_object('status', v_target, 'version', v_order.version, 'reason_code', p_reason_code, 'role', v_role),
    p_idempotency_key
  );

  perform pedidos_private.mobipedidos_enqueue(
    v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.' || v_target::text || '.v1', v_order.id,
    jsonb_build_object(
      'tenant_id', v_order.tenant_id,
      'restaurant_id', v_order.restaurant_id,
      'order_id', v_order.id,
      'order_number', v_order.order_number,
      'from_status', v_from,
      'status', v_target,
      'version', v_order.version,
      'order_type', v_order.order_type,
      'reason_code', p_reason_code,
      'test', v_order.is_test,
      'event_version', 1
    )
  );

  -- Billing meter: not_billable -> billable -> reversed. Test orders never bill.
  if v_target = 'confirmed' and not v_order.is_test
    and not exists (select 1 from pedidos_private.order_billable_events b where b.order_id = v_order.id) then
    v_positive_id := pedidos_private.mobipedidos_enqueue(
      v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.billable.v1', v_order.id,
      jsonb_build_object(
        'tenant_id', v_order.tenant_id,
        'restaurant_id', v_order.restaurant_id,
        'order_id', v_order.id,
        'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1',
        'quantity', 1,
        'channel', 'own_site',
        'order_total_cents', v_order.total_cents,
        'confirmation_reason', 'merchant_confirmed',
        'test', false,
        'event_version', 1
      )
    );
    insert into pedidos_private.order_billable_events (order_id, state, positive_event_id)
    values (v_order.id, 'billable', v_positive_id);
  elsif v_target = 'cancelled' then
    select b.positive_event_id into v_positive_id
    from pedidos_private.order_billable_events b
    where b.order_id = v_order.id and b.state = 'billable'
    for update;
    if found then
      v_reversal_reason := case
        when p_reason_code in ('cancelled_within_window', 'merchant_unavailable', 'fraud_confirmed', 'governed_credit')
          then p_reason_code
        else 'merchant_unavailable'
      end;
      perform pedidos_private.mobipedidos_enqueue(
        v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.billable_reversed.v1', v_order.id,
        jsonb_build_object(
          'tenant_id', v_order.tenant_id,
          'restaurant_id', v_order.restaurant_id,
          'order_id', v_order.id,
          'positive_event_id', v_positive_id,
          'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1',
          'quantity', -1,
          'reason', v_reversal_reason,
          'event_version', 1
        )
      );
      update pedidos_private.order_billable_events
      set state = 'reversed', updated_at = now()
      where order_id = v_order.id;
    end if;
  end if;

  v_receipt := jsonb_build_object(
    'order_id', v_order.id,
    'status', v_target,
    'version', v_order.version,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 200, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_order.restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Grants. Supabase grants EXECUTE on new public functions to anon,
-- authenticated and service_role by default, so revoke everything first.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_store_is_open(uuid, timestamptz) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_entitlement_active(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_current_menu_version(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_config_flag(jsonb, text, boolean) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_payment_methods(jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_sha256(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_is_uuid(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_enqueue(uuid, uuid, text, uuid, jsonb) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_create_order(text, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_create_order(text, text, jsonb) to service_role;

revoke all on function pedidos.mobipedidos_transition_order(uuid, integer, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_transition_order(uuid, integer, text, text, text) to authenticated;

commit;
