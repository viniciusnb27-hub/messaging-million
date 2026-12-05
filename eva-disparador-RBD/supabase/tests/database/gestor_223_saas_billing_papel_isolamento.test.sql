-- Trem GestorFlow multi-cliente (gf-cobranca): papel negado nos comandos da cobrança
-- SaaS e isolamento do resumo da tela (cada cliente vê só o próprio tenant; o CNPJ
-- do perfil de cobrança nunca sai no resumo).
begin;
select plan(14);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('22300000-0000-4000-8000-0000000000a1', 'Cliente A 223 Ltda', 'Cliente A 223', 'pgtap-223-a'),
  ('22300000-0000-4000-8000-0000000000a2', 'Cliente B 223 Ltda', 'Cliente B 223', 'pgtap-223-b');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('22300000-0000-4000-8000-0000000000f1', '22300000-0000-4000-8000-0000000000a1', 'pgtap-223-a', 'ACTIVE'),
  ('22300000-0000-4000-8000-0000000000f2', '22300000-0000-4000-8000-0000000000a2', 'pgtap-223-b', 'ACTIVE');
insert into gestor.platform_plans (id, code, name, billing_cycle, status, base_price_cents) values
  ('22300000-0000-4000-8000-0000000000d1', 'PGTAP_223_MENSAL', 'Plano 223', 'MONTHLY', 'ACTIVE', 10000);
select gestor_private.apply_default_tenant_roles('22300000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('22300000-0000-4000-8000-0000000000a2');

-- c1 admin da plataforma, c2 suporte da plataforma, c3 dono de A, c4 dono de B.
insert into auth.users (id, email) values
  ('22300000-0000-4000-8000-0000000000c1', 'admin.223@example.test'),
  ('22300000-0000-4000-8000-0000000000c2', 'suporte.223@example.test'),
  ('22300000-0000-4000-8000-0000000000c3', 'dono.a.223@example.test'),
  ('22300000-0000-4000-8000-0000000000c4', 'dono.b.223@example.test');
insert into gestor.profiles (id, full_name)
select u.id, u.email from auth.users u where u.email like '%.223@example.test'
on conflict (id) do nothing;
insert into gestor.platform_members (profile_id, role) values
  ('22300000-0000-4000-8000-0000000000c1', 'PLATFORM_ADMIN'),
  ('22300000-0000-4000-8000-0000000000c2', 'SUPPORT');
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('22300000-0000-4000-8000-0000000000e3', '22300000-0000-4000-8000-0000000000a1', '22300000-0000-4000-8000-0000000000c3'),
  ('22300000-0000-4000-8000-0000000000e4', '22300000-0000-4000-8000-0000000000a2', '22300000-0000-4000-8000-0000000000c4');
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('22300000-0000-4000-8000-0000000000e3'::uuid, '22300000-0000-4000-8000-0000000000a1'::uuid),
  ('22300000-0000-4000-8000-0000000000e4'::uuid, '22300000-0000-4000-8000-0000000000a2'::uuid)
) as m(id, org)
join gestor.roles r on r.organization_id = m.org and r.code = 'OWNER';
insert into gestor.platform_tenant_billing_profiles (tenant_id, legal_name, legal_document) values
  ('22300000-0000-4000-8000-0000000000f1', 'Cliente A 223 Ltda', '11222333000181');

-- Dono do cliente: não mexe em preço, plano nem fatura da Yatta.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"22300000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_set_platform_plan_price('{"planId":"22300000-0000-4000-8000-0000000000d1","basePriceCents":1}')$$,
  '42501', null, 'dono do cliente não define preço'
);
select throws_ok(
  $$select gestor.command_assign_tenant_plan('{"tenantId":"22300000-0000-4000-8000-0000000000f1","planId":"22300000-0000-4000-8000-0000000000d1"}')$$,
  '42501', null, 'dono do cliente não troca o próprio plano'
);
select throws_ok(
  $$select gestor.command_generate_saas_invoice('{"tenantId":"22300000-0000-4000-8000-0000000000f1","competence":"2026-10"}')$$,
  '42501', null, 'dono do cliente não gera fatura'
);
select throws_ok($$select gestor.saas_invoices_to_emit(10)$$, '42501', null, 'dono do cliente não lê a fila de emissão');
select is(
  (select count(*)::integer from gestor.platform_tenant_billing_profiles),
  0, 'dono do cliente não lê perfis de cobrança'
);
select is(gestor.saas_billing_overview()->>'scope', 'TENANT', 'resumo do dono é do tenant');
select is(
  (select array_agg(t->>'tenantId') from jsonb_array_elements(gestor.saas_billing_overview()->'tenants') t),
  array['22300000-0000-4000-8000-0000000000f1'],
  'dono de A vê só o tenant A'
);
select is(
  jsonb_array_length(gestor.saas_billing_overview('{"tenantId":"22300000-0000-4000-8000-0000000000f2"}')->'tenants'),
  0, 'dono de A não vê B nem pedindo pelo id'
);

-- Suporte da plataforma: lê, mas não altera preço.
select set_config('request.jwt.claims', '{"sub":"22300000-0000-4000-8000-0000000000c2","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_set_platform_plan_price('{"planId":"22300000-0000-4000-8000-0000000000d1","basePriceCents":1}')$$,
  '42501', null, 'suporte da plataforma não define preço'
);

-- Admin da plataforma: altera e vê todos.
select set_config('request.jwt.claims', '{"sub":"22300000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
select lives_ok(
  $$select gestor.command_assign_tenant_plan('{"tenantId":"22300000-0000-4000-8000-0000000000f1","planId":"22300000-0000-4000-8000-0000000000d1","startsAt":"2026-09-01"}')$$,
  'admin da plataforma vincula plano'
);
select is(
  (select count(*)::integer from jsonb_array_elements(gestor.saas_billing_overview()->'tenants') t
   where t->>'tenantId' in ('22300000-0000-4000-8000-0000000000f1', '22300000-0000-4000-8000-0000000000f2')),
  2, 'admin da plataforma vê os dois clientes'
);
select is(
  (select t->'plan'->>'code' from jsonb_array_elements(gestor.saas_billing_overview()->'tenants') t
   where t->>'tenantId' = '22300000-0000-4000-8000-0000000000f1'),
  'PGTAP_223_MENSAL', 'resumo mostra o plano vinculado'
);
select ok(
  position('11222333000181' in gestor.saas_billing_overview()::text) = 0,
  'CNPJ do perfil de cobrança não sai no resumo'
);

reset role;
select set_config('request.jwt.claims', '', true);
set local role anon;
select throws_ok($$select gestor.saas_billing_overview()$$, '42501', null, 'anon não lê o resumo');

select * from finish();
rollback;
