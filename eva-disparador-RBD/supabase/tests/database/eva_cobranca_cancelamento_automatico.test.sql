-- 20261031210000_eva_cobranca_cancelamento_automatico (S7): suspensão e cancelamento por falta
-- de pagamento. Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado (o
-- cancelamento da assinatura só entra na fila que o asaas-payment-inbox-worker já consome).
-- Cobre: flag off, boundary dos prazos (3/15/30, "depois de N" = N+1), idempotent, last-minute
-- (pagamento confirmado, inbox e conciliação), other company (isolamento), dry-run e REVIEW (S1).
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

-- ── Acesso e catálogo ──
select extensions.is((select enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.cobranca_cancelamento_automatico'), false, 'the new flag is born off');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_billing_nonpayment_tick(integer,timestamptz,boolean)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_billing_nonpayment_tick(integer,timestamptz,boolean)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_billing_nonpayment_tick(integer,timestamptz,boolean)', 'EXECUTE'),
  'only the service role runs the tick');
select extensions.ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']
    and has_function_privilege('authenticated', p.oid, 'EXECUTE') and not has_function_privilege('anon', p.oid, 'EXECUTE')
    and not has_function_privilege('service_role', p.oid, 'EXECUTE'))
  from pg_proc p where p.oid in ('public.eva_billing_nonpayment_rules_get(uuid)'::regprocedure,
    'public.eva_billing_nonpayment_rules_set(uuid,integer,integer,integer,text)'::regprocedure,
    'public.eva_billing_nonpayment_preview(uuid)'::regprocedure)),
  'rules and preview are definers with an empty search_path, for signed-in users only');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname, p.oid, 'EXECUTE'))
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  cross join (values ('anon'), ('authenticated'), ('service_role')) r(rolname)
  where n.nspname = 'private' and p.proname like 'eva_billing_nonpayment%'),
  'no API role executes the private helpers');
select extensions.ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid in
    ('private.eva_billing_nonpayment_settings'::regclass, 'private.eva_billing_nonpayment_actions'::regclass))
  and not has_table_privilege('service_role', 'private.eva_billing_nonpayment_actions', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_billing_nonpayment_settings', 'SELECT'),
  'new tables keep RLS on and no API role reads them');
select extensions.throws_ok($q$select public.eva_billing_nonpayment_tick()$q$, '42501', null,
  'a caller without the service role is refused');

