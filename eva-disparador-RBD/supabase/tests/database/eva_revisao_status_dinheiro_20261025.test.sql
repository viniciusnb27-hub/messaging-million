-- Synthetic database contract only: no patient, provider, or production data.
-- Revisão de 25/10 (itens 2 e 6):
--  * 20261026490000: INADIMPLENTE -> SUSPENSO depois da carência (padrão 10 dias, configurável)
--    -> LSX inativa pela reconciliação; CANCELADO não muda.
--  * 20261026490100: cortesia vencendo nunca corta sozinha sem o alerta da Diretoria (7 dias
--    antes); "paga por fora (sem cobrança pela Eva)" mantém o acesso; cortesia que termina sem
--    pagamento vira OPORTUNIDADE.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Contrato ─────────────────────────────────────────────────────────────────────────────
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_client_status_settings'::regclass)
  and not has_table_privilege('authenticated','private.eva_client_status_settings','select')
  and (select relrowsecurity from pg_class where oid='private.eva_clinic_courtesy_expiry_alerts'::regclass)
  and not has_table_privilege('service_role','private.eva_clinic_courtesy_expiry_alerts','select'),'new tables are private with RLS');
select extensions.ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""'] and not has_function_privilege('anon',p.oid,'execute'))
  from pg_proc p where p.oid in ('public.eva_client_status_grace_set(uuid,integer,text)'::regprocedure,
    'public.eva_client_status_settings(uuid)'::regprocedure,
    'public.eva_clinic_courtesy_paid_externally_set(uuid,uuid,boolean,text)'::regprocedure)),
  'Diretoria RPCs are definers with an empty search_path and no anon');
select extensions.ok(not has_function_privilege('service_role','public.eva_client_status_grace_set(uuid,integer,text)','execute')
  and not has_function_privilege('service_role','public.eva_clinic_courtesy_paid_externally_set(uuid,uuid,boolean,text)','execute'),
  'the Diretoria RPCs need a signed-in user');
select extensions.ok(not has_function_privilege(r,f,'execute'),format('%s cannot run %s',r,f))
  from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_client_status_grace_days(uuid)','private.eva_clinic_courtesy_expiry_sweep(uuid,uuid)',
    'private.eva_clinic_courtesy_effective_end(private.eva_clinic_courtesies)']) f;
select extensions.ok(position('eva_client_status_grace_days' in
  pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure))>0,'the status resolver reads the grace period');
select extensions.ok(position('eva_clinic_courtesy_expiry_sweep' in
  pg_get_functiondef('public.eva_clinic_courtesy_lsx_claim(uuid,uuid,integer)'::regprocedure))>0,'the LSX worker emits the alerts first');

