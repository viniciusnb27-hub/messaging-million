-- Synthetic database contract only: no patient, provider, or production data.
-- "Cortesia 30 dias" (20261024270200): the LSX import grants 30 free days per
-- client through a service-role RPC; while active the client is PAGANTE as an
-- LSX Individual (203) with no contract or charge; when it ends the state is
-- CANCELADO so LSX is inactivated and the portal offers the normal purchase.
-- The C-Level ends, extends, labels as test or converts it to billing.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_table_privilege('authenticated','private.eva_clinic_courtesies','select')
  and not has_table_privilege('service_role','private.eva_clinic_courtesies','insert')
  and not has_table_privilege('authenticated','private.eva_clinic_courtesy_ledger','select')
  and not has_table_privilege('service_role','private.eva_clinic_courtesy_ledger','select'),'courtesy tables have no API access');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('private.eva_clinic_courtesies'::regclass,
  'private.eva_clinic_courtesy_ledger'::regclass)),'courtesy tables keep RLS');
select ok(has_function_privilege('service_role','public.eva_clinic_courtesy_grant(uuid,integer,text)','execute')
  and not has_function_privilege('authenticated','public.eva_clinic_courtesy_grant(uuid,integer,text)','execute')
  and not has_function_privilege('anon','public.eva_clinic_courtesy_grant(uuid,integer,text)','execute'),
  'only the service role grants');
select ok((select bool_and(has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('anon',p.oid,'execute')
    and not has_function_privilege('service_role',p.oid,'execute') and p.prosecdef and p.proconfig=array['search_path=""'])
  from pg_proc p where p.oid in ('public.eva_clinic_courtesy_list(uuid,uuid[])'::regprocedure,
    'public.eva_clinic_courtesy_client(uuid,uuid)'::regprocedure,
    'public.eva_clinic_courtesy_close(uuid,uuid,text,text)'::regprocedure,
    'public.eva_clinic_courtesy_convert(uuid,uuid,text)'::regprocedure,
    'public.eva_clinic_courtesy_extend(uuid,uuid,integer,text)'::regprocedure,
    'public.eva_clinic_courtesy_mark_test(uuid,uuid,boolean,text)'::regprocedure)),
  'owner RPCs are signed-in definers with an empty search_path');
select is((select count(*)::integer from pg_proc where proname='eva_clinic_courtesy_patch'),0,'the patch helper is removed');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.clinic_courtesy'),false,'the flag starts off');

