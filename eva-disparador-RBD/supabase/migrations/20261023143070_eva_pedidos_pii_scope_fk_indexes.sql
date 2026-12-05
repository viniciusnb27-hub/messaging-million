-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261019100000_mobipedidos_pii_scope_fk_indexes.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- Round 2 / R2-C: customer PII scope on orders + covering indexes for every FK.
--
-- 1. PII on pedidos.orders (customer_display_name, delivery_address) is no
--    longer readable through the table by `authenticated`. Table-level SELECT
--    is replaced by column-level SELECT on every non-PII column, so the ops
--    queue keeps reading orders through RLS for every member role, while the
--    PII columns can only be read through
--    pedidos.mobipedidos_order_customer_details(uuid[]), a security definer RPC
--    that returns rows only for merchant_owner, merchant_admin, manager,
--    operator and cashier of the order's restaurant (or the customer that owns
--    the order). kitchen, courier and viewer get no rows.
--    tracking_token_hash is also left out of the grant: no browser needs it.
--    Courier: pedidos.couriers has no link to an auth user/membership, so a
--    courier cannot be matched to "its" deliveries and is denied for now.
--    customers / customer_addresses policies already exclude kitchen, courier
--    and viewer (20261018100300); the SQL test re-asserts it.
--    Security definer order-core functions run as the table owner and are not
--    affected by the column grants.
--    NOTE for future migrations: a new column on pedidos.orders is invisible to
--    `authenticated` until it is added to the column grant explicitly.
-- 2. Covering index for every foreign key in public and internal that had
--    none (leading index columns must equal the FK column set; partial
--    indexes do not count). Composite tenant-scope FKs
--    (restaurant_id, tenant_id) are covered by (tenant_id, restaurant_id),
--    which also covers the single tenant_id FK.
--
-- Rollback (see the PR body for the full script):
--   drop function pedidos.mobipedidos_order_customer_details(uuid[]);
--   revoke select on pedidos.orders from authenticated;
--   grant select on pedidos.orders to authenticated;
--   drop index if exists <each *_fk_idx created below>;

begin;

-- ---------------------------------------------------------------------------
-- 1. Column-level SELECT on pedidos.orders.
-- ---------------------------------------------------------------------------
revoke select on table pedidos.orders from authenticated;
grant select (
  id,
  tenant_id,
  restaurant_id,
  menu_version_id,
  customer_id,
  order_number,
  status,
  order_type,
  payment_method,
  payment_status,
  version,
  subtotal_cents,
  delivery_fee_cents,
  discount_cents,
  total_cents,
  delivery_zone_id,
  notes,
  is_test,
  estimated_minutes,
  created_at,
  updated_at
) on table pedidos.orders to authenticated;

