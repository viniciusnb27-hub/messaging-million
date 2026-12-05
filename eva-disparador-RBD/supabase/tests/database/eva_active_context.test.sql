begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Pessoa (U) membro das empresas A e K; estranho (X) só da empresa B.
insert into auth.users(id, email) values
  ('97400000-0000-4000-8000-0000000000a1', 'context-owner@example.invalid'),
  ('97400000-0000-4000-8000-0000000000a2', 'context-user@example.invalid'),
  ('97400000-0000-4000-8000-0000000000a3', 'context-stranger@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97400000-0000-4000-8000-0000000000a1', true), ('97400000-0000-4000-8000-0000000000a2', true),
  ('97400000-0000-4000-8000-0000000000a3', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97400000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97400000-0000-4000-8000-0000000000a1', 'Synthetic context test')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug, active) values
  ('97400000-0000-4000-8000-0000000000e1', 'Contexto A', 'contexto-a', true),
  ('97400000-0000-4000-8000-0000000000e2', 'Contexto B', 'contexto-b', true),
  ('97400000-0000-4000-8000-0000000000e3', 'Contexto K', 'contexto-k', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('97400000-0000-4000-8000-0000000000e1', '97400000-0000-4000-8000-0000000000a2', 'operator', true),
  ('97400000-0000-4000-8000-0000000000e3', '97400000-0000-4000-8000-0000000000a2', 'operator', true),
  ('97400000-0000-4000-8000-0000000000e2', '97400000-0000-4000-8000-0000000000a3', 'operator', true);
insert into public.eva_user_product_access(user_id, empresa_id, product_id, access_status, can_open)
select '97400000-0000-4000-8000-0000000000a2', '97400000-0000-4000-8000-0000000000e3', id, 'enabled', true
from public.eva_products where code = 'GESTORFLOW';
insert into private.eva_product_switches(product_id, enabled, reason)
select id, true, 'Liga de teste' from public.eva_products where code = 'GESTORFLOW'
on conflict (product_id) do update set enabled = true;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97400000-0000-4000-8000-0000000000a1"}', true);
create temp table context_t1 on commit drop as
select (public.eva_product_tenant_upsert('97400000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'GESTORFLOW', 'clientEmpresaId', '97400000-0000-4000-8000-0000000000e3',
    'slug', 'contexto-k', 'displayName', 'Contexto K'), 'Cadastro de teste')->>'id')::uuid as id;
grant select on context_t1 to public;
update private.eva_product_tenants set enabled = true where id = (select id from context_t1);

select ok(not has_function_privilege('anon', 'public.eva_set_active_context(uuid,uuid,text)', 'EXECUTE'), 'anon não grava contexto');
select ok(not has_table_privilege('authenticated', 'private.eva_user_active_context', 'SELECT'), 'authenticated não lê a tabela');

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97400000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select is(public.eva_active_context(), null::jsonb, 'sem escolha, contexto vazio');
select is(public.eva_set_active_context('97400000-0000-4000-8000-0000000000e1')->>'empresaName', 'Contexto A', 'pessoa escolhe empresa da qual é membro');
select throws_ok($$select public.eva_set_active_context('97400000-0000-4000-8000-0000000000e2')$$,
  '42501', 'eva_active_context_access_denied', 'não escolhe empresa da qual não é membro');
select throws_ok($$select public.eva_set_active_context('97400000-0000-4000-8000-0000000000e1', (select id from context_t1))$$,
  '42501', 'eva_active_context_tenant_denied', 'instância precisa ser da empresa escolhida');
select is(public.eva_set_active_context('97400000-0000-4000-8000-0000000000e3', (select id from context_t1), 'gestorflow')->>'productTenantId',
  (select id::text from context_t1), 'escolhe empresa e instância do produto');
select is(public.eva_active_context()#>>'{productTenant,productCode}', 'GESTORFLOW', 'produto lê a instância ativa');
reset role;
select is(private.eva_active_empresa_id('97400000-0000-4000-8000-0000000000a2'), '97400000-0000-4000-8000-0000000000e3'::uuid,
  'schemas dos produtos leem a empresa ativa');

-- Desligar a instância tira só a instância; sair da empresa zera o contexto.
update private.eva_product_tenants set enabled = false where id = (select id from context_t1);
set local role authenticated;
select is(public.eva_active_context()->'productTenantId', 'null'::jsonb, 'instância desligada sai do contexto');
select is(public.eva_active_context()->>'empresaId', '97400000-0000-4000-8000-0000000000e3', 'a empresa continua');
reset role;
update public.crm_empresa_members set active = false
where empresa_id = '97400000-0000-4000-8000-0000000000e3' and user_id = '97400000-0000-4000-8000-0000000000a2';
set local role authenticated;
select is(public.eva_active_context(), null::jsonb, 'membro removido perde o contexto');
reset role;

-- O estranho não vê o contexto de outra pessoa.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97400000-0000-4000-8000-0000000000a3"}', true);
set local role authenticated;
select is(public.eva_active_context(), null::jsonb, 'cada pessoa só vê o próprio contexto');
reset role;

select is((select count(*)::int from private.eva_user_active_context_events
  where user_id = '97400000-0000-4000-8000-0000000000a2'), 2, 'cada troca vira evento');
select throws_ok($$update private.eva_user_active_context_events set source = 'x' where user_id = '97400000-0000-4000-8000-0000000000a2'$$,
  '55000', 'eva_product_tenant_events_append_only', 'eventos de troca não são alterados');

select * from finish();
rollback;
