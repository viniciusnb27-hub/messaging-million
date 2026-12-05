-- Synthetic database contract only: no patient, provider, or production data.
-- Terms of Use acceptance, 12-month fidelity, 30% early-cancellation fine,
-- and the post-paid billing acceptance gate (20261019140000/040100).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Grants, RLS and definer settings.
select ok(not has_table_privilege('authenticated','private.eva_patient_terms_acceptances','select')
  and not has_table_privilege('service_role','private.eva_patient_terms_acceptances','select')
  and not has_table_privilege('authenticated','private.eva_finance_contract_cancellations','select')
  and not has_table_privilege('service_role','private.eva_finance_contract_cancellations','insert')
  and not has_table_privilege('authenticated','private.eva_finance_postpaid_billing_acceptances','select')
  and not has_table_privilege('service_role','private.eva_finance_postpaid_billing_acceptances','insert'),
  'new records have no direct API access');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('private.eva_patient_terms_versions'::regclass,
  'private.eva_patient_terms_acceptances'::regclass,'private.eva_finance_contract_cancellations'::regclass,
  'private.eva_finance_postpaid_billing_acceptances'::regclass)),'new records keep RLS enabled');
select ok(has_function_privilege('authenticated','public.eva_patient_terms_status()','execute')
  and has_function_privilege('authenticated','public.eva_patient_terms_accept(text,text,text,text)','execute')
  and has_function_privilege('authenticated','public.eva_patient_plan_contract_terms()','execute')
  and has_function_privilege('authenticated','public.eva_patient_plan_cancellation_quote(uuid)','execute')
  and has_function_privilege('authenticated','public.eva_patient_plan_cancel(uuid,text,text,text)','execute')
  and has_function_privilege('authenticated','public.eva_patient_postpaid_billing_accept(uuid,text,text,text)','execute')
  and not has_function_privilege('anon','public.eva_patient_terms_status()','execute')
  and not has_function_privilege('anon','public.eva_patient_plan_cancel(uuid,text,text,text)','execute')
  and not has_function_privilege('service_role','public.eva_patient_plan_cancel(uuid,text,text,text)','execute')
  and not has_function_privilege('anon','public.eva_patient_postpaid_billing_accept(uuid,text,text,text)','execute')
  and not has_function_privilege('authenticated','private.eva_finance_contract_fidelity_quote(uuid,timestamptz)','execute'),
  'only signed-in patients reach the contract RPCs');
select ok((select bool_and(prosecdef and proconfig=array['search_path=""']) from pg_proc where oid in (
  'public.eva_patient_terms_accept(text,text,text,text)'::regprocedure,'public.eva_patient_plan_cancel(uuid,text,text,text)'::regprocedure,
  'public.eva_patient_postpaid_billing_accept(uuid,text,text,text)'::regprocedure,'public.eva_patient_plan_contract_terms()'::regprocedure)),
  'patient RPCs are definers with an empty search_path');