-- ── Fixtures: empresa A (flag ligada depois) e B (flag desligada) ──
insert into auth.users(id, aud, role, email, created_at, updated_at)
values ('c7000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 's7-paciente@example.invalid', now(), now());
insert into public.crm_empresas(id, name, slug, active) values
  ('c7100000-0000-4000-8000-00000000000a', 'S7 A', 's7-a', true),
  ('c7100000-0000-4000-8000-00000000000b', 'S7 B', 's7-b', true);
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict (code) do update set status = 'active';
select set_config('test.product', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);

-- Casos (n): empresa, status do contrato, já pagou, vencimento da parcela que decide, assinatura.
--  1 A novo   D-3  CREATED  (boundary: não age)
--  2 A novo   D-4  CREATED  (cancela, Asaas na fila)
--  3 A novo   D-10 UNKNOWN sem id no Asaas (REVIEW, caso S1)
--  4 A novo   D-5  CREATED, PAYMENT_RECEIVED na inbox ainda não baixado (last-minute)
--  5 A novo   D-5  CREATED, Asaas disse RECEIVED na conciliação (last-minute)
--  6 A ativo  D-15 (boundary: não suspende)
--  7 A ativo  D-16 (suspende)
--  8 A ativo  D-31 (cancela)
--  9 A ativo  D-31, pagamento confirmado da parcela (last-minute)
-- 10 A novo   D-5  FAILED sem id no Asaas (cancela só na EVA)
-- 11 B novo   D-10 CREATED (other company: flag desligada)
create temporary table s7_case(n integer primary key, empresa uuid, status text, paid boolean, due_offset integer,
  sub_status text, provider boolean, intent_status text) on commit drop;
insert into s7_case values
  (1, 'c7100000-0000-4000-8000-00000000000a', 'draft', false, -3, 'CREATED', true, 'CREATED'),
  (2, 'c7100000-0000-4000-8000-00000000000a', 'draft', false, -4, 'CREATED', true, 'CREATED'),
  (3, 'c7100000-0000-4000-8000-00000000000a', 'draft', false, -10, 'UNKNOWN', false, 'UNKNOWN'),
  (4, 'c7100000-0000-4000-8000-00000000000a', 'draft', false, -5, 'CREATED', true, 'CREATED'),
  (5, 'c7100000-0000-4000-8000-00000000000a', 'draft', false, -5, 'CREATED', true, 'CREATED'),
  (6, 'c7100000-0000-4000-8000-00000000000a', 'active', true, -15, 'CREATED', true, 'CREATED'),
  (7, 'c7100000-0000-4000-8000-00000000000a', 'active', true, -16, 'CREATED', true, 'CREATED'),
  (8, 'c7100000-0000-4000-8000-00000000000a', 'active', true, -31, 'CREATED', true, 'CREATED'),
  (9, 'c7100000-0000-4000-8000-00000000000a', 'active', true, -31, 'CREATED', true, 'CREATED'),
  (10, 'c7100000-0000-4000-8000-00000000000a', 'draft', false, -5, 'FAILED', false, 'FAILED'),
  (11, 'c7100000-0000-4000-8000-00000000000b', 'draft', false, -10, 'CREATED', true, 'CREATED');
grant all on s7_case to public;

insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, legacy_source, legacy_id)
select pg_temp.u('c7200000', n), empresa, 'person', 'Paciente S7 ' || n, 's7-test', 'cu' || n from s7_case;
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  monthly_amount_cents, legacy_source, legacy_id)
select pg_temp.u('c7300000', n), empresa, pg_temp.u('c7200000', n), 'S7-' || n, status, 5990, 5990, 's7-test', 'k' || n
  from s7_case;
-- Parcela 1 (a do checkout): em aberto na compra nova; paga há 30 dias a mais no cliente ativo.
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
  status, legacy_source, legacy_id)
select pg_temp.u('c7400000', n), empresa, pg_temp.u('c7300000', n), 1,
  pg_temp.d(case when paid then due_offset - 30 else due_offset end), 5990,
  case when paid then 'paid' else 'overdue' end, 's7-test', 'i1-' || n from s7_case;
-- Parcela 2: a vencida do cliente ativo.
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
  status, legacy_source, legacy_id)
select pg_temp.u('c7500000', n), empresa, pg_temp.u('c7300000', n), 2, pg_temp.d(due_offset), 5990, 'overdue',
  's7-test', 'i2-' || n from s7_case where paid;
insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
select empresa, pg_temp.u('c7400000', n), 'asaas', 'pay_s7_first_' || n, 'confirmed', 5990, now() - interval '40 days'
  from s7_case where paid;
insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
  payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
select pg_temp.u('c7600000', n), empresa, current_setting('test.product')::uuid, 'patient.plan.subscription.transition',
  'finance.contract', pg_temp.u('c7300000', n), 's7-command-' || n, '{}', 'EXECUTED', 'patient.plan.self', 'HIGH', false,
  'FINANCE_CONTROL', 'c7000000-0000-4000-8000-000000000001' from s7_case;
insert into private.eva_finance_accepted_sale_checkout_intents(id, empresa_id, contract_id, installment_id, product_id,
  actor_user_id, preparation_command_id, idempotency_key, request_hash, external_reference, account_ref,
  provider_customer_id, provider_payment_id, status)
select pg_temp.u('c7700000', n), empresa, pg_temp.u('c7300000', n), pg_temp.u('c7400000', n),
  current_setting('test.product')::uuid, 'c7000000-0000-4000-8000-000000000001', pg_temp.u('c7600000', n),
  's7-intent-' || n, repeat('a', 64), 's7-ref-' || n, case when provider then 'acct-s7' end,
  case when provider then 'cus_s7_' || n end, case when provider then 'pay_s7_' || n end, intent_status from s7_case;
