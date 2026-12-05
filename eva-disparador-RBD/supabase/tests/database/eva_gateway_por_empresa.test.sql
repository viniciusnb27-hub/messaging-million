-- 20261031231000_eva_gateway_por_empresa (Trem 47, F2). Sintético; tudo volta no rollback.
-- Gateway por empresa (token no Vault pela Diretoria), Paglog desligada, webhook da Paglog e
-- isolamento: membro só da empresa B não lê leads, contratos, configs de gateway nem flags de A.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Fixtures: dono (O), admin só da empresa B (B). Empresas: A (operadora, "MobiMedical"), B (cliente).
insert into auth.users(id, email) values
  ('97310000-0000-4000-8000-0000000000a1', 'gateway-owner@example.invalid'),
  ('97310000-0000-4000-8000-0000000000b1', 'gateway-member-b@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('97310000-0000-4000-8000-0000000000a1', 'Dono Gateway', true),
  ('97310000-0000-4000-8000-0000000000b1', 'Membro B', true)
on conflict (id) do update set active = true, name = excluded.name;
insert into public.user_roles(user_id, role) values
  ('97310000-0000-4000-8000-0000000000a1', 'c_level'),
  ('97310000-0000-4000-8000-0000000000b1', 'seller')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97310000-0000-4000-8000-0000000000a1', 'Synthetic gateway test')
on conflict (singleton) do update set user_id = excluded.user_id, active = true;

insert into public.crm_empresas(id, name, slug, active) values
  ('97310000-0000-4000-8000-0000000000e1', 'Gateway A', 'gateway-a', true),
  ('97310000-0000-4000-8000-0000000000e2', 'Gateway B', 'gateway-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active, permissions) values
  ('97310000-0000-4000-8000-0000000000e1', '97310000-0000-4000-8000-0000000000a1', 'admin', true, '{}'),
  ('97310000-0000-4000-8000-0000000000e2', '97310000-0000-4000-8000-0000000000b1', 'admin', true,
   '{"eva_finance":true,"eva_finance_read":true}');
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name) values
  ('97310000-0000-4000-8000-0000000000e2', '11222333000181', 'Gateway B Ltda');

-- Dados da empresa A que B não pode ver.
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('97310000-0000-4000-8000-0000000000c1', 'Funil A', '97310000-0000-4000-8000-0000000000a1', '97310000-0000-4000-8000-0000000000e1');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('97310000-0000-4000-8000-0000000000c2', '97310000-0000-4000-8000-0000000000c1', 'Novo', '97310000-0000-4000-8000-0000000000e1');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('97310000-0000-4000-8000-0000000000c3', '97310000-0000-4000-8000-0000000000a1', '97310000-0000-4000-8000-0000000000e1', 'Agente A', 'prospecting', 'active');
insert into public.conversations(id, agent_id, empresa_id, contact_number, status) values
  ('97310000-0000-4000-8000-0000000000c4', '97310000-0000-4000-8000-0000000000c3', '97310000-0000-4000-8000-0000000000e1', '5541999990000', 'active');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number) values
  ('97310000-0000-4000-8000-0000000000c5', '97310000-0000-4000-8000-0000000000e1', '97310000-0000-4000-8000-0000000000c1',
   '97310000-0000-4000-8000-0000000000c2', '97310000-0000-4000-8000-0000000000c4', 'Cliente A', '5541999990000');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name) values
  ('97310000-0000-4000-8000-0000000000c6', '97310000-0000-4000-8000-0000000000e1', 'person', 'Paciente A');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, gross_amount_cents) values
  ('97310000-0000-4000-8000-0000000000c7', '97310000-0000-4000-8000-0000000000e1', '97310000-0000-4000-8000-0000000000c6', 'GW-A-1', 1000);
insert into public.eva_finance_gateway_provider_catalog(provider_key, display_name, lifecycle_state, guidance)
values ('asaas', 'Asaas', 'disabled', 'teste') on conflict (provider_key) do nothing;
insert into public.eva_finance_gateway_configs(empresa_id, provider_key, lifecycle_state)
values ('97310000-0000-4000-8000-0000000000e1', 'asaas', 'disabled');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('97310000-0000-4000-8000-0000000000e1', 'eva.paglog_gateway', false)
on conflict (empresa_id, flag_key) do nothing;

