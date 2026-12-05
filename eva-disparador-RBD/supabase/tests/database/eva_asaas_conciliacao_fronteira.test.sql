-- Fronteira da conciliação (20261107100000): gf-saas: fora da caixa da EVA com a flag, recebimento
-- em dinheiro só registrado e, no relatório, checkout sem correlação, chargeback e estorno parcial
-- como divergência. Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(21);

insert into public.crm_empresas(id,name,slug,active)
values ('f4920000-0000-4000-8000-000000000001','Fronteira fixture','fronteira-fixture',true);

create function pg_temp.received(p_payment text, p_reference text default null) returns jsonb
language sql as $$
  select jsonb_build_object('eventId','eva_reconcile_'||p_payment,
    'eventType','PAYMENT_RECEIVED','paymentId',p_payment,'paymentStatus','RECEIVED',
    'grossAmountCents',3990,'netAmountCents',3890,'externalReference',p_reference,
    'paymentDate',to_char((now() at time zone 'America/Sao_Paulo')::date,'YYYY-MM-DD'),
    'category','RECEIVED')
$$;
create function pg_temp.cash(p_payment text, p_event text default null) returns jsonb
language sql as $$
  select jsonb_build_object('eventId',coalesce(p_event,'eva_reconcile_cash_'||p_payment),
    'eventType','PAYMENT_RECEIVED_IN_CASH','paymentId',p_payment,'paymentStatus','RECEIVED_IN_CASH',
    'grossAmountCents',3990,'netAmountCents',null,'externalReference',null,
    'paymentDate',to_char((now() at time zone 'America/Sao_Paulo')::date,'YYYY-MM-DD'),
    'category','OBSERVE')
$$;
create function pg_temp.provider(p_payment text, p_status text, p_reference text) returns void
language sql as $$
  insert into private.eva_finance_asaas_provider_payments(empresa_id,account_ref,provider_payment_id,
    provider_status,gross_amount_cents,payment_date,external_reference)
  values ('f4920000-0000-4000-8000-000000000001','acc-fr-c',p_payment,p_status,3990,
    (now() at time zone 'America/Sao_Paulo')::date,p_reference)
$$;
create function pg_temp.held(p_payment text, p_type text, p_status text, p_category text, p_hold text)
returns void language sql as $$
  insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,status,hold_reason)
  values ('f4920000-0000-4000-8000-000000000001','acc-fr-c','evt_'||p_payment||'_'||p_type,
    jsonb_build_object('eventId','evt_'||p_payment||'_'||p_type,'eventType',p_type,'paymentId',p_payment,
      'paymentStatus',p_status,'category',p_category,'grossAmountCents',3990),'HELD',p_hold)
$$;
create function pg_temp.report() returns jsonb language sql as $$
  select (private.eva_finance_asaas_reconciliation_daily_build('f4920000-0000-4000-8000-000000000001',
    'acc-fr-c',(now() at time zone 'America/Sao_Paulo')::date,false))->'summary'
$$;

select extensions.ok(
  (select count(*) = 3 and bool_and(not enabled) from private.eva_feature_flag_defaults
    where flag_key in ('eva.asaas_conciliacao_separa_saas','eva.asaas_relatorio_divergencias',
      'eva.gestor_saas_conciliacao')),
  'the three flags are born off');

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);

-- Flag desligada: o comportamento de antes (a referência SaaS entra na caixa em repair).
create temp table run_a as
select public.eva_finance_asaas_reconciliation_begin('f4920000-0000-4000-8000-000000000001','acc-fr-a','repair',900) as r;
select extensions.is((public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run_a),
  jsonb_build_array(pg_temp.received('pay_saas_a','gf-saas:7a000000-0000-4000-8000-000000000001')),0))->>'injected','1',
  'flag off: the SaaS reference is treated as before');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values ('f4920000-0000-4000-8000-000000000001','eva.asaas_conciliacao_separa_saas',true);

-- Flag ligada: a fatura SaaS não entra; o pagamento da EVA do mesmo lote segue normal.
create temp table run_b as
select public.eva_finance_asaas_reconciliation_begin('f4920000-0000-4000-8000-000000000001','acc-fr-b','repair',900) as r;
create temp table ingest_b as
select public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run_b),
  jsonb_build_array(pg_temp.received('pay_saas_b','gf-saas:7a000000-0000-4000-8000-000000000002'),
    pg_temp.received('pay_eva_b','eva_sale:x:y')),0) as r;
