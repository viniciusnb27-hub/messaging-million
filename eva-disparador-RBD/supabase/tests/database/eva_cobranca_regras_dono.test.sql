-- 20261031230300 (Trem 47, F1): regras de cobrança do dono sobre a S7 e a régua, atrás de
-- eva.cobranca_regras_dono. Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
-- Cobre: flag off (S7 e régua como antes), "não contratou" em 30 dias (Perdido, sem multa, Asaas na
-- fila), suspenso no 3º dia, cancelado no 30º com multa de 30% do restante, pagou libera na hora com
-- o PA de volta, pagamento no último minuto, isolamento por empresa, idempotência, régua 1/7/25 e
-- reativação proporcional por dia.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.d(p_days integer) returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date + p_days
$$;
create function pg_temp.u(p_prefix text, p_n integer) returns uuid language sql immutable as $$
  select (p_prefix || '-0000-4000-8000-' || lpad(p_n::text, 12, '0'))::uuid
$$;

-- ── Catálogo ──
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.cobranca_regras_dono'),
  false, 'the owner-rules flag is born off');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname, p.oid, 'EXECUTE'))
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  cross join (values ('anon'), ('authenticated'), ('service_role')) r(rolname)
  where n.nspname = 'private' and p.proname in ('eva_billing_nonpayment_lift_paid', 'eva_billing_nonpayment_cut_pa_recorded',
    'eva_billing_reactivation_amount', 'eva_billing_dunning_plan_dono')), 'no API role executes the new private helpers');
select extensions.ok((select p.prosecdef and p.proconfig = array['search_path=""']
    and has_function_privilege('authenticated', p.oid, 'EXECUTE') and not has_function_privilege('anon', p.oid, 'EXECUTE')
    and not has_function_privilege('service_role', p.oid, 'EXECUTE')
  from pg_proc p where p.oid = 'public.eva_billing_reactivation_quote(uuid,uuid,date,date)'::regprocedure),
  'the reactivation quote is a definer for signed-in users only');
select extensions.ok((select c.relrowsecurity from pg_class c where c.oid = 'private.eva_billing_nonpayment_pa_cuts'::regclass)
  and not has_table_privilege('service_role', 'private.eva_billing_nonpayment_pa_cuts', 'SELECT'),
  'the PA cut table keeps RLS on and no API role reads it');

-- ── Reativação: proporcional por dia (mensalidade × dias / 30) ──
select extensions.is(array[private.eva_billing_reactivation_amount(5990, '2026-11-01', '2026-12-01'),
    private.eva_billing_reactivation_amount(5990, '2026-11-01', '2026-11-16'),
    private.eva_billing_reactivation_amount(5990, '2026-11-01', '2026-11-02'),
    private.eva_billing_reactivation_amount(3990, '2026-11-01', '2026-11-11')],
  array[5990::bigint, 2995, 200, 1330], 'default 30 days = one month; 15 days = half; 1 day = R$ 2,00; rounding to the cent');
select extensions.ok(private.eva_billing_reactivation_amount(5990, '2026-11-01', '2026-11-01') is null
  and private.eva_billing_reactivation_amount(5990, '2026-11-02', '2026-11-01') is null,
  'a due date on or before the payment has no amount');

