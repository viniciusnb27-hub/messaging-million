-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200001_yatta_control_plane.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table gestor.platform_modules (
  code citext primary key,
  name text not null,
  category text not null check (category in ('CORE','VERTICAL','INTEGRATION','PORTAL','PLATFORM')),
  description text,
  dependencies text[] not null default '{}',
  status text not null default 'ACTIVE' check (status in ('ACTIVE','DEPRECATED','RETIRED')),
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.platform_plans (
  id uuid primary key default gen_random_uuid(),
  code citext not null unique,
  name text not null,
  description text,
  billing_cycle text not null check (billing_cycle in ('MONTHLY','ANNUAL','CUSTOM')),
  base_price_cents bigint check (base_price_cents is null or base_price_cents >= 0),
  currency char(3) not null default 'BRL',
  max_units integer,
  max_users integer,
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.platform_plan_modules (
  plan_id uuid not null references gestor.platform_plans(id) on delete cascade,
  module_code citext not null references gestor.platform_modules(code),
  included boolean not null default true,
  limits jsonb not null default '{}'::jsonb,
  primary key (plan_id, module_code)
);

create table gestor.vertical_templates (
  id uuid primary key default gen_random_uuid(),
  code citext not null,
  version integer not null check (version > 0),
  name text not null,
  description text,
  configuration jsonb not null,
  checksum text,
  status text not null default 'DRAFT' check (status in ('DRAFT','ACTIVE','RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (code, version)
);

create table gestor.platform_tenants (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null unique references gestor.organizations(id),
  slug citext not null unique,
  plan_id uuid references gestor.platform_plans(id),
  vertical_template_id uuid references gestor.vertical_templates(id),
  status text not null default 'TRIAL'
    check (status in ('PROVISIONING','TRIAL','ACTIVE','SUSPENDED','CANCELLED','FAILED')),
  locale text not null default 'pt-BR',
  currency char(3) not null default 'BRL',
  trial_ends_at date,
  production_enabled boolean not null default false,
  production_block_reason text,
  provisioned_at timestamptz,
  suspended_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.platform_tenant_subscriptions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references gestor.platform_tenants(id),
  plan_id uuid not null references gestor.platform_plans(id),
  status text not null default 'TRIAL'
    check (status in ('TRIAL','ACTIVE','PAST_DUE','SUSPENDED','CANCELLED')),
  starts_at date not null,
  ends_at date,
  trial_ends_at date,
  billing_cycle text not null check (billing_cycle in ('MONTHLY','ANNUAL','CUSTOM')),
  price_cents bigint check (price_cents is null or price_cents >= 0),
  external_billing_reference text,
  snapshot jsonb not null,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index platform_tenant_subscription_unique
  on gestor.platform_tenant_subscriptions(tenant_id, plan_id, starts_at);

create table gestor.tenant_module_entitlements (
  tenant_id uuid not null references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  module_code citext not null references gestor.platform_modules(code),
  enabled boolean not null default true,
  source text not null check (source in ('PLAN','TEMPLATE','OVERRIDE','TRIAL')),
  limits jsonb not null default '{}'::jsonb,
  configuration jsonb not null default '{}'::jsonb,
  enabled_at timestamptz not null default timezone('utc', now()),
  disabled_at timestamptz,
  primary key (tenant_id, module_code)
);

create table gestor.tenant_branding (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null unique references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null unique references gestor.organizations(id),
  product_name text not null default 'Yatta Gestor de Negócios',
  tenant_name text not null,
  short_name text not null,
  logo_url text,
  favicon_url text,
  primary_color text not null default '#3156D3'
    check (primary_color ~ '^#[0-9A-Fa-f]{6}$'),
  accent_color text not null default '#B89245'
    check (accent_color ~ '^#[0-9A-Fa-f]{6}$'),
  support_email citext,
  support_phone text,
  custom_css text,
  version integer not null default 1,
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.tenant_domains (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  hostname citext not null unique,
  domain_type text not null check (domain_type in ('APP','PORTAL','ONBOARDING')),
  is_primary boolean not null default false,
  verification_status text not null default 'PENDING'
    check (verification_status in ('PENDING','VERIFIED','FAILED','DISABLED')),
  verification_token_hash text,
  verified_at timestamptz,
  tls_status text not null default 'PENDING'
    check (tls_status in ('PENDING','ACTIVE','FAILED')),
  created_at timestamptz not null default timezone('utc', now())
);

create unique index tenant_domains_one_primary_per_type
  on gestor.tenant_domains(tenant_id, domain_type)
  where is_primary;

create table gestor.tenant_feature_flags (
  tenant_id uuid not null references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  flag_key citext not null,
  enabled boolean not null,
  configuration jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default timezone('utc', now()),
  primary key (tenant_id, flag_key)
);

create table gestor.tenant_business_configs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  config_key citext not null,
  version integer not null check (version > 0),
  status text not null default 'DRAFT'
    check (status in ('DRAFT','APPROVED','ACTIVE','RETIRED')),
  effective_from date not null,
  effective_to date,
  configuration jsonb not null,
  checksum text not null,
  approved_by uuid references gestor.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (tenant_id, config_key, version)
);

create table gestor.tenant_provisioning_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references gestor.platform_tenants(id),
  requested_slug citext not null,
  template_code citext not null,
  template_version integer not null,
  idempotency_key text not null unique,
  status text not null default 'PLANNED'
    check (status in ('PLANNED','RUNNING','SUCCEEDED','FAILED','ROLLED_BACK')),
  plan jsonb not null,
  result jsonb,
  started_at timestamptz,
  completed_at timestamptz,
  error_message text,
  requested_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.platform_members (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references gestor.profiles(id),
  role text not null check (role in ('PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT','AUDITOR')),
  status text not null default 'ACTIVE' check (status in ('ACTIVE','SUSPENDED','INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (profile_id, role)
);

create table gestor.platform_support_sessions (
  id uuid primary key default gen_random_uuid(),
  platform_member_id uuid not null references gestor.platform_members(id),
  tenant_id uuid not null references gestor.platform_tenants(id),
  reason text not null,
  scope text[] not null,
  status text not null default 'REQUESTED'
    check (status in ('REQUESTED','APPROVED','ACTIVE','EXPIRED','REVOKED')),
  approved_by_tenant_profile_id uuid references gestor.profiles(id),
  approved_at timestamptz,
  starts_at timestamptz,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.platform_usage_daily (
  tenant_id uuid not null references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  usage_date date not null,
  metric_key citext not null,
  quantity bigint not null default 0 check (quantity >= 0),
  metadata jsonb not null default '{}'::jsonb,
  primary key (tenant_id, usage_date, metric_key)
);

create index platform_tenants_status_idx on gestor.platform_tenants(status, created_at desc);
create index tenant_modules_org_idx on gestor.tenant_module_entitlements(organization_id, enabled);
create index feature_flags_org_idx on gestor.tenant_feature_flags(organization_id, flag_key);
create index provisioning_status_idx on gestor.tenant_provisioning_runs(status, created_at desc);

create trigger platform_plans_touch_updated_at
before update on gestor.platform_plans
for each row execute function gestor_private.touch_updated_at();

create trigger platform_tenants_touch_updated_at
before update on gestor.platform_tenants
for each row execute function gestor_private.touch_updated_at();

create trigger platform_subscriptions_touch_updated_at
before update on gestor.platform_tenant_subscriptions
for each row execute function gestor_private.touch_updated_at();

create trigger tenant_branding_touch_updated_at
before update on gestor.tenant_branding
for each row execute function gestor_private.touch_updated_at();

commit;

reset search_path;
