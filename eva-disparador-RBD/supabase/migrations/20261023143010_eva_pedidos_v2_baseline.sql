-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20260829000200_mobipedidos_v2_baseline.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- MobiPedidos v2 clean baseline (A02).
-- This migration is intentionally a clean baseline: it must be applied to an
-- empty v2 database after the legacy migration history is archived by the
-- cutover gate. It does not migrate or copy legacy data.
-- Generated manually because the Supabase CLI is not installed in this
-- workspace; when available, replace the timestamp using `supabase migration new`.

begin;

create extension if not exists pgcrypto;

create schema if not exists pedidos_private;
revoke all on schema pedidos_private from public, anon, authenticated;

create type pedidos.membership_role as enum (
  'merchant_owner', 'merchant_admin', 'manager', 'operator',
  'kitchen', 'cashier', 'courier', 'viewer'
);
create type pedidos.membership_status as enum ('active', 'suspended', 'revoked');
create type pedidos.menu_version_status as enum ('draft', 'published', 'archived');
create type pedidos.order_status as enum (
  'new', 'confirmed', 'preparing', 'ready', 'out_for_delivery',
  'completed', 'cancelled'
);
create type pedidos.order_type as enum ('delivery', 'pickup', 'dine_in');
create type pedidos.payment_method as enum ('cash', 'pix', 'credit_card', 'debit_card', 'online');
create type pedidos.payment_status as enum ('pending', 'authorized', 'paid', 'failed', 'refunded');
create type pedidos.outbox_status as enum ('pending', 'processing', 'delivered', 'retry', 'dead_letter');
create type pedidos.inbox_status as enum ('received', 'processed', 'duplicate', 'dead_letter');
create type pedidos.ticket_stage as enum ('new', 'preparing', 'ready', 'completed', 'cancelled');
create type pedidos.delivery_status as enum ('assigned', 'in_transit', 'delivered', 'failed', 'cancelled');
create type pedidos.cashier_status as enum ('open', 'closed');