-- ── Fixtures: empresa A (regras do dono) e B (nada ligado) ──
insert into auth.users(id, aud, role, email, created_at, updated_at)
values ('c8000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'f47-dono@example.invalid', now(), now());
insert into public.crm_empresas(id, name, slug, active) values
  ('c8100000-0000-4000-8000-00000000000a', 'F47 A', 'f47-a', true),
  ('c8100000-0000-4000-8000-00000000000b', 'F47 B', 'f47-b', true);
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict (code) do update set status = 'active';
select set_config('test.product', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);
insert into public.profiles(id, active) values ('c8000000-0000-4000-8000-000000000001', true)
  on conflict (id) do update set active = true;
insert into public.crm_empresa_members(empresa_id, user_id, role, active)
  values ('c8100000-0000-4000-8000-00000000000a', 'c8000000-0000-4000-8000-000000000001', 'admin', true);
insert into public.agents(id, user_id, empresa_id, name, type, status)
  values ('c8140000-0000-4000-8000-000000000001', 'c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-00000000000a',
    'Agente F47', 'receptive', 'active');
insert into public.eva_clinic_product_config(empresa_id, product_id, provider_key, default_agent_id, base_url, enabled, effect_mode, metadata)
  values ('c8100000-0000-4000-8000-00000000000a', current_setting('test.product')::uuid, 'MOBIMEDICAL',
    'c8140000-0000-4000-8000-000000000001', 'https://clinic.invalid', true, 'ACTIVE', '{}');
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('c8110000-0000-4000-8000-00000000000a', 'F47 A', 'c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-00000000000a'),
  ('c8110000-0000-4000-8000-00000000000b', 'F47 B', 'c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-00000000000b');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('c8120000-0000-4000-8000-00000000000a', 'c8110000-0000-4000-8000-00000000000a', 'F47', 'c8100000-0000-4000-8000-00000000000a'),
  ('c8120000-0000-4000-8000-00000000000b', 'c8110000-0000-4000-8000-00000000000b', 'F47', 'c8100000-0000-4000-8000-00000000000b');

-- Casos (n): empresa, status, já pagou, dias de atraso da parcela que decide, assinatura, fidelidade.
--  1 A novo  29 (não age: "não contratou" é no dia 30)
--  2 A novo  30 (não contratou: cancela, Asaas na fila, Perdido)
--  3 A novo  31 UNKNOWN sem id no Asaas (REVIEW, caso S1)
--  4 A ativo 2  (não age)
--  5 A ativo 3  (suspende; depois paga e libera com o PA de volta)
--  6 A ativo 30 com fidelidade de 12 meses (cancela com multa de 30% do restante)
--  7 A ativo 30, PAYMENT_RECEIVED na inbox ainda não baixado (último minuto)
--  8 A ativo 29 (suspende, não cancela)
--  9 B novo  31 (outra empresa: nada ligado)
create temporary table f47_case(n integer primary key, empresa uuid, status text, paid boolean, late integer,
  sub_status text, provider boolean, intent_status text, fidelity boolean) on commit drop;
insert into f47_case values
  (1, 'c8100000-0000-4000-8000-00000000000a', 'draft', false, 29, 'CREATED', true, 'CREATED', false),
  (2, 'c8100000-0000-4000-8000-00000000000a', 'draft', false, 30, 'CREATED', true, 'CREATED', false),
  (3, 'c8100000-0000-4000-8000-00000000000a', 'draft', false, 31, 'UNKNOWN', false, 'UNKNOWN', false),
  (4, 'c8100000-0000-4000-8000-00000000000a', 'active', true, 2, 'CREATED', true, 'CREATED', false),
  (5, 'c8100000-0000-4000-8000-00000000000a', 'active', true, 3, 'CREATED', true, 'CREATED', false),
  (6, 'c8100000-0000-4000-8000-00000000000a', 'active', true, 30, 'CREATED', true, 'CREATED', true),
  (7, 'c8100000-0000-4000-8000-00000000000a', 'active', true, 30, 'CREATED', true, 'CREATED', false),
  (8, 'c8100000-0000-4000-8000-00000000000a', 'active', true, 29, 'CREATED', true, 'CREATED', false),
  (9, 'c8100000-0000-4000-8000-00000000000b', 'draft', false, 31, 'CREATED', true, 'CREATED', false);
grant all on f47_case to public;

insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name)
select pg_temp.u('c8130000', n), empresa,
  case when empresa = 'c8100000-0000-4000-8000-00000000000a' then 'c8110000-0000-4000-8000-00000000000a'::uuid
       else 'c8110000-0000-4000-8000-00000000000b'::uuid end,
  case when empresa = 'c8100000-0000-4000-8000-00000000000a' then 'c8120000-0000-4000-8000-00000000000a'::uuid
       else 'c8120000-0000-4000-8000-00000000000b'::uuid end, 'Paciente F47 ' || n from f47_case;
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, source_lead_id, legacy_source, legacy_id)
select pg_temp.u('c8200000', n), empresa, 'person', 'Paciente F47 ' || n, pg_temp.u('c8130000', n), 'f47-test', 'cu' || n from f47_case;
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, gross_amount_cents,
  monthly_amount_cents, legacy_source, legacy_id)
