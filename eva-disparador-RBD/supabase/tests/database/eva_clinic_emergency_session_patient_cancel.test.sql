-- 20261031232900: o paciente encerra o próprio pronto atendimento ainda na fila.
-- Dados sintéticos, tudo volta no rollback, sem chamada à clínica. As provas de base
-- (ator do PA, vínculo de login, vínculo de responsável, escopo terminal, CPF do
-- beneficiário e prova de pagamento), cobertas nos testes delas, são trocadas por
-- stubs desta transação; a flag, o recibo terminal, a devolução do uso e o ledger são reais.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- d..01 paciente (titular de d3..01 e responsável por d3..02), d..02 estranho,
-- d..03 responsável por d3..01, d..04 equipe (org.manage, sem vínculo de paciente).
insert into auth.users(id,email) values
 ('d0000000-0000-4000-8000-000000000001','cancel-patient@example.invalid'),
 ('d0000000-0000-4000-8000-000000000002','cancel-stranger@example.invalid'),
 ('d0000000-0000-4000-8000-000000000003','cancel-guardian@example.invalid'),
 ('d0000000-0000-4000-8000-000000000004','cancel-staff@example.invalid');
insert into public.profiles(id,active) values
 ('d0000000-0000-4000-8000-000000000001',true),('d0000000-0000-4000-8000-000000000002',true),
 ('d0000000-0000-4000-8000-000000000003',true),('d0000000-0000-4000-8000-000000000004',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('d1000000-0000-4000-8000-000000000001','Cancel PA fixture','cancel-pa-fixture',true);
insert into public.eva_products(id,code,name,status) values ('d2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.cx_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id) values ('d2100000-0000-4000-8000-000000000001','Cancel PA pipeline','d0000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('d2200000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','Patients','d1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('d3000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','d2200000-0000-4000-8000-000000000001','Synthetic paid patient'),
 ('d3000000-0000-4000-8000-000000000002','d1000000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','d2200000-0000-4000-8000-000000000001','Synthetic trial dependent'),
 ('d3000000-0000-4000-8000-000000000003','d1000000-0000-4000-8000-000000000001','d2100000-0000-4000-8000-000000000001','d2200000-0000-4000-8000-000000000001','Synthetic guardian');
insert into public.crm_empresa_members (empresa_id,user_id,role) values
 ('d1000000-0000-4000-8000-000000000001','d0000000-0000-4000-8000-000000000001','operator')
 on conflict (empresa_id,user_id) do update set active=true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
values ('d2300000-0000-4000-8000-000000000001','d0000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001','Synthetic clinical provider','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
values ('d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,'MOBIMEDICAL',true,'ACTIVE','d2300000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_from,valid_until,source_ref) values
 ('d9000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,'d3000000-0000-4000-8000-000000000001','PA','ACTIVE',0,now()-interval '1 day',now()+interval '1 month','cancel-pa-counted'),
 ('d9000000-0000-4000-8000-000000000002','d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,'d3000000-0000-4000-8000-000000000001','PA','ACTIVE',null,now()-interval '1 day',now()+interval '1 month','cancel-pa-unlimited');

-- Stubs desta transação (mesmos nomes, parâmetros e defaults).
create schema cx_test;
create table cx_test.flags(name text primary key);
create table cx_test.links(user_id uuid primary key,client_id uuid not null);
create table cx_test.guardians(responsible uuid,beneficiary uuid);
create table cx_test.proof(id uuid primary key);
insert into cx_test.links values
 ('d0000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000001'),
 ('d0000000-0000-4000-8000-000000000003','d3000000-0000-4000-8000-000000000003');
insert into cx_test.guardians values
 ('d3000000-0000-4000-8000-000000000001','d3000000-0000-4000-8000-000000000002'),
 ('d3000000-0000-4000-8000-000000000003','d3000000-0000-4000-8000-000000000001');
insert into cx_test.proof values ('d9000000-0000-4000-8000-000000000001'),('d9000000-0000-4000-8000-000000000002');
create or replace function private.eva_patient_principal_mutation_allowed(p_user uuid)
returns boolean language sql set search_path='' as $$
 select p_user<>'d0000000-0000-4000-8000-000000000002'::uuid and not exists(select 1 from cx_test.flags where name='principal_off') $$;
-- O ator do PA aceita também a equipe (org.manage), como o real.
create or replace function private.eva_clinic_emergency_actor_allowed(
 p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_actor_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select p_empresa_id='d1000000-0000-4000-8000-000000000001'::uuid and p_actor_user_id in
  ('d0000000-0000-4000-8000-000000000001'::uuid,'d0000000-0000-4000-8000-000000000003'::uuid,'d0000000-0000-4000-8000-000000000004'::uuid) $$;
create or replace function private.eva_current_client_id(p_empresa_id uuid,p_user_id uuid default auth.uid())
returns uuid language sql stable security definer set search_path='' as $$
 select l.client_id from cx_test.links l where l.user_id=p_user_id $$;
create or replace function private.eva_client_relationship_active(
 p_empresa_id uuid,p_product_id uuid,p_responsible_client_id uuid,p_beneficiary_client_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select p_responsible_client_id=p_beneficiary_client_id or exists(select 1 from cx_test.guardians g
  where g.responsible=p_responsible_client_id and g.beneficiary=p_beneficiary_client_id) $$;
create or replace function private.eva_clinic_terminal_scope_ok(s private.eva_clinic_emergency_sessions)
returns boolean language sql stable security definer set search_path='' as $$
 select s.id is not null and not exists(select 1 from cx_test.flags where name='scope_off') $$;
create or replace function private.eva_clinic_document_for_scope(p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns text language sql stable security definer set search_path='' as $$ select '52998224725'::text $$;
create or replace function private.eva_clinic_received_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$ select p.id from cx_test.proof p $$;

create function pg_temp.service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
end; $$;
create function pg_temp.browser() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','d0000000-0000-4000-8000-000000000001',true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claims','{"sub":"d0000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
end; $$;
create function pg_temp.mk(p_client uuid,p_status text,p_kind text,p_entitlement uuid,p_code text) returns uuid language plpgsql as $$
declare v uuid;
begin
 insert into private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind,entitlement_id,consultation_code,magic_link)
 values('d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,p_client,'d0000000-0000-4000-8000-000000000001',gen_random_uuid(),
  p_status,p_kind,p_entitlement,case when p_status='ACTIVE' then p_code end,case when p_status='ACTIVE' then 'https://clinic.invalid/patient-login/x' end)
 returning id into v;
 return v;
end $$;
create function pg_temp.target(p_actor uuid default 'd0000000-0000-4000-8000-000000000001',p_client uuid default 'd3000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select public.eva_clinic_emergency_session_cancel_target(p_actor,'d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,p_client) $$;
create function pg_temp.close(p_attempt uuid,p_code text,p_status text default 'ABANDONED',p_canceled boolean default true,
 p_hash text default repeat('a',64),p_actor uuid default 'd0000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select public.eva_clinic_emergency_session_cancel_close(p_actor,p_attempt,p_code,p_status,p_canceled,p_hash) $$;
create function pg_temp.st(p uuid) returns text language sql as $$ select status from private.eva_clinic_emergency_sessions where id=p $$;
create function pg_temp.uses() returns integer language sql as $$
 select remaining_uses from public.eva_clinic_entitlements where id='d9000000-0000-4000-8000-000000000001' $$;
create function pg_temp.events(p uuid,p_type text) returns integer language sql as $$
 select count(*)::integer from public.eva_event_ledger where aggregate_id=p and event_type=p_type $$;

-- Flag e permissões.
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_patient_cancel_pa'),false,'flag nasce desligada');
select extensions.ok(not has_function_privilege(r,f,'execute'),format('%s não executa %s',r,f))
 from unnest(array['anon','authenticated']) r,
 unnest(array['public.eva_clinic_emergency_session_cancel_target(uuid,uuid,uuid,uuid)',
  'public.eva_clinic_emergency_session_cancel_close(uuid,uuid,text,text,boolean,text)']) f;
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_emergency_cancel_actor_relation(uuid,uuid,uuid,uuid)','execute'),
 format('%s não executa a regra de ator',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok(has_function_privilege('service_role',f,'execute'),format('service_role executa %s',f))
 from unnest(array['public.eva_clinic_emergency_session_cancel_target(uuid,uuid,uuid,uuid)',
  'public.eva_clinic_emergency_session_cancel_close(uuid,uuid,text,text,boolean,text)']) f;
select extensions.ok(p.prosecdef and p.proconfig @> array['search_path=""'],format('%s é DEFINER com search_path vazio',p.proname))
 from pg_proc p where p.oid in ('public.eva_clinic_emergency_session_cancel_target(uuid,uuid,uuid,uuid)'::regprocedure,
  'public.eva_clinic_emergency_session_cancel_close(uuid,uuid,text,text,boolean,text)'::regprocedure,
  'private.eva_clinic_emergency_cancel_actor_relation(uuid,uuid,uuid,uuid)'::regprocedure);

select pg_temp.browser();
select extensions.throws_ok($q$select pg_temp.target()$q$,'42501','Service role required','navegador não lê o alvo');
select extensions.throws_ok($q$select pg_temp.close(gen_random_uuid(),'X')$q$,'42501','Service role required','navegador não fecha sessão');
select pg_temp.service();

-- Ator: só o próprio beneficiário ou o responsável; nunca a equipe nem um estranho.
select extensions.throws_ok($q$select pg_temp.target('d0000000-0000-4000-8000-000000000002')$q$,'42501','Clinical access denied','estranho não lê o alvo');
select extensions.throws_ok($q$select pg_temp.target('d0000000-0000-4000-8000-000000000004')$q$,'42501','Clinical access denied','equipe (org.manage) sem vínculo de paciente não encerra');
select extensions.throws_ok($q$select pg_temp.target(null)$q$,'42501','Clinical access denied','ator nulo recusado');
insert into cx_test.flags values ('principal_off');
select extensions.throws_ok($q$select pg_temp.target()$q$,'42501','Clinical access denied','conta de paciente bloqueada recusada');
delete from cx_test.flags where name='principal_off';
select extensions.is(private.eva_clinic_emergency_cancel_actor_relation('d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,
 'd3000000-0000-4000-8000-000000000001','d0000000-0000-4000-8000-000000000001'),'SELF','o próprio paciente é SELF');
select extensions.is(private.eva_clinic_emergency_cancel_actor_relation('d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,
 'd3000000-0000-4000-8000-000000000001','d0000000-0000-4000-8000-000000000003'),'GUARDIAN','o responsável é GUARDIAN');
select extensions.is(private.eva_clinic_emergency_cancel_actor_relation('d1000000-0000-4000-8000-000000000001',current_setting('test.cx_product')::uuid,
 'd3000000-0000-4000-8000-000000000003','d0000000-0000-4000-8000-000000000001'),null::text,'sem vínculo de responsável não há relação');

-- Flag desligada: nada é alvo, mesmo com sessão aberta.
select set_config('test.cx_paid',pg_temp.mk('d3000000-0000-4000-8000-000000000001','ACTIVE','PAID','d9000000-0000-4000-8000-000000000001','PA-PAID-1')::text,true);
select extensions.is(pg_temp.target()->>'reason','feature_disabled','flag desligada: motivo feature_disabled');
select extensions.is(pg_temp.target()->'target','null'::jsonb,'flag desligada: alvo nulo');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values ('d1000000-0000-4000-8000-000000000001','eva.clinic_patient_cancel_pa',true);

-- Alvo: a sessão aberta do escopo, criada agora.
select extensions.is(pg_temp.target()#>>'{target,attemptId}',current_setting('test.cx_paid'),'alvo é a sessão aberta do escopo');
select extensions.is(pg_temp.target()#>>'{target,consultationCode}','PA-PAID-1','o código vem da sessão da Eva');
select extensions.is(pg_temp.target()#>>'{target,accessKind}','PAID','com o tipo de acesso');
select extensions.is(pg_temp.target()#>>'{target,cpf}','52998224725','o CPF é o do beneficiário');
select extensions.is(pg_temp.target()#>>'{target,providerBaseUrl}','https://clinic.invalid','com a base da clínica configurada');
select extensions.ok(not (pg_temp.target()->'target' ? 'magicLink'),'o link da consulta nunca sai daqui');
select extensions.is(pg_temp.target('d0000000-0000-4000-8000-000000000003')#>>'{target,attemptId}',current_setting('test.cx_paid'),'o responsável vê o mesmo alvo');
insert into cx_test.flags values ('scope_off');
select extensions.is(pg_temp.target()->>'reason','terminal_scope_not_ok','sem prova de escopo terminal não há alvo');
delete from cx_test.flags where name='scope_off';
update public.eva_clinic_product_config set effect_mode='SHADOW' where empresa_id='d1000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.target()->>'reason','provider_config_missing','clínica desligada: sem alvo');
update public.eva_clinic_product_config set effect_mode='ACTIVE' where empresa_id='d1000000-0000-4000-8000-000000000001';

-- Fechamento: entradas inválidas, equipe e estranho são recusados sem mexer em nada.
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1','FINISHED')$q$,'22023','clinic_emergency_cancel_invalid','FINISHED não passa por aqui');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1','ABANDONED',true,'abc')$q$,'22023','clinic_emergency_cancel_invalid','recibo inválido recusado');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1','ABANDONED',null)$q$,'22023','clinic_emergency_cancel_invalid','canceled nulo recusado');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1','ABANDONED',true,repeat('a',64),'d0000000-0000-4000-8000-000000000002')$q$,'42501','Clinical access denied','estranho não encerra a consulta alheia');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1','ABANDONED',true,repeat('a',64),'d0000000-0000-4000-8000-000000000004')$q$,'42501','Clinical access denied','equipe não encerra pela ação do paciente');
select extensions.throws_ok($q$select pg_temp.close(gen_random_uuid(),'PA-PAID-1')$q$,'42501','Clinical access denied','sessão inexistente recusada');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.cx_paid')::uuid,'OUTRO-CODIGO')$q$,'23505','clinical_terminal_code_conflict','código diferente do da sessão recusado');
select extensions.is(pg_temp.st(current_setting('test.cx_paid')::uuid),'ACTIVE','recusas não mexem na sessão');
select extensions.is(pg_temp.uses(),0,'recusas não mexem no crédito');

-- Abandono confirmado pela clínica: mesmo recibo terminal do histórico; o uso pago volta uma vez.
select set_config('test.cx_closed',pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1')::text,true);
select extensions.is(current_setting('test.cx_closed')::jsonb->>'status','CANCELED','sessão encerrada como CANCELED');
select extensions.is(current_setting('test.cx_closed')::jsonb->>'alreadyClosed','false','primeira chamada fecha');
select extensions.is(current_setting('test.cx_closed')::jsonb->>'usageRestored','true','uso PAID reservado devolvido');
select extensions.is(current_setting('test.cx_closed')::jsonb->>'newVisitAvailable','true','direito valendo e com uso: novo atendimento disponível');
select extensions.is(pg_temp.st(current_setting('test.cx_paid')::uuid),'CANCELED','status CANCELED');
select extensions.is((select magic_link from private.eva_clinic_emergency_sessions where id=current_setting('test.cx_paid')::uuid),null::text,'o link antigo é apagado');
select extensions.is(pg_temp.uses(),1,'o crédito volta para 1');
select extensions.ok((select r.status='CANCELED' and r.ended_at is null and r.receipt_hash=repeat('a',64) and r.doctor_cpf_hash is null
 from private.eva_clinic_consultation_terminal_receipts r where r.attempt_id=current_setting('test.cx_paid')::uuid),'recibo terminal CANCELED sem horário de fim nem médico');
select extensions.is(pg_temp.events(current_setting('test.cx_paid')::uuid,'patient.clinic.consultation.terminal'),1,'evento terminal canônico gravado uma vez');
select extensions.is(pg_temp.events('d9000000-0000-4000-8000-000000000001','clinic.entitlement.use_restored'),1,'devolução registrada no ledger');
select extensions.is(pg_temp.events(current_setting('test.cx_paid')::uuid,'clinic.emergency_session.cancelled_by_patient'),1,'auditoria do encerramento pelo paciente');
select extensions.ok((select e.causation_id=r.command_id and e.actor_user_id='d0000000-0000-4000-8000-000000000001'::uuid and e.reason_code='USER_REQUEST'
 from public.eva_event_ledger e join private.eva_clinic_consultation_terminal_receipts r on r.attempt_id=e.aggregate_id
 where e.aggregate_id=current_setting('test.cx_paid')::uuid and e.event_type='clinic.emergency_session.cancelled_by_patient'),'auditoria ligada ao comando terminal e ao paciente');
select extensions.ok((select not (e.payload ?| array['cpf','consultationCode','magicLink','phone','receiptHash'])
  and e.payload->>'providerStatus'='ABANDONED' and e.payload->>'accessKind'='PAID' and e.payload->>'actorRelationship'='SELF'
 from public.eva_event_ledger e where e.aggregate_id=current_setting('test.cx_paid')::uuid and e.event_type='clinic.emergency_session.cancelled_by_patient'),'auditoria com a relação do ator e sem dado pessoal, link ou código');

-- Clique duplo / outra aba: a segunda chamada só confirma, sem gravar nem devolver de novo.
select extensions.is(pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1','ABANDONED',false)->>'alreadyClosed','true','segunda chamada encontra a sessão fechada');
select extensions.is(pg_temp.close(current_setting('test.cx_paid')::uuid,'PA-PAID-1','ABANDONED',false)->>'status','CANCELED','e devolve o status atual');
select extensions.is(pg_temp.uses(),1,'sem devolução em dobro');
select extensions.is(pg_temp.events(current_setting('test.cx_paid')::uuid,'clinic.emergency_session.cancelled_by_patient'),1,'sem auditoria em dobro');
select extensions.is(pg_temp.events(current_setting('test.cx_paid')::uuid,'patient.clinic.consultation.terminal'),1,'sem evento terminal em dobro');
select extensions.is(pg_temp.target()->>'reason','no_open_session','depois de encerrar não há sessão aberta: novo atendimento segue normal');

-- Responsável encerra o PA do beneficiário; a auditoria diz GUARDIAN. Sem prova de pagamento, não promete novo atendimento.
delete from cx_test.proof;
select set_config('test.cx_unlimited',pg_temp.mk('d3000000-0000-4000-8000-000000000001','ACTIVE','PAID','d9000000-0000-4000-8000-000000000002','PA-PAID-2')::text,true);
select set_config('test.cx_guardian',pg_temp.close(current_setting('test.cx_unlimited')::uuid,'PA-PAID-2','CANCELED',false,repeat('b',64),'d0000000-0000-4000-8000-000000000003')::text,true);
select extensions.is(current_setting('test.cx_guardian')::jsonb->>'usageRestored','false','ilimitado: usageRestored falso');
select extensions.is(current_setting('test.cx_guardian')::jsonb->>'newVisitAvailable','false','direito sem prova: não promete novo atendimento');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='d9000000-0000-4000-8000-000000000002'),null::integer,'ilimitado continua ilimitado');
select extensions.is((select payload->>'actorRelationship' from public.eva_event_ledger where aggregate_id=current_setting('test.cx_unlimited')::uuid
 and event_type='clinic.emergency_session.cancelled_by_patient'),'GUARDIAN','auditoria registra o responsável');
insert into cx_test.proof values ('d9000000-0000-4000-8000-000000000001'),('d9000000-0000-4000-8000-000000000002');

-- Sessão já expirada por outra regra: só informa.
select set_config('test.cx_expired',pg_temp.mk('d3000000-0000-4000-8000-000000000001','ACTIVE','PAID','d9000000-0000-4000-8000-000000000001','PA-PAID-3')::text,true);
update private.eva_clinic_emergency_sessions set status='EXPIRED',magic_link=null where id=current_setting('test.cx_expired')::uuid;
select extensions.is(pg_temp.close(current_setting('test.cx_expired')::uuid,'PA-PAID-3')->>'status','EXPIRED','sessão EXPIRED devolve o status atual');
select extensions.is(pg_temp.uses(),1,'sem crédito para sessão já expirada');
select extensions.is(pg_temp.events(current_setting('test.cx_expired')::uuid,'clinic.emergency_session.cancelled_by_patient'),0,'sem auditoria de encerramento que não houve');

-- Consulta grátis 207 antiga (TRIAL): nunca é alvo nem é fechada por aqui (perderia a consulta grátis).
select set_config('test.cx_trial',pg_temp.mk('d3000000-0000-4000-8000-000000000002','ACTIVE','TRIAL',null,'PA-TRIAL-1')::text,true);
select extensions.is(pg_temp.target(p_client=>'d3000000-0000-4000-8000-000000000002')->>'reason','trial_not_cancelable','consulta grátis 207 não é alvo');
select extensions.is(pg_temp.target(p_client=>'d3000000-0000-4000-8000-000000000002')->'target','null'::jsonb,'sem alvo para a consulta grátis');
select extensions.throws_ok($q$select pg_temp.close(current_setting('test.cx_trial')::uuid,'PA-TRIAL-1','ABANDONED',true,repeat('c',64))$q$,'22023','clinic_emergency_cancel_trial_refused','chamada direta para a consulta grátis é recusada');
select extensions.is(pg_temp.st(current_setting('test.cx_trial')::uuid),'ACTIVE','consulta grátis continua aberta');
select extensions.is((select count(*)::integer from private.eva_clinic_consultation_terminal_receipts where attempt_id=current_setting('test.cx_trial')::uuid),0,'nenhum recibo terminal para a consulta grátis');

select * from extensions.finish();
rollback;
