-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170012_vehicle_inventory.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Estoque da revenda de veículos (Celomar).
--
-- O cadastro básico continua em gestor.business_assets + gestor.vehicles
-- (202609200016) e a criação continua pela ação create-vehicle. Esta migration
-- acrescenta os dados comerciais do estoque, a reserva manual com cliente e
-- validade, as fotos (bucket privado vehicle-photos) e a view
-- app_vehicle_inventory.
--
-- Status de estoque não é gravado: ele é derivado de business_assets.status por
-- gestor_private.vehicle_inventory_status(), para nunca divergir do status do ativo, que
-- também é alterado pelos comandos de venda, locação e encerramento.
--
--   business_assets.status | status de estoque
--   AVAILABLE              | DISPONIVEL
--   RESERVED               | RESERVADO
--   SOLD                   | VENDIDO
--   RENTED / LEASED        | ALUGADO
--   MAINTENANCE            | MANUTENCAO
--   INACTIVE               | INATIVO
--
-- Escrita só pelos comandos SECURITY DEFINER abaixo; as tabelas novas têm
-- apenas políticas de leitura para authenticated.

-- ---------------------------------------------------------------------------
-- Regras puras (espelhadas em apps/web/src/components/vehicles/inventory-rules.ts)
-- ---------------------------------------------------------------------------

create or replace function gestor_private.vehicle_inventory_status(asset_status text)
returns text
language sql
immutable
set search_path = pg_catalog
as $$
  select case asset_status
    when 'AVAILABLE' then 'DISPONIVEL'
    when 'RESERVED' then 'RESERVADO'
    when 'SOLD' then 'VENDIDO'
    when 'RENTED' then 'ALUGADO'
    when 'LEASED' then 'ALUGADO'
    when 'MAINTENANCE' then 'MANUTENCAO'
    when 'INACTIVE' then 'INATIVO'
    else null
  end;
$$;

create or replace function gestor_private.vehicle_asset_status(inventory_status text)
returns text
language sql
immutable
set search_path = pg_catalog
as $$
  select case inventory_status
    when 'DISPONIVEL' then 'AVAILABLE'
    when 'RESERVADO' then 'RESERVED'
    when 'VENDIDO' then 'SOLD'
    when 'ALUGADO' then 'RENTED'
    when 'MANUTENCAO' then 'MAINTENANCE'
    when 'INATIVO' then 'INACTIVE'
    else null
  end;
$$;

-- Transições de estoque aceitas. VENDIDO é terminal no estoque: a volta de uma
-- venda cancelada passa pelo encerramento do contrato, não por estes comandos.
create or replace function gestor_private.vehicle_inventory_transition_allowed(
  from_status text,
  to_status text
)
returns boolean
language sql
immutable
set search_path = pg_catalog
as $$
  select coalesce(case from_status
    when 'DISPONIVEL' then to_status in ('RESERVADO', 'VENDIDO', 'ALUGADO', 'MANUTENCAO', 'INATIVO')
    when 'RESERVADO' then to_status in ('DISPONIVEL', 'VENDIDO')
    when 'ALUGADO' then to_status in ('DISPONIVEL', 'MANUTENCAO')
    when 'MANUTENCAO' then to_status in ('DISPONIVEL', 'INATIVO')
    when 'INATIVO' then to_status in ('DISPONIVEL')
    else false
  end, false);
$$;

-- Despesas que contam como custo de preparação: categorias de veículo, não
-- canceladas, lançadas a partir da entrada no estoque. Multas (FINE) ficam de
-- fora porque são do condutor ou de período de locação.
create or replace function gestor_private.vehicle_expense_is_preparation(
  expense_category text,
  expense_status text,
  expense_date date,
  stock_entry_date date
)
returns boolean
language sql
immutable
set search_path = pg_catalog
as $$
  select expense_status <> 'CANCELLED'
    and expense_category in ('MAINTENANCE', 'REPAIR', 'LICENSING', 'TAX', 'INSURANCE', 'OTHER')
    and (stock_entry_date is null or expense_date is null or expense_date >= stock_entry_date);
$$;

-- Margem estimada em pontos-base sobre o preço anunciado, com o mesmo
-- arredondamento do round() de numeric (metade para longe do zero).
create or replace function gestor_private.vehicle_margin_basis_points(
  margin_cents bigint,
  listed_price_cents bigint
)
returns integer
language sql
immutable
set search_path = pg_catalog
as $$
  select case
    when listed_price_cents is null or listed_price_cents <= 0 or margin_cents is null then null
    else round((margin_cents::numeric * 10000) / listed_price_cents::numeric)::integer
  end;
$$;

-- ---------------------------------------------------------------------------
-- Tabelas
-- ---------------------------------------------------------------------------