select pg_temp.u('c8300000', n), empresa, pg_temp.u('c8200000', n), pg_temp.u('c8130000', n), 'F47-' || n, status, 5990, 5990,
  'f47-test', 'k' || n
  from f47_case;
select set_config('eva.contract_fidelity_writer', 'on', true);
update public.eva_finance_contracts set fidelity_months = 12, fidelity_starts_on = pg_temp.d(-60), lives_count = 1,
  terms_version_id = 'portal-paciente-termos-v3',
  fidelity_ends_on = (pg_temp.d(-60) + interval '12 months')::date
 where id in (select pg_temp.u('c8300000', n) from f47_case where fidelity);
select set_config('eva.contract_fidelity_writer', 'off', true);
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
  status, legacy_source, legacy_id)
select pg_temp.u('c8400000', n), empresa, pg_temp.u('c8300000', n), 1,
  pg_temp.d(case when paid then -late - 30 else -late end), 5990,
  case when paid then 'paid' else 'overdue' end, 'f47-test', 'i1-' || n from f47_case;
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
  status, legacy_source, legacy_id)
select pg_temp.u('c8500000', n), empresa, pg_temp.u('c8300000', n), 2, pg_temp.d(-late), 5990, 'overdue',
  'f47-test', 'i2-' || n from f47_case where paid;
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
select pg_temp.u('c8550000', n), empresa, pg_temp.u('c8400000', n), 'asaas', 'pay_f47_first_' || n, 'confirmed', 5990,
  now() - interval '40 days' from f47_case where paid;
insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
  payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
select pg_temp.u('c8600000', n), empresa, current_setting('test.product')::uuid, 'patient.plan.subscription.transition',
  'finance.contract', pg_temp.u('c8300000', n), 'f47-command-' || n, '{}', 'EXECUTED', 'patient.plan.self', 'HIGH', false,
  'FINANCE_CONTROL', 'c8000000-0000-4000-8000-000000000001' from f47_case;
insert into private.eva_finance_accepted_sale_checkout_intents(id, empresa_id, contract_id, installment_id, product_id,
  actor_user_id, preparation_command_id, idempotency_key, request_hash, external_reference, account_ref,
  provider_customer_id, provider_payment_id, status)
select pg_temp.u('c8700000', n), empresa, pg_temp.u('c8300000', n), pg_temp.u('c8400000', n),
  current_setting('test.product')::uuid, 'c8000000-0000-4000-8000-000000000001', pg_temp.u('c8600000', n),
  'f47-intent-' || n, repeat('a', 64), 'f47-ref-' || n, case when provider then 'acct-f47' end,
  case when provider then 'cus_f47_' || n end, case when provider then 'pay_f47_' || n end, intent_status from f47_case;
insert into private.eva_patient_plan_subscriptions(id, contract_id, intent_id, empresa_id, product_id, actor_user_id,
  external_reference, amount_cents, first_due_date, account_ref, provider_subscription_id, provider_customer_id, status)
select pg_temp.u('c8800000', n), pg_temp.u('c8300000', n), pg_temp.u('c8700000', n), empresa,
  current_setting('test.product')::uuid, 'c8000000-0000-4000-8000-000000000001', 'f47-ref-' || n, 5990,
  pg_temp.d(case when paid then -late - 30 else -late end),
  case when provider then 'acct-f47' end, case when provider then 'sub_f47_' || n end, case when provider then 'cus_f47_' || n end,
  sub_status from f47_case;
-- Caso 7: o PIX entrou no webhook e ainda não foi baixado.
insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
values ('c8100000-0000-4000-8000-00000000000a', 'acct-f47', 'evt_f47_7', jsonb_build_object('eventId', 'evt_f47_7',
  'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_f47_7_late', 'paymentStatus', 'RECEIVED', 'grossAmountCents', 5990,
  'netAmountCents', 5800, 'externalReference', 'f47-ref-7', 'paymentDate', pg_temp.d(0), 'category', 'RECEIVED'));
