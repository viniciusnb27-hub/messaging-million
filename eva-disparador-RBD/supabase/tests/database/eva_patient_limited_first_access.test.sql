-- Synthetic contract for the time-limited onboarding capability. No OTP,
-- Auth-account, provider, production, or external effects are used.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select has_function('public','eva_patient_limited_first_access_command',array['text','jsonb'],'service command exists');
select ok(has_function_privilege('service_role','public.eva_patient_limited_first_access_command(text,jsonb)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_limited_first_access_command(text,jsonb)','execute'),
  'only service role can invoke the command');

insert into public.crm_empresas(id,name,slug) values('d1020000-0000-4000-8000-000000000001','Limited Access Test','limited-access-test') on conflict(id) do nothing;
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true) on conflict(code) do update set status='active';
insert into auth.users(id,email) values('d1010000-0000-4000-8000-000000000001','limited-access@example.invalid') on conflict(id) do nothing;
-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id,name,active) values('d1010000-0000-4000-8000-000000000001','Synthetic agent owner',true) on conflict(id) do update set active=true;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('d1020000-0000-4000-8000-000000000001', 'd1010000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status) values('d1030000-0000-4000-8000-000000000001','d1010000-0000-4000-8000-000000000001','d1020000-0000-4000-8000-000000000001','Synthetic','receptive','active');
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values('d1040000-0000-4000-8000-000000000001','d1010000-0000-4000-8000-000000000001','Synthetic','limited-test','uazapi','connected','https://provider.invalid');
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number) values('d1050000-0000-4000-8000-000000000001','d1030000-0000-4000-8000-000000000001','d1040000-0000-4000-8000-000000000001','d1020000-0000-4000-8000-000000000001','5511999999999');
insert into public.pipelines(id,name,owner_id,empresa_id) values('d1060000-0000-4000-8000-000000000001','Synthetic','d1010000-0000-4000-8000-000000000001','d1020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values('d1070000-0000-4000-8000-000000000001','d1060000-0000-4000-8000-000000000001','Synthetic','d1020000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number) values('d1080000-0000-4000-8000-000000000001','d1020000-0000-4000-8000-000000000001','d1060000-0000-4000-8000-000000000001','d1070000-0000-4000-8000-000000000001','d1050000-0000-4000-8000-000000000001','Synthetic','5511999999999');
insert into public.messages(id,conversation_id,role,content) values('d1090000-0000-4000-8000-000000000001','d1050000-0000-4000-8000-000000000001','user','synthetic inbound');
insert into public.eva_reason_codes(code,domain,title,risk_class) values('CLINIC_OPERATION','CLINIC','Synthetic clinic operation','HIGH') on conflict(code) do nothing;
insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code)
select 'd1020000-0000-4000-8000-000000000001',p.id,'clinic.patient.first-access.issue','clinic.patient_first_access','d1090000-0000-4000-8000-000000000001','limited-fixture-issue','{}','EXECUTED','system.internal','HIGH',false,false,'CLINIC_OPERATION'
from public.eva_products p where p.code='MOBIMEDICAL';
insert into private.eva_patient_first_access_challenges(id,empresa_id,product_id,lead_id,conversation_id,inbound_message_id,agent_id,device_id,command_id,status,expires_at,consumed_at)
select 'd1100000-0000-4000-8000-000000000001','d1020000-0000-4000-8000-000000000001',p.id,'d1080000-0000-4000-8000-000000000001','d1050000-0000-4000-8000-000000000001','d1090000-0000-4000-8000-000000000001','d1030000-0000-4000-8000-000000000001','d1040000-0000-4000-8000-000000000001',c.id,'CLINIC_HANDOFF_REDEEMED',now()+interval '1 hour',now()
from public.eva_products p cross join lateral (select id from public.eva_commands where idempotency_key='limited-fixture-issue') c where p.code='MOBIMEDICAL';
insert into private.eva_patient_whatsapp_clinic_guest_handoffs(id,challenge_id,empresa_id,product_id,lead_id,conversation_id,command_id,cpf_sha256,guest_state,expires_at)
select 'd1110000-0000-4000-8000-000000000001','d1100000-0000-4000-8000-000000000001','d1020000-0000-4000-8000-000000000001',p.id,'d1080000-0000-4000-8000-000000000001','d1050000-0000-4000-8000-000000000001',c.id,repeat('a',64),'INITIAL_ACCESS_ONLY',now()+interval '1 hour'
from public.eva_products p cross join lateral (select id from public.eva_commands where idempotency_key='limited-fixture-issue') c where p.code='MOBIMEDICAL';

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_whatsapp_clinic_handoff_guest_context('d1110000-0000-4000-8000-000000000001')->>'outcome','UNAVAILABLE','legacy guest context refuses INITIAL_ACCESS_ONLY');
select is((select count(*)::integer from public.eva_patient_first_access_otp_candidates(50)),0,'legacy OTP candidate worker cannot see the limited handoff');
select is(public.eva_patient_first_access_otp_issue('d1110000-0000-4000-8000-000000000001',repeat('b',64))->>'outcome','UNAVAILABLE','legacy OTP issuer refuses the limited handoff');
select is(public.eva_patient_limited_first_access_command('session',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001'))->>'unlocked','false','session begins locked and returns no name');
select is(public.eva_patient_limited_first_access_command('pin',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','full_name','Synthetic Patient','pin_hash',repeat('c',64)))->>'unlocked','true','one-time PIN setup opens a 15-minute limited session');
select is(public.eva_patient_limited_first_access_command('session',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001'))->>'firstName','Synthetic','unlocked limited session returns first name only');
select is((select count(*)::integer from public.eva_commands where command_type='clinic.patient.limited-first-access.mutate' and idempotency_key like '%:pin'),1,'PIN setup emits one governed idempotent command');
select is(public.eva_patient_limited_first_access_command('pin',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','full_name','Changed Name','pin_hash',repeat('c',64)))->>'firstName','Synthetic','same PIN replay does not overwrite name and exposes first name only');
select is(public.eva_patient_limited_first_access_command('pin',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','full_name','Changed Name','pin_hash',repeat('d',64))),'{}'::jsonb,'different PIN cannot replace configured PIN');
-- Revisão 25/10, item 8 (20261026480100): com PIN criado, 'pin' não é oráculo sem contagem.
select is((select initial_pin_failed_attempts::integer from private.eva_patient_whatsapp_clinic_guest_handoffs where id='d1110000-0000-4000-8000-000000000001'),1,'item 8: PIN diferente pelo ramo pin conta falha');
select ok((select initial_unlocked_until<=now() from private.eva_patient_whatsapp_clinic_guest_handoffs where id='d1110000-0000-4000-8000-000000000001'),'item 8: PIN diferente pelo ramo pin fecha a sessão aberta');
select is(public.eva_patient_limited_first_access_command('pin',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','full_name','Synthetic Patient','pin_hash',repeat('c',64))),'{}'::jsonb,'item 8: fora da sessão, o PIN certo pelo ramo pin responde igual ao errado');
select is((select initial_pin_failed_attempts::integer from private.eva_patient_whatsapp_clinic_guest_handoffs where id='d1110000-0000-4000-8000-000000000001'),1,'item 8: e não abre a sessão nem conta como falha');
select ok((select initial_unlocked_until<=now() and initial_full_name='Synthetic Patient' from private.eva_patient_whatsapp_clinic_guest_handoffs where id='d1110000-0000-4000-8000-000000000001'),'item 8: o ramo pin não reabre a sessão nem troca o nome');
select is(public.eva_patient_limited_first_access_command('unlock',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','pin_hash',repeat('d',64))),'{}'::jsonb,'wrong PIN fails without returning identity data');
select is((select initial_pin_failed_attempts::integer from private.eva_patient_whatsapp_clinic_guest_handoffs where id='d1110000-0000-4000-8000-000000000001'),2,'failed unlock is durably counted on the handoff (item 8: plus the pin failure above)');
update private.eva_patient_whatsapp_clinic_guest_handoffs set initial_pin_failed_attempts=4 where id='d1110000-0000-4000-8000-000000000001';
select is(public.eva_patient_limited_first_access_command('unlock',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','pin_hash',repeat('d',64))),'{}'::jsonb,'fifth failed attempt is denied');
select is(public.eva_patient_limited_first_access_command('unlock',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','pin_hash',repeat('c',64))),'{}'::jsonb,'fifth failure locks even the correct PIN');
select is(public.eva_patient_limited_first_access_command('pin',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','full_name','Synthetic Patient','pin_hash',repeat('c',64))),'{}'::jsonb,'same-PIN replay cannot bypass lockout');
select is(public.eva_patient_limited_first_access_command('session',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001'))->>'firstName',null,'locked session withholds first name');
select is(public.eva_patient_limited_first_access_command('logout',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001'))->>'unlocked','false','logout revokes the limited handoff');
select ok((select guest_state='REVOKED' and revoked_at is not null and expires_at>now() and initial_pin_hash=repeat('c',64) and initial_pin_failed_attempts=5 from private.eva_patient_whatsapp_clinic_guest_handoffs where id='d1110000-0000-4000-8000-000000000001'),'logout revokes only guest capability and preserves evidence and original expiry');
select is(public.eva_patient_limited_first_access_command('session',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001')),'{}'::jsonb,'revoked guest cannot recover a session');
select is(public.eva_patient_limited_first_access_command('unlock',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001','pin_hash',repeat('c',64))),'{}'::jsonb,'revoked guest cannot unlock with its prior PIN');
select is(public.eva_patient_limited_first_access_command('logout',jsonb_build_object('handoff_id','d1110000-0000-4000-8000-000000000001'))->>'unlocked','false','logout retry is idempotent and cannot revive the capability');
select is((select count(*)::integer from public.eva_event_ledger where aggregate_type='clinic.patient_guest_handoff' and aggregate_id='d1110000-0000-4000-8000-000000000001' and reason_code='CLINIC_OPERATION' and payload::text not like '%Synthetic Patient%' and payload::text not like repeat('c',64)),2,'mutation events link to handoff without name or PIN hash');
select * from finish();
rollback;
