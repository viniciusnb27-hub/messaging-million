-- Synthetic database contract only: no patient, provider, or production data.
-- Primeira consulta grátis no fim do cadastro do portal (20261028100000): o próprio
-- paciente, pela sessão nativa desbloqueada, recebe a degustação padrão (1 consulta)
-- já ATIVA; uma por cliente, celular e CPF; flag nova OFF; replay idempotente.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_trial_signup'),false,
  'the sign-up flag starts off');
select extensions.ok(has_function_privilege('authenticated','public.eva_patient_clinic_trial_signup_grant()','execute')
  and not has_function_privilege('anon','public.eva_patient_clinic_trial_signup_grant()','execute')
  and not has_function_privilege('service_role','public.eva_patient_clinic_trial_signup_grant()','execute'),
  'only a signed-in patient calls it');
select extensions.ok((select p.prosecdef and p.proconfig=array['search_path=""'] from pg_proc p
  where p.oid='public.eva_patient_clinic_trial_signup_grant()'::regprocedure),'definer with an empty search_path');
select extensions.ok(not has_function_privilege('authenticated','private.eva_clinic_trial_signup_view(private.eva_clinic_degustacoes)','execute'),
  'the view helper is not exposed');

-- Empresa, clínica ativa com rota de CRM, catálogo Individual 203 e duas pacientes do autocadastro.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('ee010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.signup@example.invalid',now(),now()),
 ('ee010000-0000-4000-8000-000000000002','authenticated','authenticated','patient1.signup@example.invalid',now(),now()),
 ('ee010000-0000-4000-8000-000000000003','authenticated','authenticated','patient2.signup@example.invalid',now(),now());
update auth.users set phone=case id when 'ee010000-0000-4000-8000-000000000002'::uuid then '5541977005001' else '5541977005002' end,
 phone_confirmed_at=now() where id in ('ee010000-0000-4000-8000-000000000002','ee010000-0000-4000-8000-000000000003');
