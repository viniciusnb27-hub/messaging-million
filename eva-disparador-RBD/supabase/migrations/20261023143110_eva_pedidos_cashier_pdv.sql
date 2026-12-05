-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261019140000_mobipedidos_cashier_pdv.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- R2-G / round 2: operational cashier (caixa) and counter sales (PDV).
--
-- Operational cash only. The restaurant's GMV is NOT Yatta revenue: nothing
-- here bills, charges commission, talks to Asaas or to any payment gateway.
-- PDV payments are offline (cash with change, card machine, offline pix) and
-- are recorded as operational facts of the restaurant.
--
-- * cashier_sessions: one open session per restaurant + register_code
--   (partial unique index), opening float in cents, optimistic concurrency by
--   `version`, closing math (expected vs counted) computed server-side.
-- * cashier_movements: append-only supply / withdrawal / adjustment with a
--   mandatory reason. Corrections are new `adjustment` movements.
-- * order_payments: PDV payments with capture mode, tendered and change; the
--   business columns are immutable and rows are never deleted.
-- * Order Core: the pricing and persistence blocks of
--   pedidos.mobipedidos_create_order move to internal helpers that the PDV
--   command reuses. Public checkout behaviour is unchanged (same checks, same
--   order, same error codes, same receipt, same outbox payload).
--
-- Commands (authenticated, roles owner/admin/manager/cashier):
--   pedidos.mobipedidos_cashier_open_session
--   pedidos.mobipedidos_cashier_register_movement
--   pedidos.mobipedidos_cashier_close_session
--   pedidos.mobipedidos_cashier_session_summary (read)
--   pedidos.mobipedidos_pdv_create_order
--
-- Rollback (test data only; nothing to migrate back):
--   drop function pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb),
--     pedidos.mobipedidos_cashier_open_session(uuid, text, bigint, text),
--     pedidos.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text),
--     pedidos.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text),
--     pedidos.mobipedidos_cashier_session_summary(uuid),
--     pedidos_private.mobipedidos_cashier_summary(uuid);
--   re-apply pedidos.mobipedidos_create_order from 20261018100000 and drop
--     pedidos_private.mobipedidos_check_order_items(jsonb),
--     pedidos_private.mobipedidos_price_order_lines(uuid, uuid, jsonb),
--     pedidos_private.mobipedidos_persist_order(...);
--   drop the triggers *_append_only / *_guard / *_no_truncate created below
--     and their functions;
--   drop the columns/constraints/indexes added in section 1.

begin;

-- ---------------------------------------------------------------------------
-- 1. Schema additions.
-- ---------------------------------------------------------------------------
alter table pedidos.cashier_sessions
  add column if not exists register_code text not null default 'principal',
  add column if not exists version integer not null default 1,
  add column if not exists expected_amount_cents bigint,
  add column if not exists difference_cents bigint,
  add column if not exists closing_notes text,
  add column if not exists closing_summary jsonb;

alter table pedidos.cashier_sessions
  add constraint cashier_sessions_register_code_check
    check (register_code ~ '^[a-z0-9][a-z0-9_-]{0,39}$'),
  add constraint cashier_sessions_version_check check (version > 0),
  add constraint cashier_sessions_closing_notes_check
    check (closing_notes is null or length(closing_notes) <= 500),
  add constraint cashier_sessions_close_math_check check (
    (status = 'open'
      and closed_by is null and closing_amount_cents is null
      and expected_amount_cents is null and difference_cents is null)
    or (status = 'closed'
      and closed_by is not null and closing_amount_cents is not null
      and expected_amount_cents is not null
      and difference_cents = closing_amount_cents - expected_amount_cents)
  ),
  add constraint cashier_sessions_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id),
  add constraint cashier_sessions_id_scope_key unique (id, tenant_id, restaurant_id);

create unique index if not exists cashier_sessions_one_open_idx
  on pedidos.cashier_sessions (restaurant_id, register_code) where status = 'open';
-- Covers cashier_sessions_restaurant_tenant_scope_fkey (R2-C rule: every FK
-- has a non-partial index whose leading columns are the FK columns).
create index if not exists cashier_sessions_scope_fk_idx
  on pedidos.cashier_sessions (restaurant_id, tenant_id, opened_at desc);

alter table pedidos.cashier_movements
  add column if not exists reason text;

alter table pedidos.cashier_movements
  add constraint cashier_movements_reason_check
    check (reason is null or length(btrim(reason)) between 3 and 200),
  add constraint cashier_movements_amount_sign_check check (
    (movement_type in ('supply', 'withdrawal') and amount_cents > 0)
    or (movement_type = 'adjustment' and amount_cents <> 0)
    or movement_type in ('sale', 'refund', 'opening')
  ),
  add constraint cashier_movements_session_scope_fkey
    foreign key (cashier_session_id, tenant_id, restaurant_id)
    references pedidos.cashier_sessions (id, tenant_id, restaurant_id);

create index if not exists cashier_movements_session_scope_fk_idx
  on pedidos.cashier_movements (cashier_session_id, tenant_id, restaurant_id, created_at);

