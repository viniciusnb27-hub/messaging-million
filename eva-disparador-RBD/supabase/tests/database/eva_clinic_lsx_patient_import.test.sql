-- LSX -> EVA patient import (20261024270300): tables/RLS/grants, dry-run that only
-- counts, apply with an auditable provenance accepted by binding ownership, refresh,
-- conflicts, courtesy queue and the portal claim guarded by the verified phone.
-- All fixtures are synthetic and rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Structure, RLS and grants ────────────────────────────────────────────────────────────
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_clinic_lsx_import_runs'::regclass),'runs table has RLS on');
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_clinic_lsx_import_patients'::regclass),'receipts table has RLS on');
select extensions.ok((select count(*)>0 from pg_policies where schemaname='private' and tablename='eva_clinic_lsx_import_runs'),'runs table has a policy');
select extensions.ok((select count(*)>0 from pg_policies where schemaname='private' and tablename='eva_clinic_lsx_import_patients'),'receipts table has a policy');
select extensions.ok(not has_table_privilege(r,t,p),format('%s has no %s on %s',r,p,t))
 from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_clinic_lsx_import_runs','private.eva_clinic_lsx_import_patients']) t,
  unnest(array['SELECT','INSERT','UPDATE','DELETE']) p;
select extensions.hasnt_column('private','eva_clinic_lsx_import_patients','cpf','receipts never store a raw CPF');
select extensions.hasnt_column('private','eva_clinic_lsx_import_patients','phone','receipts never store a raw phone');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid=f::regprocedure),format('%s is definer with empty search path',f))
 from unnest(array['public.eva_clinic_lsx_import_run_start(uuid,uuid,text,integer)',
  'public.eva_clinic_lsx_import_apply_page(uuid,integer,jsonb,integer,integer)',
  'public.eva_clinic_lsx_import_run_fail(uuid,text)',
  'public.eva_clinic_lsx_import_courtesy_claim(uuid,uuid,integer)',
  'public.eva_clinic_lsx_import_courtesy_mark(uuid,boolean,text)']) f;
select extensions.ok(has_function_privilege('service_role',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE')
 and not has_function_privilege('authenticated',f,'EXECUTE'),format('%s is executable by service_role only',f))
 from unnest(array['public.eva_clinic_lsx_import_run_start(uuid,uuid,text,integer)',
  'public.eva_clinic_lsx_import_apply_page(uuid,integer,jsonb,integer,integer)',
  'public.eva_clinic_lsx_import_run_fail(uuid,text)',
  'public.eva_clinic_lsx_import_courtesy_claim(uuid,uuid,integer)',
  'public.eva_clinic_lsx_import_courtesy_mark(uuid,boolean,text)']) f;
select extensions.ok(not has_function_privilege(r,f,'EXECUTE'),format('%s cannot execute %s',r,f))
 from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_clinic_lsx_import_one(private.eva_clinic_lsx_import_runs,jsonb)',
   'private.eva_clinic_lsx_phone_tail_hash(text)']) f;
select extensions.ok(not (select prosecdef from pg_proc where oid='private.eva_clinic_lsx_phone_tail_hash(text)'::regprocedure),'phone helper is security invoker');
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_lsx_import'),false,'import flag defaults off');
select extensions.is((select count(*)::integer from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='private' and p.proname='eva_clinic_lsx_import_patch'),0,'the patch helper is removed');
select extensions.ok(position($$'importedBinding'$$ in pg_get_functiondef('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)'::regprocedure))>0,
 'paid P.A. claim tells the Edge the binding is imported and not yet stamped');
