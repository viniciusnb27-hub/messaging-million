-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/106_public_entry_limits.test.sql
begin;
select plan(34);

-- ---------------------------------------------------------------------------
-- Estrutura, RLS e privilégios
-- ---------------------------------------------------------------------------

select has_table('gestor', 'public_entry_attempts', 'tabela de tentativas existe');
select ok(
  (select c.relrowsecurity from pg_class c where c.oid = 'gestor.public_entry_attempts'::regclass),
  'RLS ativa nas tentativas'
);
select policies_are('gestor', 'public_entry_attempts', array['gestor_deny_client_access']::name[], 'nenhuma política que libere: só service_role');
select table_privs_are('gestor', 'public_entry_attempts', 'anon', array[]::text[], 'anon sem acesso');
select table_privs_are('gestor', 'public_entry_attempts', 'authenticated', array[]::text[], 'authenticated sem acesso');
select has_function('gestor', 'public_onboarding_submit', array['jsonb'], 'função de autocadastro existe');
select is_definer('gestor', 'public_onboarding_submit', array['jsonb'], 'autocadastro é security definer');
select ok(
  not has_function_privilege('anon', 'gestor.public_onboarding_submit(jsonb)', 'execute'),
  'anon não chama o autocadastro direto'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.public_onboarding_submit(jsonb)', 'execute'),
  'authenticated não chama o autocadastro direto'
);
select ok(
  has_function_privilege('service_role', 'gestor.public_onboarding_submit(jsonb)', 'execute'),
  'service_role chama o autocadastro'
);
select ok(
  not has_function_privilege('anon', 'gestor.public_entry_attempts_cleanup(integer)', 'execute'),
  'anon não chama a limpeza'
);
select ok(
  (select p.proconfig @> array['search_path=""'] from pg_proc p
   where p.oid = 'gestor.public_onboarding_submit(jsonb)'::regprocedure),
  'autocadastro com search_path vazio'
);

-- ---------------------------------------------------------------------------
-- Dados fictícios: duas empresas, só a primeira com autocadastro ligado.
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('10600000-0000-4000-8000-00000000000a', 'Funerária Teste A Ltda', 'Teste A', 'pgtap-entrada-a'),
  ('10600000-0000-4000-8000-00000000000b', 'Locadora Teste B Ltda', 'Teste B', 'pgtap-entrada-b');

insert into gestor.platform_tenants (organization_id, slug, status, config) values
  ('10600000-0000-4000-8000-00000000000a', 'pgtap-entrada-a', 'ACTIVE', jsonb_build_object(
    'domains', jsonb_build_array(
      jsonb_build_object('hostname', 'gestao.teste-a.test', 'kind', 'APP'),
      jsonb_build_object('hostname', 'cadastro.teste-a.test', 'kind', 'ONBOARDING')
    ),
    'modules', jsonb_build_array('dashboard', 'public_onboarding')
  )),
  ('10600000-0000-4000-8000-00000000000b', 'pgtap-entrada-b', 'ACTIVE', jsonb_build_object(
    'domains', jsonb_build_array(jsonb_build_object('hostname', 'cadastro.teste-b.test', 'kind', 'ONBOARDING')),
    'modules', jsonb_build_array('dashboard')
  ));

create temporary table l8_input as
select jsonb_build_object(
  'hostname', 'cadastro.teste-a.test',
  'ipHash', repeat('a', 64),
  'phoneHash', repeat('b', 64),
  'ipLimit', 3,
  'phoneLimit', 2,
  'windowSeconds', 3600,
  'customerName', 'Cliente Ficticio',
  'contactMasked', '***0000',
  'encryptedContact', 'v1.teste.teste',
  'interestedProducts', jsonb_build_array('FUNERAL'),
  'offerCode', 'FUNERAL_ONLY',
  'referralCode', 'VEND-B',
  'contactHash', repeat('c', 64),
  'requestId', 'req-pgtap',
  'consent', jsonb_build_object('type', 'PRIVACY_NOTICE', 'status', 'GRANTED', 'version', 'teste')
) as value;

-- ---------------------------------------------------------------------------
-- Empresa pelo domínio e módulo
-- ---------------------------------------------------------------------------

