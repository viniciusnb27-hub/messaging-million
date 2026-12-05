-- Trem GestorFlow multi-cliente (gf-cobranca): a cobrança emitida volta como paga pelo webhook
-- da conta Yatta (gf-saas:), com link de pagamento na fatura e sem tocar no financeiro da EVA.
begin;
select plan(16);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('22700000-0000-4000-8000-0000000000a1', 'Cliente SaaS 227 Ltda', 'Cliente 227', 'pgtap-227-cliente');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('22700000-0000-4000-8000-0000000000f1', '22700000-0000-4000-8000-0000000000a1', 'pgtap-227-cliente', 'ACTIVE');
-- Instância aberta no registro central: sem ela o cliente não é faturado.
insert into public.crm_empresas (id, name, slug, active) values
  ('22700000-0000-4000-8000-0000000000e9', 'Operadora 227', 'pgtap-227-operadora', true);
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '22700000-0000-4000-8000-0000000000c9', (private.eva_product_canonical('GESTORFLOW')).id,
  '22700000-0000-4000-8000-0000000000e9', '22700000-0000-4000-8000-0000000000e9',
  'pgtap-227', 'Cliente 227', 'pilot', true, 'gestor_organization', '22700000-0000-4000-8000-0000000000a1';
update gestor.organizations set registry_tenant_id = '22700000-0000-4000-8000-0000000000c9'
where id = '22700000-0000-4000-8000-0000000000a1';
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 227'
on conflict (product_id) do update set enabled = true;
insert into gestor.platform_plans (id, code, name, billing_cycle, status) values
  ('22700000-0000-4000-8000-0000000000d1', 'PGTAP_227_MENSAL', 'Plano 227', 'MONTHLY', 'ACTIVE');
insert into public.crm_empresas (id, name, slug, active)
values ('22700000-0000-4000-8000-0000000000e0', 'Yatta 227', 'pgtap-227-yatta', true);
insert into public.eva_finance_tenant_legal_identities (empresa_id, cnpj, legal_name)
values ('22700000-0000-4000-8000-0000000000e0', '22700000000100', 'Yatta 227 Ltda');
insert into private.eva_billing_accounts (id, empresa_id, owner_kind, legal_document, legal_name, environment, account_ref, api_key_vault_name, status)
values ('22700000-0000-4000-8000-0000000000b0', '22700000-0000-4000-8000-0000000000e0', 'platform', '22700000000100',
  'Yatta 227 Ltda', 'sandbox', 'acc-pgtap-227', 'asaas/pgtap-227', 'active');
update gestor.platform_saas_billing_settings set billing_account_id = '22700000-0000-4000-8000-0000000000b0';
insert into gestor.platform_tenant_billing_profiles (tenant_id, legal_name, legal_document) values
  ('22700000-0000-4000-8000-0000000000f1', 'Cliente SaaS 227 Ltda', '22700000000191');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.gestor_saas_billing';
set local request.jwt.claims to '{"role":"service_role"}';
select gestor.command_assign_tenant_plan('{"tenantId":"22700000-0000-4000-8000-0000000000f1","planId":"22700000-0000-4000-8000-0000000000d1","startsAt":"2026-09-01"}');
select gestor.command_set_platform_plan_price('{"planId":"22700000-0000-4000-8000-0000000000d1","basePriceCents":10000}');

create temporary table pgtap_227_invoice on commit drop as
select (gestor.command_generate_saas_invoice(
  '{"tenantId":"22700000-0000-4000-8000-0000000000f1","competence":"2026-09"}')->>'invoiceId')::uuid as id;

create function pg_temp.invoice_state() returns text language sql as $$
  select status from gestor.platform_tenant_invoices where id = (select id from pgtap_227_invoice);
$$;

select ok(
  not has_function_privilege('authenticated', 'gestor.saas_apply_payment_event(text, jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.saas_apply_payment_event(text, jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor.saas_apply_payment_event(text, jsonb)', 'execute'),
  'baixa só pelo servidor'
);
select ok(not has_table_privilege('anon', 'gestor.platform_saas_payment_events', 'select'),
  'anon não lê os eventos');

select gestor.saas_invoices_to_emit(100);
select gestor.saas_record_invoice_emission((select id from pgtap_227_invoice), 'EMITTED', 'pay_227', null, 'cus_227',
  'https://sandbox.asaas.com/i/pay_227');
