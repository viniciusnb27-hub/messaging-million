-- 20261031230200 + seletor de 20261031230300 (Trem 47, F1): caixa de eventos do Asaas sem evento
-- preso e assinatura órfã casada pela venda (C8). Caso real sintetizado (S1/S6): o Asaas criou a
-- assinatura, o checkout recusou o recibo, a EVA ficou com assinatura UNKNOWN sem id do Asaas,
-- contrato draft e intent UNKNOWN; chegaram PAYMENT_CREATED (vencimento de hoje e do mês seguinte) e
-- PAYMENT_OVERDUE. Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
-- Cobre: flag off (nada muda, mesmo recibo), casamento, isolamento (empresa, produto, conta),
-- idempotência, evento informativo fora do HELD, pagamento que chega depois, espera crescente e DEAD.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
select set_config('request.jwt.claim.role', 'service_role', true);
select set_config('eva.asaas_inbox_scope', '', true);

-- ── Catálogo ──
select extensions.is((select count(*)::integer from private.eva_feature_flag_defaults
  where flag_key in ('eva.asaas_assinatura_orfa', 'eva.asaas_eventos_informativos', 'eva.cobranca_regras_dono')
    and not enabled), 3, 'the three new flags are born off');
select extensions.ok((select c.relrowsecurity from pg_class c where c.oid = 'private.eva_finance_asaas_inbox_waits'::regclass)
  and not has_table_privilege('service_role', 'private.eva_finance_asaas_inbox_waits', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_finance_asaas_inbox_waits', 'SELECT'),
  'waits table keeps RLS on and no API role reads it');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname, p.oid, 'EXECUTE'))
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  cross join (values ('anon'), ('authenticated'), ('service_role')) r(rolname)
  where n.nspname = 'private' and p.proname in ('eva_finance_asaas_orphan_adopt', 'eva_finance_asaas_orphans_run',
    'eva_finance_asaas_inbox_informational')), 'no API role executes the private helpers');
select extensions.ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']
    and has_function_privilege('authenticated', p.oid, 'EXECUTE') and not has_function_privilege('anon', p.oid, 'EXECUTE')
    and not has_function_privilege('service_role', p.oid, 'EXECUTE'))
  from pg_proc p where p.oid in ('public.eva_finance_asaas_event_waits(uuid)'::regprocedure,
    'public.eva_finance_asaas_event_retry(uuid,uuid[],text)'::regprocedure)),
  'Diretoria RPCs are definers with an empty search_path, for signed-in users only');
select extensions.ok(has_function_privilege('service_role',
    'public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated',
    'public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)', 'EXECUTE'),
  'the scoped selector keeps its grant');

-- ── Fixtures ──
insert into auth.users(id, email) values ('f4700000-0000-4000-8000-000000000001', 'f47-orfa@example.invalid');
insert into public.profiles(id, active) values ('f4700000-0000-4000-8000-000000000001', true)
  on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'Synthetic allowed scope', 'synthetic-allowed-scope', true),
  ('f4710000-0000-4000-8000-00000000000b', 'F47 outra empresa', 'f47-outra', true)
  on conflict (id) do nothing;
insert into public.eva_products(id, code, name, status, sales_enabled, billing_enabled) values
  ('60b8234a-cc43-4976-81ed-2919b3fde541', 'SCOPED_MOBI_FIXTURE', 'Synthetic MobiMedical', 'active', true, true),
  ('f4720000-0000-4000-8000-000000000002', 'F47_OTHER_FIXTURE', 'Synthetic other product', 'active', true, true)
  on conflict (id) do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id)
  values ('f4730000-0000-4000-8000-000000000001', 'F47', 'f4700000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id)
  values ('f4730000-0000-4000-8000-000000000002', 'f4730000-0000-4000-8000-000000000001', 'F47', '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name)
  values ('f4730000-0000-4000-8000-000000000003', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4730000-0000-4000-8000-000000000001',
    'f4730000-0000-4000-8000-000000000002', 'Paciente sintético');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, source_lead_id, legacy_source, legacy_id)
  values ('f4730000-0000-4000-8000-000000000004', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'person', 'Paciente sintético',
    'f4730000-0000-4000-8000-000000000003', 'f47-test', 'cu1');
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
  values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'asaas', 'live', 0)
  on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'live', tax_rate_bps = 0;

