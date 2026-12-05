-- 20261031232910: a equipe encerra pelo CRM o pronto atendimento de um paciente ainda na fila.
-- Dados sintéticos, tudo volta no rollback, sem chamada à clínica. Papéis, vínculos de
-- empresa, overrides, o dono, a capacidade, a flag, o recibo terminal, a devolução do uso e o
-- ledger são reais. São stubs desta transação só as provas cobertas nos testes delas: escopo
-- terminal, CPF do beneficiário, prova de pagamento e o tipo de sessão do JWT de um alias
-- (eva_clevel_patient_jwt_kind, 20261029460000), para simular a sessão de paciente.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Empresa A (f1..01) e empresa B (f1..02).
-- f0..01 c_level membro de A; f0..02 admin membro de A; f0..03 supervisor membro de A;
-- f0..04 vendedor membro de A; f0..05 vendedor de A com override grant; f0..06 supervisor de
-- A com override deny; f0..07 c_level membro só de B; f0..08 c_level de A com perfil inativo;
-- f0..09 gerente de vendas de A; f0..10 admin de A que também é paciente (alias);
-- f0..11 dono (C-Level único, sem vínculo com A); f0..12 c_level de A classificado como login
-- de paciente separado; f0..13 franqueado de A; f0..20 o paciente.
insert into auth.users(id,email) values
 ('f0000000-0000-4000-8000-000000000001','staff-clevel@example.invalid'),
 ('f0000000-0000-4000-8000-000000000002','staff-admin@example.invalid'),
 ('f0000000-0000-4000-8000-000000000003','staff-supervisor@example.invalid'),
 ('f0000000-0000-4000-8000-000000000004','staff-seller@example.invalid'),
 ('f0000000-0000-4000-8000-000000000005','staff-seller-granted@example.invalid'),
 ('f0000000-0000-4000-8000-000000000006','staff-supervisor-denied@example.invalid'),
 ('f0000000-0000-4000-8000-000000000007','staff-clevel-other@example.invalid'),
 ('f0000000-0000-4000-8000-000000000008','staff-clevel-inactive@example.invalid'),
 ('f0000000-0000-4000-8000-000000000009','staff-sales-manager@example.invalid'),
 ('f0000000-0000-4000-8000-000000000010','staff-admin-alias@example.invalid'),
 ('f0000000-0000-4000-8000-000000000011','staff-owner@example.invalid'),
 ('f0000000-0000-4000-8000-000000000012','staff-clevel-patient-principal@example.invalid'),
 ('f0000000-0000-4000-8000-000000000013','staff-franchise@example.invalid'),
 ('f0000000-0000-4000-8000-000000000020','staff-cancel-patient@example.invalid');
insert into public.profiles(id,active)
 select u, u<>'f0000000-0000-4000-8000-000000000008'::uuid from unnest(array[
  'f0000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000003',
  'f0000000-0000-4000-8000-000000000004','f0000000-0000-4000-8000-000000000005','f0000000-0000-4000-8000-000000000006',
  'f0000000-0000-4000-8000-000000000007','f0000000-0000-4000-8000-000000000008','f0000000-0000-4000-8000-000000000009',
  'f0000000-0000-4000-8000-000000000010','f0000000-0000-4000-8000-000000000011','f0000000-0000-4000-8000-000000000012',
  'f0000000-0000-4000-8000-000000000013','f0000000-0000-4000-8000-000000000020']::uuid[]) u
 on conflict(id) do update set active=excluded.active;
insert into public.user_roles(user_id,role) values
 ('f0000000-0000-4000-8000-000000000001','c_level'),('f0000000-0000-4000-8000-000000000002','admin'),
 ('f0000000-0000-4000-8000-000000000003','supervisor'),('f0000000-0000-4000-8000-000000000004','seller'),
 ('f0000000-0000-4000-8000-000000000005','seller'),('f0000000-0000-4000-8000-000000000006','supervisor'),
 ('f0000000-0000-4000-8000-000000000007','c_level'),('f0000000-0000-4000-8000-000000000008','c_level'),
 ('f0000000-0000-4000-8000-000000000009','sales_manager'),('f0000000-0000-4000-8000-000000000010','admin'),
 ('f0000000-0000-4000-8000-000000000011','c_level'),('f0000000-0000-4000-8000-000000000012','c_level'),
 ('f0000000-0000-4000-8000-000000000013','franchise_manager'),('f0000000-0000-4000-8000-000000000020','client')
 on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
 values (true,'f0000000-0000-4000-8000-000000000011','Synthetic staff cancel owner');
