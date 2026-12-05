begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Fixtures: dono (O), gestor GestorFlow da operadora A (M), gestor GestorFlow da operadora B (N),
-- usuário do cliente K com acesso (C), usuário do cliente K sem acesso (S).
insert into auth.users(id, email) values
  ('97100000-0000-4000-8000-0000000000a1', 'registry-owner@example.invalid'),
  ('97100000-0000-4000-8000-0000000000a2', 'registry-manager-a@example.invalid'),
  ('97100000-0000-4000-8000-0000000000a3', 'registry-manager-b@example.invalid'),
  ('97100000-0000-4000-8000-0000000000a4', 'registry-client-user@example.invalid'),
  ('97100000-0000-4000-8000-0000000000a5', 'registry-client-stranger@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97100000-0000-4000-8000-0000000000a1', true), ('97100000-0000-4000-8000-0000000000a2', true),
  ('97100000-0000-4000-8000-0000000000a3', true), ('97100000-0000-4000-8000-0000000000a4', true),
  ('97100000-0000-4000-8000-0000000000a5', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97100000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97100000-0000-4000-8000-0000000000a1', 'Synthetic registry test')
on conflict (singleton) do update set user_id = excluded.user_id;

insert into public.crm_empresas(id, name, slug, active) values
  ('97100000-0000-4000-8000-0000000000e1', 'Registro Operadora A', 'registro-operadora-a', true),
  ('97100000-0000-4000-8000-0000000000e2', 'Registro Operadora B', 'registro-operadora-b', true),
  ('97100000-0000-4000-8000-0000000000e3', 'Registro Cliente K', 'registro-cliente-k', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('97100000-0000-4000-8000-0000000000e1', '97100000-0000-4000-8000-0000000000a2', 'operator', true),
  ('97100000-0000-4000-8000-0000000000e2', '97100000-0000-4000-8000-0000000000a3', 'operator', true),
  ('97100000-0000-4000-8000-0000000000e3', '97100000-0000-4000-8000-0000000000a4', 'operator', true),
  ('97100000-0000-4000-8000-0000000000e3', '97100000-0000-4000-8000-0000000000a5', 'operator', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('97100000-0000-4000-8000-0000000000e1', '97100000-0000-4000-8000-0000000000a2',
   'product.gestorflow.manage', 'grant', 'Synthetic registry test'),
  ('97100000-0000-4000-8000-0000000000e2', '97100000-0000-4000-8000-0000000000a3',
   'product.gestorflow.manage', 'grant', 'Synthetic registry test');
insert into public.eva_user_product_access(user_id, empresa_id, product_id, access_status, can_open)
select '97100000-0000-4000-8000-0000000000a4', '97100000-0000-4000-8000-0000000000e3', id, 'enabled', true
from public.eva_products where code = 'GESTORFLOW';
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name) values
  ('97100000-0000-4000-8000-0000000000f1', '97100000-0000-4000-8000-0000000000e1', 'company', 'Cliente K Ltda'),
  ('97100000-0000-4000-8000-0000000000f2', '97100000-0000-4000-8000-0000000000e2', 'company', 'Outro Ltda');

insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('97100000-0000-4000-8000-0000000000b1', 'Registro A', '97100000-0000-4000-8000-0000000000a2', '97100000-0000-4000-8000-0000000000e1'),
  ('97100000-0000-4000-8000-0000000000b2', 'Registro B', '97100000-0000-4000-8000-0000000000a3', '97100000-0000-4000-8000-0000000000e2');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('97100000-0000-4000-8000-0000000000b3', '97100000-0000-4000-8000-0000000000b1', 'Cliente', '97100000-0000-4000-8000-0000000000e1'),
  ('97100000-0000-4000-8000-0000000000b4', '97100000-0000-4000-8000-0000000000b2', 'Cliente', '97100000-0000-4000-8000-0000000000e2');
insert into public.crm_leads(id, pipeline_id, stage_id, contact_name, empresa_id) values
  ('97100000-0000-4000-8000-0000000000d1', '97100000-0000-4000-8000-0000000000b1', '97100000-0000-4000-8000-0000000000b3', 'Cliente K', '97100000-0000-4000-8000-0000000000e1'),
  ('97100000-0000-4000-8000-0000000000d2', '97100000-0000-4000-8000-0000000000b2', '97100000-0000-4000-8000-0000000000b4', 'Outro', '97100000-0000-4000-8000-0000000000e2');

-- Catálogo e alias.
select is((select status from public.eva_products where code = 'GESTORFLOW'), 'planned', 'GESTORFLOW entra como planejado');
select is((private.eva_product_canonical('cardapio_digital')).code, 'MOBIPEDIDOS', 'CARDAPIO_DIGITAL resolve para MOBIPEDIDOS');
select is((private.eva_product_canonical('GESTORFLOW')).code, 'GESTORFLOW', 'código canônico resolve para ele mesmo');
select throws_ok($$select private.eva_product_canonical('NAO_EXISTE')$$, '22023', 'eva_product_unknown', 'produto desconhecido é recusado');

-- Superfície: private fechado; RPCs sem anon.
select ok(not has_table_privilege('authenticated', 'private.eva_product_tenants', 'SELECT'), 'authenticated não lê a tabela do registro');
select ok(not has_table_privilege('anon', 'private.eva_product_tenant_events', 'SELECT'), 'anon não lê o histórico');
select ok(not has_function_privilege('anon', 'public.eva_product_registry_list(uuid)', 'EXECUTE'), 'anon não lista o registro');
select ok(not has_function_privilege('anon', 'public.eva_my_product_instances(text)', 'EXECUTE'), 'anon não lista instâncias');
select ok(not has_function_privilege('authenticated', 'public.eva_product_tenant_access_for_actor(uuid,text,text,text)', 'EXECUTE'), 'checagem por ator é só de serviço');
select ok(has_function_privilege('service_role', 'public.eva_product_tenant_access_for_actor(uuid,text,text,text)', 'EXECUTE'), 'serviço do produto confere acesso');
select is((select count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'private' and (c.relname like 'eva_product_tenant%' or c.relname in ('eva_product_switches', 'eva_product_code_aliases')) and c.relkind = 'r' and not c.relrowsecurity), 0,
  'RLS ligada em todas as tabelas do registro');

-- Dono cria a instância do cliente K na operadora A.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a1"}', true);
create temp table registry_t1 on commit drop as
select (public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'GESTORFLOW', 'clientEmpresaId', '97100000-0000-4000-8000-0000000000e3',
    'financeCustomerId', '97100000-0000-4000-8000-0000000000f1', 'slug', 'cliente-k', 'displayName', 'Cliente K',
    'externalKind', 'gestor_organization', 'externalRef', '97100000-0000-4000-8000-0000000000c1',
    'clientLeadId', '97100000-0000-4000-8000-0000000000d1'),
  'Cadastro de teste')->>'id')::uuid as id;