-- Conta legada da MobiMedical: o segredo eva_asaas_api_key não pode mudar.
select vault.create_secret('legado-mobimedical-0000', 'eva_asaas_api_key', 'teste')
 where not exists (select 1 from vault.secrets where name = 'eva_asaas_api_key');
create temp table gw_legacy as
  select decrypted_secret from vault.decrypted_secrets where name = 'eva_asaas_api_key';

-- ── Superfície ──────────────────────────────────────────────────────────────────────────────
select extensions.ok(not exists (select 1 from private.eva_feature_flag_defaults
  where flag_key in ('eva.gateway_por_empresa', 'eva.paglog_gateway', 'eva.empresa_cliente_usuarios') and enabled),
  'flags novas nascem desligadas');
select extensions.is((select count(*)::int from private.eva_feature_flag_defaults
  where flag_key in ('eva.gateway_por_empresa', 'eva.paglog_gateway', 'eva.empresa_cliente_usuarios')), 3,
  'as três flags existem');
select extensions.ok((select not enabled from private.eva_billing_providers where code = 'paglog'),
  'Paglog é provedor desligado');
select extensions.ok((select lifecycle_state = 'disabled' and not external_calls_enabled
  from public.eva_finance_gateway_provider_catalog where provider_key = 'paglog'),
  'Paglog no catálogo, disabled e sem chamadas externas');
select extensions.ok(has_function_privilege('authenticated', 'public.eva_gateway_contas(uuid)', 'EXECUTE'),
  'tela lê pela RPC');
select extensions.ok(not has_function_privilege('anon', 'public.eva_gateway_token_save(uuid,uuid,text,text)', 'EXECUTE'),
  'anon não grava token');
select extensions.ok(not has_function_privilege('authenticated',
  'public.eva_paglog_webhook_record(text,text,text,text,text)', 'EXECUTE'), 'webhook só para serviço');
select extensions.ok(has_function_privilege('service_role',
  'public.eva_paglog_webhook_record(text,text,text,text,text)', 'EXECUTE'), 'serviço grava evento');
select extensions.ok(not has_table_privilege('authenticated', 'private.eva_billing_account_secrets', 'SELECT'),
  'authenticated não lê metadados do token');
select extensions.ok((select relrowsecurity from pg_class where oid = 'private.eva_billing_account_secrets'::regclass),
  'RLS ligada nos metadados do token');
select extensions.is((select p.proconfig from pg_proc p where p.oid = 'public.eva_gateway_token_save(uuid,uuid,text,text)'::regprocedure),
  array['search_path=""'], 'token_save com search_path vazio');

-- ── Flag desligada: nem o dono entra ────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97310000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;
select extensions.throws_ok($$select public.eva_gateway_contas('97310000-0000-4000-8000-0000000000e1')$$,
  '55000', 'gateway_por_empresa_disabled', 'flag desligada barra a tela');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('97310000-0000-4000-8000-0000000000e1', 'eva.gateway_por_empresa', true)
on conflict (empresa_id, flag_key) do update set enabled = true;

-- ── Dono cadastra conta e token ─────────────────────────────────────────────────────────────
create temp table gw_ids(name text primary key, id uuid) on commit drop;
grant all on gw_ids to public;
set local role authenticated;
insert into gw_ids select 'b_asaas', (public.eva_billing_account_upsert('97310000-0000-4000-8000-0000000000e2', null,
  jsonb_build_object('ownerKind', 'customer', 'gateway', 'asaas', 'legalDocument', '11.222.333/0001-81',
    'legalName', 'Gateway B Ltda', 'environment', 'sandbox', 'accountRef', 'acc-gw-b',
    'apiKeyVaultName', 'eva_gateway/asaas/sandbox/97310000-0000-4000-8000-0000000000e2-aaaa0001'),
  'Conta sandbox da B')->>'id')::uuid;