insert into public.eva_identity_profiles(user_id,identity_source,phone)
 values ('f0000000-0000-4000-8000-000000000012','patient_separate_principal','5541999990012')
 on conflict(user_id) do update set identity_source='patient_separate_principal';
insert into public.crm_empresas(id,name,slug,active) values
 ('f1000000-0000-4000-8000-000000000001','Staff cancel A','staff-cancel-a',true),
 ('f1000000-0000-4000-8000-000000000002','Staff cancel B','staff-cancel-b',true);
insert into public.crm_empresa_members(empresa_id,user_id,role)
 select 'f1000000-0000-4000-8000-000000000001',u,'operator' from unnest(array[
  'f0000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000003',
  'f0000000-0000-4000-8000-000000000004','f0000000-0000-4000-8000-000000000005','f0000000-0000-4000-8000-000000000006',
  'f0000000-0000-4000-8000-000000000008','f0000000-0000-4000-8000-000000000009','f0000000-0000-4000-8000-000000000010',
  'f0000000-0000-4000-8000-000000000012','f0000000-0000-4000-8000-000000000013']::uuid[]) u
 on conflict(empresa_id,user_id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role)
 values ('f1000000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000007','operator')
 on conflict(empresa_id,user_id) do update set active=true;
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,reason) values
 ('f1000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000005','clinic.pa.cancel','grant','Synthetic owner grant'),
 ('f1000000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000006','clinic.pa.cancel','deny','Synthetic owner deny');
insert into public.eva_products(id,code,name,status) values ('f2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.sx_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.eva_products(id,code,name,status) values ('f2000000-0000-4000-8000-000000000002','STAFFCANCELOTHER','Other product','active');
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f2100000-0000-4000-8000-000000000001','Staff cancel A','f0000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001'),
 ('f2100000-0000-4000-8000-000000000002','Staff cancel B','f0000000-0000-4000-8000-000000000007','f1000000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('f2200000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001','Patients','f1000000-0000-4000-8000-000000000001'),
 ('f2200000-0000-4000-8000-000000000002','f2100000-0000-4000-8000-000000000002','Patients','f1000000-0000-4000-8000-000000000002');
insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
 ('f2100000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000004',1,'f1000000-0000-4000-8000-000000000001'),
 ('f2100000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000005',2,'f1000000-0000-4000-8000-000000000001');
-- f3..01 paciente pago de A e f3..02 paciente da consulta grátis 207 de A, ambos na carteira do
-- vendedor f0..04 (equipe do supervisor f0..03); f3..03 lead de B; f3..04 lead de A na carteira
-- do vendedor com grant f0..05; f3..05 lead de A sem vendedor (fora da equipe do supervisor).
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,assigned_seller_id) values
 ('f3000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001','f2200000-0000-4000-8000-000000000001','Synthetic paid patient','f0000000-0000-4000-8000-000000000004'),
 ('f3000000-0000-4000-8000-000000000002','f1000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001','f2200000-0000-4000-8000-000000000001','Synthetic trial patient','f0000000-0000-4000-8000-000000000004'),
 ('f3000000-0000-4000-8000-000000000003','f1000000-0000-4000-8000-000000000002','f2100000-0000-4000-8000-000000000002','f2200000-0000-4000-8000-000000000002','Synthetic other company lead',null),
 ('f3000000-0000-4000-8000-000000000004','f1000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001','f2200000-0000-4000-8000-000000000001','Synthetic granted seller lead','f0000000-0000-4000-8000-000000000005'),
 ('f3000000-0000-4000-8000-000000000005','f1000000-0000-4000-8000-000000000001','f2100000-0000-4000-8000-000000000001','f2200000-0000-4000-8000-000000000001','Synthetic unassigned lead',null);
insert into public.commercial_teams(id,empresa_id,name,supervisor_user_id,active) values
 ('f2400000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','Staff cancel team','f0000000-0000-4000-8000-000000000003',true);
insert into public.commercial_team_members(team_id,seller_user_id,active) values
 ('f2400000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000004',true);
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('f2300000-0000-4000-8000-000000000001','f0000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001','Synthetic clinical provider A','receptive','active'),
 ('f2300000-0000-4000-8000-000000000002','f0000000-0000-4000-8000-000000000007','f1000000-0000-4000-8000-000000000002','Synthetic clinical provider B','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url) values
 ('f1000000-0000-4000-8000-000000000001',current_setting('test.sx_product')::uuid,'MOBIMEDICAL',true,'ACTIVE','f2300000-0000-4000-8000-000000000001','https://clinic.invalid'),
 ('f1000000-0000-4000-8000-000000000002',current_setting('test.sx_product')::uuid,'MOBIMEDICAL',true,'ACTIVE','f2300000-0000-4000-8000-000000000002','https://clinic.invalid');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_from,valid_until,source_ref) values
 ('f9000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001',current_setting('test.sx_product')::uuid,'f3000000-0000-4000-8000-000000000001','PA','ACTIVE',0,now()-interval '1 day',now()+interval '1 month','staff-cancel-counted');

-- Stubs desta transação (mesmos nomes, parâmetros e defaults).
create schema sx_test;
create table sx_test.flags(name text primary key);
create table sx_test.proof(id uuid primary key);
insert into sx_test.proof values ('f9000000-0000-4000-8000-000000000001');
create or replace function private.eva_clinic_terminal_scope_ok(s private.eva_clinic_emergency_sessions)
returns boolean language sql stable security definer set search_path='' as $$ select s.id is not null $$;
create or replace function private.eva_clinic_document_for_scope(p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns text language sql stable security definer set search_path='' as $$ select '52998224725'::text $$;
create or replace function private.eva_clinic_received_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$ select p.id from sx_test.proof p $$;
-- f0..10 em sessão de paciente do portal (só sob o JWT dele e com o marcador ligado).
create or replace function private.eva_clevel_patient_jwt_kind(p_user uuid)
returns text language sql stable security definer set search_path='' as $$
 select case when p_user='f0000000-0000-4000-8000-000000000010'::uuid and coalesce(auth.role(),'')='authenticated'
  and auth.uid()=p_user then case when exists(select 1 from sx_test.flags where name='patient_session') then 'PATIENT' else 'STAFF' end end $$;

create function pg_temp.service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
end; $$;
create function pg_temp.browser(p_user uuid) returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub',p_user::text,true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',p_user,'role','authenticated')::text,true);
end; $$;
create function pg_temp.authority(p_user uuid,p_empresa uuid default 'f1000000-0000-4000-8000-000000000001') returns text language sql as $$
 select private.eva_clinic_emergency_staff_cancel_authority(p_empresa,p_user) $$;
