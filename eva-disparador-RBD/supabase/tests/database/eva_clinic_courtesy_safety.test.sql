-- Synthetic database contract only: no patient, provider, or production data.
-- Cortesia 30 dias, review fixes (20261025220000): a pending own contract is
-- never covered by a courtesy, and turning eva.clinic_courtesy off never ends
-- an active courtesy (so it never inactivates anyone in LSX); the paying user
-- is untouched either way.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select p.prosecdef and p.proconfig=array['search_path=""'] and not has_function_privilege('authenticated',p.oid,'execute')
    and not has_function_privilege('service_role',p.oid,'execute')
  from pg_proc p where p.oid='private.eva_patient_plan_financial_state_before_upgrade(uuid,uuid,uuid)'::regprocedure),
  'the courtesy layer stays a private definer with an empty search_path');
select ok(has_function_privilege('service_role','public.eva_clinic_courtesy_grant(uuid,integer,text)','execute')
  and not has_function_privilege('authenticated','public.eva_clinic_courtesy_grant(uuid,integer,text)','execute')
  and not has_function_privilege('anon','public.eva_clinic_courtesy_grant(uuid,integer,text)','execute'),
  'only the service role grants');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_courtesy'),false,'the flag stays off');

-- Owner (C-Level), a seller, a staff collaborator (the paying user, PAGANTE by the
-- staff courtesy), an imported patient and two patients with a draft contract.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('cd010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.safety@example.invalid',now(),now()),
 ('cd010000-0000-4000-8000-000000000002','authenticated','authenticated','staff.safety@example.invalid',now(),now()),
 ('cd010000-0000-4000-8000-000000000003','authenticated','authenticated','seller.safety@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('cd010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('cd010000-0000-4000-8000-000000000002','Synthetic staff',true),
 ('cd010000-0000-4000-8000-000000000003','Synthetic seller',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('cd010000-0000-4000-8000-000000000001','c_level'),('cd010000-0000-4000-8000-000000000002','c_level'),
 ('cd010000-0000-4000-8000-000000000003','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'cd010000-0000-4000-8000-000000000001','cd010000-0000-4000-8000-000000000001','Synthetic courtesy certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('cd010000-0000-4000-8000-000000000001','Synthetic owner','owner.safety@example.invalid',null,null,'c_level','active','supabase'),
 ('cd010000-0000-4000-8000-000000000002','Synthetic staff','staff.safety@example.invalid','5511999004002','11144477735','c_level','active','supabase'),
 ('cd010000-0000-4000-8000-000000000003','Synthetic seller','seller.safety@example.invalid','5511999004003',null,'seller','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('cd020000-0000-4000-8000-000000000001','Courtesy Safety','courtesy-safety',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('cd020000-0000-4000-8000-000000000001','cd010000-0000-4000-8000-000000000001','admin',true),
 ('cd020000-0000-4000-8000-000000000001','cd010000-0000-4000-8000-000000000002','admin',true),
 ('cd020000-0000-4000-8000-000000000001','cd010000-0000-4000-8000-000000000003','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('cd030000-0000-4000-8000-000000000001','cd010000-0000-4000-8000-000000000001','cd020000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('cd020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','cd030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('cd040000-0000-4000-8000-000000000001','Synthetic Courtesy','cd010000-0000-4000-8000-000000000001','cd020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('cd050000-0000-4000-8000-000000000001','cd040000-0000-4000-8000-000000000001','Synthetic','cd020000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('cd060000-0000-4000-8000-000000000001','cd020000-0000-4000-8000-000000000001','cd040000-0000-4000-8000-000000000001','cd050000-0000-4000-8000-000000000001','Synthetic imported patient','5511999004001'),
 ('cd060000-0000-4000-8000-000000000002','cd020000-0000-4000-8000-000000000001','cd040000-0000-4000-8000-000000000001','cd050000-0000-4000-8000-000000000001','Synthetic staff','5511999004002'),
 ('cd060000-0000-4000-8000-000000000003','cd020000-0000-4000-8000-000000000001','cd040000-0000-4000-8000-000000000001','cd050000-0000-4000-8000-000000000001','Synthetic draft first','5511999004003'),
 ('cd060000-0000-4000-8000-000000000004','cd020000-0000-4000-8000-000000000001','cd040000-0000-4000-8000-000000000001','cd050000-0000-4000-8000-000000000001','Synthetic courtesy first','5511999004004');

-- Catalog binds LSX Individual 203 (as in the collaborator benefit test).
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('cd020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'cd010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('cd020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('cd070000-0000-4000-8000-000000000001','cd020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'courtesy-safety-fixture','pa_individual');
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('cd020000-0000-4000-8000-000000000001','cd010000-0000-4000-8000-000000000001',
  'cd070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','courtesy-safety-individual',
  now()-interval '1 day',now()+interval '1 year','courtesy-safety-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
select set_config('request.jwt.claim.role','',true);

create function pg_temp.state(p_client uuid) returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state('cd020000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),p_client) $$;
create function pg_temp.evidence(p_client uuid) returns integer language sql as $$
  select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('cd020000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),p_client) $$;
create function pg_temp.grant_courtesy(p_client uuid) returns jsonb language plpgsql as $$
begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  return public.eva_clinic_courtesy_grant(p_client,30,'Importação LSX');
end; $$;
-- A draft patient plan contract with its first installment issued and not yet due.
create function pg_temp.draft(p_client uuid,p_suffix text,p_created timestamptz) returns uuid language plpgsql as $$
declare v_customer uuid; v_contract uuid:=gen_random_uuid();
begin
  -- One synthetic finance customer for every draft (unique document per company).
  select id into v_customer from public.eva_finance_customers
    where empresa_id='cd020000-0000-4000-8000-000000000001' and legacy_source='courtesy-safety-fixture';
  if v_customer is null then
    v_customer:=gen_random_uuid();
    insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id)
      values(v_customer,'cd020000-0000-4000-8000-000000000001','person','Synthetic draft','courtesy-safety-fixture','customer');
  end if;
  insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,
    commercial_snapshot,created_at,legacy_source,legacy_id)
  values(v_contract,'cd020000-0000-4000-8000-000000000001',v_customer,p_client,'SAFETY-'||p_suffix,'draft',3990,
    jsonb_build_object('patientPlan',jsonb_build_object('planCode','INDIVIDUAL','totalLives',1),
      'offer',jsonb_build_object('sale_product_id',(select id from public.eva_products where code='MOBIMEDICAL'))),p_created,
    'courtesy-safety-fixture',p_suffix);
  insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
    values(gen_random_uuid(),'cd020000-0000-4000-8000-000000000001',v_contract,1,current_date+3,3990,'pending',
      'courtesy-safety-fixture',p_suffix);
  return v_contract;
end; $$;

-- The paying user (staff courtesy) is PAGANTE.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"cd010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_collaborator_benefit_grant('cd020000-0000-4000-8000-000000000001','cd010000-0000-4000-8000-000000000002',
  'Cortesia — equipe interna de teste')->>'status','GRANTED','the paying user is set up');
reset role;
create temp table payer_before as select pg_temp.state('cd060000-0000-4000-8000-000000000002') as s;
select is((select s->>'financialStatus' from payer_before),'PAGANTE','the paying user is PAGANTE');

-- 1. A client with a pending draft contract gets no courtesy.
set local session_replication_role = replica;
select set_config('test.draft_first',pg_temp.draft('cd060000-0000-4000-8000-000000000003','A',now()-interval '2 days')::text,true);
set local session_replication_role = origin;
select is(pg_temp.state('cd060000-0000-4000-8000-000000000003')->>'financialStatus','PENDENTE','the draft client is PENDENTE');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000003')->>'contractId',current_setting('test.draft_first'),
  'with the draft contract');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('cd020000-0000-4000-8000-000000000001','eva.clinic_courtesy',true);
create temp table draft_grant as select pg_temp.grant_courtesy('cd060000-0000-4000-8000-000000000003') as r;
select is((select r->>'outcome' from draft_grant),'SKIPPED','the grant skips a client with a pending contract');
select is((select r->>'skipReason' from draft_grant),'ALREADY_PENDING_CONTRACT','because of the pending contract');
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id='cd060000-0000-4000-8000-000000000003'),0,
  'no courtesy row');
select is((select count(*)::integer from public.eva_clinic_entitlements where client_id='cd060000-0000-4000-8000-000000000003'),0,
  'no PA entitlement');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000003')->>'contractId',current_setting('test.draft_first'),
  'the draft keeps governing');

-- The paying user is skipped too.
select is(pg_temp.grant_courtesy('cd060000-0000-4000-8000-000000000002')->>'skipReason','ALREADY_PAGANTE','the paying user is skipped');
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id='cd060000-0000-4000-8000-000000000002'),0,
  'and gets no courtesy row');

-- 2. An imported patient without a contract gets the courtesy.
select is(pg_temp.grant_courtesy('cd060000-0000-4000-8000-000000000001')->>'outcome','GRANTED','the imported patient gets the courtesy');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000001')->>'financialStatus','PAGANTE','PAGANTE by the courtesy');
create temp table active_state as select pg_temp.state('cd060000-0000-4000-8000-000000000001') as s;

-- Turning the flag off ends nothing.
update private.eva_feature_flag_overrides set enabled=false
 where empresa_id='cd020000-0000-4000-8000-000000000001' and flag_key='eva.clinic_courtesy';
select is(pg_temp.state('cd060000-0000-4000-8000-000000000001')->>'financialStatus','PAGANTE','flag off: still PAGANTE');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000001')->>'courtesyStatus','ATIVA','flag off: the courtesy is active');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000001')->>'version',(select s->>'version' from active_state),
  'flag off: same version, so the LSX reconciliation has nothing to send');
