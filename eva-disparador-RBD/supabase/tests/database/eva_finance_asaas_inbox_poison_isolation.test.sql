-- One inbox event that fails is held alone; the batch and the next events go on
-- (20261024220000).
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(7);

insert into public.crm_empresas(id,name,slug,active)
values ('f3000000-0000-4000-8000-000000000001','Poison fixture','poison-fixture',true);
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event,received_at) values
 ('f3100000-0000-4000-8000-000000000001','f3000000-0000-4000-8000-000000000001','poison-account','poison-event',
  '{"eventType":"PAYMENT_CREATED","paymentStatus":"PENDING","paymentId":"pay-poison","grossAmountCents":3990,"category":"OBSERVE"}',now()-interval '2 minutes'),
 ('f3100000-0000-4000-8000-000000000002','f3000000-0000-4000-8000-000000000001','poison-account','healthy-event',
  '{"eventType":"PAYMENT_CREATED","paymentStatus":"PENDING","paymentId":"pay-healthy","grossAmountCents":3990,"category":"OBSERVE"}',now()-interval '1 minute');

-- Any unexpected data error while one row is processed (here: a trigger).
create function public.f3_poison_guard() returns trigger language plpgsql as $$
begin
  if new.event_id='poison-event' and new.status='PROCESSING' then
    raise exception 'poison row' using errcode='23514';
  end if;
  return new;
end; $$;
create trigger f3_poison_guard before update on private.eva_finance_asaas_event_inbox
for each row execute function public.f3_poison_guard();

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.lives_ok($q$select public.eva_finance_asaas_payment_inbox_process(100)$q$,'a failing event does not abort the batch');
select extensions.is((select status||'|'||processing_attempts from private.eva_finance_asaas_event_inbox where event_id='poison-event'),
 'PENDING_PROCESSING|1','the failing event goes back to the queue with the attempt counted');
select extensions.is((select status||'|'||hold_reason from private.eva_finance_asaas_event_inbox where event_id='healthy-event'),
 'HELD|event_not_payment_received','the next event in the same batch is still processed');
select public.eva_finance_asaas_payment_inbox_process(100) from generate_series(2,5);
select extensions.is((select status||'|'||hold_reason||'|'||processing_attempts from private.eva_finance_asaas_event_inbox where event_id='poison-event'),
 'HELD|processing_failed_23514|5','after 5 attempts it is held with its SQLSTATE for a person');
select extensions.is((public.eva_finance_asaas_payment_inbox_process(100)->>'claimed')::integer,0,'a held event is not claimed again at every run');

-- Transaction-level failures still abort the batch so the worker retries it.
create or replace function public.f3_poison_guard() returns trigger language plpgsql as $$
begin
  if new.event_id='retry-event' and new.status='PROCESSING' then
    raise exception 'deadlock' using errcode='40P01';
  end if;
  return new;
end; $$;
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event) values
 ('f3100000-0000-4000-8000-000000000003','f3000000-0000-4000-8000-000000000001','poison-account','retry-event',
  '{"eventType":"PAYMENT_CREATED","paymentStatus":"PENDING","paymentId":"pay-retry","grossAmountCents":3990,"category":"OBSERVE"}');
select extensions.throws_ok($q$select public.eva_finance_asaas_payment_inbox_process(100)$q$,'40P01',null,'a deadlock is raised for a retry');
select extensions.is((select status from private.eva_finance_asaas_event_inbox where event_id='retry-event'),'PENDING_PROCESSING','and the event stays pending');

select * from extensions.finish();
rollback;
