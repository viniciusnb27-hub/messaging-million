-- API Cardápio: grants, RLS, gate do vínculo parceiro-loja e isolamento entre parceiros.
begin;

create extension if not exists pgtap with schema extensions;

select plan(23);

-- Estrutura: tabelas privadas, com RLS e sem acesso direto.
select has_table('private', 'eva_api_cd_stores', 'vínculo parceiro-loja fica em private');
select has_table('private', 'eva_api_cd_store_audit', 'auditoria do vínculo fica em private');
select has_table('private', 'eva_api_cd_orders', 'pedidos da API ficam em private');
select ok(
  (select bool_and(relrowsecurity) from pg_class where oid in (
    'private.eva_api_cd_stores'::regclass,
    'private.eva_api_cd_store_audit'::regclass,
    'private.eva_api_cd_orders'::regclass)),
  'as três tabelas têm RLS'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_api_cd_stores', 'SELECT')
  and not has_table_privilege('service_role', 'private.eva_api_cd_stores', 'SELECT')
  and not has_table_privilege('service_role', 'private.eva_api_cd_orders', 'SELECT'),
  'ninguém lê o vínculo nem os pedidos da API direto na tabela'
);

-- RPCs da API: só service_role (a Edge), nunca usuário logado ou anônimo.
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'eva_api_cd\_%' and p.proname <> 'eva_api_cd_store_link'
      and has_function_privilege('service_role', p.oid, 'EXECUTE')),
  16,
  'as 16 RPCs da API executam como service_role'
);
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'eva_api_cd\_%' and p.proname <> 'eva_api_cd_store_link'
      and (has_function_privilege('authenticated', p.oid, 'EXECUTE')
        or has_function_privilege('anon', p.oid, 'EXECUTE'))),
  0,
  'nenhuma RPC da API executa como authenticated ou anon'
);
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private' and p.proname like 'eva_api_cd\_%'
      and (has_function_privilege('authenticated', p.oid, 'EXECUTE')
        or has_function_privilege('anon', p.oid, 'EXECUTE')
        or has_function_privilege('service_role', p.oid, 'EXECUTE'))),
  0,
  'helpers privados não são chamáveis de fora'
);
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'eva_api_cd\_%'
      and not (p.proconfig @> array['search_path=""'])),
  0,
  'toda função nova tem search_path vazio'
);

-- Vínculo: authenticated chama, mas o gate C-Level barra; anônimo nem chama.
select ok(
  has_function_privilege('authenticated', 'public.eva_api_cd_store_link(uuid, uuid, boolean, text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_api_cd_store_link(uuid, uuid, boolean, text)', 'EXECUTE'),
  'vínculo: authenticated sim, anon não'
);
select throws_ok(
  $$ select public.eva_api_cd_store_link(gen_random_uuid(), gen_random_uuid(), true, 'motivo de teste') $$,
  '42501',
  'api_cd_admin_required',
  'sem usuário C-Level o vínculo é negado antes de ler parceiro ou loja'
);

-- Fixtures: um tenant da EVA, dois parceiros, duas lojas, um vínculo cada.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'cd000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'api-cardapio@example.test', 'not-used-in-tests',
  now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
) on conflict (id) do nothing;
insert into public.crm_empresas (id, name, slug)
values ('cd000000-0000-4000-8000-000000000010', 'API Cardapio Test', 'api-cardapio-test');
insert into private.eva_api_partners (id, empresa_id, name) values
  ('cd000000-0000-4000-8000-000000000021', 'cd000000-0000-4000-8000-000000000010', 'Parceiro A'),
  ('cd000000-0000-4000-8000-000000000022', 'cd000000-0000-4000-8000-000000000010', 'Parceiro B');
insert into private.eva_api_clients (
  id, empresa_id, partner_id, partner_name, environment, client_id, secret_hash, secret_last4,
  scopes, status, created_by
) values
  ('cd000000-0000-4000-8000-000000000031', 'cd000000-0000-4000-8000-000000000010',
   'cd000000-0000-4000-8000-000000000021', 'Parceiro A', 'production', 'yat_cd_test_a', 'x', '0000',
   array['cardapio.stores.read'], 'authorized', 'cd000000-0000-4000-8000-000000000001'),
  ('cd000000-0000-4000-8000-000000000032', 'cd000000-0000-4000-8000-000000000010',
   'cd000000-0000-4000-8000-000000000022', 'Parceiro B', 'production', 'yat_cd_test_b', 'x', '0000',
   array['cardapio.stores.read'], 'authorized', 'cd000000-0000-4000-8000-000000000001'),
  ('cd000000-0000-4000-8000-000000000033', 'cd000000-0000-4000-8000-000000000010',
   'cd000000-0000-4000-8000-000000000021', 'Parceiro A', 'sandbox', 'yat_cd_test_a_sb', 'x', '0000',
   array['cardapio.stores.read'], 'authorized', 'cd000000-0000-4000-8000-000000000001');