create table if not exists gestor.vehicle_inventory (
  asset_id uuid primary key references gestor.vehicles(asset_id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  purchase_price_cents bigint check (purchase_price_cents is null or purchase_price_cents >= 0),
  listed_price_cents bigint check (listed_price_cents is null or listed_price_cents > 0),
  minimum_price_cents bigint check (minimum_price_cents is null or minimum_price_cents > 0),
  stock_entry_date date not null default current_date,
  stock_exit_date date,
  reserved_counterparty_id uuid references gestor.counterparties(id),
  reserved_until date,
  reserved_at timestamptz,
  reserved_by uuid references gestor.profiles(id),
  reservation_notes text check (reservation_notes is null or length(reservation_notes) <= 500),
  price_updated_at timestamptz,
  price_updated_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  check (
    minimum_price_cents is null
    or listed_price_cents is null
    or minimum_price_cents <= listed_price_cents
  ),
  check (stock_exit_date is null or stock_exit_date >= stock_entry_date),
  check (
    (reserved_counterparty_id is null and reserved_until is null and reserved_at is null)
    or (reserved_counterparty_id is not null and reserved_until is not null and reserved_at is not null)
  )
);

create index if not exists vehicle_inventory_org_entry_idx
  on gestor.vehicle_inventory(organization_id, stock_entry_date);
create index if not exists vehicle_inventory_reservation_idx
  on gestor.vehicle_inventory(organization_id, reserved_until)
  where reserved_counterparty_id is not null;

create table if not exists gestor.vehicle_photos (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  asset_id uuid not null references gestor.vehicles(asset_id) on delete cascade,
  bucket text not null default 'gestor-vehicle-photos' check (bucket = 'gestor-vehicle-photos'),
  object_path text not null,
  file_name text not null check (length(file_name) between 1 and 200),
  mime_type text not null check (mime_type in ('image/jpeg', 'image/png', 'image/webp')),
  byte_size bigint check (byte_size is null or (byte_size > 0 and byte_size <= 10485760)),
  sha256 text check (sha256 is null or sha256 ~ '^[0-9a-f]{64}$'),
  caption text check (caption is null or length(caption) <= 200),
  sort_order integer not null default 0 check (sort_order >= 0),
  is_cover boolean not null default false,
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'REMOVED')),
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (bucket, object_path),
  -- A pasta da foto amarra organização e veículo: <organization_id>/<asset_id>/<arquivo>.
  check (object_path like organization_id::text || '/' || asset_id::text || '/%'),
  check (object_path !~ '\.\.' and object_path !~ '//')
);

create index if not exists vehicle_photos_asset_idx
  on gestor.vehicle_photos(asset_id, status, sort_order);
create unique index if not exists vehicle_photos_one_cover_idx
  on gestor.vehicle_photos(asset_id)
  where is_cover and status = 'ACTIVE';

-- Linhas para os veículos que já existem. Preço de compra e data de entrada
-- partem do custo e da data de aquisição do ativo; preço anunciado parte do
-- valor atual.
insert into gestor.vehicle_inventory (
  asset_id,
  organization_id,
  purchase_price_cents,
  listed_price_cents,
  stock_entry_date,
  stock_exit_date
)
select
  v.asset_id,
  v.organization_id,
  a.acquisition_cost_cents,
  nullif(a.current_value_cents, 0),
  coalesce(a.acquisition_date, (a.created_at at time zone 'America/Sao_Paulo')::date),
  case
    when a.status = 'SOLD' then greatest(
      (a.updated_at at time zone 'America/Sao_Paulo')::date,
      coalesce(a.acquisition_date, (a.created_at at time zone 'America/Sao_Paulo')::date)
    )
    else null
  end
from gestor.vehicles v
join gestor.business_assets a on a.id = v.asset_id
on conflict (asset_id) do nothing;

create trigger vehicle_inventory_touch_updated_at
before update on gestor.vehicle_inventory
for each row execute function gestor_private.touch_updated_at();

create trigger vehicle_photos_touch_updated_at
before update on gestor.vehicle_photos
for each row execute function gestor_private.touch_updated_at();

-- Todo veículo novo (ação create-vehicle) ganha a linha de estoque.
create or replace function gestor_private.vehicle_inventory_on_vehicle_insert()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
declare
  v_asset gestor.business_assets%rowtype;
begin
  select * into v_asset from gestor.business_assets where id = new.asset_id;
  insert into gestor.vehicle_inventory (
    asset_id,
    organization_id,
    purchase_price_cents,
    listed_price_cents,
    stock_entry_date
  ) values (
    new.asset_id,
    new.organization_id,
    v_asset.acquisition_cost_cents,
    nullif(v_asset.current_value_cents, 0),
    coalesce(v_asset.acquisition_date, (timezone('America/Sao_Paulo', now()))::date)
  )
  on conflict (asset_id) do nothing;
  return new;
end;
$$;

drop trigger if exists vehicles_create_inventory on gestor.vehicles;
create trigger vehicles_create_inventory
after insert on gestor.vehicles
for each row execute function gestor_private.vehicle_inventory_on_vehicle_insert();

