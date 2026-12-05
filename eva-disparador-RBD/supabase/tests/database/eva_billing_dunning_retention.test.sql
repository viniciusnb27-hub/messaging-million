-- 20261025150000_eva_billing_dunning_retention: régua de cobrança (flag,
-- horário, opt-out, cota do chip, idempotência, histórico), negociação,
-- retenção e risco. Fixtures sintéticas, desfeitas no rollback; nenhum envio.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.at_sp(p_days integer, p_hour integer) returns timestamptz language sql as $$
  select (((now() at time zone 'America/Sao_Paulo')::date + p_days)::timestamp
          + make_interval(hours => p_hour)) at time zone 'America/Sao_Paulo'
$$;
create function pg_temp.today_sp(p_days integer) returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date + p_days
$$;

insert into auth.users(id, email) values ('f6000000-0000-4000-8000-000000000001', 'regua-dono@example.invalid');
insert into public.profiles(id, name, active) values ('f6000000-0000-4000-8000-000000000001', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug) values
  ('f6100000-0000-4000-8000-000000000001', 'Régua fixture', 'regua-fixture');
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('f6100000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('f6200000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000001',
   'f6100000-0000-4000-8000-000000000001', 'Agente régua', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('f6300000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000001',
   'Chip régua', 'regua-a', 'uazapi', 'connected', '5541900006001');

insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id) values
  ('f6400000-0000-4000-8000-000000000001','f6100000-0000-4000-8000-000000000001','person','Ana Souza','(41) 98888-6001','regua-test','c1'),
  ('f6400000-0000-4000-8000-000000000002','f6100000-0000-4000-8000-000000000001','person','Bruno Lima','41988886002','regua-test','c2'),
  ('f6400000-0000-4000-8000-000000000003','f6100000-0000-4000-8000-000000000001','person','Carla Dias','5541988886003','regua-test','c3'),
  ('f6400000-0000-4000-8000-000000000004','f6100000-0000-4000-8000-000000000001','person','Davi Reis','5541988886004','regua-test','c4');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id) values
  ('f6500000-0000-4000-8000-000000000001','f6100000-0000-4000-8000-000000000001','f6400000-0000-4000-8000-000000000001','REG-1','active',9990,'regua-test','k1'),
  ('f6500000-0000-4000-8000-000000000002','f6100000-0000-4000-8000-000000000001','f6400000-0000-4000-8000-000000000002','REG-2','active',9990,'regua-test','k2'),
  ('f6500000-0000-4000-8000-000000000003','f6100000-0000-4000-8000-000000000001','f6400000-0000-4000-8000-000000000003','REG-3','active',9990,'regua-test','k3'),
  ('f6500000-0000-4000-8000-000000000004','f6100000-0000-4000-8000-000000000001','f6400000-0000-4000-8000-000000000004','REG-4','active',9990,'regua-test','k4');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('f6600000-0000-4000-8000-000000000001','f6100000-0000-4000-8000-000000000001','f6500000-0000-4000-8000-000000000001',1,pg_temp.today_sp(3),9990,'pending','regua-test','i1'),
  ('f6600000-0000-4000-8000-000000000002','f6100000-0000-4000-8000-000000000001','f6500000-0000-4000-8000-000000000002',1,pg_temp.today_sp(-3),9990,'overdue','regua-test','i2'),
  ('f6600000-0000-4000-8000-000000000003','f6100000-0000-4000-8000-000000000001','f6500000-0000-4000-8000-000000000003',1,pg_temp.today_sp(0),9990,'pending','regua-test','i3'),
  ('f6600000-0000-4000-8000-000000000004','f6100000-0000-4000-8000-000000000001','f6500000-0000-4000-8000-000000000004',1,pg_temp.today_sp(0),9990,'paid','regua-test','i4');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('f6700000-0000-4000-8000-000000000001','f6200000-0000-4000-8000-000000000001','f6300000-0000-4000-8000-000000000001',
   'f6100000-0000-4000-8000-000000000001','5541988886001','active',now()),
  ('f6700000-0000-4000-8000-000000000002','f6200000-0000-4000-8000-000000000001','f6300000-0000-4000-8000-000000000001',
   'f6100000-0000-4000-8000-000000000001','5541988886002','active',now()),
  ('f6700000-0000-4000-8000-000000000003','f6200000-0000-4000-8000-000000000001','f6300000-0000-4000-8000-000000000001',
   'f6100000-0000-4000-8000-000000000001','5541988886003','active',now());

