-- 20261031240100: /entrada-clinica diz "Entrar" a quem já tem conta. Sintético, só rollback.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_function_privilege('anon','public.eva_patient_limited_first_access_has_account(uuid)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_limited_first_access_has_account(uuid)','execute')
  and has_function_privilege('service_role','public.eva_patient_limited_first_access_has_account(uuid)','execute')
  and (select prosecdef and coalesce(array_to_string(proconfig,','),'') like '%search_path=%' from pg_proc
       where oid='public.eva_patient_limited_first_access_has_account(uuid)'::regprocedure),
  'DEFINER with empty search_path, service_role only');
select throws_ok($$select public.eva_patient_limited_first_access_has_account(gen_random_uuid())$$,'42501',
  'patient_limited_first_access_denied','refuses any role but service_role');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_limited_first_access_has_account(gen_random_uuid()),'{"hasAccount": false}'::jsonb,
  'an unknown or expired handoff says nothing');

-- Conta de paciente com o mesmo CPF do handoff.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('e3a00000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000401',now(),now(),now());
insert into public.crm_empresas(id,name,slug) values('e3a10000-0000-4000-8000-000000000001','Entrada test','entrada-test');
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('e3a00000-0000-4000-8000-000000000001','Synthetic patient','entrada.f3@example.invalid','5511999000401','52998224725','client','active','supabase')
on conflict(user_id) do update set cpf_digits=excluded.cpf_digits,status='active';
select ok(not exists(select 1 from private.eva_patient_auth_accounts where user_id='e3a00000-0000-4000-8000-000000000001'),
  'fixture: no patient account yet');

-- Handoff sintético: só as colunas que a RPC lê (chaves estrangeiras desligadas no fixture).
create temp table h as select gen_random_uuid() id;
set local session_replication_role = replica;
insert into private.eva_patient_whatsapp_clinic_guest_handoffs
  (id,challenge_id,empresa_id,product_id,lead_id,conversation_id,command_id,cpf_sha256,guest_state,expires_at)
select (select id from h), gen_random_uuid(), 'e3a10000-0000-4000-8000-000000000001', gen_random_uuid(), gen_random_uuid(),
  gen_random_uuid(), gen_random_uuid(), encode(sha256(convert_to('52998224725','UTF8')),'hex'), 'INITIAL_ACCESS_ONLY',
  now()+interval '1 hour';
set local session_replication_role = origin;
select ok(public.eva_patient_limited_first_access_has_account((select id from h))->>'hasAccount'='false',
  'a CPF without a patient account still gets the sign-up');
-- Conta com o mesmo CPF, mas de OUTRA empresa: não conta (trem 49).
insert into public.crm_empresas(id,name,slug) values('e3a10000-0000-4000-8000-000000000002','Entrada outra','entrada-outra');
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('e3a00000-0000-4000-8000-000000000001','e3a10000-0000-4000-8000-000000000002');
select ok(public.eva_patient_limited_first_access_has_account((select id from h))->>'hasAccount'='false',
  'a patient account of another company does not turn the link into "Entrar"');
update private.eva_patient_auth_accounts set empresa_id='e3a10000-0000-4000-8000-000000000001'
 where user_id='e3a00000-0000-4000-8000-000000000001';
select ok(public.eva_patient_limited_first_access_has_account((select id from h))->>'hasAccount'='true',
  'the same CPF with a patient account gets "Entrar"');

-- Limite de tentativas por link no redeem repetido (trem 49): 5 CPFs diferentes do confirmado e trava.
-- FKs desligadas também durante as chamadas: o fixture não monta conversa, agente e chip reais.
create temp table c as select gen_random_uuid() id, gen_random_uuid() hid;
set local session_replication_role = replica;
insert into private.eva_patient_first_access_challenges
  (id,empresa_id,product_id,lead_id,conversation_id,inbound_message_id,agent_id,device_id,command_id,status,expires_at,consumed_at)
select (select id from c),'e3a10000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),
  gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),'CLINIC_HANDOFF_REDEEMED',now()+interval '1 hour',now();
insert into private.eva_patient_whatsapp_clinic_guest_handoffs
  (id,challenge_id,empresa_id,product_id,lead_id,conversation_id,command_id,cpf_sha256,guest_state,expires_at)
select (select hid from c),(select id from c),'e3a10000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),
  gen_random_uuid(),gen_random_uuid(),encode(sha256(convert_to('52998224725','UTF8')),'hex'),'INITIAL_ACCESS_ONLY',
  now()+interval '1 hour';
select is(public.eva_patient_limited_first_access_command('redeem',
    jsonb_build_object('challenge_id',(select id from c),'cpf_digits','52998224725'))->>'handoffId',
  (select hid::text from c), 'the confirmed CPF recovers the link');
select is(public.eva_patient_limited_first_access_command('redeem',
    jsonb_build_object('challenge_id',(select id from c),'cpf_digits','11144477735')),'{}'::jsonb,
  'another CPF is refused');
select is((select redeem_failed_attempts from private.eva_patient_whatsapp_clinic_guest_handoffs where id=(select hid from c)),1,
  'the refused CPF counts one attempt on the link');
do $$ begin
  for i in 1..6 loop
    perform public.eva_patient_limited_first_access_command('redeem',
      jsonb_build_object('challenge_id',(select id from c),'cpf_digits','11144477735'));
  end loop;
end $$;
select is((select redeem_failed_attempts from private.eva_patient_whatsapp_clinic_guest_handoffs where id=(select hid from c)),5,
  'the counter stops at 5');
select is(public.eva_patient_limited_first_access_command('redeem',
    jsonb_build_object('challenge_id',(select id from c),'cpf_digits','52998224725')),'{}'::jsonb,
  'after 5 wrong CPFs even the confirmed CPF is refused on that link');
set local session_replication_role = origin;

select * from finish();
rollback;