create function pg_temp.d(p_days integer) returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date + p_days
$$;
create function pg_temp.scope(p_limit integer default 25) returns jsonb language sql as $$
  select public.eva_finance_asaas_payment_inbox_process_scoped('8669ed16-61bf-41e1-a95a-35d27ea2972e',
    '60b8234a-cc43-4976-81ed-2919b3fde541', 'scope-account', p_limit)
$$;
create function pg_temp.ev(p_id text, p_type text, p_pay text, p_status text, p_category text, p_due date,
  p_ref text, p_sub text default 'sub_f47_orfa', p_gross integer default 5990, p_empresa uuid default '8669ed16-61bf-41e1-a95a-35d27ea2972e',
  p_account text default 'scope-account')
returns uuid language sql as $$
  insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event, received_at)
  values (p_empresa, p_account, p_id, jsonb_build_object('eventId', p_id, 'eventType', p_type, 'paymentId', p_pay,
    'paymentStatus', p_status, 'category', p_category, 'grossAmountCents', p_gross, 'netAmountCents', p_gross,
    'externalReference', p_ref, 'subscriptionId', p_sub, 'customerId', 'cus_f47_orfa', 'dueDate', p_due::text)
    || case when p_category = 'RECEIVED' then jsonb_build_object('paymentDate', p_due::text) else '{}'::jsonb end,
    now() - interval '10 minutes' + make_interval(secs => length(p_id)))
  returning id
$$;

-- A venda da EVA: contrato draft, parcela da compra sem cobrança, intent e assinatura UNKNOWN.
select set_config('test.ref', 'eva_sale:f4740000-0000-4000-8000-000000000001:f4740000-0000-4000-8000-000000000005', true);
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status,
  gross_amount_cents, monthly_amount_cents, legacy_source, legacy_id)
values ('f4740000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4730000-0000-4000-8000-000000000004',
  'f4730000-0000-4000-8000-000000000003', 'F47-ORFA', 'draft', 5990, 5990, 'f47-test', 'k1');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
  legacy_source, legacy_id)
values ('f4740000-0000-4000-8000-000000000002', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4740000-0000-4000-8000-000000000001',
  1, pg_temp.d(0), 5990, 'pending', 'f47-test', 'i1');
insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
  payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
values ('f4740000-0000-4000-8000-000000000003', '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541',
  'patient.plan.subscription.transition', 'finance.contract', 'f4740000-0000-4000-8000-000000000001', 'f47-command-1', '{}',
  'EXECUTED', 'patient.plan.self', 'HIGH', false, 'FINANCE_CONTROL', 'f4700000-0000-4000-8000-000000000001');
insert into private.eva_finance_accepted_sale_checkout_intents(id, empresa_id, contract_id, installment_id, product_id,
  actor_user_id, preparation_command_id, idempotency_key, request_hash, external_reference, status)
values ('f4740000-0000-4000-8000-000000000005', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4740000-0000-4000-8000-000000000001',
  'f4740000-0000-4000-8000-000000000002', '60b8234a-cc43-4976-81ed-2919b3fde541', 'f4700000-0000-4000-8000-000000000001',
  'f4740000-0000-4000-8000-000000000003', 'f47-intent-1', repeat('a', 64), current_setting('test.ref'), 'UNKNOWN');
insert into private.eva_patient_plan_subscriptions(id, contract_id, intent_id, empresa_id, product_id, actor_user_id,
  external_reference, amount_cents, first_due_date, status)
