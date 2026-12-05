-- Separate the historical EVA application/SSO registry from the EVA OS business-product authority.
--
-- Historical public.eva_products (id text, url, icon) represents applications/SSO destinations.
-- PR156 public.eva_products (id uuid, code, lifecycle flags) represents Yatta business products.
-- PostgreSQL keeps FK/view/policy dependencies attached to the same relation OID when a table is renamed,
-- so this preserves existing eva_product_access / eva_my_products behavior without copying or deleting data.

begin;

do $$
declare
  v_id_type text;
  v_has_code boolean;
begin
  if to_regclass('public.eva_applications') is not null then
    -- Idempotent replay is allowed only when the new application authority already exists.
    if to_regclass('public.eva_products') is not null then
      select exists(
        select 1 from information_schema.columns
        where table_schema='public' and table_name='eva_products' and column_name='code'
      ) into v_has_code;
      if not v_has_code then
        raise exception 'eva_products exists but is neither the separated business-product registry nor safely renameable'
          using errcode='55000';
      end if;
    end if;
    return;
  end if;

  if to_regclass('public.eva_products') is null then
    raise exception 'Historical EVA application registry public.eva_products is missing'
      using errcode='55000';
  end if;

  select data_type into v_id_type
  from information_schema.columns
  where table_schema='public' and table_name='eva_products' and column_name='id';

  select exists(
    select 1 from information_schema.columns
    where table_schema='public' and table_name='eva_products' and column_name='code'
  ) into v_has_code;

  if v_id_type <> 'text' or v_has_code then
    raise exception 'Unexpected historical eva_products shape: expected application registry id=text and no code column'
      using errcode='55000';
  end if;

  alter table public.eva_products rename to eva_applications;
end $$;

comment on table public.eva_applications is
  'Historical EVA application/SSO destination registry. Business products are governed separately by public.eva_products after PR156.';

-- Make the semantic split explicit to new code while preserving the historical view and access table.
create or replace view public.eva_application_catalog
with (security_invoker=true)
as
select id, name, description, url, status, icon, created_at, updated_at
from public.eva_applications;

grant select on public.eva_application_catalog to authenticated;

commit;