-- ── Fixture: Diretoria, outsider, quatro clientes ────────────────────────────────────────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('e4010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.revisao@example.invalid',now(),now()),
 ('e4010000-0000-4000-8000-000000000002','authenticated','authenticated','outsider.revisao@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('e4010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('e4010000-0000-4000-8000-000000000002','Synthetic outsider',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('e4010000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'e4010000-0000-4000-8000-000000000001','e4010000-0000-4000-8000-000000000001','Synthetic revisão certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('e4010000-0000-4000-8000-000000000001','Synthetic owner','owner.revisao@example.invalid',null,null,'c_level','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('e4020000-0000-4000-8000-000000000001','Revisão Status','revisao-status',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('e4020000-0000-4000-8000-000000000001','e4010000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.empresa','e4020000-0000-4000-8000-000000000001',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values ('e4040000-0000-4000-8000-000000000001','Synthetic Revisão','e4010000-0000-4000-8000-000000000001','e4020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('e4050000-0000-4000-8000-000000000001','e4040000-0000-4000-8000-000000000001','Synthetic','e4020000-0000-4000-8000-000000000001');
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('e4030000-0000-4000-8000-000000000001','e4010000-0000-4000-8000-000000000001','e4020000-0000-4000-8000-000000000001','Synthetic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('e4020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','e4030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('e4060000-0000-4000-8000-000000000001','e4020000-0000-4000-8000-000000000001','e4040000-0000-4000-8000-000000000001','e4050000-0000-4000-8000-000000000001','Synthetic courtesy late alert','5511999440001'),
 ('e4060000-0000-4000-8000-000000000002','e4020000-0000-4000-8000-000000000001','e4040000-0000-4000-8000-000000000001','e4050000-0000-4000-8000-000000000001','Synthetic paid externally','5511999440002'),
 ('e4060000-0000-4000-8000-000000000003','e4020000-0000-4000-8000-000000000001','e4040000-0000-4000-8000-000000000001','e4050000-0000-4000-8000-000000000001','Synthetic overdue','5511999440003'),
 ('e4060000-0000-4000-8000-000000000004','e4020000-0000-4000-8000-000000000001','e4040000-0000-4000-8000-000000000001','e4050000-0000-4000-8000-000000000001','Synthetic courtesy on time','5511999440004');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('e4020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'e4010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('e4020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('e4070000-0000-4000-8000-000000000001','e4020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'revisao-fixture','pa_individual');

create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end; $$;
create function pg_temp.state(p_client uuid) returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,p_client) $$;
create function pg_temp.st(p_client uuid) returns text language sql as $$
  select s.status from public.eva_client_status(current_setting('test.empresa')::uuid,array[p_client]) s $$;
create function pg_temp.detail(p_client uuid) returns jsonb language sql as $$
  select s.detail from public.eva_client_status(current_setting('test.empresa')::uuid,array[p_client]) s $$;
create function pg_temp.sweep() returns jsonb language sql as $$
  select private.eva_clinic_courtesy_expiry_sweep(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid) $$;
create function pg_temp.courtesy(p_client uuid) returns private.eva_clinic_courtesies language sql as $$
  select * from private.eva_clinic_courtesies where client_id=p_client and status='ATIVA' $$;
create function pg_temp.today() returns date language sql as $$ select (now() at time zone 'America/Sao_Paulo')::date $$;

select pg_temp.as_service();
select extensions.is(public.eva_finance_approve_patient_plan_offer('e4020000-0000-4000-8000-000000000001','e4010000-0000-4000-8000-000000000001',
  'e4070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','revisao-individual',
  now()-interval '1 day',now()+interval '1 year','revisao-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','fixture: Individual offer approved');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values
 ('e4020000-0000-4000-8000-000000000001','eva.clinic_courtesy',true),
 ('e4020000-0000-4000-8000-000000000001','eva.lsx_status_autoapply',true);

-- Diretoria liga três cortesias de 30 dias.
select pg_temp.as_user('e4010000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.is((select count(*)::integer from jsonb_array_elements(public.eva_clinic_courtesy_set(current_setting('test.empresa')::uuid,
  array['e4060000-0000-4000-8000-000000000001','e4060000-0000-4000-8000-000000000002','e4060000-0000-4000-8000-000000000004']::uuid[],
  true,'Fixture da revisão',30)->'results') r where r->>'outcome'='GRANTED'),3,'fixture: three 30-day courtesies');
reset role;
select pg_temp.as_service();

-- ═══ Item 6: cortesia vencendo ══════════════════════════════════════════════════════════
select extensions.is((pg_temp.sweep()->>'alerts')::integer,0,'30 days ahead: no alert yet');
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000001'),'CORTESIA','an active courtesy is CORTESIA');

-- No prazo: faltando exatamente 7 dias, o alerta sai e o fim continua o mesmo (sem ressincronizar a LSX).
update private.eva_clinic_courtesies set ends_at=now()+interval '7 days' where client_id='e4060000-0000-4000-8000-000000000004' and status='ATIVA';
create temp table on_time_before as select pg_temp.state('e4060000-0000-4000-8000-000000000004') s;
select extensions.is((pg_temp.sweep()->>'alerts')::integer,1,'7 days before the end the Diretoria is alerted');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues where empresa_id=current_setting('test.empresa')::uuid
  and entity_type='clinic.courtesy' and issue_code='clinic_courtesy_ending_soon' and status='OPEN'),1,'one Diretoria item');
select extensions.ok((select not (evidence ? 'cpf') and not (evidence ? 'name') and not (evidence ? 'phone') and evidence->>'action' like 'Cortesia vence%'
  from public.eva_data_quality_issues where entity_id=(pg_temp.courtesy('e4060000-0000-4000-8000-000000000004')).id),
  'the item carries ids, dates and the action in PT-BR, no personal data');
select extensions.is(pg_temp.state('e4060000-0000-4000-8000-000000000004')->>'version',(select s->>'version' from on_time_before),
  'an alert on time keeps the same end and the same version');
select extensions.ok((private.eva_system_health_signals()->'critical') @> '[{"key":"courtesy:ending_soon"}]','the alert is on the health panel');
select extensions.is((pg_temp.sweep()->>'alerts')::integer,0,'the sweep is idempotent');

-- Atrasado: numa cortesia de 30 dias o alerta saiu só 2 dias antes; a Diretoria ganha os 7 dias.
alter table private.eva_clinic_courtesies disable trigger eva_clinic_courtesies_guard;
update private.eva_clinic_courtesies set starts_at=now()-interval '28 days',ends_at=now()+interval '2 days'
 where client_id='e4060000-0000-4000-8000-000000000001' and status='ATIVA';
alter table private.eva_clinic_courtesies enable trigger eva_clinic_courtesies_guard;
select pg_temp.sweep();
select extensions.is((pg_temp.state('e4060000-0000-4000-8000-000000000001')->>'coverageUntil')::timestamptz,now()+interval '7 days'-interval '1 hour',
  'a late alert pushes the end to 7 days after it');
select extensions.is((select valid_until from public.eva_clinic_entitlements
  where source_ref='clinic-courtesy:'||(pg_temp.courtesy('e4060000-0000-4000-8000-000000000001')).id::text),now()+interval '7 days'-interval '1 hour',
  'the pronto atendimento follows the same end');

-- Sem alerta, a data sozinha não corta.
delete from private.eva_clinic_courtesy_expiry_alerts where client_id='e4060000-0000-4000-8000-000000000001';
update private.eva_clinic_courtesies set ends_at=starts_at where client_id='e4060000-0000-4000-8000-000000000001' and status='ATIVA';
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000001'),'CORTESIA','past the date without an alert: still CORTESIA');
select extensions.is(pg_temp.state('e4060000-0000-4000-8000-000000000001')->>'financialStatus','PAGANTE','and LSX keeps it active');
select extensions.is(pg_temp.state('e4060000-0000-4000-8000-000000000001')->>'courtesyExpiryAlertPending','true','flagged as waiting for the alert');
select extensions.ok((pg_temp.state('e4060000-0000-4000-8000-000000000001')->>'coverageUntil')::timestamptz>now()+interval '27 days',
  'with a rolling LSX validity, so LSX does not expire it either');
-- O alerta sai: agora sim termina, e vira OPORTUNIDADE (nunca CANCELADO).
select pg_temp.sweep();
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000001'),'OPORTUNIDADE','after the alert an ended courtesy is OPORTUNIDADE');
select extensions.is(pg_temp.detail('e4060000-0000-4000-8000-000000000001')->>'lsx_active','false','inactive in LSX');
select extensions.is(lsx.p->>'financialStatus','CANCELADO','the LSX projection inactivates it')
  from (select private.eva_clinic_lsx_status_projection(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,
    'e4060000-0000-4000-8000-000000000001') p) lsx;

-- Paga por fora (sem cobrança pela Eva).
select pg_temp.as_user('e4010000-0000-4000-8000-000000000002');
set local role authenticated;
select extensions.throws_ok($$select public.eva_clinic_courtesy_paid_externally_set('e4020000-0000-4000-8000-000000000001',
  'e4060000-0000-4000-8000-000000000002',true,'Paga a clínica direto')$$,'42501',null,'only the Diretoria marks paid externally');
reset role;
select pg_temp.as_user('e4010000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.throws_ok($$select public.eva_clinic_courtesy_paid_externally_set('e4020000-0000-4000-8000-000000000001',
  'e4060000-0000-4000-8000-000000000002',true,' ')$$,'22023','clinic_courtesy_reason_required','a reason is required');