create function pg_temp.caps(p_user uuid,p_empresa uuid default 'f1000000-0000-4000-8000-000000000001') returns boolean language sql as $$
 select 'clinic.pa.cancel'=any(private.eva_effective_capabilities(p_empresa,p_user)) $$;
create function pg_temp.mk(p_client uuid,p_kind text,p_entitlement uuid,p_code text) returns uuid language plpgsql as $$
declare v uuid;
begin
 insert into private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind,entitlement_id,consultation_code,magic_link)
 values('f1000000-0000-4000-8000-000000000001',current_setting('test.sx_product')::uuid,p_client,'f0000000-0000-4000-8000-000000000020',gen_random_uuid(),
  'ACTIVE',p_kind,p_entitlement,p_code,'https://clinic.invalid/patient-login/x')
 returning id into v;
 return v;
end $$;
create function pg_temp.target(p_actor uuid default 'f0000000-0000-4000-8000-000000000001',p_client uuid default 'f3000000-0000-4000-8000-000000000001',
 p_empresa uuid default 'f1000000-0000-4000-8000-000000000001',p_product uuid default null) returns jsonb language sql as $$
 select public.eva_clinic_emergency_session_staff_cancel_target(p_actor,p_empresa,coalesce(p_product,current_setting('test.sx_product')::uuid),p_client) $$;
create function pg_temp.close(p_attempt uuid,p_code text,p_reason text default 'Paciente pediu para sair da fila',p_actor uuid default 'f0000000-0000-4000-8000-000000000001',
 p_status text default 'ABANDONED',p_canceled boolean default true,p_hash text default repeat('a',64)) returns jsonb language sql as $$
 select public.eva_clinic_emergency_session_staff_cancel_close(p_actor,p_attempt,p_code,p_status,p_canceled,p_hash,p_reason) $$;
