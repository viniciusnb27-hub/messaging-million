-- LSX -> EVA: dados completos do paciente importado (20261026510000). Telefone, e-mail,
-- documento e ficha vindos da LSX, sem sobrescrever o que a EVA já tem, com conflitos em
-- item de qualidade, reprocessamento idempotente por chave e sem portal/PIN/mensagem.
-- Fixture sintética; tudo é desfeito no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Estrutura e permissões ───────────────────────────────────────────────────────────────
select extensions.ok((select relrowsecurity from pg_class where oid='public.eva_customer_profiles'::regclass),'profile table has RLS on');
select extensions.ok(exists(select 1 from pg_policy where polname='eva_patient_auth_lock' and polrelid='public.eva_customer_profiles'::regclass and not polpermissive),'profile table has the restrictive patient lock policy');
select extensions.ok(not has_table_privilege('anon','public.eva_customer_profiles','SELECT')
 and has_table_privilege('authenticated','public.eva_customer_profiles','SELECT')
 and not has_table_privilege('authenticated','public.eva_customer_profiles','INSERT')
 and not has_table_privilege('authenticated','public.eva_customer_profiles','UPDATE'),'profile table is read-only for signed-in users');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid=f::regprocedure),format('%s is definer with empty search path',f))
 from unnest(array['public.eva_clinic_lsx_import_profile_apply_page(uuid,jsonb)',
  'public.eva_clinic_lsx_import_profile_backfill_start(uuid,uuid,text)',
  'private.eva_clinic_lsx_profile_import_one(private.eva_clinic_lsx_import_runs,jsonb)']) f;