create table pedidos.tenants (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 160),
  slug text not null unique check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  owner_user_id uuid,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.restaurants (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  name text not null check (length(trim(name)) between 1 and 160),
  slug text not null unique check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  timezone text not null default 'America/Sao_Paulo',
  status text not null default 'active' check (status in ('active', 'paused', 'archived')),
  is_active boolean not null default true,
  version integer not null default 1 check (version > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.memberships (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  user_id uuid not null,
  role pedidos.membership_role not null,
  capabilities jsonb not null default '{}'::jsonb,
  status pedidos.membership_status not null default 'active',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, restaurant_id),
  check (jsonb_typeof(capabilities) = 'object')
);

create table pedidos.eva_installations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null unique references pedidos.restaurants(id),
  eva_customer_id text not null,
  eva_unit_id text not null,
  status text not null default 'active' check (status in ('active', 'suspended', 'revoked')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (eva_customer_id, eva_unit_id)
);

create table pedidos.entitlement_cache (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null unique references pedidos.restaurants(id),
  subscription_id text not null,
  product_code text not null default 'MOBIPEDIDOS',
  status text not null default 'active' check (status in ('active', 'suspended', 'cancelled', 'expired')),
  capabilities jsonb not null default '{}'::jsonb,
  limits jsonb not null default '{}'::jsonb,
  source_version bigint not null default 1 check (source_version > 0),
  valid_until timestamptz,
  updated_at timestamptz not null default now(),
  check (jsonb_typeof(capabilities) = 'object'),
  check (jsonb_typeof(limits) = 'object')
);

create table pedidos.store_settings (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null unique references pedidos.restaurants(id),
  accepting_orders boolean not null default true,
  min_order_cents bigint not null default 0 check (min_order_cents >= 0),
  avg_preparation_minutes integer not null default 30 check (avg_preparation_minutes between 1 and 1440),
  delivery_fee_cents bigint not null default 0 check (delivery_fee_cents >= 0),
  currency char(3) not null default 'BRL' check (currency = 'BRL'),
  config jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.business_hours (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  day_of_week smallint not null check (day_of_week between 0 and 6),
  opens_at time,
  closes_at time,
  is_closed boolean not null default false,
  unique (restaurant_id, day_of_week),
  check ((is_closed and opens_at is null and closes_at is null) or (not is_closed and opens_at is not null and closes_at is not null)),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.delivery_zones (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  name text not null,
  fee_cents bigint not null default 0 check (fee_cents >= 0),
  min_minutes integer not null default 30 check (min_minutes > 0),
  max_minutes integer not null default 60 check (max_minutes >= min_minutes),
  is_active boolean not null default true,
  boundary jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.menus (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  name text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.menu_versions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  menu_id uuid not null references pedidos.menus(id),
  version integer not null check (version > 0),
  status pedidos.menu_version_status not null default 'draft',
  snapshot jsonb,
  snapshot_etag text,
  published_at timestamptz,
  created_at timestamptz not null default now(),
  unique (menu_id, version),
  check ((status = 'published') = (published_at is not null))
);

create table pedidos.categories (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  menu_version_id uuid not null references pedidos.menu_versions(id),
  name text not null,
  description text,
  sort_order integer not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table pedidos.products (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  menu_version_id uuid not null references pedidos.menu_versions(id),
  category_id uuid not null references pedidos.categories(id),
  name text not null,
  description text,
  price_cents bigint not null check (price_cents >= 0),
  active boolean not null default true,
  available boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  check (length(trim(name)) between 1 and 180)
);

create table pedidos.modifier_groups (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  name text not null,
  min_selections smallint not null default 0 check (min_selections >= 0),
  max_selections smallint not null default 1 check (max_selections >= min_selections),
  required boolean not null default false,
  created_at timestamptz not null default now()
);

create table pedidos.modifier_options (
  id uuid primary key default gen_random_uuid(),
  modifier_group_id uuid not null references pedidos.modifier_groups(id),
  name text not null,
  price_adjustment_cents bigint not null default 0,
  active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create table pedidos.product_modifier_groups (
  product_id uuid not null references pedidos.products(id),
  modifier_group_id uuid not null references pedidos.modifier_groups(id),
  sort_order integer not null default 0,
  primary key (product_id, modifier_group_id)
);

create table pedidos.customers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  user_id uuid,
  display_name text not null check (length(trim(display_name)) between 1 and 160),
  phone_last4 char(4),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.customer_addresses (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  customer_id uuid not null references pedidos.customers(id),
  label text,
  postal_code text,
  street text,
  number text,
  complement text,
  neighborhood text,
  city text,
  state text,
  created_at timestamptz not null default now(),
  check (postal_code is null or postal_code ~ '^[0-9]{5}-?[0-9]{3}$')
);

create table pedidos.orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  menu_version_id uuid not null references pedidos.menu_versions(id),
  customer_id uuid references pedidos.customers(id),
  tracking_token_hash text not null unique,
  order_number text not null,
  status pedidos.order_status not null default 'new',
  order_type pedidos.order_type not null,
  payment_method pedidos.payment_method not null,
  payment_status pedidos.payment_status not null default 'pending',
  version integer not null default 1 check (version > 0),
  subtotal_cents bigint not null check (subtotal_cents >= 0),
  delivery_fee_cents bigint not null default 0 check (delivery_fee_cents >= 0),
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  total_cents bigint not null check (total_cents >= 0),
  customer_display_name text not null,
  delivery_zone_id uuid references pedidos.delivery_zones(id),
  delivery_address jsonb,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, order_number),
  check (total_cents = subtotal_cents + delivery_fee_cents - discount_cents),
  check (order_type <> 'delivery' or delivery_address is not null)
);

create table pedidos.order_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null references pedidos.orders(id),
  product_id uuid references pedidos.products(id),
  product_name text not null,
  quantity integer not null check (quantity between 1 and 999),
  unit_price_cents bigint not null check (unit_price_cents >= 0),
  total_price_cents bigint not null check (total_price_cents = quantity * unit_price_cents),
  notes text,
  created_at timestamptz not null default now()
);

create table pedidos.order_item_modifiers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_item_id uuid not null references pedidos.order_items(id),
  modifier_option_id uuid references pedidos.modifier_options(id),
  modifier_name text not null,
  option_name text not null,
  price_adjustment_cents bigint not null default 0
);

create table pedidos.order_status_history (
  event_cursor bigint generated always as identity primary key,
  id uuid not null unique default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null references pedidos.orders(id),
  from_status pedidos.order_status,
  to_status pedidos.order_status not null,
  changed_by uuid,
  reason_code text,
  occurred_at timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb
);

create table pedidos.order_payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null references pedidos.orders(id),
  method pedidos.payment_method not null,
  status pedidos.payment_status not null default 'pending',
  amount_cents bigint not null check (amount_cents >= 0),
  provider_reference text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.kitchen_tickets (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null unique references pedidos.orders(id),
  stage pedidos.ticket_stage not null default 'new',
  version integer not null default 1 check (version > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.cashier_sessions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  opened_by uuid not null,
  closed_by uuid,
  status pedidos.cashier_status not null default 'open',
  opening_amount_cents bigint not null default 0 check (opening_amount_cents >= 0),
  closing_amount_cents bigint check (closing_amount_cents is null or closing_amount_cents >= 0),
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  check ((status = 'open' and closed_at is null) or (status = 'closed' and closed_at is not null))
);

create table pedidos.cashier_movements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  cashier_session_id uuid not null references pedidos.cashier_sessions(id),
  amount_cents bigint not null,
  movement_type text not null check (movement_type in ('sale', 'refund', 'opening', 'withdrawal', 'supply', 'adjustment')),
  created_by uuid not null,
  created_at timestamptz not null default now()
);

create table pedidos.couriers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  display_name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table pedidos.deliveries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null unique references pedidos.orders(id),
  courier_id uuid references pedidos.couriers(id),
  status pedidos.delivery_status not null default 'assigned',
  assigned_at timestamptz,
  delivered_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos.channel_connections (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  channel_code text not null,
  status text not null default 'disabled' check (status in ('disabled', 'sandbox', 'active', 'error')),
  configuration jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, channel_code)
);

create table pedidos.external_order_links (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null references pedidos.orders(id),
  channel_code text not null,
  external_order_id text not null,
  created_at timestamptz not null default now(),
  unique (channel_code, external_order_id)
);

create table pedidos_private.command_idempotency (
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  idempotency_key text not null check (length(idempotency_key) between 16 and 200),
  command_name text not null,
  request_hash text not null,
  status text not null default 'processing' check (status in ('processing', 'succeeded', 'failed')),
  response_code integer,
  response_body jsonb,
  created_at timestamptz not null default now(),
  completed_at timestamptz,
  primary key (restaurant_id, idempotency_key)
);

create table pedidos_private.outbox_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  source text not null default 'mobipedidos',
  event_type text not null,
  aggregate_type text not null,
  aggregate_id uuid not null,
  event_version integer not null default 1 check (event_version > 0),
  payload jsonb not null,
  payload_hash text not null,
  status pedidos.outbox_status not null default 'pending',
  attempts integer not null default 0 check (attempts >= 0),
  available_at timestamptz not null default now(),
  last_error text,
  created_at timestamptz not null default now(),
  delivered_at timestamptz,
  unique (source, id)
);

