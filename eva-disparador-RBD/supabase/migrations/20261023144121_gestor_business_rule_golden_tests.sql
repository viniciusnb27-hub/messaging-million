-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200037_business_rule_golden_tests.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.business_rule_test_suites (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  vertical_template_code citext,
  code citext not null,
  name text not null,
  engine_code citext not null,
  version integer not null default 1,
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  created_at timestamptz not null default timezone('utc', now())
);
create unique index if not exists business_rule_suite_scope_unique
  on gestor.business_rule_test_suites(coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid), code, version);

create table if not exists gestor.business_rule_test_cases (
  id uuid primary key default gen_random_uuid(),
  suite_id uuid not null references gestor.business_rule_test_suites(id) on delete cascade,
  code citext not null,
  name text not null,
  input jsonb not null,
  expected jsonb not null,
  tags text[] not null default '{}',
  active boolean not null default true,
  unique (suite_id, code)
);

create table if not exists gestor.business_rule_test_runs (
  id uuid primary key default gen_random_uuid(),
  suite_id uuid not null references gestor.business_rule_test_suites(id),
  release_id uuid references gestor.platform_releases(id),
  status text not null default 'RUNNING' check (status in ('RUNNING','PASSED','FAILED','CANCELLED')),
  passed_cases integer not null default 0,
  failed_cases integer not null default 0,
  result jsonb not null default '{}'::jsonb,
  started_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  executed_by uuid references gestor.profiles(id)
);

insert into gestor.business_rule_test_suites (id, organization_id, vertical_template_code, code, name, engine_code, version, status)
values
  ('b1000000-0000-4000-8000-000000000001', null, 'FUNERAL_TELEMEDICINE_V1', 'LUTO_PRICING_GOLDEN', 'Cenários de preço Luto Cruzeiro', 'PRICING_ENGINE', 1, 'ACTIVE'),
  ('b1000000-0000-4000-8000-000000000002', null, 'ASSET_RECEIVABLES_V1', 'CELOMAR_RECEIVABLES_GOLDEN', 'Cenários de recebíveis Celomar', 'BILLING_ENGINE', 1, 'ACTIVE')
on conflict (id) do nothing;

insert into gestor.business_rule_test_cases (id, suite_id, code, name, input, expected, tags)
values
  ('b2000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'FUNERAL_HOLDER_ONLY', 'Titular apenas no funeral', '{"lives":1,"products":["FUNERAL"]}'::jsonb, '{"requiresApprovedPricing":true,"currency":"BRL"}'::jsonb, array['FUNERAL']),
  ('b2000000-0000-4000-8000-000000000002', 'b1000000-0000-4000-8000-000000000001', 'COMBO_FAMILY_4', 'Combo com quatro vidas', '{"lives":4,"products":["FUNERAL","TELEMEDICINE"]}'::jsonb, '{"independentItems":2,"requiresApprovedPricing":true}'::jsonb, array['FUNERAL','TELEMEDICINE']),
  ('b2000000-0000-4000-8000-000000000003', 'b1000000-0000-4000-8000-000000000002', 'VEHICLE_12_INSTALLMENTS', 'Veículo com entrada e 12 parcelas', '{"principalCents":"12000000","downPaymentCents":"2000000","installments":12,"frequency":"MONTHLY"}'::jsonb, '{"scheduleCount":12,"principalReconciles":true}'::jsonb, array['VEHICLE_SALE']),
  ('b2000000-0000-4000-8000-000000000004', 'b1000000-0000-4000-8000-000000000002', 'PROPERTY_RENT_OVERDUE', 'Aluguel com dez dias de atraso', '{"principalCents":"150000","daysLate":10}'::jsonb, '{"requiresTenantTerms":true,"calculationSnapshot":true}'::jsonb, array['PROPERTY_LEASE']),
  ('b2000000-0000-4000-8000-000000000005', 'b1000000-0000-4000-8000-000000000002', 'VEHICLE_RENT_EXCESS_MILEAGE', 'Locação com quilometragem excedente', '{"includedKm":5000,"actualKm":5600,"unitCents":"80"}'::jsonb, '{"usageQuantity":600,"usageCents":"48000"}'::jsonb, array['VEHICLE_RENTAL','USAGE'])
on conflict (id) do nothing;

alter table gestor.business_rule_test_suites enable row level security;
alter table gestor.business_rule_test_cases enable row level security;
alter table gestor.business_rule_test_runs enable row level security;
create policy golden_suites_read on gestor.business_rule_test_suites for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy golden_cases_read on gestor.business_rule_test_cases for select to authenticated
using (exists (select 1 from gestor.business_rule_test_suites s where s.id=suite_id and (s.organization_id is null or gestor_private.is_active_member(s.organization_id) or gestor_private.is_platform_member(null))));
create policy golden_runs_read on gestor.business_rule_test_runs for select to authenticated
using (exists (select 1 from gestor.business_rule_test_suites s where s.id=suite_id and (s.organization_id is null or gestor_private.is_active_member(s.organization_id) or gestor_private.is_platform_member(null))));
create policy golden_platform_write on gestor.business_rule_test_runs for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

commit;

reset search_path;