select extensions.ok(position($$b.metadata ? 'importReceiptId' and not (b.metadata ? 'receiptHash') then continue$$ in
 pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,
 'automatic reconciliation skips imported bindings not yet stamped in LSX');
select extensions.is(private.eva_clinic_lsx_phone_tail_hash('+55 (41) 99100-0002'),private.eva_clinic_lsx_phone_tail_hash('4191000002'),
 'phone hash ignores country code, area code and the ninth digit');
select extensions.is(private.eva_clinic_lsx_phone_tail_hash('123'),null,'too short a phone counts as no phone');

-- ── Fixture (same shape as eva_patient_plan_scope_reuse_lead) ────────────────────────────
insert into public.crm_empresas(id,name,slug,active) values
 ('c7100000-0000-4000-8000-000000000001','LSX import fixture','lsx-import-fixture',true);
insert into auth.users(id,email,phone,phone_confirmed_at,raw_app_meta_data) values
 ('c7000000-0000-4000-8000-000000000001','lsx-owner@example.invalid','5541992000001',now(),'{}'),
 ('c7000000-0000-4000-8000-000000000002','lsx-patient@example.invalid','5541991000002',now(),
  '{"eva_patient_self_registration_challenge_id":"c7400000-0000-4000-8000-000000000002"}');
insert into public.profiles(id,active) values('c7000000-0000-4000-8000-000000000001',true)
 on conflict(id) do update set active=true;
insert into public.eva_products(id,code,name,status)
 values('c7200000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.lsx_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.lsx_empresa','c7100000-0000-4000-8000-000000000001',true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('c7210000-0000-4000-8000-000000000001','LSX import pipeline','c7000000-0000-4000-8000-000000000001','c7100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('c7220000-0000-4000-8000-000000000001','c7210000-0000-4000-8000-000000000001','Patients','c7100000-0000-4000-8000-000000000001');
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c7100000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
 values('c7230000-0000-4000-8000-000000000001','c7000000-0000-4000-8000-000000000001','c7100000-0000-4000-8000-000000000001',
  'LSX import agent','receptive','active',true,'c7210000-0000-4000-8000-000000000001','c7220000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('c7100000-0000-4000-8000-000000000001',current_setting('test.lsx_product')::uuid,'MOBIMEDICAL',true,'ACTIVE',
  'c7230000-0000-4000-8000-000000000001','https://clinic.invalid');

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.page(p_run jsonb,p_page integer,p_patients jsonb,p_next integer) returns jsonb language sql as $$
 select public.eva_clinic_lsx_import_apply_page((p_run->>'runId')::uuid,p_page,p_patients,p_next,jsonb_array_length(p_patients));
$$;
select pg_temp.as_service();

-- ── Flag off: APPLY refused, DRY_RUN only counts ─────────────────────────────────────────
select extensions.throws_ok($q$select public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'APPLY',0)$q$,
 '42501','lsx_import_apply_disabled','APPLY is refused while eva.clinic_lsx_import is off');
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'DRY_RUN',0)::text,true);
select set_config('test.result',pg_temp.page(current_setting('test.run')::jsonb,1,'[
 {"providerPatientId":"101","cpf":"111.444.777-35","name":"Paciente Sintético","phone":"(41) 98888-7777","providerStatus":"ACTIVE","planId":"203","planExpiry":"2099-12-31","isHolder":true},
 {"providerPatientId":"102","cpf":"","name":"Dependente sem CPF","isHolder":false},
 {"providerPatientId":"103","cpf":"529.982.247-25","name":"Dependente com CPF","isHolder":false}]'::jsonb,null)::text,true);
select extensions.is(current_setting('test.result')::jsonb->>'status','COMPLETED','dry run completes on the last page');
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,NEW}','1','dry run counts the importable patient as new');
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,skipCodes,cpf_missing_or_invalid}','1','a patient without CPF is skipped');
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,skipCodes,dependent_not_imported}','1','a dependent is skipped');
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_import_patients),0,'dry run writes no receipt');
select extensions.is((select count(*)::integer from public.eva_clinic_provider_bindings where empresa_id=current_setting('test.lsx_empresa')::uuid),0,'dry run writes no binding');
select extensions.is((select count(*)::integer from public.crm_leads where empresa_id=current_setting('test.lsx_empresa')::uuid),0,'dry run creates no lead');
select extensions.is(public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'DRY_RUN',60)->>'idle',
 'true','a recent completed run makes the next tick idle');

-- ── Flag on: APPLY imports with provenance ───────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.lsx_empresa')::uuid,'eva.clinic_lsx_import',true);
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'APPLY',0)::text,true);
select extensions.throws_ok($q$select pg_temp.page(current_setting('test.run')::jsonb,2,'[]'::jsonb,null)$q$,'55000','lsx_import_page_out_of_order',
 'pages are applied in order');
select set_config('test.result',pg_temp.page(current_setting('test.run')::jsonb,1,'[
 {"providerPatientId":"101","cpf":"11144477735","name":"Paciente Sintético","phone":"(41) 98888-7777","providerStatus":"ACTIVE","planId":"203","planExpiry":"2099-12-31","isHolder":true}]'::jsonb,2)::text,true);
select extensions.is(current_setting('test.result')::jsonb->>'status','RUNNING','a run with a next page keeps running across ticks');
select extensions.is(public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'APPLY',0)->>'nextPage',
 '2','the next tick resumes the same run at the next page');
select set_config('test.result',pg_temp.page(current_setting('test.run')::jsonb,2,'[]'::jsonb,null)::text,true);
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,NEW}','1','apply imports the new patient');
select set_config('test.client',(select client_id::text from private.eva_clinic_lsx_import_patients where provider_patient_id='101'),true);
select extensions.ok((select status='IMPORTED' and cpf_sha256=encode(extensions.digest('11144477735','sha256'),'hex')
 and phone_tail_sha256=private.eva_clinic_lsx_phone_tail_hash('41988887777') and courtesy_status='NOT_REQUIRED'
 from private.eva_clinic_lsx_import_patients where provider_patient_id='101'),'receipt keeps only hashes and keeps a paying patient out of the courtesy (20261026200100)');
