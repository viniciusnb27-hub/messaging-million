-- Decisões do dono (20261107110000): chargeback de venda avulsa suspende e devolve o acesso, e a baixa
-- em dinheiro espera a Diretoria. O estorno só integral fica em eva_f10_pagamento_ampliado.test.sql.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- 1 Diretoria · 2 supervisor
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
select ('f5000000-0000-4000-8000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000', 'authenticated',
  'authenticated', 'dono-u' || n || '@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 2) n
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
select ('f5000000-0000-4000-8000-00000000000' || n)::uuid, 'Dono U' || n, 'dono-u' || n || '@example.test', true
from generate_series(1, 2) n
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('f5100000-0000-4000-8000-000000000001', 'Decisoes Tenant', 'decisoes-tenant', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('f5100000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000001', 'c_level', '{}'::jsonb, true),
  ('f5100000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000002', 'supervisor', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true, role = excluded.role;

select set_config('decisoes.product', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);

set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('f5400000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', gen_random_uuid(), gen_random_uuid(), 'Lead Decisoes');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id, source_lead_id) values
  ('f5500000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', 'person', 'Cliente Decisoes', '5541988820001', 'dono', 'c1',
   'f5400000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id, commercial_snapshot, activated_at, product_id, source_lead_id) values
  ('f5600000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', 'f5500000-0000-4000-8000-000000000001', 'DONO-1',
   'active', 3990, 'dono', 'k1', '{"patientPlan":{"totalLives":1}}', '2026-09-01', current_setting('decisoes.product')::uuid,
   'f5400000-0000-4000-8000-000000000001');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('f5700000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001', 1,
   (now() at time zone 'America/Sao_Paulo')::date - 5, 3990, 'paid', 'dono', 'i1'),
  ('f5700000-0000-4000-8000-000000000002', 'f5100000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001', 2,
   (now() at time zone 'America/Sao_Paulo')::date - 4, 3990, 'paid', 'dono', 'i2'),
  ('f5700000-0000-4000-8000-000000000003', 'f5100000-0000-4000-8000-000000000001', 'f5600000-0000-4000-8000-000000000001', 3,
   (now() at time zone 'America/Sao_Paulo')::date + 25, 3990, 'pending', 'dono', 'i3');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('f5800000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', 'f5700000-0000-4000-8000-000000000001', 'asaas',
   'pay_cb_won', 'confirmed', 3990, now() - interval '3 hours'),
  ('f5800000-0000-4000-8000-000000000002', 'f5100000-0000-4000-8000-000000000001', 'f5700000-0000-4000-8000-000000000002', 'asaas',
   'pay_cb_lost', 'refunded', 3990, now() - interval '3 hours');
insert into public.eva_clinic_entitlements(id, empresa_id, product_id, client_id, entitlement_type, status, remaining_uses, valid_until, source_ref, metadata) values
  ('f5900000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', current_setting('decisoes.product')::uuid,
   'f5400000-0000-4000-8000-000000000001', 'PA', 'ACTIVE', null, now() + interval '20 days', 'asaas:f5800000-0000-4000-8000-000000000001', '{}'),
  ('f5900000-0000-4000-8000-000000000002', 'f5100000-0000-4000-8000-000000000001', current_setting('decisoes.product')::uuid,
   'f5400000-0000-4000-8000-000000000001', 'CONSULTA', 'SUSPENDED', 1, now() + interval '20 days', 'dono-suspenso-por-outro-motivo', '{}'),
  ('f5900000-0000-4000-8000-000000000003', 'f5100000-0000-4000-8000-000000000001', current_setting('decisoes.product')::uuid,
   'f5400000-0000-4000-8000-000000000001', 'PA', 'SUSPENDED', null, now() + interval '20 days', 'asaas:f5800000-0000-4000-8000-000000000002', '{}');

create function pg_temp.event(p_id text, p_type text, p_payment text, p_status text) returns jsonb language sql as $$
  select jsonb_build_object('eventId',p_id,'eventType',p_type,'paymentId',p_payment,'paymentStatus',p_status,
    'grossAmountCents',3990,'netAmountCents',3890,'externalReference',null,'paymentDate',null,'category','REVIEW_REQUIRED')
$$;
insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, normalized_event, received_at, status, hold_reason) values
  ('f5a00000-0000-4000-8000-000000000001', 'f5100000-0000-4000-8000-000000000001', 'acct-dono', 'evt_cb_1',
   pg_temp.event('evt_cb_1','PAYMENT_CHARGEBACK_REQUESTED','pay_cb_won','CHARGEBACK_REQUESTED'), now() - interval '2 hours', 'HELD', 'review_event_not_terminal'),
  ('f5a00000-0000-4000-8000-000000000002', 'f5100000-0000-4000-8000-000000000001', 'acct-dono', 'evt_cb_2',
   pg_temp.event('evt_cb_2','PAYMENT_CHARGEBACK_DISPUTE','pay_cb_won','CHARGEBACK_DISPUTE'), now() - interval '90 minutes', 'HELD', 'review_event_not_terminal'),
  ('f5a00000-0000-4000-8000-000000000003', 'f5100000-0000-4000-8000-000000000001', 'acct-dono', 'evt_cb_3',
   pg_temp.event('evt_cb_3','PAYMENT_CHARGEBACK_REQUESTED','pay_cb_lost','CHARGEBACK_REQUESTED'), now() - interval '1 hour', 'HELD', 'review_event_not_terminal'),
  ('f5a00000-0000-4000-8000-000000000004', 'f5100000-0000-4000-8000-000000000001', 'acct-dono', 'evt_cb_4',
   pg_temp.event('evt_cb_4','PAYMENT_CHARGEBACK_REQUESTED','pay_sem_baixa','CHARGEBACK_REQUESTED'), now() - interval '1 hour', 'HELD', 'review_event_not_terminal');
insert into private.eva_clinic_received_entitlements(entitlement_id, payment_id, inbox_id) values
  ('f5900000-0000-4000-8000-000000000001', 'f5800000-0000-4000-8000-000000000001', 'f5a00000-0000-4000-8000-000000000001'),
  ('f5900000-0000-4000-8000-000000000002', 'f5800000-0000-4000-8000-000000000001', 'f5a00000-0000-4000-8000-000000000001'),
  ('f5900000-0000-4000-8000-000000000003', 'f5800000-0000-4000-8000-000000000002', 'f5a00000-0000-4000-8000-000000000003');
insert into private.eva_finance_asaas_payment_correlations(empresa_id, account_ref, provider_payment_id, installment_id, product_id,
  beneficiary_client_id, entitlement_type, source_contract_id, expected_amount_cents) values
  ('f5100000-0000-4000-8000-000000000001', 'acct-dono', 'pay_cash', 'f5700000-0000-4000-8000-000000000003',
   current_setting('decisoes.product')::uuid, 'f5400000-0000-4000-8000-000000000001', 'PA',
   'f5600000-0000-4000-8000-000000000001', 3990);
set local session_replication_role = origin;

create function pg_temp.as_user(p_n integer) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"f5000000-0000-4000-8000-00000000000%s","role":"authenticated"}', p_n), true),
         set_config('request.jwt.claim.sub', format('f5000000-0000-4000-8000-00000000000%s', p_n), true),
         set_config('request.jwt.claim.role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(integer) to authenticated;
create function pg_temp.cash(p_payment text) returns jsonb language sql as $$
  select jsonb_build_object('eventId','eva_reconcile_cash_'||p_payment,'eventType','PAYMENT_RECEIVED_IN_CASH','paymentId',p_payment,
    'paymentStatus','RECEIVED_IN_CASH','grossAmountCents',3990,'netAmountCents',null,'externalReference',null,
    'paymentDate','2026-11-05','category','OBSERVE')
$$;

-- ── Flags e grants ──
select is((select string_agg(flag_key || '=' || enabled, ',' order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.asaas_chargeback_avulsa', 'eva.asaas_baixa_dinheiro')),
  'eva.asaas_baixa_dinheiro=false,eva.asaas_chargeback_avulsa=false', 'flags novas nascem desligadas');
select ok(strpos(pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)'::regprocedure),
  'if v_locked and v_chargeback then') > 0, 'o seletor só chama o passo com a flag e a trava');
select ok(not has_function_privilege('authenticated', 'private.eva_finance_asaas_inbox_chargeback(uuid,text,integer)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_finance_cash_review_register(uuid,text,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_finance_cash_receipt_confirm(uuid,text,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_finance_cash_receipt_confirm(uuid,text,text)', 'EXECUTE'),
  'passos internos fora da API; confirmar só com sessão');
select ok((select relrowsecurity from pg_class where oid = 'private.eva_finance_asaas_cash_reviews'::regclass), 'tabela nova com RLS');

-- ── Chargeback: pedido e disputa suspendem ──
select is(private.eva_finance_asaas_inbox_chargeback('f5100000-0000-4000-8000-000000000001', 'acct-dono', 10),
  '{"restored": 0, "skipped": 1, "suspended": 1}'::jsonb, 'suspende uma vez e pula o pagamento já estornado');
select is((select status from public.eva_clinic_entitlements where id = 'f5900000-0000-4000-8000-000000000001'),
  'SUSPENDED', 'o pedido suspende o acesso');
select is((select status from public.eva_finance_payments where id = 'f5800000-0000-4000-8000-000000000001'),
  'confirmed', 'durante a disputa não há baixa financeira');
select is((select hold_reason from private.eva_finance_asaas_event_inbox where id = 'f5a00000-0000-4000-8000-000000000003'),
  'chargeback_after_reversal', 'disputa perdida já baixada pelo PAYMENT_REFUNDED');
select is((select hold_reason from private.eva_finance_asaas_event_inbox where id = 'f5a00000-0000-4000-8000-000000000004'),
  'review_event_not_terminal', 'sem baixa local o evento espera a próxima rodada');
select is((select count(*)::integer from public.eva_event_ledger where aggregate_id = 'f5800000-0000-4000-8000-000000000001'
    and event_type = 'finance.asaas_payment.chargeback_suspended'), 2, 'pedido e disputa ficam no histórico');

-- ── Disputa ganha: volta sozinho, só o que o chargeback suspendeu ──
insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, normalized_event, status, hold_reason) values
  ('f5a00000-0000-4000-8000-000000000005', 'f5100000-0000-4000-8000-000000000001', 'acct-dono', 'evt_cb_5',
   pg_temp.event('evt_cb_5','PAYMENT_AWAITING_CHARGEBACK_REVERSAL','pay_cb_won','AWAITING_CHARGEBACK_REVERSAL'), 'HELD', 'review_event_not_terminal');
select is(private.eva_finance_asaas_inbox_chargeback('f5100000-0000-4000-8000-000000000001', 'acct-dono', 10),
  '{"restored": 1, "skipped": 0, "suspended": 0}'::jsonb, 'disputa ganha devolve o acesso');
select is((select status from public.eva_clinic_entitlements where id = 'f5900000-0000-4000-8000-000000000001'),
  'ACTIVE', 'o acesso volta');
select is((select status from public.eva_clinic_entitlements where id = 'f5900000-0000-4000-8000-000000000002'),
  'SUSPENDED', 'suspensão por outro motivo continua');
select ok((select not (metadata ? 'chargebackSuspendedAt') and metadata ? 'chargebackRestoredAt'
    from public.eva_clinic_entitlements where id = 'f5900000-0000-4000-8000-000000000001'), 'marca do chargeback sai, marca da volta entra');
select is((select (payload->>'restoredEntitlements')::integer from public.eva_event_ledger
    where aggregate_id = 'f5800000-0000-4000-8000-000000000001' and event_type = 'finance.asaas_payment.chargeback_won'),
  1, 'a volta fica no histórico');

-- ── Baixa em dinheiro ──
select private.eva_finance_cash_review_register('f5100000-0000-4000-8000-000000000001', 'acct-dono', pg_temp.cash('pay_cash'));
select is((select count(*)::integer from private.eva_finance_asaas_cash_reviews where empresa_id = 'f5100000-0000-4000-8000-000000000001'),
  0, 'flag desligada: nada entra em conferência');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f5100000-0000-4000-8000-000000000001', 'eva.asaas_baixa_dinheiro', true);
select private.eva_finance_cash_review_register('f5100000-0000-4000-8000-000000000001', 'acct-dono', pg_temp.cash('pay_cash'));
select private.eva_finance_cash_review_register('f5100000-0000-4000-8000-000000000001', 'acct-dono', pg_temp.cash('pay_cash'));
select private.eva_finance_cash_review_register('f5100000-0000-4000-8000-000000000001', 'acct-dono', pg_temp.cash('pay_alheio'));
select is((select count(*)::integer from private.eva_finance_asaas_cash_reviews where status = 'PENDING'
    and empresa_id = 'f5100000-0000-4000-8000-000000000001'), 2, 'uma conferência por cobrança');
select ok(not exists (select 1 from public.eva_finance_payments where provider_payment_id = 'pay_cash')
  and not exists (select 1 from private.eva_finance_asaas_event_inbox where normalized_event->>'paymentId' = 'pay_cash'),
  'em conferência não há receita nem evento na caixa');

create temp table dono_review on commit drop as
  select id, provider_payment_id from private.eva_finance_asaas_cash_reviews where empresa_id = 'f5100000-0000-4000-8000-000000000001';
grant select on dono_review to authenticated;

select pg_temp.as_user(2);
set local role authenticated;
select throws_ok(format($$select public.eva_finance_cash_receipt_confirm(%L, 'PAID', 'conferi o dinheiro')$$,
    (select id from dono_review where provider_payment_id = 'pay_cash')),
  '42501', 'finance_cash_access_denied', 'supervisor não confirma');
reset role;
select pg_temp.as_user(1);
set local role authenticated;
select throws_ok(format($$select public.eva_finance_cash_receipt_confirm(%L, 'COURTESY', 'conferi o dinheiro')$$,
    (select id from dono_review where provider_payment_id = 'pay_cash')),
  '22023', 'finance_cash_outcome_invalid', 'só o desfecho pago existe');
select throws_ok(format($$select public.eva_finance_cash_receipt_confirm(%L, 'PAID', 'x')$$,
    (select id from dono_review where provider_payment_id = 'pay_cash')),
  '22023', 'finance_cash_note_required', 'confirmar exige a conferência escrita');
select throws_ok(format($$select public.eva_finance_cash_receipt_confirm(%L, 'PAID', 'conferi o dinheiro')$$,
    (select id from dono_review where provider_payment_id = 'pay_alheio')),
  '22023', 'finance_cash_uncorrelated', 'cobrança que não é da EVA não vira evento');
select is(public.eva_finance_cash_receipt_confirm((select id from dono_review where provider_payment_id = 'pay_cash'),
  'PAID', 'conferi o dinheiro')->>'status', 'CONFIRMED_PAID', 'a Diretoria confirma');
select throws_ok(format($$select public.eva_finance_cash_receipt_confirm(%L, 'PAID', 'conferi o dinheiro')$$,
    (select id from dono_review where provider_payment_id = 'pay_cash')),
  '22023', 'finance_cash_not_pending', 'confirma uma vez só');
select is((public.eva_finance_cash_receipt_list('f5100000-0000-4000-8000-000000000001')->>'canConfirm')::boolean, true, 'a lista diz quem confirma');
reset role;
select is((select normalized_event->>'category' || ':' || (normalized_event->>'netAmountCents') from private.eva_finance_asaas_event_inbox
    where event_id = 'eva_cash_confirmed_pay_cash'), 'RECEIVED:3990', 'confirmado vira o evento RECEIVED, sem taxa do Asaas');
select is((select status from private.eva_finance_asaas_event_inbox where event_id = 'eva_cash_confirmed_pay_cash'),
  'PENDING_PROCESSING', 'quem baixa é o processador canônico');
select is((select actor_user_id from public.eva_event_ledger where event_type = 'finance.cash_receipt.confirmed'
    and aggregate_id = (select id from dono_review where provider_payment_id = 'pay_cash')),
  'f5000000-0000-4000-8000-000000000001'::uuid, 'o histórico guarda quem confirmou');

-- Desfeito no Asaas antes de confirmar.
insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event, received_at) values
  ('f5100000-0000-4000-8000-000000000001', 'acct-dono', 'evt_undone',
   pg_temp.event('evt_undone','PAYMENT_RECEIVED_IN_CASH_UNDONE','pay_alheio','PENDING'), clock_timestamp() + interval '1 minute');
select pg_temp.as_user(1);
set local role authenticated;
select is(public.eva_finance_cash_receipt_confirm((select id from dono_review where provider_payment_id = 'pay_alheio'),
  'PAID', 'conferi o dinheiro')->>'status', 'UNDONE', 'baixa desfeita fecha sem lançar');
reset role;

select * from extensions.finish();
rollback;
