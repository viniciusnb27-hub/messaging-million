-- Upgrade com valor proporcional (20261024270500). Sintético, tudo volta no rollback,
-- nenhum efeito de provedor. Fixture: o mesmo paciente/oferta de
-- eva_patient_plan_retry_due_date (Duplo pago, assinatura mensal criada).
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

-- ── Paid Duplo contract: subscription created, first cycle RECEIVED ───────
select set_config('test.claim',pg_temp.subscription('claim',current_setting('test.patient_prepared')::jsonb)::text,true);
select set_config('test.context',pg_temp.subscription('context',current_setting('test.claim')::jsonb)::text,true);
select set_config('test.receipt',(current_setting('test.context')::jsonb||jsonb_build_object(
 'accountRef','fixture-account','subscriptionId','sub-upgrade-fixture','customerId','cus-upgrade-fixture',
 'cycle','MONTHLY','billingType','PIX','firstPayment',jsonb_build_object('paymentId','pay-upgrade-first','invoiceUrl','https://www.asaas.com/i/upgrade-first',
  'amountCents',5990,'dueDate',current_setting('test.context')::jsonb->>'dueDate','externalReference',current_setting('test.context')::jsonb->>'externalReference',
  'subscriptionId','sub-upgrade-fixture','customerId','cus-upgrade-fixture')))::text,true);
select extensions.is(pg_temp.subscription('finish',current_setting('test.receipt')::jsonb)->>'status','CREATED','fixture: monthly subscription created');
create function pg_temp.event(p_event_id text,p_payment text,p_due date,p_type text,p_status text,p_category text,p_amount bigint default 5990,p_extra jsonb default '{}') returns jsonb language sql as $$
 select public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',
 jsonb_build_object('eventId',p_event_id,'eventType',p_type,'paymentId',p_payment,'paymentStatus',p_status,'category',p_category,
  'grossAmountCents',p_amount,'netAmountCents',p_amount,'paymentDate',current_date::text,'externalReference',current_setting('test.context')::jsonb->>'externalReference',
  'subscriptionId','sub-upgrade-fixture','customerId','cus-upgrade-fixture','dueDate',p_due::text,
  'paymentUrl','https://www.asaas.com/i/'||p_payment)||p_extra); $$;
select pg_temp.event('upgrade-first-received','pay-upgrade-first',(current_setting('test.context')::jsonb->>'dueDate')::date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','fixture: holder pays the Duplo');
-- Asaas already issued the next cycle's charge (5990) before any upgrade.
select pg_temp.event('upgrade-next-created','pay-upgrade-next',((current_setting('test.context')::jsonb->>'dueDate')::date+interval '1 month')::date,'PAYMENT_CREATED','PENDING','OBSERVE');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select n.amount_cents from private.eva_patient_plan_subscription_periods p join public.eva_finance_installments n on n.id=p.installment_id
 where p.provider_payment_id='pay-upgrade-next'),5990::bigint,'fixture: next cycle charge correlated at the Duplo price');

select pg_temp.as_service();
select pg_temp.approve_fixture_plan('ab000000-0000-4000-8000-000000000003','FAMILY',8990,3,206,'ac000000-0000-4000-8000-000000000003','ac000000-0000-4000-8000-000000000013');
select pg_temp.approve_fixture_plan('ab000000-0000-4000-8000-000000000004','FAMILY_PLUS_1',10890,4,206,'ac000000-0000-4000-8000-000000000004','ac000000-0000-4000-8000-000000000014');
select set_config('test.contract',current_setting('test.patient_prepared')::jsonb->>'contractId',true);
select set_config('test.today',((now() at time zone 'America/Sao_Paulo')::date)::text,true);
select set_config('test.cycle_start',current_setting('test.context')::jsonb->>'dueDate',true);
select set_config('test.cycle_end',(((current_setting('test.context')::jsonb->>'dueDate')::date+interval '1 month')::date)::text,true);

