create table if not exists public.eva_identity_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  legacy_central_user_id uuid unique,
  display_name text,
  email text not null,
  phone text,
  cpf_digits text,
  cnpj_digits text,
  login_name text,
  eva_role text not null default 'client' check (
    eva_role in (
      'master', 'c_level', 'admin', 'sales_manager', 'franchise_manager',
      'supervisor', 'seller', 'reseller', 'client', 'operator'
    )
  ),
  status text not null default 'active' check (status in ('active', 'suspended', 'pending_reset')),
  identity_source text not null default 'supabase',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint eva_identity_profiles_email_check check (position('@' in email) > 1),
  constraint eva_identity_profiles_cpf_check check (cpf_digits is null or cpf_digits ~ '^[0-9]{11}$'),
  constraint eva_identity_profiles_cnpj_check check (cnpj_digits is null or cnpj_digits ~ '^[0-9]{14}$')
);

create unique index if not exists eva_identity_profiles_email_key
  on public.eva_identity_profiles (lower(email));
create unique index if not exists eva_identity_profiles_cpf_key
  on public.eva_identity_profiles (cpf_digits)
  where cpf_digits is not null;

create table if not exists public.eva_legacy_identities (
  legacy_central_user_id uuid primary key,
  email text not null,
  display_name text,
  legacy_role text not null,
  legacy_status text not null,
  auth_user_id uuid references auth.users(id) on delete set null,
  migration_state text not null check (
    migration_state in ('linked', 'pending_reset', 'suspended', 'ignored_test')
  ),
  migrated_at timestamptz not null default now(),
  source_snapshot_at timestamptz not null default now()
);

create table if not exists public.eva_products (
  id text primary key,
  name text not null,
  description text not null default '',
  url text not null,
  status text not null default 'active' check (status in ('active', 'hidden', 'disabled')),
  icon text not null default 'box',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.eva_product_access (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  product_id text not null references public.eva_products(id) on delete cascade,
  organization_id text not null default 'platform',
  access_level text not null default 'read' check (access_level in ('read', 'write', 'admin')),
  modules jsonb not null default '{}'::jsonb,
  constraints jsonb not null default '{}'::jsonb,
  status text not null default 'active' check (status in ('active', 'suspended')),
  legacy_source text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, product_id, organization_id)
);

create index if not exists eva_product_access_user_idx
  on public.eva_product_access (user_id, status, product_id);
create index if not exists eva_product_access_org_idx
  on public.eva_product_access (organization_id, status, product_id);

create table if not exists public.eva_auth_login_attempts (
  id bigint generated always as identity primary key,
  attempt_key text not null,
  successful boolean not null default false,
  attempted_at timestamptz not null default now()
);

create index if not exists eva_auth_login_attempts_lookup_idx
  on public.eva_auth_login_attempts (attempt_key, attempted_at desc);

create or replace function private.eva_touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists eva_identity_profiles_touch on public.eva_identity_profiles;
create trigger eva_identity_profiles_touch
before update on public.eva_identity_profiles
for each row execute function private.eva_touch_updated_at();

drop trigger if exists eva_products_touch on public.eva_products;
create trigger eva_products_touch
before update on public.eva_products
for each row execute function private.eva_touch_updated_at();

drop trigger if exists eva_product_access_touch on public.eva_product_access;
create trigger eva_product_access_touch
before update on public.eva_product_access
for each row execute function private.eva_touch_updated_at();

alter table public.eva_identity_profiles enable row level security;
alter table public.eva_legacy_identities enable row level security;
alter table public.eva_products enable row level security;
alter table public.eva_product_access enable row level security;
alter table public.eva_auth_login_attempts enable row level security;

drop policy if exists eva_identity_profiles_self_select on public.eva_identity_profiles;
create policy eva_identity_profiles_self_select
on public.eva_identity_profiles for select
to authenticated
using ((select auth.uid()) = user_id or private.crm_can_view_all_accounts());

drop policy if exists eva_legacy_identities_platform_select on public.eva_legacy_identities;
create policy eva_legacy_identities_platform_select
on public.eva_legacy_identities for select
to authenticated
using (private.crm_can_view_all_accounts());

drop policy if exists eva_products_authenticated_select on public.eva_products;
create policy eva_products_authenticated_select
on public.eva_products for select
to authenticated
using (status = 'active' or private.crm_can_view_all_accounts());

drop policy if exists eva_product_access_self_select on public.eva_product_access;
create policy eva_product_access_self_select
on public.eva_product_access for select
to authenticated
using ((select auth.uid()) = user_id or private.crm_can_view_all_accounts());

grant select on public.eva_identity_profiles to authenticated;
grant select on public.eva_legacy_identities to authenticated;
grant select on public.eva_products to authenticated;
grant select on public.eva_product_access to authenticated;
revoke all on public.eva_auth_login_attempts from anon, authenticated;

create or replace view public.eva_my_products
with (security_invoker = true)
as
select
  access.user_id,
  products.id as product_id,
  products.name,
  products.url,
  products.icon,
  access.organization_id,
  access.access_level,
  access.modules,
  access.constraints
from public.eva_product_access access
join public.eva_products products on products.id = access.product_id
where access.status = 'active' and products.status = 'active';

grant select on public.eva_my_products to authenticated;
