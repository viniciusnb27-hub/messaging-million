-- Plano anual com 20% de desconto, renovação sobre um mensal pago (20261024270600).
-- Sintético, tudo volta no rollback, nenhum efeito de provedor. Fixture: a mesma do
-- eva_patient_plan_upgrade_prorata (Duplo pago, assinatura mensal, próxima cobrança já emitida).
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
select set_config('test.expected_family',private.eva_patient_plan_prorata_cents(3000,
 current_setting('test.cycle_end')::date-current_setting('test.today')::date,current_setting('test.cycle_end')::date-current_setting('test.cycle_start')::date)::text,true);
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


-- ── Pure calculation: same cases as tests/unit/patient-plan-pricing.test.ts ─
select extensions.is(private.eva_patient_plan_annual_cents(3990),38304::bigint,'Individual: 12 x 39,90 x 0,8');
select extensions.is(private.eva_patient_plan_annual_cents(5990),57504::bigint,'Duplo: 12 x 59,90 x 0,8');
select extensions.is(private.eva_patient_plan_annual_cents(8990),86304::bigint,'Familiar: 12 x 89,90 x 0,8');
select extensions.is(private.eva_patient_plan_annual_cents(10890),104544::bigint,'Familiar + 1');
select extensions.is(private.eva_patient_plan_annual_cents(12790),122784::bigint,'Familiar + 2');
select extensions.is(private.eva_patient_plan_annual_cents(1),10::bigint,'half a cent rounds up');

