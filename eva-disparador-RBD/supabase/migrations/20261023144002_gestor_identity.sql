-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190002_identity.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table gestor.organizations (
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

create table gestor.units (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  name text not null,
  code citext not null,
  timezone text not null default 'America/Sao_Paulo',
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table gestor.profiles (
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

create table gestor.organization_memberships (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  profile_id uuid not null references gestor.profiles(id),
  default_unit_id uuid references gestor.units(id),
  employee_code text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INVITED', 'SUSPENDED', 'ENDED')),
  joined_at timestamptz not null default timezone('utc', now()),
  ended_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, profile_id)
);

create table gestor.roles (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  code citext not null,
  name text not null,
  description text,
  is_system boolean not null default false,
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table gestor.permissions (
  id uuid primary key default gen_random_uuid(),
  code citext not null unique,
  description text not null
);

create table gestor.role_permissions (
  role_id uuid not null references gestor.roles(id) on delete cascade,
  permission_id uuid not null references gestor.permissions(id) on delete cascade,
  primary key (role_id, permission_id)
);

create table gestor.membership_roles (
  membership_id uuid not null references gestor.organization_memberships(id) on delete cascade,
  role_id uuid not null references gestor.roles(id) on delete cascade,
  primary key (membership_id, role_id)
);

create table gestor.number_sequences (
  organization_id uuid not null references gestor.organizations(id),
  sequence_code citext not null,
  prefix text not null default '',
  current_value bigint not null default 0,
  padding integer not null default 6 check (padding between 1 and 20),
  updated_at timestamptz not null default timezone('utc', now()),
  primary key (organization_id, sequence_code)
);

create index organization_memberships_profile_idx
  on gestor.organization_memberships(profile_id, status);
create index membership_roles_role_idx on gestor.membership_roles(role_id);

create trigger organizations_touch_updated_at
before update on gestor.organizations
for each row execute function gestor_private.touch_updated_at();

create trigger units_touch_updated_at
before update on gestor.units
for each row execute function gestor_private.touch_updated_at();

create trigger profiles_touch_updated_at
before update on gestor.profiles
for each row execute function gestor_private.touch_updated_at();

create trigger memberships_touch_updated_at
before update on gestor.organization_memberships
for each row execute function gestor_private.touch_updated_at();

commit;

reset search_path;
