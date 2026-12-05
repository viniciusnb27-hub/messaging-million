\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','MobiMedical','active',true,true)
on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);

insert into auth.users(id,email) values
 ('d9610000-0000-4000-8000-000000000001','registration-owner@example.invalid'),
 ('d9610000-0000-4000-8000-000000000002','registration-other@example.invalid');
insert into public.profiles(id,active) values
 ('d9610000-0000-4000-8000-000000000001',true),
 ('d9610000-0000-4000-8000-000000000002',true);
insert into public.user_roles(user_id,role)
values('d9610000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values(true,'d9610000-0000-4000-8000-000000000001','Synthetic patient sender test')
on conflict(singleton) do update set user_id=excluded.user_id,active=true;
insert into public.crm_empresas(id,name,slug) values
 ('d9611000-0000-4000-8000-000000000001','Registration tenant','registration-tenant'),
 ('d9611000-0000-4000-8000-000000000002','Other registration tenant','other-registration-tenant');
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
values('d9611000-0000-4000-8000-000000000001','d9610000-0000-4000-8000-000000000001','admin',true);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
values
 ('d9612000-0000-4000-8000-000000000001','d9610000-0000-4000-8000-000000000001',
  'Registration device','registration-device','uazapi','connected','https://registration.invalid'),
 ('d9612000-0000-4000-8000-000000000002','d9610000-0000-4000-8000-000000000002',
  'Other tenant device','other-device','uazapi','connected','https://other.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('d9612000-0000-4000-8000-000000000001','d9611000-0000-4000-8000-000000000001'),
 ('d9612000-0000-4000-8000-000000000002','d9611000-0000-4000-8000-000000000002');
insert into public.agents(id,user_id,empresa_id,name,type,status)
values('d9613000-0000-4000-8000-000000000001','d9610000-0000-4000-8000-000000000001',
  'd9611000-0000-4000-8000-000000000001','Existing clinical default','receptive','active');
insert into public.agent_devices(agent_id,device_id,lifecycle)
values('d9613000-0000-4000-8000-000000000001','d9612000-0000-4000-8000-000000000001','active');
insert into public.eva_clinic_product_config(
  empresa_id,product_id,provider_key,default_agent_id,enabled,effect_mode,metadata
) values(
  'd9611000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'MOBIMEDICAL','d9613000-0000-4000-8000-000000000001',false,'OFF','{"keep":"intact"}'
);
select is((select agent_id from private.eva_patient_self_registration_active_route()
  where empresa_id='d9611000-0000-4000-8000-000000000001'),
  'd9613000-0000-4000-8000-000000000001'::uuid,
  'config with no registration metadata retains the exact legacy default route');

select ok(not has_function_privilege('anon',
  'public.eva_patient_self_registration_sender_configure(uuid,uuid,uuid,uuid,text,text,text)','execute'),
  'anon cannot execute sender configuration');
select ok(not has_function_privilege('authenticated',
  'public.eva_patient_self_registration_sender_configure(uuid,uuid,uuid,uuid,text,text,text)','execute'),
  'authenticated cannot execute sender configuration');
select ok(has_function_privilege('service_role',
  'public.eva_patient_self_registration_sender_configure(uuid,uuid,uuid,uuid,text,text,text)','execute'),
  'service_role alone can execute sender configuration');

set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select throws_ok($$select public.eva_patient_self_registration_sender_configure(
 'd9611000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'd9612000-0000-4000-8000-000000000002','d9610000-0000-4000-8000-000000000001',
 'owner-approved-synthetic-test','Approved synthetic test reason',
 'patient-registration-sender:'||repeat('a',40))$$,
 '22023','patient_registration_sender_device_unavailable','device assigned to a different tenant is rejected');
select is((select count(*)::integer from public.agents
  where empresa_id='d9611000-0000-4000-8000-000000000001'
    and restrictions='PATIENT_SELF_REGISTRATION_OTP_ONLY'),0,
  'cross-tenant rejection creates no OTP agent');

select is(public.eva_patient_self_registration_sender_configure(
 'd9611000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'd9612000-0000-4000-8000-000000000001','d9610000-0000-4000-8000-000000000001',
 'owner-approved-synthetic-test','Approved synthetic test reason',
 'patient-registration-sender:'||repeat('a',40))->>'outcome','READY',
 'approved service request configures and verifies the dedicated route');
reset role;
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()
  where empresa_id='d9611000-0000-4000-8000-000000000001'
    and device_id='d9612000-0000-4000-8000-000000000001'),1,
  'exclusive registration metadata resolves the exact assigned sender');