-- Carla pediu para sair.
insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source, active, destination_hash)
values ('f6100000-0000-4000-8000-000000000001', null, 'all', 'pediu para sair', 'test', true,
        encode(extensions.digest('5541988886003','sha256'),'hex'));

-- ── Acesso ──
select extensions.ok(
  not has_function_privilege('anon','public.eva_billing_dunning_plan(uuid,timestamptz)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_billing_dunning_claim(uuid,integer,timestamptz)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_billing_dunning_complete(uuid,uuid,text,text)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_billing_negotiation_offer(uuid,timestamptz)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_retention_request_record(uuid,uuid,text,text,text)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_retention_decide(uuid,boolean)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_billing_risk_scores(uuid,integer,timestamptz)','EXECUTE'),
  'only the service role reaches the billing RPCs');
select extensions.ok(
  (select bool_and(relrowsecurity) from pg_class where oid in (
    'private.eva_billing_dunning_settings'::regclass,'private.eva_billing_message_templates'::regclass,
    'private.eva_billing_dunning_messages'::regclass,'private.eva_retention_requests'::regclass)),
  'new tables keep RLS on');
select extensions.ok(
  not has_table_privilege('service_role','private.eva_billing_dunning_messages','SELECT')
  and not has_table_privilege('authenticated','private.eva_retention_requests','SELECT'),
  'no API role reads the new tables directly');
select extensions.is(
  (select string_agg(flag_key||'='||enabled, ',' order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.billing_dunning','eva.retention_offer')),
  'eva.billing_dunning=false,eva.retention_offer=false', 'both flags are born off');
select extensions.throws_ok(
  $q$select public.eva_billing_dunning_plan('f6100000-0000-4000-8000-000000000001')$q$,
  '42501', null, 'a caller without the service role is refused');

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);

-- ── Flag desligada: nada acontece ──
select extensions.is(
  public.eva_billing_dunning_plan('f6100000-0000-4000-8000-000000000001', pg_temp.at_sp(0,12))->>'reason',
  'flag_off', 'with the flag off nothing is planned');
select extensions.is(
  public.eva_billing_dunning_claim('f6100000-0000-4000-8000-000000000001', 10, pg_temp.at_sp(0,12))->>'reason',
  'flag_off', 'with the flag off nothing is claimed');
select extensions.is((select count(*)::integer from private.eva_billing_dunning_messages
  where empresa_id='f6100000-0000-4000-8000-000000000001'), 0, 'no row exists while the flag is off');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f6100000-0000-4000-8000-000000000001','eva.billing_dunning',true);

-- Passo de uma parcela já paga é cancelado pelo plano.
insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for)
values ('f6100000-0000-4000-8000-000000000001','f6600000-0000-4000-8000-000000000004',
        'f6500000-0000-4000-8000-000000000004','D0',pg_temp.today_sp(0));

select extensions.is(
  public.eva_billing_dunning_plan('f6100000-0000-4000-8000-000000000001', pg_temp.at_sp(0,12)) - 'externalEffects',
  '{"planned":3,"cancelled":1}'::jsonb, 'plan creates today''s steps and cancels a paid installment''s step');
select extensions.is(
  (select string_agg(i.installment_number||':'||m.step, ',' order by m.step collate "C")
     from private.eva_billing_dunning_messages m join public.eva_finance_installments i on i.id=m.installment_id
    where m.empresa_id='f6100000-0000-4000-8000-000000000001' and m.status='PLANNED'),
  '1:D0,1:D_MINUS_3,1:D_PLUS_3', 'D-3 before due date, D0 on the due date, D+3 three days late');
select extensions.is(
  public.eva_billing_dunning_plan('f6100000-0000-4000-8000-000000000001', pg_temp.at_sp(0,12))->>'planned',
  '0', 'planning twice is idempotent');

-- ── Horário ──
select extensions.is(
  public.eva_billing_dunning_claim('f6100000-0000-4000-8000-000000000001', 10, pg_temp.at_sp(0,7))->>'reason',
  'outside_send_hours', 'nothing is sent outside the send window');