-- Caso 5: PA pago adiantado ainda ativo (para conferir que volta quando pagar).
insert into public.eva_clinic_entitlements(id, empresa_id, product_id, client_id, entitlement_type, status, remaining_uses,
  valid_until, source_ref)
values ('c8900000-0000-4000-8000-000000000005', 'c8100000-0000-4000-8000-00000000000a', current_setting('test.product')::uuid,
  pg_temp.u('c8130000', 5), 'PA', 'ACTIVE', null, now() + interval '20 days', 'f47-pa-5');
insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, normalized_event, status)
values ('c8910000-0000-4000-8000-000000000005', 'c8100000-0000-4000-8000-00000000000a', 'acct-f47', 'evt_f47_pa_5',
  jsonb_build_object('eventId', 'evt_f47_pa_5', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_f47_first_5',
    'paymentStatus', 'RECEIVED', 'grossAmountCents', 5990, 'netAmountCents', 5990, 'externalReference', 'f47-ref-5',
    'paymentDate', pg_temp.d(-33), 'category', 'RECEIVED'), 'PROCESSED');
insert into private.eva_clinic_received_entitlements(entitlement_id, payment_id, inbox_id)
values ('c8900000-0000-4000-8000-000000000005', pg_temp.u('c8550000', 5), 'c8910000-0000-4000-8000-000000000005');

select set_config('request.jwt.claim.role', 'service_role', true);
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- ── 1. flag do dono desligada: S7 como antes ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c8100000-0000-4000-8000-00000000000a', 'eva.cobranca_cancelamento_automatico', true),
       ('c8100000-0000-4000-8000-00000000000a', 'eva.diretoria_cancel_asaas', true);
select extensions.is(private.eva_billing_nonpayment_rules('c8100000-0000-4000-8000-00000000000a')
    - 'updatedAt', '{"ruleSet":"S7","inclusive":false,"newPurchaseCancelDays":3,"suspendDays":15,"cancelDays":30,"configured":false}'::jsonb,
  'flag off: S7 deadlines 3/15/30 ("after N days")');
select extensions.is(private.eva_client_status_grace_days('c8100000-0000-4000-8000-00000000000a'), 10,
  'flag off: the status grace stays 10 days');
select extensions.is((select jsonb_object_agg(i->>'contractId', i->>'kind')
    from jsonb_array_elements(private.eva_billing_nonpayment_run('c8100000-0000-4000-8000-00000000000a', now(), true)->'items') i
    where i->>'contractId' in (pg_temp.u('c8300000', 4)::text, pg_temp.u('c8300000', 5)::text)), null,
  'flag off: 2 and 3 days late are not suspended (S7 suspends after 15)');

-- ── 2. regras do dono ligadas em A ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c8100000-0000-4000-8000-00000000000a', 'eva.cobranca_regras_dono', true);
select extensions.is(private.eva_billing_nonpayment_rules('c8100000-0000-4000-8000-00000000000a')
    - 'updatedAt', '{"ruleSet":"DONO_20261029","inclusive":true,"newPurchaseCancelDays":30,"suspendDays":3,"cancelDays":30,"configured":false}'::jsonb,
  'owner rules: 30 days to "not contracted", suspended on day 3, cancelled on day 30');
select extensions.is(private.eva_client_status_grace_days('c8100000-0000-4000-8000-00000000000a'), 2,
  'owner rules: the status shows SUSPENSO from the 3rd day late (grace 2)');
select extensions.is(private.eva_client_status_grace_days('c8100000-0000-4000-8000-00000000000b'), 10,
  'other company: grace unchanged');

-- 20261109110006: a multa do caso 6 só entra com aviso comprovado da parcela que decidiu.
insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for, status, sent_at)
values ('c8100000-0000-4000-8000-00000000000a', pg_temp.u('c8500000', 6), pg_temp.u('c8300000', 6), 'D_PLUS_1', pg_temp.d(-29),
  'SENT', now() - interval '29 days');
delete from private.eva_clinic_financial_sync_touches where empresa_id = 'c8100000-0000-4000-8000-00000000000a';
create temporary table f47_first on commit drop as
  select private.eva_billing_nonpayment_run('c8100000-0000-4000-8000-00000000000a', now(), false) as r;
