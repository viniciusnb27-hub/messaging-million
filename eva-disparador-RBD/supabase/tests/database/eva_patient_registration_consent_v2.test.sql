-- Rollback-only: sign-up consent v2 (20261028340000) keeps v1 valid and adds v2
-- in the two consent_version checks and in the two functions that validate it.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select is((select count(*)::integer from pg_catalog.pg_constraint con
  where con.conrelid in ('private.eva_patient_self_registration_challenges'::regclass,'private.eva_patient_self_registration_consents'::regclass)
    and con.contype='c' and pg_catalog.pg_get_constraintdef(con.oid) like '%portal-patient-registration-v1%'
    and pg_catalog.pg_get_constraintdef(con.oid) like '%portal-patient-registration-v2%'),2,
  'both consent_version checks accept v1 and v2');
select is((select count(*)::integer from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace
  where n.nspname in ('public','private') and p.prosrc like '%portal-patient-registration-v1%portal-patient-registration-v2%'),2,
  'the request function and the native reserve function accept v2');
select is((select count(*)::integer from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace
  where n.nspname in ('public','private') and p.prosrc like '%is distinct from ''portal-patient-registration-v1''%'),0,
  'no function still accepts only v1');
select throws_ok($$insert into private.eva_patient_self_registration_consents(challenge_id,consent_version)
  values ('a0d00000-0000-4000-8000-000000000001','portal-patient-registration-v3')$$,null,null,'another consent version is refused');

select * from finish();
rollback;