-- ── Cota do chip (teto 1/dia) e opt-out ──
insert into private.eva_billing_dunning_settings(empresa_id, max_per_chip_day)
values ('f6100000-0000-4000-8000-000000000001', 1);
create temp table claim1 as
select public.eva_billing_dunning_claim('f6100000-0000-4000-8000-000000000001', 10, pg_temp.at_sp(0,12)) as r;
select extensions.is(jsonb_array_length((select r->'items' from claim1)), 1, 'the chip cap lets one message out');
select extensions.is((select (r->>'deferred')::integer from claim1), 1, 'the other message waits for chip capacity');
select extensions.is((select (r->>'skipped')::integer from claim1), 1, 'the opted-out customer is skipped');
select extensions.is(
  (select status||':'||skip_reason from private.eva_billing_dunning_messages
    where installment_id='f6600000-0000-4000-8000-000000000003'),
  'SKIPPED:opted_out', 'opt-out is recorded on the step');
select extensions.ok(exists(select 1 from public.eva_event_ledger
  where empresa_id='f6100000-0000-4000-8000-000000000001' and event_type='billing.dunning.skipped'
    and payload->>'reason'='opted_out'), 'the skip goes to the history');
select extensions.ok(
  (select r#>>'{items,0,idempotencyKey}' from claim1) like 'billing-dunning:%'
  and (select r#>>'{items,0,deviceId}' from claim1)='f6300000-0000-4000-8000-000000000001'
  and (select r#>>'{items,0,destination}' from claim1) in ('5541988886001','5541988886002'),
  'the claim carries the chip of the customer''s conversation and an idempotency key');
select extensions.ok((select r#>>'{items,0,body}' from claim1) !~ '\{\{', 'no placeholder is left in the text');

-- Termina o primeiro e libera a cota.
select extensions.is(
  public.eva_billing_dunning_complete(((select r#>>'{items,0,id}' from claim1))::uuid,
    ((select r#>>'{items,0,claimToken}' from claim1))::uuid, 'SENT')->>'status', 'SENT', 'completion is recorded');
select extensions.is(
  public.eva_billing_dunning_complete(((select r#>>'{items,0,id}' from claim1))::uuid,
    ((select r#>>'{items,0,claimToken}' from claim1))::uuid, 'SENT')->>'reason', 'not_claimed',
  'a second completion is a no-op');
select extensions.ok(exists(select 1 from public.eva_event_ledger
  where empresa_id='f6100000-0000-4000-8000-000000000001' and event_type='billing.dunning.sent'
    and aggregate_type='finance.installment'), 'the send goes to the history');

update private.eva_billing_dunning_settings set max_per_chip_day=30
 where empresa_id='f6100000-0000-4000-8000-000000000001';
create temp table claim2 as
select public.eva_billing_dunning_claim('f6100000-0000-4000-8000-000000000001', 10, pg_temp.at_sp(0,12)) as r;
select extensions.is(jsonb_array_length((select r->'items' from claim2)), 1, 'with capacity back the waiting message goes out');

-- Textos renderizados dos dois envios.
select extensions.ok(
  (select bool_or(x->>'body' like '%R$ 94,91%' and x->>'body' like '%5%')
     from (select jsonb_array_elements(r->'items') x from claim1 union all
           select jsonb_array_elements(r->'items') from claim2) s
    where x->>'step'='D_PLUS_3'),
  'D+3 offers the configured 5% discount (R$ 99,90 -> R$ 94,91)');
select extensions.ok(
  (select bool_or(x->>'body' like 'Oi, Ana!%' and x->>'body' like '%R$ 99,90%')
     from (select jsonb_array_elements(r->'items') x from claim1 union all
           select jsonb_array_elements(r->'items') from claim2) s
    where x->>'step'='D_MINUS_3'),
  'D-3 greets by first name with the amount');

-- Passo superado: um D_PLUS_1 antigo da parcela 2 não sai depois do D+3.
insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for)
values ('f6100000-0000-4000-8000-000000000001','f6600000-0000-4000-8000-000000000002',
        'f6500000-0000-4000-8000-000000000002','D_PLUS_1',pg_temp.today_sp(-1));
select extensions.is(jsonb_array_length(
  public.eva_billing_dunning_claim('f6100000-0000-4000-8000-000000000001', 10, pg_temp.at_sp(0,12))->'items'), 0,
  'an older step of an installment already messaged is not sent');
select extensions.is((select skip_reason from private.eva_billing_dunning_messages
  where installment_id='f6600000-0000-4000-8000-000000000002' and step='D_PLUS_1'), 'superseded',
  'and is marked superseded');

-- ── Negociação ──
select extensions.is(
  public.eva_billing_negotiation_offer('f6600000-0000-4000-8000-000000000002', pg_temp.at_sp(0,12))
    - 'payUntil' - 'externalEffects',
  '{"eligible":true,"daysOverdue":3,"discountBps":500,"amountCents":9990,"finalAmountCents":9491}'::jsonb,
  'negotiation stays inside the discount rules');
select extensions.is(
  public.eva_billing_negotiation_offer('f6600000-0000-4000-8000-000000000004', pg_temp.at_sp(0,12))->>'reason',
  'installment_closed', 'a paid installment has nothing to negotiate');

-- ── Retenção ──
create temp table ret1 as
select public.eva_retention_request_record('f6100000-0000-4000-8000-000000000001',
  'f6500000-0000-4000-8000-000000000001','PRICE','achou caro','WHATSAPP') as r;
select extensions.is((select r->>'offered' from ret1), 'false', 'with the retention flag off no offer is made');
select extensions.is((select status||':'||reason_code from private.eva_retention_requests
  where id=(select (r->>'requestId')::uuid from ret1)), 'RECORDED:PRICE', 'but the reason is recorded');
select extensions.ok(exists(select 1 from public.eva_event_ledger
  where event_type='retention.cancellation_requested' and aggregate_id='f6500000-0000-4000-8000-000000000001'),
  'the cancellation request goes to the history');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f6100000-0000-4000-8000-000000000001','eva.retention_offer',true);
create temp table ret2 as
select public.eva_retention_request_record('f6100000-0000-4000-8000-000000000001',
  'f6500000-0000-4000-8000-000000000001','NOT_USING',null,'WHATSAPP') as r;
select extensions.ok((select (r->>'offered')::boolean and r->>'message' like '%20%%' and r->>'message' like '%R$ 79,92%' from ret2),
  'with the flag on the offer uses the configured discount');
select extensions.is(
  public.eva_retention_request_record('f6100000-0000-4000-8000-000000000001',
    'f6500000-0000-4000-8000-000000000001','PRICE',null,'WHATSAPP')->>'offered',
  'false', 'one offer per contract in 180 days');
select extensions.is(public.eva_retention_decide((select (r->>'requestId')::uuid from ret2), true)->>'accepted',
  'true', 'acceptance is recorded');
select extensions.is(public.eva_retention_decide((select (r->>'requestId')::uuid from ret2), false)->>'reason',
  'no_open_offer', 'a decided offer cannot be decided again');
select extensions.throws_ok(
  $q$select public.eva_retention_request_record('f6100000-0000-4000-8000-000000000001','f6500000-0000-4000-8000-000000000001','BAD',null,'WHATSAPP')$q$,
  '23514', null, 'an unknown reason code is refused');

-- ── Risco ──
create temp table risk as
select public.eva_billing_risk_scores('f6100000-0000-4000-8000-000000000001', 10, pg_temp.at_sp(0,12)) as r;
select extensions.is((select r#>>'{0,contractId}' from risk), 'f6500000-0000-4000-8000-000000000002',
  'the overdue contract ranks first');
select extensions.is(
  (select x->>'score' from (select jsonb_array_elements(r) x from risk) s
    where x->>'contractId'='f6500000-0000-4000-8000-000000000001'),
  '20', 'a recent cancellation request adds 20');
select extensions.ok(
  (select bool_and((x->>'score')::integer between 0 and 100) from (select jsonb_array_elements(r) x from risk) s),
  'scores stay between 0 and 100');
select extensions.is(
  (select x->>'score'||':'||(x->>'band') from (select jsonb_array_elements(r) x from risk) s
    where x->>'contractId'='f6500000-0000-4000-8000-000000000002'),
  '33:MEDIO', 'three days overdue scores 30 + 3');

select * from extensions.finish();
rollback;