grant all on f47_first to public;
select extensions.is((select jsonb_build_object('done', r->'done', 'review', r->'review', 'skipped', r->'skipped',
    'errors', r->'errors') from f47_first),
  '{"done":4,"review":1,"skipped":1,"errors":0}'::jsonb,
  'one run: not-contracted 2, suspend 5 and 8, cancel 6; review 3; skip 7 (last minute)');
select extensions.is((select string_agg(k.n || '=' || c.status || coalesce('/' || c.cancellation_reason, ''), ',' order by k.n)
    from f47_case k join public.eva_finance_contracts c on c.id = pg_temp.u('c8300000', k.n)),
  '1=draft,2=cancelled/NOT_CONTRACTED,3=draft,4=active,5=active,6=cancelled/NONPAYMENT,7=active,8=active,9=draft',
  'boundaries hold (29 days, 2 days); 2 is "not contracted", 6 is cancelled; B untouched');
select extensions.is((select string_agg(k.n || '=' || a.kind || '/' || a.status, ',' order by k.n)
    from f47_case k join private.eva_billing_nonpayment_actions a on a.contract_id = pg_temp.u('c8300000', k.n)),
  '2=NEW_PURCHASE_CANCEL/DONE,3=NEW_PURCHASE_CANCEL/REVIEW,5=SUSPEND/DONE,6=CANCEL/DONE,8=SUSPEND/DONE',
  'one action per decision');

-- Cobrança travada (caso S1, REVIEW): um alerta e um evento para a F14, uma vez só.
select extensions.ok((select count(*) = 1 from public.eva_data_quality_issues where entity_id = pg_temp.u('c8300000', 3)
    and issue_code = 'cobranca_travada' and status = 'OPEN')
  and (select count(*) = 1 from public.eva_event_ledger where aggregate_id = pg_temp.u('c8300000', 3)
    and event_type = 'cobranca.travada' and payload->>'motivo' = 'cancelamento_revisar'),
  'a REVIEW opens one cobranca_travada alert and one cobranca.travada event');

-- "Não contratou": sem multa, Asaas na fila, motivo em Perdido, status do cliente não é CANCELADO.
select extensions.is((select x.fine_cents || '/' || x.provider_cancellation_pending || '/' || left(x.cancel_reason, 14)
    from private.eva_finance_contract_cancellations x where x.contract_id = pg_temp.u('c8300000', 2)),
  '0/true/Não contratou:', 'not contracted: no fine, the Asaas subscription goes to the cancel queue');
select extensions.is((select loss_reason_code from public.crm_leads where id = pg_temp.u('c8130000', 2)), 'NAO_CONTRATOU',
  'not contracted: the lead carries the reason for Perdido');
select extensions.ok(coalesce(public.eva_client_status_resolve('c8100000-0000-4000-8000-00000000000a',
    pg_temp.u('c8130000', 2))->>'status', '-') <> 'CANCELADO', 'not contracted is not a customer cancellation');
select extensions.ok(strpos(pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure),
  'cancellation_reason is distinct from ''NOT_CONTRACTED''') > 0,
  'only a not-contracted cancellation is kept out of CANCELADO (a monthly cancel stays CANCELADO)');
select extensions.is((select count(*)::integer from public.eva_event_ledger
  where aggregate_id = pg_temp.u('c8300000', 2) and event_type = 'billing.nonpayment.not_contracted'), 1,
  'not contracted has its own event');

-- Mensalidade: cancelado com a multa de fidelidade (30% × mensalidade × meses restantes).
select extensions.is((select x.fine_cents || '/' || x.fine_reason || '/' || (x.fine_installment_id is not null)
      || '/' || x.provider_cancellation_pending
    from private.eva_finance_contract_cancellations x where x.contract_id = pg_temp.u('c8300000', 6)),
  (private.eva_finance_contract_fidelity_quote(pg_temp.u('c8300000', 6), now())->>'fineCents') || '/NONPAYMENT/true/true',
  'monthly cancel charges the existing fidelity fine and queues the Asaas cancel');
