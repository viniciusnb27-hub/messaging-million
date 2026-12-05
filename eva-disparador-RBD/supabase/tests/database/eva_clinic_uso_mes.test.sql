-- Synthetic database contract only: no patient, provider, or production data.
-- Frente 45-2 (20261031190100): uso da clínica no mês, só contagens, só para Diretoria/admin.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select p.prosecdef and p.proconfig=array['search_path=""'] and p.provolatile='s'
  from pg_proc p where p.oid='public.eva_clinic_uso_mes(uuid,date)'::regprocedure),'definer, stable, empty search_path');
select ok(has_function_privilege('authenticated','public.eva_clinic_uso_mes(uuid,date)','execute')
  and not has_function_privilege('anon','public.eva_clinic_uso_mes(uuid,date)','execute')
  and not has_function_privilege('service_role','public.eva_clinic_uso_mes(uuid,date)','execute'),'only authenticated executes');

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('dd450000-0000-4000-8000-000000000001','authenticated','authenticated','owner.uso@example.invalid',now(),now()),
 ('dd450000-0000-4000-8000-000000000002','authenticated','authenticated','outsider.uso@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('dd450000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('dd450000-0000-4000-8000-000000000002','Synthetic outsider',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('dd450000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into public.crm_empresas(id,name,slug,active) values ('dd450000-0000-4000-8000-0000000000e1','Uso Test','uso-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
 values ('dd450000-0000-4000-8000-0000000000e1','dd450000-0000-4000-8000-000000000001','admin',true);

set local role authenticated;
select set_config('request.jwt.claim.sub','dd450000-0000-4000-8000-000000000002',true);
select throws_ok($$select public.eva_clinic_uso_mes('dd450000-0000-4000-8000-0000000000e1')$$,'42501',null,'outsider is denied');

select set_config('request.jwt.claim.sub','dd450000-0000-4000-8000-000000000001',true);
select is((public.eva_clinic_uso_mes('dd450000-0000-4000-8000-0000000000e1')->>'consultationsDone')::integer,0,'empty month has zero consultations');
select is((public.eva_clinic_uso_mes('dd450000-0000-4000-8000-0000000000e1')->'flags'->>'clinicTrialSignup')::boolean,false,'sales flag reported off');
select is(public.eva_clinic_uso_mes('dd450000-0000-4000-8000-0000000000e1')->>'externalEffects','false','no external effects');
select ok(not (public.eva_clinic_uso_mes('dd450000-0000-4000-8000-0000000000e1')::text ~* 'cpf|phone|client_id'),'no personal data keys');

select * from finish();
rollback;
