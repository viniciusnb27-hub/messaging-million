-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610010006_asset_module_boundaries.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Permission grants alone must not cross product boundaries. This guard runs
-- for every direct table write and for writes made by authenticated SECURITY
-- DEFINER RPCs, including operations on legacy records.
create or replace function gestor_private.guard_vertical_module_write()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, auth, extensions, pg_temp
as $$
declare
  v_record jsonb;
  v_organization_id uuid;
  v_asset_id uuid;
  v_agreement_id uuid;
  v_asset_type text;
  v_agreement_type text;
  v_schedule_type text;
  v_product_code text;
  v_allowed boolean := true;
begin
  -- Internal service-role work is authorized by its calling service. User
  -- requests retain their JWT claims while entering SECURITY DEFINER RPCs.
  if (auth.jwt() ->> 'role') is distinct from 'authenticated' then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;
  -- The parent row guard authorizes cascaded cleanup before dependent rows are
  -- removed; re-checking a now-deleted parent would incorrectly block it.
  if tg_op = 'DELETE' and pg_trigger_depth() > 1 then
    return old;
  end if;

  if tg_op = 'DELETE' then
    v_record := to_jsonb(old);
  else
    v_record := to_jsonb(new);
  end if;
  v_organization_id := nullif(v_record->>'organization_id', '')::uuid;
  v_asset_id := nullif(v_record->>'asset_id', '')::uuid;
  v_agreement_id := nullif(v_record->>'agreement_id', '')::uuid;
  v_schedule_type := v_record->>'schedule_type';
  v_product_code := v_record->>'product_code';

  if tg_table_name = 'business_assets' then
    case v_record->>'asset_type'
      when 'VEHICLE' then
        v_allowed := gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales')
          or gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
      when 'PROPERTY' then
        v_allowed := gestor_private.tenant_has_module(v_organization_id, 'assets')
          or gestor_private.tenant_has_module(v_organization_id, 'property_leases');
      else
        v_allowed := false;
    end case;
  elsif tg_table_name in ('vehicles', 'properties') then
    select asset_type into v_asset_type
    from gestor.business_assets
    where id = v_asset_id and organization_id = v_organization_id;

    if tg_table_name = 'vehicles' then
      v_allowed := v_asset_type = 'VEHICLE'
        and (
          gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales')
          or gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals')
        );
    else
      v_allowed := v_asset_type = 'PROPERTY'
        and (
          gestor_private.tenant_has_module(v_organization_id, 'assets')
          or gestor_private.tenant_has_module(v_organization_id, 'property_leases')
        );
    end if;
  elsif tg_table_name = 'asset_agreements' then
    select asset_type into v_asset_type
    from gestor.business_assets
    where id = v_asset_id and organization_id = v_organization_id;

    case v_record->>'agreement_type'
      when 'VEHICLE_SALE' then
        v_allowed := v_asset_type = 'VEHICLE'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales');
      when 'VEHICLE_RENTAL' then
        v_allowed := v_asset_type = 'VEHICLE'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
      when 'PROPERTY_LEASE' then
        v_allowed := v_asset_type = 'PROPERTY'
          and gestor_private.tenant_has_module(v_organization_id, 'property_leases');
      else
        v_allowed := false;
    end case;
  elsif tg_table_name in ('vehicle_sales', 'vehicle_rentals', 'property_leases') then
    select agreement_type into v_agreement_type
    from gestor.asset_agreements
    where id = v_agreement_id and organization_id = v_organization_id;

    case tg_table_name
      when 'vehicle_sales' then
        v_allowed := v_agreement_type = 'VEHICLE_SALE'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales');
      when 'vehicle_rentals' then
        v_allowed := v_agreement_type = 'VEHICLE_RENTAL'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
      when 'property_leases' then
        v_allowed := v_agreement_type = 'PROPERTY_LEASE'
          and gestor_private.tenant_has_module(v_organization_id, 'property_leases');
    end case;
  elsif tg_table_name = 'asset_expenses' then
    select asset_type into v_asset_type
    from gestor.business_assets
    where id = v_asset_id and organization_id = v_organization_id;
    v_allowed := v_asset_type is not null
      and gestor_private.tenant_has_module(v_organization_id, 'asset_expenses');
  elsif tg_table_name = 'asset_events' then
    select asset_type into v_asset_type
    from gestor.business_assets
    where id = v_asset_id and organization_id = v_organization_id;

    if v_asset_type = 'VEHICLE' then
      v_allowed := gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales')
        or gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
    elsif v_asset_type = 'PROPERTY' then
      v_allowed := gestor_private.tenant_has_module(v_organization_id, 'assets')
        or gestor_private.tenant_has_module(v_organization_id, 'property_leases');
    else
      v_allowed := false;
    end if;
  elsif tg_table_name = 'receivable_plans' then
    select agreement_type into v_agreement_type
    from gestor.asset_agreements
    where id = v_agreement_id and organization_id = v_organization_id;

    case v_schedule_type
      when 'VEHICLE_SALE' then
        v_allowed := v_agreement_type = 'VEHICLE_SALE'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales');
      when 'VEHICLE_RENT' then
        v_allowed := v_agreement_type = 'VEHICLE_RENTAL'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
      when 'PROPERTY_RENT' then
        v_allowed := v_agreement_type = 'PROPERTY_LEASE'
          and gestor_private.tenant_has_module(v_organization_id, 'property_leases');
      else
        v_allowed := false;
    end case;
  elsif tg_table_name = 'receivable_installments' then
    select p.schedule_type, a.agreement_type
      into v_schedule_type, v_agreement_type
    from gestor.receivable_plans p
    join gestor.asset_agreements a
      on a.id = p.agreement_id and a.organization_id = p.organization_id
    where p.id = nullif(v_record->>'receivable_plan_id', '')::uuid
      and p.organization_id = v_organization_id;

    case v_schedule_type
      when 'VEHICLE_SALE' then
        v_allowed := v_agreement_type = 'VEHICLE_SALE'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales');
      when 'VEHICLE_RENT' then
        v_allowed := v_agreement_type = 'VEHICLE_RENTAL'
          and gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
      when 'PROPERTY_RENT' then
        v_allowed := v_agreement_type = 'PROPERTY_LEASE'
          and gestor_private.tenant_has_module(v_organization_id, 'property_leases');
      else
        v_allowed := false;
    end case;
  elsif tg_table_name = 'invoice_items' then
    case v_product_code
      when 'VEHICLE_SALE' then
        v_allowed := gestor_private.tenant_has_module(v_organization_id, 'vehicle_sales');
      when 'VEHICLE_RENT' then
        v_allowed := gestor_private.tenant_has_module(v_organization_id, 'vehicle_rentals');
      when 'PROPERTY_RENT' then
        v_allowed := gestor_private.tenant_has_module(v_organization_id, 'property_leases');
      else
        v_allowed := true;
    end case;
  end if;

  if not v_allowed then
    raise exception 'Tenant vertical module is not enabled for this operation'
      using errcode = '42501';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

