begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Dono (O), atendente com product.gestorflow.support na operadora A (P), atendente da
-- operadora B (N), admin do cliente K (K), usuário comum do cliente K (C).
insert into auth.users(id, email) values
  ('97300000-0000-4000-8000-0000000000a1', 'support-owner@example.invalid'),
  ('97300000-0000-4000-8000-0000000000a2', 'support-agent-a@example.invalid'),
  ('97300000-0000-4000-8000-0000000000a3', 'support-agent-b@example.invalid'),
  ('97300000-0000-4000-8000-0000000000a4', 'support-client-admin@example.invalid'),
  ('97300000-0000-4000-8000-0000000000a5', 'support-client-user@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97300000-0000-4000-8000-0000000000a1', true), ('97300000-0000-4000-8000-0000000000a2', true),
  ('97300000-0000-4000-8000-0000000000a3', true), ('97300000-0000-4000-8000-0000000000a4', true),
  ('97300000-0000-4000-8000-0000000000a5', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97300000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97300000-0000-4000-8000-0000000000a1', 'Synthetic support test')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug, active) values
  ('97300000-0000-4000-8000-0000000000e1', 'Suporte Operadora A', 'suporte-operadora-a', true),
  ('97300000-0000-4000-8000-0000000000e2', 'Suporte Operadora B', 'suporte-operadora-b', true),
  ('97300000-0000-4000-8000-0000000000e3', 'Suporte Cliente K', 'suporte-cliente-k', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('97300000-0000-4000-8000-0000000000e1', '97300000-0000-4000-8000-0000000000a2', 'operator', true),
  ('97300000-0000-4000-8000-0000000000e2', '97300000-0000-4000-8000-0000000000a3', 'operator', true),
  ('97300000-0000-4000-8000-0000000000e3', '97300000-0000-4000-8000-0000000000a4', 'admin', true),
  ('97300000-0000-4000-8000-0000000000e3', '97300000-0000-4000-8000-0000000000a5', 'operator', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('97300000-0000-4000-8000-0000000000e1', '97300000-0000-4000-8000-0000000000a2', 'product.gestorflow.support', 'grant', 'Synthetic'),
  ('97300000-0000-4000-8000-0000000000e2', '97300000-0000-4000-8000-0000000000a3', 'product.gestorflow.support', 'grant', 'Synthetic');

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a1"}', true);
create temp table support_t1 on commit drop as
select (public.eva_product_tenant_upsert('97300000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('productCode', 'GESTORFLOW', 'clientEmpresaId', '97300000-0000-4000-8000-0000000000e3',
    'slug', 'suporte-cliente-k', 'displayName', 'Cliente K', 'externalKind', 'gestor_organization',
    'externalRef', 'org-k'), 'Cadastro de teste')->>'id')::uuid as id;
grant select on support_t1 to public;
create temp table support_ids(label text primary key, id uuid) on commit drop;
grant select, insert on support_ids to public;

select ok(not has_table_privilege('authenticated', 'private.eva_product_support_sessions', 'SELECT'), 'authenticated não lê sessões direto');
select ok(not has_function_privilege('anon', 'public.eva_product_support_start(uuid,text,text,integer,text)', 'EXECUTE'), 'anon não abre suporte');

-- Instância desligada não recebe suporte.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select throws_ok($$select public.eva_product_support_start((select id from support_t1), 'read', 'Cliente relatou erro no caixa', 30)$$,
  '55000', 'eva_product_support_tenant_unavailable', 'instância desligada não recebe suporte');
reset role;
update private.eva_product_tenants set enabled = true where id = (select id from support_t1);

-- Instância ligada com o produto desligado no registro central também não recebe suporte.
insert into private.eva_product_switches(product_id, enabled, reason)
select product_id, false, 'Synthetic support test' from private.eva_product_tenants where id = (select id from support_t1)
on conflict (product_id) do update set enabled = false;
set local role authenticated;
select throws_ok($$select public.eva_product_support_start((select id from support_t1), 'read', 'Cliente relatou erro no caixa', 30)$$,
  '55000', 'eva_product_support_tenant_unavailable', 'produto desligado não recebe suporte');
reset role;
update private.eva_product_switches set enabled = true
where product_id = (select product_id from private.eva_product_tenants where id = (select id from support_t1));

-- Atendente da operadora A abre leitura; motivo e duração são conferidos.
set local role authenticated;
select throws_ok($$select public.eva_product_support_start((select id from support_t1), 'read', 'curto', 30)$$,
  '22023', 'eva_product_support_reason_required', 'motivo curto é recusado');
select throws_ok($$select public.eva_product_support_start((select id from support_t1), 'read', 'Cliente relatou erro no caixa', 600)$$,
  '22023', 'eva_product_support_duration_invalid', 'mais de 4 horas é recusado');
insert into support_ids
select 'read', (public.eva_product_support_start((select id from support_t1), 'read', 'Cliente relatou erro no caixa', 30, 'CH-1')->>'id')::uuid;
select is(public.eva_my_support_sessions()->0->>'status', 'active', 'leitura começa ativa');
reset role;

-- Atendente da operadora B e usuário comum do cliente não entram.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a3"}', true);
set local role authenticated;
select throws_ok($$select public.eva_product_support_start((select id from support_t1), 'read', 'Tentativa de outra operadora', 30)$$,
  '42501', 'eva_product_support_access_denied', 'atendente de outra operadora não abre suporte');
select throws_ok($$select public.eva_product_support_end((select id from support_ids where label = 'read'), 'Tentativa')$$,
  '42501', 'eva_product_support_access_denied', 'atendente de outra operadora não encerra sessão alheia');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a5"}', true);
set local role authenticated;
select throws_ok($$select public.eva_product_support_sessions((select id from support_t1))$$,
  '42501', 'eva_product_support_access_denied', 'usuário comum do cliente não lista sessões');
reset role;

-- O produto vê a sessão de suporte pelo serviço; registra a ação.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a2', 'GESTORFLOW', 'gestor_organization', 'org-k')#>>'{support,scope}',
  'read', 'serviço do produto vê o suporte de leitura');
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a2', 'GESTORFLOW', 'gestor_organization', 'org-k')->>'canOpen',
  'false', 'suporte não vira acesso de cliente');