create function pg_temp.st(p uuid) returns text language sql as $$ select status from private.eva_clinic_emergency_sessions where id=p $$;
create function pg_temp.uses() returns integer language sql as $$
 select remaining_uses from public.eva_clinic_entitlements where id='f9000000-0000-4000-8000-000000000001' $$;
create function pg_temp.events(p uuid,p_type text) returns integer language sql as $$
 select count(*)::integer from public.eva_event_ledger where aggregate_id=p and event_type=p_type $$;

-- ── Flag, GRANTs e atributos ──────────────────────────────────────────────────────────────
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_staff_cancel_pa'),false,'flag da equipe nasce desligada');
select extensions.ok(not has_function_privilege(r,f,'execute'),format('%s não executa %s',r,f))
 from unnest(array['anon','authenticated']) r,
 unnest(array['public.eva_clinic_emergency_session_staff_cancel_target(uuid,uuid,uuid,uuid)',
  'public.eva_clinic_emergency_session_staff_cancel_close(uuid,uuid,text,text,boolean,text,text)']) f;
select extensions.ok(has_function_privilege('service_role',f,'execute'),format('service_role executa %s',f))
 from unnest(array['public.eva_clinic_emergency_session_staff_cancel_target(uuid,uuid,uuid,uuid)',
  'public.eva_clinic_emergency_session_staff_cancel_close(uuid,uuid,text,text,boolean,text,text)']) f;
select extensions.ok(has_function_privilege('authenticated','public.eva_clinic_emergency_staff_cancel_authorize(uuid,uuid)','execute'),'authenticated executa a autorização');
select extensions.ok(not has_function_privilege('anon','public.eva_clinic_emergency_staff_cancel_authorize(uuid,uuid)','execute'),'anon não executa a autorização');
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_emergency_staff_cancel_authority(uuid,uuid)','execute'),
 format('%s não executa a regra de autoridade',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok(p.prosecdef and p.proconfig @> array['search_path=""'],format('%s é DEFINER com search_path vazio',p.proname))
 from pg_proc p where p.oid in ('public.eva_clinic_emergency_session_staff_cancel_target(uuid,uuid,uuid,uuid)'::regprocedure,
  'public.eva_clinic_emergency_session_staff_cancel_close(uuid,uuid,text,text,boolean,text,text)'::regprocedure,
  'public.eva_clinic_emergency_staff_cancel_authorize(uuid,uuid)'::regprocedure,
  'private.eva_clinic_emergency_staff_cancel_authority(uuid,uuid)'::regprocedure);
select extensions.ok((select c.relrowsecurity from pg_class c where c.oid='private.eva_clinic_emergency_staff_cancel_reasons'::regclass),'tabela do motivo com RLS ligada');
select extensions.ok(not has_table_privilege(r,'private.eva_clinic_emergency_staff_cancel_reasons','select')
 and not has_table_privilege(r,'private.eva_clinic_emergency_staff_cancel_reasons','insert'),format('%s não lê nem grava o motivo',r))
 from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok((select p.proacl is not distinct from '{postgres=X/postgres}'::aclitem[] and p.prosecdef
 from pg_proc p where p.oid='private.eva_effective_capabilities(uuid,uuid)'::regprocedure),'remendo manteve ACL e DEFINER de eva_effective_capabilities');
select extensions.ok(not exists(select 1 from pg_proc where proname='eva_clinic_staff_cancel_patch'),'função de remendo removida');

-- ── Capacidade: só c_level, admin e supervisor membros; override grant/deny do dono ─────────
select extensions.ok(pg_temp.caps('f0000000-0000-4000-8000-000000000001'),'c_level membro tem clinic.pa.cancel');
select extensions.ok(pg_temp.caps('f0000000-0000-4000-8000-000000000002'),'admin membro tem clinic.pa.cancel');
select extensions.ok(pg_temp.caps('f0000000-0000-4000-8000-000000000003'),'supervisor membro tem clinic.pa.cancel');
select extensions.ok(not pg_temp.caps('f0000000-0000-4000-8000-000000000004'),'vendedor não tem clinic.pa.cancel');
select extensions.ok(pg_temp.caps('f0000000-0000-4000-8000-000000000005'),'vendedor com grant do dono tem clinic.pa.cancel');
select extensions.ok(not pg_temp.caps('f0000000-0000-4000-8000-000000000006'),'deny do dono tira do supervisor');
select extensions.ok(not pg_temp.caps('f0000000-0000-4000-8000-000000000007'),'c_level sem vínculo com A não tem em A');
select extensions.ok(pg_temp.caps('f0000000-0000-4000-8000-000000000007','f1000000-0000-4000-8000-000000000002'),'c_level de B tem em B');
select extensions.ok(not pg_temp.caps('f0000000-0000-4000-8000-000000000009'),'gerente de vendas não tem clinic.pa.cancel');
select extensions.ok(not pg_temp.caps('f0000000-0000-4000-8000-000000000013'),'franqueado não tem clinic.pa.cancel');
select extensions.ok(not pg_temp.caps('f0000000-0000-4000-8000-000000000020'),'cliente não tem clinic.pa.cancel');

-- ── Autoridade da equipe (contexto do service_role, como a Edge depois de autorizar) ─────────
select pg_temp.service();
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000001'),'C_LEVEL','c_level membro: C_LEVEL');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000002'),'ADMIN','admin membro: ADMIN');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000003'),'SUPERVISOR','supervisor membro: SUPERVISOR');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000005'),'GRANT','vendedor com grant: GRANT');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000011'),'OWNER','dono: OWNER');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000004'),null::text,'vendedor: sem autoridade');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000006'),null::text,'supervisor com deny: sem autoridade');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000007'),null::text,'c_level de outra empresa: sem autoridade em A');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000008'),null::text,'perfil inativo: sem autoridade');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000009'),null::text,'gerente de vendas: sem autoridade');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000012'),null::text,'login de paciente separado: sem autoridade');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000020'),null::text,'o próprio paciente não age como equipe');
select extensions.is(pg_temp.authority(null),null::text,'ator nulo: sem autoridade');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000001',null),null::text,'empresa nula: sem autoridade');
update public.crm_empresas set active=false where id='f1000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000011'),null::text,'empresa inativa: nem o dono');
update public.crm_empresas set active=true where id='f1000000-0000-4000-8000-000000000001';

