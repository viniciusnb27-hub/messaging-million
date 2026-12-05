-- 20261026660000: tentativa de vídeo sem resposta e consulta grátis em CLAIMED não travam mais.
-- Dados sintéticos, sem chamada à LSX.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values ('c0000000-0000-4000-8000-000000000001','destrava@example.invalid');
insert into public.profiles(id,active) values ('c0000000-0000-4000-8000-000000000001',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('c1000000-0000-4000-8000-000000000001','Destrava fixture','destrava-fixture',true);
insert into public.eva_products(id,code,name,status) values ('c2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.dt_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id) values ('c2100000-0000-4000-8000-000000000001','Destrava pipeline','c0000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('c2200000-0000-4000-8000-000000000001','c2100000-0000-4000-8000-000000000001','Patients','c1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('c3000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001','c2100000-0000-4000-8000-000000000001','c2200000-0000-4000-8000-000000000001','Synthetic destrava');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
values ('c9000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001',current_setting('test.dt_product')::uuid,'c3000000-0000-4000-8000-000000000001','PA','ACTIVE',1,now()+interval '1 month','destrava');

create function pg_temp.mk(p_status text,p_age interval,p_kind text) returns uuid language plpgsql as $$
declare v uuid;
begin
 update private.eva_clinic_emergency_sessions set status='FINISHED'
  where beneficiary_client_id='c3000000-0000-4000-8000-000000000001' and status in ('COMMIT_PENDING','ACTIVE','UNKNOWN');
 insert into private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind,entitlement_id,consultation_code,magic_link,created_at,updated_at)
 values('c1000000-0000-4000-8000-000000000001',current_setting('test.dt_product')::uuid,'c3000000-0000-4000-8000-000000000001','c0000000-0000-4000-8000-000000000001',gen_random_uuid(),p_status,p_kind,
  case when p_kind='PAID' then 'c9000000-0000-4000-8000-000000000001'::uuid end,
  case when p_status='ACTIVE' then 'CODE1' end,case when p_status='ACTIVE' then 'https://clinic.invalid/s/x' end,now()-p_age,now()-p_age)
 returning id into v;
 return v;
end $$;
create function pg_temp.st(p uuid) returns text language sql as $$ select status from private.eva_clinic_emergency_sessions where id=p $$;
create function pg_temp.run() returns integer language sql as $$
 select private.eva_clinic_emergency_session_expire_unresolved('c1000000-0000-4000-8000-000000000001',current_setting('test.dt_product')::uuid,'c3000000-0000-4000-8000-000000000001') $$;
create function pg_temp.uses() returns integer language sql as $$
 select remaining_uses from public.eva_clinic_entitlements where id='c9000000-0000-4000-8000-000000000001' $$;

-- Tentativa recente: a Edge ainda pode estar esperando a LSX.
select set_config('test.dt_s1',pg_temp.mk('COMMIT_PENDING',interval '1 minute','PAID')::text,true);
select extensions.is(pg_temp.run(),0,'tentativa de 1 min não é mexida');
select extensions.is(pg_temp.st(current_setting('test.dt_s1')::uuid),'COMMIT_PENDING','continua COMMIT_PENDING');

-- COMMIT_PENDING de 10 min (Edge caiu): expira e devolve a consulta paga uma vez.
select set_config('test.dt_s2',pg_temp.mk('COMMIT_PENDING',interval '10 minutes','PAID')::text,true);
select extensions.is(pg_temp.run(),1,'COMMIT_PENDING vencido expira');
select extensions.is(pg_temp.st(current_setting('test.dt_s2')::uuid),'EXPIRED','vira EXPIRED');
select extensions.is((select safe_error from private.eva_clinic_emergency_sessions where id=current_setting('test.dt_s2')::uuid),
 'session_outcome_unresolved','com o motivo');
select extensions.is(pg_temp.uses(),2,'uso PAID devolvido');
select extensions.is((select (payload->>'usageRestored')::boolean from public.eva_event_ledger
 where aggregate_id=current_setting('test.dt_s2')::uuid and event_type='clinic.emergency_session.expired'),true,'evento diz usageRestored');
select extensions.is(pg_temp.run(),0,'segunda passada não mexe de novo');
select extensions.is(pg_temp.uses(),2,'sem devolução em dobro');

-- UNKNOWN (LSX respondeu erro) de 6 min: também expira.
select set_config('test.dt_s3',pg_temp.mk('UNKNOWN',interval '6 minutes','PAID')::text,true);
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.dt_s3')::uuid),'EXPIRED','UNKNOWN vencido expira');
select extensions.is(pg_temp.uses(),3,'e devolve o uso');

-- Consulta grátis: expira, mas não ganha outra consulta grátis.
select set_config('test.dt_s4',pg_temp.mk('UNKNOWN',interval '6 minutes','TRIAL')::text,true);
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.dt_s4')::uuid),'EXPIRED','TRIAL vencido expira');
select extensions.is(pg_temp.uses(),3,'TRIAL não mexe no direito pago');

-- ACTIVE nunca é tocada por esta regra (tem as próprias: 45 min, 6 h e direito).
select set_config('test.dt_s5',pg_temp.mk('ACTIVE',interval '20 minutes','PAID')::text,true);
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.dt_s5')::uuid),'ACTIVE','ACTIVE não é afetada');

-- Os patches estão no texto vivo.
select extensions.ok(position('eva_clinic_emergency_session_expire_unresolved' in
  pg_get_functiondef('public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)'::regprocedure))>0,
  'o claim limpa a tentativa vencida');
select extensions.ok(position($$session.updated_at >= now() - interval '5 minutes'$$ in
  pg_get_functiondef('public.eva_clinic_patient_readiness(uuid,uuid,uuid)'::regprocedure))>0,
  'a prontidão ignora a tentativa vencida');
select extensions.ok(position($$status='CLAIMED' and updated_at<=now()-interval '2 minutes' then 'UNKNOWN'$$ in
  pg_get_functiondef('public.eva_patient_clinic_trial_prepare(boolean)'::regprocedure))>0,
  'a preparação da consulta grátis vence o CLAIMED em 2 min');
select extensions.ok((select prosecdef from pg_proc where oid='public.eva_clinic_patient_readiness(uuid,uuid,uuid)'::regprocedure),
  'prontidão continua SECURITY DEFINER');
select extensions.is((select provolatile::text from pg_proc where oid='public.eva_clinic_patient_readiness(uuid,uuid,uuid)'::regprocedure),
  's','prontidão continua STABLE');
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_emergency_session_expire_unresolved(uuid,uuid,uuid)','execute'),
  format('%s não executa a expiração',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.is((select count(*)::integer from pg_proc where proname='eva_clinic_destrava_patch'),0,'auxiliar do patch removido');

-- 20261026660100: a conferência antes do reuso vale também para dependente.
select extensions.ok(position('l.user_id=s.actor_user_id' in
  pg_get_functiondef('private.eva_clinic_terminal_scope_ok(private.eva_clinic_emergency_sessions)'::regprocedure))=0,
  'a prova de escopo aceita o vínculo do próprio beneficiário');
select extensions.ok(position('e.actor_user_id=s.actor_user_id' in
  pg_get_functiondef('private.eva_clinic_terminal_scope_ok(private.eva_clinic_emergency_sessions)'::regprocedure))>0,
  'os eventos claimed/completed continuam presos ao actor');
select extensions.ok(position('eva_clinic_document_for_scope(s.empresa_id,s.product_id,s.beneficiary_client_id)' in
  pg_get_functiondef('public.eva_clinic_emergency_session_recheck_target(uuid,uuid,uuid,uuid)'::regprocedure))>0,
  'a conferência usa o CPF do beneficiário');
select extensions.ok(position('eva_clinic_document_for_scope(s.empresa_id,s.product_id,s.beneficiary_client_id)' in
  pg_get_functiondef('public.eva_clinic_consultation_terminal_candidates(uuid,uuid,integer)'::regprocedure))>0,
  'o worker de histórico usa o CPF do beneficiário');
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_terminal_scope_ok(private.eva_clinic_emergency_sessions)','execute'),
  format('%s não executa a prova de escopo',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok(not has_function_privilege(r,'public.eva_clinic_emergency_session_recheck_target(uuid,uuid,uuid,uuid)','execute'),
  format('%s não executa o alvo da conferência',r)) from unnest(array['anon','authenticated']) r;
select extensions.is((select count(*)::integer from pg_proc where proname='eva_clinic_reuso_dependente_patch'),0,'auxiliar do patch removido');
-- Sessão sem vínculo provado continua fora da conferência.
select extensions.ok(not private.eva_clinic_terminal_scope_ok(s),'sessão sem vínculo e sem eventos não passa na prova')
  from private.eva_clinic_emergency_sessions s where s.id=current_setting('test.dt_s5')::uuid;

select * from extensions.finish();
rollback;