grant select on registry_t1 to public;
set local role authenticated;
select is((select count(*)::int from registry_t1 where id is not null), 1, 'dono cria instância');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'GESTORFLOW', 'clientEmpresaId', '97100000-0000-4000-8000-0000000000e3',
    'slug', 'cliente-k-ficha', 'displayName', 'Cliente K', 'clientLeadId', '97100000-0000-4000-8000-0000000000d2'), 'Cadastro de teste')$$,
  '42501', 'eva_product_tenant_client_lead_scope', 'ficha de cliente de outra empresa é recusada');
select ok(not exists (select 1 from information_schema.columns where table_schema = 'private'
  and table_name = 'eva_product_tenants' and column_name ilike '%asaas%'), 'nenhum segredo Asaas no registro');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'GESTORFLOW', 'clientEmpresaId', '97100000-0000-4000-8000-0000000000e3',
    'financeCustomerId', '97100000-0000-4000-8000-0000000000f2', 'slug', 'cliente-k-outro', 'displayName', 'Cliente K'), 'Cadastro de teste')$$,
  '42501', 'eva_product_tenant_finance_customer_scope', 'cliente pagador de outra operadora é recusado');
reset role;

-- Gestor da operadora A gerencia; gestor da operadora B não enxerga nem altera.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_product_registry_list('97100000-0000-4000-8000-0000000000e1')->'tenants'), 1, 'gestor A lista a instância da operadora A');
select is(public.eva_product_registry_list('97100000-0000-4000-8000-0000000000e1')#>>'{tenants,0,clientLeadId}', '97100000-0000-4000-8000-0000000000d1', 'gestor vê a ficha do cliente');
select lives_ok($$select public.eva_product_tenant_set_module((select id from registry_t1), 'financeiro', true, null, null, 'Liga módulo de teste')$$, 'gestor A liga módulo');
select lives_ok($$select public.eva_product_tenant_set_domain((select id from registry_t1), 'Cliente-K.example.com', 'APP', true, false, 'Domínio de teste')$$, 'gestor A define domínio');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'MOBIPEDIDOS', 'clientEmpresaId', '97100000-0000-4000-8000-0000000000e1', 'slug', 'a-pedidos', 'displayName', 'A Pedidos'), 'Cadastro de teste')$$,
  '42501', 'eva_product_registry_access_denied', 'gestor GestorFlow não cria instância de outro produto');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'GESTORFLOW', 'clientEmpresaId', '97100000-0000-4000-8000-0000000000e2', 'slug', 'a-para-b', 'displayName', 'A para B'), 'Cadastro de teste')$$,
  '42501', 'eva_product_registry_client_scope', 'gestor não liga instância a empresa cliente da qual não é membro');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', (select id from registry_t1),
  '{"enabled":true}'::jsonb, 'Tentativa de ligar')$$, '22023', 'eva_product_tenant_field_not_editable', 'enabled não muda pelo cadastro');