insert into public.profiles(id,name,active) values
 ('ee010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('ee010000-0000-4000-8000-000000000002','Synthetic patient one',true),
 ('ee010000-0000-4000-8000-000000000003','Synthetic patient two',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('ee010000-0000-4000-8000-000000000001','c_level'),
 ('ee010000-0000-4000-8000-000000000002','client'),('ee010000-0000-4000-8000-000000000003','client') on conflict do nothing;
-- The plan offer below is approved by the C-Level owner only.
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'ee010000-0000-4000-8000-000000000001','ee010000-0000-4000-8000-000000000001','Synthetic sign-up trial certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('ee010000-0000-4000-8000-000000000001','Synthetic owner','owner.signup@example.invalid',null,null,'c_level','active','supabase'),
 ('ee010000-0000-4000-8000-000000000002','Synthetic patient one',null,'5541977005001','52998224725','client','active','supabase'),
 ('ee010000-0000-4000-8000-000000000003','Synthetic patient two',null,'5541977005002','11144477735','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('ee020000-0000-4000-8000-000000000001','Signup Trial','signup-trial',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('ee020000-0000-4000-8000-000000000001','ee010000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
-- Only this tenant has an active MobiMedical clinic in the transaction (the scope needs exactly one).
update public.eva_clinic_product_config set enabled=false where provider_key='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('ee040000-0000-4000-8000-000000000001','Synthetic Signup','ee010000-0000-4000-8000-000000000001','ee020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('ee050000-0000-4000-8000-000000000001','ee040000-0000-4000-8000-000000000001','Synthetic','ee020000-0000-4000-8000-000000000001');
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
 values ('ee030000-0000-4000-8000-000000000001','ee010000-0000-4000-8000-000000000001','ee020000-0000-4000-8000-000000000001',
  'Synthetic clinic agent','receptive','active',true,'ee040000-0000-4000-8000-000000000001','ee050000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('ee020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','ee030000-0000-4000-8000-000000000001',
  'https://clinic.invalid',true,'ACTIVE','{}');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('ee020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'ee010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('ee020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('ee070000-0000-4000-8000-000000000001','ee020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'signup-fixture','pa_individual');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is(public.eva_finance_approve_patient_plan_offer('ee020000-0000-4000-8000-000000000001','ee010000-0000-4000-8000-000000000001',
  'ee070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','signup-individual',
  now()-interval '1 day',now()+interval '1 year','signup-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
select set_config('request.jwt.claim.role','',true);

-- Native accounts, unlocked devices and completed self-registration consents.
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('ee010000-0000-4000-8000-000000000002','ee020000-0000-4000-8000-000000000001'),
 ('ee010000-0000-4000-8000-000000000003','ee020000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,created_at,updated_at,not_after) values
 ('ee080000-0000-4000-8000-000000000002','ee010000-0000-4000-8000-000000000002',now(),now(),now()+interval '1 day'),
 ('ee080000-0000-4000-8000-000000000003','ee010000-0000-4000-8000-000000000003',now(),now(),now()+interval '1 day');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,pin_hash) values
 (repeat('d',64),'ee010000-0000-4000-8000-000000000002','ee080000-0000-4000-8000-000000000002',encode(extensions.digest(repeat('a',64),'sha256'),'hex'),repeat('e',64)),
 (repeat('c',64),'ee010000-0000-4000-8000-000000000003','ee080000-0000-4000-8000-000000000003',encode(extensions.digest(repeat('b',64),'sha256'),'hex'),repeat('e',64));
insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,phone_key_hash,request_ip_hash,consent_version,status,route_empresa_id,bound_user_id,completed_at) values
 ('ee090000-0000-4000-8000-000000000002',repeat('1',64),repeat('2',64),repeat('3',64),'portal-patient-registration-v1','COMPLETED','ee020000-0000-4000-8000-000000000001','ee010000-0000-4000-8000-000000000002',now()),
 ('ee090000-0000-4000-8000-000000000003',repeat('4',64),repeat('5',64),repeat('3',64),'portal-patient-registration-v1','COMPLETED','ee020000-0000-4000-8000-000000000001','ee010000-0000-4000-8000-000000000003',now());
insert into private.eva_patient_self_registration_consents(challenge_id,user_id,consent_version,request_ip_hash,completed_at) values
 ('ee090000-0000-4000-8000-000000000002','ee010000-0000-4000-8000-000000000002','portal-patient-registration-v1',repeat('3',64),now()),
 ('ee090000-0000-4000-8000-000000000003','ee010000-0000-4000-8000-000000000003','portal-patient-registration-v1',repeat('3',64),now());

create function pg_temp.as_patient(p_user uuid,p_session uuid,p_proof text) returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub',p_user::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',p_user,'role','authenticated','session_id',p_session)::text,true);
 perform set_config('request.headers',jsonb_build_object('x-eva-patient-proof',p_proof)::text,true);
end; $$;
create function pg_temp.one() returns void language sql as $$
 select pg_temp.as_patient('ee010000-0000-4000-8000-000000000002','ee080000-0000-4000-8000-000000000002',repeat('a',64)) $$;
create function pg_temp.two() returns void language sql as $$
 select pg_temp.as_patient('ee010000-0000-4000-8000-000000000003','ee080000-0000-4000-8000-000000000003',repeat('b',64)) $$;
create function pg_temp.client(p_user uuid) returns uuid language sql as $$
 select client_id from public.eva_client_auth_links where user_id=p_user and status='ACTIVE' $$;

-- Flags: the existing degustação flag alone is not enough.
select pg_temp.one();
select extensions.is(public.eva_patient_clinic_trial_signup_grant()->>'outcome','DISABLED','both flags off: nothing happens');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('ee020000-0000-4000-8000-000000000001','eva.clinic_trial',true);
select extensions.is(public.eva_patient_clinic_trial_signup_grant()->>'outcome','DISABLED','eva.clinic_trial alone: still nothing');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id='ee010000-0000-4000-8000-000000000002'),0,
  'disabled does not even create the client');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('ee020000-0000-4000-8000-000000000001','eva.clinic_trial_signup',true);

-- Session gates: no proof, locked device.
select set_config('request.headers','{}',true);
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_signup_grant()$q$,'42501','patient_clinic_trial_denied','no browser proof: denied');
select pg_temp.one();
update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second' where token_hash=repeat('d',64);
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_signup_grant()$q$,'42501','patient_clinic_trial_denied','locked device: denied');
update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes' where token_hash=repeat('d',64);
update private.eva_patient_self_registration_consents set completed_at=null where user_id='ee010000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_signup_grant()$q$,'42501','patient_clinic_trial_denied','sign-up not completed: denied');
update private.eva_patient_self_registration_consents set completed_at=now() where user_id='ee010000-0000-4000-8000-000000000002';

-- Granted and already active: one free consultation, PAGANTE by the trial, no charge.
select set_config('test.first',public.eva_patient_clinic_trial_signup_grant()::text,true);
select extensions.is(current_setting('test.first')::jsonb->>'outcome','GRANTED','the patient receives the free consultation');
select extensions.is(current_setting('test.first')::jsonb->>'status','ATIVA','already active');
select extensions.is(current_setting('test.first')::jsonb->>'activationOutcome','ACTIVATED','by the existing activation');
select extensions.is(current_setting('test.first')::jsonb->>'kind','CONSULTA','the default: one consultation');
select extensions.ok(not (current_setting('test.first')::jsonb ?| array['cpf','phone','clientId','grantedByRef','reason']),
  'the browser gets no personal data');
select extensions.ok(pg_temp.client('ee010000-0000-4000-8000-000000000002') is not null,'the client was created and linked');
select extensions.is((select granted_via from private.eva_clinic_degustacoes where client_id=pg_temp.client('ee010000-0000-4000-8000-000000000002')),
  'PORTAL','recorded as granted by the portal sign-up');
