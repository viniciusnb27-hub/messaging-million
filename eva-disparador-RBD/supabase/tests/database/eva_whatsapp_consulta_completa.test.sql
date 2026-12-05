begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

select has_table('private','eva_whatsapp_consulta_state','estado da consulta existe');
select ok((select relrowsecurity from pg_class where oid='private.eva_whatsapp_consulta_state'::regclass),'estado com RLS ligada');
select has_function('public','eva_whatsapp_consulta_state_get',array['uuid'],'leitura do estado existe');
select has_function('public','eva_whatsapp_consulta_state_set',array['uuid','text','uuid','uuid','jsonb'],'gravação do estado existe');
select has_function('public','eva_whatsapp_consulta_state_clear',array['uuid'],'limpeza do estado existe');
select has_function('public','eva_whatsapp_consulta_scope',array['uuid'],'escopo existe');
select has_function('public','eva_whatsapp_consulta_event',array['uuid','text','jsonb'],'evento existe');

select ok(not has_function_privilege('authenticated','public.eva_whatsapp_consulta_scope(uuid)','EXECUTE'),'navegador não lê o escopo');
select ok(not has_function_privilege('anon','public.eva_whatsapp_consulta_state_get(uuid)','EXECUTE'),'anônimo não lê o estado');
select ok(not has_function_privilege('authenticated','public.eva_whatsapp_consulta_event(uuid,text,jsonb)','EXECUTE'),'navegador não grava evento');
select ok(has_function_privilege('service_role','public.eva_whatsapp_consulta_scope(uuid)','EXECUTE'),'service_role lê o escopo');

set local role authenticated;
select throws_ok($$select public.eva_whatsapp_consulta_state_get(gen_random_uuid())$$,'42501',null,'papel comum é recusado');
reset role;

-- conversa sem sessão do chat não ganha escopo nem estado
set local request.jwt.claims='{"role":"service_role"}';
select is(public.eva_whatsapp_consulta_scope(gen_random_uuid())->>'outcome','NO_SESSION','sem sessão do chat não há escopo');

select * from finish();
rollback;
