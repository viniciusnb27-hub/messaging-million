-- EVA -> LSX patient profile mirror (20261025200000): structure, grants and flag off; the
-- profile triggers queue one idempotent job; the claim sends only confirmed data and refuses a
-- CPF of another EVA client; retry with backoff; the C-Level request releases the UNKNOWN sync
-- with an audited reset; the batch reads the LSX import receipts. Synthetic, rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Structure, RLS and grants ────────────────────────────────────────────────────────────
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_clinic_lsx_profile_mirror_jobs'::regclass),'jobs table has RLS on');
select extensions.ok((select count(*)>0 from pg_policies where schemaname='private' and tablename='eva_clinic_lsx_profile_mirror_jobs'),'jobs table has a policy');
select extensions.ok(not has_table_privilege(r,'private.eva_clinic_lsx_profile_mirror_jobs',p),format('%s has no %s on the jobs',r,p))
 from unnest(array['anon','authenticated','service_role']) r,unnest(array['SELECT','INSERT','UPDATE','DELETE']) p;
select extensions.hasnt_column('private','eva_clinic_lsx_profile_mirror_jobs',c,format('jobs never store %s',c))
 from unnest(array['cpf','cpf_digits','phone','email','name']) c;
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid=f::regprocedure),format('%s is definer with empty search path',f))
 from unnest(array['public.eva_clinic_lsx_profile_mirror_claim(uuid,uuid,integer)',
  'public.eva_clinic_lsx_profile_mirror_finish(uuid,uuid,text,text,text,text[])',
  'public.eva_clinic_lsx_profile_mirror_request(uuid,uuid)',
  'public.eva_clinic_lsx_profile_mirror_status(uuid,uuid)',
  'public.eva_clinic_lsx_profile_mirror_batch(uuid,uuid,text,text,integer)',
  'public.eva_clinic_lsx_profile_mirror_batch_report(uuid)']) f;
select extensions.ok(has_function_privilege('service_role',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE')
 and not has_function_privilege('authenticated',f,'EXECUTE'),format('%s is executable by service_role only',f))
 from unnest(array['public.eva_clinic_lsx_profile_mirror_claim(uuid,uuid,integer)',
  'public.eva_clinic_lsx_profile_mirror_finish(uuid,uuid,text,text,text,text[])']) f;
select extensions.ok(has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE')
 and not has_function_privilege('service_role',f,'EXECUTE'),format('%s is for signed-in users only',f))
 from unnest(array['public.eva_clinic_lsx_profile_mirror_request(uuid,uuid)','public.eva_clinic_lsx_profile_mirror_status(uuid,uuid)']) f;
select extensions.ok(not has_function_privilege('anon',f,'EXECUTE'),format('anon cannot execute %s',f))
 from unnest(array['public.eva_clinic_lsx_profile_mirror_batch(uuid,uuid,text,text,integer)','public.eva_clinic_lsx_profile_mirror_batch_report(uuid)']) f;
select extensions.ok(not has_function_privilege(r,f,'EXECUTE'),format('%s cannot execute %s',r,f))
 from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_clinic_lsx_profile_mirror_source(uuid)',
   'private.eva_clinic_lsx_profile_mirror_target(uuid,uuid,uuid,text)',
   'private.eva_clinic_lsx_profile_mirror_enqueue(uuid,uuid,uuid,uuid,text,uuid,boolean,uuid)',
   'private.eva_clinic_lsx_profile_mirror_on_change()']) f;
select extensions.ok(not (select prosecdef from pg_proc where oid=f::regprocedure),format('%s is security invoker',f))
 from unnest(array['private.eva_clinic_lsx_profile_mirror_source(uuid)','private.eva_clinic_lsx_profile_mirror_target(uuid,uuid,uuid,text)']) f;
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_lsx_phone_mirror'),false,'mirror flag defaults off');
select extensions.has_trigger('public','eva_identity_profiles','eva_clinic_lsx_profile_mirror_identity','identity profile changes queue the mirror');
select extensions.has_trigger('auth','users','eva_clinic_lsx_profile_mirror_auth','OTP/e-mail confirmation and account edits queue the mirror');

-- ── Fixture: C-Level owner, a seller, two patients ───────────────────────────────────────
insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,email_confirmed_at,raw_user_meta_data,created_at,updated_at) values
 ('c8000000-0000-4000-8000-000000000001','authenticated','authenticated','owner.mirror@example.invalid',null,null,now(),'{}',now(),now()),
 ('c8000000-0000-4000-8000-000000000002','authenticated','authenticated','seller.mirror@example.invalid',null,null,now(),'{}',now(),now()),
 ('c8000000-0000-4000-8000-000000000003','authenticated','authenticated','paciente.um@mirror.com.br','5541992345678',now(),now(),
  '{"full_name":"Paciente Um"}',now(),now()),
 ('c8000000-0000-4000-8000-000000000004','authenticated','authenticated','paciente.dois@mirror.com.br','5541991110000',null,null,'{}',now(),now());
