-- Janela curta de reaproveitamento do link de vídeo. Dados sintéticos, sem chamada à LSX.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values ('b0000000-0000-4000-8000-000000000001','fresh-link@example.invalid');
insert into public.profiles(id,active) values ('b0000000-0000-4000-8000-000000000001',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('b1000000-0000-4000-8000-000000000001','Fresh link fixture','fresh-link-fixture',true);
insert into public.eva_products(id,code,name,status) values ('b2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.fl_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id) values ('b2100000-0000-4000-8000-000000000001','Fresh link pipeline','b0000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('b2200000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','Patients','b1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('b3000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','b2200000-0000-4000-8000-000000000001','Synthetic fresh link');

create function pg_temp.mk(p_age interval,p_open interval) returns uuid language plpgsql as $$
declare v uuid;
begin
 update private.eva_clinic_emergency_sessions set status='FINISHED' where status='ACTIVE';
 insert into private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind,consultation_code,magic_link,created_at,provider_open_confirmed_at)
 values('b1000000-0000-4000-8000-000000000001',current_setting('test.fl_product')::uuid,'b3000000-0000-4000-8000-000000000001','b0000000-0000-4000-8000-000000000001',gen_random_uuid(),'ACTIVE','PAID','CODE1','https://clinic.invalid/s/x',now()-p_age,case when p_open is null then null else now()-p_open end)
 returning id into v;
 return v;
end $$;

create function pg_temp.st(p uuid) returns text language sql as $$ select status from private.eva_clinic_emergency_sessions where id=p $$;
create function pg_temp.run() returns integer language sql as $$
 select private.eva_clinic_emergency_session_expire_stale('b1000000-0000-4000-8000-000000000001',current_setting('test.fl_product')::uuid,'b3000000-0000-4000-8000-000000000001') $$;

select extensions.is((select pg_temp.st(pg_temp.mk(interval '10 minutes',null))),'ACTIVE','sessão recente existe');
select pg_temp.run();
select extensions.is((select status from private.eva_clinic_emergency_sessions where status='ACTIVE' limit 1),'ACTIVE','sessão de 10 min continua reaproveitável');

select set_config('test.fl_s1',pg_temp.mk(interval '3 hours 20 minutes',null)::text,true);
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.fl_s1')::uuid),'EXPIRED','sessão de 3h20 sem prova de OPEN expira');
select extensions.is((select magic_link from private.eva_clinic_emergency_sessions where id=current_setting('test.fl_s1')::uuid),null,'link antigo é apagado');

select set_config('test.fl_s2',pg_temp.mk(interval '2 hours',interval '5 minutes')::text,true);
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.fl_s2')::uuid),'ACTIVE','OPEN confirmado há 5 min mantém a sessão');

select set_config('test.fl_s3',pg_temp.mk(interval '2 hours',interval '40 minutes')::text,true);
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.fl_s3')::uuid),'EXPIRED','OPEN confirmado há 40 min não vale mais');

select set_config('test.fl_s4',pg_temp.mk(interval '7 hours',interval '1 minute')::text,true);
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.fl_s4')::uuid),'EXPIRED','teto de 6 h continua valendo');

-- PAID: expirar pela janela de 45 min devolve o uso uma única vez; o teto de 6 h não devolve.
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
values ('b9000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',current_setting('test.fl_product')::uuid,'b3000000-0000-4000-8000-000000000001','PA','ACTIVE',1,now()+interval '1 month','fresh-link');
select set_config('test.fl_p1',pg_temp.mk(interval '3 hours',null)::text,true);
update private.eva_clinic_emergency_sessions set access_kind='PAID',entitlement_id='b9000000-0000-4000-8000-000000000001' where id=current_setting('test.fl_p1')::uuid;
select pg_temp.run();
select extensions.is(pg_temp.st(current_setting('test.fl_p1')::uuid),'EXPIRED','PAID sem prova expira pela janela');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='b9000000-0000-4000-8000-000000000001'),2,'uso devolvido');
select extensions.is((select (payload->>'usageRestored')::boolean from public.eva_event_ledger where aggregate_id=current_setting('test.fl_p1')::uuid and event_type='clinic.emergency_session.expired'),true,'evento registra usageRestored=true');
select extensions.is((select count(*)::integer from public.eva_event_ledger where aggregate_id='b9000000-0000-4000-8000-000000000001' and event_type='clinic.entitlement.use_restored'),1,'motivo gravado no ledger');
select pg_temp.run();
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='b9000000-0000-4000-8000-000000000001'),2,'sem devolução em dobro');
select set_config('test.fl_p2',pg_temp.mk(interval '7 hours',null)::text,true);
update private.eva_clinic_emergency_sessions set access_kind='PAID',entitlement_id='b9000000-0000-4000-8000-000000000001' where id=current_setting('test.fl_p2')::uuid;
select pg_temp.run();
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='b9000000-0000-4000-8000-000000000001'),2,'expiração pelo teto de 6 h não devolve uso');