select extensions.is(public.eva_clinic_courtesy_paid_externally_set('e4020000-0000-4000-8000-000000000001',
  'e4060000-0000-4000-8000-000000000002',true,'Paga a clínica direto')->>'outcome','PAID_EXTERNALLY','the Diretoria marks paid externally');
select extensions.is(public.eva_clinic_courtesy_paid_externally_set('e4020000-0000-4000-8000-000000000001',
  'e4060000-0000-4000-8000-000000000002',true,'De novo')->>'replayed','true','marking again is a replay');
reset role;
select pg_temp.as_service();
update private.eva_clinic_courtesies set ends_at=starts_at where client_id='e4060000-0000-4000-8000-000000000002' and status='ATIVA';
select extensions.is(pg_temp.sweep()->>'alerts','0','no expiry alert while paid externally');
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000002'),'CORTESIA','paid externally keeps CORTESIA past any date');
select extensions.is(pg_temp.detail('e4060000-0000-4000-8000-000000000002')->>'courtesy_paid_externally','true','the status says paid externally');
select extensions.is(pg_temp.detail('e4060000-0000-4000-8000-000000000002')->>'lsx_active','true','and keeps LSX access');
select extensions.is(pg_temp.state('e4060000-0000-4000-8000-000000000002')->>'planLabel','Paga por fora (sem cobrança pela Eva)','the portal label');
select extensions.is(pg_temp.state('e4060000-0000-4000-8000-000000000002')->>'providerPlanId','203','LSX plan 203');
select extensions.ok((pg_temp.state('e4060000-0000-4000-8000-000000000002')->>'coverageUntil')::timestamptz=private.eva_clinic_courtesy_rolling_coverage(),
  'with the monthly rolling LSX validity');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids(current_setting('test.empresa')::uuid,
  current_setting('test.product')::uuid,'e4060000-0000-4000-8000-000000000002')),1,'the pronto atendimento stays open');