-- ── Alcance por cliente: supervisor e grant só no que já leem na Visão 360 ─────────────────
create function pg_temp.scope(p_user uuid,p_client uuid,p_empresa uuid default 'f1000000-0000-4000-8000-000000000001') returns text language sql as $$
 select private.eva_clinic_emergency_staff_cancel_scope(p_empresa,p_client,p_user) $$;
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_emergency_staff_cancel_scope(uuid,uuid,uuid)','execute'),
 format('%s não executa a regra de alcance',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000005'),'C_LEVEL','Diretoria: qualquer lead da empresa');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000002','f3000000-0000-4000-8000-000000000005'),'ADMIN','admin: qualquer lead da empresa');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000011','f3000000-0000-4000-8000-000000000005'),'OWNER','dono: qualquer lead da empresa');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000003','f3000000-0000-4000-8000-000000000001'),'SUPERVISOR','supervisor: lead de vendedor da equipe');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000003','f3000000-0000-4000-8000-000000000005'),null::text,'supervisor: lead fora da equipe recusado');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000003','f3000000-0000-4000-8000-000000000004'),null::text,'supervisor: lead de vendedor de outra equipe recusado');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000005','f3000000-0000-4000-8000-000000000004'),'GRANT','vendedor com grant: o próprio lead');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000005','f3000000-0000-4000-8000-000000000001'),null::text,'vendedor com grant: lead de outro vendedor recusado');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000004','f3000000-0000-4000-8000-000000000001'),null::text,'vendedor sem grant: nem o próprio lead');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000003'),null::text,'lead de outra empresa recusado');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000001',null),null::text,'cliente nulo recusado');
select pg_temp.browser('f0000000-0000-4000-8000-000000000003');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000003','f3000000-0000-4000-8000-000000000001'),'SUPERVISOR','supervisor sob o JWT: lead da equipe');
select extensions.is(pg_temp.scope('f0000000-0000-4000-8000-000000000003','f3000000-0000-4000-8000-000000000005'),null::text,'supervisor sob o JWT: lead fora da equipe recusado');
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000005')$q$,
 '42501','Clinical access denied','supervisor não autoriza lead fora da equipe');
select pg_temp.service();