alter table pedidos.order_payments
  add column if not exists cashier_session_id uuid,
  add column if not exists source text not null default 'storefront',
  add column if not exists capture_mode text,
  add column if not exists tendered_cents bigint,
  add column if not exists change_cents bigint,
  add column if not exists created_by uuid;

alter table pedidos.order_payments
  add constraint order_payments_source_check check (source in ('storefront', 'pdv')),
  add constraint order_payments_capture_mode_check check (
    capture_mode is null
    or capture_mode in ('cash', 'card_machine_credit', 'card_machine_debit', 'pix_offline')
  ),
  add constraint order_payments_change_check check (
    (tendered_cents is null and change_cents is null)
    or (tendered_cents >= 0 and change_cents >= 0 and tendered_cents - change_cents = amount_cents)
  ),
  add constraint order_payments_pdv_check check (
    source <> 'pdv' or (capture_mode is not null and created_by is not null)
  ),
  add constraint order_payments_cash_session_check check (
    capture_mode is distinct from 'cash' or cashier_session_id is not null
  ),
  add constraint order_payments_order_scope_fkey
    foreign key (order_id, tenant_id, restaurant_id) references pedidos.orders (id, tenant_id, restaurant_id),
  add constraint order_payments_session_scope_fkey
    foreign key (cashier_session_id, tenant_id, restaurant_id)
    references pedidos.cashier_sessions (id, tenant_id, restaurant_id);

create index if not exists order_payments_order_scope_fk_idx
  on pedidos.order_payments (order_id, tenant_id, restaurant_id);
create index if not exists order_payments_session_scope_fk_idx
  on pedidos.order_payments (cashier_session_id, tenant_id, restaurant_id);

-- ---------------------------------------------------------------------------
-- 2. Append-only guards.
-- ---------------------------------------------------------------------------
drop trigger if exists cashier_movements_append_only on pedidos.cashier_movements;
create trigger cashier_movements_append_only
  before update or delete on pedidos.cashier_movements
  for each row execute function pedidos_private.mobipedidos_reject_mutation();
drop trigger if exists cashier_movements_no_truncate on pedidos.cashier_movements;
create trigger cashier_movements_no_truncate
  before truncate on pedidos.cashier_movements
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

-- A session is opened once, may bump its version while open and closes once.
-- A closed session is frozen.
create or replace function pedidos_private.mobipedidos_guard_cashier_session()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'DELETE' or old.status = 'closed' then
    raise exception 'MP-DATA-409-APPEND_ONLY'
      using errcode = 'P0001', detail = 'cashier sessions are never deleted and freeze once closed';
  end if;
  if row(new.id, new.tenant_id, new.restaurant_id, new.register_code, new.opened_by,
         new.opened_at, new.opening_amount_cents)
     is distinct from
     row(old.id, old.tenant_id, old.restaurant_id, old.register_code, old.opened_by,
         old.opened_at, old.opening_amount_cents)
     or new.version <> old.version + 1 then
    raise exception 'MP-DATA-409-APPEND_ONLY'
      using errcode = 'P0001', detail = 'cashier session opening data is immutable';
  end if;
  return new;
end;
$$;

drop trigger if exists cashier_sessions_guard on pedidos.cashier_sessions;
create trigger cashier_sessions_guard
  before update or delete on pedidos.cashier_sessions
  for each row execute function pedidos_private.mobipedidos_guard_cashier_session();
drop trigger if exists cashier_sessions_no_truncate on pedidos.cashier_sessions;
create trigger cashier_sessions_no_truncate
  before truncate on pedidos.cashier_sessions
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

-- Payments keep their money facts; only the operational status may move.
create or replace function pedidos_private.mobipedidos_guard_order_payment()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'DELETE'
    or row(new.id, new.tenant_id, new.restaurant_id, new.order_id, new.method, new.amount_cents,
           new.cashier_session_id, new.source, new.capture_mode, new.tendered_cents,
           new.change_cents, new.created_by, new.created_at)
       is distinct from
       row(old.id, old.tenant_id, old.restaurant_id, old.order_id, old.method, old.amount_cents,
           old.cashier_session_id, old.source, old.capture_mode, old.tendered_cents,
           old.change_cents, old.created_by, old.created_at) then
    raise exception 'MP-DATA-409-APPEND_ONLY'
      using errcode = 'P0001', detail = 'order payment facts are immutable';
  end if;
  return new;
end;
$$;

drop trigger if exists order_payments_guard on pedidos.order_payments;
create trigger order_payments_guard
  before update or delete on pedidos.order_payments
  for each row execute function pedidos_private.mobipedidos_guard_order_payment();
drop trigger if exists order_payments_no_truncate on pedidos.order_payments;
create trigger order_payments_no_truncate
  before truncate on pedidos.order_payments
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

-- ---------------------------------------------------------------------------
-- 3. Order Core helpers shared by the public checkout and the PDV.
-- ---------------------------------------------------------------------------

