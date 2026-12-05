-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/109_portal_attempts.test.sql
-- L21: segunda via e webhook do Asaas mais firmes (migration 202610190030).
--
-- Prova que:
--   * a tabela de tentativas da segunda via tem RLS, nenhuma política e nenhum
--     acesso para anon/authenticated; as funções são só do service_role;
--   * a busca por CPF tem limite por IP e por documento, conta buscas com ou
--     sem cliente, respeita a janela e não mistura empresas;
--   * o desafio isca (CPF que não é cliente) se comporta como o real:
--     código inválido, bloqueio no limite e, depois, expirado;
--   * o webhook do Asaas exige o token próprio da empresa com conta própria e
--     só aceita o token geral para quem usa a conta geral do projeto.
--
-- Dados fictícios. Roda como postgres; os hashes são textos inventados.
begin;
set local timezone to 'UTC';
select plan(38);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('10900000-0000-4000-8000-000000000001', 'Luto Teste L21 Ltda', 'Luto Teste L21', 'luto-teste-l21'),
  ('10900000-0000-4000-8000-000000000002', 'Revenda Teste L21 Ltda', 'Revenda Teste L21', 'revenda-teste-l21'),
  ('10900000-0000-4000-8000-000000000003', 'Conta Própria Sem Token Ltda', 'Sem Token L21', 'sem-token-l21'),
  ('10900000-0000-4000-8000-000000000004', 'Só Token Próprio Ltda', 'Só Token L21', 'so-token-l21');

-- ---------------------------------------------------------------------------
-- Estrutura e permissões
-- ---------------------------------------------------------------------------
select ok(
  (select relrowsecurity from pg_class where oid = 'gestor.public_payment_portal_attempts'::regclass),
  'RLS ativa nas tentativas da segunda via'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor' and tablename = 'public_payment_portal_attempts'
     and policyname <> 'gestor_deny_client_access'),
  0,
  'nenhuma política: só o service_role enxerga as tentativas'
);
select ok(
  not has_table_privilege('anon', 'gestor.public_payment_portal_attempts', 'select')
  and not has_table_privilege('anon', 'gestor.public_payment_portal_attempts', 'insert')
  and not has_table_privilege('authenticated', 'gestor.public_payment_portal_attempts', 'select')
  and not has_table_privilege('authenticated', 'gestor.public_payment_portal_attempts', 'insert'),
  'visitante e usuário logado não leem nem gravam tentativas'
);
select ok(
  not has_function_privilege('anon', 'gestor.public_payment_portal_register_lookup(uuid, text, text, text, integer, integer, integer)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.public_payment_portal_register_lookup(uuid, text, text, text, integer, integer, integer)', 'execute')
  and has_function_privilege('service_role', 'gestor.public_payment_portal_register_lookup(uuid, text, text, text, integer, integer, integer)', 'execute'),
  'registro de busca só para service_role'
);
select ok(
  not has_function_privilege('anon', 'gestor.public_payment_portal_finish_lookup(uuid, boolean, integer, timestamptz)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.public_payment_portal_finish_lookup(uuid, boolean, integer, timestamptz)', 'execute')
  and has_function_privilege('service_role', 'gestor.public_payment_portal_finish_lookup(uuid, boolean, integer, timestamptz)', 'execute'),
  'resultado da busca só para service_role'
);
select ok(
  not has_function_privilege('anon', 'gestor.public_payment_portal_verify_decoy(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.public_payment_portal_verify_decoy(uuid)', 'execute')
  and has_function_privilege('service_role', 'gestor.public_payment_portal_verify_decoy(uuid)', 'execute'),
  'conferência da isca só para service_role'
);
select ok(
  not has_function_privilege('anon', 'gestor.asaas_webhook_verify_token(uuid, text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.asaas_webhook_verify_token(uuid, text)', 'execute')
  and has_function_privilege('service_role', 'gestor.asaas_webhook_verify_token(uuid, text)', 'execute'),
  'verificação do token do webhook só para service_role'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'gestor'
     and p.proname in ('public_payment_portal_register_lookup', 'public_payment_portal_finish_lookup',
       'public_payment_portal_verify_decoy', 'asaas_webhook_verify_token')
     and p.prosecdef
     and p.proconfig @> array['search_path=""']),
  4,
  'as quatro funções são SECURITY DEFINER com search_path vazio'
);

