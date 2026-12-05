-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200003_control_plane_security.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace function gestor_private.is_platform_member(required_roles text[] default null)
returns boolean
language sql
stable
security definer
set search_path = gestor, auth, extensions
as $$
  select exists (
    select 1
    from gestor.platform_members pm
    where pm.profile_id = auth.uid()
      and pm.status = 'ACTIVE'
      and (required_roles is null or pm.role = any(required_roles))
  );
$$;

create or replace function gestor_private.tenant_has_module(
  target_organization_id uuid,
  target_module_code text
)
returns boolean
language sql
stable
security definer
set search_path = gestor, extensions
as $$
  select exists (
    select 1
    from gestor.tenant_module_entitlements e
    where e.organization_id = target_organization_id
      and e.module_code = target_module_code
      and e.enabled
  );
$$;

create or replace function gestor_private.tenant_feature_enabled(
  target_organization_id uuid,
  target_flag_key text
)
returns boolean
language sql
stable
security definer
set search_path = gestor, extensions
as $$
  select coalesce((
    select f.enabled
    from gestor.tenant_feature_flags f
    where f.organization_id = target_organization_id
      and f.flag_key = target_flag_key
  ), false);
$$;

grant execute on function gestor_private.is_platform_member(text[]) to authenticated, service_role;
grant execute on function gestor_private.tenant_has_module(uuid, text) to authenticated, service_role;
grant execute on function gestor_private.tenant_feature_enabled(uuid, text) to authenticated, service_role;

alter table gestor.platform_modules enable row level security;
alter table gestor.platform_plans enable row level security;
alter table gestor.platform_plan_modules enable row level security;
alter table gestor.vertical_templates enable row level security;
alter table gestor.platform_tenants enable row level security;
alter table gestor.platform_tenant_subscriptions enable row level security;
alter table gestor.tenant_module_entitlements enable row level security;
alter table gestor.tenant_branding enable row level security;
alter table gestor.tenant_domains enable row level security;
alter table gestor.tenant_feature_flags enable row level security;
alter table gestor.tenant_business_configs enable row level security;
alter table gestor.tenant_provisioning_runs enable row level security;
alter table gestor.platform_members enable row level security;
alter table gestor.platform_support_sessions enable row level security;
alter table gestor.platform_usage_daily enable row level security;

create policy platform_catalog_authenticated_read
on gestor.platform_modules for select to authenticated using (true);
create policy platform_plans_authenticated_read
on gestor.platform_plans for select to authenticated using (status = 'ACTIVE' or gestor_private.is_platform_member(null));
create policy platform_plan_modules_authenticated_read
on gestor.platform_plan_modules for select to authenticated using (true);
create policy vertical_templates_platform_read
on gestor.vertical_templates for select to authenticated using (status = 'ACTIVE' or gestor_private.is_platform_member(null));

create policy platform_tenants_platform_all
on gestor.platform_tenants for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

create policy platform_tenants_tenant_read
on gestor.platform_tenants for select to authenticated
using (gestor_private.is_active_member(organization_id));

create policy platform_subscriptions_platform_all
on gestor.platform_tenant_subscriptions for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

create policy platform_subscriptions_tenant_read
on gestor.platform_tenant_subscriptions for select to authenticated
using (
  exists (
    select 1 from gestor.platform_tenants t
    where t.id = tenant_id and gestor_private.is_active_member(t.organization_id)
  )
);

do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'tenant_module_entitlements',
    'tenant_branding',
    'tenant_domains',
    'tenant_feature_flags',
    'tenant_business_configs',
    'platform_usage_daily'
  ]
  loop
    execute format(
      'create policy %I_tenant_read on gestor.%I for select to authenticated using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null))',
      table_name, table_name
    );
    execute format(
      'create policy %I_platform_write on gestor.%I for all to authenticated using (gestor_private.is_platform_member(array[''PLATFORM_OWNER'',''PLATFORM_ADMIN''])) with check (gestor_private.is_platform_member(array[''PLATFORM_OWNER'',''PLATFORM_ADMIN'']))',
      table_name, table_name
    );
  end loop;
end;
$$;

create policy provisioning_platform_all
on gestor.tenant_provisioning_runs for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

create policy platform_members_self_read
on gestor.platform_members for select to authenticated
using (profile_id = auth.uid() or gestor_private.is_platform_member(array['PLATFORM_OWNER']));

create policy platform_members_owner_write
on gestor.platform_members for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER']))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER']));

create policy support_sessions_platform_read
on gestor.platform_support_sessions for select to authenticated
using (
  gestor_private.is_platform_member(null)
  or exists (
    select 1 from gestor.platform_tenants t
    where t.id = tenant_id and gestor_private.is_active_member(t.organization_id)
  )
);

create policy support_sessions_platform_create
on gestor.platform_support_sessions for insert to authenticated
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT']));

commit;

reset search_path;
