-- GestorFlow x registro central (20261023144400_gestor_registro_central).
-- Uma organização do gestor ligada à sua instância GESTORFLOW no registro só funciona
-- com a instância pilot/active, ligada e o produto ligado. Dados fictícios; roda como
-- postgres com papel e JWT simulados.
begin;
set local timezone to 'UTC';
select plan(14);

create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;
grant execute on function pg_temp.visible(text) to authenticated;

-- Empresas da EVA (operadora Yatta e cliente) e a instância no registro.
insert into public.crm_empresas(id, name, slug, active) values
  ('98100000-0000-4000-8000-0000000000e1', 'Gestor Registro Operadora', 'gestor-registro-operadora', true),
  ('98100000-0000-4000-8000-0000000000e2', 'Gestor Registro Cliente', 'gestor-registro-cliente', true);

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('98100000-0000-4000-8000-0000000000a0', 'Cliente Registro Ltda', 'Cliente Registro', 'pgtap-registro', 'America/Sao_Paulo');
insert into gestor.units (id, organization_id, name, code) values
  ('98100000-0000-4000-8000-0000000000a9', '98100000-0000-4000-8000-0000000000a0', 'Matriz', 'MATRIZ');
insert into gestor.platform_tenants (organization_id, slug, status) values
  ('98100000-0000-4000-8000-0000000000a0', 'pgtap-registro', 'ACTIVE');
do $$
begin
  perform gestor_private.apply_default_tenant_roles('98100000-0000-4000-8000-0000000000a0');
end $$;

insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98100000-0000-4000-8000-0000000000a1', 'dono.registro@pgtapregistro.test', '{"full_name":"Dono Registro"}', now());
insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('98100000-0000-4000-8000-0000000000a1', 'Dono Registro', 'ACTIVE', false)
on conflict (id) do nothing;
insert into gestor.organization_memberships (id, organization_id, profile_id, default_unit_id, status) values
  ('98100000-0000-4000-8000-00000000a1a1', '98100000-0000-4000-8000-0000000000a0', '98100000-0000-4000-8000-0000000000a1', '98100000-0000-4000-8000-0000000000a9', 'ACTIVE');
insert into gestor.membership_roles (membership_id, role_id)
select '98100000-0000-4000-8000-00000000a1a1', r.id
from gestor.roles r
where r.organization_id = '98100000-0000-4000-8000-0000000000a0' and r.code = 'OWNER';
insert into gestor.people (organization_id, full_name) values
  ('98100000-0000-4000-8000-0000000000a0', 'Cliente do Cliente');

insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '98100000-0000-4000-8000-0000000000c1', p.id,
  '98100000-0000-4000-8000-0000000000e1', '98100000-0000-4000-8000-0000000000e2',
  'pgtap-registro', 'Cliente Registro', 'pilot', false,
  'gestor_organization', '98100000-0000-4000-8000-0000000000a0'
from public.eva_products p where p.code = 'GESTORFLOW';
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '98100000-0000-4000-8000-0000000000c2', p.id,
  '98100000-0000-4000-8000-0000000000e1', '98100000-0000-4000-8000-0000000000e2',
  'pgtap-registro-outra', 'Outra', 'pilot', true,
  'gestor_organization', '98100000-0000-4000-8000-0000000000b0'
from public.eva_products p where p.code = 'GESTORFLOW';

select has_column('gestor', 'organizations', 'registry_tenant_id', 'organização tem a instância do registro');

-- Ainda não ligada: segue como antes.
set local role authenticated;
set local request.jwt.claims to '{"sub":"98100000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 1, 'sem ligação: dono vê a empresa');
select is(pg_temp.visible('select 1 from gestor.people'), 1, 'sem ligação: dono vê as pessoas');
select throws_ok(
  $q$select gestor.command_link_registry_tenant('{"organizationId":"98100000-0000-4000-8000-0000000000a0","registryTenantId":"98100000-0000-4000-8000-0000000000c1"}')$q$,
  '42501',
  null,
  'usuário logado não liga a empresa ao registro'
);
reset role;

-- Ligação pelo servidor.
set local request.jwt.claims to '{"role":"service_role"}';
select throws_ok(
  $q$select gestor.command_link_registry_tenant('{"organizationId":"98100000-0000-4000-8000-0000000000a0","registryTenantId":"98100000-0000-4000-8000-0000000000c2"}')$q$,
  '22023',
  'registry tenant does not point to this organization',
  'instância de outra organização é recusada'
);
select is(
  (gestor.command_link_registry_tenant('{"organizationId":"98100000-0000-4000-8000-0000000000a0","registryTenantId":"98100000-0000-4000-8000-0000000000c1"}'))->>'open',
  'false',
  'ligada a uma instância desligada: fechada'
);
set local request.jwt.claims to '';

-- Instância desligada: o dono perde o acesso.
set local role authenticated;
set local request.jwt.claims to '{"sub":"98100000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 0, 'instância desligada: dono não vê a empresa');
select is(pg_temp.visible('select 1 from gestor.people'), 0, 'instância desligada: dono não vê pessoas');
reset role;

-- Instância ligada, produto desligado: continua fechada.
update private.eva_product_tenants set enabled = true where id = '98100000-0000-4000-8000-0000000000c1';
delete from private.eva_product_switches
where product_id = (select id from public.eva_products where code = 'GESTORFLOW');
set local role authenticated;
select is(pg_temp.visible('select 1 from gestor.people'), 0, 'produto GESTORFLOW desligado: dono não vê pessoas');
reset role;

-- Produto ligado: abre.
insert into private.eva_product_switches (product_id, enabled, reason)
select id, true, 'pgTAP gestor registro' from public.eva_products where code = 'GESTORFLOW';
set local role authenticated;
select is(pg_temp.visible('select 1 from gestor.organizations'), 1, 'instância e produto ligados: dono vê a empresa');
select is(pg_temp.visible('select 1 from gestor.people'), 1, 'instância e produto ligados: dono vê as pessoas');
reset role;

-- Suspensa no C-Level: fecha de novo.
update private.eva_product_tenants set status = 'suspended' where id = '98100000-0000-4000-8000-0000000000c1';
set local role authenticated;
select is(pg_temp.visible('select 1 from gestor.organizations'), 0, 'instância suspensa: dono não vê a empresa');
select is(pg_temp.visible('select 1 from gestor.people'), 0, 'instância suspensa: dono não vê pessoas');
reset role;

select ok(
  not has_function_privilege('authenticated', 'gestor_private.registry_tenant_open(uuid)', 'execute'),
  'regra do registro não é chamada direto pelo cliente'
);

select * from finish();
rollback;