create table pedidos_private.integration_inbox (
  source text not null,
  event_id uuid not null,
  event_type text not null,
  payload_hash text not null,
  payload jsonb not null,
  status pedidos.inbox_status not null default 'received',
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  last_error text,
  primary key (source, event_id)
);

create table pedidos_private.order_meter_state (
  restaurant_id uuid primary key references pedidos.restaurants(id),
  period_start date not null,
  orders_count integer not null default 0 check (orders_count >= 0),
  billable_orders_count integer not null default 0 check (billable_orders_count >= 0),
  updated_at timestamptz not null default now()
);

create table pedidos_private.audit_log (
  id bigint generated always as identity primary key,
  tenant_id uuid,
  restaurant_id uuid,
  actor_user_id uuid,
  action text not null,
  entity_type text not null,
  entity_id uuid,
  before_data jsonb,
  after_data jsonb,
  request_id text,
  created_at timestamptz not null default now()
);

create table pedidos_private.reconciliation_runs (
  id uuid primary key default gen_random_uuid(),
  run_type text not null,
  status text not null default 'started' check (status in ('started', 'succeeded', 'failed')),
  scope jsonb not null default '{}'::jsonb,
  result jsonb,
  started_at timestamptz not null default now(),
  completed_at timestamptz
);

create table pedidos_private.publish_jobs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references pedidos.restaurants(id),
  menu_version_id uuid not null references pedidos.menu_versions(id),
  status text not null default 'pending' check (status in ('pending', 'running', 'published', 'failed')),
  attempts integer not null default 0 check (attempts >= 0),
  error_message text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos_private.runtime_flags (
  key text primary key,
  enabled boolean not null default false,
  value jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create index restaurants_tenant_idx on pedidos.restaurants (tenant_id);
create index memberships_scope_idx on pedidos.memberships (user_id, tenant_id, restaurant_id) where status = 'active';
create index memberships_restaurant_role_idx on pedidos.memberships (restaurant_id, role) where status = 'active';
create index menu_versions_public_idx on pedidos.menu_versions (restaurant_id, status, version desc);
create index products_catalog_idx on pedidos.products (restaurant_id, menu_version_id, category_id, active, available);
create index orders_queue_idx on pedidos.orders (restaurant_id, status, created_at desc);
create index orders_created_idx on pedidos.orders (restaurant_id, created_at desc);
create index orders_customer_idx on pedidos.orders (restaurant_id, customer_id, created_at desc);
create index order_items_order_idx on pedidos.order_items (order_id);
create index order_item_modifiers_item_idx on pedidos.order_item_modifiers (order_item_id);
create index order_history_restaurant_cursor_idx on pedidos.order_status_history (restaurant_id, event_cursor);
create index order_history_order_time_idx on pedidos.order_status_history (order_id, occurred_at desc);
create index kitchen_queue_idx on pedidos.kitchen_tickets (restaurant_id, stage, created_at);
create index outbox_claim_idx on pedidos_private.outbox_events (status, available_at, created_at);
create index inbox_status_idx on pedidos_private.integration_inbox (status, received_at);
create index deliveries_courier_idx on pedidos.deliveries (restaurant_id, courier_id, status);

create or replace function pedidos.set_updated_at()
returns trigger language plpgsql set search_path = pedidos, pg_temp as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'tenants', 'restaurants', 'memberships', 'eva_installations',
    'entitlement_cache', 'store_settings', 'business_hours', 'delivery_zones',
    'menus', 'customers', 'orders', 'order_payments', 'kitchen_tickets',
    'deliveries', 'channel_connections', 'publish_jobs'
  ] loop
    execute format('create trigger %I_updated_at before update on %I.%I for each row execute function pedidos.set_updated_at()', table_name, case when table_name = 'publish_jobs' then 'pedidos_private' else 'pedidos' end, table_name);
  end loop;