select extensions.is((select count(*)::integer from public.eva_finance_contracts where source_lead_id='e4060000-0000-4000-8000-000000000002')
  +(select count(*)::integer from public.eva_finance_installments i join public.eva_finance_contracts c on c.id=i.contract_id
    where c.source_lead_id='e4060000-0000-4000-8000-000000000002'),0,'no contract and no charge by the Eva');
select extensions.ok(exists(select 1 from private.eva_clinic_courtesy_ledger where client_id='e4060000-0000-4000-8000-000000000002'
  and action='PAID_EXTERNALLY'),'the courtesy ledger records it');
select extensions.ok(exists(select 1 from public.eva_event_ledger where aggregate_type='client'
  and aggregate_id='e4060000-0000-4000-8000-000000000002' and event_type='courtesy.paid_externally'),'with a client event');
-- Desmarcar: volta a valer a data; sem alerta ainda não corta; com o alerta termina como OPORTUNIDADE.
select pg_temp.as_user('e4010000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.is(public.eva_clinic_courtesy_paid_externally_set('e4020000-0000-4000-8000-000000000001',
  'e4060000-0000-4000-8000-000000000002',false,'Parou de pagar por fora')->>'outcome','PAID_EXTERNALLY_OFF','the Diretoria unmarks it');
reset role;
select pg_temp.as_service();
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000002'),'CORTESIA','unmarked past the date: waits for the alert');
select pg_temp.sweep();
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000002'),'OPORTUNIDADE','then it ends as OPORTUNIDADE');

-- ═══ Item 2: INADIMPLENTE -> SUSPENSO -> LSX inativa ════════════════════════════════════
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
 values ('e4080000-0000-4000-8000-000000000001','e4020000-0000-4000-8000-000000000001','person','Synthetic overdue','52998224725',
  'e4060000-0000-4000-8000-000000000003');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
 values ('e4090000-0000-4000-8000-000000000001','e4020000-0000-4000-8000-000000000001','e4080000-0000-4000-8000-000000000001',
  'e4060000-0000-4000-8000-000000000003','revisao-overdue','active',3990);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status) values
 ('e40a0000-0000-4000-8000-000000000001','e4020000-0000-4000-8000-000000000001','e4090000-0000-4000-8000-000000000001',1,pg_temp.today()-5,3990,'overdue');
-- A parcela avulsa de upgrade vencida nunca conta como atraso.
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id) values
 ('e40a0000-0000-4000-8000-000000000002','e4020000-0000-4000-8000-000000000001','e4090000-0000-4000-8000-000000000001',100001,pg_temp.today()-40,500,'pending',
  'eva_patient_plan_upgrade','revisao-upgrade');

-- O estado financeiro e a projeção da reconciliação são trocados por stubs desta transação.
create schema revisao_test;
create table revisao_test.fin(client_id uuid primary key,state jsonb not null);
insert into revisao_test.fin values ('e4060000-0000-4000-8000-000000000003',jsonb_build_object('financialStatus','ATRASADO','role','holder',
  'contractId','e4090000-0000-4000-8000-000000000001','providerPlanId',null,'coverageUntil',null,
  'version',encode(extensions.digest('revisao-atrasado','sha256'),'hex')));
