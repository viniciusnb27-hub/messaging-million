-- Conciliação Asaas × EVA (20261024270100): carência, observe sem efeito,
-- repair pela inbox canônica sem duplicar, alertas só com a flag, relatório.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(24);

insert into public.crm_empresas(id,name,slug,active)
values ('f4000000-0000-4000-8000-000000000001','Reconciliation fixture','reconciliation-fixture',true);

create function pg_temp.received_event(p_payment text, p_event text default null) returns jsonb
language sql as $$
  select jsonb_build_object('eventId',coalesce(p_event,'eva_reconcile_'||p_payment),
    'eventType','PAYMENT_RECEIVED','paymentId',p_payment,'paymentStatus','RECEIVED',
    'grossAmountCents',3990,'netAmountCents',3890,'externalReference',null,
    'paymentDate',to_char((now() at time zone 'America/Sao_Paulo')::date,'YYYY-MM-DD'),
    'category','RECEIVED')
$$;

select extensions.ok(not has_function_privilege('anon','public.eva_finance_asaas_reconciliation_begin(uuid,text,text,integer)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_finance_asaas_reconciliation_ingest(uuid,jsonb,integer)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_finance_asaas_reconciliation_finish(uuid,text,boolean,jsonb,boolean)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_finance_asaas_reconciliation_report(uuid,date)','EXECUTE'),
  'only the service role reaches the reconciliation RPCs');
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_finance_asaas_provider_payments'::regclass)
  and (select relrowsecurity from pg_class where oid='private.eva_finance_asaas_reconciliation_runs'::regclass)
  and (select relrowsecurity from pg_class where oid='private.eva_finance_asaas_reconciliation_daily'::regclass),
  'new tables keep RLS on');
select extensions.throws_ok($q$select public.eva_finance_asaas_reconciliation_begin('f4000000-0000-4000-8000-000000000001','acc-rec','observe',900)$q$,
  '42501',null,'a caller without the service role is refused');

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select extensions.throws_ok($q$select public.eva_finance_asaas_reconciliation_begin('f4000000-0000-4000-8000-000000000001','acc-rec','delete',900)$q$,
  '22023',null,'an unknown mode is refused');

create temp table run1 as
select public.eva_finance_asaas_reconciliation_begin('f4000000-0000-4000-8000-000000000001','acc-rec','observe',900) as r;
select extensions.is((select r->>'started' from run1),'true','the first run starts');
select extensions.is((public.eva_finance_asaas_reconciliation_begin('f4000000-0000-4000-8000-000000000001','acc-rec','observe',900))->>'reason',
  'not_due','a second run inside the interval is skipped');

-- Recém-visto: o webhook ainda pode chegar.
select extensions.is((public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run1),
  jsonb_build_array(pg_temp.received_event('pay_rec_1')),600))->>'pendingGrace','1',
  'a payment seen for the first time waits for the grace period');
update private.eva_finance_asaas_provider_payments set first_seen_at=now()-interval '1 hour'
 where provider_payment_id='pay_rec_1';
select extensions.is((public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run1),
  jsonb_build_array(pg_temp.received_event('pay_rec_1')),600))->>'missing','1',
  'after the grace period observe mode reports the payment as missing');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_event_inbox where account_ref='acc-rec'),0,
  'observe mode puts nothing in the inbox');

select extensions.is((public.eva_finance_asaas_reconciliation_finish((select (r->>'runId')::uuid from run1),null,false,
  '{"state":"interrupted","webhooks":1}'::jsonb,true))->>'status','DONE','the run finishes');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues
  where empresa_id='f4000000-0000-4000-8000-000000000001' and entity_type='finance.asaas_reconciliation'
    and issue_code in ('asaas_webhook_interrupted','asaas_payments_missing_from_webhook') and status='OPEN'),2,
  'with alerts on, a paused queue and missing payments open alerts');
select extensions.throws_ok(format($q$select public.eva_finance_asaas_reconciliation_finish(%L,null,false,'{"state":"ok"}'::jsonb,true)$q$,
  (select r->>'runId' from run1)),'22023',null,'a finished run cannot be finished again');