-- Apply the write guard to every mutable row, including status-only updates.
do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'business_assets',
    'vehicles',
    'properties',
    'asset_agreements',
    'vehicle_sales',
    'vehicle_rentals',
    'property_leases',
    'asset_expenses',
    'asset_events',
    'receivable_plans',
    'receivable_installments',
    'invoice_items'
  ]
  loop
    execute format('drop trigger if exists %I_vertical_module_guard on gestor.%I', table_name, table_name);
    execute format(
      'create trigger %I_vertical_module_guard before insert or update or delete on gestor.%I for each row execute function gestor_private.guard_vertical_module_write()',
      table_name,
      table_name
    );
  end loop;
end;
$$;

-- Restrictive policies preserve each table's existing permission checks while
-- hiding rows for vertical products not entitled to the tenant.
create policy business_assets_vertical_module_scope
on gestor.business_assets as restrictive
for all to authenticated
using (
  (asset_type = 'VEHICLE' and (
    gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    or gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
  ))
  or
  (asset_type = 'PROPERTY' and (
    gestor_private.tenant_has_module(organization_id, 'assets')
    or gestor_private.tenant_has_module(organization_id, 'property_leases')
  ))
)
with check (
  (asset_type = 'VEHICLE' and (
    gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    or gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
  ))
  or
  (asset_type = 'PROPERTY' and (
    gestor_private.tenant_has_module(organization_id, 'assets')
    or gestor_private.tenant_has_module(organization_id, 'property_leases')
  ))
);