select is(pg_temp.evidence('cd060000-0000-4000-8000-000000000001'),1,'flag off: the PA stays open');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000002'),(select s from payer_before),'flag off: the paying user is untouched');
select throws_ok($$select pg_temp.grant_courtesy('cd060000-0000-4000-8000-000000000004')$$,'42501','clinic_courtesy_disabled',
  'flag off: no new grant');
select set_config('test.active_courtesy',(select s->>'clinicCourtesyId' from active_state),true);
select set_config('request.jwt.claim.role','',true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"cd010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select throws_ok($q$select public.eva_clinic_courtesy_extend('cd020000-0000-4000-8000-000000000001',
  current_setting('test.active_courtesy')::uuid,5,'Mais cinco dias')$q$,'42501','clinic_courtesy_disabled','flag off: no extension');
reset role;
update private.eva_feature_flag_overrides set enabled=true
 where empresa_id='cd020000-0000-4000-8000-000000000001' and flag_key='eva.clinic_courtesy';
select is(pg_temp.state('cd060000-0000-4000-8000-000000000002'),(select s from payer_before),'flag on: the paying user is untouched');

-- 3. A draft opened during an active courtesy does not cut it short; once the
--    courtesy ends the draft governs and the portal can resume it.
select is(pg_temp.grant_courtesy('cd060000-0000-4000-8000-000000000004')->>'outcome','GRANTED','a second patient gets the courtesy');
set local session_replication_role = replica;
select set_config('test.draft_later',pg_temp.draft('cd060000-0000-4000-8000-000000000004','B',now()+interval '1 minute')::text,true);
set local session_replication_role = origin;
select is(pg_temp.state('cd060000-0000-4000-8000-000000000004')->>'financialStatus','PAGANTE','the courtesy still governs');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000004')->>'billingMode','COURTESY','as a courtesy');
update private.eva_clinic_courtesies set ends_at=starts_at where client_id='cd060000-0000-4000-8000-000000000004';
-- 20261026490100: the Diretoria is alerted before the courtesy can end by date.
select private.eva_clinic_courtesy_expiry_sweep('cd020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid);
select is(pg_temp.state('cd060000-0000-4000-8000-000000000004')->>'contractId',current_setting('test.draft_later'),
  'after the courtesy the draft governs');
select is(pg_temp.state('cd060000-0000-4000-8000-000000000004')->>'financialStatus','PENDENTE','PENDENTE until it is paid');
select is(pg_temp.evidence('cd060000-0000-4000-8000-000000000004'),0,'and the courtesy PA is closed');

-- A courtesy over a draft that predates it (granted before this fix) does not govern.
set local session_replication_role = replica;
select set_config('test.draft_old',pg_temp.draft('cd060000-0000-4000-8000-000000000001','C',now()-interval '1 day')::text,true);
set local session_replication_role = origin;
select is(pg_temp.state('cd060000-0000-4000-8000-000000000001')->>'contractId',current_setting('test.draft_old'),
  'an older draft governs over the courtesy');
select is(pg_temp.evidence('cd060000-0000-4000-8000-000000000001'),0,'and the courtesy gives no PA over it');

select * from finish();
rollback;
