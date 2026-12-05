-- Asaas OVERDUE/DELETED na parcela e fila pausada no painel de saúde (20261026160000).
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(16);

insert into public.crm_empresas(id,name,slug,active)
values ('f7100000-0000-4000-8000-000000000001','Overdue fixture','asaas-overdue-fixture',true);
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id)
values ('f7400000-0000-4000-8000-000000000001','f7100000-0000-4000-8000-000000000001','person','Synthetic customer','overdue-test','c1');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
values ('f7500000-0000-4000-8000-000000000001','f7100000-0000-4000-8000-000000000001','f7400000-0000-4000-8000-000000000001','OVD-1','active',15960,'overdue-test','k1');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,external_charge_id,legacy_source,legacy_id) values
  ('f7600000-0000-4000-8000-000000000001','f7100000-0000-4000-8000-000000000001','f7500000-0000-4000-8000-000000000001',1,current_date-2,3990,'pending','pay_ovd_pending','overdue-test','i1'),
  ('f7600000-0000-4000-8000-000000000002','f7100000-0000-4000-8000-000000000001','f7500000-0000-4000-8000-000000000001',2,current_date-2,3990,'paid','pay_ovd_paid','overdue-test','i2'),
  ('f7600000-0000-4000-8000-000000000003','f7100000-0000-4000-8000-000000000001','f7500000-0000-4000-8000-000000000001',3,current_date+5,3990,'pending','pay_del_pending','overdue-test','i3');

create function pg_temp.inbox(p_event text,p_type text,p_payment text,p_status text default 'HELD') returns uuid
language sql as $$
  insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,status)
  values ('f7100000-0000-4000-8000-000000000001','acc-ovd',p_event,
    jsonb_build_object('eventId',p_event,'eventType',p_type,'paymentId',p_payment,'paymentStatus','OVERDUE',
      'grossAmountCents',3990,'netAmountCents',null,'externalReference',null,'paymentDate',null,'category','OBSERVE'),
    p_status)
  returning id
$$;

select extensions.ok(not has_function_privilege('anon','public.eva_finance_asaas_installment_events_apply(uuid,integer)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_finance_asaas_installment_events_apply(uuid,integer)','EXECUTE')
  and has_function_privilege('service_role','public.eva_finance_asaas_installment_events_apply(uuid,integer)','EXECUTE'),
  'only the service role applies installment events');
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_finance_asaas_installment_events'::regclass)
  and (select count(*) from pg_policies where schemaname='private' and tablename='eva_finance_asaas_installment_events')=2,
  'the trail table has RLS on with policies');
select extensions.ok(not has_function_privilege('authenticated','private.eva_system_health_signals()','EXECUTE')
  and not has_function_privilege('service_role','private.eva_system_health_signals()','EXECUTE')
  and not has_function_privilege('service_role','private.eva_system_health_signals_base()','EXECUTE'),
  'the health signal readers stay private');
select extensions.throws_ok($q$select public.eva_finance_asaas_installment_events_apply('f7100000-0000-4000-8000-000000000001',10)$q$,
  '42501',null,'a caller without the service role is refused');

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select extensions.throws_ok($q$select public.eva_finance_asaas_installment_events_apply('f7100000-0000-4000-8000-000000000001',0)$q$,
  '22023',null,'an invalid batch size is refused');

select pg_temp.inbox('evt_ovd_1','PAYMENT_OVERDUE','pay_ovd_pending');
select pg_temp.inbox('evt_ovd_2','PAYMENT_OVERDUE','pay_ovd_paid');
select pg_temp.inbox('evt_ovd_3','PAYMENT_OVERDUE','pay_unknown');
select pg_temp.inbox('evt_del_1','PAYMENT_DELETED','pay_del_pending');
select pg_temp.inbox('evt_ovd_wait','PAYMENT_OVERDUE','pay_del_pending','PENDING_PROCESSING');

create temp table run1 as
select public.eva_finance_asaas_installment_events_apply('f7100000-0000-4000-8000-000000000001',10) as r;
select extensions.is((select r->'outcomes' from run1),
  '{"marked_overdue":1,"not_pending":1,"installment_not_found":1,"charge_deleted_review":1}'::jsonb,
  'each stored event gets one outcome; an event still pending for the worker waits');
select extensions.is((select status from public.eva_finance_installments where id='f7600000-0000-4000-8000-000000000001'),
  'overdue','OVERDUE marks the pending installment overdue');
select extensions.is((select status from public.eva_finance_installments where id='f7600000-0000-4000-8000-000000000002'),
  'paid','a late OVERDUE never undoes a paid installment');
select extensions.is((select status from public.eva_finance_installments where id='f7600000-0000-4000-8000-000000000003'),
  'pending','DELETED leaves the installment as it is');
select extensions.is((select severity from public.eva_data_quality_issues
  where empresa_id='f7100000-0000-4000-8000-000000000001' and issue_code='asaas_charge_deleted'
    and entity_id='f7600000-0000-4000-8000-000000000003' and status='OPEN'),
  'WARNING','DELETED opens a review alert for the open installment');
select extensions.is((select count(*)::integer from public.eva_event_ledger
  where empresa_id='f7100000-0000-4000-8000-000000000001'
    and event_type in ('finance.installment.overdue','finance.installment.asaas_charge_deleted')),
  2,'both changes leave a ledger trail');
select extensions.is((public.eva_finance_asaas_installment_events_apply('f7100000-0000-4000-8000-000000000001',10))->>'checked',
  '0','a second run applies nothing again');

update private.eva_finance_asaas_event_inbox set status='HELD' where event_id='evt_ovd_wait';
select extensions.is((public.eva_finance_asaas_installment_events_apply('f7100000-0000-4000-8000-000000000001',10))->'outcomes',
  '{"marked_overdue":1}'::jsonb,
  'an OVERDUE the worker held later is applied on the next run');

-- Saúde: fila pausada, 401 em série, evento recusado.
insert into private.eva_finance_asaas_reconciliation_runs(empresa_id,account_ref,mode,status,window_from,window_to,finished_at,webhook)
values ('f7100000-0000-4000-8000-000000000001','acc-ovd','observe','DONE',current_date-2,current_date,now(),'{"state":"interrupted","webhooks":1}');
insert into private.eva_edge_failure_events(bucket_hour,function_name,event,reason_code,http_status,occurrences,last_seen_at) values
  (date_trunc('hour',now()),'asaas-webhook','asaas_webhook_rejected','invalid_webhook_auth',401,3,now()),
  (date_trunc('hour',now()),'asaas-webhook','asaas_webhook_event_rejected','rpc_23505',200,1,now());
create temp table signals as select private.eva_system_health_signals() as s;
select extensions.ok((select s->'critical' @> '[{"key":"asaas_webhook:paused"}]'::jsonb from signals),
  'a paused queue seen by the reconciliation is critical');
select extensions.ok((select s->'critical' @> '[{"key":"asaas_webhook:auth"},{"key":"asaas_webhook:rejected"}]'::jsonb from signals),
  '401s in a row and a refused event are critical');
select extensions.is((select s->'asaasWebhookQueue'->>'state' from signals),'interrupted',
  'the panel shows the queue state');

select * from extensions.finish();
rollback;