select is((select count(*)::integer from public.agent_devices binding
  join public.agents agent on agent.id=binding.agent_id
  where agent.restrictions='PATIENT_SELF_REGISTRATION_OTP_ONLY'),0,
  'exclusive OTP agent has no active or draining device binding');
select is((select count(*)::integer from public.blast_campaigns campaign
  join public.agents agent on agent.id=campaign.agent_id
  where agent.restrictions='PATIENT_SELF_REGISTRATION_OTP_ONLY'),0,
  'exclusive OTP agent has no campaign');
select is((select count(*)::integer from private.eva_whatsapp_agent_reply_scopes scope
  join public.agents agent on agent.id=scope.agent_id
  where agent.restrictions='PATIENT_SELF_REGISTRATION_OTP_ONLY'),0,
  'exclusive OTP agent has no inbound reply scope');
select ok((select agent.type='receptive' and agent.status='active'
  and agent.restrictions='PATIENT_SELF_REGISTRATION_OTP_ONLY'
  and not agent.crm_enabled and agent.followup_max=0 and agent.llm_api_key is null
  and agent.prompt_compiled is null
  from public.agents agent where agent.id=(select (metadata->>'patientRegistrationAgentId')::uuid
    from public.eva_clinic_product_config where empresa_id='d9611000-0000-4000-8000-000000000001')),
  'agent is active only for the OTP restriction and has no CRM, followups, prompt, or key');
select ok((select default_agent_id='d9613000-0000-4000-8000-000000000001'
  and not enabled and effect_mode='OFF'
  and metadata->>'keep'='intact' and metadata ? 'patientRegistrationAgentId'
  and metadata ? 'patientRegistrationDeviceId'
  from public.eva_clinic_product_config where empresa_id='d9611000-0000-4000-8000-000000000001'),
  'clinical default, effect switches, and unrelated metadata remain unchanged');
reset role;
update public.eva_clinic_product_config
   set metadata=metadata||jsonb_build_object('patientRegistrationDeviceId','not-a-uuid')
 where empresa_id='d9611000-0000-4000-8000-000000000001';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()
  where empresa_id='d9611000-0000-4000-8000-000000000001'),0,
  'partial invalid explicit metadata fails closed rather than falling back to clinical default');
update public.eva_clinic_product_config
   set metadata=metadata||jsonb_build_object('patientRegistrationDeviceId','d9612000-0000-4000-8000-000000000001')
 where empresa_id='d9611000-0000-4000-8000-000000000001';
select is((select count(*)::integer from public.eva_commands
  where empresa_id='d9611000-0000-4000-8000-000000000001'
    and command_type='patient.self_registration_sender.configure'),1,
  'successful configuration has one canonical command');
select is((select count(*)::integer from public.eva_event_ledger
  where empresa_id='d9611000-0000-4000-8000-000000000001'
    and event_type='patient.self_registration_sender.configured'),1,
  'successful configuration has one audit event');

set local role service_role;
select is(public.eva_patient_self_registration_sender_configure(
 'd9611000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'd9612000-0000-4000-8000-000000000001','d9610000-0000-4000-8000-000000000001',
 'owner-approved-synthetic-test','Approved synthetic test reason',
 'patient-registration-sender:'||repeat('a',40))->>'outcome','READY',
 'exact idempotent replay returns the verified saved result');
reset role;
set local role service_role;
select throws_ok($$select public.eva_patient_self_registration_sender_configure(
 'd9611000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'd9612000-0000-4000-8000-000000000001','d9610000-0000-4000-8000-000000000001',
 'different-authorization-reference','Approved synthetic test reason',
 'patient-registration-sender:'||repeat('a',40))$$,
 '22023','patient_registration_sender_idempotency_conflict','divergent idempotent replay is denied');
select throws_ok($$select public.eva_patient_self_registration_sender_configure(
 'd9611000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'd9612000-0000-4000-8000-000000000001','d9610000-0000-4000-8000-000000000002',
 'owner-approved-synthetic-test','Approved synthetic test reason','patient-registration-sender:'||repeat('b',40))$$,
 '42501','patient_registration_sender_actor_denied','non-owner actor is denied');
reset role;

select ok(not has_function_privilege('anon','private.eva_patient_self_registration_active_route()','execute')
  and not has_function_privilege('authenticated','private.eva_patient_self_registration_active_route()','execute')
  and not has_function_privilege('service_role','private.eva_patient_self_registration_active_route()','execute'),
  'private route helper is not directly executable by API roles');

select * from finish();
rollback;