select extensions.ok((select n.amount_cents = x.fine_cents and x.fine_cents = (5990 * x.remaining_months * 3000 + 5000) / 10000
      and x.remaining_months between 9 and 10 and n.legacy_source = 'eva_contract_fine'
      and n.status = 'pending' and n.due_date > pg_temp.d(0)
    from private.eva_finance_contract_cancellations x join public.eva_finance_installments n on n.id = x.fine_installment_id
   where x.contract_id = pg_temp.u('c8300000', 6)),
  'the fine installment is 30% of the monthly fee times the remaining months, due in business days');
-- PIX D+1 também na cobrança nova da fila: a multa que vencesse hoje sai para amanhã.
-- (o contrato sintético ganha o produto da venda, como o contrato real do checkout tem)
update public.eva_finance_contracts
   set commercial_snapshot = jsonb_build_object('offer', jsonb_build_object('sale_product_id', current_setting('test.product')))
 where id = pg_temp.u('c8300000', 6);
update public.eva_finance_installments n set due_date = pg_temp.d(0)
  from private.eva_finance_contract_cancellations x
 where x.contract_id = pg_temp.u('c8300000', 6) and n.id = x.fine_installment_id;
select extensions.is((select string_agg(t->>'providerSubscriptionId', ',' order by t->>'providerSubscriptionId')
    from jsonb_array_elements(public.eva_finance_contract_provider_claim('c8100000-0000-4000-8000-00000000000a',
      current_setting('test.product')::uuid, 'acct-f47', 10)->'cancels') t),
  'sub_f47_2,sub_f47_6', 'the existing Asaas queue receives exactly the two cancelled subscriptions');
select extensions.is((select k.due_date from private.eva_finance_contract_provider_charges k
    join private.eva_finance_contract_cancellations x on x.fine_installment_id = k.installment_id
   where x.contract_id = pg_temp.u('c8300000', 6)), pg_temp.d(1),
  'owner rules: a new queued charge due today gets a PIX due tomorrow (D+1)');

-- C7: cancelar tira a vida da LSX. O cancelamento marca o titular para a próxima rodada da
-- sincronia clínica (a mesma que inativa o paciente na LSX quando o estado é CANCELADO).
select extensions.ok((select count(*) = 2 from private.eva_clinic_financial_sync_touches t
    where t.empresa_id = 'c8100000-0000-4000-8000-00000000000a'
      and t.client_id in (pg_temp.u('c8130000', 2), pg_temp.u('c8130000', 6))),
  'C7: both cancelled clients are queued for the clinic (LSX) re-sync');