-- Mantém o estoque coerente quando outros fluxos mudam o status do ativo:
-- saída do RESERVED apaga a reserva manual; SOLD fecha a data de saída; a volta
-- para AVAILABLE reabre o estoque.
create or replace function gestor_private.vehicle_inventory_on_asset_status()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
begin
  if new.asset_type <> 'VEHICLE' or new.status is not distinct from old.status then
    return new;
  end if;

  update gestor.vehicle_inventory
  set reserved_counterparty_id = case when new.status = 'RESERVED' then reserved_counterparty_id end,
      reserved_until = case when new.status = 'RESERVED' then reserved_until end,
      reserved_at = case when new.status = 'RESERVED' then reserved_at end,
      reserved_by = case when new.status = 'RESERVED' then reserved_by end,
      reservation_notes = case when new.status = 'RESERVED' then reservation_notes end,
      stock_exit_date = case
        when new.status = 'SOLD' then coalesce(
          stock_exit_date,
          greatest((timezone('America/Sao_Paulo', now()))::date, stock_entry_date)
        )
        when new.status = 'AVAILABLE' then null
        else stock_exit_date
      end
  where asset_id = new.id;

  return new;
end;
$$;

drop trigger if exists business_assets_vehicle_inventory_sync on gestor.business_assets;
create trigger business_assets_vehicle_inventory_sync
after update of status on gestor.business_assets
for each row execute function gestor_private.vehicle_inventory_on_asset_status();

-- ---------------------------------------------------------------------------
-- RLS das tabelas novas: leitura por permissão de ativos e módulo de veículos.
-- ---------------------------------------------------------------------------

