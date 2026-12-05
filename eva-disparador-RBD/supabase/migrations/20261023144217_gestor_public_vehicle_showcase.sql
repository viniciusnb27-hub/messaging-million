-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610180001_public_vehicle_showcase.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Vitrine pública de veículos (site do lojista, ex.: celomarautomoveis.com).
--
-- Lista, para um tenant identificado pelo slug, só os veículos com status de
-- estoque DISPONIVEL e preço anunciado definido. Expõe apenas dados de
-- anúncio: id público, marca, modelo, versão, anos, cor, combustível, km,
-- preço anunciado e o caminho da foto de capa no bucket privado
-- vehicle-photos (a Edge Function public-showcase troca o caminho por uma URL
-- assinada curta).
--
-- Nunca expõe placa (nem mascarada), Renavam, chassi, dado cifrado, custos,
-- margem, preço mínimo, reserva ou qualquer dado de cliente.
--
-- Respeita módulos: só tenants ativos (TRIAL/ACTIVE) de organizações ativas
-- com o módulo vehicle_sales habilitado. Execução só pelo service_role (a
-- entrada pública é a Edge Function, que aplica cache, CORS e assina as fotos).
-- SECURITY INVOKER: quem chama é o service_role, que já lê as tabelas; anon e
-- authenticated não têm EXECUTE, então a função não abre nada a mais.

create or replace function gestor.public_vehicle_showcase(
  tenant_slug text,
  max_items integer default 120
)
returns table (
  public_id uuid,
  make text,
  model text,
  version text,
  manufacture_year integer,
  model_year integer,
  color text,
  fuel text,
  mileage integer,
  listed_price_cents bigint,
  cover_photo_path text
)
language sql
stable
security invoker
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
  with tenant as (
    select o.id as organization_id
    from gestor.platform_tenants t
    join gestor.organizations o on o.id = t.organization_id
    where t.slug = nullif(btrim(tenant_slug), '')::citext
      and t.status in ('TRIAL', 'ACTIVE')
      and o.status = 'ACTIVE'
      and gestor_private.tenant_has_module(o.id, 'vehicle_sales')
    limit 1
  )
  select
    a.id as public_id,
    v.make,
    v.model,
    nullif(btrim(v.trim), '') as version,
    v.manufacture_year,
    v.model_year,
    nullif(btrim(v.color), '') as color,
    nullif(btrim(v.fuel), '') as fuel,
    v.mileage,
    inv.listed_price_cents,
    (
      select p.object_path
      from gestor.vehicle_photos p
      where p.asset_id = a.id
        and p.organization_id = a.organization_id
        and p.bucket = 'gestor-vehicle-photos'
        and p.status = 'ACTIVE'
      order by p.is_cover desc, p.sort_order, p.created_at
      limit 1
    ) as cover_photo_path
  from tenant tn
  join gestor.business_assets a
    on a.organization_id = tn.organization_id
   and a.asset_type = 'VEHICLE'
  join gestor.vehicles v
    on v.asset_id = a.id
   and v.organization_id = a.organization_id
  join gestor.vehicle_inventory inv
    on inv.asset_id = a.id
   and inv.organization_id = a.organization_id
  where gestor_private.vehicle_inventory_status(a.status) = 'DISPONIVEL'
    and inv.listed_price_cents is not null
    and inv.listed_price_cents > 0
  order by inv.stock_entry_date desc, a.created_at desc, a.id
  limit greatest(1, least(coalesce(max_items, 120), 500));
$$;

comment on function gestor.public_vehicle_showcase(text, integer) is
  'Vitrine pública: veículos DISPONIVEL com preço anunciado, sem placa, Renavam, chassi, custos, margem, preço mínimo, reserva ou cliente. Só service_role (Edge Function public-showcase).';

revoke all on function gestor.public_vehicle_showcase(text, integer) from public, anon, authenticated;
grant execute on function gestor.public_vehicle_showcase(text, integer) to service_role;

commit;

reset search_path;