select extensions.ok(has_function_privilege('service_role',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE')
 and not has_function_privilege('authenticated',f,'EXECUTE'),format('%s is executable by service_role only',f))
 from unnest(array['public.eva_clinic_lsx_import_profile_apply_page(uuid,jsonb)',
  'public.eva_clinic_lsx_import_profile_backfill_start(uuid,uuid,text)']) f;
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_lsx_profile_import_one(private.eva_clinic_lsx_import_runs,jsonb)','EXECUTE'),
 format('%s cannot execute the private profile function',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_lsx_profile_import'),false,'profile import flag defaults off');
select extensions.hasnt_column('private','eva_clinic_lsx_import_patients','email','receipts never store a raw e-mail');

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
insert into public.crm_empresas(id,name,slug,active) values
 ('c8100000-0000-4000-8000-000000000001','LSX profile fixture','lsx-profile-fixture',true);
insert into auth.users(id,email,aud,role,created_at,updated_at) values
 ('c8000000-0000-4000-8000-000000000001','lsx-profile-owner@example.invalid','authenticated','authenticated',now(),now());
insert into public.profiles(id,name,active) values('c8000000-0000-4000-8000-000000000001','Synthetic owner',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values('c8000000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'c8000000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000001','Synthetic LSX profile certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
 values('c8100000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000001','admin',true)
 on conflict(empresa_id,user_id) do update set active=true;
insert into public.eva_products(id,code,name,status)
 values('c8200000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.empresa','c8100000-0000-4000-8000-000000000001',true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('c8210000-0000-4000-8000-000000000001','LSX profile pipeline','c8000000-0000-4000-8000-000000000001','c8100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 values('c8220000-0000-4000-8000-000000000001','c8210000-0000-4000-8000-000000000001','Patients','c8100000-0000-4000-8000-000000000001');
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
 values('c8230000-0000-4000-8000-000000000001','c8000000-0000-4000-8000-000000000001','c8100000-0000-4000-8000-000000000001',
  'LSX profile agent','receptive','active',true,'c8210000-0000-4000-8000-000000000001','c8220000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('c8100000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL',true,'ACTIVE',
  'c8230000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.empresa')::uuid,'eva.clinic_lsx_import',true);

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.page(p_run jsonb,p_page integer,p_patients jsonb,p_next integer) returns jsonb language sql as $$
 select public.eva_clinic_lsx_import_apply_page((p_run->>'runId')::uuid,p_page,p_patients,p_next,jsonb_array_length(p_patients));
$$;
create function pg_temp.lead_of(p_pid text) returns uuid language sql as $$
 select client_id from private.eva_clinic_lsx_import_patients where provider_patient_id=p_pid;
$$;
select pg_temp.as_service();

-- Cinco pacientes importados como hoje: só nome e hashes.
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'APPLY',0)::text,true);
select set_config('test.patients','[
 {"providerPatientId":"301","cpf":"11144477735","name":"Paciente Um","phone":"(41) 98888-7777","providerStatus":"ACTIVE","planId":"203","planExpiry":"2026-12-31","isHolder":true},
 {"providerPatientId":"302","cpf":"52998224725","name":"Paciente Dois","phone":"41988887777","providerStatus":"ACTIVE","isHolder":true},
 {"providerPatientId":"303","cpf":"39053344705","name":"Paciente Tres","phone":"(11) 97777-6666","providerStatus":"ACTIVE","isHolder":true},
 {"providerPatientId":"304","cpf":"16899535009","name":"Paciente Quatro","phone":"(41) 3333-4444","providerStatus":"INACTIVE","isHolder":true}]',true);
select extensions.is(pg_temp.page(current_setting('test.run')::jsonb,1,current_setting('test.patients')::jsonb,2)#>>'{counters,NEW}','4','four patients imported');
select extensions.ok((select count(*)=4 and bool_and(contact_number is null and primary_email is null)
 from public.crm_leads where empresa_id=current_setting('test.empresa')::uuid),'imported leads start without phone or e-mail (the production problem)');
-- 303 já tem celular e e-mail na EVA (dado da EVA vale mais).
update public.crm_leads set contact_number='5511966665555',primary_email='eva.owner303@example.invalid' where id=pg_temp.lead_of('303');
delete from public.crm_contact_preferences where lead_id=pg_temp.lead_of('303');
-- 304 tem CPF diferente já gravado.
insert into private.eva_customer_documents(empresa_id,lead_id,kind,document,source)
 values(current_setting('test.empresa')::uuid,pg_temp.lead_of('304'),'cpf','52998224725','synthetic');

-- ── Flag desligada: não grava nada ───────────────────────────────────────────────────────
select set_config('test.profiles','[
 {"providerPatientId":"301","cpf":"11144477735","phone":"41988887777","providerStatus":"ACTIVE","planId":"203","planExpiry":"2026-12-31","isHolder":true,
  "profile":{"email":"um@example.com","birthDate":"1980-05-17","gender":"F","nationality":"Brasileira","address":{"street":"Rua A","number":"10","city":"Curitiba","state":"PR","zipCode":"80000000"}}},
 {"providerPatientId":"302","cpf":"52998224725","phone":"41988887777","providerStatus":"ACTIVE","isHolder":true,
  "profile":{"email":"dois@example.com","birthDate":"1991-01-02","gender":"M"}},
 {"providerPatientId":"303","cpf":"39053344705","phone":"11977776666","providerStatus":"ACTIVE","isHolder":true,
  "profile":{"email":"tres.lsx@example.com","birthDate":"1975-12-25"}},
 {"providerPatientId":"304","cpf":"16899535009","phone":"4133334444","providerStatus":"INACTIVE","isHolder":true,
  "profile":{"email":"nao-e-email","birthDate":"2999-01-01","gender":"O"}}]',true);
select extensions.is(public.eva_clinic_lsx_import_profile_apply_page((current_setting('test.run')::jsonb->>'runId')::uuid,current_setting('test.profiles')::jsonb)->>'skipped',
 'true','profile import is skipped while its flag is off');
select extensions.is((select count(*)::integer from public.eva_customer_profiles),0,'flag off writes no profile');
select extensions.is((select count(*)::integer from public.crm_leads where empresa_id=current_setting('test.empresa')::uuid and contact_number is not null),1,
 'flag off leaves the leads without phone (only the seeded EVA phone exists)');

-- ── Flag ligada: preenche o vazio, nunca sobrescreve ─────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.empresa')::uuid,'eva.clinic_lsx_profile_import',true);
select set_config('test.result',public.eva_clinic_lsx_import_profile_apply_page((current_setting('test.run')::jsonb->>'runId')::uuid,current_setting('test.profiles')::jsonb)::text,true);
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,APPLIED}','4','four patients got the profile pass');
select extensions.is((select contact_number from public.crm_leads where id=pg_temp.lead_of('301')),'5541988887777','phone is stored canonical (55 + DDD + 9 digits)');
select extensions.is((select primary_email from public.crm_leads where id=pg_temp.lead_of('301')),'um@example.com','e-mail is stored');
select extensions.ok((select count(*)=1 from public.crm_lead_identities where lead_id=pg_temp.lead_of('301') and kind='phone_br' and canonical_value='5541988887777'),
 'canonical phone identity exists (eva_phone_br_canonical)');
select extensions.ok((select count(*)=1 from public.crm_lead_identities where lead_id=pg_temp.lead_of('301') and kind='phone' and canonical_value='5541988887777'),
 'legacy phone identity exists (conversation matching)');
select extensions.ok((select count(*)=1 from public.crm_lead_identities where lead_id=pg_temp.lead_of('301') and kind='email' and canonical_value='um@example.com'),
 'e-mail identity exists');
select extensions.ok((select count(*)=1 from private.eva_customer_documents where lead_id=pg_temp.lead_of('301') and kind='cpf' and document='11144477735'),
 'CPF is attached as a private document');
select extensions.ok((select birth_date='1980-05-17' and gender='F' and nationality='Brasileira' and address->>'city'='Curitiba'
 and address->>'zipCode'='80000000' and provider_plan_id=203 and provider_status='ACTIVE' and is_holder
 from public.eva_customer_profiles where lead_id=pg_temp.lead_of('301')),'ficha carries birth date, sex, address, nationality and plan');
select extensions.is((select count(*)::integer from public.crm_contact_preferences where empresa_id=current_setting('test.empresa')::uuid),0,
 'importing data grants no campaign consent');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where empresa_id=current_setting('test.empresa')::uuid),0,'no portal account or link is created');
select extensions.is((select count(*)::integer from private.eva_clinic_courtesies),0,'no courtesy is granted');

-- 302: mesmo celular do 301 -> item de qualidade, telefone não gravado, e-mail sim.
select extensions.is((select contact_number from public.crm_leads where id=pg_temp.lead_of('302')),null,'a phone used by another client is not stored');
select extensions.is((select primary_email from public.crm_leads where id=pg_temp.lead_of('302')),'dois@example.com','the e-mail of the same patient is still stored');
select extensions.ok((select count(*)=1 from public.eva_data_quality_issues where entity_id=pg_temp.lead_of('302') and issue_code='lsx_phone_used_by_other_client'
 and status='OPEN' and evidence->>'otherLeadId'=pg_temp.lead_of('301')::text),'phone conflict becomes a quality item pointing to the other client');
select extensions.ok((select bool_and(position('@' in evidence::text)=0 and position('41988887777' in evidence::text)=0 and position('Paciente' in evidence::text)=0) from public.eva_data_quality_issues
 where empresa_id=current_setting('test.empresa')::uuid),'quality items carry no phone, e-mail or name');
-- 302: o CPF dele já está no cliente 304 (fixture) -> item, sem duplicar o documento.
select extensions.ok((select count(*)=1 from public.eva_data_quality_issues where entity_id=pg_temp.lead_of('302') and issue_code='lsx_cpf_used_by_other_client'),
 'a CPF already held by another client becomes a quality item');
-- 303: dado da EVA preservado.
select extensions.ok((select contact_number='5511966665555' and primary_email='eva.owner303@example.invalid' from public.crm_leads where id=pg_temp.lead_of('303')),
 'EVA phone and e-mail are never overwritten');
select extensions.is((select birth_date from public.eva_customer_profiles where lead_id=pg_temp.lead_of('303')),date '1975-12-25','empty profile fields are still filled');
-- 304: fixo, e-mail inválido, nascimento no futuro, CPF divergente.
select extensions.is((select contact_number from public.crm_leads where id=pg_temp.lead_of('304')),null,'a landline is not stored as the WhatsApp number');
select extensions.ok((select count(*)=1 from public.eva_data_quality_issues where entity_id=pg_temp.lead_of('304') and issue_code='lsx_phone_not_mobile'),'landline becomes a quality item');
select extensions.ok((select count(*)=1 from public.eva_data_quality_issues where entity_id=pg_temp.lead_of('304') and issue_code='lsx_email_invalid'),'invalid e-mail becomes a quality item');
select extensions.ok((select count(*)=1 from public.eva_data_quality_issues where entity_id=pg_temp.lead_of('304') and issue_code='lsx_cpf_divergent'),'divergent CPF becomes a quality item');
select extensions.is((select birth_date from public.eva_customer_profiles where lead_id=pg_temp.lead_of('304')),null,'an impossible birth date is dropped');
select extensions.is((select count(*)::integer from private.eva_customer_documents where lead_id=pg_temp.lead_of('304') and document='16899535009'),0,'a divergent CPF is not attached');

-- ── Idempotência ─────────────────────────────────────────────────────────────────────────
select extensions.is(public.eva_clinic_lsx_import_profile_apply_page((current_setting('test.run')::jsonb->>'runId')::uuid,current_setting('test.profiles')::jsonb)#>>'{counters,UNCHANGED}',
 '4','the same LSX data is unchanged on a second pass');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues where empresa_id=current_setting('test.empresa')::uuid),5,'quality items are not duplicated');