insert into public.profiles(id,name,active) values
 ('c8000000-0000-4000-8000-000000000001','Synthetic owner',true),('c8000000-0000-4000-8000-000000000002','Synthetic seller',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('c8000000-0000-4000-8000-000000000001','c_level'),('c8000000-0000-4000-8000-000000000002','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'c8000000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000001','Synthetic mirror certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('c8000000-0000-4000-8000-000000000001','Synthetic owner','owner.mirror@example.invalid',null,null,'c_level','active','supabase'),
 ('c8000000-0000-4000-8000-000000000002','Synthetic seller','seller.mirror@example.invalid',null,null,'seller','active','supabase'),
 ('c8000000-0000-4000-8000-000000000003','Paciente Um Perfil','paciente.um@mirror.com.br','5541992345678','11144477735','client','active','portal_self_registration'),
 ('c8000000-0000-4000-8000-000000000004','Paciente Dois','paciente.dois@mirror.com.br','5541991110000','52998224725','client','active','portal_self_registration');
insert into public.crm_empresas(id,name,slug,active) values ('c8100000-0000-4000-8000-000000000001','Mirror Test','mirror-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('c8100000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000001','admin',true),
 ('c8100000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000002','admin',true);
insert into public.eva_products(code,name,status) values('MOBIMEDICAL','MobiMedical','active') on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.empresa','c8100000-0000-4000-8000-000000000001',true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('c8300000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000001','c8100000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('c8100000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','c8300000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('c8400000-0000-4000-8000-000000000001','Synthetic Mirror','c8000000-0000-4000-8000-000000000001','c8100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('c8500000-0000-4000-8000-000000000001','c8400000-0000-4000-8000-000000000001','Synthetic','c8100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('c8600000-0000-4000-8000-000000000001','c8100000-0000-4000-8000-000000000001','c8400000-0000-4000-8000-000000000001','c8500000-0000-4000-8000-000000000001','Paciente Um'),
 ('c8600000-0000-4000-8000-000000000002','c8100000-0000-4000-8000-000000000001','c8400000-0000-4000-8000-000000000001','c8500000-0000-4000-8000-000000000001','Paciente Dois'),
 ('c8600000-0000-4000-8000-000000000003','c8100000-0000-4000-8000-000000000001','c8400000-0000-4000-8000-000000000001','c8500000-0000-4000-8000-000000000001','Outro cliente');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('c8100000-0000-4000-8000-000000000001','c8600000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000003','ACTIVE'),
 ('c8100000-0000-4000-8000-000000000001','c8600000-0000-4000-8000-000000000002','c8000000-0000-4000-8000-000000000004','ACTIVE');

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_user(p uuid) returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims',json_build_object('role','authenticated','sub',p)::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claim.sub',p::text,true);
end; $$;
create function pg_temp.jobs(p_client uuid) returns integer language sql as $$
 select count(*)::integer from private.eva_clinic_lsx_profile_mirror_jobs where client_id=p_client;
$$;
create function pg_temp.claim() returns jsonb language sql as $$
 select public.eva_clinic_lsx_profile_mirror_claim(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,10);
$$;

-- ── Flag off: nothing is queued, the claim is a no-op, the request is refused ─────────────
update public.eva_identity_profiles set phone='5541992345679' where user_id='c8000000-0000-4000-8000-000000000003';
select extensions.is(pg_temp.jobs('c8600000-0000-4000-8000-000000000001'),0,'flag off: a phone change queues nothing');
select pg_temp.as_service();
select extensions.is(pg_temp.claim()->>'enabled','false','flag off: the worker claims nothing');
select pg_temp.as_user('c8000000-0000-4000-8000-000000000001');
select extensions.throws_ok($q$select public.eva_clinic_lsx_profile_mirror_request(current_setting('test.empresa')::uuid,'c8600000-0000-4000-8000-000000000001')$q$,
 '42501','lsx_profile_mirror_disabled','flag off: the C-Level request is refused');
reset role;
select set_config('request.jwt.claims','',true);
update public.eva_identity_profiles set phone='5541992345678' where user_id='c8000000-0000-4000-8000-000000000003';

-- ── Flag on: the profile trigger queues one job per client, idempotently ──────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.empresa')::uuid,'eva.clinic_lsx_phone_mirror',true);
update public.eva_identity_profiles set display_name='Paciente Um Novo' where user_id='c8000000-0000-4000-8000-000000000003';
update auth.users set raw_user_meta_data='{"full_name":"Paciente Um Editado"}' where id='c8000000-0000-4000-8000-000000000003';
select extensions.is(pg_temp.jobs('c8600000-0000-4000-8000-000000000001'),1,'two changes in a row keep one open job');
update auth.users set last_sign_in_at=now() where id='c8000000-0000-4000-8000-000000000003';
select extensions.is(pg_temp.jobs('c8600000-0000-4000-8000-000000000001'),1,'an unrelated auth update queues nothing');
-- Patient 2 changes the phone but never confirmed it by OTP.
update public.eva_identity_profiles set phone='5541991110001' where user_id='c8000000-0000-4000-8000-000000000004';

-- ── Claim: only confirmed fields; unconfirmed phone stays out ─────────────────────────────
select pg_temp.as_service();
select set_config('test.claim',pg_temp.claim()::text,true);
select set_config('test.rec',(select r::text from jsonb_array_elements(current_setting('test.claim')::jsonb->'records') r
 where r->>'clientId'='c8600000-0000-4000-8000-000000000001'),true);
select extensions.is(current_setting('test.rec')::jsonb->>'cpf','11144477735','the claim hands the CPF key to the worker');
select extensions.is(current_setting('test.rec')::jsonb#>>'{profile,phone}','5541992345678','an OTP-confirmed phone is sent');
select extensions.is(current_setting('test.rec')::jsonb#>>'{profile,name}','Paciente Um Editado','the name the patient set in the account wins');
select extensions.is(current_setting('test.rec')::jsonb#>>'{profile,email}','paciente.um@mirror.com.br','a confirmed e-mail is sent');
select extensions.is(current_setting('test.rec')::jsonb->>'providerPatientId',null,'no binding: the worker matches the single LSX patient by CPF');
select extensions.is((select r#>>'{profile,phone}' from jsonb_array_elements(current_setting('test.claim')::jsonb->'records') r
 where r->>'clientId'='c8600000-0000-4000-8000-000000000002'),null,'a phone without OTP is never sent');
select extensions.is((select status from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c8600000-0000-4000-8000-000000000001'),'RUNNING',
 'the claimed job is leased');


-- ── Finish: lease, retry with backoff, then success opens the rerun ──────────────────────
select extensions.throws_ok(format($q$select public.eva_clinic_lsx_profile_mirror_finish(%L,gen_random_uuid(),'SUCCEEDED','updated')$q$,
 current_setting('test.rec')::jsonb->>'jobId'),'55000','lsx_profile_mirror_lease_lost','a wrong lease cannot finish the job');
select set_config('test.fin',public.eva_clinic_lsx_profile_mirror_finish((current_setting('test.rec')::jsonb->>'jobId')::uuid,
 (current_setting('test.rec')::jsonb->>'leaseId')::uuid,'RETRY','lsx_unavailable')::text,true);
select extensions.is(current_setting('test.fin')::jsonb->>'status','PENDING','a retry goes back to the queue');
select extensions.ok((select next_attempt_at>now()+interval '50 seconds' from private.eva_clinic_lsx_profile_mirror_jobs
 where id=(current_setting('test.rec')::jsonb->>'jobId')::uuid),'the retry waits (backoff)');
select extensions.is((select count(*)::integer from public.eva_event_ledger where aggregate_id=(current_setting('test.rec')::jsonb->>'jobId')::uuid
 and event_type='clinic.lsx.patient.profile_mirror.retry'),1,'the retry is in the ledger');
select extensions.ok((select not (payload::text ~ '11144477735|5541992345678|mirror\.com\.br|Paciente') from public.eva_event_ledger
 where aggregate_id=(current_setting('test.rec')::jsonb->>'jobId')::uuid and event_type='clinic.lsx.patient.profile_mirror.retry'),
 'the ledger keeps no CPF, phone, e-mail or name');
update private.eva_clinic_lsx_profile_mirror_jobs set next_attempt_at=now() where client_id='c8600000-0000-4000-8000-000000000001';
select set_config('test.rec',(select r::text from jsonb_array_elements(pg_temp.claim()->'records') r
 where r->>'clientId'='c8600000-0000-4000-8000-000000000001'),true);
-- A change during the run is kept for a second pass (a retry already rereads the data).
reset role; select set_config('request.jwt.claims','',true);
update public.eva_identity_profiles set email='paciente.um@mirror.com.br ' where user_id='c8000000-0000-4000-8000-000000000003';
select pg_temp.as_service();
select extensions.ok((select rerun from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c8600000-0000-4000-8000-000000000001' and status='RUNNING'),
 'a change while running marks the job for a rerun');
select set_config('test.fin',public.eva_clinic_lsx_profile_mirror_finish((current_setting('test.rec')::jsonb->>'jobId')::uuid,
 (current_setting('test.rec')::jsonb->>'leaseId')::uuid,'SUCCEEDED','updated','101',array['phone','name'])::text,true);
select extensions.is(current_setting('test.fin')::jsonb->>'status','SUCCEEDED','a verified update closes the job');
select extensions.is((select fields from private.eva_clinic_lsx_profile_mirror_jobs where id=(current_setting('test.rec')::jsonb->>'jobId')::uuid),
 array['phone','name'],'the job keeps only which fields changed');
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c8600000-0000-4000-8000-000000000001'
 and status='PENDING'),1,'the rerun opens a new job with the latest data');

-- ── Another EVA client owns the CPF: skipped before any LSX call ─────────────────────────
reset role; select set_config('request.jwt.claims','',true);
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
 values(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'c8600000-0000-4000-8000-000000000003','MOBIMEDICAL',
  encode(extensions.digest('11144477735','sha256'),'hex'),'ACTIVE',now(),'{"providerPatientId":"101"}');
select pg_temp.as_service();
select extensions.ok(not exists(select 1 from jsonb_array_elements(pg_temp.claim()->'records') r where r->>'clientId'='c8600000-0000-4000-8000-000000000001'),
 'a CPF bound to another client is never handed to the worker');
select extensions.is((select last_code from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c8600000-0000-4000-8000-000000000001'
 and status='SKIPPED'),'lsx_patient_bound_other_client','the skip says why');
reset role; select set_config('request.jwt.claims','',true);
delete from public.eva_clinic_provider_bindings where client_id='c8600000-0000-4000-8000-000000000003';

-- ── C-Level request: only the C-Level; success releases the UNKNOWN sync, audited ────────
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code)
 values('c8700000-0000-4000-8000-000000000001',current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'patient.clinic.financial.consent',
  'patient.clinic.financial','c8600000-0000-4000-8000-000000000001','mirror-consent-1','{}','EXECUTED','patient.plan.self','HIGH',false,'CLINIC_LSX_PROFILE_MIRROR'),
 ('c8700000-0000-4000-8000-000000000002',current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'patient.clinic.financial.provision',
  'patient.clinic.financial','c8600000-0000-4000-8000-000000000001','mirror-dispatch-1','{}','EXECUTED','patient.plan.self','HIGH',true,'CLINIC_LSX_PROFILE_MIRROR');
insert into private.eva_clinic_financial_syncs(id,empresa_id,product_id,client_id,actor_user_id,native_session_id,proof_hash,cpf_sha256,config_sha256,
  financial_version,financial_state,status,consent_command_id,dispatch_command_id)
 values('c8800000-0000-4000-8000-000000000001',current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'c8600000-0000-4000-8000-000000000001',
  'c8000000-0000-4000-8000-000000000003',gen_random_uuid(),repeat('a',64),repeat('b',64),repeat('c',64),repeat('d',64),'{}','UNKNOWN',
  'c8700000-0000-4000-8000-000000000001','c8700000-0000-4000-8000-000000000002');
select pg_temp.as_user('c8000000-0000-4000-8000-000000000002');
select extensions.throws_ok($q$select public.eva_clinic_lsx_profile_mirror_request(current_setting('test.empresa')::uuid,'c8600000-0000-4000-8000-000000000001')$q$,
 '42501',null,'a seller cannot ask for the resend');
select extensions.is(public.eva_clinic_lsx_profile_mirror_status(current_setting('test.empresa')::uuid,'c8600000-0000-4000-8000-000000000001')->>'allowed',
 'false','a seller sees no mirror card');
select pg_temp.as_user('c8000000-0000-4000-8000-000000000001');
select set_config('test.req',public.eva_clinic_lsx_profile_mirror_request(current_setting('test.empresa')::uuid,'c8600000-0000-4000-8000-000000000001')::text,true);
select extensions.is(public.eva_clinic_lsx_profile_mirror_status(current_setting('test.empresa')::uuid,'c8600000-0000-4000-8000-000000000001')#>>'{job,source}',
 'MANUAL','the C-Level request turns the open job into a manual one');
select extensions.throws_ok($q$select public.eva_clinic_lsx_profile_mirror_request(current_setting('test.empresa')::uuid,'c8600000-0000-4000-8000-000000000003')$q$,
 '22023','lsx_profile_mirror_client_unlinked','a client without an account cannot be mirrored');
select pg_temp.as_service();
select set_config('test.rec',(select r::text from jsonb_array_elements(pg_temp.claim()->'records') r
 where r->>'clientId'='c8600000-0000-4000-8000-000000000001'),true);
select extensions.is(current_setting('test.rec')::jsonb->>'jobId',current_setting('test.req')::jsonb->>'jobId','the manual job is claimed first');
select set_config('test.fin',public.eva_clinic_lsx_profile_mirror_finish((current_setting('test.rec')::jsonb->>'jobId')::uuid,
 (current_setting('test.rec')::jsonb->>'leaseId')::uuid,'SUCCEEDED','already_in_sync','101','{}')::text,true);
select extensions.is(current_setting('test.fin')::jsonb->>'releasedSyncs','1','the manual success releases the UNKNOWN sync');
select extensions.is((select count(*)::integer from private.eva_clinic_financial_syncs where id='c8800000-0000-4000-8000-000000000001'),0,'the UNKNOWN sync is gone');
select extensions.ok((select idempotency_key like 'mirror-consent-1:reset-%' from public.eva_commands where id='c8700000-0000-4000-8000-000000000001'),
 'the consent command key is freed for a new attempt');
select extensions.ok(exists(select 1 from public.eva_event_ledger where event_type='patient.clinic.financial.manual-reset'
 and aggregate_id='c8800000-0000-4000-8000-000000000001' and actor_user_id='c8000000-0000-4000-8000-000000000001'),
 'the reset is in the ledger with the C-Level as actor');

-- ── Batch from the LSX import receipts ───────────────────────────────────────────────────
reset role; select set_config('request.jwt.claims','',true);
insert into private.eva_clinic_lsx_import_runs(id,empresa_id,product_id,mode,status,next_page,finished_at)
 values('c8900000-0000-4000-8000-000000000001',current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'APPLY','COMPLETED',null,now());
insert into private.eva_clinic_lsx_import_patients(empresa_id,product_id,provider_patient_id,cpf_sha256,phone_tail_sha256,status,conflict_code,
  snapshot_sha256,first_run_id,last_run_id) values
 (current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'101',encode(extensions.digest('11144477735','sha256'),'hex'),
  private.eva_clinic_lsx_phone_tail_hash('(41) 98888-7777'),'CONFLICT','phone_mismatch',repeat('e',64),
  'c8900000-0000-4000-8000-000000000001','c8900000-0000-4000-8000-000000000001'),
 (current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'102',encode(extensions.digest('52998224725','sha256'),'hex'),
  null,'CONFLICT','phone_mismatch',repeat('f',64),'c8900000-0000-4000-8000-000000000001','c8900000-0000-4000-8000-000000000001');
update private.eva_clinic_lsx_profile_mirror_jobs set status='SKIPPED',finished_at=now(),lease_id=null,lease_until=null where status in ('PENDING','RUNNING');
select pg_temp.as_service();
select set_config('test.batch',public.eva_clinic_lsx_profile_mirror_batch(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'DRY_RUN')::text,true);
select extensions.is(current_setting('test.batch')::jsonb#>>'{counters,candidates}','2','the batch reads the import receipts');
select extensions.is(current_setting('test.batch')::jsonb#>>'{counters,phoneDivergent}','1','the dry run finds the divergent verified phone');
select extensions.is(current_setting('test.batch')::jsonb#>>'{counters,eligible}','1','only the verified divergent phone is eligible');
select extensions.is(current_setting('test.batch')::jsonb#>>'{counters,skipCodes,no_confirmed_fields}',null,
 'patient 2 is skipped for its unconfirmed phone, not for lack of fields');
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_profile_mirror_jobs where status='PENDING'),0,'the dry run queues nothing');
select set_config('test.batch',public.eva_clinic_lsx_profile_mirror_batch(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'APPLY')::text,true);
select extensions.is(current_setting('test.batch')::jsonb#>>'{counters,queued}','1','apply queues the eligible patient');
select extensions.is((select source from private.eva_clinic_lsx_profile_mirror_jobs where status='PENDING'),'BATCH','the batch job is tagged');
select extensions.is(public.eva_clinic_lsx_profile_mirror_batch_report((current_setting('test.batch')::jsonb->>'batchId')::uuid)#>>'{status,PENDING}','1',
 'the batch report counts its jobs');
select pg_temp.as_user('c8000000-0000-4000-8000-000000000002');
select extensions.throws_ok($q$select public.eva_clinic_lsx_profile_mirror_batch(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'DRY_RUN')$q$,
 '42501',null,'a seller cannot run the batch');

select * from extensions.finish();
rollback;
