begin;

create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  legal_name text not null,
  trade_name text not null,
  slug citext not null unique,
  tax_id_hash text,
  tax_id_last4 text,
  encrypted_legal_data text,
  timezone text not null default 'America/Sao_Paulo',
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'SUSPENDED', 'ARCHIVED')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table public.units (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  name text not null,
  code citext not null,
  timezone text not null default 'America/Sao_Paulo',
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  display_name text,
  phone_masked text,
  avatar_path text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INVITED', 'BLOCKED', 'INACTIVE')),
  mfa_required boolean not null default false,
  last_seen_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table public.organization_memberships (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  profile_id uuid not null references public.profiles(id),
  default_unit_id uuid references public.units(id),
  employee_code text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INVITED', 'SUSPENDED', 'ENDED')),
  joined_at timestamptz not null default timezone('utc', now()),
  ended_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, profile_id)
);

create table public.roles (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references public.organizations(id),
  code citext not null,
  name text not null,
  description text,
  is_system boolean not null default false,
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table public.permissions (
  id uuid primary key default gen_random_uuid(),
  code citext not null unique,
  description text not null
);

create table public.role_permissions (
  role_id uuid not null references public.roles(id) on delete cascade,
  permission_id uuid not null references public.permissions(id) on delete cascade,
  primary key (role_id, permission_id)
);

create table public.membership_roles (
  membership_id uuid not null references public.organization_memberships(id) on delete cascade,
  role_id uuid not null references public.roles(id) on delete cascade,
  primary key (membership_id, role_id)
);

create table public.number_sequences (
  organization_id uuid not null references public.organizations(id),
  sequence_code citext not null,
  prefix text not null default '',
  current_value bigint not null default 0,
  padding integer not null default 6 check (padding between 1 and 20),
  updated_at timestamptz not null default timezone('utc', now()),
  primary key (organization_id, sequence_code)
);

create index organization_memberships_profile_idx
  on public.organization_memberships(profile_id, status);
create index membership_roles_role_idx on public.membership_roles(role_id);

create trigger organizations_touch_updated_at
before update on public.organizations
for each row execute function app.touch_updated_at();

create trigger units_touch_updated_at
before update on public.units
for each row execute function app.touch_updated_at();

create trigger profiles_touch_updated_at
before update on public.profiles
for each row execute function app.touch_updated_at();

create trigger memberships_touch_updated_at
before update on public.organization_memberships
for each row execute function app.touch_updated_at();

commit;
