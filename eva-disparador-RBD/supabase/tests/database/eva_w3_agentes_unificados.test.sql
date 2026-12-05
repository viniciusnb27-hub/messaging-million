-- Synthetic database contract only: no patient, provider, or production data.
-- W3 (20261028410000): textos e limites dos robôs editáveis pela Diretoria, com versão e volta.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Superfície: só quem está logado chama; ninguém anônimo, nem a API de serviço.
select ok(
  not has_function_privilege('anon', 'public.eva_robot_save(uuid,text,jsonb,text)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_robot_save(uuid,text,jsonb,text)', 'execute')
  and not has_function_privilege('service_role', 'public.eva_robot_save(uuid,text,jsonb,text)', 'execute'),
  'robot save is signed-in only');
select ok(
  not has_function_privilege('anon', 'public.eva_agentes_unificados_overview(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_agentes_unificados_overview(uuid)', 'execute'),
  'overview is signed-in only');
select ok(
  not has_function_privilege('authenticated', 'private.eva_robot_apply(uuid,text,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'private.eva_robot_record(uuid,text,jsonb,text)', 'execute'),
  'internal helpers are not an API surface');
select ok(not has_table_privilege('authenticated', 'private.eva_robot_versions', 'select')
  and not has_table_privilege('authenticated', 'private.eva_robot_runtime', 'select')
  and not has_table_privilege('authenticated', 'private.eva_postconsult_templates', 'select'),
  'new tables are closed to the API');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.agentes_voz_resposta'),
  false, 'voice flag is born off');
select is((select count(*)::integer from private.eva_postconsult_templates where empresa_id is null), 2,
  'two default post-consult texts');
select ok(pg_get_functiondef('public.eva_postconsult_candidates(integer)'::regprocedure)
  like '%eva_postconsult_templates%', 'post-consult reads its texts from the table');
select ok(pg_get_functiondef('public.eva_robot_save(uuid,text,jsonb,text)'::regprocedure)
  like '%eva_patient_principal_assert%', 'save checks the owner');

-- Fixture: empresa sintética.
insert into public.crm_empresas(id, name, slug)
values ('c3000000-0000-4000-8000-000000000001', 'Synthetic w3 co', 'synthetic-w3-co');

-- Sem ser da Diretoria, a RPC recusa.
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"c3000000-0000-4000-8000-0000000000a1"}', true);
select throws_ok(
  $$select public.eva_robot_get('c3000000-0000-4000-8000-000000000001', 'followup')$$,
  '42501', null, 'a non-owner cannot read a robot');
select throws_ok(
  $$select public.eva_robot_save('c3000000-0000-4000-8000-000000000001', 'followup', '{}'::jsonb, null)$$,
  '42501', null, 'a non-owner cannot save a robot');
reset role;

-- Lógica interna (como dono do banco): textos efetivos começam iguais ao padrão.
select is(
  (select t ->> 'body' from jsonb_array_elements(private.eva_robot_texts('c3000000-0000-4000-8000-000000000001', 'followup')) t
    where t ->> 'key' = 'lead_no_reply' || '.1'),
  (select body from private.eva_followup_templates where empresa_id is null and touch_kind = 'lead_no_reply' and step_no = 1),
  'effective follow-up text starts as the default');

-- Editar grava na tabela real e vira "personalizado"; texto igual ao padrão remove o desvio.
select lives_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'followup',
  '{"texts":{"lead_no_reply.1":"Oi{{nome}}! Posso ajudar com alguma dúvida?"}}'::jsonb)$$, 'edit a follow-up text');
select is((select body from private.eva_followup_templates where empresa_id = 'c3000000-0000-4000-8000-000000000001'
  and touch_kind = 'lead_no_reply' and step_no = 1), 'Oi{{nome}}! Posso ajudar com alguma dúvida?',
  'the real template table got the edit');
select is((select (t ->> 'custom')::boolean from jsonb_array_elements(private.eva_robot_texts('c3000000-0000-4000-8000-000000000001', 'followup')) t
  where t ->> 'key' = 'lead_no_reply' || '.1'), true, 'the edited text is flagged custom');
select is((select body from private.eva_followup_templates where empresa_id is null and touch_kind = 'lead_no_reply' and step_no = 1) is not null,
  true, 'the default is untouched');

-- Variável inventada, texto curto e chave inexistente são recusados.
select throws_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'followup',
  '{"texts":{"lead_no_reply.1":"Oi {{name}}, tudo bem?"}}'::jsonb)$$, '22023', 'robot_text_unknown_variable', 'unknown variable refused');
select throws_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'followup',
  '{"texts":{"lead_no_reply.1":"Oi"}}'::jsonb)$$, '22023', 'robot_text_length', 'too short refused');