values ('f4740000-0000-4000-8000-000000000006', 'f4740000-0000-4000-8000-000000000001', 'f4740000-0000-4000-8000-000000000005',
  '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541', 'f4700000-0000-4000-8000-000000000001',
  current_setting('test.ref'), 5990, pg_temp.d(0), 'UNKNOWN');

-- Eventos do Asaas que chegaram (assinatura desconhecida).
select pg_temp.ev('evt_f47_a', 'PAYMENT_CREATED', 'pay_f47_1', 'PENDING', 'OBSERVE', pg_temp.d(0), current_setting('test.ref'));
select pg_temp.ev('evt_f47_bb', 'PAYMENT_CREATED', 'pay_f47_2', 'PENDING', 'OBSERVE',
  (pg_temp.d(0) + interval '1 month')::date, current_setting('test.ref'));
select pg_temp.ev('evt_f47_ccc', 'PAYMENT_OVERDUE', 'pay_f47_1', 'OVERDUE', 'OBSERVE', pg_temp.d(0), current_setting('test.ref'));
-- Órfão sem venda na EVA (referência de outro contrato).
select pg_temp.ev('evt_f47_dddd', 'PAYMENT_CREATED', 'pay_f47_x', 'PENDING', 'OBSERVE', pg_temp.d(0),
  'eva_sale:f4749999-0000-4000-8000-000000000001:x', 'sub_f47_sem_venda');
-- Outra empresa, mesma referência e mesma conta: nunca casa com a venda da MobiMedical.
select pg_temp.ev('evt_f47_eeeee', 'PAYMENT_CREATED', 'pay_f47_b', 'PENDING', 'OBSERVE', pg_temp.d(0),
  current_setting('test.ref'), 'sub_f47_b', 5990, 'f4710000-0000-4000-8000-00000000000b');

create temporary table f47_before on commit drop as
  select id, to_jsonb(i) as j from private.eva_finance_asaas_event_inbox i where event_id like 'evt_f47_%';
grant all on f47_before to public;

-- ── 1. flags off: nada muda ──
select extensions.is(pg_temp.scope(), '{"claimed":0,"processed":0,"held":0,"externalEffects":false}'::jsonb,
  'flags off: the selector returns exactly the old receipt and claims nothing');
select extensions.ok(not exists (select 1 from f47_before b join private.eva_finance_asaas_event_inbox i using (id)
    where b.j is distinct from to_jsonb(i)),
  'flags off: every inbox row is byte-for-byte unchanged');
select extensions.ok((select provider_subscription_id is null and status = 'UNKNOWN' from private.eva_patient_plan_subscriptions
    where id = 'f4740000-0000-4000-8000-000000000006')
  and not exists (select 1 from private.eva_finance_asaas_inbox_waits w join f47_before b on b.id = w.inbox_id),
  'flags off: the subscription stays unmapped and no wait row is written');

-- ── 2. isolamento direto (antes de ligar) ──
select extensions.is(private.eva_finance_asaas_orphan_adopt(
    (select id from private.eva_finance_asaas_event_inbox where event_id = 'evt_f47_a'),
    '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4720000-0000-4000-8000-000000000002', 'scope-account'),
  'product_mismatch', 'another product never adopts the sale');
select extensions.is(private.eva_finance_asaas_orphan_adopt(
    (select id from private.eva_finance_asaas_event_inbox where event_id = 'evt_f47_a'),
    '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541', 'other-account'),
  'inbox_not_found', 'another account never adopts the event');
select extensions.is(private.eva_finance_asaas_orphan_adopt(
    (select id from private.eva_finance_asaas_event_inbox where event_id = 'evt_f47_eeeee'),
    'f4710000-0000-4000-8000-00000000000b', '60b8234a-cc43-4976-81ed-2919b3fde541', 'scope-account'),
  'sale_not_found', 'another company never reaches the MobiMedical sale, even with the same reference');
select extensions.ok((select provider_subscription_id is null from private.eva_patient_plan_subscriptions
  where id = 'f4740000-0000-4000-8000-000000000006'), 'refused adoptions wrote nothing');

