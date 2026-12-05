-- Trem GestorFlow multi-cliente (gf-cobranca): Asaas do cliente — só o OWNER da
-- organização ou o admin da plataforma grava a chave e passa no check da Edge
-- Function; financeiro, dono de outra organização e suporte são negados.
begin;
select plan(17);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('22500000-0000-4000-8000-0000000000a1', 'Cliente A 225 Ltda', 'Cliente A 225', 'pgtap-225-a'),
  ('22500000-0000-4000-8000-0000000000a2', 'Cliente B 225 Ltda', 'Cliente B 225', 'pgtap-225-b');
select gestor_private.apply_default_tenant_roles('22500000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('22500000-0000-4000-8000-0000000000a2');

-- c1 admin da plataforma, c2 suporte, c3 dono de A, c4 dono de B, c5 financeiro de A.
insert into auth.users (id, email) values
  ('22500000-0000-4000-8000-0000000000c1', 'admin.225@example.test'),
  ('22500000-0000-4000-8000-0000000000c2', 'suporte.225@example.test'),
  ('22500000-0000-4000-8000-0000000000c3', 'dono.a.225@example.test'),
  ('22500000-0000-4000-8000-0000000000c4', 'dono.b.225@example.test'),
  ('22500000-0000-4000-8000-0000000000c5', 'financeiro.a.225@example.test');
insert into gestor.profiles (id, full_name)
select u.id, u.email from auth.users u where u.email like '%.225@example.test'
on conflict (id) do nothing;
insert into gestor.platform_members (profile_id, role) values
  ('22500000-0000-4000-8000-0000000000c1', 'PLATFORM_ADMIN'),
  ('22500000-0000-4000-8000-0000000000c2', 'SUPPORT');
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('22500000-0000-4000-8000-0000000000e3', '22500000-0000-4000-8000-0000000000a1', '22500000-0000-4000-8000-0000000000c3'),
  ('22500000-0000-4000-8000-0000000000e4', '22500000-0000-4000-8000-0000000000a2', '22500000-0000-4000-8000-0000000000c4'),
  ('22500000-0000-4000-8000-0000000000e5', '22500000-0000-4000-8000-0000000000a1', '22500000-0000-4000-8000-0000000000c5');
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('22500000-0000-4000-8000-0000000000e3'::uuid, '22500000-0000-4000-8000-0000000000a1'::uuid, 'OWNER'),
  ('22500000-0000-4000-8000-0000000000e4'::uuid, '22500000-0000-4000-8000-0000000000a2'::uuid, 'OWNER'),
  ('22500000-0000-4000-8000-0000000000e5'::uuid, '22500000-0000-4000-8000-0000000000a1'::uuid, 'FINANCE')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

select ok(
  exists (select 1 from private.eva_feature_flag_defaults
          where flag_key = 'eva.gestor_asaas_org_setup' and not enabled),
  'flag eva.gestor_asaas_org_setup nasce desligada'
);

set local role authenticated;

select set_config('request.jwt.claims', '{"sub":"22500000-0000-4000-8000-0000000000c5","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_store_org_asaas_key('{"organizationId":"22500000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-225-000000000001"}')$$,
  '42501', null, 'financeiro de A não grava a chave'
);
select throws_ok(
  $$select gestor.command_asaas_setup_check('{"organizationId":"22500000-0000-4000-8000-0000000000a1"}')$$,
  '42501', null, 'financeiro de A não testa nem registra webhook'
);

select set_config('request.jwt.claims', '{"sub":"22500000-0000-4000-8000-0000000000c4","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_store_org_asaas_key('{"organizationId":"22500000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-225-000000000001"}')$$,
  '42501', null, 'dono de B não grava chave em A'
);
select throws_ok(
  $$select gestor.command_asaas_setup_check('{"organizationId":"22500000-0000-4000-8000-0000000000a1"}')$$,
  '42501', null, 'dono de B não passa no check de A'
);

select set_config('request.jwt.claims', '{"sub":"22500000-0000-4000-8000-0000000000c2","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_store_org_asaas_key('{"organizationId":"22500000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-225-000000000001"}')$$,
  '42501', null, 'suporte da plataforma não grava a chave'
);

select set_config('request.jwt.claims', '{"sub":"22500000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
select is(
  gestor.command_store_org_asaas_key('{"organizationId":"22500000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-225-000000000001"}')->>'apiKeyStatus',
  'CREATED', 'dono de A grava a chave'
);
select is(
  gestor.command_asaas_setup_check('{"organizationId":"22500000-0000-4000-8000-0000000000a1"}')->>'allowed',
  'true', 'dono de A passa no check'
);
select throws_ok(
  $$select gestor.command_store_org_asaas_key('{"organizationId":"22500000-0000-4000-8000-0000000000a1","apiKey":"curta"}')$$,
  '22023', 'apiKey is invalid', 'chave inválida recusada sem ecoar o valor'
);

select set_config('request.jwt.claims', '{"sub":"22500000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
select is(
  gestor.command_store_org_asaas_key('{"organizationId":"22500000-0000-4000-8000-0000000000a2","apiKey":"pgtap-fake-asaas-key-225-000000000002"}')->>'apiKeyStatus',
  'CREATED', 'admin da plataforma grava a chave de B'
);

-- Funções de serviço continuam fechadas para qualquer usuário logado.
select throws_ok(
  $$select gestor.asaas_record_webhook_registration('22500000-0000-4000-8000-0000000000a1', 'wh_x', repeat('a', 64))$$,
  '42501', null, 'usuário não registra webhook direto no banco'
);
select throws_ok(
  $$select gestor.asaas_record_connection_test('22500000-0000-4000-8000-0000000000a1', true)$$,
  '42501', null, 'usuário não marca teste de conexão'
);
select throws_ok(
  $$select gestor.asaas_credentials_for('22500000-0000-4000-8000-0000000000a1')$$,
  '42501', null, 'usuário não lê a chave'
);

-- Comando antigo e instância desligada.
select throws_ok(
  $$select gestor.command_store_asaas_credentials('{"organizationId":"22500000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-225-000000000003"}')$$,
  '42501', null, 'usuário não grava chave pelo comando antigo, nem como admin'
);
reset role;
-- Instância aberta no registro central: sem ela o cliente não é faturado.
insert into public.crm_empresas (id, name, slug, active) values
  ('22500000-0000-4000-8000-0000000000e9', 'Operadora 225', 'pgtap-225-operadora', true);
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '22500000-0000-4000-8000-0000000000c9', (private.eva_product_canonical('GESTORFLOW')).id,
  '22500000-0000-4000-8000-0000000000e9', '22500000-0000-4000-8000-0000000000e9',
  'pgtap-225', 'Cliente A 225', 'pilot', true, 'gestor_organization', '22500000-0000-4000-8000-0000000000a1';
update gestor.organizations set registry_tenant_id = '22500000-0000-4000-8000-0000000000c9'
where id = '22500000-0000-4000-8000-0000000000a1';
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 225'
on conflict (product_id) do update set enabled = true;
update private.eva_product_tenants set enabled = false where id = '22500000-0000-4000-8000-0000000000c9';
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22500000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_store_org_asaas_key('{"organizationId":"22500000-0000-4000-8000-0000000000a1","apiKey":"pgtap-fake-asaas-key-225-000000000004"}')$$,
  '42501', null, 'dono de instância desligada não grava a chave'
);
select throws_ok(
  $$select gestor.command_asaas_setup_check('{"organizationId":"22500000-0000-4000-8000-0000000000a1"}')$$,
  '42501', null, 'dono de instância desligada não passa no check'
);
select set_config('request.jwt.claims', '{"sub":"22500000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
select is(
  gestor.command_asaas_setup_check('{"organizationId":"22500000-0000-4000-8000-0000000000a1"}')->>'instanceOpen',
  'false', 'admin vê a instância fechada; a Edge recusa sem chamar o Asaas'
);

select * from finish();
rollback;
