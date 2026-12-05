-- Synthetic database contract only: no patient, provider, or production data.
-- Fluxos W6 (20261029440000): regra única de Diretoria nos fluxos e índice redundante removido.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'eva_flow_versions_flow_idx'),
  'índice redundante de versões removido (a chave única flow_id+version basta)');
select ok(exists (select 1 from pg_constraint where conrelid = 'public.eva_flow_versions'::regclass and contype = 'u'),
  'versões continuam únicas por fluxo');
select ok(not has_function_privilege('authenticated', 'private.eva_flow_is_diretoria(uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'private.eva_flow_is_diretoria(uuid,uuid)', 'execute'),
  'a regra de Diretoria dos fluxos não é chamável pela API');
select ok(private.eva_flow_is_diretoria('00000000-0000-4000-8000-0000000000aa', null) = false,
  'sem usuário não é Diretoria');
select ok(private.eva_flow_is_diretoria('00000000-0000-4000-8000-0000000000aa', '00000000-0000-4000-8000-0000000000bb') = false,
  'usuário desconhecido não é Diretoria');
-- Agente de um passo: nasce inativo, com modelo e voz, só pela Diretoria.
select ok(has_function_privilege('authenticated', 'public.eva_flow_agent_create(uuid,text,text,text,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_agent_create(uuid,text,text,text,text,boolean)', 'execute')
  and not has_function_privilege('service_role', 'public.eva_flow_agent_create(uuid,text,text,text,text,boolean)', 'execute'),
  'criar agente do passo: só authenticated');
select throws_ok($$select public.eva_flow_agent_create('00000000-0000-4000-8000-0000000000aa', 'Agente', 'qualificar', repeat('x', 30))$$,
  '42501', null, 'quem não é da Diretoria não cria agente');
select * from finish();
rollback;
