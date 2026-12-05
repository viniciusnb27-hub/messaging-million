begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA native Cofre governance. The source databases remain in place; only a
-- small tenant overlay and explicit C-Level access contract live in Supabase.

create table if not exists public.crm_cofre_access_grants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  scope text not null check (scope in ('global', 'tenant')),
  can_lookup boolean not null default true,
  active boolean not null default true,
  granted_by uuid references public.profiles(id) on delete set null,
  reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((scope = 'global' and empresa_id is null) or (scope = 'tenant' and empresa_id is not null))
);

create unique index if not exists crm_cofre_access_global_user_idx
  on public.crm_cofre_access_grants (user_id)
  where scope = 'global' and active;
create unique index if not exists crm_cofre_access_tenant_user_idx
  on public.crm_cofre_access_grants (user_id, empresa_id)
  where scope = 'tenant' and active;

create table if not exists public.crm_cofre_company_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  campaign_cooldown_hours integer not null default 72 check (campaign_cooldown_hours between 1 and 2160),
  whatsapp_enabled boolean not null default true,
  email_enabled boolean not null default true,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (whatsapp_enabled or email_enabled)
);

alter table public.crm_cofre_access_grants enable row level security;
alter table public.crm_cofre_company_settings enable row level security;

revoke all on public.crm_cofre_access_grants from public, anon, authenticated;
revoke all on public.crm_cofre_company_settings from public, anon, authenticated;
grant all on public.crm_cofre_access_grants, public.crm_cofre_company_settings to service_role;

create or replace function private.crm_cofre_can_access(
  p_empresa_id uuid,
  p_user_id uuid default auth.uid()
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and exists (
      select 1 from public.crm_empresa_members membership
      where membership.empresa_id = p_empresa_id
        and membership.user_id = p_user_id
        and membership.active
    )
    and exists (
      select 1 from public.crm_cofre_access_grants access
      where access.user_id = p_user_id
        and access.active
        and access.can_lookup
        and (
          access.scope = 'global'
          or (access.scope = 'tenant' and access.empresa_id = p_empresa_id)
        )
    );
$$;

revoke all on function private.crm_cofre_can_access(uuid, uuid) from public, anon;
grant execute on function private.crm_cofre_can_access(uuid, uuid) to authenticated, service_role;

drop trigger if exists update_crm_cofre_access_grants_updated_at on public.crm_cofre_access_grants;
create trigger update_crm_cofre_access_grants_updated_at
  before update on public.crm_cofre_access_grants
  for each row execute function public.update_updated_at_column();

drop trigger if exists update_crm_cofre_company_settings_updated_at on public.crm_cofre_company_settings;
create trigger update_crm_cofre_company_settings_updated_at
  before update on public.crm_cofre_company_settings
  for each row execute function public.update_updated_at_column();

comment on table public.crm_cofre_access_grants is
  'Explicit EVA Cofre grants. No browser role or mutable client claim grants access.';
comment on table public.crm_cofre_company_settings is
  'Tenant campaign cooldown and channel policy; no source lead records are copied here.';

commit;