insert into gw_ids select 'b_paglog', (public.eva_billing_account_upsert('97310000-0000-4000-8000-0000000000e2', null,
  jsonb_build_object('ownerKind', 'customer', 'gateway', 'paglog', 'legalDocument', '11222333000181',
    'legalName', 'Gateway B Ltda', 'environment', 'production', 'accountRef', 'acc-gw-b-paglog',
    'apiKeyVaultName', 'eva_gateway/paglog/production/97310000-0000-4000-8000-0000000000e2-aaaa0002',
    'webhookTokenSha256', encode(extensions.digest('paglog-webhook-token-0001', 'sha256'), 'hex')),
  'Conta Paglog da B')->>'id')::uuid;
select extensions.is((select count(*)::int from gw_ids where id is not null), 2, 'dono cadastra duas contas');

-- Conta de cliente nunca aponta para a chave da EVA nem para nome fora de eva_gateway/.
select extensions.throws_ok($$select public.eva_billing_account_upsert('97310000-0000-4000-8000-0000000000e2', null,
  jsonb_build_object('ownerKind', 'customer', 'gateway', 'asaas', 'legalDocument', '11222333000181',
    'legalName', 'Gateway B Ltda', 'environment', 'production', 'accountRef', 'acc-gw-b-old',
    'apiKeyVaultName', 'eva_asaas_api_key'), 'Conta apontando para o segredo legado')$$,
  '23514', 'eva_billing_account_vault_name_invalid', 'cliente não usa eva_asaas_api_key');
select extensions.throws_ok($$select public.eva_billing_account_upsert('97310000-0000-4000-8000-0000000000e2', null,
  jsonb_build_object('ownerKind', 'customer', 'gateway', 'asaas', 'legalDocument', '11222333000181',
    'legalName', 'Gateway B Ltda', 'environment', 'production', 'accountRef', 'acc-gw-b-old',
    'apiKeyVaultName', 'asaas/gw-b-old'), 'Nome fora do prefixo')$$,
  '23514', 'eva_billing_account_vault_name_invalid', 'cliente só usa nomes eva_gateway/');
reset role;
select extensions.throws_ok($$insert into private.eva_billing_accounts(empresa_id, owner_kind, legal_document, legal_name,
    environment, account_ref, api_key_vault_name)
  values ('97310000-0000-4000-8000-0000000000e2', 'customer', '11222333000181', 'Gateway B Ltda', 'production',
    'acc-gw-b-legado', 'eva_asaas_api_key')$$,
  '23514', 'eva_billing_account_vault_name_invalid', 'nem por insert direto o cliente usa eva_asaas_api_key');
-- Conta antiga (só por insert direto) com nome fora do prefixo: a tela não grava nela.
insert into private.eva_billing_accounts(empresa_id, owner_kind, legal_document, legal_name, environment,
  account_ref, api_key_vault_name)
values ('97310000-0000-4000-8000-0000000000e2', 'customer', '11222333000181', 'Gateway B Ltda', 'production',
  'acc-gw-b-old', 'legado/gw-b-old');
insert into gw_ids select 'b_old', id from private.eva_billing_accounts where account_ref = 'acc-gw-b-old';
set local role authenticated;

-- Flag desligada na empresa da conta (B) barra o token, mesmo ligada na empresa do dono (A).
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97310000-0000-4000-8000-0000000000e1', %L,
  'chave-sandbox-da-b-0000', 'Token sem flag na B')$$, (select id from gw_ids where name = 'b_asaas')),
  '55000', 'gateway_por_empresa_disabled', 'flag desligada na empresa da conta barra o token');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('97310000-0000-4000-8000-0000000000e2', 'eva.gateway_por_empresa', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
set local role authenticated;

select extensions.lives_ok(format($$select public.eva_gateway_token_save('97310000-0000-4000-8000-0000000000e1', %L,
  'chave-sandbox-da-b-1234', 'Token sandbox da B')$$, (select id from gw_ids where name = 'b_asaas')),
  'dono salva o token');
select extensions.is((public.eva_gateway_token_save('97310000-0000-4000-8000-0000000000e1',
  (select id from gw_ids where name = 'b_asaas'), 'chave-sandbox-da-b-9876', 'Troca do token')->>'last4'),
  '9876', 'troca devolve só os 4 últimos');
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97310000-0000-4000-8000-0000000000e1', %L,
  'qualquer-token-123', 'Sobrescrever legado')$$, (select id from gw_ids where name = 'b_old')),
  '42501', 'gateway_secret_name_reserved', 'tela não grava fora do prefixo eva_gateway/');
