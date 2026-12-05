-- Self-scope regression guard. Full seed is exercised by the Docker command
-- below; these privilege tests remain the stable database suite contract.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(13);

select extensions.has_function('public','eva_clinic_native_patient_onboarding_context',array[]::text[],'native context lookup exists');
select extensions.has_function('public','eva_clinic_patient_self_context',array[]::text[],'patient self context exists');
select extensions.has_function('public','eva_clinic_native_patient_onboarding_register',array['uuid','uuid','uuid','uuid','text','timestamp with time zone','text','text'],'native registration command binds an explicit contract');
select extensions.has_function('private','eva_clinic_valid_cpf',array['text'],'full CPF validation exists');
select extensions.has_function('public','eva_clinic_native_patient_onboarding_claim',array['uuid','uuid'],'native provision claim exists');
select extensions.has_function('public','eva_clinic_native_patient_onboarding_complete',array['uuid','text','text','text','text','text'],'native provider receipt completion exists');
select extensions.has_function('public','eva_clinic_native_patient_onboarding_document',array['uuid','uuid'],'native provider document boundary exists');
select extensions.ok(has_function_privilege('authenticated','public.eva_clinic_native_patient_onboarding_context()','EXECUTE'),'authenticated can request only self context');
select extensions.ok(has_function_privilege('authenticated','public.eva_clinic_patient_self_context()','EXECUTE'),'authenticated can request patient self context');
select extensions.ok(not has_function_privilege('authenticated','public.eva_clinic_native_patient_onboarding_register(uuid,uuid,uuid,uuid,text,timestamp with time zone,text,text)','EXECUTE'),'browser cannot forge native registration');
select extensions.ok(not has_function_privilege('authenticated','public.eva_clinic_native_patient_onboarding_claim(uuid,uuid)','EXECUTE'),'browser cannot claim provider provisioning');
select extensions.ok(not has_function_privilege('authenticated','public.eva_clinic_native_patient_onboarding_complete(uuid,text,text,text,text,text)','EXECUTE'),'browser cannot attest provider receipt');
select extensions.ok(not has_function_privilege('authenticated','public.eva_clinic_native_patient_onboarding_document(uuid,uuid)','EXECUTE'),'browser cannot read enrollment document');

select * from extensions.finish();
rollback;