-- Fecha a rodada atual.
select extensions.is(pg_temp.page(current_setting('test.run')::jsonb,2,'[]'::jsonb,null)->>'status','COMPLETED','run completes');

-- ── Reprocessamento por chave ────────────────────────────────────────────────────────────
update private.eva_clinic_lsx_import_patients set profile_sha256=null,profile_applied_at=null where provider_patient_id='301';
select extensions.throws_ok($q$select public.eva_clinic_lsx_import_profile_backfill_start(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'Bad Key')$q$,
 '22023','lsx_import_scope_invalid','a malformed key is refused');
select set_config('test.bf',public.eva_clinic_lsx_import_profile_backfill_start(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'perfil-v1')::text,true);
select extensions.is(current_setting('test.bf')::jsonb->>'nextPage','1','backfill opens a run at page 1');
select extensions.is((select profile_backfill_key from private.eva_clinic_lsx_import_runs where id=(current_setting('test.bf')::jsonb->>'runId')::uuid),'perfil-v1','the run carries the key');
select extensions.is(public.eva_clinic_lsx_import_profile_backfill_start(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'perfil-v1')->>'resumed',
 'true','the same key resumes the open run');
select set_config('test.res',public.eva_clinic_lsx_import_profile_apply_page((current_setting('test.bf')::jsonb->>'runId')::uuid,current_setting('test.profiles')::jsonb)::text,true);
select extensions.is(current_setting('test.res')::jsonb#>>'{counters,APPLIED}','4','a keyed run reprocesses even unchanged patients');
select extensions.ok((select contact_number='5541988887777' and primary_email='um@example.com' from public.crm_leads where id=pg_temp.lead_of('301')),'reprocessing leaves the stored data as it was');
select extensions.is((select count(*)::integer from public.crm_lead_identities where lead_id=pg_temp.lead_of('301') and kind in ('phone','phone_br','email')),3,'reprocessing duplicates no identity');
select extensions.is(pg_temp.page(current_setting('test.bf')::jsonb,1,current_setting('test.patients')::jsonb,null)->>'status','COMPLETED','the keyed run completes');
select extensions.is(public.eva_clinic_lsx_import_profile_backfill_start(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'perfil-v1')->>'code',
 'lsx_profile_backfill_done','a finished key never runs twice');
select extensions.is(public.eva_clinic_lsx_import_profile_backfill_start(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'perfil-v2')->>'nextPage',
 '1','a new key reprocesses again');
select extensions.is(pg_temp.page(public.eva_clinic_lsx_import_profile_backfill_start(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'perfil-v2'),1,'[]'::jsonb,null)->>'status','COMPLETED','the second key run also completes');

-- ── Ficha 360 mostra os dados ────────────────────────────────────────────────────────────
select set_config('test.lead301',pg_temp.lead_of('301')::text,true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"c8000000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
create temp table lsx_f360 on commit drop as
 select public.eva_customer_ficha360(current_setting('test.empresa')::uuid,current_setting('test.lead301')::uuid) as j;
grant select on lsx_f360 to authenticated;
select extensions.is((select j#>>'{profile,birthDate}' from lsx_f360),'1980-05-17','ficha 360 returns the birth date');
select extensions.is((select j#>>'{profile,address,city}' from lsx_f360),'Curitiba','ficha 360 returns the address');
select extensions.ok((select exists(select 1 from jsonb_array_elements(j->'identities') i where i->>'kind'='email' and i->>'value'='um@example.com') from lsx_f360),
 'ficha 360 lists the imported e-mail');
reset role;

select * from extensions.finish();
rollback;