-- ── 3. C8 ligado: casa pela venda e segue o fluxo normal ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.asaas_assinatura_orfa', true);
create temporary table f47_r1 on commit drop as select pg_temp.scope() as r;
grant all on f47_r1 to public;
select extensions.is((select r->'orphans' from f47_r1), '{"adopted":1,"waiting":1,"dead":0,"externalEffects":false}'::jsonb,
  'one sale adopted, the event without a sale waits');
select extensions.is((select (r->>'claimed')::integer from f47_r1), 3,
  'the canonical worker claims the three events of the adopted subscription in the same cycle');
select extensions.is((select jsonb_build_object('sub', provider_subscription_id, 'cus', provider_customer_id, 'acc', account_ref)
    from private.eva_patient_plan_subscriptions where id = 'f4740000-0000-4000-8000-000000000006'),
  '{"sub":"sub_f47_orfa","cus":"cus_f47_orfa","acc":"scope-account"}'::jsonb,
  'provider_subscription_id, provider_customer_id and account_ref are filled from the verified event');
select extensions.is((select status from public.eva_finance_contracts where id = 'f4740000-0000-4000-8000-000000000001'),
  'active', 'the draft contract can receive the payment (same as the checkout unknown path)');
select extensions.is((select string_agg(p.period_no || ':' || p.provider_payment_id || ':' || p.status, ',' order by p.period_no)
    from private.eva_patient_plan_subscription_periods p where p.subscription_id = 'f4740000-0000-4000-8000-000000000006'),
  '0:pay_f47_1:OVERDUE,1:pay_f47_2:PENDING', 'both charges became periods of the subscription; the overdue one is marked');
select extensions.is((select external_charge_id from public.eva_finance_installments where id = 'f4740000-0000-4000-8000-000000000002'),
  'pay_f47_1', 'the checkout installment is correlated to the first Asaas charge');
select extensions.is((select string_agg(event_id || '=' || status || '/' || coalesce(hold_reason, '-'), ',' order by event_id)
    from private.eva_finance_asaas_event_inbox where event_id in ('evt_f47_a', 'evt_f47_bb', 'evt_f47_ccc')),
  'evt_f47_a=HELD/event_not_payment_received,evt_f47_bb=HELD/event_not_payment_received,evt_f47_ccc=HELD/subscription_state_recorded_no_financial_posting',
  'without the informational flag the non-payment events stay HELD as before');
select extensions.is((select count(*)::integer from public.eva_event_ledger
  where event_type = 'finance.asaas.orphan_subscription_adopted' and aggregate_id = 'f4740000-0000-4000-8000-000000000001'), 1,
  'the adoption is in the ledger');
select extensions.ok((select status = 'PENDING_PROCESSING' and processing_attempts = 0 from private.eva_finance_asaas_event_inbox
  where event_id = 'evt_f47_eeeee'), 'the other company event is untouched');
select extensions.is((select w.status || '/' || w.last_reason || '/' || w.attempts from private.eva_finance_asaas_inbox_waits w
    join private.eva_finance_asaas_event_inbox i on i.id = w.inbox_id where i.event_id = 'evt_f47_dddd'),
  'WAITING/sale_not_found/1', 'the orphan without a sale waits, with a visible reason');