select throws_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'followup',
  '{"texts":{"nao_existe.9":"Texto longo o bastante"}}'::jsonb)$$, '22023', 'robot_text_unknown_key', 'unknown key refused');

-- Horário: nunca fora de 8h-20h, e salvar não liga o robô.
select throws_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'followup',
  '{"settings":{"business_start":"06:00","business_end":"19:00"}}'::jsonb)$$, '22023', 'robot_window_8_20', 'window before 8h refused');
select throws_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'cobranca',
  '{"settings":{"business_start":"09:00","business_end":"22:00"}}'::jsonb)$$, '22023', 'robot_window_8_20', 'dunning window after 20h refused');
select lives_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'followup',
  '{"settings":{"business_start":"10:00","business_end":"18:00","max_per_chip_day":12}}'::jsonb)$$, 'valid window saved');
select is((select to_char(business_start, 'HH24:MI') || '-' || to_char(business_end, 'HH24:MI') || '-' || max_per_chip_day
  from private.eva_followup_settings where empresa_id = 'c3000000-0000-4000-8000-000000000001'), '10:00-18:00-12',
  'follow-up settings changed');
select is((select enabled from private.eva_followup_settings where empresa_id = 'c3000000-0000-4000-8000-000000000001'),
  false, 'saving never turns the robot on');

-- Cobrança e pós-consulta editam as tabelas próprias.
select lives_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'cobranca',
  '{"texts":{"dunning.D0":"Oi, {{nome}}! Hoje vence {{valor}}. Pague por aqui: {{link}}"}}'::jsonb)$$, 'edit a dunning text');
select is((select body from private.eva_billing_message_templates where empresa_id = 'c3000000-0000-4000-8000-000000000001'
  and template_key = 'dunning.D0'), 'Oi, {{nome}}! Hoje vence {{valor}}. Pague por aqui: {{link}}', 'dunning text saved');
select lives_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'pos_consulta',
  '{"texts":{"satisfaction_survey":"Oi{{nome}}! Que nota você dá de 0 a 10?"}}'::jsonb)$$, 'edit a post-consult text');
select is((select body from private.eva_postconsult_templates where empresa_id = 'c3000000-0000-4000-8000-000000000001'
  and kind = 'satisfaction_survey'), 'Oi{{nome}}! Que nota você dá de 0 a 10?', 'post-consult text saved');

-- Modelo de IA econômico e teto de tokens.
select lives_ok($$select private.eva_robot_runtime_apply('c3000000-0000-4000-8000-000000000001', 'supervisor',
  '{"max_tokens":300}'::jsonb)$$, 'runtime saved');
select is(private.eva_robot_runtime_get('c3000000-0000-4000-8000-000000000001', 'supervisor'),
  '{"ai_model":"gpt-4o-mini","max_tokens":300,"voice_enabled":false}'::jsonb, 'economy model is the default');
select throws_ok($$select private.eva_robot_runtime_apply('c3000000-0000-4000-8000-000000000001', 'supervisor',
  '{"ai_model":"gpt-4o"}'::jsonb)$$, '23514', null, 'a premium model is refused by the table');
select throws_ok($$select private.eva_robot_runtime_apply('c3000000-0000-4000-8000-000000000001', 'supervisor',
  '{"max_tokens":50000}'::jsonb)$$, '23514', null, 'token ceiling is bounded');

-- Versões: sequenciais, imutáveis, e voltar regrava a configuração real.
select is(private.eva_robot_record('c3000000-0000-4000-8000-000000000001', 'followup',
  '{"texts":{"lead_no_reply.1":"Texto antigo da versão um"}}'::jsonb, 'v1'), 1, 'first version is 1');
select is(private.eva_robot_record('c3000000-0000-4000-8000-000000000001', 'followup',
  private.eva_robot_snapshot('c3000000-0000-4000-8000-000000000001', 'followup'), 'v2'), 2, 'second version is 2');
select throws_ok($$update private.eva_robot_versions set note = 'x'$$, '42501', 'robot_versions_immutable', 'versions cannot be edited');
select throws_ok($$delete from private.eva_robot_versions$$, '42501', 'robot_versions_immutable', 'versions cannot be deleted');
select lives_ok($$select private.eva_robot_apply('c3000000-0000-4000-8000-000000000001', 'followup',
  (select payload from private.eva_robot_versions where subject_key = 'followup' and version = 1))$$, 'restoring version 1');
select is((select body from private.eva_followup_templates where empresa_id = 'c3000000-0000-4000-8000-000000000001'
  and touch_kind = 'lead_no_reply' and step_no = 1), 'Texto antigo da versão um', 'restore wrote the old text back');

-- A pós-consulta nunca perde o texto padrão.
select is((select count(*)::integer from private.eva_postconsult_templates where empresa_id is null), 2,
  'defaults stay after edits');

select * from finish();
rollback;