end;
$$;

create or replace function pedidos_private.has_restaurant_role(
  p_restaurant_id uuid,
  p_roles pedidos.membership_role[]
) returns boolean
language sql stable security definer
set search_path = pedidos, pedidos_private, pg_temp
as $$
  select exists (
    select 1 from pedidos.memberships m
    where m.restaurant_id = p_restaurant_id
      and m.user_id = (select pedidos_private.current_user_id())
      and m.status = 'active'
      and m.role = any (p_roles)
  );
$$;

create or replace function pedidos_private.has_tenant_role(
  p_tenant_id uuid,
  p_roles pedidos.membership_role[]
) returns boolean
language sql stable security definer
set search_path = pedidos, pedidos_private, pg_temp
as $$
  select exists (
    select 1 from pedidos.memberships m
    where m.tenant_id = p_tenant_id
      and m.user_id = (select pedidos_private.current_user_id())
      and m.status = 'active'
      and m.role = any (p_roles)
  );
$$;

revoke all on function pedidos_private.has_restaurant_role(uuid, pedidos.membership_role[]) from public, anon, authenticated;
revoke all on function pedidos_private.has_tenant_role(uuid, pedidos.membership_role[]) from public, anon, authenticated;
grant execute on function pedidos_private.has_restaurant_role(uuid, pedidos.membership_role[]) to authenticated;
grant execute on function pedidos_private.has_tenant_role(uuid, pedidos.membership_role[]) to authenticated;

do $$
declare table_name text;
begin
  foreach table_name in array array[
    'tenants', 'restaurants', 'memberships', 'eva_installations', 'entitlement_cache',
    'store_settings', 'business_hours', 'delivery_zones', 'menus', 'menu_versions',
    'categories', 'products', 'modifier_groups', 'modifier_options', 'product_modifier_groups',
    'customers', 'customer_addresses', 'orders', 'order_items', 'order_item_modifiers',
    'order_status_history', 'order_payments', 'kitchen_tickets', 'cashier_sessions',
    'cashier_movements', 'couriers', 'deliveries', 'channel_connections', 'external_order_links'
  ] loop
    execute format('alter table pedidos.%I enable row level security', table_name);
    execute format('alter table pedidos.%I force row level security', table_name);
  end loop;