select extensions.throws_ok(format($$select public.eva_billing_account_upsert('97310000-0000-4000-8000-0000000000e2', %L,
  jsonb_build_object('apiKeyVaultName', 'eva_gateway/asaas/sandbox/outro-nome'), 'Trocar o nome do segredo')$$,
  (select id from gw_ids where name = 'b_asaas')),
  '55000', 'eva_billing_account_secret_name_locked', 'com token salvo, o nome do segredo não muda');
select extensions.ok(exists (select 1 from pg_indexes where schemaname = 'private'
  and indexname = 'eva_billing_account_secrets_vault_secret_uidx'), 'um segredo do Vault por conta');
select extensions.ok(
  (select bool_and((e->>'gatewayFlag')::boolean) from jsonb_array_elements(
     public.eva_gateway_contas('97310000-0000-4000-8000-0000000000e1')->'empresas') e
   where e->>'id' in ('97310000-0000-4000-8000-0000000000e1', '97310000-0000-4000-8000-0000000000e2')),
  'leitura mostra a flag de cada empresa');
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97310000-0000-4000-8000-0000000000e1', %L,
  'com espaço no meio', 'Token inválido')$$, (select id from gw_ids where name = 'b_asaas')),
  '22023', 'gateway_token_invalid', 'token com espaço recusado');
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97310000-0000-4000-8000-0000000000e1', %L,
  'chave-sem-motivo-123', '')$$, (select id from gw_ids where name = 'b_asaas')),
  '22023', 'gateway_reason_required', 'motivo obrigatório');

select extensions.ok(
  public.eva_gateway_contas('97310000-0000-4000-8000-0000000000e1')::text not like '%chave-sandbox%',
  'leitura nunca devolve o token');
select extensions.is(
  (select a->'secret'->>'last4' from jsonb_array_elements(
     public.eva_gateway_contas('97310000-0000-4000-8000-0000000000e1')->'empresas') e,
     jsonb_array_elements(e->'accounts') a
   where a->>'id' = (select id::text from gw_ids where name = 'b_asaas')),
  '9876', 'leitura mostra os 4 últimos');
select extensions.is(
  (select a->'secret'->>'setBy' from jsonb_array_elements(
     public.eva_gateway_contas('97310000-0000-4000-8000-0000000000e1')->'empresas') e,
     jsonb_array_elements(e->'accounts') a
   where a->>'id' = (select id::text from gw_ids where name = 'b_asaas')),
  'Dono Gateway', 'leitura mostra quem salvou');
select extensions.throws_ok(format($$select public.eva_billing_account_set_status(%L, 'active', 'Ligar Paglog')$$,
  (select id from gw_ids where name = 'b_paglog')),
  '55000', 'eva_billing_account_provider_disabled', 'conta Paglog não ativa com o provedor desligado');

-- Quem não é o dono não grava nem lê.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97310000-0000-4000-8000-0000000000b1"}', true);
select extensions.throws_ok($$select public.eva_gateway_contas('97310000-0000-4000-8000-0000000000e2')$$,
  '42501', 'gateway_diretoria_required', 'membro da B não lê a tela');
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97310000-0000-4000-8000-0000000000e2', %L,
  'token-do-membro-1234', 'Tentativa do membro')$$, (select id from gw_ids where name = 'b_asaas')),
  '42501', 'gateway_diretoria_required', 'membro da B não grava token');

-- ── Isolamento: membro só da B ──────────────────────────────────────────────────────────────
select extensions.is((select count(*)::int from public.crm_leads
  where empresa_id = '97310000-0000-4000-8000-0000000000e1'), 0, 'B não lê leads da A');
select extensions.is((select count(*)::int from public.eva_finance_contracts
  where empresa_id = '97310000-0000-4000-8000-0000000000e1'), 0, 'B não lê contratos da A');
select extensions.is((select count(*)::int from public.eva_finance_gateway_configs
  where empresa_id = '97310000-0000-4000-8000-0000000000e1'), 0, 'B não lê config de gateway da A');