-- ── Catalog: annual offers only through the official RPCs, never without an approving owner ─
select extensions.is(private.eva_patient_plan_annual_catalog_seed('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid)->>'reason',
 'approving_actor_missing','without a C-Level allowed to activate, nothing is created');
select extensions.is((select count(*)::integer from private.eva_patient_plan_annual_offers),0,'no annual offer was created');
select pg_temp.as_holder();
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_annual';
select extensions.is(jsonb_array_length(pg_temp.annual_context(current_setting('test.contract')::uuid)->'options'),0,'no approved annual offer, no annual option');
select pg_temp.as_service();
select pg_temp.approve_annual_offer('ab000000-0000-4000-8000-0000000000a2','DUAL',5990,'ac000000-0000-4000-8000-0000000000a2');
select pg_temp.approve_annual_offer('ab000000-0000-4000-8000-0000000000a3','FAMILY',8990,'ac000000-0000-4000-8000-0000000000a3');
select pg_temp.approve_annual_offer('ab000000-0000-4000-8000-0000000000a4','FAMILY_PLUS_1',10890,'ac000000-0000-4000-8000-0000000000a4');

-- ── Flag off ─
update private.eva_feature_flag_defaults set enabled=false where flag_key='eva.patient_plan_annual';
select pg_temp.as_holder();
select extensions.is(pg_temp.annual_context(current_setting('test.contract')::uuid),'{"enabled":false,"externalEffects":false}'::jsonb,'annual starts off by flag');
select extensions.throws_ok($q$select pg_temp.annual_request(current_setting('test.contract')::uuid,'DUAL',57504,'annual-test-flag-off-1')$q$,
 '42501','patient_plan_annual_disabled','flag off refuses the request');
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_annual';

-- ── Renewal quote on a paid monthly Duplo ─
select set_config('test.block_end',((current_setting('test.cycle_start')::date+interval '13 months')::date)::text,true);
select extensions.is(pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'kind','RENEWAL','paid monthly contract renews as annual');
select extensions.is((pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'totalCents')::bigint,57504::bigint,'same plan: only the annual price');
select extensions.is((pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'savingsCents')::bigint,14376::bigint,'economy in reais: 12 x 59,90 - 575,04');
select extensions.is(pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'blockStart',current_setting('test.cycle_end'),
 'the paid year starts where the paid month ends');
select extensions.is(pg_temp.annual_option(current_setting('test.contract')::uuid,'DUAL')->>'blockEnd',current_setting('test.block_end'),'and lasts 12 months');
select extensions.is((pg_temp.annual_option(current_setting('test.contract')::uuid,'FAMILY')->>'totalCents')::bigint,
 86304+current_setting('test.expected_family')::bigint,'more lives: annual of the new plan plus the prorated difference of the current month');
select extensions.is((select count(*)::integer from jsonb_array_elements(pg_temp.annual_context(current_setting('test.contract')::uuid)->'options') o where o->>'planCode'='INDIVIDUAL'),0,
 'no annual with fewer lives');
select extensions.is((select count(*)::integer from jsonb_array_elements(pg_temp.annual_context(current_setting('test.contract')::uuid)->'options') o where o->>'planCode'='FAMILY_PLUS_1'),0,
 'Familiar + 1 still needs its own flag');

-- ── Request (Familiar annual) ─
select extensions.throws_ok($q$select pg_temp.annual_request(current_setting('test.contract')::uuid,'FAMILY',86304,'annual-test-stale-quote')$q$,
 '40001','patient_plan_annual_quote_changed','a value the holder did not see is refused');
select set_config('test.annual_total',(86304+current_setting('test.expected_family')::bigint)::text,true);
select set_config('test.annual',pg_temp.annual_request(current_setting('test.contract')::uuid,'FAMILY',current_setting('test.annual_total')::bigint,'annual-test-family-1')->>'annualId',true);
select extensions.is(pg_temp.annual_request(current_setting('test.contract')::uuid,'FAMILY',current_setting('test.annual_total')::bigint,'annual-test-family-1')->>'replayed',
 'true','same key replays');
select extensions.is(pg_temp.annual_request(current_setting('test.contract')::uuid,'FAMILY',current_setting('test.annual_total')::bigint,'annual-test-family-2')->>'annualId',
 current_setting('test.annual'),'same choice with a new key: the same PIX');
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_upgrade_prorata';
select extensions.is((select o->>'reason' from jsonb_array_elements(public.eva_patient_plan_upgrade_context(current_setting('test.contract')::uuid)->'options') o where o->>'planCode'='FAMILY'),
 'UPGRADE_PENDING','an open annual request blocks a separate upgrade PIX');
select pg_temp.as_service();
select extensions.is((select g.kind||':'||n.installment_number||':'||n.amount_cents from private.eva_patient_plan_annual_prepayments a
 join public.eva_finance_installments n on n.id=a.installment_id join private.eva_finance_contract_provider_charges g on g.installment_id=a.installment_id
 where a.id=current_setting('test.annual')::uuid),'PLAN_ANNUAL:100001:'||current_setting('test.annual_total'),'one avulsa installment and one PIX for the whole amount');

-- ── Paid: the year takes effect ─
select pg_temp.pay_annual(current_setting('test.annual')::uuid,'pay-annual-renewal');
select extensions.is((select status from private.eva_patient_plan_annual_prepayments where id=current_setting('test.annual')::uuid),'APPLIED','paid annual is applied');
select extensions.is((select to_char(e.valid_from at time zone 'America/Sao_Paulo','YYYY-MM-DD')||'>'||to_char(e.valid_until at time zone 'America/Sao_Paulo','YYYY-MM-DD')
 from private.eva_patient_plan_annual_prepayments a join public.eva_clinic_entitlements e on e.id=a.entitlement_id where a.id=current_setting('test.annual')::uuid),
 current_setting('test.cycle_end')||'>'||current_setting('test.block_end'),'holder PA coverage for the paid year');
select extensions.is(private.eva_patient_plan_effective(current_setting('test.contract')::uuid)->>'planCode','FAMILY','annual with more lives changes the plan');
select extensions.is(pg_temp.financial_state()->>'providerPlanId','206','LSX gets the Familiar plan');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','holder keeps paying coverage');
select extensions.is((select amount_cents from private.eva_patient_plan_subscriptions),8990::bigint,'after the year the subscription charges the Familiar monthly');
select extensions.ok(private.eva_patient_plan_annual_covers(current_setting('test.contract')::uuid,current_setting('test.cycle_end')::date),'the next monthly due date is inside the paid year');
select extensions.ok(not private.eva_patient_plan_annual_covers(current_setting('test.contract')::uuid,current_setting('test.block_end')::date),'the block end is the first unpaid day');
select pg_temp.as_holder();
select extensions.is((select c->>'paymentUrl' from jsonb_array_elements(public.eva_patient_plan_financial_context()->'contracts') c
 where c->>'contractId'=current_setting('test.contract')),null,'the monthly charge Asaas pre-issued inside the year is never offered to pay');

-- ── Worker: the Asaas subscription waits for the end of the year ─
select pg_temp.as_service();
select set_config('test.move',public.eva_patient_plan_annual_provider_claim('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'fixture-account',10)::text,true);
select extensions.is(current_setting('test.move')::jsonb#>>'{subscriptions,0,nextDueDate}',current_setting('test.block_end'),'next due date at the end of the year');
select extensions.is((current_setting('test.move')::jsonb#>>'{subscriptions,0,amountCents}')::bigint,8990::bigint,'with the Familiar monthly');
select extensions.is(current_setting('test.move')::jsonb#>>'{subscriptions,0,clearFrom}',current_setting('test.cycle_end'),'pending charges from the block start are cleared');
select extensions.throws_ok(format($q$select public.eva_patient_plan_annual_provider_finish('%s','%s','UPDATED','{"subscriptionId":"sub-upgrade-fixture","amountCents":8990,"nextDueDate":"2000-01-01"}'::jsonb)$q$,
 current_setting('test.move')::jsonb#>>'{subscriptions,0,taskId}',current_setting('test.move')::jsonb#>>'{subscriptions,0,leaseId}'),
 '22023','plan_annual_receipt_invalid','a receipt with another due date is refused');
select extensions.is(public.eva_patient_plan_annual_provider_finish((current_setting('test.move')::jsonb#>>'{subscriptions,0,taskId}')::uuid,(current_setting('test.move')::jsonb#>>'{subscriptions,0,leaseId}')::uuid,
 'UPDATED',jsonb_build_object('subscriptionId','sub-upgrade-fixture','amountCents',8990,'nextDueDate',current_setting('test.block_end'),'deletedPaymentIds',jsonb_build_array('pay-upgrade-next')))->>'status',
 'DONE','Asaas moved the subscription');
-- Asaas confirms the deletion of the pre-issued charge.
select pg_temp.event('upgrade-next-deleted','pay-upgrade-next',current_setting('test.cycle_end')::date,'PAYMENT_DELETED','PENDING','OBSERVE');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select status from private.eva_patient_plan_subscription_periods where provider_payment_id='pay-upgrade-next'),'CANCELLED','the deleted charge is recorded');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','a deleted charge inside the paid year never cancels the holder');

-- ── Upgrade during the paid year: the annual difference, prorated ─
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_family_extra';
select extensions.is((select count(*)::integer from jsonb_array_elements(private.eva_patient_plan_upgrade_quote(current_setting('test.contract')::uuid,'FAMILY_PLUS_1',current_setting('test.today')::date)->'lines') l
 where (l->>'annual')::boolean and (l->>'amountCents')::bigint=104544-86304),1,'the future paid year is charged the full annual difference');
select extensions.is((private.eva_patient_plan_upgrade_quote(current_setting('test.contract')::uuid,'FAMILY_PLUS_1',current_setting('test.today')::date)->>'prorataCents')::bigint,
 (104544-86304)+private.eva_patient_plan_prorata_cents(1900,current_setting('test.cycle_end')::date-current_setting('test.today')::date,
  current_setting('test.cycle_end')::date-current_setting('test.cycle_start')::date),'plus the monthly difference of the days left this month');

-- ── Expiry of an unpaid annual request ─
select pg_temp.as_holder();
select set_config('test.annual2',pg_temp.annual_request(current_setting('test.contract')::uuid,'FAMILY',
 (pg_temp.annual_option(current_setting('test.contract')::uuid,'FAMILY')->>'totalCents')::bigint,'annual-test-renew-2')->>'annualId',true);
select pg_temp.as_service();
select extensions.is((select block_start::text from private.eva_patient_plan_annual_prepayments where id=current_setting('test.annual2')::uuid),
 current_setting('test.block_end'),'a second annual starts when the first ends');
update private.eva_patient_plan_annual_prepayments set quoted_on=current_setting('test.today')::date-3,due_date=current_setting('test.today')::date-3,
 expires_on=current_setting('test.today')::date-2 where id=current_setting('test.annual2')::uuid;
select extensions.is((public.eva_patient_plan_annual_provider_claim('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'fixture-account',10)->>'expired')::integer,
 1,'the worker expires the stale request');
select extensions.is((select a.status||':'||n.status from private.eva_patient_plan_annual_prepayments a join public.eva_finance_installments n on n.id=a.installment_id
 where a.id=current_setting('test.annual2')::uuid),'EXPIRED:cancelled','its installment is cancelled');

-- ── Grants, RLS ─
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_annual_request(uuid,text,bigint,text)','EXECUTE'),false,'anonymous request denied');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_annual_charge_claim(uuid,jsonb)','EXECUTE'),false,'browser cannot lease a charge');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_annual_provider_claim(uuid,uuid,text,integer)','EXECUTE'),false,'browser cannot lease provider work');
select extensions.is(pg_catalog.has_table_privilege('authenticated','private.eva_patient_plan_annual_prepayments','SELECT'),false,'annual prepayments are not exposed');
select extensions.ok((select bool_and(relrowsecurity) from pg_class where oid in ('private.eva_patient_plan_annual_prepayments'::regclass,'private.eva_patient_plan_annual_offers'::regclass)),
 'annual tables have RLS on');
select * from extensions.finish();
rollback;