insert into private.eva_patient_plan_subscriptions(id, contract_id, intent_id, empresa_id, product_id, actor_user_id,
  external_reference, amount_cents, first_due_date, account_ref, provider_subscription_id, provider_customer_id, status)
select pg_temp.u('c7800000', n), pg_temp.u('c7300000', n), pg_temp.u('c7700000', n), empresa,
  current_setting('test.product')::uuid, 'c7000000-0000-4000-8000-000000000001', 's7-ref-' || n, 5990,
  pg_temp.d(case when paid then due_offset - 30 else due_offset end),
  case when provider then 'acct-s7' end, case when provider then 'sub_s7_' || n end, case when provider then 'cus_s7_' || n end,
  sub_status from s7_case;

-- Caso 4: o PIX entrou no webhook e ainda não foi baixado.
insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
values ('c7100000-0000-4000-8000-00000000000a', 'acct-s7', 'evt_s7_4', jsonb_build_object('eventId', 'evt_s7_4',
  'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_s7_4', 'paymentStatus', 'RECEIVED', 'grossAmountCents', 5990,
  'netAmountCents', 5800, 'externalReference', 's7-ref-4', 'paymentDate', pg_temp.d(0), 'category', 'RECEIVED'));
-- Caso 5: a conciliação viu o pagamento RECEIVED no Asaas.
insert into private.eva_finance_asaas_provider_payments(empresa_id, account_ref, provider_payment_id, provider_status,
  gross_amount_cents, payment_date, subscription_id, external_reference)
values ('c7100000-0000-4000-8000-00000000000a', 'acct-s7', 'pay_s7_5_late', 'RECEIVED', 5990, pg_temp.d(0), 'sub_s7_5', 's7-ref-5');
-- Caso 9: pagamento confirmado da parcela vencida, parcela ainda marcada overdue.
insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
values ('c7100000-0000-4000-8000-00000000000a', pg_temp.u('c7500000', 9), 'asaas', 'pay_s7_9_late', 'confirmed', 5990, now());

create temporary table s7_ledger_before on commit drop as
  select count(*)::integer as n from public.eva_event_ledger where event_type like 'billing.nonpayment.%';
grant all on s7_ledger_before to public;

select set_config('request.jwt.claim.role', 'service_role', true);
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- ── 1. flag off: nada acontece ──
select extensions.is(public.eva_billing_nonpayment_tick(20, now(), false)->'processed', '[]'::jsonb,
  'flag off: the tick processes no company');
select extensions.is(
  private.eva_billing_nonpayment_run('c7100000-0000-4000-8000-00000000000a', now(), false)->>'reason', 'flag_off',
  'flag off: a direct run refuses to act');
select extensions.is((select count(*)::integer from private.eva_billing_nonpayment_actions
  where empresa_id in ('c7100000-0000-4000-8000-00000000000a', 'c7100000-0000-4000-8000-00000000000b')), 0,
  'flag off: no action row');
select extensions.throws_ok(
  $q$select private.eva_billing_nonpayment_run(null, now(), true)$q$, '22023', null, 'a run without empresa_id is refused');

