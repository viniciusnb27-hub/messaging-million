-- F3: alertas de contas a pagar vencidas/vencendo (20261110390000). Synthetic only.
\set ON_ERROR_STOP on
begin;
set local timezone to 'UTC';
create extension if not exists pgtap with schema extensions;
select plan(17);

select set_config('test.today',((now() at time zone 'America/Sao_Paulo')::date)::text,true);

insert into auth.users(id,email) values
 ('c4000000-0000-4000-8000-000000000001','f3-fin@example.invalid'),
 ('c4000000-0000-4000-8000-000000000002','f3-semacesso@example.invalid') on conflict(id) do nothing;
insert into public.profiles(id,active) values
 ('c4000000-0000-4000-8000-000000000001',true),('c4000000-0000-4000-8000-000000000002',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('c4100000-0000-4000-8000-000000000001','F3 fixture','f3-fixture',true),
 ('c4100000-0000-4000-8000-000000000002','F3 other','f3-other',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
 ('c4100000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000001','operator','{}'::jsonb,true),
 ('c4100000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000002','operator','{}'::jsonb,true)
on conflict(empresa_id,user_id) do update set active=true;
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,scope,reason)
values ('c4100000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000001','finance.management.read','grant','{}'::jsonb,'pgTAP F3')
on conflict(empresa_id,user_id,capability) do update set effect=excluded.effect;

insert into public.eva_finance_payables(id,empresa_id,description,supplier_name,due_date,amount_cents,status,legacy_source,legacy_id) values
 ('c4200000-0000-4000-8000-000000000001','c4100000-0000-4000-8000-000000000001','vencida','Fornecedor A',current_setting('test.today')::date-2,1000,'pending','pgtap','f3-1'),
 ('c4200000-0000-4000-8000-000000000002','c4100000-0000-4000-8000-000000000001','vence hoje','Fornecedor B',current_setting('test.today')::date,2000,'approved','pgtap','f3-2'),
 ('c4200000-0000-4000-8000-000000000003','c4100000-0000-4000-8000-000000000001','em 3 dias','Fornecedor C',current_setting('test.today')::date+3,3000,'pending','pgtap','f3-3'),
 ('c4200000-0000-4000-8000-000000000004','c4100000-0000-4000-8000-000000000001','em 10 dias','Fornecedor D',current_setting('test.today')::date+10,4000,'pending','pgtap','f3-4'),
 ('c4200000-0000-4000-8000-000000000005','c4100000-0000-4000-8000-000000000001','paga','Fornecedor E',current_setting('test.today')::date-5,5000,'paid','pgtap','f3-5'),
 ('c4200000-0000-4000-8000-000000000006','c4100000-0000-4000-8000-000000000001','cancelada','Fornecedor F',current_setting('test.today')::date-5,6000,'cancelled','pgtap','f3-6'),
 ('c4200000-0000-4000-8000-000000000007','c4100000-0000-4000-8000-000000000001','em 60 dias','Fornecedor G',current_setting('test.today')::date+60,7000,'pending','pgtap','f3-7'),
 ('c4200000-0000-4000-8000-000000000008','c4100000-0000-4000-8000-000000000002','outra empresa','Fornecedor H',current_setting('test.today')::date-9,8000,'pending','pgtap','f3-8');

insert into private.eva_finance_debts(id,empresa_id,lender_name,debt_type,principal_cents,interest_model,start_date,status) values
 ('c4300000-0000-4000-8000-000000000001','c4100000-0000-4000-8000-000000000001','Banco F3','financiamento',100000,'fixed',current_date-60,'active'),
 ('c4300000-0000-4000-8000-000000000002','c4100000-0000-4000-8000-000000000001','Banco quitado','financiamento',100000,'fixed',current_date-60,'settled');
insert into private.eva_finance_debt_installments(debt_id,sequence_number,due_date,principal_due_cents,interest_due_cents,fees_due_cents,status) values
 ('c4300000-0000-4000-8000-000000000001',1,current_setting('test.today')::date+2,9000,900,100,'pending'),
 ('c4300000-0000-4000-8000-000000000001',2,current_setting('test.today')::date-1,500,50,0,'paid'),
 ('c4300000-0000-4000-8000-000000000002',1,current_setting('test.today')::date-1,700,0,0,'pending');

select ok(not has_function_privilege('anon','public.eva_finance_payables_alerts(uuid)','execute'),'anon cannot read the alerts');
select ok(has_function_privilege('authenticated','public.eva_finance_payables_alerts(uuid)','execute'),'authenticated can call the read (checks access inside)');
select ok(not has_function_privilege('authenticated','public.eva_finance_payables_alerts_tick(integer)','execute'),'the browser cannot run the tick');
select ok(has_function_privilege('service_role','public.eva_finance_payables_alerts_tick(integer)','execute'),'service_role runs the tick');
select ok(not has_function_privilege('authenticated','private.eva_finance_payables_alerts_data(uuid,date)','execute'),'the private builder has no grant');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.finance_payables_alerts'),false,'the flag is born off');

select set_config('request.jwt.claims','{"sub":"c4000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select is(public.eva_finance_payables_alerts('c4100000-0000-4000-8000-000000000001'),'{"enabled": false}'::jsonb,'flag off: enabled=false and no data');
select throws_ok($$select public.eva_finance_payables_alerts('c4100000-0000-4000-8000-000000000002')$$,'42501','Sem acesso financeiro','another company is refused');
select set_config('request.jwt.claims','{"sub":"c4000000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select throws_ok($$select public.eva_finance_payables_alerts('c4100000-0000-4000-8000-000000000001')$$,'42501','Sem acesso financeiro','member without finance access is refused');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values ('c4100000-0000-4000-8000-000000000001','eva.finance_payables_alerts',true);
select set_config('request.jwt.claims','{"sub":"c4000000-0000-4000-8000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select set_config('test.alerts',public.eva_finance_payables_alerts('c4100000-0000-4000-8000-000000000001')::text,true);
reset role;

select is((current_setting('test.alerts')::jsonb->'overdue'->>'count')::int,1,'vencida: only the pending payable before today');
select is((current_setting('test.alerts')::jsonb->'dueSoon'->>'totalCents')::bigint,15000::bigint,'vencendo: today + day 3 payables + debt installment (9000+900+100)');
select is((current_setting('test.alerts')::jsonb->'upcoming'->>'count')::int,1,'próximas: day 10 only; day 60 is out');
select is((select count(*)::int from jsonb_array_elements(current_setting('test.alerts')::jsonb->'overdue'->'items') x where x->>'supplier' in ('Fornecedor E','Fornecedor F','Fornecedor H','Banco quitado')),0,'paid, cancelled, other company and settled debt never show');
select is((current_setting('test.alerts')::jsonb->'overdue'->'items'->0->>'supplier'),'Fornecedor A','supplier, amount and due date come in the item');

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select throws_ok($$select public.eva_finance_payables_alerts_tick(0)$$,'22023','payables_alerts_invalid','limit is bounded');
select is((public.eva_finance_payables_alerts_tick()->>'raised')::int,1,'tick raises the alert for the company with the flag only');
select is((select count(*)::int from private.eva_clevel_alert_raised where alert_key='finance:contas_pagar:c4100000-0000-4000-8000-000000000001' and resolved_at is null),1,'the C-level alert is open');

select * from finish();
rollback;
