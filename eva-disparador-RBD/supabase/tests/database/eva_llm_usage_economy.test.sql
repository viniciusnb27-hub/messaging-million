-- Frente 2 (20261025190000): medição de tokens (em public.ai_llm_usage) e economias atrás de flags OFF.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor ou mensagem real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(22);

insert into public.crm_empresas(id,name,slug,active) values
  ('f2000000-0000-4000-8000-000000000001','LLM economy fixture','llm-economy-fixture',true),
  ('f2000000-0000-4000-8000-000000000002','LLM economy other','llm-economy-other',true);
-- Conversa mínima: gatilhos de roteamento não são o assunto deste teste.
set local session_replication_role = replica;
insert into public.conversations(id,empresa_id,agent_id,device_id,contact_number,status) values
  ('f2100000-0000-4000-8000-000000000001','f2000000-0000-4000-8000-000000000001',
   'f2200000-0000-4000-8000-000000000001','f2300000-0000-4000-8000-000000000001','5541900000001','active');
set local session_replication_role = origin;

create function pg_temp.usage(p_in integer, p_cached integer, p_out integer, p_model text default 'gpt-4o-mini')
returns jsonb language sql as $$
  select jsonb_build_object('empresaId','f2000000-0000-4000-8000-000000000001',
    'conversationId','f2100000-0000-4000-8000-000000000001',
    'agentId',null,'deviceId','f2300000-0000-4000-8000-000000000001',
    'purpose','reply','outcome','ok','provider','openai','model',p_model,
    'inputTokens',p_in,'cachedInputTokens',p_cached,'outputTokens',p_out,'latencyMs',900,
    'economies',jsonb_build_array('prompt_cache'))
$$;

select extensions.ok(
  not has_function_privilege('anon','public.eva_llm_economy_context(uuid,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_llm_economy_context(uuid,uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_llm_usage_record(jsonb)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_conversation_memory_save(uuid,uuid,text,timestamptz,integer)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_llm_cost_report(uuid,date,date)','EXECUTE')
  and has_function_privilege('service_role','public.eva_llm_usage_record(jsonb)','EXECUTE'),
  'only the service role reaches the LLM economy RPCs');
select extensions.ok(
  (select relrowsecurity from pg_class where oid='public.ai_llm_usage'::regclass)
  and (select relrowsecurity from pg_class where oid='private.eva_conversation_memory'::regclass),
  'usage and memory tables keep RLS on');
select extensions.ok(
  not has_table_privilege('anon','public.ai_llm_usage','SELECT')
  and not has_table_privilege('authenticated','public.ai_llm_usage','INSERT')
  and not has_table_privilege('authenticated','private.eva_conversation_memory','SELECT')
  and not has_table_privilege('authenticated','private.eva_llm_cost_daily','SELECT'),
  'tenants only read their usage through RLS; memory and cost view stay private');
select extensions.is(
  (select count(*)::integer from private.eva_feature_flag_defaults
    where flag_key like 'eva.llm\_%' and enabled),0,
  'every LLM economy flag is created disabled');
select extensions.throws_ok(
  $q$select public.eva_llm_usage_record(pg_temp.usage(10,0,1))$q$,
  '42501',null,'a caller without the service role is refused');

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select extensions.is(
  public.eva_llm_economy_context('f2000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001')->'flags',
  '{}'::jsonb,'with every flag off the context carries no economy');
select extensions.is(
  public.eva_llm_usage_record(pg_temp.usage(1000,0,100))->>'recorded','false',
  'with eva.llm_medicao off nothing is recorded');
select extensions.is((select count(*)::integer from public.ai_llm_usage
  where empresa_id='f2000000-0000-4000-8000-000000000001'),0,'the usage table stays empty');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values
  ('f2000000-0000-4000-8000-000000000001','eva.llm_medicao',true);

select extensions.is(
  (public.eva_llm_usage_record(pg_temp.usage(1000,0,100))->>'estimatedCostUsd')::numeric,
  0.00021::numeric,'cost uses the gpt-4o-mini price (1000 in, 100 out)');
select extensions.is(
  (public.eva_llm_usage_record(pg_temp.usage(2000,1000,0))->>'estimatedCostUsd')::numeric,
  0.000225::numeric,'cached input tokens are priced at the cached rate');
select extensions.ok(
  (public.eva_llm_usage_record(pg_temp.usage(10,0,10,'modelo-sem-preco'))->>'estimatedCostUsd') is null,
  'a model without a price records tokens and leaves the cost unknown');
select extensions.is(
  (select economies from public.ai_llm_usage
    where empresa_id='f2000000-0000-4000-8000-000000000001' order by created_at, id limit 1),
  array['prompt_cache'],'the applied economies are recorded');
select extensions.is(
  (public.eva_llm_economy_context('f2000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001')
    ->>'conversationTokensToday')::integer,3120,'the context sums today''s conversation tokens');
select extensions.is(
  public.eva_llm_economy_context('f2000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001')->'flags',
  '{"medicao":{}}'::jsonb,'only the enabled flag shows up');

-- Teto: config do override sobrescreve o padrão.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled,config) values
  ('f2000000-0000-4000-8000-000000000001','eva.llm_teto_tokens',true,'{"max_tokens_per_conversation_day":3500}');
select extensions.is(
  public.eva_llm_usage_record(pg_temp.usage(100,0,10))->>'capAlertOpened','false','below the cap no alert');
select extensions.is(
  public.eva_llm_usage_record(pg_temp.usage(500,0,10))->>'capAlertOpened','true','crossing the cap opens an alert');
select public.eva_llm_usage_record(pg_temp.usage(500,0,10));
select extensions.is(
  (select count(*)::integer from public.eva_data_quality_issues
    where empresa_id='f2000000-0000-4000-8000-000000000001' and issue_code='llm_token_cap_exceeded' and status='OPEN'),
  1,'the alert opens once per conversation');

-- Memória resumida.
select extensions.is(
  public.eva_conversation_memory_save('f2000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001',
    'Cliente quer plano familiar.',now(),6)->>'saved','false','with the memory flag off nothing is saved');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values
  ('f2000000-0000-4000-8000-000000000001','eva.llm_memoria_resumida',true);
select public.eva_conversation_memory_save('f2000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001',
  'Cliente quer plano familiar.',now(),6);
select extensions.is(
  public.eva_conversation_memory_save('f2000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001',
    'Resumo velho.',now()-interval '1 hour',2)->>'saved','false','an older summary never replaces a newer one');
select extensions.is(
  public.eva_llm_economy_context('f2000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001')#>>'{memory,summary}',
  'Cliente quer plano familiar.','the context returns the saved summary');
select extensions.throws_ok(
  $q$select public.eva_conversation_memory_save('f2000000-0000-4000-8000-000000000002',
    'f2100000-0000-4000-8000-000000000001','x',now(),1)$q$,
  '42501',null,'a summary for another company''s conversation is refused');

select extensions.is(
  jsonb_array_length(public.eva_llm_cost_report('f2000000-0000-4000-8000-000000000001',
    (now() at time zone 'America/Sao_Paulo')::date,(now() at time zone 'America/Sao_Paulo')::date)->'byDay'),
  1,'the cost report groups today''s usage');

select * from extensions.finish();
rollback;
