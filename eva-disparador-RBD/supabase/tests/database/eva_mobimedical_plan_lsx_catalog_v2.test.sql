-- Synthetic catalog-v2 contract: Family 89.90 / 3 lives / LSX 206.
-- Database-only; all rows are rolled back and no provider is contacted.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
select set_config('request.jwt.claim.role','service_role',true);

insert into auth.users(id,email) values
 ('b0000000-0000-4000-8000-000000000001','catalog-owner@example.invalid')
on conflict do nothing;
insert into public.profiles(id,active) values
 ('b0000000-0000-4000-8000-000000000001',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('b0000000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'b0000000-0000-4000-8000-000000000001','b0000000-0000-4000-8000-000000000001','Synthetic catalog-v2 rollback fixture')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.crm_empresas(id,name,slug,active) values
 ('b1000000-0000-4000-8000-000000000001','Catalog fixture','catalog-v2-fixture',true);
insert into public.eva_products(id,code,name,status,sales_enabled,billing_enabled)
 values('b2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.catalog_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('b1000000-0000-4000-8000-000000000001','00000000000191','Catalog fixture',now(),'b0000000-0000-4000-8000-000000000001');
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;

-- The historical Family offer remains 99.90/4 and is not the current v2 mapping.
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('b3000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','mobimedical','Family v1','monthly',9990,true,'patient-fixture','pa_familiar', current_setting('test.catalog_product_id')::uuid);
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('b3000000-0000-4000-8000-000000000002','b1000000-0000-4000-8000-000000000001','mobimedical','Family v2','monthly',8990,true,'eva_mobimedical_plan_control','pa_familiar', current_setting('test.catalog_product_id')::uuid);

-- Sealed financial approvals are synthetic evidence; the catalog approval is separate.
update public.eva_finance_offers o set sale_approval=jsonb_build_object('version',case when o.id='b3000000-0000-4000-8000-000000000001' then 'v1' else 'v2' end,'commandId',case when o.id='b3000000-0000-4000-8000-000000000001' then 'b4000000-0000-4000-8000-000000000001' else 'b4000000-0000-4000-8000-000000000002' end,'validFrom',now()-interval '1 day','validUntil',now()+interval '1 year','offerHash',private.eva_finance_offer_sale_hash(o),'legalIdentityHash',(select encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex') from public.eva_finance_tenant_legal_identities li where li.empresa_id=o.empresa_id));
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values
 ('b4000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',current_setting('test.catalog_product_id')::uuid,'finance.offer.sale-binding.approve','finance.offer','b3000000-0000-4000-8000-000000000001','catalog-v1','{}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','b0000000-0000-4000-8000-000000000001'),
 ('b4000000-0000-4000-8000-000000000002','b1000000-0000-4000-8000-000000000001',current_setting('test.catalog_product_id')::uuid,'finance.offer.sale-binding.approve','finance.offer','b3000000-0000-4000-8000-000000000002','catalog-v2','{}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','b0000000-0000-4000-8000-000000000001');
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 select o.empresa_id,o.sale_product_id,'finance.offer',o.id,'finance.offer.sale-binding.approved','CLEVEL_DECISION',o.sale_approval,c.id,'b0000000-0000-4000-8000-000000000001'
 from public.eva_finance_offers o join public.eva_commands c on c.id=(o.sale_approval->>'commandId')::uuid;

insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
 values('b3000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',current_setting('test.catalog_product_id')::uuid,'FAMILY',9990,4,'b4000000-0000-4000-8000-000000000001','v1','b0000000-0000-4000-8000-000000000001');
select public.eva_finance_approve_patient_plan_offer('b1000000-0000-4000-8000-000000000001','b0000000-0000-4000-8000-000000000001','b3000000-0000-4000-8000-000000000002',current_setting('test.catalog_product_id')::uuid,'FAMILY','synthetic catalog v2','v2',now()-interval '1 day',now()+interval '1 year','catalog-v2-approval','Synthetic catalog approval; rollback only');

select extensions.is((select amount_cents from private.eva_patient_plan_offer_terms where offer_id='b3000000-0000-4000-8000-000000000002'),8990::bigint,'v2 Family is R$89.90');
select extensions.is((select total_lives from private.eva_patient_plan_offer_terms where offer_id='b3000000-0000-4000-8000-000000000002'),3,'v2 Family has holder plus two dependents');
select extensions.is((select provider_plan_id from private.eva_patient_plan_offer_terms where offer_id='b3000000-0000-4000-8000-000000000002'),206,'v2 Family maps to LSX plan 206');
select extensions.is((select total_lives from private.eva_patient_plan_offer_terms where offer_id='b3000000-0000-4000-8000-000000000001'),4,'historical Family capacity remains four');
select extensions.is((select amount_cents from private.eva_patient_plan_offer_terms where offer_id='b3000000-0000-4000-8000-000000000001'),9990::bigint,'historical Family price remains R$99.90');
select extensions.is(private.eva_patient_plan_current_offer_id('b1000000-0000-4000-8000-000000000001',current_setting('test.catalog_product_id')::uuid,'FAMILY'),'b3000000-0000-4000-8000-000000000002'::uuid,'current Family selects approved v2');
select extensions.is((select count(*)::integer from public.eva_commands where command_type='patient.plan.catalog.approve' and aggregate_id='b3000000-0000-4000-8000-000000000002'),1,'catalog approval is emitted once');
select extensions.is((select count(*)::integer from private.eva_patient_plan_offer_terms where offer_id='b3000000-0000-4000-8000-000000000002'),1,'catalog binding is unique');
select extensions.is(pg_catalog.has_table_privilege('authenticated','private.eva_patient_plan_offer_terms','SELECT'),false,'catalog terms remain private');
select * from extensions.finish();
rollback;
