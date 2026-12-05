-- "A receber" é o que ainda não entrou e a parcela vencida é marcada
-- (20261026120000; FIN-07, FIN-08, FIN-12). Synthetic only; no provider call.
-- The session runs in UTC like Supabase; the code uses the São Paulo day.
\set ON_ERROR_STOP on
begin;
set local timezone to 'UTC';
create extension if not exists pgtap with schema extensions;
select plan(17);

select set_config('test.today',((now() at time zone 'America/Sao_Paulo')::date)::text,true);

insert into auth.users(id,email) values ('c3000000-0000-4000-8000-000000000001','g3-finance@example.invalid') on conflict(id) do nothing;
insert into public.profiles(id,active) values ('c3000000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('c3100000-0000-4000-8000-000000000001','G3 finance fixture','g3-finance-fixture',true),
 ('c3100000-0000-4000-8000-000000000002','G3 finance other','g3-finance-other',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active)
values ('c3100000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000001','operator','{}'::jsonb,true)
on conflict(empresa_id,user_id) do update set active=true;
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,scope,reason)
values ('c3100000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000001','finance.reporting.read','grant','{}'::jsonb,'pgTAP G3 fixture')
on conflict(empresa_id,user_id,capability) do update set effect=excluded.effect;

insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name) values
 ('c3200000-0000-4000-8000-000000000001','c3100000-0000-4000-8000-000000000001','person','Synthetic customer'),
 ('c3200000-0000-4000-8000-000000000002','c3100000-0000-4000-8000-000000000002','person','Other customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,contract_number,status,gross_amount_cents,commercial_snapshot,legacy_source,legacy_id) values
 ('c3300000-0000-4000-8000-000000000001','c3100000-0000-4000-8000-000000000001','c3200000-0000-4000-8000-000000000001','g3-active','active',10000,'{}'::jsonb,'pgtap','g3-active'),
 ('c3300000-0000-4000-8000-000000000002','c3100000-0000-4000-8000-000000000001','c3200000-0000-4000-8000-000000000001','g3-draft','draft',7000,'{}'::jsonb,'pgtap','g3-draft'),
 ('c3300000-0000-4000-8000-000000000003','c3100000-0000-4000-8000-000000000001','c3200000-0000-4000-8000-000000000001','g3-plan','active',1700,'{"patientPlan":{"planCode":"INDIVIDUAL"}}'::jsonb,'pgtap','g3-plan'),
 ('c3300000-0000-4000-8000-000000000004','c3100000-0000-4000-8000-000000000002','c3200000-0000-4000-8000-000000000002','g3-other','active',600,'{}'::jsonb,'pgtap','g3-other');

insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,external_charge_id,legacy_source,legacy_id) values
 -- active contract: 1000 overdue, 2000 and 3000-1000 in the 30-day window, 500 beyond it, 4000 paid
 ('c3400000-0000-4000-8000-000000000001','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000001',1,current_setting('test.today')::date-5,1000,'pending',null,'pgtap','c3400000-0000-4000-8000-000000000001'),
 ('c3400000-0000-4000-8000-000000000002','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000001',2,current_setting('test.today')::date+10,2000,'pending',null,'pgtap','c3400000-0000-4000-8000-000000000002'),
 ('c3400000-0000-4000-8000-000000000003','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000001',3,current_setting('test.today')::date+3,3000,'partial',null,'pgtap','c3400000-0000-4000-8000-000000000003'),
 ('c3400000-0000-4000-8000-000000000004','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000001',4,current_setting('test.today')::date-30,4000,'paid',null,'pgtap','c3400000-0000-4000-8000-000000000004'),
 ('c3400000-0000-4000-8000-000000000005','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000001',5,current_setting('test.today')::date+60,500,'pending',null,'pgtap','c3400000-0000-4000-8000-000000000005'),
 -- draft contract: never a receivable, never marked
 ('c3400000-0000-4000-8000-000000000006','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000002',1,current_setting('test.today')::date-5,7000,'pending',null,'pgtap','c3400000-0000-4000-8000-000000000006'),
 -- patient plan: without an Asaas charge it stays pending; with one it is marked
 ('c3400000-0000-4000-8000-000000000007','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000003',1,current_setting('test.today')::date-2,800,'pending',null,'pgtap','c3400000-0000-4000-8000-000000000007'),
 ('c3400000-0000-4000-8000-000000000008','c3100000-0000-4000-8000-000000000001','c3300000-0000-4000-8000-000000000003',2,current_setting('test.today')::date-2,900,'pending','pay_g3_fixture','pgtap','c3400000-0000-4000-8000-000000000008'),
 -- other company: flag off there
 ('c3400000-0000-4000-8000-000000000009','c3100000-0000-4000-8000-000000000002','c3300000-0000-4000-8000-000000000004',1,current_setting('test.today')::date-5,600,'pending',null,'pgtap','c3400000-0000-4000-8000-000000000009');

insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
 ('c3500000-0000-4000-8000-000000000001','c3100000-0000-4000-8000-000000000001','c3400000-0000-4000-8000-000000000003','manual','g3-partial','confirmed',1000,now()),
 ('c3500000-0000-4000-8000-000000000002','c3100000-0000-4000-8000-000000000001','c3400000-0000-4000-8000-000000000004','manual','g3-paid','confirmed',4000,now());
insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at) values
 ('c3100000-0000-4000-8000-000000000001','c3500000-0000-4000-8000-000000000002',4000,100,3900,'available',now());

select set_config('request.jwt.claims','{"sub":"c3000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select set_config('test.center',public.eva_finance_command_center('c3100000-0000-4000-8000-000000000001',current_setting('test.today')::date-30,current_setting('test.today')::date)::text,true);
select set_config('test.cash',public.eva_cash_forecast('c3100000-0000-4000-8000-000000000001',30,null)::text,true);
select ok(not has_function_privilege('authenticated','public.eva_finance_mark_overdue_installments(integer)','execute'),
  'the browser cannot run the overdue marking');
reset role;

-- 1000 + 2000 + (3000-1000) + 500 + 800 + 900; draft and paid stay out.
select is((current_setting('test.center')::jsonb->>'receivablesAvailableCents')::bigint,7200::bigint,'FIN-07: a receber = parcelas em aberto, sem o já recebido');
select is((current_setting('test.center')::jsonb->>'receivablesOverdueCents')::bigint,2700::bigint,'FIN-07: atraso = parcelas em aberto vencidas no dia de São Paulo');
select is((current_setting('test.center')::jsonb->>'receivedAvailableCents')::bigint,3900::bigint,'o já recebido continua visível à parte');
select is((current_setting('test.cash')::jsonb->>'expectedInflowCents')::bigint,4000::bigint,'FIN-08: entrada prevista = parcelas em aberto que vencem em 30 dias');
select is((current_setting('test.cash')::jsonb->>'overdueReceivablesCents')::bigint,2700::bigint,'FIN-08: o vencido sai à parte');
select ok(position($$due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date$$ in pg_get_functiondef('public.eva_finance_command_center(uuid,date,date)'::regprocedure))>0,
  'command center keeps the São Paulo overdue payables (20261019230100)');

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select throws_ok($$select public.eva_finance_mark_overdue_installments(0)$$,'22023','overdue_marking_invalid','limit is bounded');
select is((public.eva_finance_mark_overdue_installments()->>'marked')::integer,0,'FIN-12: flag off marks nothing');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values ('c3100000-0000-4000-8000-000000000001','eva.finance_overdue_marking',true);
select is((public.eva_finance_mark_overdue_installments()->>'marked')::integer,2,'FIN-12: flag on marks the due pending installments');
select is((public.eva_finance_mark_overdue_installments()->>'marked')::integer,0,'FIN-12: a second run is a no-op');
select results_eq(
  $$select id::text,status from public.eva_finance_installments where empresa_id in ('c3100000-0000-4000-8000-000000000001','c3100000-0000-4000-8000-000000000002') order by id$$,
  $$values ('c3400000-0000-4000-8000-000000000001','overdue'),('c3400000-0000-4000-8000-000000000002','pending'),
    ('c3400000-0000-4000-8000-000000000003','partial'),('c3400000-0000-4000-8000-000000000004','paid'),
    ('c3400000-0000-4000-8000-000000000005','pending'),('c3400000-0000-4000-8000-000000000006','pending'),
    ('c3400000-0000-4000-8000-000000000007','pending'),('c3400000-0000-4000-8000-000000000008','overdue'),
    ('c3400000-0000-4000-8000-000000000009','pending')$$,
  'only active contracts, only due pending, plan without Asaas charge and other company untouched');
select is((select count(*)::integer from public.eva_event_ledger where empresa_id='c3100000-0000-4000-8000-000000000001' and event_type='finance.installment.overdue'),2,
  'one ledger event per marked installment');
select ok((select bool_and(payload ? 'installmentId' and not payload ? 'cpf') from public.eva_event_ledger where event_type='finance.installment.overdue'),
  'ledger payload names the installment, no personal data');

select set_config('request.jwt.claims','{"sub":"c3000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select set_config('test.center',public.eva_finance_command_center('c3100000-0000-4000-8000-000000000001',current_setting('test.today')::date-30,current_setting('test.today')::date)::text,true);
reset role;
select is((current_setting('test.center')::jsonb->>'receivablesAvailableCents')::bigint,7200::bigint,'marked overdue installments still count as a receber');
select is((current_setting('test.center')::jsonb->>'receivablesOverdueCents')::bigint,2700::bigint,'and as overdue');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.finance_overdue_marking'),false,'the flag is born off');

select * from finish();
rollback;