create or replace function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select f.state from revisao_test.fin f where f.client_id=p_client_id $$;
create or replace function private.eva_clinic_access_projection(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select f.state from revisao_test.fin f where f.client_id=p_client_id $$;
create function pg_temp.proj() returns jsonb language sql as $$
  select private.eva_clinic_lsx_status_projection(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,
    'e4060000-0000-4000-8000-000000000003') $$;

select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000003'),'INADIMPLENTE','5 days late: INADIMPLENTE');
select extensions.is((pg_temp.detail('e4060000-0000-4000-8000-000000000003')->>'overdue_since')::date,pg_temp.today()-5,
  'overdue since the oldest regular due date (the upgrade PIX does not count)');
select extensions.is((pg_temp.detail('e4060000-0000-4000-8000-000000000003')->>'suspension_on')::date,pg_temp.today()+6,
  'suspension on day 11 (default grace of 10 days)');
select extensions.is(pg_temp.detail('e4060000-0000-4000-8000-000000000003')->>'lsx_active','true','active in LSX during the grace');
select extensions.is(pg_temp.proj()->>'lsxHold','GRACE_PERIOD','the LSX reconciliation holds during the grace');
select extensions.is(public.eva_client_status_settings(current_setting('test.empresa')::uuid)->>'graceDays','10','default grace is 10 days');

update public.eva_finance_installments set due_date=pg_temp.today()-10 where id='e40a0000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000003'),'INADIMPLENTE','10 days late: last day of grace');

update public.eva_finance_installments set due_date=pg_temp.today()-11 where id='e40a0000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000003'),'SUSPENSO','11 days late: SUSPENSO');
select extensions.is((select s.status_since from public.eva_client_status(current_setting('test.empresa')::uuid,
  array['e4060000-0000-4000-8000-000000000003']::uuid[]) s),(pg_temp.today()::timestamp at time zone 'America/Sao_Paulo'),
  'SUSPENSO since the first day without access');
select extensions.is(pg_temp.detail('e4060000-0000-4000-8000-000000000003')->>'lsx_active','false','inactive in LSX');
select extensions.is(pg_temp.proj(),(select state from revisao_test.fin where client_id='e4060000-0000-4000-8000-000000000003'),
  'no hold: the reconciliation receives ATRASADO and inactivates the patient in LSX');
select extensions.ok(position($$not in ('PAGANTE','ATRASADO','CANCELADO')$$ in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,
  'and the claim sends ATRASADO to LSX');

-- A Diretoria muda a carência; outros não.
select pg_temp.as_user('e4010000-0000-4000-8000-000000000002');
set local role authenticated;
select extensions.throws_ok($$select public.eva_client_status_grace_set('e4020000-0000-4000-8000-000000000001',15,'Mais prazo')$$,
  '42501',null,'an outsider cannot change the grace');
select extensions.throws_ok($$select public.eva_client_status_settings('e4020000-0000-4000-8000-000000000001')$$,
  '42501','client_status_access_denied','nor read it');
reset role;
select pg_temp.as_user('e4010000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.throws_ok($$select public.eva_client_status_grace_set('e4020000-0000-4000-8000-000000000001',61,'Mais prazo')$$,
  '22023','client_status_grace_days_invalid','up to 60 days');
select extensions.is((public.eva_client_status_grace_set('e4020000-0000-4000-8000-000000000001',15,'Campanha de recuperação')->>'graceDaysBefore')::integer,
  10,'the Diretoria sets 15 days');
reset role;
select pg_temp.as_service();
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000003'),'INADIMPLENTE','with 15 days of grace, 11 days late is INADIMPLENTE again');
select extensions.is(pg_temp.proj()->>'lsxHold','GRACE_PERIOD','and LSX holds again');
select extensions.ok(exists(select 1 from public.eva_event_ledger where event_type='client_status.grace_changed'
  and empresa_id=current_setting('test.empresa')::uuid and payload->>'grace_days_after'='15'),'the change is in the ledger');

-- Contrato suspenso à mão continua SUSPENSO; CANCELADO continua sem nada.
update public.eva_finance_contracts set status='suspended' where id='e4090000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000003'),'SUSPENSO','a suspended contract is SUSPENSO at once');
update revisao_test.fin set state=state||jsonb_build_object('financialStatus','CANCELADO') where client_id='e4060000-0000-4000-8000-000000000003';
select extensions.is(pg_temp.st('e4060000-0000-4000-8000-000000000003'),'CANCELADO','CANCELADO is not touched by the grace');

select * from extensions.finish();
rollback;
