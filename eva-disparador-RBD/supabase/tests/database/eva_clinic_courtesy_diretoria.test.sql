-- Synthetic database contract only: no patient, provider, or production data.
-- Cortesia como plano da Diretoria (20261026200100): só a Diretoria liga e desliga, uma
-- cortesia ATIVA por vez, idempotente, motivo e autor no eva_event_ledger, pagante e
-- contrato próprio intocados, fila EVA -> LSX só para o importado ainda não carimbado, e a
-- importação só marca ELIGIBLE.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Contract ─────────────────────────────────────────────────────────────────────────────
select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""'])
  from pg_proc p where p.oid in ('public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer)'::regprocedure,
    'public.eva_clinic_courtesy_imported(uuid)'::regprocedure,'public.eva_clinic_courtesy_lsx_claim(uuid,uuid,integer)'::regprocedure,
    'public.eva_clinic_courtesy_lsx_finish(uuid,uuid,text,text)'::regprocedure)),'RPCs are definers with an empty search_path');
select ok(has_function_privilege('authenticated','public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer)','execute')
  and not has_function_privilege('anon','public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer)','execute')
  and not has_function_privilege('service_role','public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer)','execute')
  and has_function_privilege('authenticated','public.eva_clinic_courtesy_imported(uuid)','execute')
  and not has_function_privilege('anon','public.eva_clinic_courtesy_imported(uuid)','execute'),
  'only signed-in users reach the Diretoria RPCs (authorized inside)');
select ok(has_function_privilege('service_role','public.eva_clinic_courtesy_lsx_claim(uuid,uuid,integer)','execute')
  and not has_function_privilege('authenticated','public.eva_clinic_courtesy_lsx_claim(uuid,uuid,integer)','execute')
  and has_function_privilege('service_role','public.eva_clinic_courtesy_lsx_finish(uuid,uuid,text,text)','execute')
  and not has_function_privilege('authenticated','public.eva_clinic_courtesy_lsx_finish(uuid,uuid,text,text)','execute'),
  'only the worker claims and finishes LSX jobs');
select ok((select relrowsecurity from pg_class where oid='private.eva_clinic_courtesy_lsx_jobs'::regclass)
  and not has_table_privilege('authenticated','private.eva_clinic_courtesy_lsx_jobs','select')
  and not has_table_privilege('service_role','private.eva_clinic_courtesy_lsx_jobs','select'),'the LSX queue is private');
select is((select count(*)::integer from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname='eva_clinic_courtesy_diretoria_patch'),0,'the patch helper is removed');