select extensions.ok((select contact_number is null and primary_email is null and pipeline_id='c7210000-0000-4000-8000-000000000001'
 and routed_product_id=current_setting('test.lsx_product')::uuid from public.crm_leads where id=current_setting('test.client')::uuid),
 'imported lead has no phone or e-mail (no campaign consent) and sits in the agent route');
select extensions.is((select count(*)::integer from public.crm_contact_preferences where lead_id=current_setting('test.client')::uuid),0,
 'imported lead gets no campaign consent');
select extensions.ok((select b.metadata->>'providerPatientId'='101' and b.metadata->>'financialClientMarker'=b.client_id::text
 and b.provider_client_ref_hash=encode(extensions.digest('11144477735','sha256'),'hex') and b.status='ACTIVE'
 from public.eva_clinic_provider_bindings b where b.client_id=current_setting('test.client')::uuid),'binding carries the LSX patient id and CPF hash');
select extensions.ok((select private.eva_clinic_financial_binding_owned(b) from public.eva_clinic_provider_bindings b where b.client_id=current_setting('test.client')::uuid),
 'binding ownership accepts the import provenance');
select extensions.is((select count(*)::integer from public.eva_commands c join public.eva_event_ledger e on e.causation_id=c.id and e.payload=c.payload
 where c.command_type='clinic.lsx.patient.import' and c.payload->>'clientId'=current_setting('test.client')),1,'import is a governed command with an equal ledger event');
-- Metadata alone is not ownership.
savepoint forged;
update public.eva_clinic_provider_bindings set metadata=metadata||jsonb_build_object('importReceiptId',gen_random_uuid()::text)
 where client_id=current_setting('test.client')::uuid;
select extensions.ok(not (select private.eva_clinic_financial_binding_owned(b) from public.eva_clinic_provider_bindings b where b.client_id=current_setting('test.client')::uuid),
 'a forged importReceiptId is not ownership');
rollback to savepoint forged;

-- Re-run: unchanged, then LSX status change is recorded as an update.
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'APPLY',0)::text,true);
select extensions.is(pg_temp.page(current_setting('test.run')::jsonb,1,'[
 {"providerPatientId":"101","cpf":"11144477735","name":"Paciente Sintético","phone":"(41) 98888-7777","providerStatus":"ACTIVE","planId":"203","planExpiry":"2099-12-31"}]'::jsonb,null)#>>'{counters,UNCHANGED}',
 '1','same LSX data is unchanged');
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'APPLY',0)::text,true);
select extensions.is(pg_temp.page(current_setting('test.run')::jsonb,1,'[
 {"providerPatientId":"101","cpf":"11144477735","name":"Paciente Sintético","phone":"(41) 98888-7777","providerStatus":"INACTIVE","planId":"0"}]'::jsonb,null)#>>'{counters,UPDATED}',
 '1','an LSX status/plan change is an update');
select extensions.is((select provider_status from private.eva_clinic_lsx_import_patients where provider_patient_id='101'),'INACTIVE','receipt follows the LSX status');
select extensions.is((select count(*)::integer from public.crm_leads where empresa_id=current_setting('test.lsx_empresa')::uuid),1,'re-runs create no extra lead');

-- ── Courtesy queue: off since 20261026200100 (only the Diretoria grants) ─────────────────
select extensions.is(jsonb_array_length(public.eva_clinic_lsx_import_courtesy_claim(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,25)->'records'),
 0,'the import courtesy queue is always empty');
select extensions.throws_ok($q$select public.eva_clinic_lsx_import_courtesy_mark((select id from private.eva_clinic_lsx_import_patients where provider_patient_id='101'),true)$q$,
 '42501','lsx_import_courtesy_denied','an eligible patient is never marked granted by the import');

-- ── Portal claim: the verified phone decides ─────────────────────────────────────────────
insert into private.eva_patient_self_registration_challenges(
 id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,consent_version,status,route_empresa_id,route_agent_id,verified_at
) values('c7400000-0000-4000-8000-000000000002',repeat('1',64),'Synthetic LSX patient','5541991000002',repeat('2',64),repeat('3',64),repeat('4',64),
 'portal-patient-registration-v1','VERIFIED','c7100000-0000-4000-8000-000000000001','c7230000-0000-4000-8000-000000000001',now());
insert into private.eva_patient_self_registration_consents(challenge_id,consent_version,request_ip_hash)
 values('c7400000-0000-4000-8000-000000000002','portal-patient-registration-v1',repeat('4',64));