select extensions.ok(strpos(pg_get_functiondef('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure),
    $s$if c.cancelled_at is not null or c.status='cancelled' or s.status='CANCELLED'$s$) > 0,
  'C7: a cancelled contract or subscription is CANCELADO in the state the LSX sync reads');

-- Suspensão no 3º dia corta o PA (e guarda o que cortou).
select extensions.ok((select status = 'EXPIRED' from public.eva_clinic_entitlements where id = 'c8900000-0000-4000-8000-000000000005')
  and exists (select 1 from private.eva_billing_nonpayment_pa_cuts where entitlement_id = 'c8900000-0000-4000-8000-000000000005'),
  'suspension cuts the active PA and records it');

-- ── 3. idempotente ──
select extensions.is((private.eva_billing_nonpayment_run('c8100000-0000-4000-8000-00000000000a', now(), false)->>'done')::integer, 0,
  'idempotent: a second run does nothing new');
select extensions.is((select count(*)::integer from private.eva_finance_contract_cancellations
  where contract_id in (select pg_temp.u('c8300000', n) from f47_case)), 2, 'idempotent: still two cancellations');

-- ── 4. pagou: libera na hora e o PA volta ──
-- Parcela apagada no Asaas (cancelada, sem pagamento) NÃO libera a suspensão.
update public.eva_finance_installments set status = 'cancelled' where id = pg_temp.u('c8500000', 8);
select extensions.is(private.eva_billing_nonpayment_lift_paid('c8100000-0000-4000-8000-00000000000a', pg_temp.d(0)), 0,
  'a cancelled (deleted) installment does not lift the suspension: only a payment does');
insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
values ('c8100000-0000-4000-8000-00000000000a', pg_temp.u('c8500000', 5), 'asaas', 'pay_f47_5_paid', 'confirmed', 5990, now());
update public.eva_finance_installments set status = 'paid' where id = pg_temp.u('c8500000', 5);
select extensions.is(private.eva_billing_nonpayment_lift_paid('c8100000-0000-4000-8000-00000000000a', pg_temp.d(0)), 1,
  'paying lifts the suspension at once (the inbox selector calls this right after posting)');
select extensions.ok((select status = 'ACTIVE' and valid_until > now() from public.eva_clinic_entitlements
    where id = 'c8900000-0000-4000-8000-000000000005')
  and (select status from private.eva_billing_nonpayment_actions where contract_id = pg_temp.u('c8300000', 5)) = 'LIFTED',
  'the PA cut by the suspension is back');
select extensions.is(private.eva_billing_nonpayment_lift_paid('c8100000-0000-4000-8000-00000000000a', pg_temp.d(0)), 0,
  'lifting is idempotent');

-- ── 5. último minuto sob a trava ──
insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
values ('c8100000-0000-4000-8000-00000000000a', pg_temp.u('c8400000', 1), 'asaas', 'pay_f47_1_late', 'confirmed', 5990, now());
select extensions.ok(private.eva_billing_nonpayment_cancel('c8100000-0000-4000-8000-00000000000a', pg_temp.u('c8300000', 1),
    pg_temp.u('c8400000', 1), 'NEW_PURCHASE_CANCEL', 30, now()) is null
  and (select status from public.eva_finance_contracts where id = pg_temp.u('c8300000', 1)) = 'draft',
  'last minute: a confirmed payment seen under the contract lock prevents "not contracted"');

-- ── 6. outra empresa ──
select extensions.ok(private.eva_billing_nonpayment_cancel('c8100000-0000-4000-8000-00000000000a', pg_temp.u('c8300000', 9),
    pg_temp.u('c8400000', 9), 'NEW_PURCHASE_CANCEL', 31, now()) is null
  and private.eva_billing_nonpayment_run('c8100000-0000-4000-8000-00000000000b', now(), false)->>'reason' = 'flag_off'
  and not exists (select 1 from private.eva_billing_nonpayment_actions where empresa_id = 'c8100000-0000-4000-8000-00000000000b'),
  'other company: never cancelled under A, and nothing runs in B');

-- ── 7. régua única ──
-- Contratos ativos novos só para a régua: vencimentos em D+3, D-1, D-3, D-7 e D-25 (e hoje, para o D0 antigo).
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, legacy_source, legacy_id)
select pg_temp.u('c8a00000', g), e, 'person', 'Régua ' || g, 'f47-test', 'ru' || g
  from generate_series(1, 6) g, unnest(array['c8100000-0000-4000-8000-00000000000a'::uuid]) e;
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, legacy_source, legacy_id)
values (pg_temp.u('c8a00000', 7), 'c8100000-0000-4000-8000-00000000000b', 'person', 'Régua B', 'f47-test', 'ru7');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  monthly_amount_cents, legacy_source, legacy_id)
select pg_temp.u('c8b00000', g), case when g = 7 then 'c8100000-0000-4000-8000-00000000000b'::uuid
  else 'c8100000-0000-4000-8000-00000000000a'::uuid end, pg_temp.u('c8a00000', g), 'F47-R' || g, 'active', 5990, 5990,
  'f47-test', 'r' || g from generate_series(1, 7) g;
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
  status, legacy_source, legacy_id)
select pg_temp.u('c8c00000', g), case when g = 7 then 'c8100000-0000-4000-8000-00000000000b'::uuid
  else 'c8100000-0000-4000-8000-00000000000a'::uuid end, pg_temp.u('c8b00000', g), 1,
  pg_temp.d((array[3, -1, -3, -7, -25, 0, 0])[g]), 5990, case when g in (1, 6, 7) then 'pending' else 'overdue' end,
  'f47-test', 'ri' || g from generate_series(1, 7) g;
-- Um passo antigo (D0) que já estava planejado em A.
insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for)
values ('c8100000-0000-4000-8000-00000000000a', pg_temp.u('c8c00000', 6), pg_temp.u('c8b00000', 6), 'D0', pg_temp.d(0));
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c8100000-0000-4000-8000-00000000000a', 'eva.billing_dunning', true),
       ('c8100000-0000-4000-8000-00000000000b', 'eva.billing_dunning', true);