-- Shape of the `items` array (contract §2): 1..50 items, quantity 1..99,
-- optional notes (<= 500) and modifiers (<= 50 option ids).
create or replace function pedidos_private.mobipedidos_check_order_items(p_items jsonb)
returns void
language plpgsql immutable set search_path = ''
as $$
declare
  v_item jsonb;
  v_modifier jsonb;
begin
  if jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  for v_item in select i.value from jsonb_array_elements(p_items) as i(value) loop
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
end;
$$;

-- Prices every line from the database (never from the client) and validates
-- availability and min / max / required per modifier group.
-- Returns {"subtotal_cents": bigint, "lines": [...]}.
create or replace function pedidos_private.mobipedidos_price_order_lines(
  p_restaurant_id uuid,
  p_menu_version_id uuid,
  p_items jsonb
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_item jsonb;
  v_product pedidos.products%rowtype;
  v_selected uuid[];
  v_violations integer;
  v_adjustment bigint;
  v_modifier_rows jsonb;
  v_quantity integer;
  v_unit bigint;
  v_item_notes text;
  v_subtotal bigint := 0;
  v_lines jsonb := '[]'::jsonb;
begin
  for v_item in select i.value from jsonb_array_elements(p_items) as i(value) loop
    select p.* into v_product
    from pedidos.products p
    join pedidos.categories c on c.id = p.category_id
    where p.id = (v_item ->> 'product_id')::uuid
      and p.restaurant_id = p_restaurant_id
      and p.menu_version_id = p_menu_version_id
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
        and g.restaurant_id = p_restaurant_id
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

  return jsonb_build_object('subtotal_cents', v_subtotal, 'lines', v_lines);
end;
$$;

-- Writes the order and everything that belongs to the same transaction:
-- per-restaurant number, tracking token, optional customer, items, modifiers,
-- initial history, kitchen ticket and the created outbox event.
-- Returns {"order_id", "order_number", "tracking_token", "total_cents"}.
create or replace function pedidos_private.mobipedidos_persist_order(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_menu_version_id uuid,
  p_order_type pedidos.order_type,
  p_payment_method pedidos.payment_method,
  p_payment_status pedidos.payment_status,
  p_customer_name text,
  p_customer_phone_last4 text,
  p_lines jsonb,
  p_subtotal_cents bigint,
  p_delivery_fee_cents bigint,
  p_delivery_zone_id uuid,
  p_delivery_address jsonb,
  p_notes text,
  p_is_test boolean,
  p_estimated_minutes integer,
  p_source text,
  p_changed_by uuid
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_order_id uuid := gen_random_uuid();
  v_customer_id uuid;
  v_item_id uuid;
  v_line jsonb;
  v_number bigint;
  v_order_number text;
  v_token text;
  v_total bigint := p_subtotal_cents + p_delivery_fee_cents;
  v_event jsonb;
begin
  -- Per-restaurant order number (row lock on the counter).
  insert into pedidos_private.restaurant_order_counters as c (restaurant_id, last_number)
  values (p_restaurant_id, 1)
  on conflict (restaurant_id) do update
    set last_number = c.last_number + 1, updated_at = now()
  returning c.last_number into v_number;
  v_order_number := case when v_number < 10000 then lpad(v_number::text, 4, '0') else v_number::text end;

  -- Tracking token: 32 random bytes, base64url (43 chars), returned once.
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');

  if p_customer_phone_last4 is not null then
    v_customer_id := gen_random_uuid();
    insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4)
    values (v_customer_id, p_tenant_id, p_restaurant_id, p_customer_name, p_customer_phone_last4);
  end if;

  insert into pedidos.orders (
    id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash,
    order_number, status, order_type, payment_method, payment_status, version,
    subtotal_cents, delivery_fee_cents, discount_cents, total_cents,
    customer_display_name, delivery_zone_id, delivery_address, notes,
    is_test, estimated_minutes
  ) values (
    v_order_id, p_tenant_id, p_restaurant_id, p_menu_version_id, v_customer_id,
    pedidos_private.mobipedidos_sha256(v_token),
    v_order_number, 'new', p_order_type, p_payment_method,
    p_payment_status, 1,
    p_subtotal_cents, p_delivery_fee_cents, 0, v_total,
    p_customer_name, p_delivery_zone_id, p_delivery_address, p_notes,
    p_is_test, p_estimated_minutes
  );

  for v_line in select l.value from jsonb_array_elements(p_lines) as l(value) loop
    v_item_id := gen_random_uuid();
    insert into pedidos.order_items (
      id, tenant_id, restaurant_id, order_id, product_id, product_name,
      quantity, unit_price_cents, total_price_cents, notes
    ) values (
      v_item_id, p_tenant_id, p_restaurant_id, v_order_id,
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
      p_tenant_id, p_restaurant_id, v_item_id,
      (m.value ->> 'modifier_option_id')::uuid,
      m.value ->> 'modifier_name', m.value ->> 'option_name',
      (m.value ->> 'price_adjustment_cents')::bigint
    from jsonb_array_elements(v_line -> 'modifiers') as m(value);
  end loop;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, metadata
  ) values (
    p_tenant_id, p_restaurant_id, v_order_id, null, 'new', p_changed_by,
    jsonb_build_object('source', p_source, 'command', 'create', 'test', p_is_test)
  );

  insert into pedidos.kitchen_tickets (tenant_id, restaurant_id, order_id, stage)
  values (p_tenant_id, p_restaurant_id, v_order_id, 'new');

  v_event := jsonb_build_object(
    'tenant_id', p_tenant_id,
    'restaurant_id', p_restaurant_id,
    'order_id', v_order_id,
    'order_number', v_order_number,
    'status', 'new',
    'version', 1,
    'order_type', p_order_type,
    'total_cents', v_total,
    'test', p_is_test,
    'event_version', 1
  );
  -- The public checkout payload stays byte-for-byte the round-1 one.
  if p_source <> 'checkout' then
    v_event := v_event || jsonb_build_object('channel', p_source);
  end if;
  perform pedidos_private.mobipedidos_enqueue(
    p_tenant_id, p_restaurant_id, 'mobipedidos.order.created.v1', v_order_id, v_event
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'order_number', v_order_number,
    'tracking_token', v_token,
    'total_cents', v_total
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Public checkout on the shared helpers (behaviour unchanged).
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
  v_priced jsonb;
  v_subtotal bigint;
  v_fee bigint := 0;
  v_total bigint;
  v_zone_id uuid;
  v_zone pedidos.delivery_zones%rowtype;
  v_address jsonb;
  v_raw_address jsonb;
  v_postal text;
  v_field text;
  v_is_test boolean;
  v_estimated integer;
  v_written jsonb;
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

  perform pedidos_private.mobipedidos_check_order_items(p_payload -> 'items');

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
  v_priced := pedidos_private.mobipedidos_price_order_lines(v_restaurant.id, v_menu_version_id, p_payload -> 'items');
  v_subtotal := (v_priced ->> 'subtotal_cents')::bigint;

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

  v_written := pedidos_private.mobipedidos_persist_order(
    v_restaurant.tenant_id, v_restaurant.id, v_menu_version_id,
    v_order_type::pedidos.order_type, v_payment_method::pedidos.payment_method, 'pending',
    v_name, right(v_phone, 4),
    v_priced -> 'lines', v_subtotal, v_fee,
    case when v_order_type = 'delivery' then v_zone.id end, v_address, v_notes,
    v_is_test, v_estimated, 'checkout', null
  );

  v_receipt := jsonb_build_object(
    'order_id', v_written ->> 'order_id',
    'order_number', v_written ->> 'order_number',
    'tracking_token', v_written ->> 'tracking_token',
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
-- 5. Cashier.
-- ---------------------------------------------------------------------------

-- Server-side cash math for a session. Expected cash in the drawer:
--   opening + supplies - withdrawals + adjustments + cash received net of change
-- (order_payments.amount_cents of `cash` already is tendered - change).
create or replace function pedidos_private.mobipedidos_cashier_summary(p_session_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  with sess as (
    select s.* from pedidos.cashier_sessions s where s.id = p_session_id
  ),
  moves as (
    select
      coalesce(sum(m.amount_cents) filter (where m.movement_type = 'supply'), 0)::bigint as supplies,
      coalesce(sum(m.amount_cents) filter (where m.movement_type = 'withdrawal'), 0)::bigint as withdrawals,
      coalesce(sum(m.amount_cents) filter (where m.movement_type = 'adjustment'), 0)::bigint as adjustments,
      count(*)::integer as movements_count
    from pedidos.cashier_movements m
    where m.cashier_session_id = p_session_id
  ),
  pays as (
    select
      p.capture_mode,
      count(*)::integer as payments,
      coalesce(sum(p.amount_cents), 0)::bigint as amount,
      coalesce(sum(p.change_cents), 0)::bigint as change_given
    from pedidos.order_payments p
    where p.cashier_session_id = p_session_id and p.status = 'paid'
    group by p.capture_mode
  ),
  modes as (
    select k.capture_mode,
      coalesce(pays.payments, 0) as payments,
      coalesce(pays.amount, 0)::bigint as amount,
      coalesce(pays.change_given, 0)::bigint as change_given
    from unnest(array['cash', 'card_machine_credit', 'card_machine_debit', 'pix_offline']::text[]) as k(capture_mode)
    left join pays on pays.capture_mode = k.capture_mode
  )
  select jsonb_build_object(
    'session_id', s.id,
    'register_code', s.register_code,
    'status', s.status,
    'opening_amount_cents', s.opening_amount_cents,
    'supplies_cents', mv.supplies,
    'withdrawals_cents', mv.withdrawals,
    'adjustments_cents', mv.adjustments,
    'movements_count', mv.movements_count,
    'cash_sales_cents', (select md.amount from modes md where md.capture_mode = 'cash'),
    'change_given_cents', (select md.change_given from modes md where md.capture_mode = 'cash'),
    'sales_total_cents', (select coalesce(sum(md.amount), 0)::bigint from modes md),
    'payments_count', (select coalesce(sum(md.payments), 0)::integer from modes md),
    'sales_by_method', (
      select jsonb_object_agg(md.capture_mode, jsonb_build_object('count', md.payments, 'amount_cents', md.amount))
      from modes md
    ),
    'expected_cash_cents', s.opening_amount_cents + mv.supplies - mv.withdrawals + mv.adjustments
      + (select md.amount from modes md where md.capture_mode = 'cash')
  )
  from sess s cross join moves mv;
$$;

create or replace function pedidos.mobipedidos_cashier_open_session(
  p_restaurant_id uuid,
  p_register_code text,
  p_opening_amount_cents bigint,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_register text := coalesce(nullif(btrim(p_register_code), ''), 'principal');
  v_tenant_id uuid;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_session pedidos.cashier_sessions%rowtype;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_restaurant_id is null
    or p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or p_idempotency_key !~ '^[A-Za-z0-9._:-]+$'
    or v_register !~ '^[a-z0-9][a-z0-9_-]{0,39}$'
    or p_opening_amount_cents is null or p_opening_amount_cents not between 0 and 100000000 then
    raise exception 'MP-CASHIER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if not pedidos_private.has_restaurant_role(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'cashier']::pedidos.membership_role[]) then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  select r.tenant_id into v_tenant_id
  from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.id = p_restaurant_id and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'register_code', v_register,
    'opening_amount_cents', p_opening_amount_cents
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_tenant_id, p_restaurant_id, p_idempotency_key, /* not a secret */ 'cashier_open.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = p_restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'cashier_open.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-CASHIER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  begin
    insert into pedidos.cashier_sessions (
      tenant_id, restaurant_id, register_code, opened_by, status, opening_amount_cents
    ) values (
      v_tenant_id, p_restaurant_id, v_register, v_uid, 'open', p_opening_amount_cents
    )
    returning * into v_session;
  exception when unique_violation then
    raise exception 'MP-CASHIER-409-ALREADY_OPEN' using errcode = 'P0001';
  end;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_tenant_id, p_restaurant_id, v_uid, 'cashier.session.open', 'cashier_session', v_session.id,
    null,
    jsonb_build_object('register_code', v_register, 'opening_amount_cents', p_opening_amount_cents, 'version', 1),
    p_idempotency_key
  );

  v_receipt := jsonb_build_object(
    'session_id', v_session.id,
    'register_code', v_session.register_code,
    'status', v_session.status,
    'version', v_session.version,
    'opening_amount_cents', v_session.opening_amount_cents,
    'opened_at', v_session.opened_at,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 201, response_body = v_receipt, completed_at = now()
  where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

create or replace function pedidos.mobipedidos_cashier_register_movement(
  p_session_id uuid,
  p_expected_version integer,
  p_movement_type text,
  p_amount_cents bigint,
  p_reason text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_reason text := btrim(p_reason);
  v_session pedidos.cashier_sessions%rowtype;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_expected bigint;
  v_delta bigint;
  v_movement_id uuid;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_session_id is null or p_expected_version is null
    or p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or p_idempotency_key !~ '^[A-Za-z0-9._:-]+$'
    or p_movement_type is null or p_movement_type not in ('supply', 'withdrawal', 'adjustment')
    or p_amount_cents is null or abs(p_amount_cents) > 100000000
    or (p_movement_type in ('supply', 'withdrawal') and p_amount_cents <= 0)
    or (p_movement_type = 'adjustment' and p_amount_cents = 0)
    or v_reason is null or length(v_reason) not between 3 and 200 then
    raise exception 'MP-CASHIER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  select s.* into v_session from pedidos.cashier_sessions s where s.id = p_session_id for update;
  if not found then
    raise exception 'MP-CASHIER-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if not pedidos_private.has_restaurant_role(v_session.restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'cashier']::pedidos.membership_role[]) then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'session_id', p_session_id,
    'expected_version', p_expected_version,
    'movement_type', p_movement_type,
    'amount_cents', p_amount_cents,
    'reason', v_reason
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_session.tenant_id, v_session.restaurant_id, p_idempotency_key, /* not a secret */ 'cashier_movement.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_session.restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'cashier_movement.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-CASHIER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  if v_session.status <> 'open' then
    raise exception 'MP-CASHIER-409-CLOSED' using errcode = 'P0001';
  end if;
  if v_session.version <> p_expected_version then
    raise exception 'MP-CASHIER-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  -- The drawer can never go below zero.
  v_delta := case when p_movement_type = 'withdrawal' then -p_amount_cents else p_amount_cents end;
  v_expected := (pedidos_private.mobipedidos_cashier_summary(v_session.id) ->> 'expected_cash_cents')::bigint;
  if v_expected + v_delta < 0 then
    raise exception 'MP-CASHIER-422-INSUFFICIENT_CASH' using errcode = 'P0001';
  end if;

  insert into pedidos.cashier_movements (
    tenant_id, restaurant_id, cashier_session_id, amount_cents, movement_type, reason, created_by
  ) values (
    v_session.tenant_id, v_session.restaurant_id, v_session.id, p_amount_cents, p_movement_type, v_reason, v_uid
  )
  returning id into v_movement_id;

  update pedidos.cashier_sessions
  set version = version + 1
  where id = v_session.id
  returning * into v_session;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_session.tenant_id, v_session.restaurant_id, v_uid, 'cashier.movement.' || p_movement_type,
    'cashier_session', v_session.id,
    jsonb_build_object('version', p_expected_version, 'expected_cash_cents', v_expected),
    jsonb_build_object('movement_id', v_movement_id, 'amount_cents', p_amount_cents, 'reason', v_reason,
      'version', v_session.version, 'expected_cash_cents', v_expected + v_delta),
    p_idempotency_key
  );

  v_receipt := jsonb_build_object(
    'movement_id', v_movement_id,
    'session_id', v_session.id,
    'movement_type', p_movement_type,
    'amount_cents', p_amount_cents,
    'version', v_session.version,
    'expected_cash_cents', v_expected + v_delta,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 201, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_session.restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

create or replace function pedidos.mobipedidos_cashier_close_session(
  p_session_id uuid,
  p_expected_version integer,
  p_counted_amount_cents bigint,
  p_notes text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_notes text := nullif(btrim(p_notes), '');
  v_session pedidos.cashier_sessions%rowtype;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_summary jsonb;
  v_expected bigint;
  v_difference bigint;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_session_id is null or p_expected_version is null
    or p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or p_idempotency_key !~ '^[A-Za-z0-9._:-]+$'
    or p_counted_amount_cents is null or p_counted_amount_cents not between 0 and 100000000
    or length(v_notes) > 500 then
    raise exception 'MP-CASHIER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  select s.* into v_session from pedidos.cashier_sessions s where s.id = p_session_id for update;
  if not found then
    raise exception 'MP-CASHIER-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if not pedidos_private.has_restaurant_role(v_session.restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'cashier']::pedidos.membership_role[]) then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'session_id', p_session_id,
    'expected_version', p_expected_version,
    'counted_amount_cents', p_counted_amount_cents,
    'notes', v_notes
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_session.tenant_id, v_session.restaurant_id, p_idempotency_key, /* not a secret */ 'cashier_close.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_session.restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'cashier_close.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-CASHIER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  if v_session.status <> 'open' then
    raise exception 'MP-CASHIER-409-CLOSED' using errcode = 'P0001';
  end if;
  if v_session.version <> p_expected_version then
    raise exception 'MP-CASHIER-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  v_summary := pedidos_private.mobipedidos_cashier_summary(v_session.id);
  v_expected := (v_summary ->> 'expected_cash_cents')::bigint;
  v_difference := p_counted_amount_cents - v_expected;
  if v_difference <> 0 and v_notes is null then
    raise exception 'MP-CASHIER-422-NOTES_REQUIRED' using errcode = 'P0001';
  end if;

  update pedidos.cashier_sessions
  set status = 'closed',
      closed_by = v_uid,
      closed_at = now(),
      closing_amount_cents = p_counted_amount_cents,
      expected_amount_cents = v_expected,
      difference_cents = v_difference,
      closing_notes = v_notes,
      closing_summary = v_summary || jsonb_build_object('status', 'closed'),
      version = version + 1
  where id = v_session.id
  returning * into v_session;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_session.tenant_id, v_session.restaurant_id, v_uid, 'cashier.session.close', 'cashier_session', v_session.id,
    jsonb_build_object('status', 'open', 'version', p_expected_version),
    jsonb_build_object('status', 'closed', 'version', v_session.version,
      'expected_amount_cents', v_expected, 'counted_amount_cents', p_counted_amount_cents,
      'difference_cents', v_difference),
    p_idempotency_key
  );

  v_receipt := jsonb_build_object(
    'session_id', v_session.id,
    'status', v_session.status,
    'version', v_session.version,
    'expected_amount_cents', v_expected,
    'counted_amount_cents', p_counted_amount_cents,
    'difference_cents', v_difference,
    'closed_at', v_session.closed_at,
    'summary', v_session.closing_summary,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 200, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_session.restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

create or replace function pedidos.mobipedidos_cashier_session_summary(p_session_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_session pedidos.cashier_sessions%rowtype;
begin
  if pedidos_private.current_user_id() is null then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  select s.* into v_session from pedidos.cashier_sessions s where s.id = p_session_id;
  if not found then
    raise exception 'MP-CASHIER-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if not pedidos_private.has_restaurant_role(v_session.restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'cashier']::pedidos.membership_role[]) then
    raise exception 'MP-CASHIER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  return pedidos_private.mobipedidos_cashier_summary(v_session.id) || jsonb_build_object(
    'version', v_session.version,
    'opened_at', v_session.opened_at,
    'closed_at', v_session.closed_at,
    'counted_amount_cents', v_session.closing_amount_cents,
    'expected_amount_cents', v_session.expected_amount_cents,
    'difference_cents', v_session.difference_cents
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. PDV: counter / take-out / dine-in order through the Order Core path.
-- ---------------------------------------------------------------------------
-- Payload:
-- {"menu_version_id": "uuid", "order_type": "pickup | dine_in",
--  "register_code": "principal", "customer_name": null, "table_label": null,
--  "notes": null, "items": [ ...same as checkout... ],
--  "payment": {"method": "cash | card_machine_credit | card_machine_debit | pix_offline",
--              "tendered_cents": 5000}}
-- `tendered_cents` is only for cash (defaults to the total); change is
-- computed here. Cash requires an open cashier session for the register.
create or replace function pedidos.mobipedidos_pdv_create_order(
  p_restaurant_id uuid,
  p_idempotency_key text,
  p_payload jsonb
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_restaurant pedidos.restaurants%rowtype;
  v_settings pedidos.store_settings%rowtype;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_order_type text;
  v_capture text;
  v_method pedidos.payment_method;
  v_register text;
  v_customer_name text;
  v_table text;
  v_display_name text;
  v_notes text;
  v_menu_version_id uuid;
  v_tendered bigint;
  v_change bigint;
  v_session_id uuid;
  v_priced jsonb;
  v_subtotal bigint;
  v_is_test boolean;
  v_prep integer;
  v_written jsonb;
  v_order_id uuid;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-PDV-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_restaurant_id is null
    or p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or p_idempotency_key !~ '^[A-Za-z0-9._:-]+$'
    or p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if not pedidos_private.has_restaurant_role(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'cashier']::pedidos.membership_role[]) then
    raise exception 'MP-PDV-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  select r.* into v_restaurant
  from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.id = p_restaurant_id and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(p_payload::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, p_idempotency_key, /* not a secret */ 'pdv_create_order.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_restaurant.id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'pdv_create_order.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  -- Payload shape.
  v_order_type := p_payload ->> 'order_type';
  v_capture := p_payload #>> '{payment,method}';
  if jsonb_typeof(p_payload -> 'order_type') is distinct from 'string'
    or v_order_type not in ('pickup', 'dine_in')
    or jsonb_typeof(p_payload -> 'menu_version_id') is distinct from 'string'
    or not pedidos_private.mobipedidos_is_uuid(p_payload ->> 'menu_version_id')
    or jsonb_typeof(p_payload -> 'payment') is distinct from 'object'
    or jsonb_typeof(p_payload #> '{payment,method}') is distinct from 'string'
    or v_capture not in ('cash', 'card_machine_credit', 'card_machine_debit', 'pix_offline')
    or (p_payload ? 'register_code' and jsonb_typeof(p_payload -> 'register_code') not in ('null', 'string'))
    or (p_payload ? 'customer_name' and jsonb_typeof(p_payload -> 'customer_name') not in ('null', 'string'))
    or (p_payload ? 'table_label' and jsonb_typeof(p_payload -> 'table_label') not in ('null', 'string'))
    or (p_payload ? 'notes' and jsonb_typeof(p_payload -> 'notes') not in ('null', 'string'))
    or (p_payload #> '{payment}' ? 'tendered_cents'
        and jsonb_typeof(p_payload #> '{payment,tendered_cents}') not in ('null', 'number')) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_menu_version_id := (p_payload ->> 'menu_version_id')::uuid;

  v_register := coalesce(nullif(btrim(p_payload ->> 'register_code'), ''), 'principal');
  v_customer_name := nullif(btrim(p_payload ->> 'customer_name'), '');
  v_table := nullif(btrim(p_payload ->> 'table_label'), '');
  v_notes := nullif(btrim(p_payload ->> 'notes'), '');
  if v_register !~ '^[a-z0-9][a-z0-9_-]{0,39}$'
    or length(v_customer_name) > 160
    or length(v_table) > 40
    or length(v_notes) > 500 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  if jsonb_typeof(p_payload #> '{payment,tendered_cents}') = 'number' then
    if v_capture <> 'cash' or not coalesce(p_payload #>> '{payment,tendered_cents}' ~ '^[0-9]{1,10}$', false) then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
    v_tendered := (p_payload #>> '{payment,tendered_cents}')::bigint;
  end if;

  perform pedidos_private.mobipedidos_check_order_items(p_payload -> 'items');

  -- Restaurant state. The PDV sells at the counter, so online hours,
  -- accepting_orders, minimum order and online payment methods do not apply.
  if not pedidos_private.mobipedidos_entitlement_active(v_restaurant.id) then
    raise exception 'MP-ORDER-402-ENTITLEMENT' using errcode = 'P0001';
  end if;
  if v_menu_version_id is distinct from pedidos_private.mobipedidos_current_menu_version(v_restaurant.id) then
    raise exception 'MP-ORDER-409-MENU_VERSION' using errcode = 'P0001';
  end if;

  select s.* into v_settings from pedidos.store_settings s where s.restaurant_id = v_restaurant.id;
  v_is_test := pedidos_private.mobipedidos_config_flag(coalesce(v_settings.config, '{}'::jsonb), 'test_mode', false);
  v_prep := coalesce(v_settings.avg_preparation_minutes, 30);

  -- Prices from the published menu (client prices are ignored).
  v_priced := pedidos_private.mobipedidos_price_order_lines(v_restaurant.id, v_menu_version_id, p_payload -> 'items');
  v_subtotal := (v_priced ->> 'subtotal_cents')::bigint;

  -- Payment (offline only) and change.
  v_method := case v_capture
    when 'cash' then 'cash'
    when 'card_machine_credit' then 'credit_card'
    when 'card_machine_debit' then 'debit_card'
    else 'pix'
  end::pedidos.payment_method;
  if v_capture = 'cash' then
    v_tendered := coalesce(v_tendered, v_subtotal);
    if v_tendered < v_subtotal then
      raise exception 'MP-PDV-422-TENDERED' using errcode = 'P0001';
    end if;
    v_change := v_tendered - v_subtotal;
  end if;

  -- Open session of the register. FOR SHARE blocks a concurrent close until
  -- this sale commits; a session closed meanwhile is not returned.
  select s.id into v_session_id
  from pedidos.cashier_sessions s
  where s.restaurant_id = v_restaurant.id and s.register_code = v_register and s.status = 'open'
  for share;
  if v_session_id is null and v_capture = 'cash' then
    raise exception 'MP-CASHIER-409-NOT_OPEN' using errcode = 'P0001';
  end if;

  v_display_name := coalesce(
    v_customer_name,
    case when v_order_type = 'dine_in' and v_table is not null then 'Mesa ' || v_table end,
    case when v_order_type = 'dine_in' then 'Salão' else 'Balcão' end
  );

  v_written := pedidos_private.mobipedidos_persist_order(
    v_restaurant.tenant_id, v_restaurant.id, v_menu_version_id,
    v_order_type::pedidos.order_type, v_method, 'paid',
    v_display_name, null,
    v_priced -> 'lines', v_subtotal, 0,
    null, null, v_notes,
    v_is_test, v_prep, 'pdv', v_uid
  );
  v_order_id := (v_written ->> 'order_id')::uuid;

  insert into pedidos.order_payments (
    tenant_id, restaurant_id, order_id, method, status, amount_cents,
    cashier_session_id, source, capture_mode, tendered_cents, change_cents, created_by
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, v_order_id, v_method, 'paid', v_subtotal,
    v_session_id, 'pdv', v_capture, v_tendered, v_change, v_uid
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, v_uid, 'pdv.order.create', 'order', v_order_id,
    null,
    jsonb_build_object('order_number', v_written ->> 'order_number', 'order_type', v_order_type,
      'total_cents', v_subtotal, 'capture_mode', v_capture, 'cashier_session_id', v_session_id),
    p_idempotency_key
  );

  v_receipt := jsonb_build_object(
    'order_id', v_order_id,
    'order_number', v_written ->> 'order_number',
    'tracking_token', v_written ->> 'tracking_token',
    'status', 'new',
    'version', 1,
    'order_type', v_order_type,
    'estimated_minutes', v_prep,
    'customer_display_name', v_display_name,
    'amounts', jsonb_build_object(
      'subtotal_cents', v_subtotal,
      'delivery_fee_cents', 0,
      'discount_cents', 0,
      'total_cents', v_subtotal
    ),
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'product_name', l.value ->> 'product_name',
        'quantity', (l.value ->> 'quantity')::integer,
        'unit_price_cents', (l.value ->> 'unit_price_cents')::bigint,
        'total_price_cents', (l.value ->> 'quantity')::integer * (l.value ->> 'unit_price_cents')::bigint,
        'modifiers', (
          select coalesce(jsonb_agg(m.value ->> 'option_name'), '[]'::jsonb)
          from jsonb_array_elements(l.value -> 'modifiers') as m(value)
        )
      ) order by l.ord), '[]'::jsonb)
      from jsonb_array_elements(v_priced -> 'lines') with ordinality as l(value, ord)
    ),
    'payment', jsonb_build_object(
      'method', v_capture,
      'status', 'paid',
      'amount_cents', v_subtotal,
      'tendered_cents', v_tendered,
      'change_cents', v_change
    ),
    'cashier_session_id', v_session_id,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 201, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_restaurant.id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Grants.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_guard_cashier_session() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_guard_order_payment() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_check_order_items(jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_price_order_lines(uuid, uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_persist_order(
  uuid, uuid, uuid, pedidos.order_type, pedidos.payment_method, pedidos.payment_status, text, text,
  jsonb, bigint, bigint, uuid, jsonb, text, boolean, integer, text, uuid
) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_cashier_summary(uuid) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_create_order(text, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_create_order(text, text, jsonb) to service_role;

revoke all on function pedidos.mobipedidos_cashier_open_session(uuid, text, bigint, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_cashier_session_summary(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_cashier_open_session(uuid, text, bigint, text) to authenticated;
grant execute on function pedidos.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text) to authenticated;
grant execute on function pedidos.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text) to authenticated;
grant execute on function pedidos.mobipedidos_cashier_session_summary(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb) to authenticated;

commit;