select extensions.is(private.eva_patient_plan_financial_state('ee020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  pg_temp.client('ee010000-0000-4000-8000-000000000002'))->>'financialStatus','PAGANTE','the pronto atendimento opens by the paid path');
select extensions.is((select count(*)::integer from public.eva_finance_contracts
  where source_lead_id=pg_temp.client('ee010000-0000-4000-8000-000000000002')),0,'no contract');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('ee020000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid,pg_temp.client('ee010000-0000-4000-8000-000000000002'))),1,'with PA evidence');

-- Replay is idempotent.
select extensions.is(public.eva_patient_clinic_trial_signup_grant()->>'outcome','EXISTING','a second call is a replay');
select extensions.is((select count(*)::integer from private.eva_clinic_degustacoes where empresa_id='ee020000-0000-4000-8000-000000000001'),1,
  'and creates nothing');

-- Patient two: each refusal below runs in a savepoint.
select pg_temp.two();
select extensions.ok(private.eva_patient_plan_scope('ee010000-0000-4000-8000-000000000003',true)->>'clientId' is not null,
  'patient two has her client before the refusals below');
select set_config('test.cmd',(select id::text from public.eva_commands where command_type='patient.clinic_degustacao.change' limit 1),true);

-- One per CPF: a CPF that already used the old 207 trial (another client) is denied.
savepoint cpf_case;
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ee060000-0000-4000-8000-000000000009','ee020000-0000-4000-8000-000000000001','ee040000-0000-4000-8000-000000000001',
  'ee050000-0000-4000-8000-000000000001','Synthetic other lead','5541900000009');
insert into private.eva_clinic_trial_provisionings(empresa_id,product_id,client_id,actor_user_id,cpf_sha256,provider_config_sha256,native_session_id,proof_hash,consent_command_id)
 values('ee020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'ee060000-0000-4000-8000-000000000009',
  'ee010000-0000-4000-8000-000000000002',encode(extensions.digest('11144477735','sha256'),'hex'),repeat('9',64),
  'ee080000-0000-4000-8000-000000000002',repeat('9',64),current_setting('test.cmd')::uuid);
select extensions.is(public.eva_patient_clinic_trial_signup_grant()->>'denyReason','CPF_ALREADY_USED','a CPF that used the old 207 trial is denied');
select extensions.is((select count(*)::integer from private.eva_clinic_degustacoes where empresa_id='ee020000-0000-4000-8000-000000000001'),1,
  'no second trial');
rollback to savepoint cpf_case;

-- One per phone: a confirmed phone already used by another trial is denied.
savepoint phone_case;
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ee060000-0000-4000-8000-000000000008','ee020000-0000-4000-8000-000000000001','ee040000-0000-4000-8000-000000000001',
  'ee050000-0000-4000-8000-000000000001','Synthetic sold lead','5541900000008');
insert into private.eva_clinic_degustacoes(empresa_id,product_id,client_id,kind,consultations_granted,days_granted,phone_sha256,
  granted_via,granted_by_ref,reason,grant_command_id)
 values('ee020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'ee060000-0000-4000-8000-000000000008','CONSULTA',1,30,
  encode(extensions.digest('41977005002','sha256'),'hex'),'SPIN','agent:synthetic','Oferta no SPIN',current_setting('test.cmd')::uuid);
select extensions.is(public.eva_patient_clinic_trial_signup_grant()->>'denyReason','PHONE_ALREADY_USED','a phone that already had a trial is denied');
rollback to savepoint phone_case;

-- Already a clinic patient (binding from the LSX import or a previous visit): skipped.
savepoint provider_case;
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
 values('ee020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,pg_temp.client('ee010000-0000-4000-8000-000000000003'),
  'MOBIMEDICAL',encode(extensions.digest('11144477735','sha256'),'hex'),'ACTIVE',now(),'{"identityHashScheme":"sha256-cpf-digits-v1"}');
select extensions.is(public.eva_patient_clinic_trial_signup_grant()->>'skipReason','PROVIDER_PATIENT','an existing clinic patient gets no free trial');
rollback to savepoint provider_case;

-- Former paying customer: skipped.
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
 values('ee0a0000-0000-4000-8000-000000000001','ee020000-0000-4000-8000-000000000001','person','Synthetic patient two','11144477735',
  pg_temp.client('ee010000-0000-4000-8000-000000000003'));
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
 values('ee0b0000-0000-4000-8000-000000000001','ee020000-0000-4000-8000-000000000001','ee0a0000-0000-4000-8000-000000000001',
  pg_temp.client('ee010000-0000-4000-8000-000000000003'),'signup-former','cancelled',3990);
select extensions.is(public.eva_patient_clinic_trial_signup_grant()->>'outcome','SKIPPED','a former customer gets no free trial');
select extensions.is((select count(*)::integer from private.eva_clinic_degustacoes where empresa_id='ee020000-0000-4000-8000-000000000001'),1,
  'still only the first trial');

select * from extensions.finish();
rollback;