select lives_ok($$select public.eva_product_support_log((select id from support_ids where label = 'read'), 'cashier.viewed', '{"screen":"caixa"}'::jsonb)$$,
  'produto registra ação do suporte');
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a3', 'GESTORFLOW', 'gestor_organization', 'org-k')->'support',
  'null'::jsonb, 'atendente de outra operadora não tem sessão');
reset role;

-- Alterar dados pede aprovação do admin do cliente.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
insert into support_ids
select 'operate', (public.eva_product_support_start((select id from support_t1), 'operate', 'Corrigir cadastro duplicado do cliente', 60)->>'id')::uuid;
select is(public.eva_my_support_sessions()->0->>'status', 'requested', 'operar começa pendente');
select throws_ok($$select public.eva_product_support_decide((select id from support_ids where label = 'operate'), true, 'Eu mesmo')$$,
  '42501', 'eva_product_support_access_denied', 'atendente não aprova a própria sessão');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a2', 'GESTORFLOW', 'gestor_organization', 'org-k')->'support',
  'null'::jsonb, 'nova sessão substitui a leitura e ainda não vale sem aprovação');
select throws_ok($$select public.eva_product_support_log((select id from support_ids where label = 'operate'), 'customer.updated', '{}'::jsonb)$$,
  '55000', 'eva_product_support_session_inactive', 'sessão pendente não registra ação');
reset role;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(public.eva_product_support_decide((select id from support_ids where label = 'operate'), true, 'Autorizado pelo cliente')->>'status',
  'active', 'admin do cliente aprova');
select ok(jsonb_array_length(public.eva_product_support_sessions((select id from support_t1))) = 2, 'admin do cliente vê quem entrou');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a2', 'GESTORFLOW', 'gestor_organization', 'org-k')#>>'{support,scope}',
  'operate', 'sessão aprovada vale para operar');
reset role;

-- Vencida não vale; encerrada não vale.
update private.eva_product_support_sessions
set started_at = now() - interval '2 hours', expires_at = now() - interval '1 hour'
where id = (select id from support_ids where label = 'operate');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a2', 'GESTORFLOW', 'gestor_organization', 'org-k')->'support',
  'null'::jsonb, 'sessão vencida não vale');
reset role;
select is(private.eva_product_support_session_json((select id from support_ids where label = 'operate'))->>'status', 'expired', 'vencida aparece como expired');
update private.eva_product_support_sessions
set started_at = now(), expires_at = now() + interval '30 minutes'
where id = (select id from support_ids where label = 'operate');
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a4"}', true);
set local role authenticated;
select is(public.eva_product_support_end((select id from support_ids where label = 'operate'), 'Cliente encerrou')->>'status', 'ended', 'admin do cliente encerra');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a2', 'GESTORFLOW', 'gestor_organization', 'org-k')->'support',
  'null'::jsonb, 'sessão encerrada não vale');
reset role;

-- Perder a capacidade encerra o efeito na hora.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
insert into support_ids
select 'again', (public.eva_product_support_start((select id from support_t1), 'read', 'Conferir o caixa de novo', 30)->>'id')::uuid;
reset role;
delete from private.eva_user_capability_overrides
where user_id = '97300000-0000-4000-8000-0000000000a2' and capability = 'product.gestorflow.support';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_product_tenant_access_for_actor('97300000-0000-4000-8000-0000000000a2', 'GESTORFLOW', 'gestor_organization', 'org-k')->'support',
  'null'::jsonb, 'sem a capacidade, a sessão aberta deixa de valer');
reset role;

-- Histórico.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;
select ok((select count(*) from jsonb_array_elements(public.eva_product_tenant_history((select id from support_t1))) e
  where e->>'type' like 'support.%') >= 6, 'cada passo do suporte fica no histórico');
select is((select count(*)::int from jsonb_array_elements(public.eva_product_tenant_history((select id from support_t1))) e
  where e->>'type' = 'support.action'), 1, 'a ação registrada pelo produto fica no histórico');
reset role;

select * from finish();
rollback;