-- Owner (C-Level), a seller, a staff collaborator (already PAGANTE by the staff
-- courtesy) and an imported patient lead.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('cc010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.courtesy@example.invalid',now(),now()),
 ('cc010000-0000-4000-8000-000000000002','authenticated','authenticated','staff.courtesy@example.invalid',now(),now()),
 ('cc010000-0000-4000-8000-000000000003','authenticated','authenticated','seller.courtesy@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('cc010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('cc010000-0000-4000-8000-000000000002','Synthetic staff',true),
 ('cc010000-0000-4000-8000-000000000003','Synthetic seller',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('cc010000-0000-4000-8000-000000000001','c_level'),('cc010000-0000-4000-8000-000000000002','c_level'),
 ('cc010000-0000-4000-8000-000000000003','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'cc010000-0000-4000-8000-000000000001','cc010000-0000-4000-8000-000000000001','Synthetic courtesy certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('cc010000-0000-4000-8000-000000000001','Synthetic owner','owner.courtesy@example.invalid',null,null,'c_level','active','supabase'),
 ('cc010000-0000-4000-8000-000000000002','Synthetic staff','staff.courtesy@example.invalid','5511999003002','52998224725','c_level','active','supabase'),
 ('cc010000-0000-4000-8000-000000000003','Synthetic seller','seller.courtesy@example.invalid','5511999003003',null,'seller','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('cc020000-0000-4000-8000-000000000001','Courtesy Test','courtesy-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('cc020000-0000-4000-8000-000000000001','cc010000-0000-4000-8000-000000000001','admin',true),
 ('cc020000-0000-4000-8000-000000000001','cc010000-0000-4000-8000-000000000002','admin',true),
 ('cc020000-0000-4000-8000-000000000001','cc010000-0000-4000-8000-000000000003','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('cc030000-0000-4000-8000-000000000001','cc010000-0000-4000-8000-000000000001','cc020000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('cc020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','cc030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('cc040000-0000-4000-8000-000000000001','Synthetic Courtesy','cc010000-0000-4000-8000-000000000001','cc020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('cc050000-0000-4000-8000-000000000001','cc040000-0000-4000-8000-000000000001','Synthetic','cc020000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('cc060000-0000-4000-8000-000000000001','cc020000-0000-4000-8000-000000000001','cc040000-0000-4000-8000-000000000001','cc050000-0000-4000-8000-000000000001','Synthetic imported patient','5511999003001'),
 ('cc060000-0000-4000-8000-000000000002','cc020000-0000-4000-8000-000000000001','cc040000-0000-4000-8000-000000000001','cc050000-0000-4000-8000-000000000001','Synthetic staff','5511999003002');

-- Catalog binds LSX Individual 203 (as in the collaborator benefit test).
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('cc020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'cc010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('cc020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('cc070000-0000-4000-8000-000000000001','cc020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'courtesy-fixture','pa_individual');
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('cc020000-0000-4000-8000-000000000001','cc010000-0000-4000-8000-000000000001',
  'cc070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','courtesy-individual',
  now()-interval '1 day',now()+interval '1 year','courtesy-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
select set_config('request.jwt.claim.role','',true);

create function pg_temp.state(p_client uuid default 'cc060000-0000-4000-8000-000000000001') returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state('cc020000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),p_client) $$;
create function pg_temp.evidence() returns integer language sql as $$
  select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('cc020000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),'cc060000-0000-4000-8000-000000000001') $$;
create function pg_temp.courtesy_id() returns uuid language sql as $$
  select id from private.eva_clinic_courtesies where client_id='cc060000-0000-4000-8000-000000000001' $$;

select is(pg_temp.state()->>'financialStatus','PENDENTE','before any courtesy the patient has no plan');

-- The staff collaborator is already PAGANTE (staff courtesy granted by the owner).
select set_config('request.jwt.claims','{"role":"authenticated","sub":"cc010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_collaborator_benefit_grant('cc020000-0000-4000-8000-000000000001','cc010000-0000-4000-8000-000000000002',
  'Cortesia — equipe interna de teste')->>'status','GRANTED','the staff collaborator is paid by EVA');
reset role;
select is(pg_temp.state('cc060000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','the staff lead is PAGANTE');

-- Grant: service role only, flag on only.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"cc010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select throws_ok($$select public.eva_clinic_courtesy_grant('cc060000-0000-4000-8000-000000000001',30,'Importação LSX')$$,
  '42501',null,'a signed-in user cannot grant');
reset role;
select set_config('request.jwt.claims','',true);
select set_config('request.jwt.claim.role','service_role',true);
select throws_ok($$select public.eva_clinic_courtesy_grant('cc060000-0000-4000-8000-000000000001',30,'Importação LSX')$$,
  '42501','clinic_courtesy_disabled','with the flag off nothing is granted');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('cc020000-0000-4000-8000-000000000001','eva.clinic_courtesy',true);
select throws_ok($$select public.eva_clinic_courtesy_grant('cc060000-0000-4000-8000-000000000001',0,'Importação LSX')$$,
  '22023','clinic_courtesy_days_invalid','days must be 1 to 90');
select throws_ok($$select public.eva_clinic_courtesy_grant('cc060000-0000-4000-8000-000000000001',30,' ')$$,
  '22023','clinic_courtesy_reason_required','a reason is required');
select is(public.eva_clinic_courtesy_grant('cc060000-0000-4000-8000-000000000002',30,'Importação LSX')->>'outcome','SKIPPED',
  'a client already paying is not touched');
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id='cc060000-0000-4000-8000-000000000002'),0,
  'and gets no courtesy row');
select is(pg_temp.state('cc060000-0000-4000-8000-000000000002')->>'planLabel','Cortesia — equipe interna','the payer keeps their plan');
select is(public.eva_clinic_courtesy_grant('cc060000-0000-4000-8000-000000000001',30,'Importação LSX')->>'outcome','GRANTED',
  'the imported patient gets the courtesy');
select is(public.eva_clinic_courtesy_grant('cc060000-0000-4000-8000-000000000001',30,'Importação LSX de novo')->>'replayed','true',
  'granting again is a replay');
select is((select count(*)::integer from private.eva_clinic_courtesies where client_id='cc060000-0000-4000-8000-000000000001'),1,
  'one courtesy per client');
select is((select private.eva_clinic_courtesy_last_day(ends_at)-(now() at time zone 'America/Sao_Paulo')::date
  from private.eva_clinic_courtesies where id=pg_temp.courtesy_id()),29,'30 days counting today');
select set_config('request.jwt.claim.role','',true);

-- Active: PAGANTE as LSX Individual, no charge.
select is(pg_temp.state()->>'financialStatus','PAGANTE','the courtesy client is PAGANTE');
select is(pg_temp.state()->>'providerPlanId','203','as an LSX Individual');
select is(pg_temp.state()->>'billingMode','COURTESY','paid by nobody');
select is(pg_temp.state()->>'canConsultPaid','true','the pronto atendimento opens');
select ok(pg_temp.state()->>'planLabel' ~ '^Cortesia até [0-9]{2}/[0-9]{2}$','the portal shows Cortesia até DD/MM');
select is(pg_temp.evidence(),1,'the PA entitlement is evidence while active');
select is((select count(*)::integer from public.eva_finance_contracts where empresa_id='cc020000-0000-4000-8000-000000000001')
  +(select count(*)::integer from public.eva_finance_installments where empresa_id='cc020000-0000-4000-8000-000000000001')
  +(select count(*)::integer from public.eva_finance_receivables where empresa_id='cc020000-0000-4000-8000-000000000001'),0,
  'no contract, installment or receivable');
select is((select array_agg(action order by occurred_at,id) from private.eva_clinic_courtesy_ledger where courtesy_id=pg_temp.courtesy_id()),
  array['GRANT'],'the grant is in the ledger');
select is((select count(*)::integer from public.eva_commands where command_type='patient.clinic_courtesy.change'
  and aggregate_id=pg_temp.courtesy_id()),1,'and is one audited command');
create temp table active_version as select pg_temp.state()->>'version' as v;
select set_config('test.courtesy',pg_temp.courtesy_id()::text,true);
select set_config('test.ends_before',(select ends_at::text from private.eva_clinic_courtesies where id=pg_temp.courtesy_id()),true);

-- Only the C-Level manages it.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"cc010000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select is(public.eva_clinic_courtesy_list('cc020000-0000-4000-8000-000000000001',array['cc060000-0000-4000-8000-000000000001'::uuid])->>'allowed',
  'false','a seller sees no courtesy');
select throws_ok($$select public.eva_clinic_courtesy_close('cc020000-0000-4000-8000-000000000001',
  current_setting('test.courtesy')::uuid,'Encerrar no teste')$$,'42501',null,'a seller cannot end it');
reset role;

select set_config('request.jwt.claims','{"role":"authenticated","sub":"cc010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
create temp table listed as select public.eva_clinic_courtesy_list('cc020000-0000-4000-8000-000000000001',
  array['cc060000-0000-4000-8000-000000000001'::uuid,'cc060000-0000-4000-8000-000000000002'::uuid]) as v;
select is((select x->'courtesy'->>'status' from jsonb_array_elements((select v->'clients' from listed)) x
  where x->>'clientId'='cc060000-0000-4000-8000-000000000001'),'ATIVA','the client list shows the courtesy');
select is((select x->>'courtesyGoverns' from jsonb_array_elements((select v->'clients' from listed)) x
  where x->>'clientId'='cc060000-0000-4000-8000-000000000001'),'true','as the source of the finance state');
select is((select x->>'billingMode' from jsonb_array_elements((select v->'clients' from listed)) x
  where x->>'clientId'='cc060000-0000-4000-8000-000000000002'),'COURTESY','and tells the staff courtesy apart');
select is((select x->'courtesy' from jsonb_array_elements((select v->'clients' from listed)) x
  where x->>'clientId'='cc060000-0000-4000-8000-000000000002'),'null'::jsonb,'the payer has no 30-day courtesy');
select is(jsonb_array_length(public.eva_clinic_courtesy_list('cc020000-0000-4000-8000-000000000001')->'clients'),1,
  'every courtesy is listed without ids');
select is(jsonb_array_length(public.eva_clinic_courtesy_client('cc020000-0000-4000-8000-000000000001',
  'cc060000-0000-4000-8000-000000000001')->'history'),1,'the client card shows the history');

-- Test label blocks conversion.
select is(public.eva_clinic_courtesy_mark_test('cc020000-0000-4000-8000-000000000001',current_setting('test.courtesy')::uuid,true,
  'Conta de teste interna')->>'testAccount','true','the owner marks a test account');
select throws_ok($$select public.eva_clinic_courtesy_convert('cc020000-0000-4000-8000-000000000001',
  current_setting('test.courtesy')::uuid,'Passa a pagar')$$,'22023','clinic_courtesy_test_account','a test account is not converted');
select is(public.eva_clinic_courtesy_mark_test('cc020000-0000-4000-8000-000000000001',current_setting('test.courtesy')::uuid,false,
  'Não é teste')->>'testAccount','false','the label is removed');

-- Extension.
select is((public.eva_clinic_courtesy_extend('cc020000-0000-4000-8000-000000000001',current_setting('test.courtesy')::uuid,10,
  'Mais dez dias')->>'endsAt')::timestamptz,current_setting('test.ends_before')::timestamptz+interval '10 days',
  'extends from the current end');
reset role;
select is((select valid_until from public.eva_clinic_entitlements where source_ref='clinic-courtesy:'||pg_temp.courtesy_id()::text),
  current_setting('test.ends_before')::timestamptz+interval '10 days','the PA entitlement follows');

-- The date passes: CANCELADO for LSX, normal purchase in the portal.
update private.eva_clinic_courtesies set ends_at=starts_at where id=pg_temp.courtesy_id();
-- 20261026490100: never cut without the Diretoria alert; the worker sweep alerts, then it ends.
select is(pg_temp.state()->>'financialStatus','PAGANTE','without the Diretoria alert the courtesy is not cut');
select private.eva_clinic_courtesy_expiry_sweep('cc020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid);
select is(pg_temp.state()->>'financialStatus','CANCELADO','an expired courtesy is CANCELADO');
select is(pg_temp.state()->>'courtesyStatus','ENCERRADA','as an ended courtesy');
select ok(pg_temp.state()->'providerPlanId'='null'::jsonb and pg_temp.state()->'coverageUntil'='null'::jsonb
  and pg_temp.state()->'contractId'='null'::jsonb,'with no plan, coverage or contract for the LSX reconciliation');
select isnt(pg_temp.state()->>'version',(select v from active_version),'with a new version');
select is(pg_temp.evidence(),0,'and no PA evidence');

-- Extending an expired courtesy restarts from today.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"cc010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_clinic_courtesy_extend('cc020000-0000-4000-8000-000000000001',current_setting('test.courtesy')::uuid,5,
  'Reabrir cinco dias')->>'effectiveStatus','ATIVA','the owner extends an expired courtesy');
reset role;
select is(pg_temp.state()->>'financialStatus','PAGANTE','PAGANTE again');
select is(pg_temp.evidence(),1,'with PA evidence again');

-- Flag off stops new grants only; an active courtesy keeps running (20261025220000).
update private.eva_feature_flag_overrides set enabled=false
 where empresa_id='cc020000-0000-4000-8000-000000000001' and flag_key='eva.clinic_courtesy';
select is(pg_temp.state()->>'financialStatus','PAGANTE','with the flag off the active courtesy is not inactivated');
update private.eva_feature_flag_overrides set enabled=true
 where empresa_id='cc020000-0000-4000-8000-000000000001' and flag_key='eva.clinic_courtesy';

-- Conversion to billing: ends now, no charge.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"cc010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_clinic_courtesy_convert('cc020000-0000-4000-8000-000000000001',current_setting('test.courtesy')::uuid,
  'Passa a pagar o plano')->>'status','CONVERTIDA','the owner converts to billing');
select is(public.eva_clinic_courtesy_close('cc020000-0000-4000-8000-000000000001',current_setting('test.courtesy')::uuid,
  'Encerrar depois')->>'replayed','true','a closed courtesy stays as it is');
select throws_ok($$select public.eva_clinic_courtesy_extend('cc020000-0000-4000-8000-000000000001',
  current_setting('test.courtesy')::uuid,5,'Estender convertida')$$,'22023','clinic_courtesy_not_active','a converted courtesy is not extended');
reset role;
select is(pg_temp.state()->>'courtesyStatus','CONVERTIDA','the portal sees the conversion');
select is(pg_temp.state()->>'financialStatus','CANCELADO','and offers the normal purchase');
select is((select status from public.eva_clinic_entitlements where source_ref='clinic-courtesy:'||pg_temp.courtesy_id()::text),
  'EXPIRED','the PA entitlement expires');
select is((select count(*)::integer from public.eva_finance_contracts where empresa_id='cc020000-0000-4000-8000-000000000001')
  +(select count(*)::integer from public.eva_finance_installments where empresa_id='cc020000-0000-4000-8000-000000000001'),0,
  'conversion creates no contract or charge');
select is((select array_agg(action order by occurred_at,id) from private.eva_clinic_courtesy_ledger where courtesy_id=pg_temp.courtesy_id()),
  array['GRANT','MARK_TEST','UNMARK_TEST','EXTEND','EXTEND','CONVERT'],'every change is in the ledger');

-- Records are protected.
select throws_ok($$update private.eva_clinic_courtesies set status='ATIVA',closed_at=null,close_reason=null,closed_by_user_id=null$$,
  '42501',null,'a closed courtesy cannot be reopened');
select throws_ok($$delete from private.eva_clinic_courtesies$$,'42501',null,'courtesies are not deleted');
select throws_ok($$update private.eva_clinic_courtesy_ledger set reason='x'$$,'42501',null,'the ledger is append-only');

select * from finish();
rollback;