select extensions.is(public.eva_patient_self_registration_bind_account(
 'c7400000-0000-4000-8000-000000000002','c7000000-0000-4000-8000-000000000002','11144477735',repeat('2',64),repeat('3',64)
)->>'outcome','COMPLETED','patient registers on the portal with the imported CPF');
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values('c7000000-0000-4000-8000-000000000002','c7100000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,created_at,updated_at,not_after)
 values('c7500000-0000-4000-8000-000000000002','c7000000-0000-4000-8000-000000000002',now(),now(),now()+interval '1 day');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,pin_hash)
 values(repeat('5',64),'c7000000-0000-4000-8000-000000000002','c7500000-0000-4000-8000-000000000002',
  encode(extensions.digest(repeat('6',64),'sha256'),'hex'),repeat('7',64));
create function pg_temp.as_patient() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','c7000000-0000-4000-8000-000000000002',true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claims','{"sub":"c7000000-0000-4000-8000-000000000002","role":"authenticated","session_id":"c7500000-0000-4000-8000-000000000002"}',true);
 perform set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('6',64))::text,true);
end; $$;
select pg_temp.as_patient();

-- Case 1: LSX phone differs from the OTP-verified phone -> the imported client is not taken.
savepoint phone_mismatch;
select extensions.isnt(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId',current_setting('test.client'),
 'a CPF with another verified phone does not take over the imported client');
select extensions.is((select claimed_user_id from private.eva_clinic_lsx_import_patients where provider_patient_id='101'),null,'mismatch leaves the receipt unclaimed');
rollback to savepoint phone_mismatch;

-- Case 2: flag off -> no claim at all.
savepoint flag_off;
update private.eva_clinic_lsx_import_patients set phone_tail_sha256=null where provider_patient_id='101';
update private.eva_feature_flag_overrides set enabled=false where flag_key='eva.clinic_lsx_import';
select extensions.isnt(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId',current_setting('test.client'),'with the flag off the portal ignores imports');
rollback to savepoint flag_off;

-- Case 3: LSX had no phone -> the imported client is used.
savepoint no_phone;
update private.eva_clinic_lsx_import_patients set phone_tail_sha256=null where provider_patient_id='101';
select extensions.is(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId',current_setting('test.client'),'LSX without phone: the imported client is used');
rollback to savepoint no_phone;

-- Case 4: same phone -> the imported client is used and the receipt records the claim.
update private.eva_clinic_lsx_import_patients set phone_tail_sha256=private.eva_clinic_lsx_phone_tail_hash('41991000002') where provider_patient_id='101';
select extensions.is(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId',current_setting('test.client'),'matching verified phone: the imported client is used');
select extensions.is((select client_id from public.eva_client_auth_links where user_id=auth.uid() and status='ACTIVE'),current_setting('test.client')::uuid,
 'the account is linked to the imported client');
select extensions.is((select claimed_user_id from private.eva_clinic_lsx_import_patients where provider_patient_id='101'),auth.uid(),'receipt records who claimed it');
select extensions.is(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId',current_setting('test.client'),'the claim is idempotent');

-- ── Conflicts ────────────────────────────────────────────────────────────────────────────
select pg_temp.as_service();
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'APPLY',0)::text,true);
select set_config('test.result',pg_temp.page(current_setting('test.run')::jsonb,1,'[
 {"providerPatientId":"201","cpf":"11144477735","name":"Mesmo CPF outro id","providerStatus":"ACTIVE"},
 {"providerPatientId":"101","cpf":"11144477735","name":"Paciente Sintético","phone":"(41) 99100-0002","providerStatus":"ACTIVE"}]'::jsonb,null)::text,true);
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,conflictCodes,cpf_on_two_provider_patients}','2',
 'one CPF on two LSX patients is a conflict for both');
select extensions.ok(not (select private.eva_clinic_financial_binding_owned(b) from public.eva_clinic_provider_bindings b where b.client_id=current_setting('test.client')::uuid),
 'a conflicted receipt no longer proves the binding');
select extensions.is((select count(*)::integer from public.eva_clinic_provider_bindings where empresa_id=current_setting('test.lsx_empresa')::uuid),1,'a conflict creates no binding');
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'DRY_RUN',0)::text,true);
select extensions.is(public.eva_clinic_lsx_import_run_fail((current_setting('test.run')::jsonb->>'runId')::uuid,'provider_unavailable')->>'status',
 'FAILED','a provider failure closes the run with a code');
select extensions.throws_ok($q$select pg_temp.page(current_setting('test.run')::jsonb,1,'[]'::jsonb,null)$q$,'55000','lsx_import_run_closed',
 'a closed run accepts no page');

select * from extensions.finish();
rollback;