create policy vehicles_vertical_module_scope
on gestor.vehicles as restrictive
for all to authenticated
using (
  exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = vehicles.organization_id
      and a.asset_type = 'VEHICLE'
      and (
        gestor_private.tenant_has_module(a.organization_id, 'vehicle_sales')
        or gestor_private.tenant_has_module(a.organization_id, 'vehicle_rentals')
      )
  )
)
with check (
  exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = vehicles.organization_id
      and a.asset_type = 'VEHICLE'
      and (
        gestor_private.tenant_has_module(a.organization_id, 'vehicle_sales')
        or gestor_private.tenant_has_module(a.organization_id, 'vehicle_rentals')
      )
  )
);

create policy properties_vertical_module_scope
on gestor.properties as restrictive
for all to authenticated
using (
  exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = properties.organization_id
      and a.asset_type = 'PROPERTY'
      and (
        gestor_private.tenant_has_module(a.organization_id, 'assets')
        or gestor_private.tenant_has_module(a.organization_id, 'property_leases')
      )
  )
)
with check (
  exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = properties.organization_id
      and a.asset_type = 'PROPERTY'
      and (
        gestor_private.tenant_has_module(a.organization_id, 'assets')
        or gestor_private.tenant_has_module(a.organization_id, 'property_leases')
      )
  )
);

create policy asset_agreements_vertical_module_scope
on gestor.asset_agreements as restrictive
for all to authenticated
using (
  case agreement_type
    when 'VEHICLE_SALE' then gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    when 'VEHICLE_RENTAL' then gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
    when 'PROPERTY_LEASE' then gestor_private.tenant_has_module(organization_id, 'property_leases')
    else false
  end
)
with check (
  case agreement_type
    when 'VEHICLE_SALE' then gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    when 'VEHICLE_RENTAL' then gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
    when 'PROPERTY_LEASE' then gestor_private.tenant_has_module(organization_id, 'property_leases')
    else false
  end
);

create policy vehicle_sales_vertical_module_scope
on gestor.vehicle_sales as restrictive
for all to authenticated
using (
  exists (
    select 1 from gestor.asset_agreements a
    where a.id = agreement_id and a.organization_id = vehicle_sales.organization_id
      and a.agreement_type = 'VEHICLE_SALE'
      and gestor_private.tenant_has_module(a.organization_id, 'vehicle_sales')
  )
)
with check (
  exists (
    select 1 from gestor.asset_agreements a
    where a.id = agreement_id and a.organization_id = vehicle_sales.organization_id
      and a.agreement_type = 'VEHICLE_SALE'
      and gestor_private.tenant_has_module(a.organization_id, 'vehicle_sales')
  )
);

create policy property_leases_vertical_module_scope
on gestor.property_leases as restrictive
for all to authenticated
using (
  exists (
    select 1 from gestor.asset_agreements a
    where a.id = agreement_id and a.organization_id = property_leases.organization_id
      and a.agreement_type = 'PROPERTY_LEASE'
      and gestor_private.tenant_has_module(a.organization_id, 'property_leases')
  )
)
with check (
  exists (
    select 1 from gestor.asset_agreements a
    where a.id = agreement_id and a.organization_id = property_leases.organization_id
      and a.agreement_type = 'PROPERTY_LEASE'
      and gestor_private.tenant_has_module(a.organization_id, 'property_leases')
  )
);

