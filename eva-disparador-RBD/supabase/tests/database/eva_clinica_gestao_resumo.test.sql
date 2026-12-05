-- Synthetic database contract only: no patient, provider, or production data.
-- eva_clinica_gestao_resumo (20261031220000): leitura da gestão da MobiMedical.
--   1. grants/atributos: só authenticated, DEFINER, search_path vazio;
--   2. administrador (C-level do Financeiro) vê; vendedor e anônimo não;
--   3. isolamento por empresa: o administrador de A não lê B, e as contagens de A não trazem B;
--   4. funil por origem do lead e retorno sem dado pessoal;
--   5. plano pago/pagantes só com a 1ª compra, conversão até 100%, só membros ativos (M1, B5);
--   6. variação de vidas com o mesmo critério nos dois pontos (M2).
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end; $$;
create function pg_temp.as_nobody() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f4510000-0000-4000-8000-000000000001','authenticated','authenticated','admin.a@example.invalid',now(),now()),
 ('f4510000-0000-4000-8000-000000000002','authenticated','authenticated','vendedor.a@example.invalid',now(),now()),
 ('f4510000-0000-4000-8000-000000000003','authenticated','authenticated','admin.b@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f4510000-0000-4000-8000-000000000001','Synthetic admin A',true),
 ('f4510000-0000-4000-8000-000000000002','Synthetic seller A',true),
 ('f4510000-0000-4000-8000-000000000003','Synthetic admin B',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('f4520000-0000-4000-8000-000000000001','Gestao A','gestao-a-f451',true),
 ('f4520000-0000-4000-8000-000000000002','Gestao B','gestao-b-f451',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f4520000-0000-4000-8000-000000000001','f4510000-0000-4000-8000-000000000001','admin',true),
 ('f4520000-0000-4000-8000-000000000001','f4510000-0000-4000-8000-000000000002','operator',true),
 ('f4520000-0000-4000-8000-000000000002','f4510000-0000-4000-8000-000000000003','admin',true);
insert into private.eva_finance_governance_members(empresa_id,user_id,governance_role,active,seeded_by) values
 ('f4520000-0000-4000-8000-000000000001','f4510000-0000-4000-8000-000000000001','c_level',true,'test'),
 ('f4520000-0000-4000-8000-000000000002','f4510000-0000-4000-8000-000000000003','c_level',true,'test');

insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f4540000-0000-4000-8000-000000000001','Gestao A','f4510000-0000-4000-8000-000000000001','f4520000-0000-4000-8000-000000000001'),
 ('f4540000-0000-4000-8000-000000000002','Gestao B','f4510000-0000-4000-8000-000000000003','f4520000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('f4550000-0000-4000-8000-000000000001','f4540000-0000-4000-8000-000000000001','Synthetic','f4520000-0000-4000-8000-000000000001'),
 ('f4550000-0000-4000-8000-000000000002','f4540000-0000-4000-8000-000000000002','Synthetic','f4520000-0000-4000-8000-000000000002');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('f4560000-0000-4000-8000-000000000001','f4520000-0000-4000-8000-000000000001','f4540000-0000-4000-8000-000000000001',
  'f4550000-0000-4000-8000-000000000001','Synthetic Site Lead','5541977451001'),
 ('f4560000-0000-4000-8000-000000000002','f4520000-0000-4000-8000-000000000002','f4540000-0000-4000-8000-000000000002',
  'f4550000-0000-4000-8000-000000000002','Synthetic Other Lead','5541977451002');
insert into public.crm_lead_origins(empresa_id,lead_id,source,external_id,attribution) values
 ('f4520000-0000-4000-8000-000000000001','f4560000-0000-4000-8000-000000000001','site_mobimedical','f451-a',
  '{"channel":"organico","utm_source":"google"}'),
 ('f4520000-0000-4000-8000-000000000002','f4560000-0000-4000-8000-000000000002','site_mobimedical','f451-b','{}');
insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,occurred_at) values
 ('f4520000-0000-4000-8000-000000000001','client','f4560000-0000-4000-8000-000000000001','registration.completed','{}',now()),
 ('f4520000-0000-4000-8000-000000000002','client','f4560000-0000-4000-8000-000000000002','registration.completed','{}',now()),
 ('f4520000-0000-4000-8000-000000000002','client','f4560000-0000-4000-8000-000000000002','trial.started','{}',now());

-- Contratos e pagamentos de A (gatilhos/FKs desligados só para os fixtures):
--   K1: lead A1 (site), cliente antigo: 1º pagamento há 2 meses e mensalidade neste mês (renovação);
--   K2: lead A3 (site, novo), 1º pagamento neste mês (1ª compra);
--   K3: suspenso desde antes do mês (fica fora das vidas nos dois pontos).
-- Unidade U1 (franquia ativa, 30%) com a equipe T1: vendedor 2 ativo, vendedor 4 inativo.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f4510000-0000-4000-8000-000000000004','authenticated','authenticated','ex.vendedor.a@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f4510000-0000-4000-8000-000000000004','Synthetic former seller A',true) on conflict(id) do update set active=true;
set local session_replication_role = replica;
insert into public.commercial_teams(id,empresa_id,name,supervisor_user_id,active) values
 ('f4570000-0000-4000-8000-000000000001','f4520000-0000-4000-8000-000000000001','Gestao Team A','f4510000-0000-4000-8000-000000000001',true);
insert into public.commercial_team_members(team_id,seller_user_id,active) values
 ('f4570000-0000-4000-8000-000000000001','f4510000-0000-4000-8000-000000000002',true),
 ('f4570000-0000-4000-8000-000000000001','f4510000-0000-4000-8000-000000000004',false);
insert into private.eva_business_units(id,empresa_id,code,name,unit_type,consolidation_mode,ownership_percent,
  external_share_bps,source_commercial_team_id,active) values
 ('f4580000-0000-4000-8000-000000000001','f4520000-0000-4000-8000-000000000001','gestao-u1','Unidade U1',
  'franchise_external','management_only',0,3000,'f4570000-0000-4000-8000-000000000001',true);
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,assigned_seller_id) values
 ('f4560000-0000-4000-8000-000000000003','f4520000-0000-4000-8000-000000000001','f4540000-0000-4000-8000-000000000001',
  'f4550000-0000-4000-8000-000000000001','Synthetic New Buyer','5541977451003','f4510000-0000-4000-8000-000000000002'),
 ('f4560000-0000-4000-8000-000000000004','f4520000-0000-4000-8000-000000000001','f4540000-0000-4000-8000-000000000001',
  'f4550000-0000-4000-8000-000000000001','Synthetic Team Lead','5541977451004','f4510000-0000-4000-8000-000000000002'),
 ('f4560000-0000-4000-8000-000000000005','f4520000-0000-4000-8000-000000000001','f4540000-0000-4000-8000-000000000001',
  'f4550000-0000-4000-8000-000000000001','Synthetic Former Seller Lead','5541977451005','f4510000-0000-4000-8000-000000000004');
insert into public.crm_lead_origins(empresa_id,lead_id,source,external_id,attribution) values
 ('f4520000-0000-4000-8000-000000000001','f4560000-0000-4000-8000-000000000003','site_mobimedical','f451-a3',
  '{"channel":"organico","utm_source":"google"}');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id) values
 ('f4590000-0000-4000-8000-000000000001','f4520000-0000-4000-8000-000000000001','person','Synthetic customer 1','test','f451-c1'),
 ('f4590000-0000-4000-8000-000000000002','f4520000-0000-4000-8000-000000000001','person','Synthetic customer 2','test','f451-c2'),
 ('f4590000-0000-4000-8000-000000000003','f4520000-0000-4000-8000-000000000001','person','Synthetic customer 3','test','f451-c3');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,seller_user_id,contract_number,status,gross_amount_cents,
  legacy_source,legacy_id,business_unit_id,source_lead_id,activated_at,commercial_snapshot) values
 ('f45a0000-0000-4000-8000-000000000001','f4520000-0000-4000-8000-000000000001','f4590000-0000-4000-8000-000000000001',
  'f4510000-0000-4000-8000-000000000002','GA-1','active',3990,'test','f451-k1','f4580000-0000-4000-8000-000000000001',
  'f4560000-0000-4000-8000-000000000001',now() - interval '3 months','{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":1}}'),
 ('f45a0000-0000-4000-8000-000000000002','f4520000-0000-4000-8000-000000000001','f4590000-0000-4000-8000-000000000002',
  'f4510000-0000-4000-8000-000000000002','GA-2','active',3990,'test','f451-k2','f4580000-0000-4000-8000-000000000001',
  'f4560000-0000-4000-8000-000000000003',now(),'{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":1}}'),
 ('f45a0000-0000-4000-8000-000000000003','f4520000-0000-4000-8000-000000000001','f4590000-0000-4000-8000-000000000003',
  'f4510000-0000-4000-8000-000000000002','GA-3','suspended',3990,'test','f451-k3',null,
  null,now() - interval '3 months','{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":1}}');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
 ('f45b0000-0000-4000-8000-000000000001','f4520000-0000-4000-8000-000000000001','f45c0000-0000-4000-8000-000000000001','fixture','f451-p1','confirmed',3990,now() - interval '2 months'),
 ('f45b0000-0000-4000-8000-000000000002','f4520000-0000-4000-8000-000000000001','f45c0000-0000-4000-8000-000000000002','fixture','f451-p2','confirmed',3990,now()),
 ('f45b0000-0000-4000-8000-000000000003','f4520000-0000-4000-8000-000000000001','f45c0000-0000-4000-8000-000000000003','fixture','f451-p3','confirmed',3990,now());
insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id) values
 ('f4520000-0000-4000-8000-000000000001','f45b0000-0000-4000-8000-000000000001',3990,0,3990,'available',now() - interval '2 months','f45a0000-0000-4000-8000-000000000001'),
 ('f4520000-0000-4000-8000-000000000001','f45b0000-0000-4000-8000-000000000002',3990,0,3990,'available',now(),'f45a0000-0000-4000-8000-000000000001'),
 ('f4520000-0000-4000-8000-000000000001','f45b0000-0000-4000-8000-000000000003',3990,0,3990,'available',now(),'f45a0000-0000-4000-8000-000000000002');
set local session_replication_role = origin;

-- 1. Grants e atributos
select extensions.ok(
  has_function_privilege('authenticated','public.eva_clinica_gestao_resumo(uuid,date)','execute')
  and not has_function_privilege('anon','public.eva_clinica_gestao_resumo(uuid,date)','execute')
  and not has_function_privilege('service_role','public.eva_clinica_gestao_resumo(uuid,date)','execute')
  and not has_function_privilege('public','public.eva_clinica_gestao_resumo(uuid,date)','execute'),
  'só authenticated executa');
select extensions.ok(
  (select p.prosecdef and p.provolatile='s' and p.proconfig=array['search_path=""']
     from pg_proc p where p.oid='public.eva_clinica_gestao_resumo(uuid,date)'::regprocedure),
  'DEFINER, stable, search_path vazio');