-- ---------------------------------------------------------------------------
-- Limite por documento (5 na janela), com ou sem cliente
-- ---------------------------------------------------------------------------
select is(
  (select count(*)::integer from generate_series(1, 5) g
   where (gestor.public_payment_portal_register_lookup(
     '10900000-0000-4000-8000-000000000001', 'ip-doc-' || g, 'CPF', 'cpf-inexistente-1'
   )->>'allowed')::boolean),
  5,
  'cinco buscas do mesmo CPF inexistente, de IPs diferentes, passam'
);
select is(
  gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000001', 'ip-doc-6', 'CPF', 'cpf-inexistente-1'
  ),
  '{"allowed": false}'::jsonb,
  'a sexta busca do mesmo CPF é recusada, mesmo de outro IP'
);
select is(
  (select count(*)::integer from gestor.public_payment_portal_attempts
   where identifier_hash = 'cpf-inexistente-1'),
  5,
  'busca recusada não é gravada'
);
select ok(
  (gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000002', 'ip-doc-6', 'CPF', 'cpf-inexistente-1'
  )->>'allowed')::boolean,
  'o limite de uma empresa não bloqueia a outra'
);

-- ---------------------------------------------------------------------------
-- Limite por IP (10 na janela)
-- ---------------------------------------------------------------------------
select is(
  (select count(*)::integer from generate_series(1, 10) g
   where (gestor.public_payment_portal_register_lookup(
     '10900000-0000-4000-8000-000000000001', 'ip-varredura', 'CPF', 'cpf-varredura-' || g
   )->>'allowed')::boolean),
  10,
  'dez CPFs diferentes do mesmo IP passam'
);
select is(
  gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000001', 'ip-varredura', 'CPF', 'cpf-varredura-11'
  )->>'allowed',
  'false',
  'o 11º CPF do mesmo IP é recusado'
);
select is(
  gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000001', 'ip-varredura', 'CNPJ', 'cnpj-varredura-1',
    20, 5, 15
  )->>'allowed',
  'true',
  'o limite vem do chamador (configuração do portal)'
);

-- Fora da janela não conta.
update gestor.public_payment_portal_attempts
set created_at = timezone('utc', now()) - interval '1 hour'
where identifier_hash = 'cpf-inexistente-1';
select ok(
  (gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000001', 'ip-doc-7', 'CPF', 'cpf-inexistente-1'
  )->>'allowed')::boolean,
  'buscas antigas, fora da janela, não contam'
);

select throws_ok(
  $$ select gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000001', '', 'CPF', 'cpf-x') $$,
  '22023',
  'Invalid portal lookup',
  'IP vazio é recusado'
);
select throws_ok(
  $$ select gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000001', 'ip-x', 'RG', 'cpf-x') $$,
  '22023',
  'Invalid portal lookup',
  'tipo de documento fora de CPF/CNPJ é recusado'
);

-- ---------------------------------------------------------------------------
-- Desafio isca: mesmo comportamento do desafio real
-- ---------------------------------------------------------------------------
create temp table l21_attempt as
select (gestor.public_payment_portal_register_lookup(
  '10900000-0000-4000-8000-000000000001', 'ip-isca', 'CPF', 'cpf-isca'
)->>'attemptId')::uuid as id;
select gestor.public_payment_portal_finish_lookup((select id from l21_attempt), false, 3, null);

select is(
  (select decoy_status from gestor.public_payment_portal_attempts where id = (select id from l21_attempt)),
  'PENDING',
  'CPF que não é cliente arma uma isca pendente'
);
select is(gestor.public_payment_portal_verify_decoy((select id from l21_attempt)), 'INVALID', 'isca: 1º código inválido');
select is(gestor.public_payment_portal_verify_decoy((select id from l21_attempt)), 'INVALID', 'isca: 2º código inválido');
select is(gestor.public_payment_portal_verify_decoy((select id from l21_attempt)), 'BLOCKED', 'isca: bloqueia no limite de tentativas');
select is(gestor.public_payment_portal_verify_decoy((select id from l21_attempt)), 'EXPIRED', 'isca: depois do bloqueio, expirado (como o real)');

