-- 20261025230000: policies da conciliação Asaas × EVA. Sintético, tudo volta no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(13);

insert into public.crm_empresas(id,name,slug,active) values
  ('f5000000-0000-4000-8000-000000000001','Recon policy A','recon-policy-a',true),
  ('f5000000-0000-4000-8000-000000000002','Recon policy B','recon-policy-b',true);
insert into auth.users(id,email) values
  ('f5000000-0000-4000-8000-0000000000a1','recon-fin@example.invalid'),
  ('f5000000-0000-4000-8000-0000000000a2','recon-clevel@example.invalid'),
  ('f5000000-0000-4000-8000-0000000000a3','recon-seller@example.invalid'),
  ('f5000000-0000-4000-8000-0000000000a4','recon-fin-b@example.invalid');
insert into public.profiles(id,name,active) values
  ('f5000000-0000-4000-8000-0000000000a1','Financeiro',true),
  ('f5000000-0000-4000-8000-0000000000a2','Diretoria',true),
  ('f5000000-0000-4000-8000-0000000000a3','Vendedor',true),
  ('f5000000-0000-4000-8000-0000000000a4','Financeiro B',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,active,permissions) values
  ('f5000000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-0000000000a1','operator',true,'{"eva_finance_read":true}'),
  ('f5000000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-0000000000a2','c_level',true,'{}'),
  ('f5000000-0000-4000-8000-000000000001','f5000000-0000-4000-8000-0000000000a3','seller',true,'{}'),
  ('f5000000-0000-4000-8000-000000000002','f5000000-0000-4000-8000-0000000000a4','operator',true,'{"eva_finance_read":true}');

insert into private.eva_finance_asaas_reconciliation_runs(id,empresa_id,account_ref,mode,window_from,window_to) values
  ('f5000000-0000-4000-8000-0000000000b1','f5000000-0000-4000-8000-000000000001','acc-a','observe',current_date-2,current_date),
  ('f5000000-0000-4000-8000-0000000000b2','f5000000-0000-4000-8000-000000000002','acc-b','observe',current_date-2,current_date);
insert into private.eva_finance_asaas_provider_payments(empresa_id,account_ref,provider_payment_id,provider_status,gross_amount_cents) values
  ('f5000000-0000-4000-8000-000000000001','acc-a','pay_a','RECEIVED',3990),
  ('f5000000-0000-4000-8000-000000000002','acc-b','pay_b','RECEIVED',3990);
insert into private.eva_finance_asaas_reconciliation_daily(empresa_id,account_ref,report_date) values
  ('f5000000-0000-4000-8000-000000000001','acc-a',current_date),
  ('f5000000-0000-4000-8000-000000000002','acc-b',current_date);

-- Catálogo: leitura só authenticated, escrita só service_role, nada além disso.
select extensions.is((select count(*)::integer from pg_policies where schemaname='private'
  and tablename in ('eva_finance_asaas_reconciliation_runs','eva_finance_asaas_provider_payments','eva_finance_asaas_reconciliation_daily') and policyname like '%\_finance\_read' and cmd='SELECT' and roles='{authenticated}'),3,
  'each reconciliation table has a SELECT policy for authenticated only');
select extensions.is((select count(*)::integer from pg_policies where schemaname='private'
  and tablename in ('eva_finance_asaas_reconciliation_runs','eva_finance_asaas_provider_payments','eva_finance_asaas_reconciliation_daily') and policyname like '%\_service\_write' and cmd='ALL' and roles='{service_role}'),3,
  'each reconciliation table has an ALL policy for service_role only');
select extensions.is((select count(*)::integer from pg_policies where schemaname='private'
  and tablename in ('eva_finance_asaas_reconciliation_runs','eva_finance_asaas_provider_payments','eva_finance_asaas_reconciliation_daily')),6,
  'no other policy exists on the three tables');
select extensions.ok(not has_schema_privilege('authenticated','private','USAGE')
  and not has_table_privilege('authenticated','private.eva_finance_asaas_reconciliation_runs','SELECT'),
  'policies do not change grants: authenticated still has no schema or table privilege');

-- Para exercitar as policies, abre grants só dentro desta transação.
grant usage on schema private to authenticated;
grant select on private.eva_finance_asaas_reconciliation_runs,
  private.eva_finance_asaas_provider_payments,
  private.eva_finance_asaas_reconciliation_daily to authenticated;

select set_config('request.jwt.claims','{"role":"authenticated","sub":"f5000000-0000-4000-8000-0000000000a1"}',true);
set local role authenticated;
select extensions.is((select count(*)::integer from private.eva_finance_asaas_reconciliation_runs),1,'finance reader sees only its own company runs');
select extensions.is((select account_ref from private.eva_finance_asaas_provider_payments),'acc-a','finance reader sees only its own company payments');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_reconciliation_daily),1,'finance reader sees only its own company reports');
reset role;

select set_config('request.jwt.claims','{"role":"authenticated","sub":"f5000000-0000-4000-8000-0000000000a2"}',true);
set local role authenticated;
select extensions.is((select count(*)::integer from private.eva_finance_asaas_reconciliation_runs),1,'Diretoria (c_level) of the company reads its runs');
reset role;

select set_config('request.jwt.claims','{"role":"authenticated","sub":"f5000000-0000-4000-8000-0000000000a3"}',true);
set local role authenticated;
select extensions.is((select count(*)::integer from private.eva_finance_asaas_reconciliation_runs)
  + (select count(*)::integer from private.eva_finance_asaas_provider_payments)
  + (select count(*)::integer from private.eva_finance_asaas_reconciliation_daily),0,
  'a seller without finance access reads nothing');
reset role;

-- Membro inativo perde a leitura.
update public.crm_empresa_members set active=false where user_id='f5000000-0000-4000-8000-0000000000a2';
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f5000000-0000-4000-8000-0000000000a2"}',true);
set local role authenticated;
select extensions.is((select count(*)::integer from private.eva_finance_asaas_reconciliation_runs),0,'an inactive member reads nothing');
reset role;

-- Escrita: authenticated nunca, mesmo com grant de escrita aberto; service_role sim.
grant insert, update, delete on private.eva_finance_asaas_reconciliation_daily to authenticated, service_role;
grant select on private.eva_finance_asaas_reconciliation_daily to service_role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f5000000-0000-4000-8000-0000000000a1"}',true);
set local role authenticated;
select extensions.throws_ok($q$insert into private.eva_finance_asaas_reconciliation_daily(empresa_id,account_ref,report_date)
  values ('f5000000-0000-4000-8000-000000000001','acc-a',current_date+1)$q$,'42501',null,'a finance reader cannot write');
reset role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
set local role service_role;
select extensions.lives_ok($q$insert into private.eva_finance_asaas_reconciliation_daily(empresa_id,account_ref,report_date)
  values ('f5000000-0000-4000-8000-000000000001','acc-a',current_date+1)$q$,'service_role writes');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_reconciliation_daily),3,'service_role reads every company');
reset role;

select * from extensions.finish();
rollback;