-- 2. Quem vê
select pg_temp.as_user('f4510000-0000-4000-8000-000000000001');
select extensions.ok(
  (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') ->> 'somenteLeitura')::boolean
  and (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') ->> 'externalEffects')::boolean is false,
  'administrador lê e a resposta se declara só de leitura, sem efeito externo');
select pg_temp.as_user('f4510000-0000-4000-8000-000000000002');
select extensions.throws_ok(
  $$select public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001')$$,
  '42501','clinica_gestao_sem_acesso','vendedor não lê');
select pg_temp.as_nobody();
select extensions.throws_ok(
  $$select public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001')$$,
  '42501','clinica_gestao_sem_acesso','sem sessão não lê');

-- 3. Isolamento por empresa
select pg_temp.as_user('f4510000-0000-4000-8000-000000000001');
select extensions.throws_ok(
  $$select public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000002')$$,
  '42501','clinica_gestao_sem_acesso','administrador de A não lê B');
select extensions.throws_ok(
  $$select public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001','2026-10-15')$$,
  '22023','clinica_gestao_mes_invalido','mês precisa ser o dia 1');

-- 4. Funil por origem, só de A, sem dado pessoal
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'funil' ->> 'cadastroPortal')::int),
  1, 'funil de A conta só o cadastro de A');
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'funil' ->> 'consultaGratis')::int),
  0, 'a consulta grátis de B não aparece em A');
