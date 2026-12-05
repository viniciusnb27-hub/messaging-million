-- Isolated full-schema exercise of the local billing control.  It never
-- calls Asaas or a clinic provider and is rolled back in its entirety.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.eva_reason_codes(code,domain,title,risk_class) values
  ('CLEVEL_DECISION','GOVERNANCE','Synthetic C-Level decision','HIGH')
on conflict(code) do nothing;
insert into auth.users(id,email) values
  ('11100000-0000-4000-8000-000000000001','billing-owner@example.invalid');
insert into public.profiles(id,active) values
  ('11100000-0000-4000-8000-000000000001',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
  ('11100000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values(true,'11100000-0000-4000-8000-000000000001','Synthetic billing owner');
insert into public.crm_empresas(id,name,slug,active) values
  ('21100000-0000-4000-8000-000000000001','Billing fixture','billing-fixture',true);
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode)
values('21100000-0000-4000-8000-000000000001','asaas','live');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
values('21100000-0000-4000-8000-000000000001','12345678000190','Synthetic legal entity',now(),'11100000-0000-4000-8000-000000000001');
create temp table billing_product as
select id
  from public.eva_products
 where code='MOBIMEDICAL'
   and status='active';
select extensions.is(
  (select count(*)::integer from billing_product),
  1,
  'the canonical active MobiMedical product exists exactly once'
);
insert into public.eva_finance_offers(id,empresa_id,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
select '41100000-0000-4000-8000-000000000001',
       '21100000-0000-4000-8000-000000000001',
       'Synthetic MobiMedical offer',
       'monthly',
       3990,
       true,
       'test',
       'billing-offer',
       id
  from billing_product;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
create temp table billing_binding as select public.eva_finance_approve_offer_sale_binding(
  '21100000-0000-4000-8000-000000000001','11100000-0000-4000-8000-000000000001',
  '41100000-0000-4000-8000-000000000001',(select id from billing_product),
  'test','billing-v1',now()-interval '1 minute',now()+interval '1 hour','synthetic-binding','Synthetic approved binding') result;
select extensions.throws_ok($$select public.eva_mobimedical_billing_set('21100000-0000-4000-8000-000000000001','11100000-0000-4000-8000-000000000001',true,false,'billing-no-ack','missing acknowledgement')$$,'22023','mobimedical_billing_explicit_approval_required','activation requires an explicit acknowledgement');
create temp table before_effects as select
  (select count(*) from public.eva_commands where command_type='product.mobimedical.billing.set') commands,
  (select count(*) from public.eva_event_ledger where event_type='product.mobimedical.billing.changed') events,
  (select count(*) from public.eva_finance_payments) payments,
  (select count(*) from public.eva_clinic_entitlements) entitlements;
create temp table activation as select public.eva_mobimedical_billing_set(
  '21100000-0000-4000-8000-000000000001','11100000-0000-4000-8000-000000000001',true,true,'billing-enable','Reviewed production billing scope') result;
select extensions.is((select billing_enabled from public.eva_products where code='MOBIMEDICAL'),true,'one eligible company can enable the global product billing gate');
select extensions.is((select result->>'enabled' from activation),'true','command returns enabled receipt');
select extensions.is((select count(*) from public.eva_commands where command_type='product.mobimedical.billing.set'),(select commands+1 from before_effects),'one audited command is recorded');
select extensions.is((select count(*) from public.eva_event_ledger where event_type='product.mobimedical.billing.changed'),(select events+1 from before_effects),'one audit event is recorded');
select extensions.ok((select payments=(select count(*) from public.eva_finance_payments) and entitlements=(select count(*) from public.eva_clinic_entitlements) from before_effects),'billing control creates neither payment nor clinical benefit');
select extensions.is(public.eva_mobimedical_billing_set('21100000-0000-4000-8000-000000000001','11100000-0000-4000-8000-000000000001',true,true,'billing-enable','Reviewed production billing scope')->>'commandId',(select result->>'commandId' from activation),'identical idempotent replay returns the same command');
select extensions.throws_ok($$select public.eva_mobimedical_billing_set('21100000-0000-4000-8000-000000000001','11100000-0000-4000-8000-000000000001',true,true,'billing-enable','Changed reason')$$,'23505','mobimedical_billing_idempotency_conflict','the idempotency key binds the complete decision payload');
update public.eva_finance_offers set amount_cents=4990 where id='41100000-0000-4000-8000-000000000001';
select extensions.throws_ok($$select public.eva_mobimedical_billing_set('21100000-0000-4000-8000-000000000001','11100000-0000-4000-8000-000000000001',true,true,'billing-stale','Stale offer must not activate')$$,'22023','mobimedical_billing_scope_ambiguous','changed offer invalidates the commercial scope');
select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select extensions.throws_ok($$select public.eva_mobimedical_billing_set('21100000-0000-4000-8000-000000000001','11100000-0000-4000-8000-000000000001',false,false,'billing-disable','Non-service transport denied')$$,'42501','mobimedical_billing_clevel_required','browser cannot invoke the billing command directly');
select * from extensions.finish();
rollback;