select extensions.is(public.eva_billing_dunning_plan('c8100000-0000-4000-8000-00000000000a', now())->>'ruleSet', 'DONO_20261029',
  'owner rules: the single dunning ruler plans the owner steps');
select extensions.is((select string_agg(g || '=' || coalesce(m.step, '-'), ',' order by g)
    from generate_series(1, 6) g left join private.eva_billing_dunning_messages m
      on m.installment_id = pg_temp.u('c8c00000', g) and m.status = 'PLANNED'),
  '1=D_MINUS_3,2=D_PLUS_1,3=-,4=D_PLUS_7,5=D_PLUS_25,6=-',
  'notice 3 days before the due date and reminders on days 1, 7 and 25; nothing on D0 or day 3');
select extensions.is((select status || '/' || skip_reason from private.eva_billing_dunning_messages
    where installment_id = pg_temp.u('c8c00000', 6) and step = 'D0'), 'CANCELLED/rule_set_changed',
  'an old D0 step not yet sent no longer goes out');
select extensions.is((select count(*)::integer from private.eva_billing_dunning_messages m
    join public.eva_finance_installments i on i.id = m.installment_id where i.legacy_source = 'eva_contract_fine'), 0,
  'the fidelity fine is never a dunning reminder');
select extensions.ok((select bool_and(body is not null) from private.eva_billing_message_templates
  where empresa_id is null and template_key in ('dunning.D_PLUS_7', 'dunning.D_PLUS_25')), 'the new steps have default texts');
select extensions.is(public.eva_billing_dunning_plan('c8100000-0000-4000-8000-00000000000a', now())->>'planned', '0',
  'idempotent: planning again adds nothing');
-- B: flag do dono desligada, a régua de antes (D0 no dia do vencimento).
select public.eva_billing_dunning_plan('c8100000-0000-4000-8000-00000000000b', now());
select extensions.is((select string_agg(step, ',') from private.eva_billing_dunning_messages
    where installment_id = pg_temp.u('c8c00000', 7)), 'D0', 'flag off (B): the old ruler plans D0 as before');

-- ── 7b. PIX do plano vence no mínimo em D+1 (só com a flag do dono) ──
select extensions.is(array[private.eva_cobranca_pix_min_due('c8100000-0000-4000-8000-00000000000a'),
    private.eva_cobranca_pix_min_due('c8100000-0000-4000-8000-00000000000b')], array[pg_temp.d(1), pg_temp.d(0)],
  'owner rules: the plan PIX is due tomorrow; flag off: today, as before');
select extensions.ok(strpos(pg_get_functiondef('public.eva_patient_plan_prepare(jsonb)'::regprocedure),
    'private.eva_cobranca_pix_min_due(t.empresa_id)') > 0
  and strpos(pg_get_functiondef('private.eva_patient_plan_refresh_draft_due_date(uuid,uuid,uuid)'::regprocedure),
    'private.eva_cobranca_pix_min_due(c.empresa_id)') > 0,
  'new plan and resumed draft both use the minimum due date');
select extensions.ok((select bool_and(strpos(pg_get_functiondef(f), 'private.eva_cobranca_pix_min_due(') > 0) from unnest(array[
    'public.eva_patient_plan_upgrade_request(uuid,text,bigint,text)'::regprocedure,
    'public.eva_patient_plan_annual_request(uuid,text,bigint,text)'::regprocedure,
    'public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure,
    'public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure]) f),
  'one-off PIX (upgrade, annual, paid consultation) and a re-dispatched charge also use the minimum due date');

-- ── 8. Diretoria: a prévia de reativação exige a Diretoria ──
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config('request.jwt.claim.sub', 'c8000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"c8000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;
select extensions.throws_ok($q$select public.eva_billing_reactivation_quote('c8100000-0000-4000-8000-00000000000a',
  'c8300000-0000-4000-8000-000000000006')$q$, '42501', null, 'a patient cannot quote a reactivation');
reset role;

select * from extensions.finish();
rollback;