-- ── Fixture: Diretoria, seller, paying staff, a client, a draft client, an LSX import ─────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('cf010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.diretoria@example.invalid',now(),now()),
 ('cf010000-0000-4000-8000-000000000002','authenticated','authenticated','staff.diretoria@example.invalid',now(),now()),
 ('cf010000-0000-4000-8000-000000000003','authenticated','authenticated','seller.diretoria@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('cf010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('cf010000-0000-4000-8000-000000000002','Synthetic staff',true),
 ('cf010000-0000-4000-8000-000000000003','Synthetic seller',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('cf010000-0000-4000-8000-000000000001','c_level'),('cf010000-0000-4000-8000-000000000002','c_level'),
 ('cf010000-0000-4000-8000-000000000003','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'cf010000-0000-4000-8000-000000000001','cf010000-0000-4000-8000-000000000001','Synthetic courtesy certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('cf010000-0000-4000-8000-000000000001','Synthetic owner','owner.diretoria@example.invalid',null,null,'c_level','active','supabase'),
 ('cf010000-0000-4000-8000-000000000002','Synthetic staff','staff.diretoria@example.invalid','5511999005002','11144477735','c_level','active','supabase'),
 ('cf010000-0000-4000-8000-000000000003','Synthetic seller','seller.diretoria@example.invalid','5511999005003',null,'seller','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('cf020000-0000-4000-8000-000000000001','Courtesy Diretoria','courtesy-diretoria',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('cf020000-0000-4000-8000-000000000001','cf010000-0000-4000-8000-000000000001','admin',true),
 ('cf020000-0000-4000-8000-000000000001','cf010000-0000-4000-8000-000000000002','admin',true),
 ('cf020000-0000-4000-8000-000000000001','cf010000-0000-4000-8000-000000000003','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id) values ('cf040000-0000-4000-8000-000000000001','Synthetic Diretoria','cf010000-0000-4000-8000-000000000001','cf020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('cf050000-0000-4000-8000-000000000001','cf040000-0000-4000-8000-000000000001','Synthetic','cf020000-0000-4000-8000-000000000001');
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
 values ('cf030000-0000-4000-8000-000000000001','cf010000-0000-4000-8000-000000000001','cf020000-0000-4000-8000-000000000001',
  'Synthetic clinic agent','receptive','active',true,'cf040000-0000-4000-8000-000000000001','cf050000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('cf020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','cf030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('cf060000-0000-4000-8000-000000000001','cf020000-0000-4000-8000-000000000001','cf040000-0000-4000-8000-000000000001','cf050000-0000-4000-8000-000000000001','Synthetic client','5511999005001'),
 ('cf060000-0000-4000-8000-000000000002','cf020000-0000-4000-8000-000000000001','cf040000-0000-4000-8000-000000000001','cf050000-0000-4000-8000-000000000001','Synthetic staff','5511999005002'),
 ('cf060000-0000-4000-8000-000000000003','cf020000-0000-4000-8000-000000000001','cf040000-0000-4000-8000-000000000001','cf050000-0000-4000-8000-000000000001','Synthetic draft','5511999005003');

-- Catalog binds LSX Individual 203 (as in the courtesy safety test).
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('cf020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'cf010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('cf020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('cf070000-0000-4000-8000-000000000001','cf020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'courtesy-diretoria-fixture','pa_individual');

create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end; $$;
create function pg_temp.state(p_client uuid) returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state('cf020000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),p_client) $$;
create function pg_temp.evidence(p_client uuid) returns integer language sql as $$
  select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('cf020000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),p_client) $$;
create function pg_temp.claim() returns jsonb language sql as $$
  select public.eva_clinic_courtesy_lsx_claim('cf020000-0000-4000-8000-000000000001',(select id from public.eva_products where code='MOBIMEDICAL'),10) $$;

select pg_temp.as_service();
select is(public.eva_finance_approve_patient_plan_offer('cf020000-0000-4000-8000-000000000001','cf010000-0000-4000-8000-000000000001',
  'cf070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','courtesy-diretoria-individual',
  now()-interval '1 day',now()+interval '1 year','courtesy-diretoria-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');

-- An LSX import (flag on for the import only): the patient is only ELIGIBLE.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values('cf020000-0000-4000-8000-000000000001','eva.clinic_lsx_import',true);
select set_config('test.run',public.eva_clinic_lsx_import_run_start('cf020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'APPLY',0)::text,true);
select is(public.eva_clinic_lsx_import_apply_page((current_setting('test.run')::jsonb->>'runId')::uuid,1,'[
 {"providerPatientId":"301","cpf":"529.982.247-25","name":"Paciente Importado","phone":"(41) 98888-6666","providerStatus":"ACTIVE","planId":"0","isHolder":true}]'::jsonb,null,1)#>>'{counters,NEW}',
 '1','the LSX patient is imported');
select set_config('test.imported',(select client_id::text from private.eva_clinic_lsx_import_patients where provider_patient_id='301'),true);
select is((select courtesy_status from private.eva_clinic_lsx_import_patients where provider_patient_id='301'),'ELIGIBLE',
  'the import marks a courtesy candidate eligible');
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id=current_setting('test.imported')::uuid),0,
  'and grants nothing');
select is(jsonb_array_length(public.eva_clinic_lsx_import_courtesy_claim('cf020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,25)->'records'),
  0,'the import courtesy queue stays empty');

-- The paying staff user (staff courtesy) and a client with a draft contract.
select pg_temp.as_user('cf010000-0000-4000-8000-000000000001');
set local role authenticated;
select is(public.eva_collaborator_benefit_grant('cf020000-0000-4000-8000-000000000001','cf010000-0000-4000-8000-000000000002',
  'Cortesia — equipe interna de teste')->>'status','GRANTED','the paying user is set up');
reset role;
create temp table payer_before as select pg_temp.state('cf060000-0000-4000-8000-000000000002') as s;
select is((select s->>'financialStatus' from payer_before),'PAGANTE','the paying user is PAGANTE');
set local session_replication_role = replica;
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id)
  values('cf080000-0000-4000-8000-000000000001','cf020000-0000-4000-8000-000000000001','person','Synthetic draft','courtesy-diretoria-fixture','customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,
  commercial_snapshot,created_at,legacy_source,legacy_id)
values('cf090000-0000-4000-8000-000000000001','cf020000-0000-4000-8000-000000000001','cf080000-0000-4000-8000-000000000001',
  'cf060000-0000-4000-8000-000000000003','DIRETORIA-A','draft',3990,
  jsonb_build_object('patientPlan',jsonb_build_object('planCode','INDIVIDUAL','totalLives',1),
    'offer',jsonb_build_object('sale_product_id',current_setting('test.product')::uuid)),now()-interval '2 days','courtesy-diretoria-fixture','A');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
  values(gen_random_uuid(),'cf020000-0000-4000-8000-000000000001','cf090000-0000-4000-8000-000000000001',1,current_date+3,3990,'pending',
    'courtesy-diretoria-fixture','A');
set local session_replication_role = origin;
select is(pg_temp.state('cf060000-0000-4000-8000-000000000003')->>'financialStatus','PENDENTE','the draft client is PENDENTE');

-- ── Only the Diretoria ───────────────────────────────────────────────────────────────────
select pg_temp.as_user('cf010000-0000-4000-8000-000000000003');
set local role authenticated;
select throws_ok($$select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array['cf060000-0000-4000-8000-000000000001']::uuid[],true,'Vendedor tentando')$$,'42501','patient_principal_access_denied',
  'a seller cannot grant a courtesy');
select is(public.eva_clinic_courtesy_imported('cf020000-0000-4000-8000-000000000001')->>'allowed','false',
  'a seller does not see the imported list');
reset role;

select pg_temp.as_user('cf010000-0000-4000-8000-000000000001');
set local role authenticated;
select throws_ok($$select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array['cf060000-0000-4000-8000-000000000001']::uuid[],true,'Diretoria autorizou')$$,'42501','clinic_courtesy_disabled',
  'flag off: no grant');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values('cf020000-0000-4000-8000-000000000001','eva.clinic_courtesy',true);
set local role authenticated;
select throws_ok($$select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array['cf060000-0000-4000-8000-000000000001']::uuid[],true,'Diretoria autorizou',0)$$,'22023','clinic_courtesy_days_invalid',
  'the term is 1 to 365 days');
select throws_ok($$select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array['cf060000-0000-4000-8000-000000000001']::uuid[],true,' ')$$,'22023','clinic_courtesy_reason_required','a reason is required');
select throws_ok($$select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001','{}'::uuid[],true,'Diretoria autorizou')$$,
  '22023','clinic_courtesy_clients_invalid','at least one client');

-- ── Grant: client, imported patient, payer, draft, other company's id ────────────────────
create temp table grant1 as select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array['cf060000-0000-4000-8000-000000000001','cf060000-0000-4000-8000-000000000002','cf060000-0000-4000-8000-000000000003',
    current_setting('test.imported'),'cf060000-0000-4000-8000-0000000000ff']::uuid[],true,'Diretoria autorizou',10) as r;
reset role;
create function pg_temp.result(p_client text) returns jsonb language sql as $$
  select x from grant1, jsonb_array_elements(grant1.r->'results') x where x->>'clientId'=p_client $$;
select is(pg_temp.result('cf060000-0000-4000-8000-000000000001')->>'outcome','GRANTED','the client gets the courtesy');
select is(pg_temp.result('cf060000-0000-4000-8000-000000000001')->>'lsx','NO_BINDING','not in LSX yet: activates on the first PA');
select is(pg_temp.result(current_setting('test.imported'))->>'outcome','GRANTED','the imported patient gets the courtesy');
select is(pg_temp.result(current_setting('test.imported'))->>'lsx','QUEUED','and goes to the LSX queue at once');
select is(pg_temp.result('cf060000-0000-4000-8000-000000000002')->>'skipReason','ALREADY_PAGANTE','the payer is skipped');
select is(pg_temp.result('cf060000-0000-4000-8000-000000000003')->>'skipReason','ALREADY_PENDING_CONTRACT','an own contract is skipped');
select is(pg_temp.result('cf060000-0000-4000-8000-0000000000ff')->>'outcome','NOT_FOUND','an unknown client is reported');
select is((select (r->>'lsxQueued')::integer from grant1),1,'one LSX job');
select ok((select granted_via='CLEVEL' and granted_by_user_id='cf010000-0000-4000-8000-000000000001' and status='ATIVA'
    and ends_at=private.eva_clinic_courtesy_end_from_today(10)
  from private.eva_clinic_courtesies where client_id=current_setting('test.imported')::uuid),'granted by the Diretoria for the chosen term');
select is((select count(*)::integer from public.eva_event_ledger e join public.eva_commands c on c.id=e.causation_id
  where c.command_type='patient.clinic_courtesy.change' and c.payload->>'clientId'=current_setting('test.imported')
    and e.actor_user_id='cf010000-0000-4000-8000-000000000001' and e.payload#>>'{result,reason}'='Diretoria autorizou'
    and e.payload#>>'{result,action}'='grant'),1,'who, when and why are in the event ledger');
select is(pg_temp.state(current_setting('test.imported')::uuid)->>'billingMode','COURTESY','the imported patient is on the courtesy plan');
select is(pg_temp.state(current_setting('test.imported')::uuid)->>'financialStatus','PAGANTE','and may consult');
select is(pg_temp.evidence(current_setting('test.imported')::uuid),1,'the PA is open');
select is(pg_temp.state('cf060000-0000-4000-8000-000000000002'),(select s from payer_before),'the payer is untouched');
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id in
  ('cf060000-0000-4000-8000-000000000002','cf060000-0000-4000-8000-000000000003')),0,'payer and draft get no courtesy row');

-- Idempotent.
select pg_temp.as_user('cf010000-0000-4000-8000-000000000001');
set local role authenticated;
select is(public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',array[current_setting('test.imported')]::uuid[],
  true,'Diretoria autorizou de novo')#>>'{results,0,outcome}','EXISTING','granting twice changes nothing');
reset role;
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id=current_setting('test.imported')::uuid),1,'still one courtesy');
select is((select count(*)::integer from private.eva_clinic_courtesy_lsx_jobs where client_id=current_setting('test.imported')::uuid
  and status in ('READY','CLAIMED')),1,'still one open LSX job');

-- ── LSX worker ───────────────────────────────────────────────────────────────────────────
select pg_temp.as_service();
create temp table claim1 as select pg_temp.claim() as r;
select is((select jsonb_array_length(r->'records') from claim1),1,'the worker claims the imported patient');
select ok((select r#>>'{records,0,providerPatientId}'='301' and r#>>'{records,0,active}'='true'
    and r#>>'{records,0,providerPlanId}'='203' and r#>>'{records,0,cpfSha256}'=encode(extensions.digest('52998224725','sha256'),'hex')
    and (r#>>'{records,0,coverageUntil}')::timestamptz=private.eva_clinic_courtesy_end_from_today(10)
    and r->>'providerBaseUrl'='https://clinic.invalid' from claim1),'with the LSX id, the CPF hash only and the courtesy plan');
select is(jsonb_array_length(pg_temp.claim()->'records'),0,'a claimed job is not claimed twice');
select is(public.eva_clinic_courtesy_lsx_finish((select (r#>>'{records,0,jobId}')::uuid from claim1),gen_random_uuid(),'VERIFIED','updated')->>'replayed',
  'true','a stale lease changes nothing');
select is(public.eva_clinic_courtesy_lsx_finish((select (r#>>'{records,0,jobId}')::uuid from claim1),(select (r#>>'{records,0,leaseId}')::uuid from claim1),
  'VERIFIED','updated')->>'status','VERIFIED','the worker confirms LSX');
select is((select count(*)::integer from public.eva_event_ledger where event_type='patient.clinic.courtesy.lsx.verified'
  and payload->>'clientId'=current_setting('test.imported') and actor_user_id='cf010000-0000-4000-8000-000000000001'),1,
  'the LSX result is in the event ledger');

-- ── Revoke ───────────────────────────────────────────────────────────────────────────────
select pg_temp.as_user('cf010000-0000-4000-8000-000000000001');
set local role authenticated;
select throws_ok($$select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array[current_setting('test.imported'),'cf060000-0000-4000-8000-000000000002']::uuid[],false,'Revogar em lote')$$,
  '22023','clinic_courtesy_batch_revoke_forbidden','nobody revokes in batch');
create temp table revoke1 as select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array[current_setting('test.imported')]::uuid[],false,'Diretoria desligou') as r;
create temp table revoke_payer as select public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',
  array['cf060000-0000-4000-8000-000000000002']::uuid[],false,'Diretoria desligou') as r;
reset role;
select is((select x->>'outcome' from revoke1, jsonb_array_elements(r->'results') x where x->>'clientId'=current_setting('test.imported')),
  'REVOKED','the Diretoria turns the courtesy off');
select is((select x->>'lsx' from revoke1, jsonb_array_elements(r->'results') x where x->>'clientId'=current_setting('test.imported')),
  'QUEUED','and LSX is inactivated at once');
select is((select x->>'lsx' from revoke_payer, jsonb_array_elements(r->'results') x where x->>'clientId'='cf060000-0000-4000-8000-000000000002'),
  'NOT_GOVERNED','the payer is never sent to LSX');
select is(pg_temp.state(current_setting('test.imported')::uuid)->>'financialStatus','CANCELADO','access is cut');
select is(pg_temp.evidence(current_setting('test.imported')::uuid),0,'the PA is closed');
select is(pg_temp.state('cf060000-0000-4000-8000-000000000002'),(select s from payer_before),'the payer is still untouched');
select is((select count(*)::integer from public.eva_event_ledger e join public.eva_commands c on c.id=e.causation_id
  where c.command_type='patient.clinic_courtesy.change' and c.payload->>'clientId'=current_setting('test.imported')
    and e.payload#>>'{result,reason}'='Diretoria desligou' and e.actor_user_id='cf010000-0000-4000-8000-000000000001'),1,
  'the revocation reason is in the event ledger');
select ok((select count(*)=1 from public.eva_event_ledger where event_type='courtesy.granted' and aggregate_type='client'
    and aggregate_id=current_setting('test.imported')::uuid
    and payload->>'source'='diretoria' and payload->>'actor'='cf010000-0000-4000-8000-000000000001' and not payload ? 'reason')
  and (select count(*)=1 from public.eva_event_ledger where event_type='courtesy.revoked' and aggregate_type='client'
    and aggregate_id=current_setting('test.imported')::uuid),
  'canonical courtesy.granted and courtesy.revoked on the client, without free text');
-- Since 20261026310000 the lead starts as OPORTUNIDADE, so the grant also records OPORTUNIDADE>CORTESIA.
select is((select count(*)::integer from public.eva_event_ledger
  where event_type='status.changed' and aggregate_id=current_setting('test.imported')::uuid
    and payload->>'status_before'='CORTESIA' and payload->>'status_after'='OPORTUNIDADE'),1,
  'a revoked courtesy without payment is an opportunity, never CANCELADO');
select ok(not exists(select 1 from public.eva_event_ledger where event_type='status.changed'
  and aggregate_id=current_setting('test.imported')::uuid and payload->>'status_after'='CANCELADO'),
  'no status change to CANCELADO');
select ok((select s.causation_id=r.id from public.eva_event_ledger s, public.eva_event_ledger r
  where s.event_type='status.changed' and s.payload->>'status_after'='OPORTUNIDADE' and s.aggregate_id=current_setting('test.imported')::uuid
    and r.event_type='courtesy.revoked' and r.aggregate_id=s.aggregate_id),'status.changed points at the revocation');
select is((select status from public.eva_client_status('cf020000-0000-4000-8000-000000000001',array[current_setting('test.imported')]::uuid[])),
  'OPORTUNIDADE','the single status function agrees');
select pg_temp.as_service();
create temp table claim2 as select pg_temp.claim() as r;
select ok((select r#>>'{records,0,active}'='false' and r#>'{records,0,providerPlanId}'='null'::jsonb and r#>'{records,0,coverageUntil}'='null'::jsonb
  from claim2),'the worker inactivates without a plan');
select is(public.eva_clinic_courtesy_lsx_finish((select (r#>>'{records,0,jobId}')::uuid from claim2),(select (r#>>'{records,0,leaseId}')::uuid from claim2),
  'RETRY','lsx_unavailable')->>'status','READY','an LSX failure is retried');
select is(jsonb_array_length(pg_temp.claim()->'records'),0,'after a wait');

select pg_temp.as_user('cf010000-0000-4000-8000-000000000001');
set local role authenticated;
select is(public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',array[current_setting('test.imported')]::uuid[],
  false,'Diretoria desligou de novo')#>>'{results,0,outcome}','ALREADY_OFF','turning off twice changes nothing');

-- ── Grant again: a new courtesy, one ATIVA at a time ─────────────────────────────────────
select is(public.eva_clinic_courtesy_set('cf020000-0000-4000-8000-000000000001',array[current_setting('test.imported')]::uuid[],
  true,'Diretoria religou')#>>'{results,0,outcome}','GRANTED','the Diretoria can turn it on again');
select is(jsonb_array_length(public.eva_clinic_courtesy_list('cf020000-0000-4000-8000-000000000001',
  array[current_setting('test.imported')]::uuid[])->'clients'),1,'the list shows one row per client');
select is(public.eva_clinic_courtesy_list('cf020000-0000-4000-8000-000000000001',
  array[current_setting('test.imported')]::uuid[])#>>'{clients,0,courtesy,status}','ATIVA','with the current courtesy');
select is((select string_agg(x->>'action',',' order by ord) from jsonb_array_elements(public.eva_clinic_courtesy_client(
  'cf020000-0000-4000-8000-000000000001',current_setting('test.imported')::uuid)->'history') with ordinality h(x,ord)),
  'GRANT,CLOSE,GRANT','the card shows every grant and revocation');
select is(public.eva_clinic_courtesy_imported('cf020000-0000-4000-8000-000000000001')#>>'{clients,0,clientId}',current_setting('test.imported'),
  'the Diretoria sees the imported patients for the batch action');
reset role;
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id=current_setting('test.imported')::uuid),2,'two courtesies');
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id=current_setting('test.imported')::uuid and status='ATIVA'),
  1,'one active');
select is((select count(*)::integer from private.eva_clinic_courtesy_lsx_jobs where client_id=current_setting('test.imported')::uuid
  and status in ('READY','CLAIMED')),1,'the newer state supersedes the pending inactivation');
select throws_ok($$insert into private.eva_clinic_courtesies(empresa_id,product_id,client_id,ends_at,reason,granted_via,grant_command_id)
  select empresa_id,product_id,client_id,ends_at,'Duplicada',granted_via,grant_command_id from private.eva_clinic_courtesies
  where client_id=current_setting('test.imported')::uuid and status='ATIVA'$$,'23505',null,'never two active courtesies');

-- ── Expiry by date: the worker inactivates what it activated ─────────────────────────────
select pg_temp.as_service();
create temp table claim3 as select pg_temp.claim() as r;
select is(public.eva_clinic_courtesy_lsx_finish((select (r#>>'{records,0,jobId}')::uuid from claim3),(select (r#>>'{records,0,leaseId}')::uuid from claim3),
  'VERIFIED','updated')->>'status','VERIFIED','the new courtesy is active in LSX');
update private.eva_clinic_courtesies set ends_at=starts_at where client_id=current_setting('test.imported')::uuid and status='ATIVA';
create temp table claim4 as select pg_temp.claim() as r;
select is((select r#>>'{records,0,active}' from claim4),'false','a courtesy that ran out is inactivated in LSX by the sweep');
select is((select source from private.eva_clinic_courtesy_lsx_jobs where id=(select (r#>>'{records,0,jobId}')::uuid from claim4)),'SWEEP',
  'as a system sweep');

select * from finish();
rollback;