select is((select content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v1'),
  '61b294d8c38fac04f2f94440dd8d1a9563845cc32d85b31e6047b587d3451bb3','v1 registry matches the shipped text hash');
select is((select content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v2'),
  'a87fc0f3bd850a57aa842d8ba0ee2b1e7d319950b604aea5d7bb68e5e00b71ea','v2 registry matches the shipped host-update text hash');
select is((select content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v3'),
  '0f484338e3817b9156027f263e003811b436ef698f680552e84e661dcdf22295','v3 registry matches the shipped 5-year retention text hash');

-- Synthetic enrolled patient with an unlocked device and a known server proof.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0810000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000081',now(),now(),now()),
 ('a0810000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000082',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a0810000-0000-4000-8000-000000000001','Synthetic contract patient',true),
 ('a0810000-0000-4000-8000-000000000002','Synthetic contract staff',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('a0810000-0000-4000-8000-000000000001','client'),('a0810000-0000-4000-8000-000000000002','admin') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values ('a0810000-0000-4000-8000-000000000001','Synthetic contract patient',null,'5511999000081','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('a0820000-0000-4000-8000-000000000001','Contract Test','contract-test',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0820000-0000-4000-8000-000000000001', 'a0810000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values ('a0830000-0000-4000-8000-000000000001','a0810000-0000-4000-8000-000000000002','a0820000-0000-4000-8000-000000000001','Synthetic contract agent','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('a0820000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','a0830000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a0870000-0000-4000-8000-000000000001','Synthetic Contract','a0810000-0000-4000-8000-000000000002','a0820000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a0880000-0000-4000-8000-000000000001','a0870000-0000-4000-8000-000000000001','Synthetic','a0820000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('a0890000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','a0870000-0000-4000-8000-000000000001','a0880000-0000-4000-8000-000000000001','Synthetic contract patient','5511999000081'),
 ('a0890000-0000-4000-8000-000000000002','a0820000-0000-4000-8000-000000000001','a0870000-0000-4000-8000-000000000001','a0880000-0000-4000-8000-000000000001','Synthetic dependent','5511999000089');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values ('a0820000-0000-4000-8000-000000000001','a0890000-0000-4000-8000-000000000001','a0810000-0000-4000-8000-000000000001','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('a0850000-0000-4000-8000-000000000001','a0810000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('a0810000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('8',64),'a0810000-0000-4000-8000-000000000001','a0850000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));

-- Finance fixture: person and company customers, one MobiMedical offer.
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id) values
 ('a08a0000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','person','Synthetic contract patient','52998224725','a0890000-0000-4000-8000-000000000001','contract-fixture','person'),
 ('a08a0000-0000-4000-8000-000000000002','a0820000-0000-4000-8000-000000000001','company','Synthetic Company Ltda','11222333000181','a0890000-0000-4000-8000-000000000001','contract-fixture','company');
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('a08b0000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','mobimedical','Synthetic B2B','monthly',49900,true,'contract-fixture','b2b_10',current_setting('test.product')::uuid);
select set_config('request.jwt.claim.role','',true);
select set_config('test.snapshot',jsonb_build_object('patientPlan',jsonb_build_object('planCode','DUAL','totalLives',2),
  'offer',jsonb_build_object('sale_product_id',current_setting('test.product')))::text,true);

-- Through the BFF identity (claims + proof header).
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0810000-0000-4000-8000-000000000001","session_id":"a0850000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true);

-- 1. Contracting requires the current Terms.
select throws_ok($$insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,commercial_snapshot)
 values('a08c0000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','a08a0000-0000-4000-8000-000000000001','a08b0000-0000-4000-8000-000000000001',
 'a0890000-0000-4000-8000-000000000001','contract-fixture-1','draft',5990,'eva_patient_plan',current_setting('test.snapshot')::jsonb)$$,
 '42501','patient_terms_acceptance_required','a self-checkout contract needs the Terms');
set local role authenticated;
select is(public.eva_patient_terms_status()->>'accepted','false','new patient has not accepted the Terms');
select throws_ok($$select public.eva_patient_terms_accept('portal-paciente-termos-v3',repeat('9',64),'UA',null)$$,'22023',null,'another text hash is refused');
select is(public.eva_patient_terms_accept('portal-paciente-termos-v3','0f484338e3817b9156027f263e003811b436ef698f680552e84e661dcdf22295',
  E'Synthetic\n'||repeat('x',600),repeat('a',64))->>'accepted','true','current Terms accepted');
select is(public.eva_patient_terms_status()->>'accepted','true','status now passes');
reset role;
select throws_ok($$update private.eva_patient_terms_acceptances set user_agent='changed'$$,'42501',null,'Terms acceptances cannot be edited');

insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,commercial_snapshot)
 values('a08c0000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','a08a0000-0000-4000-8000-000000000001','a08b0000-0000-4000-8000-000000000001',
 'a0890000-0000-4000-8000-000000000001','contract-fixture-1','draft',5990,'eva_patient_plan',current_setting('test.snapshot')::jsonb);
select ok((select terms_version_id='portal-paciente-termos-v3' and lives_count=2 and monthly_amount_cents=5990 and fidelity_starts_on is null
  from public.eva_finance_contracts where id='a08c0000-0000-4000-8000-000000000001'),'contract freezes Terms version, lives and monthly value; no fidelity before payment');
select throws_ok($$update public.eva_finance_contracts set fidelity_months=12 where id='a08c0000-0000-4000-8000-000000000001'$$,
  '42501','contract_fidelity_server_managed','fidelity fields are server-managed');

-- 2. Prepaid: the first confirmed payment activates and starts the fidelity.
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values('a08d0000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','a08c0000-0000-4000-8000-000000000001',1,current_date,5990,'pending','contract-fixture','prepaid:1');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at)
 values('a08e0000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','a08d0000-0000-4000-8000-000000000001','asaas','contract-fixture-pay-1','pending',5990,null);
select ok((select fidelity_starts_on is null from public.eva_finance_contracts where id='a08c0000-0000-4000-8000-000000000001'),'a pending payment does not start fidelity');
update public.eva_finance_payments set status='confirmed',paid_at=now() where id='a08e0000-0000-4000-8000-000000000001';
select ok((select fidelity_months=12 and fidelity_starts_on=(now() at time zone 'America/Sao_Paulo')::date
  and fidelity_ends_on=((now() at time zone 'America/Sao_Paulo')::date+interval '12 months')::date and activated_at is not null
  from public.eva_finance_contracts where id='a08c0000-0000-4000-8000-000000000001'),'confirmed payment starts a 12-month fidelity');

-- 3. Fine: 30% x monthly x unused months; current cycle counts as used.
create function pg_temp.quote(p_offset interval) returns jsonb language sql as $$
 select private.eva_finance_contract_fidelity_quote('a08c0000-0000-4000-8000-000000000001',
  ((select fidelity_starts_on from public.eva_finance_contracts where id='a08c0000-0000-4000-8000-000000000001')+p_offset+interval '12 hours') at time zone 'America/Sao_Paulo'); $$;
select is(pg_temp.quote(interval '3 days')->>'fineReason','WITHDRAWAL_PERIOD','a person within 7 days pays no fine');
select is(pg_temp.quote(interval '3 days')->>'fineCents','0','withdrawal fine is zero');
select is(pg_temp.quote(interval '8 days')->>'fineCents','19767','month 1: 30% x 59,90 x 11 = 197,67');
select is(pg_temp.quote(interval '4 months 1 day')->>'remainingMonths','7','5th cycle leaves 7 unused months');
select is(pg_temp.quote(interval '4 months 1 day')->>'fineCents','12579','5th cycle: 30% x 59,90 x 7 = 125,79');
select is(pg_temp.quote(interval '11 months 1 day')->>'fineReason','LAST_CYCLE','last cycle has no unused month');
select is(pg_temp.quote(interval '12 months')->>'fineReason','FIDELITY_COMPLETED','after the fidelity there is no fine');

-- 20261023110400: the 7-day withdrawal is behind eva.patient_plan_withdrawal_period
-- (on by default). Off for this company, the same day is an early cancellation.
select ok(private.eva_patient_plan_withdrawal_enabled('a0820000-0000-4000-8000-000000000001'),'the withdrawal flag is on by default');
select set_config('test.quote_on',pg_temp.quote(interval '3 days')::text,true);
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('a0820000-0000-4000-8000-000000000001','eva.patient_plan_withdrawal_period',false);
select is(pg_temp.quote(interval '3 days')->>'fineReason','EARLY_CANCELLATION','flag off: day 3 is an early cancellation');
select is(pg_temp.quote(interval '3 days')->>'fineCents','19767','flag off: day 3 pays 30% x 59,90 x 11');
select isnt(pg_temp.quote(interval '3 days')->>'quoteSha256',current_setting('test.quote_on')::jsonb->>'quoteSha256',
  'a quote shown before the flag change no longer matches');
delete from private.eva_feature_flag_overrides where empresa_id='a0820000-0000-4000-8000-000000000001' and flag_key='eva.patient_plan_withdrawal_period';
select is(pg_temp.quote(interval '3 days')->>'fineReason','WITHDRAWAL_PERIOD','flag back on: the withdrawal returns');
select ok(not has_function_privilege('authenticated','private.eva_patient_plan_withdrawal_enabled(uuid)','execute')
  and not has_function_privilege('service_role','private.eva_patient_plan_withdrawal_enabled(uuid)','execute'),
  'the flag reader is internal');

-- The confirmed payment released a paid PA for the rest of the month.
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
 values('a08f0000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001','contract-fixture-account','contract-fixture-event-1','{}');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,valid_from,valid_until,source_ref)
 values('a08f1000-0000-4000-8000-000000000001','a0820000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'a0890000-0000-4000-8000-000000000001','PA','ACTIVE',now()-interval '1 day',now()+interval '29 days','asaas:a08e0000-0000-4000-8000-000000000001');
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
 values('a08f1000-0000-4000-8000-000000000001','a08e0000-0000-4000-8000-000000000001','a08f0000-0000-4000-8000-000000000001');

-- 4. Cancel through the patient RPC: the shown quote must be confirmed.
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status,metadata)
 values('a0820000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'a0890000-0000-4000-8000-000000000001',
  'a0890000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE',jsonb_build_object('patientPlanContractId','a08c0000-0000-4000-8000-000000000001'));
set local role authenticated;
select set_config('test.quote',public.eva_patient_plan_cancellation_quote('a08c0000-0000-4000-8000-000000000001')::text,true);
select is(current_setting('test.quote')::jsonb->>'fineReason','WITHDRAWAL_PERIOD','the live quote is in the withdrawal window');
select ok((select jsonb_array_length(public.eva_patient_plan_contract_terms()->'contracts')=1),'holder sees one contract');
select is(public.eva_patient_plan_contract_terms()#>>'{contracts,0,fidelityMonths}','12','contract terms show the fidelity');
select throws_ok($$select public.eva_patient_plan_cancel('a08c0000-0000-4000-8000-000000000001',repeat('b',64),'UA',null)$$,
  '22023','patient_plan_cancel_quote_changed','a quote the patient did not see is refused');
select is(public.eva_patient_plan_cancel('a08c0000-0000-4000-8000-000000000001',current_setting('test.quote')::jsonb->>'quoteSha256','UA',repeat('c',64))->>'status',
  'CANCELLED','patient confirms the shown quote');
select is(public.eva_patient_plan_cancel('a08c0000-0000-4000-8000-000000000001',current_setting('test.quote')::jsonb->>'quoteSha256')->>'replayed',
  'true','cancel is idempotent');
reset role;
select ok((select status='cancelled' and cancelled_at is not null and cancellation_reason='CUSTOMER_REQUEST'
  from public.eva_finance_contracts where id='a08c0000-0000-4000-8000-000000000001'),'contract is cancelled');
select ok((select fine_cents=0 and fine_installment_id is null and access_until>=cancelled_at and fine_reason='WITHDRAWAL_PERIOD' and requested_by_user_id='a0810000-0000-4000-8000-000000000001'
  and terms_version_id='portal-paciente-termos-v3' and ip_hash=repeat('c',64)
  from private.eva_finance_contract_cancellations where contract_id='a08c0000-0000-4000-8000-000000000001'),'cancellation records who, quote, fine and Terms');
select is((select status from public.eva_client_relationships where beneficiary_client_id='a0890000-0000-4000-8000-000000000002'),'ENDED','dependents end with the plan');
select throws_ok($$update private.eva_finance_contract_cancellations set fine_cents=1$$,'42501',null,'cancellation records cannot be edited');
-- 7-day withdrawal (20261019230400): the purchase is undone, so access ends at
-- the cancel and C-Level gets the refund to make.
select ok((select access_until=cancelled_at from private.eva_finance_contract_cancellations
  where contract_id='a08c0000-0000-4000-8000-000000000001'),'a withdrawal ends access at the cancel, not at the end of the paid cycle');
select is((select status from public.eva_data_quality_issues where issue_code='withdrawal_refund_required'
  and entity_id=(select id from private.eva_finance_contract_cancellations where contract_id='a08c0000-0000-4000-8000-000000000001')),
  'OPEN','the refund of a withdrawal is a C-Level task');
-- 20261023110400: the paid PA ends with the access, not at the end of the paid month.
select ok((select ent.status='EXPIRED' and ent.valid_until=x.access_until
  from public.eva_clinic_entitlements ent, private.eva_finance_contract_cancellations x
  where ent.id='a08f1000-0000-4000-8000-000000000001' and x.contract_id='a08c0000-0000-4000-8000-000000000001'),
  'a withdrawal expires the paid PA at the cancel');

-- Faturado autorizado por um C-Level para este CNPJ (20261031230000).
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('a0820000-0000-4000-8000-000000000001','11222333000181','Synthetic Company Ltda','APPROVED','CT-fixture',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;
-- 5. Post-paid company: one billing acceptance authorizes the monthly invoices.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_mode,commercial_snapshot)
 values('a08c0000-0000-4000-8000-000000000002','a0820000-0000-4000-8000-000000000001','a08a0000-0000-4000-8000-000000000002','a08b0000-0000-4000-8000-000000000001',
 'a0890000-0000-4000-8000-000000000001','contract-fixture-2','draft',49900,'POSTPAID','{"lives":10}');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values('a08d0000-0000-4000-8000-000000000002','a0820000-0000-4000-8000-000000000001','a08c0000-0000-4000-8000-000000000002',1,current_date+10,49900,'pending','contract-fixture','postpaid:1');
select throws_ok($$update public.eva_finance_installments set external_charge_id='contract-fixture-charge' where id='a08d0000-0000-4000-8000-000000000002'$$,
  '42501','postpaid_billing_acceptance_required','a post-paid invoice cannot be charged before the billing acceptance');
select ok(not private.eva_finance_installment_collectible('a08d0000-0000-4000-8000-000000000002'),'invoice is not collectible');
select set_config('test.due',private.eva_br_business_day(((date_trunc('month',(now() at time zone 'America/Sao_Paulo'))+interval '1 month')::date),5)::text,true);
set local role authenticated;
select is((select x->>'billingAcceptanceRequired' from jsonb_array_elements(public.eva_patient_plan_contract_terms()->'contracts') x
  where x->>'contractId'='a08c0000-0000-4000-8000-000000000002'),'true','the contract asks for the billing acceptance');
select throws_ok($$select public.eva_patient_postpaid_billing_accept('a08c0000-0000-4000-8000-000000000002','portal-paciente-termos-v0')$$,
  '22023','patient_terms_version_mismatch','acceptance names the accepted Terms version');
select set_config('test.billing',public.eva_patient_postpaid_billing_accept('a08c0000-0000-4000-8000-000000000002','portal-paciente-termos-v3','UA',null)::text,true);
select is(current_setting('test.billing')::jsonb->>'contractActivated','true','the acceptance activates the post-paid plan');
select is(current_setting('test.billing')::jsonb#>>'{firstInvoice,dueDate}',current_setting('test.due'),
  'the first invoice is due on the 5th business day of the next month');
select ok((current_setting('test.billing')::jsonb#>>'{firstInvoice,amountCents}')::bigint between 1 and 49900,'the first invoice is pro rata');
select is(public.eva_patient_postpaid_billing_accept('a08c0000-0000-4000-8000-000000000002','portal-paciente-termos-v3')->>'accepted',
  'true','acceptance is idempotent');
select is(public.eva_patient_plan_cancellation_quote('a08c0000-0000-4000-8000-000000000002')->>'fineCents','164670',
  'a company has no withdrawal window: 30% x 499,00 x 11');
reset role;
select ok((select status='active' and lives_count=10 and monthly_amount_cents=49900 and fidelity_months=12
  and terms_version_id='portal-paciente-termos-v3' from public.eva_finance_contracts where id='a08c0000-0000-4000-8000-000000000002'),
  'post-paid contract records lives, monthly value, fidelity and Terms');
select ok((select accepted_by_user_id='a0810000-0000-4000-8000-000000000001' and terms_version_id='portal-paciente-termos-v3'
  and lives_count=10 and monthly_amount_cents=49900
  and first_installment_id=(current_setting('test.billing')::jsonb#>>'{firstInvoice,installmentId}')::uuid
  from private.eva_finance_postpaid_billing_acceptances where contract_id='a08c0000-0000-4000-8000-000000000002'),
  'acceptance records who, Terms version and the first invoice');
update public.eva_finance_installments set external_charge_id='contract-fixture-charge' where id='a08d0000-0000-4000-8000-000000000002';
select ok(private.eva_finance_installment_collectible('a08d0000-0000-4000-8000-000000000002'),'after the acceptance the invoices are collectible');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((public.eva_finance_postpaid_invoices_issue(((now() at time zone 'America/Sao_Paulo')::date+interval '2 months')::date)->>'issued')::integer,
  1,'the next full month is issued after it ends');
select is((public.eva_finance_postpaid_invoices_issue(((now() at time zone 'America/Sao_Paulo')::date+interval '2 months')::date)->>'issued')::integer,
  0,'issuing is idempotent');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0810000-0000-4000-8000-000000000001","session_id":"a0850000-0000-4000-8000-000000000001"}',true);
select throws_ok($$select public.eva_finance_postpaid_invoices_issue(null)$$,'42501',null,'only the service role issues invoices');
select throws_ok($$update public.eva_finance_contracts set billing_mode='PREPAID' where id='a08c0000-0000-4000-8000-000000000002'$$,
  '42501','contract_billing_mode_immutable','billing mode is frozen after activation');
select throws_ok($$update public.eva_finance_contracts set lives_count=3 where id='a08c0000-0000-4000-8000-000000000002'$$,
  '42501','contract_fidelity_terms_frozen','lives and monthly value are frozen once fidelity starts');

-- 6. Other callers.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0810000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok($$select public.eva_patient_plan_contract_terms()$$,'42501',null,'staff is not a patient holder');
select throws_ok($$select public.eva_patient_terms_status()$$,'42501',null,'staff cannot read patient Terms status');
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0810000-0000-4000-8000-000000000001","session_id":"a0850000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers','{}',true);
set local role authenticated;
select throws_ok($$select public.eva_patient_plan_cancellation_quote('a08c0000-0000-4000-8000-000000000002')$$,'42501',null,'native bearer alone cannot quote');
reset role;

select * from finish();
rollback;