-- Resultado só é gravado uma vez.
select gestor.public_payment_portal_finish_lookup((select id from l21_attempt), true, 5, null);
select is(
  (select matched from gestor.public_payment_portal_attempts where id = (select id from l21_attempt)),
  false,
  'o resultado da busca não pode ser trocado depois'
);

create temp table l21_matched as
select (gestor.public_payment_portal_register_lookup(
  '10900000-0000-4000-8000-000000000001', 'ip-cliente', 'CPF', 'cpf-cliente'
)->>'attemptId')::uuid as id;
select gestor.public_payment_portal_finish_lookup((select id from l21_matched), true, 5, null);
select is(
  gestor.public_payment_portal_verify_decoy((select id from l21_matched)),
  'NOT_FOUND',
  'busca de cliente real não vira isca'
);
select is(
  gestor.public_payment_portal_verify_decoy('10900000-0000-4000-8000-0000000000ff'),
  'NOT_FOUND',
  'id desconhecido não é isca'
);

create temp table l21_expired as
select (gestor.public_payment_portal_register_lookup(
  '10900000-0000-4000-8000-000000000001', 'ip-expira', 'CPF', 'cpf-expira'
)->>'attemptId')::uuid as id;
select gestor.public_payment_portal_finish_lookup(
  (select id from l21_expired), false, 5, timezone('utc', now()) - interval '1 minute'
);
select is(
  gestor.public_payment_portal_verify_decoy((select id from l21_expired)),
  'EXPIRED',
  'isca vencida responde expirado'
);

-- ---------------------------------------------------------------------------
-- Token do webhook do Asaas por empresa
-- ---------------------------------------------------------------------------
-- Org 1: conta própria (chave) e token próprio.
select vault.create_secret('chave-ficticia-l21-org1-0000000000', 'gestor_asaas_api_key:10900000-0000-4000-8000-000000000001');
select vault.create_secret('token-ficticio-l21-org1', 'gestor_asaas_webhook_token:10900000-0000-4000-8000-000000000001');
-- Org 3: conta própria (chave) sem token.
select vault.create_secret('chave-ficticia-l21-org3-0000000000', 'gestor_asaas_api_key:10900000-0000-4000-8000-000000000003');
-- Org 4: só o token próprio (chave ainda não cadastrada).
select vault.create_secret('token-ficticio-l21-org4', 'gestor_asaas_webhook_token:10900000-0000-4000-8000-000000000004');

select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000001', 'token-ficticio-l21-org1'),
  'MATCH',
  'empresa com token próprio: o próprio token passa'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000001', 'token-geral-do-projeto'),
  'MISMATCH',
  'empresa com token próprio: o token geral é recusado'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000001', 'token-ficticio-l21-org4'),
  'MISMATCH',
  'empresa com token próprio: o token de outra empresa é recusado'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000003', 'token-geral-do-projeto'),
  'TOKEN_REQUIRED',
  'empresa com conta própria e sem token: o token geral não vale'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000004', 'token-ficticio-l21-org4'),
  'MATCH',
  'token próprio vale mesmo sem a chave cadastrada'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000004', 'token-geral-do-projeto'),
  'MISMATCH',
  'token próprio sem chave: o token geral é recusado'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000002', 'token-geral-do-projeto'),
  'NOT_CONFIGURED',
  'empresa sem conta própria (conta geral do projeto) cai no token geral'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-0000000000ee', 'qualquer'),
  'UNKNOWN_ORGANIZATION',
  'empresa inexistente é detectada antes de gravar'
);
select is(
  gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000001', ''),
  'MISMATCH',
  'token vazio é recusado'
);

-- Visitante não chama as funções.
set local role anon;
select throws_like(
  $$ select gestor.public_payment_portal_register_lookup(
    '10900000-0000-4000-8000-000000000001', 'ip-anon', 'CPF', 'cpf-anon') $$,
  '%permission denied%',
  'visitante não registra busca direto no banco'
);
select throws_like(
  $$ select gestor.asaas_webhook_verify_token('10900000-0000-4000-8000-000000000001', 'x') $$,
  '%permission denied%',
  'visitante não testa tokens do webhook'
);
reset role;

select * from finish();
rollback;
