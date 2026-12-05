-- Pente fino (20261120100100): o claim do lembrete da consulta por vídeo volta quando não houve envio.
begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select has_function('public', 'eva_whatsapp_consulta_lembrete_release', array['uuid'], 'release existe');
select ok(not has_function_privilege('authenticated', 'public.eva_whatsapp_consulta_lembrete_release(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_whatsapp_consulta_lembrete_release(uuid)', 'EXECUTE'),
  'navegador não solta lembretes');
select ok(has_function_privilege('service_role', 'public.eva_whatsapp_consulta_lembrete_release(uuid)', 'EXECUTE'),
  'service_role solta lembretes');

set local role authenticated;
select throws_ok($$select public.eva_whatsapp_consulta_lembrete_release(gen_random_uuid())$$, '42501', null,
  'papel comum é recusado');
reset role;

set local request.jwt.claims = '{"role":"service_role"}';
select is(public.eva_whatsapp_consulta_lembrete_release(gen_random_uuid()), false, 'conversa sem sessão não solta nada');
select ok(not exists(select 1 from public.eva_event_ledger where event_type = 'whatsapp.consulta.lembrete_liberado'),
  'sem sessão não grava evento');

select * from finish();
rollback;
