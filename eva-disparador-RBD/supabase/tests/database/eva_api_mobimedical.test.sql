-- API MobiMedical: grants, RLS e gate do vínculo de empresa.
begin;

create extension if not exists pgtap with schema extensions;

select plan(16);

-- Tabelas privadas, com RLS e sem acesso direto.
select has_table('private', 'eva_api_mm_companies', 'vínculo parceiro-contrato fica em private');
select has_table('private', 'eva_api_mm_lives', 'vidas da API ficam em private');
select has_table('private', 'eva_api_idempotency', 'idempotência fica em private');
select ok(
  (select bool_and(relrowsecurity) from pg_class where oid in (
    'private.eva_api_mm_companies'::regclass,
    'private.eva_api_mm_lives'::regclass,
    'private.eva_api_idempotency'::regclass)),
  'as três tabelas têm RLS'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_api_mm_lives', 'SELECT')
  and not has_table_privilege('service_role', 'private.eva_api_mm_lives', 'SELECT'),
  'ninguém lê vidas da API direto na tabela'
);

-- RPCs da API: só service_role (a Edge), nunca usuário logado ou anônimo.
select ok(
  has_function_privilege('service_role', 'public.eva_api_mm_lives_list(uuid, uuid, uuid, integer, uuid, text, text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_api_mm_lives_list(uuid, uuid, uuid, integer, uuid, text, text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_api_mm_lives_list(uuid, uuid, uuid, integer, uuid, text, text)', 'EXECUTE'),
  'listar vidas: só service_role'
);
select ok(
  has_function_privilege('service_role', 'public.eva_api_mm_life_get(uuid, uuid, uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_api_mm_life_get(uuid, uuid, uuid)', 'EXECUTE'),
  'ler vida: só service_role'
);
select ok(
  has_function_privilege('service_role', 'public.eva_api_mm_life_add(uuid, uuid, uuid, text, text, text, text, text, text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_api_mm_life_add(uuid, uuid, uuid, text, text, text, text, text, text)', 'EXECUTE'),
  'incluir vida: só service_role'
);
select ok(
  has_function_privilege('service_role', 'public.eva_api_mm_life_cancel(uuid, uuid, uuid, text, text, text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_api_mm_life_cancel(uuid, uuid, uuid, text, text, text)', 'EXECUTE'),
  'cancelar vida: só service_role'
);
select ok(
  has_function_privilege('service_role', 'public.eva_api_mm_eligibility_check(uuid, uuid, text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_api_mm_eligibility_check(uuid, uuid, text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_api_mm_eligibility_check(uuid, uuid, text)', 'EXECUTE'),
  'elegibilidade: só service_role'
);

-- Vínculo de empresa: usuário logado chama, mas o gate C-Level barra; anônimo nem chama.
select ok(
  not has_function_privilege('anon', 'public.eva_api_mm_company_link(uuid, uuid, text, boolean, text)', 'EXECUTE'),
  'anônimo não vincula empresa'
);
select throws_ok(
  $$ select public.eva_api_mm_company_link(gen_random_uuid(), gen_random_uuid(), 'x', true, 'teste') $$,
  '42501',
  'sg_lives_admin_required',
  'sem usuário C-Level o vínculo é negado antes de ler parceiro ou contrato'
);

-- Helpers privados não são chamáveis de fora.
select ok(
  not has_function_privilege('authenticated', 'private.eva_api_mm_contract_lives(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_api_mm_contract_lives(uuid)', 'EXECUTE'),
  'lista do contrato é interna'
);
select ok(
  not has_function_privilege('authenticated', 'private.eva_api_idempotency_begin(uuid, text, text)', 'EXECUTE'),
  'idempotência é interna'
);

-- Todas as funções novas fixam search_path vazio.
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where p.proname like 'eva_api_mm_%' or p.proname in ('eva_api_mm_company_link', 'eva_api_idempotency_begin'))
  ,
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (p.proname like 'eva_api_mm_%' or p.proname in ('eva_api_mm_company_link', 'eva_api_idempotency_begin'))
      and p.proconfig @> array['search_path=""']),
  'toda função nova tem search_path vazio'
);

-- Um parceiro não toma o contrato de outro: unicidade do vínculo.
select ok(
  exists (select 1 from pg_indexes where schemaname = 'private' and tablename = 'eva_api_mm_companies'
    and indexdef ilike '%unique%partner_id%external_id%'),
  'external_id é único por parceiro'
);

select * from finish();
rollback;