-- ── 4. idempotente ──
create temporary table f47_r2 on commit drop as select pg_temp.scope() as r;
grant all on f47_r2 to public;
select extensions.ok((select (r->>'claimed')::integer = 0 and (r#>>'{orphans,adopted}')::integer = 0
    and (r#>>'{orphans,waiting}')::integer = 0 from f47_r2)
  and (select count(*) from public.eva_event_ledger where event_type = 'finance.asaas.orphan_subscription_adopted') = 1
  and (select count(*) from private.eva_patient_plan_subscription_periods where subscription_id = 'f4740000-0000-4000-8000-000000000006') = 2,
  'idempotent: a second cycle adopts nothing, claims nothing and respects the growing wait');

-- ── 5. evento informativo sai do HELD ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.asaas_eventos_informativos', true);
select extensions.is((pg_temp.scope()->>'informational')::integer, 2,
  'CREATED events leave HELD; OVERDUE waits until the installment marking reads it');
select public.eva_finance_asaas_installment_events_apply('8669ed16-61bf-41e1-a95a-35d27ea2972e', 50);
select extensions.ok(exists (select 1 from private.eva_finance_asaas_installment_events e
    join private.eva_finance_asaas_event_inbox i on i.id = e.inbox_id where i.event_id = 'evt_f47_ccc'),
  'the installment marking read the OVERDUE event');
select extensions.is((pg_temp.scope()->>'informational')::integer, 1, 'after it was read, OVERDUE leaves HELD too');
select extensions.is((select string_agg(event_id || '=' || status || '/' || hold_reason, ',' order by event_id)
    from private.eva_finance_asaas_event_inbox where event_id in ('evt_f47_a', 'evt_f47_bb', 'evt_f47_ccc')),
  'evt_f47_a=IGNORED/informational:event_not_payment_received,evt_f47_bb=IGNORED/informational:event_not_payment_received,evt_f47_ccc=IGNORED/informational:subscription_state_recorded_no_financial_posting',
  'informational events are IGNORED with the original reason kept');

-- ── 6. o pagamento chega (último minuto, depois de tudo) e é baixado pelas regras de sempre ──
select pg_temp.ev('evt_f47_ffffff', 'PAYMENT_RECEIVED', 'pay_f47_1', 'RECEIVED', 'RECEIVED', pg_temp.d(0),
  current_setting('test.ref'));
select extensions.is((pg_temp.scope()->>'processed')::integer, 1, 'PAYMENT_RECEIVED of the adopted subscription is posted');
select extensions.is((select count(*)::integer from public.eva_finance_payments
  where provider_payment_id = 'pay_f47_1' and status = 'confirmed'), 1, 'one confirmed payment, not two');
select extensions.is((select status from private.eva_patient_plan_subscription_periods
    where subscription_id = 'f4740000-0000-4000-8000-000000000006' and period_no = 0), 'RECEIVED',
  'the first period is RECEIVED (an IGNORED CREATED never blocks the receipt)');
select extensions.is((select status from private.eva_patient_plan_subscriptions where id = 'f4740000-0000-4000-8000-000000000006'),
  'CREATED', 'the subscription leaves UNKNOWN once the first payment is posted');

-- ── 7. espera crescente até DEAD, visível ──
update private.eva_finance_asaas_inbox_waits w set attempts = 39, next_attempt_at = now() - interval '1 second'
  from private.eva_finance_asaas_event_inbox i where i.id = w.inbox_id and i.event_id = 'evt_f47_dddd';
select extensions.is((pg_temp.scope()#>>'{orphans,dead}')::integer, 1, 'after 40 attempts the orphan is DEAD');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues q
    join private.eva_finance_asaas_event_inbox i on i.id = q.entity_id
   where i.event_id = 'evt_f47_dddd' and q.issue_code = 'asaas_evento_orfao' and q.severity = 'ERROR' and q.status = 'OPEN'), 1,
  'a DEAD orphan opens a visible ERROR alert');
select extensions.is((select count(*)::integer from public.eva_event_ledger e
    join private.eva_finance_asaas_event_inbox i on i.id = e.aggregate_id
   where i.event_id = 'evt_f47_dddd' and e.event_type = 'cobranca.travada' and e.payload->>'motivo' = 'assinatura_orfa'), 1,
  'a DEAD orphan emits one cobranca.travada event for the alerts (F14)');
select extensions.ok((select status = 'PENDING_PROCESSING' from private.eva_finance_asaas_event_inbox where event_id = 'evt_f47_dddd'),
  'a DEAD orphan is never posted or held by guess');

-- ── 7b. cartão confirmado (pedido da F10) ──
create function pg_temp.card(p_key text) returns void language plpgsql as $$
declare k uuid := md5('f47-card-contract:' || p_key)::uuid; n uuid := md5('f47-card-inst:' || p_key)::uuid;
  cmd uuid := md5('f47-card-cmd:' || p_key)::uuid;
begin
  insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status,
    gross_amount_cents, legacy_source, legacy_id)
  values (k, '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4730000-0000-4000-8000-000000000004',
    'f4730000-0000-4000-8000-000000000003', 'F47-CARD-' || p_key, 'active', 5990, 'f47-test', 'card-' || p_key);
  insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
    external_charge_id, legacy_source, legacy_id)
  values (n, '8669ed16-61bf-41e1-a95a-35d27ea2972e', k, 1, pg_temp.d(0), 5990, 'pending', 'pay_card_' || p_key, 'f47-test', 'card-' || p_key);
  insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
  values (cmd, '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541', 'patient.plan.subscription.transition',
    'finance.contract', k, 'f47-card-' || p_key, '{}', 'EXECUTED', 'patient.plan.self', 'HIGH', false, 'FINANCE_CONTROL',
    'f4700000-0000-4000-8000-000000000001');
  insert into private.eva_finance_asaas_payment_correlations(empresa_id, account_ref, provider_payment_id, external_reference,
    installment_id, product_id, beneficiary_client_id, entitlement_type, remaining_uses, valid_until, source_contract_id,
    expected_amount_cents, command_id)
  values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'scope-account', 'pay_card_' || p_key, 'card-ref-' || p_key, n,
    '60b8234a-cc43-4976-81ed-2919b3fde541', 'f4730000-0000-4000-8000-000000000003', 'PA', null, now() + interval '1 month', k, 5990, cmd);
