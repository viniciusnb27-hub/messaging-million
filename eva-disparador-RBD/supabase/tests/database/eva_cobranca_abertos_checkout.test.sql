-- 20261109110001 (trem vender, frente cobranca, 1.3-A): cobrança aberta lida do período da assinatura
-- ou do checkout, e não de eva_finance_payments.status='pending', que ninguém grava.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado e nenhuma mensagem sai.
-- Cobre: flag desligada (leitores iguais a hoje), link do período, link do checkout, parcela paga,
-- contrato cancelado, renovação fora do 1º pagamento, isolamento por empresa e os leitores de link.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Catálogo ──
select extensions.ok((select not enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.cobranca_abertos_checkout'), 'the flag is born off');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname,
    'private.eva_finance_open_charges(uuid)', 'EXECUTE'))
  from (values ('anon'), ('authenticated'), ('service_role')) r(rolname)), 'no API role executes the helper');
select extensions.ok(has_function_privilege('service_role', 'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_venda_autonoma_context(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_venda_autonoma_context(uuid)', 'EXECUTE'),
  'patched readers keep their grants');
select extensions.is((select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'private' and p.proname = 'eva_cobranca_open_charges_patch'), 0, 'the patch helper is gone');

-- ── Fixtures ──
insert into auth.users(id, email) values ('f13a0000-0000-4000-8000-000000000001', 'f13a@example.invalid');
insert into public.profiles(id, active) values ('f13a0000-0000-4000-8000-000000000001', true)
  on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'Synthetic allowed scope', 'synthetic-allowed-scope', true),
  ('f13a1000-0000-4000-8000-00000000000b', 'F13A outra empresa', 'f13a-outra', true)
  on conflict (id) do nothing;
insert into public.eva_products(id, code, name, status, sales_enabled, billing_enabled) values
  ('60b8234a-cc43-4976-81ed-2919b3fde541', 'SCOPED_MOBI_FIXTURE', 'Synthetic MobiMedical', 'active', true, true)
  on conflict (id) do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id)
  values ('f13a3000-0000-4000-8000-000000000001', 'F13A', 'f13a0000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id)
  values ('f13a3000-0000-4000-8000-000000000002', 'f13a3000-0000-4000-8000-000000000001', 'F13A', '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name)
  values ('f13a3000-0000-4000-8000-000000000003', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f13a3000-0000-4000-8000-000000000001',
    'f13a3000-0000-4000-8000-000000000002', 'Paciente sintético');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, source_lead_id, legacy_source, legacy_id)
  values ('f13a3000-0000-4000-8000-000000000004', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'person', 'Paciente sintético',
    '5500000000001', 'f13a3000-0000-4000-8000-000000000003', 'f13a-test', 'cu1');

create function pg_temp.u(p_block text, p_n integer) returns uuid language sql immutable as $$
  select ('f13a' || p_block || '-0000-4000-8000-' || lpad(p_n::text, 12, '0'))::uuid
$$;
-- Contrato com uma parcela aberta e, conforme o caso, intent e período com link.
create function pg_temp.sale(p_n integer, p_status text default 'active') returns void language plpgsql as $$
begin
  insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status,
    gross_amount_cents, legacy_source, legacy_id)
  values (pg_temp.u('4000', p_n), '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f13a3000-0000-4000-8000-000000000004',
    'f13a3000-0000-4000-8000-000000000003', 'F13A-' || p_n, p_status, 3990, 'f13a-test', 'k' || p_n);
  insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
    legacy_source, legacy_id)
  values (pg_temp.u('5000', p_n), '8669ed16-61bf-41e1-a95a-35d27ea2972e', pg_temp.u('4000', p_n), 1, public.eva_today() + 1,
    3990, 'pending', 'f13a-test', 'i' || p_n);
  insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
  values (pg_temp.u('6000', p_n), '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541',
    'patient.plan.subscription.transition', 'finance.contract', pg_temp.u('4000', p_n), 'f13a-command-' || p_n, '{}',
    'EXECUTED', 'patient.plan.self', 'HIGH', false, 'FINANCE_CONTROL', 'f13a0000-0000-4000-8000-000000000001');
  insert into private.eva_finance_accepted_sale_checkout_intents(id, empresa_id, contract_id, installment_id, product_id,
    actor_user_id, preparation_command_id, idempotency_key, request_hash, external_reference, status, checkout_url)
  values (pg_temp.u('7000', p_n), '8669ed16-61bf-41e1-a95a-35d27ea2972e', pg_temp.u('4000', p_n), pg_temp.u('5000', p_n),
    '60b8234a-cc43-4976-81ed-2919b3fde541', 'f13a0000-0000-4000-8000-000000000001', pg_temp.u('6000', p_n),
    'f13a-intent-' || p_n, repeat('a', 64), 'f13a-ref-' || p_n, 'CREATED', 'https://www.asaas.com/i/checkout' || p_n);
end; $$;

select pg_temp.sale(1);

-- ── 1. Flag desligada: nada novo aparece ──
select extensions.is((select count(*)::integer from private.eva_finance_open_charges('8669ed16-61bf-41e1-a95a-35d27ea2972e')), 0,
  'flag off: no open charge, whatever the data');
