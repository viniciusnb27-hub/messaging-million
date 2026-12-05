-- 20261031240000 (forward-fix, teste real do dono): PAYMENT_UPDATED e PAYMENT_CHECKOUT_VIEWED depois
-- da baixa da mesma cobrança, e PAYMENT_CREATED da cobrança da fila, saem do HELD como IGNORED.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id, name, slug, active) values
  ('f4910000-0000-4000-8000-00000000000a', 'F1 eventos A', 'f1-eventos-a', true),
  ('f4910000-0000-4000-8000-00000000000b', 'F1 eventos B', 'f1-eventos-b', true);

create function pg_temp.ev(p_empresa uuid, p_id text, p_type text, p_pay text, p_category text, p_status text,
  p_hold text) returns void language sql as $$
  insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event, status, hold_reason)
  values (p_empresa, 'acct-f1-ev', p_id, jsonb_build_object('eventId', p_id, 'eventType', p_type, 'paymentId', p_pay,
    'paymentStatus', case when p_category = 'RECEIVED' then 'RECEIVED' else 'PENDING' end, 'category', p_category,
    'grossAmountCents', 5990), p_status, p_hold)
$$;

-- A: cobrança pay_1 já baixada; pay_2 ainda não.
select pg_temp.ev('f4910000-0000-4000-8000-00000000000a', 'e_rec_1', 'PAYMENT_RECEIVED', 'pay_1', 'RECEIVED', 'PROCESSED', null);
select pg_temp.ev('f4910000-0000-4000-8000-00000000000a', 'e_upd_1', 'PAYMENT_UPDATED', 'pay_1', 'OBSERVE', 'HELD', 'event_not_payment_received');
select pg_temp.ev('f4910000-0000-4000-8000-00000000000a', 'e_view_1', 'PAYMENT_CHECKOUT_VIEWED', 'pay_1', 'OBSERVE', 'HELD', 'event_not_payment_received');
select pg_temp.ev('f4910000-0000-4000-8000-00000000000a', 'e_upd_2', 'PAYMENT_UPDATED', 'pay_2', 'OBSERVE', 'HELD', 'event_not_payment_received');
select pg_temp.ev('f4910000-0000-4000-8000-00000000000a', 'e_cre_3', 'PAYMENT_CREATED', 'pay_3', 'OBSERVE', 'HELD', 'contract_receivable_event_not_received');
select pg_temp.ev('f4910000-0000-4000-8000-00000000000a', 'e_res_1', 'PAYMENT_RESTORED', 'pay_1', 'OBSERVE', 'HELD', 'event_not_payment_received');
-- B: mesmo cenário, flag desligada.
select pg_temp.ev('f4910000-0000-4000-8000-00000000000b', 'e_rec_1b', 'PAYMENT_RECEIVED', 'pay_1', 'RECEIVED', 'PROCESSED', null);
select pg_temp.ev('f4910000-0000-4000-8000-00000000000b', 'e_upd_1b', 'PAYMENT_UPDATED', 'pay_1', 'OBSERVE', 'HELD', 'event_not_payment_received');

select extensions.is(private.eva_finance_asaas_inbox_informational('f4910000-0000-4000-8000-00000000000a', 'acct-f1-ev', 100), 0,
  'flag off: nothing changes');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f4910000-0000-4000-8000-00000000000a', 'eva.asaas_eventos_informativos', true);
select extensions.is(private.eva_finance_asaas_inbox_informational('f4910000-0000-4000-8000-00000000000a', 'acct-f1-ev', 100), 3,
  'three informational events leave HELD');
select extensions.is((select string_agg(event_id || '=' || status, ',' order by event_id) from private.eva_finance_asaas_event_inbox
    where empresa_id = 'f4910000-0000-4000-8000-00000000000a'),
  'e_cre_3=IGNORED,e_rec_1=PROCESSED,e_res_1=HELD,e_upd_1=IGNORED,e_upd_2=HELD,e_view_1=IGNORED',
  'UPDATED/CHECKOUT_VIEWED after the receipt and the queue CREATED are IGNORED; UPDATED before the receipt and RESTORED stay HELD');
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox
    where empresa_id = 'f4910000-0000-4000-8000-00000000000a' and event_id = 'e_cre_3'),
  'informational:contract_receivable_event_not_received', 'the original reason is kept');
select extensions.is(private.eva_finance_asaas_inbox_informational('f4910000-0000-4000-8000-00000000000a', 'acct-f1-ev', 100), 0,
  'idempotent');
select extensions.is(private.eva_finance_asaas_inbox_informational('f4910000-0000-4000-8000-00000000000b', 'acct-f1-ev', 100), 0,
  'other company with the flag off: untouched');
select extensions.is((select status from private.eva_finance_asaas_event_inbox
    where empresa_id = 'f4910000-0000-4000-8000-00000000000b' and event_id = 'e_upd_1b'), 'HELD', 'B stays HELD');

select * from extensions.finish();
rollback;