-- ---------------------------------------------------------------------------
-- 2. PII read RPC.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_order_customer_details(p_order_ids uuid[])
returns table (
  order_id uuid,
  customer_display_name text,
  delivery_address jsonb,
  customer_phone_last4 text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_uid uuid := pedidos_private.current_user_id();
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_order_ids is null or cardinality(p_order_ids) = 0 then
    return;
  end if;
  if cardinality(p_order_ids) > 200 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  return query
  select o.id,
         o.customer_display_name,
         o.delivery_address,
         c.phone_last4::text
  from pedidos.orders o
  left join pedidos.customers c on c.id = o.customer_id
  where o.id = any (p_order_ids)
    and (
      exists (
        select 1 from pedidos.memberships m
        where m.user_id = v_uid
          and m.restaurant_id = o.restaurant_id
          and m.tenant_id = o.tenant_id
          and m.status = 'active'
          and m.role in ('merchant_owner', 'merchant_admin', 'manager', 'operator', 'cashier')
      )
      or (c.user_id is not null and c.user_id = v_uid)
    );
end;
$$;

revoke all on function pedidos.mobipedidos_order_customer_details(uuid[]) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_order_customer_details(uuid[]) to authenticated;

-- ---------------------------------------------------------------------------
-- 3. Covering indexes for foreign keys.
-- ---------------------------------------------------------------------------

-- memberships: tenant_id, restaurant_id (only partial indexes before), scope FK
create index if not exists memberships_tenant_restaurant_fk_idx on pedidos.memberships (tenant_id, restaurant_id);
create index if not exists memberships_restaurant_fk_idx on pedidos.memberships (restaurant_id);

create index if not exists eva_installations_tenant_fk_idx on pedidos.eva_installations (tenant_id);
create index if not exists entitlement_cache_tenant_fk_idx on pedidos.entitlement_cache (tenant_id);
create index if not exists delivery_zones_restaurant_fk_idx on pedidos.delivery_zones (restaurant_id);
create index if not exists menus_restaurant_fk_idx on pedidos.menus (restaurant_id);

create index if not exists categories_restaurant_fk_idx on pedidos.categories (restaurant_id);
create index if not exists categories_menu_version_fk_idx on pedidos.categories (menu_version_id);
create index if not exists products_menu_version_fk_idx on pedidos.products (menu_version_id);
create index if not exists products_category_fk_idx on pedidos.products (category_id);
create index if not exists modifier_groups_restaurant_fk_idx on pedidos.modifier_groups (restaurant_id);
create index if not exists modifier_options_group_fk_idx on pedidos.modifier_options (modifier_group_id);
create index if not exists product_modifier_groups_group_fk_idx on pedidos.product_modifier_groups (modifier_group_id);

-- customers: tenant_id, restaurant_id, scope FK (restaurant_id, tenant_id)
create index if not exists customers_tenant_restaurant_fk_idx on pedidos.customers (tenant_id, restaurant_id);
create index if not exists customers_restaurant_fk_idx on pedidos.customers (restaurant_id);

create index if not exists customer_addresses_tenant_fk_idx on pedidos.customer_addresses (tenant_id);
create index if not exists customer_addresses_restaurant_fk_idx on pedidos.customer_addresses (restaurant_id);
create index if not exists customer_addresses_customer_fk_idx on pedidos.customer_addresses (customer_id);

-- orders: restaurant_id already led by orders_queue_idx
create index if not exists orders_tenant_restaurant_fk_idx on pedidos.orders (tenant_id, restaurant_id);
create index if not exists orders_menu_version_fk_idx on pedidos.orders (menu_version_id);
create index if not exists orders_customer_fk_idx on pedidos.orders (customer_id);
create index if not exists orders_delivery_zone_fk_idx on pedidos.orders (delivery_zone_id);

-- order_items: restaurant_id and order_id already covered
create index if not exists order_items_tenant_fk_idx on pedidos.order_items (tenant_id);
create index if not exists order_items_product_fk_idx on pedidos.order_items (product_id);
create index if not exists order_items_order_scope_fk_idx on pedidos.order_items (order_id, tenant_id, restaurant_id);

-- order_item_modifiers: order_item_id and the scope FK already covered
create index if not exists order_item_modifiers_tenant_fk_idx on pedidos.order_item_modifiers (tenant_id);
create index if not exists order_item_modifiers_restaurant_fk_idx on pedidos.order_item_modifiers (restaurant_id);
create index if not exists order_item_modifiers_option_fk_idx on pedidos.order_item_modifiers (modifier_option_id);

-- order_status_history: restaurant_id, order_id and the scope FK already covered
create index if not exists order_status_history_tenant_fk_idx on pedidos.order_status_history (tenant_id);

create index if not exists order_payments_tenant_fk_idx on pedidos.order_payments (tenant_id);
create index if not exists order_payments_restaurant_fk_idx on pedidos.order_payments (restaurant_id);
create index if not exists order_payments_order_fk_idx on pedidos.order_payments (order_id);

-- kitchen_tickets: restaurant_id and order_id already covered
create index if not exists kitchen_tickets_tenant_fk_idx on pedidos.kitchen_tickets (tenant_id);
create index if not exists kitchen_tickets_order_scope_fk_idx on pedidos.kitchen_tickets (order_id, tenant_id, restaurant_id);

create index if not exists cashier_sessions_tenant_fk_idx on pedidos.cashier_sessions (tenant_id);
create index if not exists cashier_sessions_restaurant_fk_idx on pedidos.cashier_sessions (restaurant_id);
create index if not exists cashier_movements_tenant_fk_idx on pedidos.cashier_movements (tenant_id);
create index if not exists cashier_movements_restaurant_fk_idx on pedidos.cashier_movements (restaurant_id);
create index if not exists cashier_movements_session_fk_idx on pedidos.cashier_movements (cashier_session_id);

create index if not exists couriers_tenant_fk_idx on pedidos.couriers (tenant_id);
create index if not exists couriers_restaurant_fk_idx on pedidos.couriers (restaurant_id);

-- deliveries: restaurant_id and order_id already covered
create index if not exists deliveries_tenant_fk_idx on pedidos.deliveries (tenant_id);
create index if not exists deliveries_courier_fk_idx on pedidos.deliveries (courier_id);

create index if not exists channel_connections_tenant_fk_idx on pedidos.channel_connections (tenant_id);

create index if not exists external_order_links_tenant_fk_idx on pedidos.external_order_links (tenant_id);
create index if not exists external_order_links_restaurant_fk_idx on pedidos.external_order_links (restaurant_id);
create index if not exists external_order_links_order_fk_idx on pedidos.external_order_links (order_id);

-- internal schema
create index if not exists command_idempotency_tenant_fk_idx on pedidos_private.command_idempotency (tenant_id);
create index if not exists outbox_events_tenant_fk_idx on pedidos_private.outbox_events (tenant_id);
create index if not exists outbox_events_restaurant_fk_idx on pedidos_private.outbox_events (restaurant_id, created_at);
create index if not exists publish_jobs_restaurant_fk_idx on pedidos_private.publish_jobs (restaurant_id);
create index if not exists publish_jobs_menu_version_fk_idx on pedidos_private.publish_jobs (menu_version_id);
create index if not exists order_billable_events_positive_fk_idx on pedidos_private.order_billable_events (positive_event_id);
create index if not exists eva_subject_mappings_tenant_fk_idx on pedidos_private.mobipedidos_eva_subject_mappings (tenant_id);

commit;