select is(
  (select payment_url from gestor.platform_tenant_invoices where id = (select id from pgtap_227_invoice)),
  'https://sandbox.asaas.com/i/pay_227', 'emissão grava o link de pagamento'
);
select is(
  (select asaas_customer_account_id from gestor.platform_tenant_billing_profiles
   where tenant_id = '22700000-0000-4000-8000-0000000000f1'),
  '22700000-0000-4000-8000-0000000000b0'::uuid, 'cliente Asaas fica guardado com a conta'
);

select is(
  gestor.saas_apply_payment_event('acc-outra', jsonb_build_object('eventId', 'evt_1', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_227',
    'paymentStatus', 'RECEIVED', 'valueCents', 10000, 'category', 'PAYMENT',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice))),
  '{"status":"IGNORED","reason":"account_mismatch"}'::jsonb, 'evento de outra conta não dá baixa'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-227', jsonb_build_object('eventId', 'evt_2', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_227',
    'paymentStatus', 'RECEIVED', 'valueCents', 9999, 'category', 'PAYMENT',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice)))->>'outcome',
  'AMOUNT_MISMATCH', 'valor diferente não dá baixa'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-227',
    jsonb_build_object('eventId', 'evt_3', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_227',
    'paymentStatus', 'RECEIVED', 'valueCents', 10000, 'category', 'PAYMENT',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice)) || '{"paymentId":"pay_outra"}'::jsonb)->>'outcome',
  'PAYMENT_MISMATCH', 'outra cobrança não dá baixa'
);
select is(pg_temp.invoice_state(), 'OPEN', 'fatura continua aberta');

select is(
  gestor.saas_apply_payment_event('acc-pgtap-227', jsonb_build_object('eventId', 'evt_4', 'eventType', 'PAYMENT_OVERDUE', 'paymentId', 'pay_227',
    'paymentStatus', 'OVERDUE', 'valueCents', 10000, 'category', 'OVERDUE',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice)))->>'outcome',
  'OVERDUE', 'vencida'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-227',
    jsonb_build_object('eventId', 'evt_5', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_227',
    'paymentStatus', 'RECEIVED', 'valueCents', 10000, 'category', 'PAYMENT',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice), 'paymentDate', '2026-10-12'))->>'outcome',
  'PAID', 'pagamento dá baixa'
);
select is(
  (select status || '/' || to_char(paid_at at time zone 'America/Sao_Paulo', 'YYYY-MM-DD')
   from gestor.platform_tenant_invoices where id = (select id from pgtap_227_invoice)),
  'PAID/2026-10-12', 'fatura paga com a data do pagamento'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-227', jsonb_build_object('eventId', 'evt_5', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_227',
    'paymentStatus', 'RECEIVED', 'valueCents', 10000, 'category', 'PAYMENT',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice))),
  '{"status":"DUPLICATE"}'::jsonb, 'evento repetido não muda nada'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-227', jsonb_build_object('eventId', 'evt_6', 'eventType', 'PAYMENT_OVERDUE', 'paymentId', 'pay_227',
    'paymentStatus', 'OVERDUE', 'valueCents', 10000, 'category', 'OVERDUE',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice)))->>'outcome',
  'NO_CHANGE', 'evento fora de ordem não reabre fatura paga'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-227', jsonb_build_object('eventId', 'evt_7', 'eventType', 'PAYMENT_REFUNDED', 'paymentId', 'pay_227',
    'paymentStatus', 'REFUNDED', 'valueCents', 10000, 'category', 'REVERSAL',
    'externalReference', 'gf-saas:' || (select id from pgtap_227_invoice)))->>'outcome',
  'REFUNDED', 'estorno'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-227', jsonb_build_object(
    'eventId', 'evt_8', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_x', 'paymentStatus', 'RECEIVED',
    'valueCents', 1, 'category', 'PAYMENT',
    'externalReference', 'gf-saas:22700000-0000-4000-8000-000000000000')),
  '{"status":"IGNORED","reason":"invoice_not_found"}'::jsonb, 'fatura desconhecida é ignorada'
);
select is(
  (select count(*)::integer from gestor.platform_saas_payment_events where invoice_id = (select id from pgtap_227_invoice)),
  6, 'cada evento aceito fica registrado uma vez'
);

select * from finish();
rollback;