create or replace function gestor_private.can_read_vehicle_inventory(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, gestor, gestor_private, auth, extensions
as $$
  select (
      gestor_private.has_permission(target_organization_id, 'assets.read')
      or gestor_private.has_permission(target_organization_id, 'assets.write')
    )
    and (
      gestor_private.tenant_has_module(target_organization_id, 'vehicle_sales')
      or gestor_private.tenant_has_module(target_organization_id, 'vehicle_rentals')
    );
$$;

create or replace function gestor_private.can_write_vehicle_inventory(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, gestor, gestor_private, auth, extensions
as $$
  select gestor_private.has_permission(target_organization_id, 'assets.write')
    and (
      gestor_private.tenant_has_module(target_organization_id, 'vehicle_sales')
      or gestor_private.tenant_has_module(target_organization_id, 'vehicle_rentals')
    );
$$;

alter table gestor.vehicle_inventory enable row level security;
alter table gestor.vehicle_photos enable row level security;

create policy vehicle_inventory_assets_read
on gestor.vehicle_inventory for select to authenticated
using (gestor_private.can_read_vehicle_inventory(organization_id));

create policy vehicle_photos_assets_read
on gestor.vehicle_photos for select to authenticated
using (status = 'ACTIVE' and gestor_private.can_read_vehicle_inventory(organization_id));

revoke all on gestor.vehicle_inventory from anon;
revoke all on gestor.vehicle_photos from anon;
revoke all on gestor.vehicle_inventory from authenticated;
revoke all on gestor.vehicle_photos from authenticated;
grant select on gestor.vehicle_inventory to authenticated;
grant select on gestor.vehicle_photos to authenticated;
grant all on gestor.vehicle_inventory to service_role;
grant all on gestor.vehicle_photos to service_role;

-- ---------------------------------------------------------------------------
-- Storage: bucket privado vehicle-photos, pasta <organization_id>/<asset_id>/.
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'gestor-vehicle-photos',
  'gestor-vehicle-photos',
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

-- Extrai organização e veículo do caminho do objeto. Caminho fora do padrão
-- devolve nulos (e as políticas negam), sem lançar erro de cast.
create or replace function gestor_private.vehicle_photo_path_owner(object_name text)
returns table (organization_id uuid, asset_id uuid)
language sql
immutable
set search_path = pg_catalog
as $$
  select
    case when s.ok then split_part(object_name, '/', 1)::uuid end,
    case when s.ok then split_part(object_name, '/', 2)::uuid end
  from (
    select coalesce(
      object_name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.(jpe?g|png|webp)$'
        and object_name !~ '\.\.',
      false
    ) as ok
  ) s
  where s.ok;
$$;

create or replace function gestor_private.can_access_vehicle_photo_object(
  object_name text,
  access_mode text
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, gestor, gestor_private, auth, extensions
as $$
declare
  v_org uuid;
  v_asset uuid;
begin
  select o.organization_id, o.asset_id into v_org, v_asset
  from gestor_private.vehicle_photo_path_owner(object_name) o;
  if v_org is null or v_asset is null then return false; end if;

  if access_mode = 'write' then
    if not gestor_private.can_write_vehicle_inventory(v_org) then return false; end if;
  elsif access_mode = 'read' then
    if not gestor_private.can_read_vehicle_inventory(v_org) then return false; end if;
  else
    return false;
  end if;

  return exists (
    select 1
    from gestor.business_assets a
    join gestor.vehicles v on v.asset_id = a.id
    where a.id = v_asset
      and a.organization_id = v_org
      and a.asset_type = 'VEHICLE'
  );
end;
$$;

drop policy if exists vehicle_photos_object_read on storage.objects;
create policy vehicle_photos_object_read
on storage.objects for select to authenticated
using (
  bucket_id = 'gestor-vehicle-photos'
  and gestor_private.can_access_vehicle_photo_object(name, 'read')
);

drop policy if exists vehicle_photos_object_insert on storage.objects;
create policy vehicle_photos_object_insert
on storage.objects for insert to authenticated
with check (
  bucket_id = 'gestor-vehicle-photos'
  and gestor_private.can_access_vehicle_photo_object(name, 'write')
);

-- Sem políticas de UPDATE/DELETE para authenticated: foto enviada não é
-- sobrescrita nem apagada pela tela. Remoção futura passa por comando próprio.

-- ---------------------------------------------------------------------------
-- View da tela
-- ---------------------------------------------------------------------------

create or replace view gestor.app_vehicle_inventory
with (security_invoker = true)
as
with base as (
  select
    a.id as asset_id,
    a.organization_id,
    a.code,
    a.name,
    a.status as asset_status,
    gestor_private.vehicle_inventory_status(a.status) as inventory_status,
    v.make,
    v.model,
    v.trim,
    v.manufacture_year,
    v.model_year,
    v.color,
    v.fuel,
    v.category,
    v.usage_type,
    v.mileage,
    v.plate_masked,
    coalesce(inv.purchase_price_cents, a.acquisition_cost_cents) as purchase_price_cents,
    coalesce(inv.listed_price_cents, nullif(a.current_value_cents, 0)) as listed_price_cents,
    inv.minimum_price_cents,
    coalesce(
      inv.stock_entry_date,
      a.acquisition_date,
      (a.created_at at time zone 'America/Sao_Paulo')::date
    ) as stock_entry_date,
    inv.stock_exit_date,
    inv.reserved_counterparty_id,
    inv.reserved_until,
    inv.reserved_at,
    inv.reservation_notes,
    inv.price_updated_at,
    greatest(a.updated_at, coalesce(inv.updated_at, a.updated_at)) as updated_at
  from gestor.business_assets a
  join gestor.vehicles v on v.asset_id = a.id
  left join gestor.vehicle_inventory inv on inv.asset_id = a.id
  where a.asset_type = 'VEHICLE'
),
costed as (
  select
    b.*,
    coalesce((
      select sum(e.amount_cents)
      from gestor.asset_expenses e
      where e.asset_id = b.asset_id
        and e.organization_id = b.organization_id
        and gestor_private.vehicle_expense_is_preparation(
          e.category,
          e.status,
          coalesce(e.due_date, (e.paid_at at time zone 'America/Sao_Paulo')::date, (e.created_at at time zone 'America/Sao_Paulo')::date),
          b.stock_entry_date
        )
    ), 0)::bigint as preparation_cost_cents
  from base b
)
select
  c.asset_id as id,
  c.asset_id,
  c.organization_id,
  c.code,
  c.name,
  c.asset_status,
  c.inventory_status,
  c.make,
  c.model,
  c.trim,
  c.manufacture_year,
  c.model_year,
  c.color,
  c.fuel,
  c.category,
  c.usage_type,
  c.mileage,
  c.plate_masked,
  c.purchase_price_cents,
  c.listed_price_cents,
  c.minimum_price_cents,
  c.preparation_cost_cents,
  (coalesce(c.purchase_price_cents, 0) + c.preparation_cost_cents)::bigint as total_cost_cents,
  case
    when c.listed_price_cents is null then null
    else (c.listed_price_cents - coalesce(c.purchase_price_cents, 0) - c.preparation_cost_cents)::bigint
  end as estimated_margin_cents,
  gestor_private.vehicle_margin_basis_points(
    case
      when c.listed_price_cents is null then null
      else (c.listed_price_cents - coalesce(c.purchase_price_cents, 0) - c.preparation_cost_cents)::bigint
    end,
    c.listed_price_cents
  ) as estimated_margin_basis_points,
  case
    when c.minimum_price_cents is null then null
    else (c.minimum_price_cents - coalesce(c.purchase_price_cents, 0) - c.preparation_cost_cents)::bigint
  end as minimum_margin_cents,
  c.stock_entry_date,
  c.stock_exit_date,
  greatest(
    coalesce(c.stock_exit_date, (timezone('America/Sao_Paulo', now()))::date) - c.stock_entry_date,
    0
  )::integer as days_in_stock,
  case
    when c.reserved_counterparty_id is not null then 'MANUAL'
    when c.asset_status = 'RESERVED' then 'AGREEMENT'
    else null
  end as reservation_source,
  c.reserved_counterparty_id,
  cp.display_name as reserved_customer,
  c.reserved_until,
  c.reserved_at,
  (c.reserved_until is not null
    and c.reserved_until < (timezone('America/Sao_Paulo', now()))::date) as reservation_expired,
  c.reservation_notes,
  c.price_updated_at,
  (
    select count(*)::integer
    from gestor.vehicle_photos p
    where p.asset_id = c.asset_id and p.status = 'ACTIVE'
  ) as photo_count,
  (
    select p.object_path
    from gestor.vehicle_photos p
    where p.asset_id = c.asset_id and p.status = 'ACTIVE'
    order by p.is_cover desc, p.sort_order, p.created_at
    limit 1
  ) as cover_photo_path,
  c.updated_at
from costed c
left join gestor.counterparties cp on cp.id = c.reserved_counterparty_id;

create or replace view gestor.app_vehicle_photos
with (security_invoker = true)
as
select
  p.id,
  p.organization_id,
  p.asset_id,
  p.bucket,
  p.object_path,
  p.file_name,
  p.mime_type,
  p.byte_size,
  p.caption,
  p.sort_order,
  p.is_cover,
  p.created_at
from gestor.vehicle_photos p
where p.status = 'ACTIVE';

grant select on gestor.app_vehicle_inventory to authenticated, service_role;
grant select on gestor.app_vehicle_photos to authenticated, service_role;
revoke all on gestor.app_vehicle_inventory from anon;
revoke all on gestor.app_vehicle_photos from anon;

-- ---------------------------------------------------------------------------
-- Comandos (padrão 202609200021_asset_commands.sql)
-- ---------------------------------------------------------------------------

-- Bloqueia chamada autenticada sem permissão ou sem módulo de veículos.
-- service_role é autorizado pela função que o chama.
create or replace function gestor_private.assert_vehicle_inventory_writer(target_org_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = pg_catalog, gestor, gestor_private, auth, extensions
as $$
begin
  if target_org_id is null then
    raise exception 'organizationId é obrigatório.';
  end if;
  if auth.role() = 'service_role' then
    return;
  end if;
  if auth.uid() is null or not gestor_private.has_permission(target_org_id, 'assets.write') then
    raise exception 'Asset write permission required';
  end if;
  if not (
    gestor_private.tenant_has_module(target_org_id, 'vehicle_sales')
    or gestor_private.tenant_has_module(target_org_id, 'vehicle_rentals')
  ) then
    raise exception 'Tenant vertical module is not enabled for this operation'
      using errcode = '42501';
  end if;
end;
$$;

-- Garante a linha de estoque e a devolve travada para atualização.
create or replace function gestor_private.lock_vehicle_inventory(target_org_id uuid, target_asset_id uuid)
returns gestor.vehicle_inventory
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
declare
  v_inventory gestor.vehicle_inventory%rowtype;
begin
  if not exists (
    select 1
    from gestor.vehicles v
    join gestor.business_assets a on a.id = v.asset_id
    where v.asset_id = target_asset_id
      and v.organization_id = target_org_id
      and a.organization_id = target_org_id
      and a.asset_type = 'VEHICLE'
  ) then
    raise exception 'veículo não encontrado.';
  end if;

  insert into gestor.vehicle_inventory (
    asset_id, organization_id, purchase_price_cents, listed_price_cents, stock_entry_date
  )
  select
    a.id,
    a.organization_id,
    a.acquisition_cost_cents,
    nullif(a.current_value_cents, 0),
    coalesce(a.acquisition_date, (a.created_at at time zone 'America/Sao_Paulo')::date)
  from gestor.business_assets a
  where a.id = target_asset_id
  on conflict (asset_id) do nothing;

  select * into v_inventory
  from gestor.vehicle_inventory
  where asset_id = target_asset_id and organization_id = target_org_id
  for update;

  return v_inventory;
end;
$$;

-- {organizationId, assetId, listedPriceCents, minimumPriceCents?,
--  purchasePriceCents?, stockEntryDate?, reason?}
create or replace function gestor.command_update_vehicle_inventory_price(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_asset_id uuid := nullif(input->>'assetId', '')::uuid;
  v_asset gestor.business_assets%rowtype;
  v_inventory gestor.vehicle_inventory%rowtype;
  v_listed bigint := nullif(input->>'listedPriceCents', '')::bigint;
  v_minimum bigint;
  v_purchase bigint;
  v_entry date;
  v_event_id uuid;
begin
  perform gestor_private.assert_vehicle_inventory_writer(target_org_id);

  select * into v_asset
  from gestor.business_assets
  where id = v_asset_id and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'VEHICLE' then
    raise exception 'veículo não encontrado.';
  end if;
  if v_asset.status = 'SOLD' then
    raise exception 'veículo vendido não aceita alteração de preço.';
  end if;

  v_inventory := gestor_private.lock_vehicle_inventory(target_org_id, v_asset_id);

  v_minimum := case
    when input ? 'minimumPriceCents' then nullif(input->>'minimumPriceCents', '')::bigint
    else v_inventory.minimum_price_cents
  end;
  v_purchase := case
    when input ? 'purchasePriceCents' then nullif(input->>'purchasePriceCents', '')::bigint
    else v_inventory.purchase_price_cents
  end;
  v_entry := coalesce(nullif(input->>'stockEntryDate', '')::date, v_inventory.stock_entry_date);

  if v_listed is null or v_listed <= 0 then
    raise exception 'preço anunciado inválido.';
  end if;
  if v_minimum is not null and (v_minimum <= 0 or v_minimum > v_listed) then
    raise exception 'preço mínimo inválido: deve ser positivo e não maior que o anunciado.';
  end if;
  if v_purchase is not null and v_purchase < 0 then
    raise exception 'preço de compra inválido.';
  end if;
  if v_entry > (timezone('America/Sao_Paulo', now()))::date then
    raise exception 'data de entrada no estoque inválida.';
  end if;

  update gestor.vehicle_inventory
  set listed_price_cents = v_listed,
      minimum_price_cents = v_minimum,
      purchase_price_cents = v_purchase,
      stock_entry_date = v_entry,
      price_updated_at = timezone('utc', now()),
      price_updated_by = auth.uid()
  where asset_id = v_asset_id;

  -- Mantém o ativo coerente: custo de aquisição e valor atual.
  update gestor.business_assets
  set acquisition_cost_cents = v_purchase,
      current_value_cents = v_listed,
      updated_at = timezone('utc', now())
  where id = v_asset_id;

  insert into gestor.asset_events (
    organization_id, asset_id, event_type, occurred_at, amount_cents, description, metadata
  ) values (
    target_org_id,
    v_asset_id,
    'OTHER',
    timezone('utc', now()),
    v_listed,
    coalesce(nullif(input->>'reason', ''), 'Atualização de preço do estoque'),
    jsonb_build_object(
      'kind', 'INVENTORY_PRICE_UPDATE',
      'previous', jsonb_build_object(
        'listedPriceCents', v_inventory.listed_price_cents,
        'minimumPriceCents', v_inventory.minimum_price_cents,
        'purchasePriceCents', v_inventory.purchase_price_cents,
        'stockEntryDate', v_inventory.stock_entry_date
      ),
      'current', jsonb_build_object(
        'listedPriceCents', v_listed,
        'minimumPriceCents', v_minimum,
        'purchasePriceCents', v_purchase,
        'stockEntryDate', v_entry
      ),
      'actorId', auth.uid()
    )
  ) returning id into v_event_id;

  return jsonb_build_object(
    'assetId', v_asset_id,
    'listedPriceCents', v_listed,
    'minimumPriceCents', v_minimum,
    'purchasePriceCents', v_purchase,
    'stockEntryDate', v_entry,
    'eventId', v_event_id
  );
end;
$$;

-- {organizationId, assetId, counterpartyId, reservedUntil (yyyy-mm-dd),
--  notes?, idempotencyKey}
create or replace function gestor.command_reserve_vehicle(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_scope text := 'vehicle_inventory:reserve';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_asset_id uuid := nullif(input->>'assetId', '')::uuid;
  v_counterparty_id uuid := nullif(input->>'counterpartyId', '')::uuid;
  v_until date := nullif(input->>'reservedUntil', '')::date;
  v_today date := (timezone('America/Sao_Paulo', now()))::date;
  v_asset gestor.business_assets%rowtype;
  v_inventory gestor.vehicle_inventory%rowtype;
  v_event_id uuid;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  perform gestor_private.assert_vehicle_inventory_writer(target_org_id);
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  select * into v_asset
  from gestor.business_assets
  where id = v_asset_id and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'VEHICLE' then
    raise exception 'veículo não encontrado.';
  end if;
  if not gestor_private.vehicle_inventory_transition_allowed(
    gestor_private.vehicle_inventory_status(v_asset.status),
    'RESERVADO'
  ) then
    raise exception 'veículo não está disponível para reserva.';
  end if;

  if v_counterparty_id is null or not exists (
    select 1 from gestor.counterparties
    where id = v_counterparty_id
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'cliente ativo não encontrado.';
  end if;

  if v_until is null or v_until < v_today or v_until > v_today + 30 then
    raise exception 'validade da reserva inválida: use de hoje até 30 dias.';
  end if;

  v_inventory := gestor_private.lock_vehicle_inventory(target_org_id, v_asset_id);

  update gestor.business_assets
  set status = 'RESERVED', updated_at = timezone('utc', now())
  where id = v_asset_id;

  update gestor.vehicle_inventory
  set reserved_counterparty_id = v_counterparty_id,
      reserved_until = v_until,
      reserved_at = timezone('utc', now()),
      reserved_by = auth.uid(),
      reservation_notes = nullif(left(input->>'notes', 500), '')
  where asset_id = v_asset_id;

  insert into gestor.asset_events (
    organization_id, asset_id, event_type, occurred_at, description, metadata
  ) values (
    target_org_id,
    v_asset_id,
    'OTHER',
    timezone('utc', now()),
    'Reserva do veículo no estoque',
    jsonb_build_object(
      'kind', 'INVENTORY_RESERVED',
      'counterpartyId', v_counterparty_id,
      'reservedUntil', v_until,
      'actorId', auth.uid()
    )
  ) returning id into v_event_id;

  v_response := jsonb_build_object(
    'assetId', v_asset_id,
    'inventoryStatus', 'RESERVADO',
    'counterpartyId', v_counterparty_id,
    'reservedUntil', v_until,
    'eventId', v_event_id
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- {organizationId, assetId, reason?}
-- Só libera reserva manual. Reserva criada por venda ou locação aguardando
-- assinatura é desfeita pelo encerramento do contrato.
create or replace function gestor.command_release_vehicle_reservation(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_asset_id uuid := nullif(input->>'assetId', '')::uuid;
  v_asset gestor.business_assets%rowtype;
  v_inventory gestor.vehicle_inventory%rowtype;
  v_event_id uuid;
begin
  perform gestor_private.assert_vehicle_inventory_writer(target_org_id);

  select * into v_asset
  from gestor.business_assets
  where id = v_asset_id and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'VEHICLE' then
    raise exception 'veículo não encontrado.';
  end if;

  v_inventory := gestor_private.lock_vehicle_inventory(target_org_id, v_asset_id);

  if v_asset.status <> 'RESERVED' or v_inventory.reserved_counterparty_id is null then
    raise exception 'veículo não tem reserva manual para liberar.';
  end if;
  if exists (
    select 1 from gestor.asset_agreements ag
    where ag.asset_id = v_asset_id
      and ag.organization_id = target_org_id
      and ag.status in ('DRAFT', 'AWAITING_SIGNATURE')
  ) then
    raise exception 'veículo tem contrato aguardando assinatura; encerre o contrato.';
  end if;

  update gestor.vehicle_inventory
  set reserved_counterparty_id = null,
      reserved_until = null,
      reserved_at = null,
      reserved_by = null,
      reservation_notes = null
  where asset_id = v_asset_id;

  update gestor.business_assets
  set status = 'AVAILABLE', updated_at = timezone('utc', now())
  where id = v_asset_id;

  insert into gestor.asset_events (
    organization_id, asset_id, event_type, occurred_at, description, metadata
  ) values (
    target_org_id,
    v_asset_id,
    'OTHER',
    timezone('utc', now()),
    coalesce(nullif(input->>'reason', ''), 'Reserva liberada'),
    jsonb_build_object(
      'kind', 'INVENTORY_RESERVATION_RELEASED',
      'counterpartyId', v_inventory.reserved_counterparty_id,
      'reservedUntil', v_inventory.reserved_until,
      'actorId', auth.uid()
    )
  ) returning id into v_event_id;

  return jsonb_build_object(
    'assetId', v_asset_id,
    'inventoryStatus', 'DISPONIVEL',
    'eventId', v_event_id
  );
end;
$$;

-- {organizationId, assetId, objectPath, fileName, mimeType, byteSize?,
--  sha256?, caption?, isCover?}
-- O objeto precisa existir no bucket (upload pela URL assinada) antes do registro.
create or replace function gestor.command_register_vehicle_photo(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, storage, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_asset_id uuid := nullif(input->>'assetId', '')::uuid;
  v_path text := input->>'objectPath';
  v_owner_org uuid;
  v_owner_asset uuid;
  v_object_size bigint;
  v_object_mime text;
  v_mime text := lower(coalesce(input->>'mimeType', ''));
  v_is_cover boolean := coalesce((input->>'isCover')::boolean, false);
  v_existing gestor.vehicle_photos%rowtype;
  v_photo_id uuid;
  v_sort integer;
begin
  perform gestor_private.assert_vehicle_inventory_writer(target_org_id);

  if not exists (
    select 1 from gestor.vehicles v
    join gestor.business_assets a on a.id = v.asset_id
    where v.asset_id = v_asset_id
      and a.organization_id = target_org_id
      and a.asset_type = 'VEHICLE'
  ) then
    raise exception 'veículo não encontrado.';
  end if;

  select o.organization_id, o.asset_id into v_owner_org, v_owner_asset
  from gestor_private.vehicle_photo_path_owner(v_path) o;
  if v_owner_org is distinct from target_org_id or v_owner_asset is distinct from v_asset_id then
    raise exception 'caminho da foto inválido para este veículo.';
  end if;

  select * into v_existing
  from gestor.vehicle_photos
  where bucket = 'gestor-vehicle-photos' and object_path = v_path;
  if v_existing.id is not null then
    return jsonb_build_object('photoId', v_existing.id, 'objectPath', v_path, 'duplicate', true);
  end if;

  select
    nullif(o.metadata->>'size', '')::bigint,
    nullif(o.metadata->>'mimetype', '')
  into v_object_size, v_object_mime
  from storage.objects o
  where o.bucket_id = 'gestor-vehicle-photos' and o.name = v_path;
  if not found then
    raise exception 'foto não encontrada no armazenamento; envie o arquivo antes de registrar.';
  end if;

  v_mime := coalesce(v_object_mime, v_mime);
  if v_mime not in ('image/jpeg', 'image/png', 'image/webp') then
    raise exception 'tipo de imagem inválido.';
  end if;

  perform 1 from gestor.vehicle_inventory where asset_id = v_asset_id for update;

  if v_is_cover then
    update gestor.vehicle_photos
    set is_cover = false
    where asset_id = v_asset_id and is_cover and status = 'ACTIVE';
  elsif not exists (
    select 1 from gestor.vehicle_photos where asset_id = v_asset_id and status = 'ACTIVE'
  ) then
    v_is_cover := true;
  end if;

  select coalesce(max(sort_order) + 1, 0) into v_sort
  from gestor.vehicle_photos
  where asset_id = v_asset_id and status = 'ACTIVE';

  insert into gestor.vehicle_photos (
    organization_id, asset_id, bucket, object_path, file_name, mime_type,
    byte_size, sha256, caption, sort_order, is_cover, created_by
  ) values (
    target_org_id,
    v_asset_id,
    'gestor-vehicle-photos',
    v_path,
    left(coalesce(nullif(input->>'fileName', ''), split_part(v_path, '/', 3)), 200),
    v_mime,
    coalesce(v_object_size, nullif(input->>'byteSize', '')::bigint),
    nullif(lower(input->>'sha256'), ''),
    nullif(left(input->>'caption', 200), ''),
    v_sort,
    v_is_cover,
    auth.uid()
  ) returning id into v_photo_id;

  return jsonb_build_object(
    'photoId', v_photo_id,
    'objectPath', v_path,
    'isCover', v_is_cover,
    'sortOrder', v_sort,
    'duplicate', false
  );
end;
$$;

-- Libera reservas manuais vencidas. Chamado por rotina interna (service_role).
create or replace function gestor_private.expire_vehicle_reservations(as_of date default null)
returns integer
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
declare
  v_today date := coalesce(as_of, (timezone('America/Sao_Paulo', now()))::date);
  v_count integer := 0;
  v_row record;
begin
  for v_row in
    select inv.asset_id, inv.organization_id, inv.reserved_counterparty_id, inv.reserved_until
    from gestor.vehicle_inventory inv
    join gestor.business_assets a on a.id = inv.asset_id
    where inv.reserved_counterparty_id is not null
      and inv.reserved_until < v_today
      and a.status = 'RESERVED'
      and not exists (
        select 1 from gestor.asset_agreements ag
        where ag.asset_id = inv.asset_id
          and ag.status in ('DRAFT', 'AWAITING_SIGNATURE')
      )
    for update of inv, a
  loop
    update gestor.vehicle_inventory
    set reserved_counterparty_id = null,
        reserved_until = null,
        reserved_at = null,
        reserved_by = null,
        reservation_notes = null
    where asset_id = v_row.asset_id;

    update gestor.business_assets
    set status = 'AVAILABLE', updated_at = timezone('utc', now())
    where id = v_row.asset_id;

    insert into gestor.asset_events (
      organization_id, asset_id, event_type, occurred_at, description, metadata
    ) values (
      v_row.organization_id,
      v_row.asset_id,
      'OTHER',
      timezone('utc', now()),
      'Reserva vencida liberada automaticamente',
      jsonb_build_object(
        'kind', 'INVENTORY_RESERVATION_EXPIRED',
        'counterpartyId', v_row.reserved_counterparty_id,
        'reservedUntil', v_row.reserved_until
      )
    );
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.vehicle_inventory_status(text) from public, anon;
revoke all on function gestor_private.vehicle_asset_status(text) from public, anon;
revoke all on function gestor_private.vehicle_inventory_transition_allowed(text, text) from public, anon;
revoke all on function gestor_private.vehicle_expense_is_preparation(text, text, date, date) from public, anon;
revoke all on function gestor_private.vehicle_margin_basis_points(bigint, bigint) from public, anon;
revoke all on function gestor_private.vehicle_inventory_on_vehicle_insert() from public, anon, authenticated;
revoke all on function gestor_private.vehicle_inventory_on_asset_status() from public, anon, authenticated;
revoke all on function gestor_private.can_read_vehicle_inventory(uuid) from public, anon;
revoke all on function gestor_private.can_write_vehicle_inventory(uuid) from public, anon;
revoke all on function gestor_private.vehicle_photo_path_owner(text) from public, anon;
revoke all on function gestor_private.can_access_vehicle_photo_object(text, text) from public, anon;
revoke all on function gestor_private.assert_vehicle_inventory_writer(uuid) from public, anon, authenticated;
revoke all on function gestor_private.lock_vehicle_inventory(uuid, uuid) from public, anon, authenticated;
revoke all on function gestor_private.expire_vehicle_reservations(date) from public, anon, authenticated;
revoke all on function gestor.command_update_vehicle_inventory_price(jsonb) from public, anon;
revoke all on function gestor.command_reserve_vehicle(jsonb) from public, anon;
revoke all on function gestor.command_release_vehicle_reservation(jsonb) from public, anon;
revoke all on function gestor.command_register_vehicle_photo(jsonb) from public, anon;

-- Funções usadas pela view e pelas políticas precisam de EXECUTE para quem lê.
grant execute on function gestor_private.vehicle_inventory_status(text) to authenticated, service_role;
grant execute on function gestor_private.vehicle_asset_status(text) to authenticated, service_role;
grant execute on function gestor_private.vehicle_inventory_transition_allowed(text, text) to authenticated, service_role;
grant execute on function gestor_private.vehicle_expense_is_preparation(text, text, date, date) to authenticated, service_role;
grant execute on function gestor_private.vehicle_margin_basis_points(bigint, bigint) to authenticated, service_role;
grant execute on function gestor_private.can_read_vehicle_inventory(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_vehicle_inventory(uuid) to authenticated, service_role;
grant execute on function gestor_private.vehicle_photo_path_owner(text) to authenticated, service_role;
grant execute on function gestor_private.can_access_vehicle_photo_object(text, text) to authenticated, service_role;
grant execute on function gestor_private.assert_vehicle_inventory_writer(uuid) to service_role;
grant execute on function gestor_private.lock_vehicle_inventory(uuid, uuid) to service_role;
grant execute on function gestor_private.expire_vehicle_reservations(date) to service_role;
grant execute on function gestor.command_update_vehicle_inventory_price(jsonb) to authenticated, service_role;
grant execute on function gestor.command_reserve_vehicle(jsonb) to authenticated, service_role;
grant execute on function gestor.command_release_vehicle_reservation(jsonb) to authenticated, service_role;
grant execute on function gestor.command_register_vehicle_photo(jsonb) to authenticated, service_role;

commit;

reset search_path;