create policy vehicle_rentals_vertical_module_scope
on gestor.vehicle_rentals as restrictive
for all to authenticated
using (
  exists (
    select 1 from gestor.asset_agreements a
    where a.id = agreement_id and a.organization_id = vehicle_rentals.organization_id
      and a.agreement_type = 'VEHICLE_RENTAL'
      and gestor_private.tenant_has_module(a.organization_id, 'vehicle_rentals')
  )
)
with check (
  exists (
    select 1 from gestor.asset_agreements a
    where a.id = agreement_id and a.organization_id = vehicle_rentals.organization_id
      and a.agreement_type = 'VEHICLE_RENTAL'
      and gestor_private.tenant_has_module(a.organization_id, 'vehicle_rentals')
  )
);

create policy asset_expenses_vertical_module_scope
on gestor.asset_expenses as restrictive
for all to authenticated
using (
  gestor_private.tenant_has_module(organization_id, 'asset_expenses')
  and exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = asset_expenses.organization_id
  )
)
with check (
  gestor_private.tenant_has_module(organization_id, 'asset_expenses')
  and exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = asset_expenses.organization_id
  )
);

create policy asset_events_vertical_module_scope
on gestor.asset_events as restrictive
for all to authenticated
using (
  exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = asset_events.organization_id
      and (
        (a.asset_type = 'VEHICLE' and (
          gestor_private.tenant_has_module(a.organization_id, 'vehicle_sales')
          or gestor_private.tenant_has_module(a.organization_id, 'vehicle_rentals')
        ))
        or
        (a.asset_type = 'PROPERTY' and (
          gestor_private.tenant_has_module(a.organization_id, 'assets')
          or gestor_private.tenant_has_module(a.organization_id, 'property_leases')
        ))
      )
  )
)
with check (
  exists (
    select 1 from gestor.business_assets a
    where a.id = asset_id and a.organization_id = asset_events.organization_id
      and (
        (a.asset_type = 'VEHICLE' and (
          gestor_private.tenant_has_module(a.organization_id, 'vehicle_sales')
          or gestor_private.tenant_has_module(a.organization_id, 'vehicle_rentals')
        ))
        or
        (a.asset_type = 'PROPERTY' and (
          gestor_private.tenant_has_module(a.organization_id, 'assets')
          or gestor_private.tenant_has_module(a.organization_id, 'property_leases')
        ))
      )
  )
);

create policy receivable_plans_vertical_module_scope
on gestor.receivable_plans as restrictive
for all to authenticated
using (
  case schedule_type
    when 'VEHICLE_SALE' then gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    when 'VEHICLE_RENT' then gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
    when 'PROPERTY_RENT' then gestor_private.tenant_has_module(organization_id, 'property_leases')
    else false
  end
)
with check (
  case schedule_type
    when 'VEHICLE_SALE' then gestor_private.tenant_has_module(organization_id, 'vehicle_sales')
    when 'VEHICLE_RENT' then gestor_private.tenant_has_module(organization_id, 'vehicle_rentals')
    when 'PROPERTY_RENT' then gestor_private.tenant_has_module(organization_id, 'property_leases')
    else false
  end
);

create policy receivable_installments_vertical_module_scope
on gestor.receivable_installments as restrictive
for all to authenticated
using (
  exists (
    select 1 from gestor.receivable_plans p
    where p.id = receivable_plan_id and p.organization_id = receivable_installments.organization_id
  )
)
with check (
  exists (
    select 1 from gestor.receivable_plans p
    where p.id = receivable_plan_id and p.organization_id = receivable_installments.organization_id
  )
);

commit;

reset search_path;