reset role;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a3"}', true);
set local role authenticated;
select throws_ok($$select public.eva_product_registry_list('97100000-0000-4000-8000-0000000000e1')$$, '42501', 'eva_product_registry_access_denied', 'gestor B não lista a operadora A');
select is(jsonb_array_length(public.eva_product_registry_list('97100000-0000-4000-8000-0000000000e2')->'tenants'), 0, 'gestor B não vê instância de A na própria operadora');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', (select id from registry_t1), '{"displayName":"Invadido"}'::jsonb, 'Tentativa')$$,
  '42501', 'eva_product_registry_access_denied', 'gestor B não altera instância de A');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e2', (select id from registry_t1), '{"displayName":"Invadido"}'::jsonb, 'Tentativa')$$,
  '42501', 'eva_product_registry_access_denied', 'gestor B não altera instância de A trocando a operadora');
select throws_ok($$select public.eva_product_tenant_history((select id from registry_t1))$$, '42501', 'eva_product_registry_access_denied', 'gestor B não lê o histórico de A');
select throws_ok($$select public.eva_product_tenant_set_module((select id from registry_t1), 'financeiro', false, null, null, 'Tentativa')$$,
  '42501', 'eva_product_registry_access_denied', 'gestor B não desliga módulo de A');
reset role;

-- Login único: nasce desligada; abre só para quem tem acesso, enquanto pilot/active e ligada.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 0, 'instância nasce desligada');
reset role;
update private.eva_product_tenants set enabled = true where id = (select id from registry_t1);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 0, 'instância ligada não abre com o produto desligado');
reset role;
insert into private.eva_product_switches(product_id, enabled, reason)
select id, true, 'Liga de teste' from public.eva_products where code = 'GESTORFLOW';
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 1, 'usuário do cliente com acesso abre a instância ligada');
reset role;
select ok(private.eva_product_tenant_is_open((select id from registry_t1)), 'instância ligada abre (checagem só da instância)');
set local role authenticated;
select ok(public.eva_my_product_instances(null)->0->>'clientLeadId' is null, 'usuário do cliente não vê dados de gestão');
select is(public.eva_my_product_instances('GESTORFLOW')#>>'{0,domains,0,hostname}', 'cliente-k.example.com', 'domínio é guardado em minúsculas');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a5"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 0, 'membro do cliente sem acesso ao produto não abre');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a3"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances(null)), 0, 'gestor de outra operadora não abre instância de cliente alheio');
reset role;

-- Serviço do produto confere pela referência externa.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_product_tenant_access_for_actor('97100000-0000-4000-8000-0000000000a4', 'GESTORFLOW', 'gestor_organization',
  '97100000-0000-4000-8000-0000000000c1')->>'canOpen', 'true', 'serviço confirma acesso do usuário do cliente');
select is(public.eva_product_tenant_access_for_actor('97100000-0000-4000-8000-0000000000a5', 'GESTORFLOW', 'gestor_organization',
  '97100000-0000-4000-8000-0000000000c1')->>'canOpen', 'false', 'service_role não vira atalho: usuário sem acesso continua sem acesso');
reset role;

-- Suspensa não abre; encerrada não volta.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select lives_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', (select id from registry_t1), '{"status":"suspended"}'::jsonb, 'Suspensão de teste')$$, 'gestor suspende');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 0, 'instância suspensa não abre');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97100000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select lives_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', (select id from registry_t1), '{"status":"closed"}'::jsonb, 'Encerramento de teste')$$, 'gestor encerra');
select throws_ok($$select public.eva_product_tenant_upsert('97100000-0000-4000-8000-0000000000e1', (select id from registry_t1), '{"status":"active"}'::jsonb, 'Reabrir')$$,
  '55000', 'eva_product_tenant_closed', 'instância encerrada não reabre');
select ok(jsonb_array_length(public.eva_product_tenant_history((select id from registry_t1))) >= 5, 'cada mudança fica no histórico');
select is(public.eva_product_tenant_history((select id from registry_t1))->0->>'type', 'tenant.status_changed', 'último evento é a mudança de status');
reset role;

-- Histórico append-only, até para o dono do banco.
select throws_ok($$update private.eva_product_tenant_events set reason = 'alterado' where tenant_id = (select id from registry_t1)$$,
  '55000', 'eva_product_tenant_events_append_only', 'histórico não é alterado');
select throws_ok($$delete from private.eva_product_tenant_events where tenant_id = (select id from registry_t1)$$,
  '55000', 'eva_product_tenant_events_append_only', 'histórico não é apagado');
select throws_ok($$insert into private.eva_product_tenants(product_id, operator_empresa_id, client_empresa_id, slug, display_name)
  select id, '97100000-0000-4000-8000-0000000000e1', '97100000-0000-4000-8000-0000000000e1', 'legado', 'Legado'
  from public.eva_products where code = 'CARDAPIO_DIGITAL'$$,
  '22023', 'eva_product_tenant_requires_canonical_product', 'registro só aceita produto canônico');

select * from finish();
rollback;
