-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261018100300_mobipedidos_tenant_scope_hardening.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- WS-3 / round 1: tenant-scope hardening on the hot order tables.
--
-- 1. A row can never claim a tenant_id different from its restaurant's
--    tenant: composite FKs (restaurant_id, tenant_id) -> restaurants(id,
--    tenant_id), and order children reference (order_id, tenant_id,
--    restaurant_id) -> orders(id, tenant_id, restaurant_id).
-- 2. pedidos.set_updated_at() is a trigger function; nobody needs EXECUTE.
-- 3. Kitchen, courier and viewer no longer read customer rows/addresses.
--
-- Residual (documented in the PR): orders.customer_display_name and
-- orders.delivery_address stay readable by every member role through
-- orders_member_select. Column-level grants would break the `select *` queue
-- reads that WS-5 relies on; moving delivery details to a role-gated table is
-- planned for round 2.
--
-- Rollback: drop the constraints named *_scope_fkey / *_scope_key below,
-- re-grant EXECUTE on set_updated_at if needed and restore the baseline
-- policies customers_member_select / addresses_member_select.

begin;

alter table pedidos.restaurants
  add constraint restaurants_id_tenant_scope_key unique (id, tenant_id);

alter table pedidos.memberships
  add constraint memberships_restaurant_tenant_scope_fkey
  foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id);

alter table pedidos.customers
  add constraint customers_restaurant_tenant_scope_fkey
  foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id);

alter table pedidos.orders
  add constraint orders_restaurant_tenant_scope_fkey
  foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id);
alter table pedidos.orders
  add constraint orders_id_scope_key unique (id, tenant_id, restaurant_id);

alter table pedidos.order_items
  add constraint order_items_order_scope_fkey
  foreign key (order_id, tenant_id, restaurant_id) references pedidos.orders (id, tenant_id, restaurant_id);
alter table pedidos.order_items
  add constraint order_items_id_scope_key unique (id, tenant_id, restaurant_id);

alter table pedidos.order_item_modifiers
  add constraint order_item_modifiers_item_scope_fkey
  foreign key (order_item_id, tenant_id, restaurant_id) references pedidos.order_items (id, tenant_id, restaurant_id);

alter table pedidos.order_status_history
  add constraint order_status_history_order_scope_fkey
  foreign key (order_id, tenant_id, restaurant_id) references pedidos.orders (id, tenant_id, restaurant_id);

alter table pedidos.kitchen_tickets
  add constraint kitchen_tickets_order_scope_fkey
  foreign key (order_id, tenant_id, restaurant_id) references pedidos.orders (id, tenant_id, restaurant_id);

create index if not exists order_item_modifiers_scope_idx
  on pedidos.order_item_modifiers (order_item_id, tenant_id, restaurant_id);
create index if not exists order_status_history_scope_idx
  on pedidos.order_status_history (order_id, tenant_id, restaurant_id);

revoke all on function pedidos.set_updated_at() from public, anon, authenticated;

drop policy if exists customers_member_select on pedidos.customers;
create policy customers_member_select on pedidos.customers for select to authenticated
  using (
    pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','cashier']::pedidos.membership_role[])
    or user_id = (select pedidos_private.current_user_id())
  );

drop policy if exists addresses_member_select on pedidos.customer_addresses;
create policy addresses_member_select on pedidos.customer_addresses for select to authenticated
  using (
    pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','cashier']::pedidos.membership_role[])
    or exists (select 1 from pedidos.customers c where c.id = customer_id and c.user_id = (select pedidos_private.current_user_id()))
  );

commit;
