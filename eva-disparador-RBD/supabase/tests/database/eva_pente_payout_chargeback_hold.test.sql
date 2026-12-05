-- Pente fino (20261120100000): chargeback em aberto segura o repasse da comissão, só com a flag.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

set local session_replication_role = replica;
insert into public.crm_empresas (id, name, slug, active) values
  ('f6100000-0000-4000-8000-000000000001', 'Pente Payout', 'pente-payout', true)
on conflict (id) do update set active = true;
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('f6800000-0000-4000-8000-000000000001', 'f6100000-0000-4000-8000-000000000001', gen_random_uuid(), 'asaas', 'pay_pente_aberto', 'confirmed', 3990, now()),
  ('f6800000-0000-4000-8000-000000000002', 'f6100000-0000-4000-8000-000000000001', gen_random_uuid(), 'asaas', 'pay_pente_ganho', 'confirmed', 3990, now()),
  ('f6800000-0000-4000-8000-000000000003', 'f6100000-0000-4000-8000-000000000001', gen_random_uuid(), 'asaas', 'pay_pente_limpo', 'confirmed', 3990, now());
insert into private.eva_sales_commission_entitlements(id, empresa_id, seller_user_id, period_month, plan_version,
  production_cents, excess_cents, multiplier_bps, entitlement_cents, status) values
  ('f6900000-0000-4000-8000-000000000001', 'f6100000-0000-4000-8000-000000000001', gen_random_uuid(), '2026-11-01', 1,
   3990, 0, 10000, 900, 'vesting');
insert into private.eva_sales_commission_settlements(id, entitlement_id, payment_id, sequence_number, amount_cents, status) values
  ('f6a00000-0000-4000-8000-000000000001', 'f6900000-0000-4000-8000-000000000001', 'f6800000-0000-4000-8000-000000000001', 1, 300, 'earned'),
  ('f6a00000-0000-4000-8000-000000000002', 'f6900000-0000-4000-8000-000000000001', 'f6800000-0000-4000-8000-000000000002', 2, 300, 'earned'),
  ('f6a00000-0000-4000-8000-000000000003', 'f6900000-0000-4000-8000-000000000001', 'f6800000-0000-4000-8000-000000000003', 3, 300, 'earned');
create function pg_temp.event(p_id text, p_type text, p_payment text) returns jsonb language sql as $$
  select jsonb_build_object('eventId',p_id,'eventType',p_type,'paymentId',p_payment,'category','REVIEW_REQUIRED')
$$;
insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event, received_at, status, hold_reason) values
  ('f6100000-0000-4000-8000-000000000001', 'acct-pente', 'evt_p1', pg_temp.event('evt_p1','PAYMENT_CHARGEBACK_REQUESTED','pay_pente_aberto'),
   now() - interval '2 hours', 'HELD', 'review_event_not_terminal'),
  ('f6100000-0000-4000-8000-000000000001', 'acct-pente', 'evt_p2', pg_temp.event('evt_p2','PAYMENT_CHARGEBACK_DISPUTE','pay_pente_aberto'),
   now() - interval '1 hour', 'HELD', 'review_event_not_terminal'),
  ('f6100000-0000-4000-8000-000000000001', 'acct-pente', 'evt_p3', pg_temp.event('evt_p3','PAYMENT_CHARGEBACK_REQUESTED','pay_pente_ganho'),
   now() - interval '2 hours', 'HELD', 'review_event_not_terminal'),
  ('f6100000-0000-4000-8000-000000000001', 'acct-pente', 'evt_p4', pg_temp.event('evt_p4','PAYMENT_AWAITING_CHARGEBACK_REVERSAL','pay_pente_ganho'),
   now() - interval '1 hour', 'HELD', 'review_event_not_terminal'),
  -- mesmo paymentId em outra empresa não conta
  (gen_random_uuid(), 'acct-outra', 'evt_p5', pg_temp.event('evt_p5','PAYMENT_CHARGEBACK_REQUESTED','pay_pente_limpo'),
   now() - interval '1 hour', 'HELD', 'review_event_not_terminal');
set local session_replication_role = origin;

select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.bank_payout_chargeback_hold'),
  false, 'flag nasce desligada');
select ok(not has_function_privilege('service_role', 'private.eva_bank_payment_chargeback_open(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_bank_payment_chargeback_open(uuid)', 'EXECUTE'),
  'leitura do chargeback fora da API');

select ok(private.eva_bank_payment_chargeback_open('f6800000-0000-4000-8000-000000000001'), 'pedido seguido de disputa: em aberto');
select ok(not private.eva_bank_payment_chargeback_open('f6800000-0000-4000-8000-000000000002'), 'disputa ganha fecha o chargeback');
select ok(not private.eva_bank_payment_chargeback_open('f6800000-0000-4000-8000-000000000003'), 'evento de outra empresa não conta');
select ok(not private.eva_bank_payment_chargeback_open(gen_random_uuid()), 'pagamento inexistente não trava');

-- Flag desligada: igual a hoje.
select ok(private.eva_bank_settlement_payable('f6a00000-0000-4000-8000-000000000001'), 'sem flag, a comissão segue pagável');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f6100000-0000-4000-8000-000000000001', 'eva.bank_payout_chargeback_hold', true);

select ok(not private.eva_bank_settlement_payable('f6a00000-0000-4000-8000-000000000001'), 'com flag, chargeback em aberto segura');
select ok(private.eva_bank_settlement_payable('f6a00000-0000-4000-8000-000000000002'), 'com flag, disputa ganha libera');
select ok(private.eva_bank_settlement_payable('f6a00000-0000-4000-8000-000000000003'), 'com flag, pagamento sem chargeback segue');

set local session_replication_role = replica;
update private.eva_sales_commission_settlements set reversed_at = now() where id = 'f6a00000-0000-4000-8000-000000000003';
set local session_replication_role = origin;
select ok(not private.eva_bank_settlement_payable('f6a00000-0000-4000-8000-000000000003'), 'comissão revertida continua fora');

select * from finish();
rollback;
