-- Synthetic database contract only: no patient, provider, or production data.
-- A seller proposal accepted in the portal becomes a contract (20261019140200).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(has_function_privilege('authenticated','public.eva_patient_sales_proposal_accept(uuid,text)','execute')
  and not has_function_privilege('anon','public.eva_patient_sales_proposal_accept(uuid,text)','execute')
  and not has_function_privilege('service_role','public.eva_patient_sales_proposal_accept(uuid,text)','execute'),
  'only signed-in patients accept a proposal');
select ok((select prosecdef and proconfig=array['search_path=""'] from pg_proc
  where oid='public.eva_patient_sales_proposal_accept(uuid,text)'::regprocedure),'accept is a definer with an empty search_path');

-- Synthetic enrolled patient with an unlocked device and a known server proof.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0910000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000091',now(),now(),now()),
 ('a0910000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000092',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a0910000-0000-4000-8000-000000000001','Synthetic contract patient',true),
 ('a0910000-0000-4000-8000-000000000002','Synthetic contract staff',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('a0910000-0000-4000-8000-000000000001','client'),('a0910000-0000-4000-8000-000000000002','admin') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values ('a0910000-0000-4000-8000-000000000001','Synthetic contract patient',null,'5511999000091','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('a0920000-0000-4000-8000-000000000001','Proposal Test','proposal-test',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0920000-0000-4000-8000-000000000001', 'a0910000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values ('a0930000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001','Synthetic contract agent','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','a0930000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a0970000-0000-4000-8000-000000000001','Synthetic Contract','a0910000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a0980000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','Synthetic','a0920000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('a0990000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','a0980000-0000-4000-8000-000000000001','Synthetic contract patient','5511999000091'),
 ('a0990000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','a0980000-0000-4000-8000-000000000001','Synthetic dependent','5511999000099');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values ('a0920000-0000-4000-8000-000000000001','a0990000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000001','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('a0950000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('a0910000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('8',64),'a0910000-0000-4000-8000-000000000001','a0950000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));

-- Finance fixture: person and company customers, one MobiMedical offer.
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id) values
 ('a09a0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','person','Synthetic contract patient','52998224725','a0990000-0000-4000-8000-000000000001','proposal-fixture','person'),
 ('a09a0000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001','company','Synthetic Company Ltda','11222333000181','a0990000-0000-4000-8000-000000000001','proposal-fixture','company');
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('a09b0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','mobimedical','Synthetic B2B','monthly',49900,true,'proposal-fixture','b2b_10',current_setting('test.product')::uuid);
select set_config('request.jwt.claim.role','',true);
select set_config('test.snapshot',jsonb_build_object('patientPlan',jsonb_build_object('planCode','DUAL','totalLives',2),
  'offer',jsonb_build_object('sale_product_id',current_setting('test.product')))::text,true);

-- Faturado autorizado por um C-Level para estes CNPJs (20261031230000).
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('a0920000-0000-4000-8000-000000000001','11444777000161','Synthetic Proposal Ltda','APPROVED','CT-fixture',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval'),
 ('a0920000-0000-4000-8000-000000000001','45723174000110','Synthetic New Patient Ltda','APPROVED','CT-fixture-2',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;
-- The seller (synthetic staff user) pre-assembled proposals on the patient's CRM lead.
create function pg_temp.proposal(p_id uuid,p_kind text,p_plan text,p_lives integer,p_unit integer,p_mode text,p_cpf text,p_lead uuid default 'a0990000-0000-4000-8000-000000000001')
returns void language sql as $$
 insert into private.eva_sales_proposals(id,empresa_id,lead_id,seller_user_id,customer_kind,plan_code,lives,unit_amount_cents,
  monthly_amount_cents,price_tier,billing_mode,holder_cpf_digits,company_cnpj_digits,company_legal_name,status,valid_until,sent_at)
 values(p_id,'a0920000-0000-4000-8000-000000000001',p_lead,'a0910000-0000-4000-8000-000000000002',
  p_kind,p_plan,p_lives,p_unit,p_unit::bigint*p_lives,'{"source":"fixture"}',p_mode,p_cpf,
  case when p_kind='COMPANY' then '11444777000161' end,case when p_kind='COMPANY' then 'Synthetic Proposal Ltda' end,
  'SENT',current_date+7,now()); $$;
select pg_temp.proposal('a09f0000-0000-4000-8000-000000000001','COMPANY','COMPANY_LIVES',10,2490,'POSTPAID','52998224725');

select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001","session_id":"a0950000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true);
set local role authenticated;
select throws_ok($$select public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000001','portal-paciente-termos-v3')$$,'42501','patient_terms_acceptance_required','a proposal needs the current Terms');
reset role;
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select 'a0910000-0000-4000-8000-000000000001',version_id,content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v3';
set local role authenticated;
select throws_ok($$select public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000001','portal-paciente-termos-v0')$$,'22023','patient_terms_version_mismatch','acceptance names the accepted Terms version');
select set_config('test.accepted',public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000001','portal-paciente-termos-v3')::text,true);
select is(current_setting('test.accepted')::jsonb->>'next','ACCEPT_BILLING','a post-paid proposal waits for the billing acceptance');
select is(public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000001','portal-paciente-termos-v3')->>'replayed','true','accepting again replays');
reset role;
select ok((select billing_mode='POSTPAID' and status='draft' and lives_count=10 and monthly_amount_cents=24900 and gross_amount_cents=24900
  and source_lead_id='a0990000-0000-4000-8000-000000000001' and seller_user_id='a0910000-0000-4000-8000-000000000002'
  and commercial_snapshot#>>'{salesProposal,proposalId}'='a09f0000-0000-4000-8000-000000000001' and fidelity_starts_on is null
  from public.eva_finance_contracts where id=(current_setting('test.accepted')::jsonb->>'contractId')::uuid),
  'contract records the proposal: post-paid, 10 lives, 249,00 a month, not active yet');
select ok(not exists(select 1 from public.eva_finance_installments where contract_id=(current_setting('test.accepted')::jsonb->>'contractId')::uuid),
  'no invoice before the billing acceptance');
select is((select status from private.eva_sales_proposals where id='a09f0000-0000-4000-8000-000000000001'),'ACCEPTED','proposal is accepted');

set local role authenticated;
select set_config('test.billing',public.eva_patient_postpaid_billing_accept((current_setting('test.accepted')::jsonb->>'contractId')::uuid,'portal-paciente-termos-v3')::text,true);
select is(current_setting('test.billing')::jsonb->>'contractActivated','true','billing acceptance activates the contract');
select ok((current_setting('test.billing')::jsonb#>>'{firstInvoice,amountCents}')::bigint between 1 and 24900,'the first invoice is pro rata');
reset role;
select is((select status from private.eva_sales_proposals where id='a09f0000-0000-4000-8000-000000000001'),'CONFIRMED','activation confirms the proposal');
select ok((select fidelity_months=12 and terms_version_id='portal-paciente-termos-v3' from public.eva_finance_contracts
  where id=(current_setting('test.accepted')::jsonb->>'contractId')::uuid),'the proposal contract has the 12-month fidelity');

-- Refusals.
select pg_temp.proposal('a09f0000-0000-4000-8000-000000000002','COMPANY','COMPANY_LIVES',10,2490,'POSTPAID','52998224725','a0990000-0000-4000-8000-000000000002');
select pg_temp.proposal('a09f0000-0000-4000-8000-000000000003','PERSON','INDIVIDUAL',1,3990,'PREPAID','11144477735');
set local role authenticated;
select throws_ok($$select public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000002','portal-paciente-termos-v3')$$,'42501','sales_proposal_lead_mismatch','a proposal on another CRM lead needs identity reconciliation first');
select throws_ok($$select public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000003','portal-paciente-termos-v3')$$,'42501','sales_proposal_unavailable','another CPF cannot accept the proposal');
reset role;
update private.eva_sales_proposals set valid_until=current_date-1 where id='a09f0000-0000-4000-8000-000000000002';
set local role authenticated;
select throws_ok($$select public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000002','portal-paciente-termos-v3')$$,'42501','sales_proposal_unavailable','an expired proposal cannot be accepted');
reset role;
select set_config('request.headers','{}',true);
set local role authenticated;
select throws_ok($$select public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000001','portal-paciente-termos-v3')$$,'42501','patient_proposal_access_denied','native bearer alone cannot accept');
reset role;

-- 20261023110000: a patient registered on the portal has no account link yet
-- (no first consultation, no checkout). The proposal on the seller's lead for the
-- patient's CPF links the account to that lead instead of failing.
-- Such an account is only a patient while the portal registration route is
-- active and its registration consent is completed (private.eva_patient_auth_scoped).
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values ('a0940000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000002','Synthetic registration device','synthetic-proposal','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values ('a0940000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001');
update public.eva_clinic_product_config set metadata=jsonb_build_object('patientRegistrationAgentId','a0930000-0000-4000-8000-000000000001',
  'patientRegistrationDeviceId','a0940000-0000-4000-8000-000000000001')
 where empresa_id='a0920000-0000-4000-8000-000000000001' and provider_key='MOBIMEDICAL';
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0910000-0000-4000-8000-000000000003','authenticated','authenticated','5541999000093',now(),now(),now());
insert into public.profiles(id,name,active) values ('a0910000-0000-4000-8000-000000000003','Synthetic new patient',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('a0910000-0000-4000-8000-000000000003','client') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values ('a0910000-0000-4000-8000-000000000003','Synthetic new patient',null,'5541999000093','11144477735','client','active','portal_self_registration');
insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,phone_key_hash,request_ip_hash,consent_version,
  status,route_empresa_id,route_agent_id,verified_at,completed_at,bound_user_id)
 values ('a0960000-0000-4000-8000-000000000003',repeat('a',64),repeat('b',64),repeat('c',64),'portal-patient-registration-v1',
  'COMPLETED','a0920000-0000-4000-8000-000000000001','a0930000-0000-4000-8000-000000000001',now(),now(),'a0910000-0000-4000-8000-000000000003');
insert into private.eva_patient_self_registration_consents(challenge_id,user_id,consent_version,completed_at,request_ip_hash)
 values ('a0960000-0000-4000-8000-000000000003','a0910000-0000-4000-8000-000000000003','portal-patient-registration-v1',now(),repeat('c',64));
select ok(private.eva_patient_auth_scoped('a0910000-0000-4000-8000-000000000003','a0920000-0000-4000-8000-000000000001')
  and not exists(select 1 from public.eva_client_auth_links where user_id='a0910000-0000-4000-8000-000000000003'),
  'the newly registered patient is in scope and has no account link yet');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('a0950000-0000-4000-8000-000000000003','a0910000-0000-4000-8000-000000000003','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('a0910000-0000-4000-8000-000000000003','a0920000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('9',64),'a0910000-0000-4000-8000-000000000003','a0950000-0000-4000-8000-000000000003',
  encode(extensions.digest(repeat('3',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('4',64));
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select 'a0910000-0000-4000-8000-000000000003',version_id,content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v3';
-- The seller's lead was typed by hand: its phone does not even match the account's.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('a0990000-0000-4000-8000-000000000003','a0920000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','a0980000-0000-4000-8000-000000000001','Synthetic new patient','(41) 3333-0093');
insert into private.eva_sales_proposals(id,empresa_id,lead_id,seller_user_id,customer_kind,plan_code,lives,unit_amount_cents,
  monthly_amount_cents,price_tier,billing_mode,holder_cpf_digits,company_cnpj_digits,company_legal_name,status,valid_until,sent_at)
 values('a09f0000-0000-4000-8000-000000000004','a0920000-0000-4000-8000-000000000001','a0990000-0000-4000-8000-000000000003',
  'a0910000-0000-4000-8000-000000000002','COMPANY','COMPANY_LIVES',10,2490,24900,'{"source":"fixture"}','POSTPAID','11144477735',
  '45723174000110','Synthetic New Patient Ltda','SENT',current_date+7,now());

select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000003","session_id":"a0950000-0000-4000-8000-000000000003"}',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('3',64))::text,true);
set local role authenticated;
-- Proposal 3 (same CPF) sits on lead 1, which already belongs to another account.
select throws_ok($$select public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000003','portal-paciente-termos-v3')$$,'42501','sales_proposal_lead_mismatch','an unlinked account never takes a lead bound to another account');
select set_config('test.unlinked',public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000004','portal-paciente-termos-v3')::text,true);
select is(current_setting('test.unlinked')::jsonb->>'next','ACCEPT_BILLING','a newly registered patient accepts the seller proposal');
select is(public.eva_patient_sales_proposal_accept('a09f0000-0000-4000-8000-000000000004','portal-paciente-termos-v3')->>'replayed','true','accepting again replays for the newly linked account');
reset role;
select ok((select client_id='a0990000-0000-4000-8000-000000000003' and status='ACTIVE' from public.eva_client_auth_links
  where user_id='a0910000-0000-4000-8000-000000000003'),'the account is linked to the proposal lead');
select ok((select source_lead_id='a0990000-0000-4000-8000-000000000003' from public.eva_finance_contracts
  where id=(current_setting('test.unlinked')::jsonb->>'contractId')::uuid),'the contract keeps the seller lead');
select is((select count(*)::integer from public.eva_event_ledger where event_type='patient.plan.client.linked'
  and aggregate_id='a0990000-0000-4000-8000-000000000003'),1,'the link is audited once');

select * from finish();
rollback;