-- ── Sessão de paciente de um usuário da equipe (alias): nenhuma autoridade de equipe ─────────
select pg_temp.browser('f0000000-0000-4000-8000-000000000010');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000010'),'ADMIN','alias na sessão de equipe: ADMIN');
insert into sx_test.flags values ('patient_session');
select extensions.is(pg_temp.authority('f0000000-0000-4000-8000-000000000010'),null::text,'alias na sessão de paciente: sem autoridade');
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinical access denied','sessão de paciente não autoriza a ação da equipe');
delete from sx_test.flags where name='patient_session';
select extensions.is(public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001')#>>'{scope,productId}',
 current_setting('test.sx_product'),'alias de volta na sessão de equipe: autoriza');

-- ── Autorização sob o JWT ─────────────────────────────────────────────────────────────────
select pg_temp.browser('f0000000-0000-4000-8000-000000000001');
select set_config('test.sx_auth',public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001')::text,true);
select extensions.is(current_setting('test.sx_auth')::jsonb->'scope',jsonb_build_object('empresaId','f1000000-0000-4000-8000-000000000001',
 'productId',current_setting('test.sx_product'),'beneficiaryClientId','f3000000-0000-4000-8000-000000000001'),'escopo com o produto MobiMedical resolvido no servidor');
select extensions.is(current_setting('test.sx_auth')::jsonb->'provider',jsonb_build_object('enabled',true,'configured',true,'effectMode','ACTIVE',
 'defaultAgentId','f2300000-0000-4000-8000-000000000001'),'estado do provedor da empresa');
select extensions.ok(not (current_setting('test.sx_auth')::jsonb::text ~ '52998224725|PA-|clinic.invalid'),'autorização não devolve CPF, código nem base da clínica');
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000003')$q$,
 '42501','Clinical access denied','lead de outra empresa recusado');
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000002','f3000000-0000-4000-8000-000000000003')$q$,
 '42501','Clinical access denied','empresa em que não é membro recusada');
