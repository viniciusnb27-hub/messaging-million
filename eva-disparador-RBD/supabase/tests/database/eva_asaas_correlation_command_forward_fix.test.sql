-- Isolated synthetic success/replay fixture. No provider calls, all rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into public.eva_reason_codes(code,domain,title,risk_class) values
 ('SYSTEM_RECONCILIATION','SYSTEM','Synthetic reconciliation','HIGH') on conflict(code) do nothing;
insert into auth.users(id,email) values('12000000-0000-4000-8000-000000000001','correlation-owner@example.invalid');
insert into public.profiles(id,active) values('12000000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values('12000000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values(true,'12000000-0000-4000-8000-000000000001','Synthetic correlation owner');
insert into public.crm_empresas(id,name,slug) values('22000000-0000-4000-8000-000000000001','Correlation fixture','correlation-command-fixture');
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
values('22000000-0000-4000-8000-000000000001','12000000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(id,code,name,status,sales_enabled,billing_enabled)
values('32000000-0000-4000-8000-000000000001','CORRELATION_FIXTURE','Synthetic product','active',true,false);
insert into public.pipelines(id,name,owner_id,empresa_id)
values('42000000-0000-4000-8000-000000000001','Correlation fixture','12000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values('43000000-0000-4000-8000-000000000001','42000000-0000-4000-8000-000000000001','Qualified','22000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
values('44000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001','42000000-0000-4000-8000-000000000001','43000000-0000-4000-8000-000000000001','Synthetic beneficiary','5511999999999');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,source_lead_id,legacy_source,legacy_id)
values('52000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001','person','Synthetic customer','44000000-0000-4000-8000-000000000001','test','correlation-customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
values('62000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000001','44000000-0000-4000-8000-000000000001','SYNTHETIC-CORRELATION','active',3990,'test','correlation-contract');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,external_charge_id,legacy_source,legacy_id)
values('72000000-0000-4000-8000-000000000001','22000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000001',1,current_date+1,3990,'pending','synthetic-payment-id','test','correlation-installment');
create function pg_temp.register_correlation(amount bigint default 3990,
 product_id uuid default '32000000-0000-4000-8000-000000000001',
 installment_id uuid default '72000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select public.eva_finance_register_asaas_payment_correlation(
 '22000000-0000-4000-8000-000000000001','synthetic-account','synthetic-payment-id',
 '62000000-0000-4000-8000-000000000001',installment_id,
 product_id,'44000000-0000-4000-8000-000000000001','PA',amount,
 'synthetic-external-reference',null,null,'synthetic-correlation-key','Synthetic operator reconciliation',
 '12000000-0000-4000-8000-000000000001'); $$;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
create temp table correlation_before as select
 (select count(*) from public.eva_finance_payments) payments,
 (select count(*) from public.eva_clinic_entitlements) entitlements;
select extensions.throws_ok($$select pg_temp.register_correlation(3990,'32000000-0000-4000-8000-000000000099')$$,'22023','Commercial correlation is not receivable','missing product is explicitly denied before creating a command');
select extensions.throws_ok($$select pg_temp.register_correlation(3990,'32000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000099')$$,'22023','Commercial correlation is not receivable','missing installment is explicitly denied before creating a command');
select extensions.lives_ok($$select pg_temp.register_correlation()$$,'real command insert passes catalog FK and uppercase status constraint');
create temp table correlation_result as select pg_temp.register_correlation() result;
select extensions.is((select result->>'replayed' from correlation_result),'true','same correlation is replayed');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_payment_correlations where empresa_id='22000000-0000-4000-8000-000000000001'),1,'only one canonical correlation');
select extensions.is((select count(*)::integer from public.eva_commands where empresa_id='22000000-0000-4000-8000-000000000001' and command_type='finance.asaas.correlation.register'),1,'replay does not duplicate command');
select extensions.is((select count(*)::integer from public.eva_event_ledger where empresa_id='22000000-0000-4000-8000-000000000001' and event_type='finance.asaas.correlation.registered'),1,'success and replay retain exactly one canonical event');
select extensions.ok((select e.causation_id=c.id and e.actor_user_id=c.actor_user_id
 from public.eva_event_ledger e join public.eva_commands c on c.id=e.causation_id
 where e.empresa_id='22000000-0000-4000-8000-000000000001' and e.event_type='finance.asaas.correlation.registered'),'event is bound to the command and authenticated actor');
select extensions.is((select status from public.eva_commands where empresa_id='22000000-0000-4000-8000-000000000001' and command_type='finance.asaas.correlation.register'),'EXECUTED','command uses canonical executed status');
select extensions.is((select actor_user_id::text from public.eva_commands where empresa_id='22000000-0000-4000-8000-000000000001' and command_type='finance.asaas.correlation.register'),'12000000-0000-4000-8000-000000000001','canonical actor is recorded');
select extensions.throws_ok($$select pg_temp.register_correlation(3991)$$,'23505','Asaas correlation identity conflict','replay with changed amount remains denied');
select extensions.ok((select payments=(select count(*) from public.eva_finance_payments) and entitlements=(select count(*) from public.eva_clinic_entitlements) from correlation_before),'correlation creates no payment or benefit');
select extensions.ok(not has_function_privilege('authenticated','public.eva_finance_register_asaas_payment_correlation(uuid,text,text,uuid,uuid,uuid,uuid,text,bigint,text,integer,timestamp with time zone,text,text,uuid)','EXECUTE'),'RPC stays service only');
select extensions.ok(position('private.eva_resolve_profile_user_id(p_actor_user_id)' in pg_get_functiondef('public.eva_finance_register_asaas_payment_correlation(uuid,text,text,uuid,uuid,uuid,uuid,text,bigint,text,integer,timestamp with time zone,text,text,uuid)'::regprocedure))>0,'auth subject uses existing profile normalization');
select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select extensions.throws_ok($$select pg_temp.register_correlation()$$,'42501','Service role required','non-service callers remain denied');
select * from extensions.finish();
rollback;
