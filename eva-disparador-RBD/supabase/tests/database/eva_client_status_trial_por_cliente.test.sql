-- Synthetic database contract only: no patient, provider, or production data.
-- Status do cliente: degustação lida por cliente (20261026743000).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select p.prosecdef and p.provolatile='s' and p.proconfig=array['search_path=""']
  from pg_proc p where p.oid='private.eva_clinic_trial_active_one(uuid,uuid)'::regprocedure),
  'a degustação ativa por cliente é DEFINER estável com search_path vazio');
select ok((select p.prosecdef and p.provolatile='s' and p.proconfig=array['search_path=""']
  from pg_proc p where p.oid='private.eva_clinic_trial_ended_one(uuid,uuid)'::regprocedure),
  'a degustação encerrada por cliente é DEFINER estável com search_path vazio');
select ok(not has_function_privilege('anon','private.eva_clinic_trial_active_one(uuid,uuid)','execute')
  and not has_function_privilege('authenticated','private.eva_clinic_trial_active_one(uuid,uuid)','execute')
  and not has_function_privilege('anon','private.eva_clinic_trial_ended_one(uuid,uuid)','execute')
  and not has_function_privilege('authenticated','private.eva_clinic_trial_ended_one(uuid,uuid)','execute'),
  'as funções por cliente não têm EXECUTE para os papéis da API');

select ok(pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure) like '%eva_clinic_trial_active_one(p_empresa,p_client_id)%'
  and pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure) like '%eva_clinic_trial_ended_one(p_empresa,p_client_id)%'
  and pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure) not like '%eva_clinic_trial_active(p_empresa)%'
  and pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure) not like '%eva_clinic_trial_ended(p_empresa)%',
  'o resolve lê a degustação por cliente');
select ok((select p.prosecdef and p.proconfig=array['search_path=""'] from pg_proc p
  where p.oid='public.eva_client_status_resolve(uuid,uuid)'::regprocedure)
  and has_function_privilege('authenticated','public.eva_client_status_resolve(uuid,uuid)','execute')
  and not has_function_privilege('anon','public.eva_client_status_resolve(uuid,uuid)','execute'),
  'o resolve mantém DEFINER, search_path vazio e ACL');

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);

-- Mesmo resultado que a função por empresa filtrada pelo cliente, para toda degustação existente.
select is((select count(*)::integer from (
    select e.empresa_id,e.client_id from (
      select empresa_id,client_id from private.eva_clinic_degustacoes
      union select empresa_id,client_id from private.eva_clinic_trial_provisionings
      union select empresa_id,client_id from private.eva_clinic_consultation_terminal_receipts) e
    where (select count(*) from private.eva_clinic_trial_active(e.empresa_id) t where t.client_id=e.client_id)
      is distinct from (select count(*) from private.eva_clinic_trial_active_one(e.empresa_id,e.client_id))
    or (select max(t.ended_at) from private.eva_clinic_trial_ended(e.empresa_id) t where t.client_id=e.client_id)
      is distinct from (select max(t.ended_at) from private.eva_clinic_trial_ended_one(e.empresa_id,e.client_id) t)
  ) diff),0,'as funções por cliente devolvem o mesmo que as por empresa');
select is((select count(*)::integer from private.eva_clinic_trial_active_one(gen_random_uuid(),gen_random_uuid()))
  +(select count(*)::integer from private.eva_clinic_trial_ended_one(gen_random_uuid(),gen_random_uuid())),0,
  'cliente sem degustação não devolve linha');

select * from finish();
rollback;