-- ── Pure calculation: same cases as tests/unit/patient-plan-pricing.test.ts ─
select extensions.is(private.eva_patient_plan_prorata_cents(2000,15,30),1000::bigint,'2000 x 15/30 = 1000');
select extensions.is(private.eva_patient_plan_prorata_cents(2000,1,30),67::bigint,'last day of a 30-day cycle rounds 66,67 up to 67');
select extensions.is(private.eva_patient_plan_prorata_cents(1,1,2),1::bigint,'half a cent rounds up');
select extensions.is(private.eva_patient_plan_prorata_cents(3000,14,28),1500::bigint,'February of 28 days');
select extensions.is(private.eva_patient_plan_prorata_cents(3000,7,31),677::bigint,'month of 31 days');
select extensions.is(private.eva_patient_plan_prorata_cents(2000,30,30),2000::bigint,'first day is the whole difference');
select extensions.throws_ok($q$select private.eva_patient_plan_prorata_cents(100,31,30)$q$,'22023','patient_plan_prorata_invalid','remaining days beyond the cycle are refused');

-- ── Flag off ──────────────────────────────────────────────────────────────
select pg_temp.as_holder();
create function pg_temp.upgrade_context() returns jsonb language sql as $$
 select public.eva_patient_plan_upgrade_context(current_setting('test.contract')::uuid); $$;
create function pg_temp.upgrade_request(p_code text,p_amount bigint,p_key text) returns jsonb language sql as $$
 select public.eva_patient_plan_upgrade_request(current_setting('test.contract')::uuid,p_code,p_amount,p_key); $$;
select extensions.is(pg_temp.upgrade_context(),'{"enabled":false,"externalEffects":false}'::jsonb,'upgrade starts off by flag');
select extensions.throws_ok($q$select pg_temp.upgrade_request('FAMILY',100,'upgrade-test-flag-off-1')$q$,'42501','patient_plan_upgrade_disabled','flag off refuses the request');
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_upgrade_prorata';

-- ── Quote ─────────────────────────────────────────────────────────────────
select extensions.is(pg_temp.upgrade_context()->>'currentPlanCode','DUAL','context names the current plan');
select extensions.is((pg_temp.upgrade_context()->>'currentMonthlyCents')::bigint,5990::bigint,'current monthly is the subscription price');
select extensions.is((select count(*)::integer from jsonb_array_elements(pg_temp.upgrade_context()->'options') o where o->>'planCode' in ('INDIVIDUAL','DUAL')),0,
 'only plans with more lives are offered (downgrade stays at the next cycle)');
select extensions.is((select count(*)::integer from jsonb_array_elements(pg_temp.upgrade_context()->'options') o where o->>'planCode'='FAMILY_PLUS_1'),0,
 'Familiar + 1 needs its own flag');
select set_config('test.expected_family',private.eva_patient_plan_prorata_cents(3000,
 current_setting('test.cycle_end')::date-current_setting('test.today')::date,current_setting('test.cycle_end')::date-current_setting('test.cycle_start')::date)::text,true);
select extensions.is((select (o->>'prorataCents')::bigint from jsonb_array_elements(pg_temp.upgrade_context()->'options') o where o->>'planCode'='FAMILY'),
 current_setting('test.expected_family')::bigint,'Duplo -> Familiar: 3000 x days left / days of the cycle');
select extensions.is((select (o->>'monthlyCents')::bigint from jsonb_array_elements(pg_temp.upgrade_context()->'options') o where o->>'planCode'='FAMILY'),
 8990::bigint,'next months at the Familiar price');
select extensions.is(pg_temp.upgrade_context()->>'cycleEnd',current_setting('test.cycle_end'),'cycle ends at the next due date');
select pg_temp.as_service();
select extensions.is((private.eva_patient_plan_upgrade_quote(current_setting('test.contract')::uuid,'FAMILY',(current_setting('test.cycle_end')::date-1))->>'prorataCents')::bigint,
 private.eva_patient_plan_prorata_cents(3000,1,current_setting('test.cycle_end')::date-current_setting('test.cycle_start')::date),'last day of the cycle: one day');
select extensions.is(private.eva_patient_plan_upgrade_quote(current_setting('test.contract')::uuid,'FAMILY',current_setting('test.cycle_end')::date)->>'reason',
 'PAYMENT_REQUIRED','after the paid cycle there is nothing to prorate');
-- A February cycle and a 31-day cycle (period dates moved inside this transaction).
update private.eva_patient_plan_subscription_periods set due_date='2027-02-01',coverage_until='2027-03-01'::timestamp at time zone 'America/Sao_Paulo'
 where provider_payment_id='pay-upgrade-first';
