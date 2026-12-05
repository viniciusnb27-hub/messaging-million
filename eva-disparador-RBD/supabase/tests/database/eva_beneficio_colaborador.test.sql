-- Synthetic database contract only: no patient, provider, or production data.
-- Benefício colaborador (20261027210000): tabela privada, RPCs com permissões certas, flag desligada.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""'])
  from pg_proc p where p.oid in ('public.eva_collaborator_benefit_set(uuid,text,text,boolean)'::regprocedure,
    'public.eva_collaborator_benefit_list(uuid)'::regprocedure,
    'public.eva_collaborator_benefit_claim(uuid,text,uuid)'::regprocedure)),'RPCs are definers with an empty search_path');
select ok(has_function_privilege('authenticated','public.eva_collaborator_benefit_set(uuid,text,text,boolean)','execute')
  and has_function_privilege('authenticated','public.eva_collaborator_benefit_list(uuid)','execute')
  and not has_function_privilege('anon','public.eva_collaborator_benefit_set(uuid,text,text,boolean)','execute')
  and not has_function_privilege('anon','public.eva_collaborator_benefit_list(uuid)','execute'),'only signed-in users reach the Diretoria RPCs');
select ok(has_function_privilege('service_role','public.eva_collaborator_benefit_claim(uuid,text,uuid)','execute')
  and not has_function_privilege('authenticated','public.eva_collaborator_benefit_claim(uuid,text,uuid)','execute'),'only the service claims');
select ok((select relrowsecurity from pg_class where oid='private.eva_collaborator_benefit_grants'::regclass)
  and not has_table_privilege('authenticated','private.eva_collaborator_benefit_grants','select')
  and not has_table_privilege('service_role','private.eva_collaborator_benefit_grants','select'),'the grants table is private');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.collaborator_benefit'),false,'flag ships OFF');
select * from finish();
rollback;
