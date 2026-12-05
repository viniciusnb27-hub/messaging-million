begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

select has_function('public','eva_whatsapp_consulta_cobertura',array['uuid','integer'],'cobertura existe');
select has_function('public','eva_whatsapp_consulta_reenviar',array['uuid'],'reenvio existe');
select has_function('public','eva_whatsapp_consulta_lembrete_claim',array['integer'],'lembrete existe');

select ok(not has_function_privilege('authenticated','public.eva_whatsapp_consulta_cobertura(uuid,integer)','EXECUTE'),'navegador não executa a cobertura');
select ok(not has_function_privilege('anon','public.eva_whatsapp_consulta_reenviar(uuid)','EXECUTE'),'anônimo não reenvia o link');
select ok(not has_function_privilege('authenticated','public.eva_whatsapp_consulta_lembrete_claim(integer)','EXECUTE'),'navegador não reivindica lembretes');
select ok(has_function_privilege('service_role','public.eva_whatsapp_consulta_cobertura(uuid,integer)','EXECUTE'),'service_role executa a cobertura');

select has_function('public','eva_whatsapp_consulta_video_claim',array['uuid','uuid'],'comando de vídeo por telefone existe');
select ok(not has_function_privilege('authenticated','public.eva_whatsapp_consulta_video_claim(uuid,uuid)','EXECUTE'),'navegador não executa o comando de vídeo');
select ok(not has_function_privilege('anon','public.eva_whatsapp_consulta_video_claim(uuid,uuid)','EXECUTE'),'anônimo não executa o comando de vídeo');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.whatsapp_cadastro_chat'),false,'flag nasce desligada');

-- chamada sem service_role é recusada
set local role authenticated;
select throws_ok($$select public.eva_whatsapp_consulta_cobertura(gen_random_uuid())$$,'42501',null,'papel comum é recusado');
reset role;

-- com a flag desligada nada é decidido nem gravado
set local request.jwt.claims='{"role":"service_role"}';
select is(public.eva_whatsapp_consulta_cobertura(gen_random_uuid())->>'decision','SEM_CADASTRO','conversa inexistente não libera nada');
select ok(not exists(select 1 from public.eva_event_ledger where event_type like 'whatsapp.consulta.%'),'conversa inexistente não grava evento');

select * from finish();
rollback;