select pg_temp.browser('f0000000-0000-4000-8000-000000000004');
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinical access denied','vendedor recusado');
select pg_temp.browser('f0000000-0000-4000-8000-000000000007');
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinical access denied','c_level de outra empresa recusado');
select pg_temp.browser('f0000000-0000-4000-8000-000000000020');
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinical access denied','o paciente não usa a ação da equipe');
select pg_temp.service();
select extensions.throws_ok($q$select public.eva_clinic_emergency_staff_cancel_authorize('f1000000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinical access denied','a autorização só vale sob o JWT do usuário');

-- ── Navegador não chama as RPCs do service_role ──────────────────────────────────────────
select pg_temp.browser('f0000000-0000-4000-8000-000000000001');
select extensions.throws_ok($q$select pg_temp.target()$q$,'42501','Service role required','navegador não lê o alvo');
select extensions.throws_ok($q$select pg_temp.close(gen_random_uuid(),'X')$q$,'42501','Service role required','navegador não fecha sessão');
select pg_temp.service();

-- ── Alvo ─────────────────────────────────────────────────────────────────────────────────
select set_config('test.sx_paid',pg_temp.mk('f3000000-0000-4000-8000-000000000001','PAID','f9000000-0000-4000-8000-000000000001','PA-STAFF-1')::text,true);
select extensions.throws_ok($q$select pg_temp.target('f0000000-0000-4000-8000-000000000004')$q$,'42501','Clinical access denied','vendedor não lê o alvo');
select extensions.throws_ok($q$select pg_temp.target('f0000000-0000-4000-8000-000000000007')$q$,'42501','Clinical access denied','c_level de outra empresa não lê o alvo');
select extensions.throws_ok($q$select pg_temp.target(p_client=>'f3000000-0000-4000-8000-000000000003')$q$,'42501','Clinical access denied','lead de outra empresa não é alvo');
select extensions.throws_ok($q$select pg_temp.target(p_product=>'f2000000-0000-4000-8000-000000000002')$q$,'42501','Clinical access denied','produto que não é MobiMedical recusado');
select extensions.is(pg_temp.target()->>'reason','feature_disabled','flag desligada: motivo feature_disabled');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values ('f1000000-0000-4000-8000-000000000001','eva.clinic_patient_cancel_pa',true);
select extensions.is(pg_temp.target()->>'reason','feature_disabled','a flag do paciente não liga a ação da equipe');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values ('f1000000-0000-4000-8000-000000000001','eva.clinic_staff_cancel_pa',true);
select extensions.is(pg_temp.target()#>>'{target,attemptId}',current_setting('test.sx_paid'),'alvo é a sessão aberta do cliente');
select extensions.is(pg_temp.target()#>>'{target,consultationCode}','PA-STAFF-1','o código vem da sessão da Eva');
select extensions.is(pg_temp.target()#>>'{target,accessKind}','PAID','com o tipo de acesso');
select extensions.ok(not (pg_temp.target()->'target' ? 'magicLink'),'o link da consulta nunca sai daqui');
select extensions.is(pg_temp.target('f0000000-0000-4000-8000-000000000011')#>>'{target,attemptId}',current_setting('test.sx_paid'),'o dono vê o mesmo alvo');
select extensions.is(pg_temp.target(p_client=>'f3000000-0000-4000-8000-000000000002')->>'reason','no_open_session','sem sessão aberta: no_open_session');
-- A ação do paciente continua recusando a equipe.
select extensions.throws_ok($q$select public.eva_clinic_emergency_session_cancel_target('f0000000-0000-4000-8000-000000000001','f1000000-0000-4000-8000-000000000001',
 current_setting('test.sx_product')::uuid,'f3000000-0000-4000-8000-000000000001')$q$,'42501','Clinical access denied','a equipe continua sem a ação do paciente');

-- ── Fechamento: recusas não mexem em nada ────────────────────────────────────────────────
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1','curto')$q$,'22023','clinic_emergency_cancel_invalid','motivo curto recusado');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1','   curto    ')$q$,'22023','clinic_emergency_cancel_invalid','espaços não contam no motivo');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',repeat('x',301))$q$,'22023','clinic_emergency_cancel_invalid','motivo longo recusado');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',null)$q$,'22023','clinic_emergency_cancel_invalid','motivo nulo recusado');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',p_status=>'FINISHED')$q$,'22023','clinic_emergency_cancel_invalid','FINISHED não passa por aqui');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',p_actor=>'f0000000-0000-4000-8000-000000000004')$q$,'42501','Clinical access denied','vendedor não encerra');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',p_actor=>'f0000000-0000-4000-8000-000000000006')$q$,'42501','Clinical access denied','supervisor com deny não encerra');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',p_actor=>'f0000000-0000-4000-8000-000000000007')$q$,'42501','Clinical access denied','c_level de outra empresa não encerra a sessão de A');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',p_actor=>'f0000000-0000-4000-8000-000000000020')$q$,'42501','Clinical access denied','o paciente não usa o fechamento da equipe');
select extensions.throws_ok($q$select pg_temp.close(gen_random_uuid(),'PA-STAFF-1')$q$,'42501','Clinical access denied','sessão inexistente recusada');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_paid')::uuid,'OUTRO-CODIGO')$q$,'23505','clinical_terminal_code_conflict','código diferente do da sessão recusado');
select extensions.is(pg_temp.st(current_setting('test.sx_paid')::uuid),'ACTIVE','recusas não mexem na sessão');
select extensions.is(pg_temp.uses(),0,'recusas não mexem no crédito');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_staff_cancel_reasons),0,'recusas não gravam motivo');

