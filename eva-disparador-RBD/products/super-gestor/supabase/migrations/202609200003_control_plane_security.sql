begin;

create or replace function app.is_platform_member(required_roles text[] default null)
returns boolean
language sql
stable
security definer
set search_path = public, auth
as $$
  select exists (
    select 1
    from public.platform_members pm
    where pm.profile_id = auth.uid()
      and pm.status = 'ACTIVE'
      and (required_roles is null or pm.role = any(required_roles))
  );
$$;

create or replace function app.tenant_has_module(
  target_organization_id uuid,
  target_module_code text
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.tenant_module_entitlements e
    where e.organization_id = target_organization_id
      and e.module_code = target_module_code
      and e.enabled
  );
$$;

create or replace function app.tenant_feature_enabled(
  target_organization_id uuid,
  target_flag_key text
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((
    select f.enabled
    from public.tenant_feature_flags f
    where f.organization_id = target_organization_id
      and f.flag_key = target_flag_key
  ), false);
$$;

grant execute on function app.is_platform_member(text[]) to authenticated, service_role;
grant execute on function app.tenant_has_module(uuid, text) to authenticated, service_role;
grant execute on function app.tenant_feature_enabled(uuid, text) to authenticated, service_role;

alter table public.platform_modules enable row level security;
alter table public.platform_plans enable row level security;
alter table public.platform_plan_modules enable row level security;
alter table public.vertical_templates enable row level security;
alter table public.platform_tenants enable row level security;
alter table public.platform_tenant_subscriptions enable row level security;
alter table public.tenant_module_entitlements enable row level security;
alter table public.tenant_branding enable row level security;
alter table public.tenant_domains enable row level security;
alter table public.tenant_feature_flags enable row level security;
alter table public.tenant_business_configs enable row level security;
alter table public.tenant_provisioning_runs enable row level security;
alter table public.platform_members enable row level security;
alter table public.platform_support_sessions enable row level security;
alter table public.platform_usage_daily enable row level security;

create policy platform_catalog_authenticated_read
on public.platform_modules for select to authenticated using (true);
create policy platform_plans_authenticated_read
on public.platform_plans for select to authenticated using (status = 'ACTIVE' or app.is_platform_member(null));
create policy platform_plan_modules_authenticated_read
on public.platform_plan_modules for select to authenticated using (true);
create policy vertical_templates_platform_read
on public.vertical_templates for select to authenticated using (status = 'ACTIVE' or app.is_platform_member(null));

create policy platform_tenants_platform_all
on public.platform_tenants for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

create policy platform_tenants_tenant_read
on public.platform_tenants for select to authenticated
using (app.is_active_member(organization_id));

create policy platform_subscriptions_platform_all
on public.platform_tenant_subscriptions for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

create policy platform_subscriptions_tenant_read
on public.platform_tenant_subscriptions for select to authenticated
using (
  exists (
    select 1 from public.platform_tenants t
    where t.id = tenant_id and app.is_active_member(t.organization_id)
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
      'create policy %I_tenant_read on public.%I for select to authenticated using (app.is_active_member(organization_id) or app.is_platform_member(null))',
      table_name, table_name
    );
    execute format(
      'create policy %I_platform_write on public.%I for all to authenticated using (app.is_platform_member(array[''PLATFORM_OWNER'',''PLATFORM_ADMIN''])) with check (app.is_platform_member(array[''PLATFORM_OWNER'',''PLATFORM_ADMIN'']))',
      table_name, table_name
    );
  end loop;
end;
$$;

create policy provisioning_platform_all
on public.tenant_provisioning_runs for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

create policy platform_members_self_read
on public.platform_members for select to authenticated
using (profile_id = auth.uid() or app.is_platform_member(array['PLATFORM_OWNER']));

create policy platform_members_owner_write
on public.platform_members for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER']))
with check (app.is_platform_member(array['PLATFORM_OWNER']));

create policy support_sessions_platform_read
on public.platform_support_sessions for select to authenticated
using (
  app.is_platform_member(null)
  or exists (
    select 1 from public.platform_tenants t
    where t.id = tenant_id and app.is_active_member(t.organization_id)
  )
);

create policy support_sessions_platform_create
on public.platform_support_sessions for insert to authenticated
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT']));

commit;