-- ── 2. dry-run: lista sem gravar, com a flag desligada ──
select extensions.is((
  select jsonb_agg(jsonb_build_object('c', (i->>'contractId'), 'k', i->>'kind', 'd', i->>'decision', 'r', i->>'reason')
    order by i->>'contractId')
    from jsonb_array_elements(private.eva_billing_nonpayment_run('c7100000-0000-4000-8000-00000000000a', now(), true)->'items') i),
  (select jsonb_agg(x.j order by x.j->>'c') from (values
    (jsonb_build_object('c', pg_temp.u('c7300000', 2), 'k', 'NEW_PURCHASE_CANCEL', 'd', 'CANCEL', 'r', null)),
    (jsonb_build_object('c', pg_temp.u('c7300000', 3), 'k', 'NEW_PURCHASE_CANCEL', 'd', 'REVIEW', 'r', null)),
    (jsonb_build_object('c', pg_temp.u('c7300000', 4), 'k', 'NEW_PURCHASE_CANCEL', 'd', 'SKIP', 'r', 'payment_in_inbox')),
    (jsonb_build_object('c', pg_temp.u('c7300000', 5), 'k', 'NEW_PURCHASE_CANCEL', 'd', 'SKIP', 'r', 'payment_seen_at_provider')),
    (jsonb_build_object('c', pg_temp.u('c7300000', 7), 'k', 'SUSPEND', 'd', 'SUSPEND', 'r', null)),
    (jsonb_build_object('c', pg_temp.u('c7300000', 8), 'k', 'CANCEL', 'd', 'CANCEL', 'r', null)),
    (jsonb_build_object('c', pg_temp.u('c7300000', 9), 'k', 'CANCEL', 'd', 'SKIP', 'r', 'payment_confirmed')),
    (jsonb_build_object('c', pg_temp.u('c7300000', 10), 'k', 'NEW_PURCHASE_CANCEL', 'd', 'CANCEL', 'r', null))) x(j)),
  'dry-run lists exactly what would happen (boundary cases 1 and 6 are not listed)');
select extensions.ok(
  (select count(*) from private.eva_billing_nonpayment_actions where empresa_id = 'c7100000-0000-4000-8000-00000000000a') = 0
  and (select count(*)::integer from public.eva_event_ledger where event_type like 'billing.nonpayment.%')
      = (select n from s7_ledger_before)
  and (select count(*) from public.eva_finance_contracts where id = pg_temp.u('c7300000', 2) and status = 'draft') = 1,
  'dry-run writes nothing');
select extensions.ok(
  (select count(*) from jsonb_array_elements(public.eva_billing_nonpayment_tick(20, now(), true)->'processed') p
    where p->>'empresaId' in ('c7100000-0000-4000-8000-00000000000a', 'c7100000-0000-4000-8000-00000000000b')
      and (p->>'dryRun')::boolean) = 2,
  'dry-run tick covers every company with patient plans, even with the flag off');

-- Prazo configurável por empresa (B, ainda em dry-run): 12 dias para a compra nova.
insert into private.eva_billing_nonpayment_settings(empresa_id, new_purchase_cancel_days, suspend_days, cancel_days, reason)
values ('c7100000-0000-4000-8000-00000000000b', 12, 15, 30, 'fixture S7');
select extensions.is(
  jsonb_array_length(private.eva_billing_nonpayment_run('c7100000-0000-4000-8000-00000000000b', now(), true)->'items'), 0,
  'company deadline: 10 days overdue is inside B''s 12-day window');
delete from private.eva_billing_nonpayment_settings where empresa_id = 'c7100000-0000-4000-8000-00000000000b';
select extensions.is(
  jsonb_array_length(private.eva_billing_nonpayment_run('c7100000-0000-4000-8000-00000000000b', now(), true)->'items'), 1,
  'default deadline (3 days) lists B''s contract in the preview');

-- ── 3. flag ligada só em A ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c7100000-0000-4000-8000-00000000000a', 'eva.cobranca_cancelamento_automatico', true),
-- Cancelar no Asaas também exige a licença da Diretoria; sem ela, assinatura conhecida vira REVIEW.
       ('c7100000-0000-4000-8000-00000000000a', 'eva.diretoria_cancel_asaas', true);