select extensions.is(private.eva_flow_open_payment_url('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f13a3000-0000-4000-8000-000000000003'),
  null, 'flag off: the Flow second copy stays empty, as today');
select extensions.is(public.eva_finance_get_open_invoice_for_whatsapp('8669ed16-61bf-41e1-a95a-35d27ea2972e', '5500000000001'),
  null, 'flag off: the WhatsApp second copy stays empty, as today');

-- ── 2. Flag ligada: link do checkout ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.cobranca_abertos_checkout', true);
select extensions.is((select payment_url || '/' || first_payment from private.eva_finance_open_charges('8669ed16-61bf-41e1-a95a-35d27ea2972e')
    where installment_id = pg_temp.u('5000', 1)), 'https://www.asaas.com/i/checkout1/true',
  'an unpaid PIX shows up with the checkout link, as a first payment');
select extensions.is(private.eva_flow_open_payment_url('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f13a3000-0000-4000-8000-000000000003'),
  'https://www.asaas.com/i/checkout1', 'the Flow reads the link');
select extensions.is(public.eva_finance_get_open_invoice_for_whatsapp('8669ed16-61bf-41e1-a95a-35d27ea2972e', '5500000000001')->>'payment_url',
  'https://www.asaas.com/i/checkout1', 'the WhatsApp second copy reads the link');
select extensions.is(public.eva_finance_get_open_invoice_for_whatsapp('8669ed16-61bf-41e1-a95a-35d27ea2972e', ''), null,
  'an empty phone never matches');
select extensions.is((select count(*)::integer from private.eva_finance_open_charges('f13a1000-0000-4000-8000-00000000000b')), 0,
  'another company sees nothing');

-- ── 3. O link do período vale mais que o do checkout ──
select pg_temp.sale(2);
insert into private.eva_patient_plan_subscriptions(id, empresa_id, product_id, contract_id, intent_id, actor_user_id,
  account_ref, provider_subscription_id, provider_customer_id, external_reference, amount_cents, first_due_date, status)
values (pg_temp.u('8000', 2), '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541', pg_temp.u('4000', 2),
  pg_temp.u('7000', 2), 'f13a0000-0000-4000-8000-000000000001', 'scope-account', 'sub_f13a_2', 'cus_f13a_2', 'f13a-ref-2', 3990,
  public.eva_today() + 1, 'CREATED');
insert into private.eva_patient_plan_subscription_periods(id, subscription_id, installment_id, account_ref, provider_payment_id,
  payment_url, period_no, due_date, coverage_until, status)
values (pg_temp.u('9000', 2), pg_temp.u('8000', 2), pg_temp.u('5000', 2), 'scope-account', 'pay_f13a_2',
  'https://www.asaas.com/i/period2', 0, public.eva_today() + 1, now() + interval '1 month', 'PENDING');
select extensions.is((select payment_url from private.eva_finance_open_charges('8669ed16-61bf-41e1-a95a-35d27ea2972e')
    where installment_id = pg_temp.u('5000', 2)), 'https://www.asaas.com/i/period2', 'the period link wins over the checkout link');

-- ── 4. Período encerrado não cai no link do checkout ──
update private.eva_patient_plan_subscription_periods set status = 'CANCELLED', payment_url = null where id = pg_temp.u('9000', 2);
select extensions.is((select count(*)::integer from private.eva_finance_open_charges('8669ed16-61bf-41e1-a95a-35d27ea2972e')
    where installment_id = pg_temp.u('5000', 2)), 0, 'a closed period does not fall back to the checkout link');

-- ── 5. Contrato cancelado e parcela paga saem da lista ──
select pg_temp.sale(3, 'cancelled');
select extensions.is((select count(*)::integer from private.eva_finance_open_charges('8669ed16-61bf-41e1-a95a-35d27ea2972e')
    where installment_id = pg_temp.u('5000', 3)), 0, 'a cancelled contract is not an open charge');

-- ── 6. Renovação: aberta para a segunda via, fora do 1º pagamento ──
select pg_temp.sale(4);
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
  legacy_source, legacy_id)
values (pg_temp.u('5000', 40), '8669ed16-61bf-41e1-a95a-35d27ea2972e', pg_temp.u('4000', 4), 2, public.eva_today() + 30,
  3990, 'paid', 'f13a-test', 'i40');
insert into public.eva_finance_payments(id, empresa_id, installment_id, amount_cents, status, provider, provider_payment_id, paid_at)
values (pg_temp.u('a000', 4), '8669ed16-61bf-41e1-a95a-35d27ea2972e', pg_temp.u('5000', 40), 3990, 'confirmed', 'asaas', 'pay_f13a_4', now());
select extensions.is((select first_payment from private.eva_finance_open_charges('8669ed16-61bf-41e1-a95a-35d27ea2972e')
    where installment_id = pg_temp.u('5000', 4)), false, 'after a confirmed payment the charge is the dunning flow, not abandonment');
select extensions.is((select count(*)::integer from private.eva_finance_open_charges('8669ed16-61bf-41e1-a95a-35d27ea2972e')
    where installment_id = pg_temp.u('5000', 40)), 0, 'a paid installment is not an open charge');

select * from extensions.finish();
rollback;