-- Repair: a próxima execução põe o evento na inbox canônica.
update private.eva_finance_asaas_reconciliation_runs set started_at=now()-interval '1 hour' where account_ref='acc-rec';
create temp table run2 as
select public.eva_finance_asaas_reconciliation_begin('f4000000-0000-4000-8000-000000000001','acc-rec','repair',900) as r;
select extensions.is((public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run2),
  jsonb_build_array(pg_temp.received_event('pay_rec_1')),600))->>'injected','1',
  'repair mode injects the missing PAYMENT_RECEIVED');
select extensions.is((select status||'|'||(normalized_event->>'paymentId') from private.eva_finance_asaas_event_inbox
  where account_ref='acc-rec' and event_id='eva_reconcile_pay_rec_1'),'PENDING_PROCESSING|pay_rec_1',
  'the event enters the same inbox the webhook uses, pending for the worker');
select extensions.is((public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run2),
  jsonb_build_array(pg_temp.received_event('pay_rec_1')),600))->>'present','1',
  'the next pass sees the event and does not inject it again');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_event_inbox where account_ref='acc-rec'),1,
  'one inbox row per payment');

-- O webhook já entregou: a conciliação não mexe.
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,status,processed_at)
values ('f4000000-0000-4000-8000-000000000001','acc-rec','evt_webhook_2',pg_temp.received_event('pay_rec_2','evt_webhook_2'),'PROCESSED',now());
insert into private.eva_finance_asaas_provider_payments(empresa_id,account_ref,provider_payment_id,provider_status,gross_amount_cents,first_seen_at)
values ('f4000000-0000-4000-8000-000000000001','acc-rec','pay_rec_2','RECEIVED',3990,now()-interval '1 hour');
select extensions.is((public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run2),
  jsonb_build_array(pg_temp.received_event('pay_rec_2'),pg_temp.received_event('pay_rec_3','evt_forged')),600))::jsonb
  - 'paymentIds' - 'externalEffects',
  '{"present":1,"injected":0,"missing":0,"pendingGrace":0,"invalid":1,"saasSkipped":0,"cashSeen":0}'::jsonb,
  'a webhook-delivered payment is left alone and a non-deterministic event id is refused');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_event_inbox where account_ref='acc-rec'),2,
  'nothing new is written for them');

create temp table finish2 as
select public.eva_finance_asaas_reconciliation_finish((select (r->>'runId')::uuid from run2),null,false,
  '{"state":"ok","webhooks":1}'::jsonb,false) as f;
select extensions.is((select (f#>>'{today,posted,count}')||'|'||(f#>>'{today,pending}')||'|'||(f#>>'{today,divergences}') from finish2),
  '1|1|0','the daily report shows one posted, one pending, no divergence yet');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues
  where empresa_id='f4000000-0000-4000-8000-000000000001' and entity_type='finance.asaas_reconciliation'),2,
  'with alerts off no new alert is opened');

-- Pendente há mais de 1 h vira divergência no relatório.
update private.eva_finance_asaas_event_inbox set received_at=now()-interval '2 hours' where event_id='eva_reconcile_pay_rec_1';
update private.eva_finance_asaas_reconciliation_runs set started_at=now()-interval '1 hour' where account_ref='acc-rec';
create temp table run3 as
select public.eva_finance_asaas_reconciliation_begin('f4000000-0000-4000-8000-000000000001','acc-rec','repair',900) as r;
select extensions.is((public.eva_finance_asaas_reconciliation_finish((select (r->>'runId')::uuid from run3),'payments_http_503',false,
  '{"state":"unavailable"}'::jsonb,false))#>>'{today,pendingStale}','1','a stale pending payment is a divergence');
select extensions.is((select status||'|'||error_code from private.eva_finance_asaas_reconciliation_runs
  where id=(select (r->>'runId')::uuid from run3)),'FAILED|payments_http_503','a provider failure is recorded on the run');
select extensions.is((public.eva_finance_asaas_reconciliation_report('f4000000-0000-4000-8000-000000000001',
  (now() at time zone 'America/Sao_Paulo')::date))#>>'{lastRun,errorCode}','payments_http_503',
  'the report shows the last run');
select extensions.is(jsonb_array_length((public.eva_finance_asaas_reconciliation_report('f4000000-0000-4000-8000-000000000001',
  (now() at time zone 'America/Sao_Paulo')::date))#>'{reports,0,divergences}'),1,
  'the report lists the divergent payment');

select * from extensions.finish();
rollback;