end;
$$;

-- No anonymous table access: public storefront data is served by the signed,
-- cacheable snapshot command and not through direct table reads.
revoke all on all tables in schema pedidos from anon;
revoke all on all tables in schema pedidos_private from anon, authenticated;
grant usage on schema pedidos to anon, authenticated;
grant select on all tables in schema pedidos to authenticated;
revoke insert, update, delete, truncate, references, trigger on all tables in schema pedidos from authenticated;
revoke all on all sequences in schema pedidos from anon, authenticated;

create policy tenants_member_select on pedidos.tenants for select to authenticated
  using (pedidos_private.has_tenant_role(id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));
create policy restaurants_member_select on pedidos.restaurants for select to authenticated
  using (pedidos_private.has_restaurant_role(id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));
create policy memberships_self_select on pedidos.memberships for select to authenticated
  using (user_id = (select pedidos_private.current_user_id()) or pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager']::pedidos.membership_role[]));
create policy installations_admin_select on pedidos.eva_installations for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager']::pedidos.membership_role[]));
create policy entitlement_member_select on pedidos.entitlement_cache for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));

create policy restaurant_scoped_select on pedidos.store_settings for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));
create policy restaurant_scoped_select on pedidos.business_hours for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));
create policy restaurant_scoped_select on pedidos.delivery_zones for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','courier','viewer']::pedidos.membership_role[]));
create policy restaurant_scoped_select on pedidos.menus for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[]));
create policy restaurant_scoped_select on pedidos.menu_versions for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[]));
create policy restaurant_scoped_select on pedidos.categories for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[]));
create policy restaurant_scoped_select on pedidos.products for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[]));
create policy restaurant_scoped_select on pedidos.modifier_groups for select to authenticated using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[]));
create policy modifier_options_member_select on pedidos.modifier_options for select to authenticated using (exists (select 1 from pedidos.modifier_groups g where g.id = modifier_group_id and pedidos_private.has_restaurant_role(g.restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[])));
create policy product_modifier_member_select on pedidos.product_modifier_groups for select to authenticated using (exists (select 1 from pedidos.products p where p.id = product_id and pedidos_private.has_restaurant_role(p.restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[])));

create policy customers_member_select on pedidos.customers for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','cashier','viewer']::pedidos.membership_role[]) or user_id = (select pedidos_private.current_user_id()));
create policy addresses_member_select on pedidos.customer_addresses for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','cashier','viewer']::pedidos.membership_role[]) or exists (select 1 from pedidos.customers c where c.id = customer_id and c.user_id = (select pedidos_private.current_user_id())));
create policy orders_member_select on pedidos.orders for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]) or exists (select 1 from pedidos.customers c where c.id = customer_id and c.user_id = (select pedidos_private.current_user_id())));
create policy order_items_member_select on pedidos.order_items for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));
create policy order_modifiers_member_select on pedidos.order_item_modifiers for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));
create policy order_history_member_select on pedidos.order_status_history for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','cashier','courier','viewer']::pedidos.membership_role[]));
create policy order_payments_finance_select on pedidos.order_payments for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','cashier']::pedidos.membership_role[]));
create policy kitchen_member_select on pedidos.kitchen_tickets for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','kitchen','viewer']::pedidos.membership_role[]));
create policy cashier_member_select on pedidos.cashier_sessions for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','cashier']::pedidos.membership_role[]));
create policy cashier_movements_member_select on pedidos.cashier_movements for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','cashier']::pedidos.membership_role[]));
create policy couriers_member_select on pedidos.couriers for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','courier','viewer']::pedidos.membership_role[]));
create policy deliveries_member_select on pedidos.deliveries for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','courier','viewer']::pedidos.membership_role[]));
create policy channels_admin_select on pedidos.channel_connections for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager']::pedidos.membership_role[]));
create policy external_links_member_select on pedidos.external_order_links for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','viewer']::pedidos.membership_role[]));

alter default privileges in schema pedidos revoke all on tables from anon, authenticated;
alter default privileges in schema pedidos_private revoke all on tables from anon, authenticated;
alter default privileges in schema pedidos revoke all on sequences from anon, authenticated;

commit;