-- ── Abandono confirmado pela clínica, pedido pela equipe ────────────────────────────────
select set_config('test.sx_closed',pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1','  Paciente pediu para sair da fila  ')::text,true);
select extensions.is(current_setting('test.sx_closed')::jsonb->>'status','CANCELED','sessão encerrada como CANCELED');
select extensions.is(current_setting('test.sx_closed')::jsonb->>'alreadyClosed','false','primeira chamada fecha');
select extensions.is(current_setting('test.sx_closed')::jsonb->>'usageRestored','true','uso PAID reservado devolvido');
select extensions.is(current_setting('test.sx_closed')::jsonb->>'newVisitAvailable','true','novo atendimento disponível');
select extensions.is(pg_temp.st(current_setting('test.sx_paid')::uuid),'CANCELED','status CANCELED');
select extensions.is(pg_temp.uses(),1,'o crédito volta para 1');
select extensions.is(pg_temp.events(current_setting('test.sx_paid')::uuid,'patient.clinic.consultation.terminal'),1,'evento terminal canônico gravado uma vez');
select extensions.is(pg_temp.events(current_setting('test.sx_paid')::uuid,'clinic.emergency_session.cancelled_by_staff'),1,'auditoria do encerramento pela equipe');
select extensions.is(pg_temp.events(current_setting('test.sx_paid')::uuid,'clinic.emergency_session.cancelled_by_patient'),0,'sem evento de paciente');
select extensions.ok((select e.causation_id=r.command_id and e.actor_user_id='f0000000-0000-4000-8000-000000000001'::uuid and e.reason_code='CLINIC_OPERATION'
  and e.empresa_id='f1000000-0000-4000-8000-000000000001'::uuid
 from public.eva_event_ledger e join private.eva_clinic_consultation_terminal_receipts r on r.attempt_id=e.aggregate_id
 where e.aggregate_id=current_setting('test.sx_paid')::uuid and e.event_type='clinic.emergency_session.cancelled_by_staff'),'auditoria ligada ao comando terminal e ao usuário da equipe');
select extensions.is((select e.payload from public.eva_event_ledger e
 where e.aggregate_id=current_setting('test.sx_paid')::uuid and e.event_type='clinic.emergency_session.cancelled_by_staff'),
 jsonb_build_object('attemptId',current_setting('test.sx_paid')::uuid,'accessKind','PAID','actorKind','STAFF','actorAuthority','C_LEVEL',
  'capability','clinic.pa.cancel','reasonLength',32,'providerStatus','ABANDONED','providerCanceled',true,'usageRestored',true,
  'newVisitAvailable',true,'replayed',false),'auditoria exata: autoridade, capacidade e tamanho do motivo');
select extensions.ok((select not (e.payload::text ~ '52998224725|PA-STAFF|patient-login|Paciente pediu')
 from public.eva_event_ledger e where e.aggregate_id=current_setting('test.sx_paid')::uuid and e.event_type='clinic.emergency_session.cancelled_by_staff'),
 'auditoria sem CPF, código, link nem texto do motivo');
select extensions.is((select reason from private.eva_clinic_emergency_staff_cancel_reasons where attempt_id=current_setting('test.sx_paid')::uuid),
 'Paciente pediu para sair da fila','o motivo fica guardado sem os espaços das pontas');
select extensions.is((select actor_user_id from private.eva_clinic_emergency_staff_cancel_reasons where attempt_id=current_setting('test.sx_paid')::uuid),
 'f0000000-0000-4000-8000-000000000001'::uuid,'com o usuário da equipe');

-- Clique duplo, outra aba ou outra pessoa da equipe: só confirma, sem gravar nem devolver de novo.
select extensions.is(pg_temp.close(current_setting('test.sx_paid')::uuid,'PA-STAFF-1',p_actor=>'f0000000-0000-4000-8000-000000000002',p_canceled=>false)->>'alreadyClosed','true','segunda chamada encontra a sessão fechada');
select extensions.is(pg_temp.uses(),1,'sem devolução em dobro');
select extensions.is(pg_temp.events(current_setting('test.sx_paid')::uuid,'clinic.emergency_session.cancelled_by_staff'),1,'sem auditoria em dobro');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_staff_cancel_reasons),1,'sem motivo em dobro');
select extensions.is(pg_temp.target()->>'reason','no_open_session','depois de encerrar não há sessão aberta');

-- O motivo não é lido pela API.
select pg_temp.browser('f0000000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.throws_ok($q$select reason from private.eva_clinic_emergency_staff_cancel_reasons$q$,'42501',null,'authenticated não lê o motivo');
reset role;
select pg_temp.service();

-- ── Consulta grátis 207 antiga (TRIAL): nunca é alvo nem é fechada pela equipe ────────────
select set_config('test.sx_trial',pg_temp.mk('f3000000-0000-4000-8000-000000000002','TRIAL',null,'PA-STAFF-TRIAL')::text,true);
select extensions.is(pg_temp.target(p_client=>'f3000000-0000-4000-8000-000000000002')->>'reason','trial_not_cancelable','consulta grátis 207 não é alvo');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.sx_trial')::uuid,'PA-STAFF-TRIAL',p_hash=>repeat('c',64))$q$,'22023','clinic_emergency_cancel_trial_refused','chamada direta para a consulta grátis é recusada');
select extensions.is(pg_temp.st(current_setting('test.sx_trial')::uuid),'ACTIVE','consulta grátis continua aberta');

-- Flag desligada de novo: sem alvo.
update private.eva_feature_flag_overrides set enabled=false where empresa_id='f1000000-0000-4000-8000-000000000001' and flag_key='eva.clinic_staff_cancel_pa';
select extensions.is(pg_temp.target(p_client=>'f3000000-0000-4000-8000-000000000002')->>'reason','feature_disabled','desligar a flag tira o alvo na hora');

select * from extensions.finish();
rollback;