create temporary table s7_first on commit drop as select public.eva_billing_nonpayment_tick(20, now(), false) as r;
grant all on s7_first to public;
select extensions.is(
  (select jsonb_build_object('n', jsonb_array_length(r->'processed'), 'done', r#>'{processed,0,done}',
    'review', r#>'{processed,0,review}', 'skipped', r#>'{processed,0,skipped}', 'errors', r#>'{processed,0,errors}')
     from s7_first),
  '{"n":1,"done":4,"review":1,"skipped":3,"errors":0}'::jsonb,
  'the tick acts only on A: 3 cancels + 1 suspension, 1 review, 3 skipped');

select extensions.is((select string_agg(n || '=' || c.status, ',' order by n) from s7_case k
    join public.eva_finance_contracts c on c.id = pg_temp.u('c7300000', k.n)),
  '1=draft,2=cancelled,3=draft,4=draft,5=draft,6=active,7=active,8=cancelled,9=active,10=cancelled,11=draft',
  'boundary and last-minute contracts stay; 2, 8 and 10 are cancelled; other company untouched');
select extensions.is((select string_agg(n || '=' || s.status, ',' order by n) from s7_case k
    join private.eva_patient_plan_subscriptions s on s.id = pg_temp.u('c7800000', k.n) where k.n in (2, 3, 8, 10, 11)),
  '2=CANCELLED,3=UNKNOWN,8=CANCELLED,10=CANCELLED,11=CREATED', 'the EVA subscription follows the contract');
select extensions.is((select string_agg(k.n || '=' || x.channel || '/' || x.fine_reason || '/' || x.fine_cents || '/'
      || x.provider_cancellation_pending, ',' order by k.n)
    from s7_case k join private.eva_finance_contract_cancellations x on x.contract_id = pg_temp.u('c7300000', k.n)),
  '2=SISTEMA_INADIMPLENCIA/NONPAYMENT/0/true,8=SISTEMA_INADIMPLENCIA/NONPAYMENT/0/true,10=SISTEMA_INADIMPLENCIA/NONPAYMENT/0/false',
  'cancellation record: system channel, no fine, Asaas cancel pending only with a known subscription');
select extensions.is((select cancellation_reason from public.eva_finance_contracts where id = pg_temp.u('c7300000', 8)),
  'NONPAYMENT', 'the contract says why it was cancelled');
select extensions.is((select string_agg(k.n || '=' || a.kind || '/' || a.status, ',' order by k.n)
    from s7_case k join private.eva_billing_nonpayment_actions a on a.contract_id = pg_temp.u('c7300000', k.n)),
  '2=NEW_PURCHASE_CANCEL/DONE,3=NEW_PURCHASE_CANCEL/REVIEW,7=SUSPEND/DONE,8=CANCEL/DONE,10=NEW_PURCHASE_CANCEL/DONE',
  'one action row per decision');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues
  where entity_id = pg_temp.u('c7300000', 3) and issue_code = 'cobranca_cancelamento_revisar' and status = 'OPEN'), 1,
  'S1 case (Asaas subscription unknown) opens a review alert instead of cancelling blindly');
select extensions.is((select string_agg(e.event_type, ',' order by e.event_type) from public.eva_event_ledger e
    where e.empresa_id = 'c7100000-0000-4000-8000-00000000000a' and e.event_type like 'billing.nonpayment.%'),
  'billing.nonpayment.cancelled,billing.nonpayment.cancelled,billing.nonpayment.cancelled,billing.nonpayment.review,billing.nonpayment.suspended',
  'every decision is in the ledger');
select extensions.ok((select bool_and(e.payload->>'patientMessage' = 'false' and e.payload->>'externalEffects' = 'false'
    and e.reason_code = 'BILLING_NONPAYMENT') from public.eva_event_ledger e
    where e.empresa_id = 'c7100000-0000-4000-8000-00000000000a' and e.event_type like 'billing.nonpayment.%'),
  'no patient message and no direct external effect in any event');

-- O cancelamento no Asaas sai pela fila que já existe (o worker faz o DELETE); nada foi chamado aqui.
select extensions.is((select string_agg(t->>'providerSubscriptionId', ',' order by t->>'providerSubscriptionId')
    from jsonb_array_elements(public.eva_finance_contract_provider_claim('c7100000-0000-4000-8000-00000000000a',
      current_setting('test.product')::uuid, 'acct-s7', 10)->'cancels') t),
  'sub_s7_2,sub_s7_8', 'the existing Asaas worker queue receives exactly the two known subscriptions');

-- ── 4. idempotent: rodar de novo não repete nada ──
create temporary table s7_ledger_mid on commit drop as
  select count(*)::integer as n from public.eva_event_ledger where event_type like 'billing.nonpayment.%';