select extensions.ok(not has_function_privilege('authenticated','public.eva_clinic_emergency_session_open_confirmed(uuid)','execute'),'confirmação de OPEN é só do service_role');

-- 20261026490300 (revisão de 25/10, item 9): o reuso rechecha o direito.
select extensions.ok(position('eva_clinic_emergency_session_expire_unentitled' in
  pg_get_functiondef('public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)'::regprocedure))>0,
  'o claim rechecha o direito antes de reaproveitar');
select extensions.ok(not has_function_privilege(r,f,'execute'),format('%s não executa %s',r,f))
  from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_clinic_emergency_session_expire_unentitled(uuid,uuid,uuid)',
    'private.eva_clinic_emergency_session_right_ok(private.eva_clinic_emergency_sessions)']) f;
-- A prova de pagamento é trocada por um stub desta transação.
create schema fl_test;
create table fl_test.ok(id uuid primary key);
create or replace function private.eva_clinic_received_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$ select o.id from fl_test.ok o $$;
create function pg_temp.recheck() returns integer language sql as $$
 select private.eva_clinic_emergency_session_expire_unentitled('b1000000-0000-4000-8000-000000000001',current_setting('test.fl_product')::uuid,'b3000000-0000-4000-8000-000000000001') $$;
insert into fl_test.ok values ('b9000000-0000-4000-8000-000000000001');
select set_config('test.fl_r1',pg_temp.mk(interval '10 minutes',null)::text,true);
update private.eva_clinic_emergency_sessions set access_kind='PAID',entitlement_id='b9000000-0000-4000-8000-000000000001' where id=current_setting('test.fl_r1')::uuid;
select pg_temp.recheck();
select extensions.is(pg_temp.st(current_setting('test.fl_r1')::uuid),'ACTIVE','com o direito valendo, a sessão recente é reaproveitada');
-- O pagamento foi estornado / a cortesia acabou: o direito sai da prova.
delete from fl_test.ok;
select extensions.is(pg_temp.recheck(),1,'sem o direito, a sessão ACTIVE expira antes do reuso');
select extensions.is(pg_temp.st(current_setting('test.fl_r1')::uuid),'EXPIRED','vira EXPIRED');
select extensions.is((select safe_error from private.eva_clinic_emergency_sessions where id=current_setting('test.fl_r1')::uuid),
  'session_right_revoked','com o motivo');
select extensions.is((select magic_link from private.eva_clinic_emergency_sessions where id=current_setting('test.fl_r1')::uuid),null,'e sem o link');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='b9000000-0000-4000-8000-000000000001'),2,
  'o uso não é devolvido (o direito acabou)');
select extensions.is((select payload->>'motivo' from public.eva_event_ledger where aggregate_id=current_setting('test.fl_r1')::uuid
  and event_type='clinic.emergency_session.expired'),'direito_revogado_antes_do_reuso','o evento diz o motivo');
-- Direito suspenso também derruba o reuso.
insert into fl_test.ok values ('b9000000-0000-4000-8000-000000000001');
select set_config('test.fl_r2',pg_temp.mk(interval '10 minutes',null)::text,true);
update private.eva_clinic_emergency_sessions set access_kind='PAID',entitlement_id='b9000000-0000-4000-8000-000000000001' where id=current_setting('test.fl_r2')::uuid;
update public.eva_clinic_entitlements set status='SUSPENDED' where id='b9000000-0000-4000-8000-000000000001';
select pg_temp.recheck();
select extensions.is(pg_temp.st(current_setting('test.fl_r2')::uuid),'EXPIRED','direito suspenso: expira');
-- Degustação 207 antiga sem a prova da LSX: expira.
select set_config('test.fl_r3',pg_temp.mk(interval '10 minutes',null)::text,true);
update private.eva_clinic_emergency_sessions set access_kind='TRIAL',entitlement_id=null where id=current_setting('test.fl_r3')::uuid;
select pg_temp.recheck();
select extensions.is(pg_temp.st(current_setting('test.fl_r3')::uuid),'EXPIRED','consulta grátis sem vínculo 207 ativo: expira');
select * from extensions.finish();
rollback;
