-- Plano anual com 20% de desconto, na compra (20261024270600). Sintético, tudo volta no
-- rollback, nenhum efeito de provedor. Fixture: o mesmo paciente/oferta de
-- eva_patient_plan_retry_due_date (Duplo preparado, sem PIX mensal).
\set ON_ERROR_STOP on
begin;
-- Fixtures use current_date; the code under test uses the São Paulo calendar
-- (20261019230100). Pin the session so the suite does not depend on the UTC hour.
set local timezone to 'America/Sao_Paulo';
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values
 ('a0000000-0000-4000-8000-000000000001','paid-holder@example.invalid'),
 ('a0000000-0000-4000-8000-000000000002','paid-dependent@example.invalid');
insert into public.profiles(id,active) values
 ('a0000000-0000-4000-8000-000000000001',true),
 ('a0000000-0000-4000-8000-000000000002',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('a1000000-0000-4000-8000-000000000001','Paid priority fixture','paid-priority-fixture',true),
 ('a1000000-0000-4000-8000-000000000002','Paid priority foreign','paid-priority-foreign',true);
insert into public.eva_products(id,code,name,status)
values ('a2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.paid_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('a2100000-0000-4000-8000-000000000001','Paid priority pipeline','a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('a2200000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','Patients','a1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('a3000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','a2200000-0000-4000-8000-000000000001','Synthetic holder'),
 ('a3000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','a2200000-0000-4000-8000-000000000001','Synthetic dependent');
insert into public.eva_identity_profiles(user_id,email,cpf_digits,status) values
 ('a0000000-0000-4000-8000-000000000001','paid-holder@example.invalid','52998224725','active'),
 ('a0000000-0000-4000-8000-000000000002','paid-dependent@example.invalid','11144477735','active');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('a1000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','ACTIVE'),
 ('a1000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000002','ACTIVE');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status)
values ('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
values ('a2300000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','Synthetic clinical provider','receptive','active');
-- The agent owner here is also the patient under test: drop the membership
-- again so the patient is not treated as company staff.
delete from public.crm_empresa_members where (empresa_id, user_id) in (('a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001'));
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
values ('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'MOBIMEDICAL',true,'ACTIVE','a2300000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
select 'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,link.client_id,
 'MOBIMEDICAL',encode(sha256(convert_to(identity.cpf_digits,'UTF8')),'hex'),'ACTIVE',now(),'{"identityHashScheme":"sha256-cpf-digits-v1"}'::jsonb
from public.eva_client_auth_links link join public.eva_identity_profiles identity on identity.user_id=link.user_id
where link.empresa_id='a1000000-0000-4000-8000-000000000001';
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('a4000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725','a3000000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
values ('a5000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','paid-priority','active',5990);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status)
values ('a6000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a5000000-0000-4000-8000-000000000001',1,current_date,5990,'paid');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
values ('a7000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a6000000-0000-4000-8000-000000000001','asaas','paid-priority-payment','confirmed',5990,now(),'paid-priority-event');
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
values ('a8000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','fixture-account','paid-priority-event','{"eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","paymentId":"paid-priority-payment","grossAmountCents":5990,"category":"RECEIVED"}');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
values ('a9000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','PA','ACTIVE',2,now()+interval '1 month','asaas:paid-priority-holder');
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
values ('a9000000-0000-4000-8000-000000000001','a7000000-0000-4000-8000-000000000001','a8000000-0000-4000-8000-000000000001');

update auth.users set phone=case id when 'a0000000-0000-4000-8000-000000000001'::uuid then '5541991110001' else '5541991110002' end,
 phone_confirmed_at=now() where id in ('a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002');
update public.eva_identity_profiles set display_name='Synthetic patient',eva_role='client',
 phone=case user_id when 'a0000000-0000-4000-8000-000000000001'::uuid then '5541991110001' else '5541991110002' end
 where user_id in ('a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002');
insert into public.user_roles(user_id,role) values('a0000000-0000-4000-8000-000000000001','client'),('a0000000-0000-4000-8000-000000000002','client') on conflict do nothing;
update public.eva_clinic_entitlements set status='SUSPENDED' where id='a9000000-0000-4000-8000-000000000001';
update public.eva_client_relationships set status='ENDED' where empresa_id='a1000000-0000-4000-8000-000000000001';
update public.eva_finance_contracts set status='cancelled' where id='a5000000-0000-4000-8000-000000000001';
update public.eva_products set sales_enabled=true,billing_enabled=true where code='MOBIMEDICAL';
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('a1000000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'a0000000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('a1000000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('ab000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','mobimedical','Synthetic Duplo','monthly',5990,true,'patient-fixture','pa_duplo',current_setting('test.paid_product_id')::uuid);
update public.eva_finance_offers o set sale_approval=jsonb_build_object('version','fixture-v1','commandId','ac000000-0000-4000-8000-000000000001',
 'validFrom',now()-interval '1 day','validUntil',now()+interval '1 year','offerHash',private.eva_finance_offer_sale_hash(o),
 'legalIdentityHash',(select encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex') from public.eva_finance_tenant_legal_identities li where li.empresa_id=o.empresa_id))
 where id='ab000000-0000-4000-8000-000000000001';
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values('ac000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,
 'finance.offer.sale-binding.approve','finance.offer','ab000000-0000-4000-8000-000000000001','patient-fixture-offer','{}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','a0000000-0000-4000-8000-000000000001');
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 select empresa_id,sale_product_id,'finance.offer',id,'finance.offer.sale-binding.approved','CLEVEL_DECISION',sale_approval,'ac000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001'
 from public.eva_finance_offers where id='ab000000-0000-4000-8000-000000000001';
insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
 values('ab000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'DUAL',5990,2,'ac000000-0000-4000-8000-000000000001','fixture-v1','a0000000-0000-4000-8000-000000000001');
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id,approved_by,approved_at)
 values('ac000000-0000-4000-8000-000000000011','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'patient.plan.catalog.approve','finance.offer','ab000000-0000-4000-8000-000000000001','patient-plan-catalog:fixture-dual','{"offerId":"ab000000-0000-4000-8000-000000000001","planCode":"DUAL","amountCents":5990,"totalLives":2,"dependentSlots":1,"providerPlanId":204,"catalogVersion":"mobimedical-20261007-v2","approvalCommandId":"ac000000-0000-4000-8000-000000000001","approvalVersion":"fixture-v1"}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','{}','a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001',now());
update private.eva_patient_plan_offer_terms set catalog_version='mobimedical-20261007-v2',provider_plan_id=204,binding_command_id='ac000000-0000-4000-8000-000000000011' where offer_id='ab000000-0000-4000-8000-000000000001';
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 select 'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'finance.offer','ab000000-0000-4000-8000-000000000001','patient.plan.catalog.approved','CLEVEL_DECISION',payload,id,'a0000000-0000-4000-8000-000000000001' from public.eva_commands where id='ac000000-0000-4000-8000-000000000011';

-- Contracting needs the current Terms of Use (20261019140100).
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select u.id,v.version_id,v.content_sha256 from auth.users u cross join private.eva_patient_terms_versions v
 where v.version_id='portal-paciente-termos-v3' on conflict do nothing;
create function pg_temp.prepare_plan(p jsonb default '{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"ad000000-0000-4000-8000-000000000001"}')
 returns jsonb language sql as $$ select public.eva_patient_plan_prepare(p); $$;
create function pg_temp.checkout(p_action text,p_payload jsonb) returns jsonb language sql as $$
 select public.eva_patient_plan_checkout_command('a0000000-0000-4000-8000-000000000001',p_action,p_payload); $$;
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('test.patient_prepared',pg_temp.prepare_plan()::text,true);
select set_config('request.jwt.claim.role','service_role',true);
-- Native device proof is a server argument, never inferred from actor UUID.
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001'),
 ('a0000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('ae000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','aal1',now(),now()),
 ('ae000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000002','aal1',now(),now());
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash) values
 (repeat('1',64),'a0000000-0000-4000-8000-000000000001','ae000000-0000-4000-8000-000000000001',encode(extensions.digest(repeat('3',64),'sha256'),'hex')),
 (repeat('2',64),'a0000000-0000-4000-8000-000000000002','ae000000-0000-4000-8000-000000000002',encode(extensions.digest(repeat('4',64),'sha256'),'hex'));
create function pg_temp.subscription(p_action text,p_input jsonb) returns jsonb language sql as $$
 select public.eva_patient_plan_subscription_command('a0000000-0000-4000-8000-000000000001',p_action,
 p_input||jsonb_build_object('nativeSessionId','ae000000-0000-4000-8000-000000000001','nativeProof',repeat('3',64))); $$;
-- Offer approval fixture (same as eva_patient_monthly_subscription_lifecycle).
create function pg_temp.approve_fixture_plan(p_offer uuid,p_code text,p_amount bigint,p_lives integer,p_provider integer,p_approval uuid,p_catalog uuid)
returns void language plpgsql as $$
begin
 insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
  values(p_offer,'a1000000-0000-4000-8000-000000000001','mobimedical','Synthetic '||p_code,'monthly',p_amount,true,'patient-fixture','pa_'||lower(p_code),current_setting('test.paid_product_id')::uuid);
 update public.eva_finance_offers o set sale_approval=jsonb_build_object('version','fixture-v1','commandId',p_approval,
  'validFrom',now()-interval '1 day','validUntil',now()+interval '1 year','offerHash',private.eva_finance_offer_sale_hash(o),
  'legalIdentityHash',(select encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex') from public.eva_finance_tenant_legal_identities li where li.empresa_id=o.empresa_id))
  where id=p_offer;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
  values(p_approval,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,
  'finance.offer.sale-binding.approve','finance.offer',p_offer,'patient-fixture-offer-'||lower(p_code),'{}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','a0000000-0000-4000-8000-000000000001');
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  select empresa_id,sale_product_id,'finance.offer',id,'finance.offer.sale-binding.approved','CLEVEL_DECISION',sale_approval,p_approval,'a0000000-0000-4000-8000-000000000001'
  from public.eva_finance_offers where id=p_offer;
 insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
  values(p_offer,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_code,p_amount,p_lives,p_approval,'fixture-v1','a0000000-0000-4000-8000-000000000001');
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id,approved_by,approved_at)
  values(p_catalog,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'patient.plan.catalog.approve','finance.offer',p_offer,'patient-plan-catalog:fixture-'||lower(p_code),
  jsonb_build_object('offerId',p_offer,'planCode',p_code,'amountCents',p_amount,'totalLives',p_lives,'dependentSlots',p_lives-1,'providerPlanId',p_provider,
   'catalogVersion','mobimedical-20261007-v2','approvalCommandId',p_approval::text,'approvalVersion','fixture-v1'),
  'EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','{}','a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001',now());
 update private.eva_patient_plan_offer_terms set catalog_version='mobimedical-20261007-v2',provider_plan_id=p_provider,binding_command_id=p_catalog where offer_id=p_offer;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  select 'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'finance.offer',p_offer,'patient.plan.catalog.approved','CLEVEL_DECISION',payload,id,'a0000000-0000-4000-8000-000000000001'
  from public.eva_commands where id=p_catalog;
end; $$;
-- Offer approval fixtures write sale evidence, which only service_role may change.
create function pg_temp.financial_state(p_client uuid default 'a3000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select private.eva_patient_plan_financial_state('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_client); $$;
create function pg_temp.as_holder() returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
 select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
 select set_config('request.jwt.claim.role','authenticated',true);
 select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('3',64))::text,true); $$;
create function pg_temp.as_dependent() returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000002','role','authenticated','session_id','ae000000-0000-4000-8000-000000000002')::text,true);
 select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
 select set_config('request.jwt.claim.role','authenticated',true);
 select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('4',64))::text,true); $$;
create function pg_temp.as_service() returns void language sql as $$
 select set_config('request.jwt.claim.role','service_role',true);
 select set_config('request.jwt.claims','{"role":"service_role"}',true);
 select set_config('request.headers','',true); $$;

-- Annual offer fixture: an approved annual offer at 12 x monthly x 0,8, mapped to its plan.
create function pg_temp.approve_annual_offer(p_offer uuid,p_code text,p_monthly bigint,p_approval uuid)
returns void language plpgsql as $$
begin
 insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
  values(p_offer,'a1000000-0000-4000-8000-000000000001','mobimedical','Synthetic '||p_code||' anual','annual',(p_monthly*192+10)/20,true,
   'eva_mobimedical_plan_control',p_approval::text,current_setting('test.paid_product_id')::uuid);
 update public.eva_finance_offers o set sale_approval=jsonb_build_object('version','fixture-annual-v1','commandId',p_approval,
  'validFrom',now()-interval '1 day','validUntil',now()+interval '1 year','offerHash',private.eva_finance_offer_sale_hash(o),
  'legalIdentityHash',(select encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex') from public.eva_finance_tenant_legal_identities li where li.empresa_id=o.empresa_id))
  where id=p_offer;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
  values(p_approval,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,
  'finance.offer.sale-binding.approve','finance.offer',p_offer,'patient-fixture-annual-offer-'||lower(p_code),'{}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','a0000000-0000-4000-8000-000000000001');
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  select empresa_id,sale_product_id,'finance.offer',id,'finance.offer.sale-binding.approved','CLEVEL_DECISION',sale_approval,p_approval,'a0000000-0000-4000-8000-000000000001'
  from public.eva_finance_offers where id=p_offer;
 insert into private.eva_patient_plan_annual_offers(empresa_id,product_id,plan_code,offer_id)
  values('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_code,p_offer);
end; $$;
create function pg_temp.annual_context(p_contract uuid) returns jsonb language sql as $$
 select public.eva_patient_plan_annual_context(p_contract); $$;
create function pg_temp.annual_option(p_contract uuid,p_code text) returns jsonb language sql as $$
 select o from jsonb_array_elements(public.eva_patient_plan_annual_context(p_contract)->'options') o where o->>'planCode'=p_code; $$;
create function pg_temp.annual_request(p_contract uuid,p_code text,p_total bigint,p_key text) returns jsonb language sql as $$
 select public.eva_patient_plan_annual_request(p_contract,p_code,p_total,p_key); $$;
-- Pays the annual PIX through the charge queue and the contract receivable posting.
create function pg_temp.pay_annual(p_annual uuid,p_payment text) returns void language plpgsql as $$
declare claim jsonb;
begin
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.headers','',true);
 claim:=public.eva_patient_plan_annual_charge_claim('a0000000-0000-4000-8000-000000000001',jsonb_build_object('annualId',p_annual,
  'accountRef','fixture-account','nativeSessionId','ae000000-0000-4000-8000-000000000001','nativeProof',repeat('3',64)));
 perform public.eva_finance_contract_provider_charge_finish((claim#>>'{task,taskId}')::uuid,(claim#>>'{task,leaseId}')::uuid,'CREATED',
  jsonb_build_object('customerId','cus-annual-fixture','paymentId',p_payment,'paymentUrl','https://www.asaas.com/i/'||p_payment,
   'amountCents',(claim#>>'{task,amountCents}')::bigint,'dueDate',claim#>>'{task,dueDate}','externalReference',claim#>>'{task,externalReference}'),null);
 perform public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',jsonb_build_object('eventId',p_payment||'-received',
  'eventType','PAYMENT_RECEIVED','paymentStatus','RECEIVED','category','RECEIVED','paymentId',p_payment,
  'grossAmountCents',(claim#>>'{task,amountCents}')::bigint,'netAmountCents',(claim#>>'{task,amountCents}')::bigint,
  'paymentDate',current_date::text,'externalReference',claim#>>'{task,externalReference}'));
 perform public.eva_finance_asaas_payment_inbox_process(100);
 perform public.eva_finance_contract_receivables_inbox_process('a1000000-0000-4000-8000-000000000001','fixture-account',25);
end; $$;


select pg_temp.as_service();
insert into private.eva_billing_accounts(empresa_id,owner_kind,legal_document,legal_name,gateway,environment,account_ref,api_key_vault_name,status)
 values('a1000000-0000-4000-8000-000000000001','customer','00000000000191','Synthetic seller','asaas','production','fixture-account','fixture/asaas-annual','active');
select pg_temp.approve_annual_offer('ab000000-0000-4000-8000-0000000000a2','DUAL',5990,'ac000000-0000-4000-8000-0000000000a2');
select set_config('test.contract',current_setting('test.patient_prepared')::jsonb->>'contractId',true);
select set_config('test.today',((now() at time zone 'America/Sao_Paulo')::date)::text,true);
select set_config('test.block_end',(((now() at time zone 'America/Sao_Paulo')::date+interval '12 months')::date)::text,true);

select pg_temp.as_holder();
select extensions.is((select p->>'annualCents' from jsonb_array_elements(public.eva_patient_plan_self_context()->'plans') p where p->>'planCode'='DUAL'),
 null,'purchase screen shows no annual price while the flag is off');
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_annual';
select extensions.is((select (p->>'annualCents')::bigint from jsonb_array_elements(public.eva_patient_plan_self_context()->'plans') p where p->>'planCode'='DUAL'),
 57504::bigint,'purchase screen shows the annual price of an approved annual offer');
select extensions.is(pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'kind','PURCHASE','a prepared draft is bought as annual');
select extensions.is((pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'totalCents')::bigint,57504::bigint,'12 x 59,90 x 0,8, no prorated part');
select extensions.is(pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'blockStart',current_setting('test.today'),'the year starts today');
select extensions.is(pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'blockEnd',current_setting('test.block_end'),'and lasts 12 months');

-- An unpaid purchase expires and gives the monthly installment back.
select set_config('test.annual',pg_temp.annual_request(current_setting('test.contract')::uuid,'DUAL',57504,'annual-test-purchase-1')->>'annualId',true);
select pg_temp.as_service();
select extensions.is((select due_date::text from public.eva_finance_installments where contract_id=current_setting('test.contract')::uuid and installment_number=1),
 current_setting('test.block_end'),'the first monthly installment waits for the end of the paid year');
update private.eva_patient_plan_annual_prepayments set quoted_on=current_setting('test.today')::date-3,due_date=current_setting('test.today')::date-3,
 expires_on=current_setting('test.today')::date-2 where id=current_setting('test.annual')::uuid;
select pg_temp.as_holder();
select extensions.is(pg_temp.annual_context(current_setting('test.contract')::uuid)->'pending','null'::jsonb,'the stale purchase expires');
select pg_temp.as_service();
select extensions.is((select due_date::text from public.eva_finance_installments where contract_id=current_setting('test.contract')::uuid and installment_number=1),
 current_setting('test.today'),'the first monthly installment is due today again');

-- Bought and paid.
select pg_temp.as_holder();
select set_config('test.annual',pg_temp.annual_request(current_setting('test.contract')::uuid,'DUAL',57504,'annual-test-purchase-2')->>'annualId',true);
select pg_temp.pay_annual(current_setting('test.annual')::uuid,'pay-annual-purchase');
select extensions.is((select status from private.eva_patient_plan_annual_prepayments where id=current_setting('test.annual')::uuid),'APPLIED','paid annual purchase is applied');
select extensions.is((select status from public.eva_finance_contracts where id=current_setting('test.contract')::uuid),'active','the contract is active');
select extensions.is((select count(*)::integer from private.eva_patient_plan_subscriptions),0,'no monthly subscription during the paid year');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','holder is paying');
select extensions.is(to_char((pg_temp.financial_state()->>'coverageUntil')::timestamptz at time zone 'America/Sao_Paulo','YYYY-MM-DD'),current_setting('test.block_end'),
 'coverage until the end of the paid year (sent to LSX by the validity reconciliation)');
select extensions.is(pg_temp.financial_state()->>'providerPlanId','204','LSX plan of the Duplo');
-- The dependent reserved at checkout joins after payment and gets the same year.
select pg_temp.as_dependent();
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'dependent claims the reserved vacancy');
select pg_temp.as_service();
select extensions.is(to_char((select max(valid_until) from public.eva_clinic_entitlements where client_id='a3000000-0000-4000-8000-000000000002' and source_ref like 'patient-plan:%' and status='ACTIVE')
 at time zone 'America/Sao_Paulo','YYYY-MM-DD'),current_setting('test.block_end'),'dependent coverage is the same paid year');
select extensions.is(pg_temp.financial_state('a3000000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','dependent is paying');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type in ('patient.plan.annual.requested','patient.plan.annual.applied','patient.plan.annual.expired')
 and aggregate_id=current_setting('test.contract')::uuid),4,'requests, expiry and application are audited');
select * from extensions.finish();
rollback;