grant all on s7_ledger_mid to public;
select extensions.is((public.eva_billing_nonpayment_tick(20, now(), false)#>>'{processed,0,done}')::integer, 0,
  'idempotent: the second tick does nothing new');
select extensions.ok(
  (select count(*)::integer from public.eva_event_ledger where event_type like 'billing.nonpayment.%') = (select n from s7_ledger_mid)
  and (select count(*) from private.eva_billing_nonpayment_actions where empresa_id = 'c7100000-0000-4000-8000-00000000000a') = 5
  and (select count(*) from private.eva_finance_contract_cancellations where contract_id in
      (select pg_temp.u('c7300000', n) from s7_case)) = 3,
  'idempotent: no new event, action or cancellation');

-- ── 5. last-minute dentro da trava: o pagamento chega entre a decisão e o cancelamento ──
insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
values ('c7100000-0000-4000-8000-00000000000a', pg_temp.u('c7400000', 1), 'asaas', 'pay_s7_1_late', 'confirmed', 5990, now());
select extensions.ok(
  private.eva_billing_nonpayment_cancel('c7100000-0000-4000-8000-00000000000a', pg_temp.u('c7300000', 1),
    pg_temp.u('c7400000', 1), 'NEW_PURCHASE_CANCEL', 9, now()) is null
  and (select status from public.eva_finance_contracts where id = pg_temp.u('c7300000', 1)) = 'draft',
  'last-minute: a confirmed payment seen under the contract lock prevents the cancel');
select extensions.ok(
  private.eva_billing_nonpayment_cancel('c7100000-0000-4000-8000-00000000000a', pg_temp.u('c7300000', 11),
    pg_temp.u('c7400000', 11), 'NEW_PURCHASE_CANCEL', 10, now()) is null
  and (select status from public.eva_finance_contracts where id = pg_temp.u('c7300000', 11)) = 'draft',
  'other company: a contract of B is never cancelled under A');

-- ── 6. pagou: a suspensão é encerrada ──
update public.eva_finance_installments set status = 'paid' where id = pg_temp.u('c7500000', 7);
select extensions.is((public.eva_billing_nonpayment_tick(20, now(), false)#>>'{processed,0,lifted}')::integer, 1,
  'paying the overdue installment lifts the suspension');
select extensions.ok(
  (select status from private.eva_billing_nonpayment_actions where contract_id = pg_temp.u('c7300000', 7)) = 'LIFTED'
  and exists (select 1 from public.eva_event_ledger where aggregate_id = pg_temp.u('c7300000', 7)
               and event_type = 'billing.nonpayment.suspension_lifted'),
  'the lift is recorded with its own event');

-- ── 7. other company: B não tem nenhuma ação nem evento ──
select extensions.ok(
  not exists (select 1 from private.eva_billing_nonpayment_actions where empresa_id = 'c7100000-0000-4000-8000-00000000000b')
  and not exists (select 1 from public.eva_event_ledger where empresa_id = 'c7100000-0000-4000-8000-00000000000b'
                    and event_type like 'billing.nonpayment.%'),
  'other company: nothing happened in B');

-- ── 8. Diretoria: regras exigem a Diretoria; validação dos prazos ──
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config('request.jwt.claim.sub', 'c7000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims',
  '{"role":"authenticated","sub":"c7000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;
select extensions.throws_ok(
  $q$select public.eva_billing_nonpayment_rules_set('c7100000-0000-4000-8000-00000000000a', 3, 15, 30, 'tentativa')$q$,
  '42501', null, 'a patient cannot change the deadlines');
select extensions.throws_ok(
  $q$select public.eva_billing_nonpayment_preview('c7100000-0000-4000-8000-00000000000a')$q$,
  '42501', null, 'a patient cannot see the preview');
reset role;
select extensions.throws_ok(
  $q$insert into private.eva_billing_nonpayment_settings(empresa_id, new_purchase_cancel_days, suspend_days, cancel_days, reason)
     values ('c7100000-0000-4000-8000-00000000000a', 3, 30, 30, 'fixture')$q$,
  '23514', null, 'suspension must come before cancellation');

select * from extensions.finish();
rollback;