end; $$;
create function pg_temp.card_ev(p_key text, p_type text, p_status text) returns void language sql as $$
  insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
  values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'scope-account', 'evt_card_' || p_key || '_' || p_status,
    jsonb_build_object('eventId', 'evt_card_' || p_key || '_' || p_status, 'eventType', p_type, 'paymentId', 'pay_card_' || p_key,
      'paymentStatus', p_status, 'category', p_status, 'grossAmountCents', 5990, 'netAmountCents', 5800,
      'externalReference', 'card-ref-' || p_key, 'paymentDate', pg_temp.d(0)::text))
$$;
select pg_temp.card('off');
select pg_temp.card_ev('off', 'PAYMENT_CONFIRMED', 'CONFIRMED');
select pg_temp.scope();
select extensions.is((select status || '/' || hold_reason from private.eva_finance_asaas_event_inbox where event_id = 'evt_card_off_CONFIRMED'),
  'HELD/event_not_payment_received', 'flag off: a card CONFIRMED stays HELD, as today');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.asaas_cartao_confirmado', true);
select pg_temp.card('on');
select pg_temp.card_ev('on', 'PAYMENT_CONFIRMED', 'CONFIRMED');
select pg_temp.scope();
select extensions.ok((select status = 'PROCESSED' from private.eva_finance_asaas_event_inbox where event_id = 'evt_card_on_CONFIRMED')
  and (select count(*) = 1 from public.eva_finance_payments where provider_payment_id = 'pay_card_on' and status = 'confirmed')
  and (select count(*) = 1 from private.eva_clinic_received_entitlements r join public.eva_finance_payments p on p.id = r.payment_id
        where p.provider_payment_id = 'pay_card_on'),
  'flag on: a card CONFIRMED is posted with the same rules and activates the PA');