select extensions.throws_ok($$select count(*) from private.eva_feature_flag_overrides$$,
  '42501', null, 'B não lê a tabela de flags');
select extensions.throws_ok($$select public.eva_my_runtime_context('97310000-0000-4000-8000-0000000000e1')$$,
  '42501', null, 'B não lê as flags da A pelo contexto');
select extensions.throws_ok($$select public.eva_billing_accounts_list('97310000-0000-4000-8000-0000000000e1')$$,
  '42501', 'eva_billing_account_access_denied', 'B não lista contas da A');
reset role;

-- ── Webhook da Paglog ───────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
create temp table gw_hash as select
  encode(extensions.digest('paglog-webhook-token-0001', 'sha256'), 'hex') as ok_token,
  encode(extensions.digest('{"id":"evt_1"}', 'sha256'), 'hex') as payload;
select extensions.is((public.eva_paglog_webhook_record('acc-gw-b-paglog', (select ok_token from gw_hash), 'evt_1',
  'PAYMENT_CONFIRMED', (select payload from gw_hash))->>'reason'), 'disabled', 'flag desligada: desligado');
select extensions.is((public.eva_paglog_webhook_record('acc-desconhecida', (select ok_token from gw_hash), 'evt_1',
  'PAYMENT_CONFIRMED', (select payload from gw_hash))->>'reason'), 'disabled', 'conta desconhecida responde igual');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('97310000-0000-4000-8000-0000000000e2', 'eva.paglog_gateway', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
set local role service_role;
select extensions.is((public.eva_paglog_webhook_record('acc-gw-b-paglog', repeat('0', 64), 'evt_1',
  'PAYMENT_CONFIRMED', (select payload from gw_hash))->>'reason'), 'unauthorized', 'token errado recusado');
select extensions.is((public.eva_paglog_webhook_record('acc-gw-b-paglog', (select ok_token from gw_hash), 'evt_1',
  'PAYMENT_CONFIRMED', (select payload from gw_hash))->>'duplicate'), 'false', 'flag ligada grava o evento');
select extensions.is((public.eva_paglog_webhook_record('acc-gw-b-paglog', (select ok_token from gw_hash), 'evt_1',
  'PAYMENT_CONFIRMED', (select payload from gw_hash))->>'duplicate'), 'true', 'evento repetido é idempotente');
reset role;
update private.eva_billing_accounts set status = 'closed' where account_ref = 'acc-gw-b-paglog';
set local role service_role;
select extensions.is((public.eva_paglog_webhook_record('acc-gw-b-paglog', (select ok_token from gw_hash), 'evt_2',
  'PAYMENT_CONFIRMED', (select payload from gw_hash))->>'reason'), 'disabled', 'conta encerrada responde desligado');
reset role;
select extensions.is((select count(*)::int from public.eva_finance_gateway_webhook_events w
  join public.eva_finance_gateway_configs c on c.id = w.gateway_config_id
  where c.provider_key = 'paglog' and w.empresa_id = '97310000-0000-4000-8000-0000000000e2'
    and w.processing_state = 'received'), 1, 'um evento received, nada processado');
select extensions.ok((select lifecycle_state = 'disabled' and not external_calls_enabled
  from public.eva_finance_gateway_configs where empresa_id = '97310000-0000-4000-8000-0000000000e2'
  and provider_key = 'paglog'), 'config Paglog da B nasce desligada');

-- ── MobiMedical intocada ────────────────────────────────────────────────────────────────────
select extensions.is((select decrypted_secret from vault.decrypted_secrets where name = 'eva_asaas_api_key'),
  (select decrypted_secret from gw_legacy), 'segredo legado eva_asaas_api_key não mudou');
select extensions.is((select decrypted_secret from vault.decrypted_secrets
  where name = 'eva_gateway/asaas/sandbox/97310000-0000-4000-8000-0000000000e2-aaaa0001'),
  'chave-sandbox-da-b-9876', 'token da B no Vault com o nome da conta');
select extensions.is((select billing_account_id from public.eva_finance_contracts
  where id = '97310000-0000-4000-8000-0000000000c7'), null, 'contrato sem conta segue no legado');

select * from extensions.finish();
rollback;
