begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Dono (O), gestor GestorFlow da operadora A (M), gestor GestorFlow da operadora B (N),
-- usuário do cliente K com acesso (C).
insert into auth.users(id, email) values
  ('97200000-0000-4000-8000-0000000000a1', 'switch-owner@example.invalid'),
  ('97200000-0000-4000-8000-0000000000a2', 'switch-manager-a@example.invalid'),
  ('97200000-0000-4000-8000-0000000000a3', 'switch-manager-b@example.invalid'),
  ('97200000-0000-4000-8000-0000000000a4', 'switch-client-user@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97200000-0000-4000-8000-0000000000a1', true), ('97200000-0000-4000-8000-0000000000a2', true),
  ('97200000-0000-4000-8000-0000000000a3', true), ('97200000-0000-4000-8000-0000000000a4', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97200000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97200000-0000-4000-8000-0000000000a1', 'Synthetic switch test')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug, active) values
  ('97200000-0000-4000-8000-0000000000e1', 'Switch Operadora A', 'switch-operadora-a', true),
  ('97200000-0000-4000-8000-0000000000e2', 'Switch Operadora B', 'switch-operadora-b', true),
  ('97200000-0000-4000-8000-0000000000e3', 'Switch Cliente K', 'switch-cliente-k', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000a2', 'operator', true),
  ('97200000-0000-4000-8000-0000000000e2', '97200000-0000-4000-8000-0000000000a3', 'operator', true),
  ('97200000-0000-4000-8000-0000000000e3', '97200000-0000-4000-8000-0000000000a4', 'operator', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000a2', 'product.gestorflow.manage', 'grant', 'Synthetic'),
  ('97200000-0000-4000-8000-0000000000e2', '97200000-0000-4000-8000-0000000000a3', 'product.gestorflow.manage', 'grant', 'Synthetic');
insert into public.eva_user_product_access(user_id, empresa_id, product_id, access_status, can_open)
select '97200000-0000-4000-8000-0000000000a4', '97200000-0000-4000-8000-0000000000e3', id, 'enabled', true
from public.eva_products where code = 'GESTORFLOW';

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a1"}', true);
create temp table switch_t1 on commit drop as
select (public.eva_product_tenant_upsert('97200000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'GESTORFLOW', 'clientEmpresaId', '97200000-0000-4000-8000-0000000000e3',
    'slug', 'switch-cliente-k', 'displayName', 'Cliente K'), 'Cadastro de teste')->>'id')::uuid as id;
grant select on switch_t1 to public;

select ok(not has_function_privilege('anon', 'public.eva_product_switch_set(text,boolean,text)', 'EXECUTE'), 'anon não liga produto');
select ok(not has_function_privilege('anon', 'public.eva_product_tenant_set_enabled(uuid,boolean,text)', 'EXECUTE'), 'anon não liga cliente');

-- Gestor liga o cliente, mas o produto ainda está desligado.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select throws_ok($$select public.eva_product_switch_set('GESTORFLOW', true, 'Tentativa')$$, '42501', 'eva_product_switch_owner_required', 'gestor não liga o produto inteiro');
select throws_ok($$select public.eva_product_tenant_set_enabled((select id from switch_t1), true, '')$$, '22023', 'eva_product_registry_reason_required', 'liga/desliga exige motivo');
select is(public.eva_product_tenant_set_enabled((select id from switch_t1), true, 'Piloto liberado')->>'enabled', 'true', 'gestor da operadora liga o cliente');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a3"}', true);
set local role authenticated;
select throws_ok($$select public.eva_product_tenant_set_enabled((select id from switch_t1), false, 'Tentativa')$$, '42501', 'eva_product_registry_access_denied', 'gestor de outra operadora não desliga o cliente');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 0, 'produto desligado: cliente ligado não abre');
select throws_ok($$select public.eva_product_switch_history('GESTORFLOW')$$, '42501', 'eva_product_switch_owner_required', 'usuário comum não lê o histórico do produto');
reset role;

-- Dono liga o produto.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;
select is(public.eva_product_switch_set('gestorflow', true, 'Liberação do GestorFlow')->>'enabled', 'true', 'dono liga o produto');
select is(public.eva_product_switch_history('GESTORFLOW')->0->>'type', 'product.switched_on', 'liga do produto fica no histórico');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 1, 'produto e cliente ligados: abre');
reset role;

-- Desligar o cliente fecha só ele; desligar o produto fecha todos.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select is(public.eva_product_tenant_set_enabled((select id from switch_t1), false, 'Pausa do cliente')->>'enabled', 'false', 'gestor desliga o cliente');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 0, 'cliente desligado não abre');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select lives_ok($$select public.eva_product_tenant_set_enabled((select id from switch_t1), true, 'Volta do cliente')$$, 'gestor religa o cliente');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;
select lives_ok($$select public.eva_product_switch_set('GESTORFLOW', false, 'Parada geral')$$, 'dono desliga o produto');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_my_product_instances('GESTORFLOW')), 0, 'produto desligado fecha todas as instâncias');
reset role;

-- Encerrada não liga; histórico registra cada passo.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select lives_ok($$select public.eva_product_tenant_upsert('97200000-0000-4000-8000-0000000000e1', (select id from switch_t1), '{"status":"closed"}'::jsonb, 'Encerramento')$$, 'gestor encerra');
select throws_ok($$select public.eva_product_tenant_set_enabled((select id from switch_t1), true, 'Tentativa')$$, '55000', 'eva_product_tenant_closed', 'instância encerrada não liga');
select is((select count(*)::int from jsonb_array_elements(public.eva_product_tenant_history((select id from switch_t1))) e
  where e->>'type' in ('tenant.switched_on', 'tenant.switched_off')), 3, 'cada liga/desliga do cliente fica no histórico');
reset role;

-- As telas do registro nascem desligadas.
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.produtos_instancias'),
  false, 'flag da tela Clientes e instâncias nasce desligada');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.login_unico_contexto'),
  false, 'flag do login único nasce desligada');

select * from finish();
rollback;