select extensions.is((select r->>'saasSkipped' from ingest_b),'1','flag on: the SaaS reference is skipped');
select extensions.is((select r->>'injected' from ingest_b),'1','an EVA payment in the same batch still enters');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_event_inbox
  where account_ref='acc-fr-b' and normalized_event->>'paymentId'='pay_saas_b'),0,'nothing reaches the EVA inbox');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_provider_payments
  where account_ref='acc-fr-b' and provider_payment_id='pay_saas_b'),0,'nothing reaches the provider snapshot');

-- Dinheiro: fica registrado, nunca entra na caixa, nem em repair.
create temp table ingest_cash as
select public.eva_finance_asaas_reconciliation_ingest((select (r->>'runId')::uuid from run_b),
  jsonb_build_array(pg_temp.cash('pay_cash_b'),pg_temp.cash('pay_cash_bad','eva_reconcile_pay_cash_bad')),0) as r;
select extensions.is((select r->>'cashSeen' from ingest_cash),'1','a cash receipt is recorded');
select extensions.is((select r->>'invalid' from ingest_cash),'1','a cash event with another id is refused');
select extensions.is((select provider_status from private.eva_finance_asaas_provider_payments
  where account_ref='acc-fr-b' and provider_payment_id='pay_cash_b'),'RECEIVED_IN_CASH','the snapshot keeps the cash status');
select extensions.is((select count(*)::integer from private.eva_finance_asaas_event_inbox
  where account_ref='acc-fr-b' and normalized_event->>'paymentId'='pay_cash_b'),0,'cash never enters the inbox');

-- Relatório. Sem correlação: checkout da EVA, cobrança alheia e fatura SaaS.
select pg_temp.provider('pay_unknown','RECEIVED','eva_sale:contrato:parcela');
select pg_temp.held('pay_unknown','PAYMENT_RECEIVED','RECEIVED','RECEIVED','canonical_correlation_missing_or_mismatched');
select pg_temp.provider('pay_other','RECEIVED','outra-referencia');
select pg_temp.held('pay_other','PAYMENT_RECEIVED','RECEIVED','RECEIVED','canonical_correlation_missing_or_mismatched');
select pg_temp.provider('pay_saas_c','RECEIVED','gf-saas:7a000000-0000-4000-8000-000000000003');
select pg_temp.held('pay_cb','PAYMENT_CHARGEBACK_REQUESTED','CHARGEBACK_REQUESTED','REVIEW_REQUIRED','review_event_not_terminal');
select pg_temp.held('pay_pr','PAYMENT_PARTIALLY_REFUNDED','RECEIVED','REVIEW_REQUIRED','review_event_not_terminal');

select extensions.is((pg_temp.report()->>'notEvaCharge'),'2',
  'report flag off: the unknown checkout is still NOT_EVA_CHARGE');
select extensions.is((pg_temp.report()->>'divergences'),'0','report flag off: no new divergence');
select extensions.is((pg_temp.report()#>>'{asaasReceived,count}'),'2','the SaaS invoice stays out of the report');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values ('f4920000-0000-4000-8000-000000000001','eva.asaas_relatorio_divergencias',true);
select pg_temp.provider('pay_cash_c','RECEIVED_IN_CASH',null);

select extensions.is((pg_temp.report()->>'evaCheckoutUncorrelated'),'1','the paid unknown checkout is a divergence');
select extensions.is((pg_temp.report()->>'notEvaCharge'),'1','a charge that is not the EVA stays NOT_EVA_CHARGE');
select extensions.is((pg_temp.report()->>'chargeback'),'1','a held chargeback is reported');
select extensions.is((pg_temp.report()->>'partialRefund'),'1','a held partial refund is reported');
select extensions.is((pg_temp.report()->>'cashNotPosted'),'1','a cash receipt without posting is reported');
select extensions.is((pg_temp.report()->>'divergences'),'4','the four cases count as divergences');
select extensions.is((pg_temp.report()#>>'{asaasReceived,count}'),'2','cash and review events are not Asaas balance');
select extensions.is((select count(*)::integer from public.eva_finance_payments
  where empresa_id='f4920000-0000-4000-8000-000000000001'),0,'the report posts nothing');

select * from extensions.finish();
rollback;