select is(
  gestor.public_onboarding_submit((select value from l8_input))->>'status',
  'CREATED',
  'domínio de autocadastro com módulo cria o interesse'
);
select is(
  (select organization_id from gestor.sales_intents where metadata->>'requestId' = 'req-pgtap'),
  '10600000-0000-4000-8000-00000000000a'::uuid,
  'interesse gravado na empresa do domínio'
);
select is(
  (select seller_id from gestor.sales_intents where metadata->>'requestId' = 'req-pgtap'),
  null::uuid,
  'código de vendedor desconhecido vira cadastro sem vendedor'
);
select is(
  (select metadata->'consent'->>'status' from gestor.sales_intents where metadata->>'requestId' = 'req-pgtap'),
  'GRANTED',
  'consentimento gravado no interesse'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object(
    'hostname', 'CADASTRO.TESTE-A.TEST', 'phoneHash', repeat('d', 64), 'requestId', 'req-upper'
  ) from l8_input))->>'status',
  'CREATED',
  'domínio é comparado sem diferenciar maiúsculas'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object(
    'hostname', 'gestao.teste-a.test', 'ipHash', repeat('1', 64)
  ) from l8_input))->>'status',
  'UNAVAILABLE',
  'domínio do app (não ONBOARDING) é recusado'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object(
    'hostname', 'cadastro.teste-b.test', 'ipHash', repeat('2', 64)
  ) from l8_input))->>'status',
  'UNAVAILABLE',
  'empresa sem o módulo public_onboarding é recusada'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object(
    'hostname', 'nao-existe.test', 'ipHash', repeat('3', 64)
  ) from l8_input))->>'status',
  'UNAVAILABLE',
  'domínio desconhecido é recusado com a mesma resposta'
);
select is(
  (select count(*)::integer from gestor.sales_intents where organization_id = '10600000-0000-4000-8000-00000000000b'),
  0,
  'nada gravado na empresa sem o módulo'
);
select throws_like(
  $$ select gestor.public_onboarding_submit((select value || '{"ipHash":"nao-e-hash"}'::jsonb from l8_input)) $$,
  '%public_onboarding_invalid_input%',
  'hash fora do formato é recusado'
);
select throws_like(
  $$ select gestor.public_onboarding_submit((select value || '{"hostname":"x/../y"}'::jsonb from l8_input)) $$,
  '%public_onboarding_invalid_input%',
  'hostname inválido é recusado'
);

-- ---------------------------------------------------------------------------
-- Limites
-- ---------------------------------------------------------------------------

-- Telefone 'b' já tem 1 tentativa; limite 2 por empresa.
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object('ipHash', repeat('4', 64)) from l8_input))->>'status',
  'CREATED',
  'segunda tentativa do mesmo telefone ainda passa'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object('ipHash', repeat('5', 64)) from l8_input))->>'status',
  'RATE_LIMITED',
  'terceira tentativa do mesmo telefone é limitada'
);
-- IP 'a' já tem 2 tentativas aceitas; limite 3.
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object('phoneHash', repeat('e', 64)) from l8_input))->>'status',
  'CREATED',
  'terceira tentativa do mesmo IP passa'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object('phoneHash', repeat('f', 64)) from l8_input))->>'status',
  'RATE_LIMITED',
  'quarta tentativa do mesmo IP é limitada'
);
-- Teto da empresa: 4 cadastros aceitos até aqui (telefones b, d, b, e).
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object(
    'ipHash', repeat('6', 64), 'phoneHash', repeat('7', 64), 'orgLimit', 4
  ) from l8_input))->>'status',
  'RATE_LIMITED',
  'teto da empresa limita mesmo com IP e telefone novos'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object(
    'ipHash', repeat('6', 64), 'phoneHash', repeat('7', 64), 'orgLimit', 5, 'requestId', 'req-teto'
  ) from l8_input))->>'status',
  'CREATED',
  'abaixo do teto da empresa o cadastro passa'
);
select is(
  gestor.public_onboarding_submit((select value || jsonb_build_object(
    'hostname', 'cadastro.teste-b.test', 'ipHash', repeat('8', 64), 'phoneHash', repeat('9', 64), 'orgLimit', 1
  ) from l8_input))->>'status',
  'UNAVAILABLE',
  'empresa sem o módulo continua recusada igual, mesmo com teto baixo'
);
-- IP com domínio desconhecido também conta para o limite.
select is(
  (select count(*)::integer from gestor.public_entry_attempts
   where subject_kind = 'IP' and subject_hash = repeat('3', 64) and outcome = 'UNAVAILABLE'),
  1,
  'tentativa em domínio desconhecido conta no limite do IP'
);
select ok(
  not exists (select 1 from gestor.public_entry_attempts where subject_hash !~ '^[0-9a-f]{64}$'),
  'só hashes ficam gravados'
);

-- ---------------------------------------------------------------------------
-- Limpeza
-- ---------------------------------------------------------------------------

update gestor.public_entry_attempts
set attempted_at = timezone('utc', now()) - interval '3 days'
where subject_hash = repeat('3', 64);
select is(gestor.public_entry_attempts_cleanup(172800), 1, 'limpeza apaga tentativas antigas');
select is(
  (select count(*)::integer from gestor.public_entry_attempts where subject_hash = repeat('3', 64)),
  0,
  'tentativa antiga não existe mais'
);

select * from finish();
rollback;