insert into pedidos.tenants (id, name, slug)
values ('cd000000-0000-4000-8000-000000000041', 'Tenant CD Test', 'tenant-cd-test');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('cd000000-0000-4000-8000-000000000051', 'cd000000-0000-4000-8000-000000000041', 'Loja A', 'loja-cd-a'),
  ('cd000000-0000-4000-8000-000000000052', 'cd000000-0000-4000-8000-000000000041', 'Loja B', 'loja-cd-b'),
  ('cd000000-0000-4000-8000-000000000053', 'cd000000-0000-4000-8000-000000000041', 'Loja C', 'loja-cd-c');
insert into private.eva_api_cd_stores (partner_id, restaurant_id, created_by) values
  ('cd000000-0000-4000-8000-000000000021', 'cd000000-0000-4000-8000-000000000051',
   'cd000000-0000-4000-8000-000000000001'),
  ('cd000000-0000-4000-8000-000000000022', 'cd000000-0000-4000-8000-000000000052',
   'cd000000-0000-4000-8000-000000000001');

-- Isolamento parceiro -> loja.
select is(
  (select (private.eva_api_cd_store(
    'cd000000-0000-4000-8000-000000000031', 'cd000000-0000-4000-8000-000000000010',
    'cd000000-0000-4000-8000-000000000051')).id),
  'cd000000-0000-4000-8000-000000000051'::uuid,
  'parceiro A alcança a própria loja'
);
select is(
  (select (private.eva_api_cd_store(
    'cd000000-0000-4000-8000-000000000031', 'cd000000-0000-4000-8000-000000000010',
    'cd000000-0000-4000-8000-000000000052')).id),
  null::uuid,
  'parceiro A não alcança a loja do parceiro B'
);
select is(
  (select (private.eva_api_cd_store(
    'cd000000-0000-4000-8000-000000000031', 'cd000000-0000-4000-8000-000000000010',
    'cd000000-0000-4000-8000-000000000053')).id),
  null::uuid,
  'loja sem vínculo não aparece para ninguém'
);
select is(
  (select (private.eva_api_cd_store(
    'cd000000-0000-4000-8000-000000000031', 'cd000000-0000-4000-8000-000000000099',
    'cd000000-0000-4000-8000-000000000051')).id),
  null::uuid,
  'tenant errado no token não alcança a loja'
);
select is(
  (select (private.eva_api_cd_store(
    'cd000000-0000-4000-8000-000000000033', 'cd000000-0000-4000-8000-000000000010',
    'cd000000-0000-4000-8000-000000000051')).id),
  null::uuid,
  'credencial sandbox do mesmo parceiro não alcança a loja real'
);
select is(
  public.eva_api_cd_stores_list('cd000000-0000-4000-8000-000000000031',
    'cd000000-0000-4000-8000-000000000010', 50, null) #>> '{data,0,id}',
  'cd000000-0000-4000-8000-000000000051',
  'a lista traz a loja do parceiro A'
);
select is(
  jsonb_array_length(public.eva_api_cd_stores_list('cd000000-0000-4000-8000-000000000031',
    'cd000000-0000-4000-8000-000000000010', 50, null) -> 'data'),
  1,
  'a lista do parceiro A tem só uma loja'
);
select is(
  public.eva_api_cd_store_get('cd000000-0000-4000-8000-000000000031',
    'cd000000-0000-4000-8000-000000000010', 'cd000000-0000-4000-8000-000000000052') ->> 'error',
  'store_not_found',
  'ler loja de outro parceiro dá store_not_found'
);
select is(
  public.eva_api_cd_order_get('cd000000-0000-4000-8000-000000000031',
    'cd000000-0000-4000-8000-000000000010', gen_random_uuid()) ->> 'error',
  'order_not_found',
  'pedido inexistente ou de outra loja dá order_not_found'
);

-- Loja desligada no vínculo some na hora.
update private.eva_api_cd_stores set enabled = false
  where restaurant_id = 'cd000000-0000-4000-8000-000000000051';
select is(
  (select (private.eva_api_cd_store(
    'cd000000-0000-4000-8000-000000000031', 'cd000000-0000-4000-8000-000000000010',
    'cd000000-0000-4000-8000-000000000051')).id),
  null::uuid,
  'vínculo desligado esconde a loja'
);

-- Uma loja não vai para dois parceiros.
select throws_ok(
  $$ insert into private.eva_api_cd_stores (partner_id, restaurant_id, created_by)
     values ('cd000000-0000-4000-8000-000000000022', 'cd000000-0000-4000-8000-000000000051',
             'cd000000-0000-4000-8000-000000000001') $$,
  '23505',
  null,
  'a loja pertence a um só parceiro'
);

-- Vínculo com loja de outro tenant: mesmo o dono C-Level é barrado antes de gravar.
insert into public.user_roles (user_id, role)
values ('cd000000-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'cd000000-0000-4000-8000-000000000001', true,
  'cd000000-0000-4000-8000-000000000001', 'pgTAP owner fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id,
      active = true,
      appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason,
      revoked_at = null,
      revoked_by = null,
      revocation_reason = null;
select set_config('request.jwt.claims',
  '{"sub":"cd000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $q$ select public.eva_api_cd_store_link(
    'cd000000-0000-4000-8000-000000000031', 'cd000000-0000-4000-8000-000000000053', true,
    'teste de tenant') $q$,
  '23503',
  'api_cd_store_tenant_mismatch',
  'loja de instância que não é da empresa da credencial não é vinculada'
);
reset role;

select * from finish();
rollback;
