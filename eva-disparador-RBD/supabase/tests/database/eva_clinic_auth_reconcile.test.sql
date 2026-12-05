-- Database contract for the C-Level clinic identity reconciliation boundary.
-- This suite deliberately exercises the catalog and privilege gates without
-- manufacturing a production actor or mutating a real clinic relationship.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(33);
set local request.jwt.claim.sub = '';
set local request.jwt.claims = '{}';

select extensions.has_function('private','eva_clinic_auth_reconcile_assert',array['uuid'],'assert gate exists');
select extensions.has_function('private','eva_clinic_auth_reconcile_snapshot',array['uuid','text'],'snapshot gate exists');
select extensions.has_function('public','eva_clinic_auth_reconcile_preview',array['uuid','text'],'preview wrapper exists');
select extensions.has_function('private','eva_clinic_auth_reconcile_confirm',array['uuid','uuid','uuid','text','text','uuid'],'confirm implementation exists');
select extensions.has_function('public','eva_clinic_auth_reconcile_confirm',array['uuid','uuid','uuid','text','text','uuid'],'confirm wrapper exists');

select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid='private.eva_clinic_auth_reconcile_assert(uuid)'::regprocedure),
  'assert is definer with an empty search path'
);
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid='private.eva_clinic_auth_reconcile_snapshot(uuid,text)'::regprocedure),
  'snapshot is definer with an empty search path'
);
select extensions.ok(
  (select prosecdef from pg_proc where oid='public.eva_clinic_auth_reconcile_preview(uuid,text)'::regprocedure)
  and (select proconfig @> array['search_path=""'] from pg_proc where oid='public.eva_clinic_auth_reconcile_preview(uuid,text)'::regprocedure),
  'preview is a definer wrapper with an empty search path'
);
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid='private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)'::regprocedure),
  'confirm implementation is definer with an empty search path'
);
select extensions.ok(
  (select prosecdef from pg_proc where oid='public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)'::regprocedure)
  and (select proconfig @> array['search_path=""'] from pg_proc where oid='public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)'::regprocedure),
  'confirm is a definer wrapper with an empty search path'
);
select extensions.ok(
  (select wrapper.proowner=implementation.proowner
   from pg_proc wrapper, pg_proc implementation
   where wrapper.oid='public.eva_clinic_auth_reconcile_preview(uuid,text)'::regprocedure
   and implementation.oid='private.eva_clinic_auth_reconcile_snapshot(uuid,text)'::regprocedure)
  and (select wrapper.proowner=implementation.proowner
   from pg_proc wrapper, pg_proc implementation
   where wrapper.oid='public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)'::regprocedure
   and implementation.oid='private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)'::regprocedure),
  'definer wrappers and guarded private implementations share a compatible owner'
);

select extensions.ok(has_function_privilege('authenticated','public.eva_clinic_auth_reconcile_preview(uuid,text)','EXECUTE'),'authenticated may request a preview');
select extensions.ok(has_function_privilege('authenticated','public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)','EXECUTE'),'authenticated may submit a governed confirmation');
select extensions.ok(not has_function_privilege('anon','public.eva_clinic_auth_reconcile_preview(uuid,text)','EXECUTE'),'anon cannot preview');
select extensions.ok(not exists (select 1 from aclexplode((select proacl from pg_proc where oid='public.eva_clinic_auth_reconcile_preview(uuid,text)'::regprocedure)) where grantee=0 and privilege_type='EXECUTE'),'PUBLIC cannot preview');
select extensions.ok(not has_function_privilege('service_role','public.eva_clinic_auth_reconcile_preview(uuid,text)','EXECUTE'),'service_role cannot preview');
select extensions.ok(not has_function_privilege('anon','public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)','EXECUTE'),'anon cannot confirm');
select extensions.ok(not exists (select 1 from aclexplode((select proacl from pg_proc where oid='public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)'::regprocedure)) where grantee=0 and privilege_type='EXECUTE'),'PUBLIC cannot confirm');
select extensions.ok(not has_function_privilege('service_role','public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)','EXECUTE'),'service_role cannot confirm');
select extensions.ok(not has_function_privilege('anon','private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)','EXECUTE'),'anon cannot reach private confirm');
select extensions.ok(not has_function_privilege('service_role','private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)','EXECUTE'),'service_role cannot reach private confirm');
select extensions.ok(not has_function_privilege('authenticated','private.eva_clinic_auth_reconcile_assert(uuid)','EXECUTE'),'authenticated cannot call the assert helper directly');
select extensions.ok(not has_function_privilege('authenticated','private.eva_clinic_auth_reconcile_snapshot(uuid,text)','EXECUTE'),'authenticated cannot call private snapshot directly');
select extensions.ok(not has_function_privilege('authenticated','private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)','EXECUTE'),'authenticated cannot call private confirm directly');
select extensions.ok(not has_schema_privilege('authenticated','private','USAGE'),'authenticated does not receive private schema usage');
select extensions.ok(not has_function_privilege('anon','private.eva_clinic_auth_reconcile_snapshot(uuid,text)','EXECUTE') and not has_function_privilege('service_role','private.eva_clinic_auth_reconcile_snapshot(uuid,text)','EXECUTE'),'anon and service_role cannot call private snapshot');
select extensions.ok(not exists (select 1 from pg_proc p cross join lateral aclexplode(p.proacl) a where p.oid in ('private.eva_clinic_auth_reconcile_snapshot(uuid,text)'::regprocedure,'private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)'::regprocedure) and a.grantee=0 and a.privilege_type='EXECUTE'),'PUBLIC has no direct execute grant on private implementations');

select extensions.is((select mutation_mode from public.eva_command_catalog where command_type='clinic.auth-link.reconcile'),'CUSTOM','catalog uses custom mutation mode');
select extensions.is((select required_capability from public.eva_command_catalog where command_type='clinic.auth-link.reconcile'),'org.manage','catalog requires org.manage');
select extensions.is((select requires_human_approval from public.eva_command_catalog where command_type='clinic.auth-link.reconcile'),true,'catalog requires human approval');
select extensions.is((select external_effect from public.eva_command_catalog where command_type='clinic.auth-link.reconcile'),false,'catalog has no external effect');

select extensions.throws_ok($q$select public.eva_clinic_auth_reconcile_preview('00000000-0000-4000-8000-000000000001','11144477735')$q$,'42501','clinic_reconcile_access_denied','unauthenticated preview is rejected by the C-Level gate');
select extensions.throws_ok($q$select public.eva_clinic_auth_reconcile_confirm('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000003',repeat('a',64),'valid reason that is long enough',gen_random_uuid())$q$,'42501','clinic_reconcile_access_denied','unauthenticated confirmation is rejected by the C-Level gate');

select * from extensions.finish();
rollback;