select pg_temp.card_ev('on', 'PAYMENT_RECEIVED', 'RECEIVED');
select extensions.is((pg_temp.scope()->>'receivedAfterConfirmed')::integer, 1, 'the later RECEIVED is recognised');
select extensions.ok((select status || '/' || hold_reason = 'IGNORED/informational:received_after_confirmed'
    from private.eva_finance_asaas_event_inbox where event_id = 'evt_card_on_RECEIVED')
  and (select count(*) = 1 from public.eva_finance_payments where provider_payment_id = 'pay_card_on'),
  'the RECEIVED after the card confirmation is IGNORED, never a second posting');
-- Estorno do cartão depois da baixa pelo CONFIRMED: revertido, acesso suspenso.
insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'scope-account', 'evt_card_on_REFUNDED',
  jsonb_build_object('eventId', 'evt_card_on_REFUNDED', 'eventType', 'PAYMENT_REFUNDED', 'paymentId', 'pay_card_on',
    'paymentStatus', 'REFUNDED', 'category', 'REVIEW_REQUIRED', 'grossAmountCents', 5990, 'netAmountCents', 5800,
    'externalReference', 'card-ref-on'));
select pg_temp.scope();
select extensions.ok((select status = 'PROCESSED' from private.eva_finance_asaas_event_inbox where event_id = 'evt_card_on_REFUNDED')
  and (select status = 'refunded' from public.eva_finance_payments where provider_payment_id = 'pay_card_on')
  and not exists (select 1 from public.eva_clinic_entitlements e join public.eva_finance_payments p on e.source_ref = 'asaas:' || p.id::text
                   where p.provider_payment_id = 'pay_card_on' and e.status = 'ACTIVE'),
  'a card refund after the CONFIRMED posting is reversed and the PA is suspended');

-- Cobrança restaurada ou alterada no Asaas: não some em silêncio; fica HELD e vira alerta.
select pg_temp.ev('evt_f47_rrrrrrr', 'PAYMENT_RESTORED', 'pay_f47_2', 'PENDING', 'OBSERVE',
  (pg_temp.d(0) + interval '1 month')::date, current_setting('test.ref'));
select pg_temp.scope();
select extensions.ok((select status = 'HELD' from private.eva_finance_asaas_event_inbox where event_id = 'evt_f47_rrrrrrr')
  and exists (select 1 from public.eva_event_ledger e join private.eva_finance_asaas_event_inbox i on i.id = e.aggregate_id
               where i.event_id = 'evt_f47_rrrrrrr' and e.event_type = 'cobranca.travada'),
  'PAYMENT_RESTORED stays HELD with a cobranca.travada alert, never IGNORED');
-- Pedido da F10: recusa do cartão fica guardada na caixa (HELD), nunca IGNORED (o tick da F10 lê).
select pg_temp.card_ev('on', 'PAYMENT_CREDIT_CARD_CAPTURE_REFUSED', 'OBSERVE');
select pg_temp.card_ev('off', 'PAYMENT_REPROVED_BY_RISK_ANALYSIS', 'OBSERVE');
select pg_temp.scope();
select extensions.is((select string_agg(status, ',' order by event_id) from private.eva_finance_asaas_event_inbox
    where event_id in ('evt_card_on_OBSERVE', 'evt_card_off_OBSERVE')), 'HELD,HELD',
  'card refusals (capture refused, risk analysis) stay in the inbox for the F10 tick');

-- ── 8. Diretoria: só a Diretoria vê e reprocessa ──
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config('request.jwt.claim.sub', 'f4700000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f4700000-0000-4000-8000-000000000001"}', true);
set local role authenticated;
select extensions.throws_ok($q$select public.eva_finance_asaas_event_waits('8669ed16-61bf-41e1-a95a-35d27ea2972e')$q$,
  '42501', null, 'a patient cannot list the waiting events');
select extensions.throws_ok($q$select public.eva_finance_asaas_event_retry('8669ed16-61bf-41e1-a95a-35d27ea2972e',
  array['f4740000-0000-4000-8000-000000000001'::uuid], 'tentativa')$q$, '42501', null, 'a patient cannot reprocess events');
reset role;

select * from extensions.finish();
rollback;
