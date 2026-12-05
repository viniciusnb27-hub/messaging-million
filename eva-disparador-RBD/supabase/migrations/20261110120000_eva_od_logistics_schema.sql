-- MobiPedidos x Open Delivery v1.7.1 (Logistics): esquema, cofre por loja e retenção de contato.
-- Frente Open Delivery (faixa 20261110120000..135959). Nasce com flag desligada.
-- Não aplicar em produção sem o dono pedir.
--
-- * pedidos.delivery_profiles      dados de entrega por loja (coleta, veículo, peso, prazos, modo).
-- * pedidos.delivery_quotes        cotação /logistics/availability (só hash do endereço, sem PII).
-- * pedidos.delivery_dispatches    uma linha por tentativa de chamar o motoboy (rejeição => nova tentativa).
-- * pedidos.delivery_external_events  eventos do Logistic Service, append-only, dedupe por chave.
-- * pedidos_private.order_contacts telefone completo, retenção curta, sem política de leitura.
-- * pedidos_private.channel_secret_* cofre (Vault) por loja e canal. Nunca em tabela, log ou resposta.
--
-- Rollback (SQL): drop das tabelas acima, das funções channel_secret_* e do trigger
-- orders_od_auto_dispatch (migration 20261110121000); remover a flag od_logistics_enabled.
-- padrao-eva: nome-livre as funções seguem os prefixos od_, channel_secret_ e mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): as tabelas de entrega e o cofre são privados; o acesso é só por estas funções, com EXECUTE restrito.
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('od_logistics_enabled', false, '{}'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 1. Cofre por loja e canal. Só service_role executa; nada devolve o segredo a quem não é service.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.channel_secret_name(p_restaurant_id uuid, p_channel text, p_key text)
returns text
language sql immutable
set search_path = ''
as $$
  select 'mp:' || p_restaurant_id::text || ':' || p_channel || ':' || p_key;
$$;

create or replace function pedidos_private.channel_secret_put(
  p_restaurant_id uuid, p_channel text, p_key text, p_value text
) returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_name text;
  v_id uuid;
  v_current text;
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_restaurant_id is null or p_channel !~ '^[a-z0-9_]{2,40}$' or p_key !~ '^[a-z0-9_]{2,40}$'
    or p_value is null or length(p_value) not between 1 and 512 then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_name := pedidos_private.channel_secret_name(p_restaurant_id, p_channel, p_key);
  select ds.id, ds.decrypted_secret into v_id, v_current from vault.decrypted_secrets ds where ds.name = v_name;
  if v_id is null then
    perform vault.create_secret(p_value, v_name, 'MobiPedidos canal ' || p_channel);
    return 'CREATED';
  end if;
  if v_current is not distinct from p_value then
    return 'UNCHANGED';
  end if;
  perform vault.update_secret(v_id, p_value);
  return 'ROTATED';
end;
$$;

create or replace function pedidos_private.channel_secret_get(p_restaurant_id uuid, p_channel text, p_key text)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_value text;
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  select ds.decrypted_secret into v_value
  from vault.decrypted_secrets ds
  where ds.name = pedidos_private.channel_secret_name(p_restaurant_id, p_channel, p_key);
  return v_value;
end;
$$;

create or replace function pedidos_private.channel_secret_has(p_restaurant_id uuid, p_channel text, p_key text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
begin
  return exists (
    select 1 from vault.secrets s
    where s.name = pedidos_private.channel_secret_name(p_restaurant_id, p_channel, p_key)
  );
end;
$$;

create or replace function pedidos_private.channel_secret_delete(p_restaurant_id uuid, p_channel text, p_key text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  select s.id into v_id from vault.secrets s
  where s.name = pedidos_private.channel_secret_name(p_restaurant_id, p_channel, p_key);
  if v_id is null then
    return false;
  end if;
  delete from vault.secrets where id = v_id;
  return true;
end;
$$;

revoke all on function pedidos_private.channel_secret_name(uuid, text, text) from public, anon, authenticated;
revoke all on function pedidos_private.channel_secret_put(uuid, text, text, text) from public, anon, authenticated;
revoke all on function pedidos_private.channel_secret_get(uuid, text, text) from public, anon, authenticated;
revoke all on function pedidos_private.channel_secret_has(uuid, text, text) from public, anon, authenticated;
revoke all on function pedidos_private.channel_secret_delete(uuid, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Dados de entrega por loja.
-- ---------------------------------------------------------------------------
create table if not exists pedidos.delivery_profiles (
  restaurant_id uuid primary key references pedidos.restaurants(id),
  tenant_id uuid not null references pedidos.tenants(id),
  provider text not null default 'freemobi' check (provider in ('freemobi')),
  enabled boolean not null default false,
  dispatch_mode text not null default 'manual' check (dispatch_mode in ('manual', 'auto')),
  auto_dispatch_on text not null default 'ready' check (auto_dispatch_on in ('confirmed', 'preparing', 'ready')),
  fallback_mode text not null default 'zone' check (fallback_mode in ('zone', 'pickup_only')),
  pickup_address jsonb not null default '{}'::jsonb,
  pickup_instructions text check (pickup_instructions is null or length(pickup_instructions) <= 500),
  vehicle_types text[] not null default array['MOTORBIKE_BAG']::text[],
  container text not null default 'THERMIC' check (container in ('NORMAL', 'THERMIC')),
  container_size text not null default 'MEDIUM' check (container_size in ('SMALL', 'MEDIUM', 'LARGE', 'EXTRA_LARGE')),
  default_weight_grams integer not null default 1500 check (default_weight_grams between 1 and 100000),
  pickup_limit_minutes integer not null default 20 check (pickup_limit_minutes between 1 and 240),
  delivery_limit_minutes integer not null default 60 check (delivery_limit_minutes between 1 and 480),
  return_to_merchant boolean not null default false,
  can_combine boolean not null default false,
  additional_price_percentual numeric not null default 0 check (additional_price_percentual between 0 and 100),
  quote_ttl_seconds integer not null default 300 check (quote_ttl_seconds between 30 and 1800),
  version integer not null default 1 check (version > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint delivery_profiles_vehicle_types_check
    check (cardinality(vehicle_types) between 1 and 6
           and vehicle_types <@ array['MOTORBIKE_BAG','MOTORBIKE_BOX','CAR','BICYCLE','SCOOTER','VUC']::text[]),
  constraint delivery_profiles_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id)
);
create index if not exists delivery_profiles_tenant_idx on pedidos.delivery_profiles (tenant_id);
drop trigger if exists delivery_profiles_updated_at on pedidos.delivery_profiles;
create trigger delivery_profiles_updated_at before update on pedidos.delivery_profiles
  for each row execute function pedidos.set_updated_at();

-- ---------------------------------------------------------------------------
-- 3. Cotações. Sem endereço do cliente: só o hash (CEP|número).
-- ---------------------------------------------------------------------------
create table if not exists pedidos.delivery_quotes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  provider text not null default 'freemobi',
  address_hash text not null check (address_hash ~ '^[0-9a-f]{64}$'),
  fee_cents bigint not null check (fee_cents >= 0),
  eta_minutes integer check (eta_minutes is null or eta_minutes between 0 and 2880),
  vehicle text,
  expires_at timestamptz not null,
  consumed_order_id uuid unique references pedidos.orders(id),
  created_at timestamptz not null default now(),
  constraint delivery_quotes_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id)
);
create index if not exists delivery_quotes_restaurant_idx on pedidos.delivery_quotes (restaurant_id, created_at desc);
create index if not exists delivery_quotes_tenant_idx on pedidos.delivery_quotes (tenant_id);

-- ---------------------------------------------------------------------------
-- 4. Tentativas de chamar o motoboy.
-- ---------------------------------------------------------------------------
create table if not exists pedidos.delivery_dispatches (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null references pedidos.orders(id),
  attempt_no integer not null check (attempt_no between 1 and 20),
  origin text not null default 'manual' check (origin in ('manual', 'auto')),
  state text not null default 'requested'
    check (state in ('requested', 'sending', 'pending', 'accepted', 'in_progress', 'rejected',
                     'request_failed', 'cancel_requested', 'cancelled', 'returned', 'finished')),
  provider text not null default 'freemobi',
  idempotency_key text check (idempotency_key is null or length(idempotency_key) between 16 and 200),
  external_delivery_id text check (external_delivery_id is null or length(external_delivery_id) <= 120),
  last_event text check (last_event is null or length(last_event) <= 40),
  last_event_rank smallint not null default -1,
  last_event_at timestamptz,
  rejection_reason text check (rejection_reason is null or length(rejection_reason) <= 80),
  error_code text check (error_code is null or length(error_code) <= 80),
  price_cents bigint check (price_cents is null or price_cents >= 0),
  eta_minutes integer,
  tracking_url text check (tracking_url is null or length(tracking_url) <= 500),
  courier_name text check (courier_name is null or length(courier_name) <= 120),
  open_problem text check (open_problem is null or length(open_problem) <= 80),
  needs_merchant_action boolean not null default false,
  confirmation_code_required boolean not null default false,
  ready_sent_at timestamptz,
  additional_charges boolean,
  requested_by uuid,
  version integer not null default 1 check (version > 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (order_id, attempt_no),
  constraint delivery_dispatches_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id)
);
create unique index if not exists delivery_dispatches_idem_idx
  on pedidos.delivery_dispatches (restaurant_id, idempotency_key) where idempotency_key is not null;
create unique index if not exists delivery_dispatches_external_idx
  on pedidos.delivery_dispatches (restaurant_id, external_delivery_id) where external_delivery_id is not null;
create unique index if not exists delivery_dispatches_one_active_idx
  on pedidos.delivery_dispatches (order_id)
  where state in ('requested', 'sending', 'pending', 'accepted', 'in_progress', 'cancel_requested');
create index if not exists delivery_dispatches_restaurant_state_idx
  on pedidos.delivery_dispatches (restaurant_id, state, updated_at desc);
create index if not exists delivery_dispatches_tenant_idx on pedidos.delivery_dispatches (tenant_id);
drop trigger if exists delivery_dispatches_updated_at on pedidos.delivery_dispatches;
create trigger delivery_dispatches_updated_at before update on pedidos.delivery_dispatches
  for each row execute function pedidos.set_updated_at();

-- ---------------------------------------------------------------------------
-- 5. Eventos do Logistic Service: append-only, sem PII (só o que a tela precisa).
-- ---------------------------------------------------------------------------
create table if not exists pedidos.delivery_external_events (
  event_cursor bigint generated always as identity primary key,
  id uuid not null unique default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null references pedidos.orders(id),
  dispatch_id uuid not null references pedidos.delivery_dispatches(id),
  event_type text not null check (event_type in (
    'PENDING', 'ACCEPTED', 'REJECTED', 'PICKUP_ONGOING', 'ARRIVED_AT_MERCHANT', 'ORDER_PICKED',
    'DELIVERY_ONGOING', 'ARRIVED_AT_CUSTOMER', 'ORDER_DELIVERED', 'RETURNING_TO_MERCHANT',
    'RETURNED_TO_MERCHANT', 'DELIVERY_FINISHED', 'CANCELLED')),
  event_at timestamptz not null,
  dedupe_key text not null check (length(dedupe_key) between 8 and 200),
  applied boolean not null default false,
  detail jsonb not null default '{}'::jsonb,
  received_at timestamptz not null default now(),
  unique (restaurant_id, dedupe_key),
  constraint delivery_external_events_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id)
);
create index if not exists delivery_external_events_order_idx on pedidos.delivery_external_events (order_id, event_cursor);
create index if not exists delivery_external_events_dispatch_idx on pedidos.delivery_external_events (dispatch_id);
create index if not exists delivery_external_events_tenant_idx on pedidos.delivery_external_events (tenant_id);

drop trigger if exists delivery_external_events_append_only on pedidos.delivery_external_events;
create trigger delivery_external_events_append_only
  before update or delete on pedidos.delivery_external_events
  for each row execute function pedidos_private.mobipedidos_reject_mutation();
drop trigger if exists delivery_external_events_no_truncate on pedidos.delivery_external_events;
create trigger delivery_external_events_no_truncate
  before truncate on pedidos.delivery_external_events
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

-- Entregas: origem da entrega e comando externo no histórico.
alter table pedidos.deliveries add column if not exists provider text not null default 'internal';
alter table pedidos.deliveries drop constraint if exists deliveries_provider_check;
alter table pedidos.deliveries add constraint deliveries_provider_check check (provider in ('internal', 'freemobi'));
alter table pedidos.delivery_status_history drop constraint if exists delivery_status_history_command_check;
alter table pedidos.delivery_status_history add constraint delivery_status_history_command_check
  check (command in ('assign', 'unassign', 'pick_up', 'deliver', 'fail', 'external'));

-- ---------------------------------------------------------------------------
-- 6. Telefone completo: tabela privada, retenção curta, ninguém lê por política.
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.order_contacts (
  order_id uuid primary key references pedidos.orders(id),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  phone text not null check (phone ~ '^[0-9]{8,20}$'),
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists order_contacts_expires_idx on pedidos_private.order_contacts (expires_at);
create index if not exists order_contacts_restaurant_idx on pedidos_private.order_contacts (restaurant_id);
create index if not exists order_contacts_tenant_idx on pedidos_private.order_contacts (tenant_id);

-- ---------------------------------------------------------------------------
-- 7. RLS deny-by-default. Leitura só para quem despacha; cozinha e caixa ficam de fora.
-- ---------------------------------------------------------------------------
alter table pedidos.delivery_profiles enable row level security;
alter table pedidos.delivery_profiles force row level security;
revoke all on pedidos.delivery_profiles from public, anon, authenticated;
alter table pedidos.delivery_quotes enable row level security;
alter table pedidos.delivery_quotes force row level security;
revoke all on pedidos.delivery_quotes from public, anon, authenticated;
alter table pedidos.delivery_dispatches enable row level security;
alter table pedidos.delivery_dispatches force row level security;
revoke all on pedidos.delivery_dispatches from public, anon, authenticated;
alter table pedidos.delivery_external_events enable row level security;
alter table pedidos.delivery_external_events force row level security;
revoke all on pedidos.delivery_external_events from public, anon, authenticated;
alter table pedidos_private.order_contacts enable row level security;
alter table pedidos_private.order_contacts force row level security;
revoke all on pedidos_private.order_contacts from public, anon, authenticated;

grant select on pedidos.delivery_profiles to authenticated;
grant select on pedidos.delivery_dispatches to authenticated;
grant select on pedidos.delivery_external_events to authenticated;

drop policy if exists delivery_profiles_member_select on pedidos.delivery_profiles;
create policy delivery_profiles_member_select on pedidos.delivery_profiles for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id,
    array['merchant_owner','merchant_admin','manager','operator']::pedidos.membership_role[]));

drop policy if exists delivery_dispatches_member_select on pedidos.delivery_dispatches;
create policy delivery_dispatches_member_select on pedidos.delivery_dispatches for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id,
    array['merchant_owner','merchant_admin','manager','operator','viewer']::pedidos.membership_role[]));

drop policy if exists delivery_external_events_member_select on pedidos.delivery_external_events;
create policy delivery_external_events_member_select on pedidos.delivery_external_events for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id,
    array['merchant_owner','merchant_admin','manager','operator','viewer']::pedidos.membership_role[]));

commit;
