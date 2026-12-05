-- Provisionamento self-service: o seed fixo (gestor_private.register_eva_client) virou wrapper
-- do núcleo gestor_private.platform_provision_core e continua idempotente, desligado e sem
-- convite. O assistente nunca sobrescreve um cliente do seed com o mesmo slug.
-- Dados fictícios. Roda como postgres; papel e JWT simulados.
begin;
select plan(8);

insert into public.crm_empresas (id, name, slug, active) values
  ('98206000-0000-4000-8000-0000000000e1', 'Operadora pgTAP 206', 'pgtap-gf206-operadora', true);
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98206000-0000-4000-8000-0000000000a1', 'admin@pgtapgf206.test', '{"full_name":"Admin"}', now());
insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('98206000-0000-4000-8000-0000000000a1', 'Admin', 'ACTIVE', false);
insert into gestor.platform_members (profile_id, role, status) values
  ('98206000-0000-4000-8000-0000000000a1', 'PLATFORM_ADMIN', 'ACTIVE');

-- Spec do Celomar com slugs de teste (o banco de CI não tem os clientes reais).
create temp table spec on commit drop as
select jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(s,
  '{clientEmpresa,slug}', '"gf206-seed"'),
  '{registry,slug}', '"gf206-seed"'),
  '{registry,domains}', '[]'),
  '{gestor,slug}', '"gf206-seed"'),
  '{gestor,domains}', '[{"hostname":"gestao.gf206-seed.test","kind":"APP","primary":true}]') as s
from jsonb_array_elements(gestor_private.eva_client_seed_specs()) s
where s ->> 'productCode' = 'GESTORFLOW';

create temp table r1 on commit drop as
select gestor_private.register_eva_client('98206000-0000-4000-8000-0000000000e1', (select s from spec)) as r;
create temp table r2 on commit drop as
select gestor_private.register_eva_client('98206000-0000-4000-8000-0000000000e1', (select s from spec)) as r;

select is((select r ->> 'provisioned' from r1), 'true', 'primeira chamada provisiona');
select is((select (r ->> 'provisioned') || (r ->> 'registered') from r2), 'falsefalse', 'segunda chamada não cria nada');
select is((select r ->> 'organizationId' from r2), (select r ->> 'organizationId' from r1), 'mesma organização');
select is(
  (select enabled from private.eva_product_tenants where id = (select (r ->> 'registryTenantId')::uuid from r1)),
  false, 'seed nasce desligado'
);
select is(
  (select actor_role from private.eva_product_tenant_events
   where tenant_id = (select (r ->> 'registryTenantId')::uuid from r1) and event_type = 'tenant.created'),
  'migration', 'histórico do seed como migration'
);
select is(
  (select count(*)::integer from gestor.organization_invitations
   where organization_id = (select (r ->> 'organizationId')::uuid from r1)),
  0, 'seed sem convite'
);

set local role authenticated;
set local request.jwt.claims to '{"sub":"98206000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select throws_ok($$select gestor.platform_provision_tenant(jsonb_build_object(
    'vertical', 'patrimonio', 'slug', 'gf206-seed', 'displayName', 'Sobrescrita', 'reason', 'pgTAP 206',
    'operatorEmpresaId', '98206000-0000-4000-8000-0000000000e1',
    'legal', jsonb_build_object('legalName', 'OUTRA EMPRESA')))$$,
  '23505', null, 'assistente não sobrescreve cliente do seed');
reset role;
select is(
  (select legal_name from gestor.organizations where slug = 'gf206-seed'),
  'A DEFINIR — OPERAÇÃO CELOMAR', 'dados do seed intactos'
);

select * from finish();
rollback;