select extensions.is(
  (select jsonb_array_length(public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'porOrigem')),
  1, 'uma origem em A');
select extensions.ok(
  (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'porOrigem' -> 0 ->> 'utmSource') = 'google'
  and (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'porOrigem' -> 0 ->> 'canal') = 'organico',
  'origem traz canal e utm_source');
select extensions.ok(
  (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001')::text
     !~* '(Synthetic|5541977|@example|cpf|contact_name)'),
  'sem nome, telefone, e-mail ou CPF no retorno');
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'resultado' ->> 'receitaCentavos')::bigint),
  7980::bigint, 'receita = pagamentos confirmados do mês (renovação + 1ª compra), sem o de 2 meses atrás');

-- 5. M1: plano pago e pagantes só com a 1ª compra no mês; conversão por coorte, até 100%
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'funil' ->> 'planoPago')::int),
  1, 'plano pago conta só a 1ª compra (a mensalidade do cliente antigo não conta)');
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'funil' ->> 'preCadastro')::int),
  2, 'pré-cadastro: os dois leads de site do mês');
select extensions.is(
  (select (u ->> 'clientesPagantes')::int
     from jsonb_array_elements(public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'porUnidade') u),
  1, 'pagantes da unidade: só o cliente novo');
select extensions.is(
  (select (u ->> 'receitaCentavos')::bigint
     from jsonb_array_elements(public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'porUnidade') u),
  7980::bigint, 'receita da unidade inclui a renovação');
-- B5: o lead do ex-membro (inativo) da equipe não conta.
select extensions.is(
  (select (u ->> 'leadsRecebidos')::int
     from jsonb_array_elements(public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'porUnidade') u),
  2, 'leads recebidos: só de membros ativos da equipe');
select extensions.is(
  (select (u ->> 'conversaoPct')::numeric
     from jsonb_array_elements(public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'porUnidade') u),
  50.0, 'conversão = leads do mês com 1ª compra no mês ÷ leads do mês');
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'resultado' ->> 'repasseLinhasSemBase')::int),
  2, 'unidade franquia ativa com 30% e sem imposto aprovado: linhas sem base, sem repasse inventado');

-- 6. M2: vidas com o mesmo critério nos dois pontos (suspenso fora nos dois)
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'resultado' ->> 'vidasAtivas')::int),
  2, 'vidas ativas: K1 + K2 (suspenso fora)');
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'resultado' ->> 'vidasMesAnterior')::int),
  1, 'início do mês: só K1; o suspenso não entra no histórico');
select extensions.is(
  (select (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'resultado' ->> 'variacaoVidas')::int),
  1, 'variação = +1 (a 1ª compra), sem queda falsa do suspenso');
select extensions.ok(
  (public.eva_clinica_gestao_resumo('f4520000-0000-4000-8000-000000000001') -> 'resultado' -> 'margemCentavos') = 'null'::jsonb,
  'sem referência LSX aprovada a margem não é inventada');

select * from extensions.finish();
rollback;