select extensions.is((private.eva_patient_plan_upgrade_quote(current_setting('test.contract')::uuid,'FAMILY','2027-02-15')->>'prorataCents')::bigint,1500::bigint,
 'February: 3000 x 14/28');
update private.eva_patient_plan_subscription_periods set due_date='2026-12-01',coverage_until='2027-01-01'::timestamp at time zone 'America/Sao_Paulo'
 where provider_payment_id='pay-upgrade-first';
select extensions.is((private.eva_patient_plan_upgrade_quote(current_setting('test.contract')::uuid,'FAMILY','2026-12-25')#>>'{lines,0,cycleDays}')::integer,31,
 '31-day cycle');
select extensions.is((private.eva_patient_plan_upgrade_quote(current_setting('test.contract')::uuid,'FAMILY','2026-12-25')->>'prorataCents')::bigint,677::bigint,
 '31-day cycle: 3000 x 7/31');
update private.eva_patient_plan_subscription_periods set due_date=current_setting('test.cycle_start')::date,
 coverage_until=current_setting('test.cycle_end')::date::timestamp at time zone 'America/Sao_Paulo' where provider_payment_id='pay-upgrade-first';

-- ── Request ───────────────────────────────────────────────────────────────
select pg_temp.as_holder();
select extensions.throws_ok(format($q$select pg_temp.upgrade_request('FAMILY',%s,'upgrade-test-stale-quote')$q$,current_setting('test.expected_family')::bigint+1),
 '40001','patient_plan_upgrade_quote_changed','a value the holder did not see is refused');
select extensions.throws_ok($q$select pg_temp.upgrade_request('INDIVIDUAL',100,'upgrade-test-downgrade')$q$,'22023','patient_plan_upgrade_invalid','downgrade is not an upgrade');
select set_config('test.request',pg_temp.upgrade_request('FAMILY',current_setting('test.expected_family')::bigint,'upgrade-test-family-1')::text,true);
select extensions.is((current_setting('test.request')::jsonb->>'prorataCents')::bigint,current_setting('test.expected_family')::bigint,'request keeps the quoted value');
select set_config('test.upgrade',current_setting('test.request')::jsonb->>'upgradeId',true);
select pg_temp.as_service();
select extensions.is((select status from private.eva_patient_plan_upgrades where id=current_setting('test.upgrade')::uuid),'AWAITING_PAYMENT','upgrade waits for the PIX');
select extensions.is((select n.installment_number||':'||n.status||':'||n.amount_cents||':'||n.legacy_source from public.eva_finance_installments n
 join private.eva_patient_plan_upgrades u on u.installment_id=n.id where u.id=current_setting('test.upgrade')::uuid),
 '100001:pending:'||current_setting('test.expected_family')||':eva_patient_plan_upgrade','one avulsa installment outside the cycle numbering');
select extensions.is((select g.kind||':'||g.status||':'||g.due_date from private.eva_finance_contract_provider_charges g
 join private.eva_patient_plan_upgrades u on u.installment_id=g.installment_id where u.id=current_setting('test.upgrade')::uuid),
 'PLAN_UPGRADE:PENDING:'||current_setting('test.today'),'one PIX charge due today in the existing charge queue');
select extensions.is((select amount_cents from private.eva_patient_plan_subscriptions),5990::bigint,'nothing changes before the PIX is paid');
select extensions.is(private.eva_patient_plan_effective(current_setting('test.contract')::uuid)->>'totalLives','2','vacancies open only after payment');
select pg_temp.as_holder();
select extensions.is(pg_temp.upgrade_request('FAMILY',current_setting('test.expected_family')::bigint,'upgrade-test-family-1')->>'replayed','true','same key replays');
select extensions.is(pg_temp.upgrade_request('FAMILY',current_setting('test.expected_family')::bigint,'upgrade-test-family-2')->>'upgradeId',
 current_setting('test.upgrade'),'same choice with a new key returns the same upgrade, never a second PIX');
select extensions.throws_ok($q$select pg_temp.upgrade_request('FAMILY',1,'upgrade-test-family-1')$q$,'23505','patient_plan_upgrade_idempotency_conflict','a key cannot change its payload');
select extensions.is((select count(*)::integer from private.eva_patient_plan_upgrades),1,'one upgrade, one installment, one PIX');
select extensions.is((select (o->>'reason') from jsonb_array_elements(pg_temp.upgrade_context()->'options') o where o->>'planCode'='FAMILY'),'UPGRADE_PENDING','portal shows the pending PIX');
select extensions.is(pg_temp.upgrade_context()#>>'{pending,upgradeId}',current_setting('test.upgrade'),'context returns the pending upgrade');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','an unpaid upgrade PIX never makes the holder late');
select pg_temp.as_dependent();
select extensions.throws_ok(format($q$select pg_temp.upgrade_request('FAMILY',%s,'upgrade-test-dependent')$q$,current_setting('test.expected_family')),
 '42501','patient_contract_access_denied','a dependent cannot upgrade the holder plan');

-- ── PIX issued by the checkout Edge (service role + native proof) ─────────
select pg_temp.as_service();
create function pg_temp.charge_claim(p_actor uuid default 'a0000000-0000-4000-8000-000000000001',p_proof text default repeat('3',64),p_session text default 'ae000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select public.eva_patient_plan_upgrade_charge_claim(p_actor,jsonb_build_object('upgradeId',current_setting('test.upgrade'),'accountRef','fixture-account',
  'nativeSessionId',p_session,'nativeProof',p_proof)); $$;
select extensions.throws_ok($q$select pg_temp.charge_claim('a0000000-0000-4000-8000-000000000002',repeat('4',64),'ae000000-0000-4000-8000-000000000002')$q$,
 '42501','patient_plan_upgrade_access_denied','only the holder who asked issues the PIX');
select set_config('test.charge',pg_temp.charge_claim()::text,true);
select extensions.is(current_setting('test.charge')::jsonb->>'status','DISPATCH','first claim may POST once');
select extensions.is((current_setting('test.charge')::jsonb#>>'{task,amountCents}')::bigint,current_setting('test.expected_family')::bigint,'task carries the quoted value');
select extensions.is(pg_temp.charge_claim()->>'status','IN_PROGRESS','a second click waits for the lease');
select public.eva_finance_contract_provider_charge_finish((current_setting('test.charge')::jsonb#>>'{task,taskId}')::uuid,(current_setting('test.charge')::jsonb#>>'{task,leaseId}')::uuid,
 'CREATED',jsonb_build_object('customerId','cus-upgrade-fixture','paymentId','pay-upgrade-prorata','paymentUrl','https://www.asaas.com/i/upgrade-prorata',
  'amountCents',current_setting('test.expected_family')::bigint,'dueDate',current_setting('test.today'),'externalReference',current_setting('test.charge')::jsonb#>>'{task,externalReference}'),null);
select extensions.is(pg_temp.charge_claim()->>'paymentUrl','https://www.asaas.com/i/upgrade-prorata','the same PIX comes back afterwards');
select pg_temp.as_holder();
select extensions.is(pg_temp.upgrade_context()#>>'{pending,paymentUrl}','https://www.asaas.com/i/upgrade-prorata','portal shows the PIX link');

-- ── PIX received: receivable posted, upgrade applied ──────────────────────
select pg_temp.as_service();
select public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',jsonb_build_object('eventId','upgrade-prorata-received',
 'eventType','PAYMENT_RECEIVED','paymentStatus','RECEIVED','category','RECEIVED','paymentId','pay-upgrade-prorata',
 'grossAmountCents',current_setting('test.expected_family')::bigint,'netAmountCents',current_setting('test.expected_family')::bigint,
 'paymentDate',current_date::text,'externalReference',current_setting('test.charge')::jsonb#>>'{task,externalReference}'));
select public.eva_finance_asaas_payment_inbox_process(100);
select public.eva_finance_contract_receivables_inbox_process('a1000000-0000-4000-8000-000000000001','fixture-account',25);
select extensions.is((select status from private.eva_finance_asaas_event_inbox where event_id='upgrade-prorata-received'),'PROCESSED','the PIX is posted as a contract receivable');
select extensions.is((select count(*)::integer from public.eva_clinic_entitlements e join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id
 join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-upgrade-prorata'),0,'the prorated PIX creates no extra clinical coverage');
select extensions.is((select status from private.eva_patient_plan_upgrades where id=current_setting('test.upgrade')::uuid),'APPLIED','paid upgrade is applied');
select extensions.is(private.eva_patient_plan_effective(current_setting('test.contract')::uuid)->>'planCode','FAMILY','the contract is now Familiar');
select extensions.is(private.eva_patient_plan_effective(current_setting('test.contract')::uuid)->>'totalLives','3','the new vacancy is open');
select extensions.is((select commercial_snapshot#>>'{patientPlan,planCode}' from public.eva_finance_contracts where id=current_setting('test.contract')::uuid),'DUAL',
 'the accepted snapshot stays the sale evidence');
select extensions.is((select amount_cents from private.eva_patient_plan_subscriptions),8990::bigint,'the subscription expects the Familiar from the next cycle');
select extensions.is((select n.amount_cents||':'||k.expected_amount_cents from private.eva_patient_plan_subscription_periods p join public.eva_finance_installments n on n.id=p.installment_id
 join private.eva_finance_asaas_payment_correlations k on k.installment_id=n.id where p.provider_payment_id='pay-upgrade-next'),'8990:8990',
 'the next cycle charge already issued moves to the new monthly');
select extensions.is((select n.amount_cents from private.eva_patient_plan_subscription_periods p join public.eva_finance_installments n on n.id=p.installment_id
 where p.provider_payment_id='pay-upgrade-first'),5990::bigint,'the paid cycle never changes');
select extensions.is(pg_temp.financial_state()->>'planCode','FAMILY','LSX projection: plan Familiar');
select extensions.is(pg_temp.financial_state()->>'providerPlanId','206','LSX projection: LSX plan 206');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','holder keeps paying coverage');
select extensions.is((select provider_sync_status from private.eva_patient_plan_upgrades where id=current_setting('test.upgrade')::uuid),'PENDING','Asaas subscription value update is queued');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type in ('patient.plan.upgrade.requested','patient.plan.upgrade.applied')
 and aggregate_id=current_setting('test.contract')::uuid),2,'request and application are audited');
-- A late event of the old cycle (5990) is not a subscription mismatch any more.
select pg_temp.event('upgrade-first-confirmed-late','pay-upgrade-first',current_setting('test.cycle_start')::date,'PAYMENT_CONFIRMED','CONFIRMED','CONFIRMED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.isnt((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='upgrade-first-confirmed-late'),
 'canonical_subscription_mismatch_or_cancelled','an old-cycle event keeps its own amount');
select pg_temp.as_holder();
select extensions.is((select (c->>'dependentSlots')::integer from jsonb_array_elements(public.eva_patient_plan_self_context()->'contracts') c
 where c->>'contractId'=current_setting('test.contract')),2,'portal shows two dependent vacancies');
select extensions.is((select c->>'planCode' from jsonb_array_elements(public.eva_patient_plan_financial_context()->'contracts') c
 where c->>'contractId'=current_setting('test.contract')),'FAMILY','portal shows the Familiar');
select extensions.is((select (c->>'amountCents')::bigint from jsonb_array_elements(public.eva_patient_plan_financial_context()->'contracts') c
 where c->>'contractId'=current_setting('test.contract')),8990::bigint,'portal shows the new monthly');
select extensions.is(public.eva_patient_plan_dependent_slot_assign(current_setting('test.contract')::uuid,2,'39053344705','upgrade-test-slot-2-assign','11987654321')->>'assigned',
 'true','the holder fills the new vacancy');

-- ── Asaas subscription value (worker) ─────────────────────────────────────
select pg_temp.as_service();
select set_config('test.sync',public.eva_patient_plan_upgrade_provider_claim('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'fixture-account',10)::text,true);
select extensions.is(jsonb_array_length(current_setting('test.sync')::jsonb->'subscriptions'),1,'one subscription value update leased');
select extensions.is((current_setting('test.sync')::jsonb#>>'{subscriptions,0,amountCents}')::bigint,8990::bigint,'the value sent is the new monthly');
select extensions.is(jsonb_array_length(public.eva_patient_plan_upgrade_provider_claim('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'fixture-account',10)->'subscriptions'),
 0,'a live lease is not handed out twice');
select extensions.throws_ok(format($q$select public.eva_patient_plan_upgrade_provider_finish('%s',gen_random_uuid(),'UPDATED','{}'::jsonb)$q$,current_setting('test.upgrade')),
 '42501','plan_upgrade_lease_lost','a foreign lease cannot finish');
select extensions.is(public.eva_patient_plan_upgrade_provider_finish((current_setting('test.sync')::jsonb#>>'{subscriptions,0,taskId}')::uuid,(current_setting('test.sync')::jsonb#>>'{subscriptions,0,leaseId}')::uuid,
 'UPDATED',jsonb_build_object('subscriptionId','sub-upgrade-fixture','amountCents',8990,'status','ACTIVE'))->>'status','DONE','Asaas echoed the new monthly');
select extensions.is(public.eva_patient_plan_upgrade_provider_finish((current_setting('test.sync')::jsonb#>>'{subscriptions,0,taskId}')::uuid,(current_setting('test.sync')::jsonb#>>'{subscriptions,0,leaseId}')::uuid,
 'UPDATED',jsonb_build_object('subscriptionId','sub-upgrade-fixture','amountCents',8990,'status','ACTIVE'))->>'replayed','true','finish replay is idempotent');

-- ── Second upgrade in the same cycle: only the new difference ─────────────
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_family_extra';
select pg_temp.as_holder();
select set_config('test.expected_plus',private.eva_patient_plan_prorata_cents(10890-8990,
 current_setting('test.cycle_end')::date-current_setting('test.today')::date,current_setting('test.cycle_end')::date-current_setting('test.cycle_start')::date)::text,true);
select extensions.is((select (o->>'prorataCents')::bigint from jsonb_array_elements(pg_temp.upgrade_context()->'options') o where o->>'planCode'='FAMILY_PLUS_1'),
 current_setting('test.expected_plus')::bigint,'Familiar -> Familiar + 1: 1900 x days left / days of the cycle');
select extensions.is((select count(*)::integer from jsonb_array_elements(pg_temp.upgrade_context()->'options') o where o->>'planCode'='FAMILY'),0,
 'the current plan is no longer an option');
select set_config('test.request2',pg_temp.upgrade_request('FAMILY_PLUS_1',current_setting('test.expected_plus')::bigint,'upgrade-test-plus-1')::text,true);
select pg_temp.as_service();
select extensions.is((select from_plan_code||'>'||to_plan_code||':'||from_monthly_cents from private.eva_patient_plan_upgrades
 where id=(current_setting('test.request2')::jsonb->>'upgradeId')::uuid),'FAMILY>FAMILY_PLUS_1:8990','second upgrade starts from the applied one');
select extensions.is((select installment_number from public.eva_finance_installments n join private.eva_patient_plan_upgrades u on u.installment_id=n.id
 where u.id=(current_setting('test.request2')::jsonb->>'upgradeId')::uuid),100002,'second avulsa installment number');

-- ── Expiry: unpaid request closes, its installment is cancelled ───────────
update private.eva_patient_plan_upgrades set quoted_on=current_setting('test.today')::date-3,due_date=current_setting('test.today')::date-3,
 expires_on=current_setting('test.today')::date-2 where id=(current_setting('test.request2')::jsonb->>'upgradeId')::uuid;
select extensions.is((public.eva_patient_plan_upgrade_provider_claim('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'fixture-account',10)->>'expired')::integer,
 1,'the worker expires the stale request');
select extensions.is((select u.status||':'||n.status||':'||g.status from private.eva_patient_plan_upgrades u join public.eva_finance_installments n on n.id=u.installment_id
 join private.eva_finance_contract_provider_charges g on g.installment_id=u.installment_id where u.id=(current_setting('test.request2')::jsonb->>'upgradeId')::uuid),
 'EXPIRED:cancelled:REVIEW','installment cancelled and the never-sent PIX stopped');
select pg_temp.as_holder();
select extensions.is(pg_temp.upgrade_context()->'pending','null'::jsonb,'nothing pending after expiry; a new quote is possible');

-- ── Asaas ainda no valor antigo (20261026490200, revisão de 25/10 item 15) ─
-- The applied Familiar upgrade has not reached the Asaas subscription yet: Asaas
-- still charges the Duplo. The holder never becomes late for paying it.
select pg_temp.as_service();
update private.eva_patient_plan_upgrades set provider_sync_status='PENDING',provider_synced_at=null
 where id=current_setting('test.upgrade')::uuid;
select pg_temp.event('upgrade-next-received-old','pay-upgrade-next',current_setting('test.cycle_end')::date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select status from private.eva_finance_asaas_event_inbox where event_id='upgrade-next-received-old'),'PROCESSED',
 'the old monthly received while Asaas is not updated is posted');
select extensions.is((select n.status||':'||n.amount_cents||':'||k.expected_amount_cents from private.eva_patient_plan_subscription_periods p
 join public.eva_finance_installments n on n.id=p.installment_id join private.eva_finance_asaas_payment_correlations k on k.installment_id=n.id
 where p.provider_payment_id='pay-upgrade-next'),'paid:5990:5990','the cycle takes the amount Asaas charged and is paid');
select extensions.is((select (evidence->>'differenceCents')::bigint from public.eva_data_quality_issues
 where entity_id=current_setting('test.upgrade')::uuid and issue_code='patient_plan_upgrade_old_value_accepted' and status='OPEN'),3000::bigint,
 'the Diretoria sees the difference the Eva did not charge');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','the holder stays PAGANTE');
-- A new cycle Asaas created at the old value before the update is also accepted.
select pg_temp.event('upgrade-after-received-old','pay-upgrade-after',(current_setting('test.cycle_start')::date+interval '2 months')::date,
 'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select n.status||':'||n.amount_cents from private.eva_patient_plan_subscription_periods p
 join public.eva_finance_installments n on n.id=p.installment_id where p.provider_payment_id='pay-upgrade-after'),'paid:5990',
 'a new cycle at the old value is created, accepted and paid');
-- Alert before the 10 attempts.
update private.eva_patient_plan_upgrades set provider_attempts=3 where id=current_setting('test.upgrade')::uuid;
select extensions.is((select status from public.eva_data_quality_issues where entity_id=current_setting('test.upgrade')::uuid
 and issue_code='patient_plan_upgrade_subscription_sync_delayed'),'OPEN','the 3rd failed attempt alerts the Diretoria');
select extensions.ok((private.eva_system_health_signals()->'critical') @> '[{"key":"finance:upgrade_sync_delayed"}]','on the health panel too');
update private.eva_patient_plan_upgrades set provider_sync_status='DONE',provider_synced_at=now() where id=current_setting('test.upgrade')::uuid;
select extensions.is((select status from public.eva_data_quality_issues where entity_id=current_setting('test.upgrade')::uuid
 and issue_code='patient_plan_upgrade_subscription_sync_delayed'),'RESOLVED','DONE closes the alert');
-- Once Asaas is updated (DONE), the old value is a real mismatch again.
select pg_temp.event('upgrade-late-old','pay-upgrade-late',(current_setting('test.cycle_start')::date+interval '3 months')::date,
 'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='upgrade-late-old'),
 'canonical_subscription_mismatch_or_cancelled','after DONE the old value is held for review');

-- ── Grants, RLS ───────────────────────────────────────────────────────────
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_upgrade_request(uuid,text,bigint,text)','EXECUTE'),false,'anonymous request denied');
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_upgrade_context(uuid)','EXECUTE'),false,'anonymous context denied');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_upgrade_charge_claim(uuid,jsonb)','EXECUTE'),false,'browser cannot lease a charge');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_upgrade_provider_claim(uuid,uuid,text,integer)','EXECUTE'),false,'browser cannot lease provider work');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_upgrade_provider_finish(uuid,uuid,text,jsonb,text)','EXECUTE'),false,'browser cannot finish provider work');
select extensions.is(pg_catalog.has_table_privilege('authenticated','private.eva_patient_plan_upgrades','SELECT'),false,'upgrades are not exposed');
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_patient_plan_upgrades'::regclass),'upgrades have RLS on');
select extensions.is((select provolatile::text||prosecdef::text from pg_proc where oid='private.eva_patient_plan_effective(uuid)'::regprocedure),'sfalse',
 'effective plan helper is SECURITY INVOKER');
select * from extensions.finish();
rollback;
