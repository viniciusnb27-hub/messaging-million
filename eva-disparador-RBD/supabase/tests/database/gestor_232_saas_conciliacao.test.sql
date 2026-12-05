-- Conciliação SaaS (20261107100000): fatura emitida e em aberto é entregue ao worker só com a flag,
-- uma vez por conferência, e a baixa sintética vale uma vez; o webhook atrasado não muda nada.
begin;
select plan(13);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('23200000-0000-4000-8000-0000000000a1', 'Cliente SaaS 232 Ltda', 'Cliente 232', 'pgtap-232-cliente');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('23200000-0000-4000-8000-0000000000f1', '23200000-0000-4000-8000-0000000000a1', 'pgtap-232-cliente', 'ACTIVE');
insert into public.crm_empresas (id, name, slug, active) values
  ('23200000-0000-4000-8000-0000000000e9', 'Operadora 232', 'pgtap-232-operadora', true);
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '23200000-0000-4000-8000-0000000000c9', (private.eva_product_canonical('GESTORFLOW')).id,
  '23200000-0000-4000-8000-0000000000e9', '23200000-0000-4000-8000-0000000000e9',
  'pgtap-232', 'Cliente 232', 'pilot', true, 'gestor_organization', '23200000-0000-4000-8000-0000000000a1';
update gestor.organizations set registry_tenant_id = '23200000-0000-4000-8000-0000000000c9'
where id = '23200000-0000-4000-8000-0000000000a1';
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 232'
on conflict (product_id) do update set enabled = true;
insert into gestor.platform_plans (id, code, name, billing_cycle, status) values
  ('23200000-0000-4000-8000-0000000000d1', 'PGTAP_232_MENSAL', 'Plano 232', 'MONTHLY', 'ACTIVE');
insert into public.crm_empresas (id, name, slug, active)
values ('23200000-0000-4000-8000-0000000000e0', 'Yatta 232', 'pgtap-232-yatta', true);
insert into public.eva_finance_tenant_legal_identities (empresa_id, cnpj, legal_name)
values ('23200000-0000-4000-8000-0000000000e0', '23200000000100', 'Yatta 232 Ltda');
insert into private.eva_billing_accounts (id, empresa_id, owner_kind, legal_document, legal_name, environment, account_ref, api_key_vault_name, status)
values ('23200000-0000-4000-8000-0000000000b0', '23200000-0000-4000-8000-0000000000e0', 'platform', '23200000000100',
  'Yatta 232 Ltda', 'sandbox', 'acc-pgtap-232', 'asaas/pgtap-232', 'active');
update gestor.platform_saas_billing_settings set billing_account_id = '23200000-0000-4000-8000-0000000000b0';
insert into gestor.platform_tenant_billing_profiles (tenant_id, legal_name, legal_document) values
  ('23200000-0000-4000-8000-0000000000f1', 'Cliente SaaS 232 Ltda', '23200000000191');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.gestor_saas_billing';
set local request.jwt.claims to '{"role":"service_role"}';
select gestor.command_assign_tenant_plan('{"tenantId":"23200000-0000-4000-8000-0000000000f1","planId":"23200000-0000-4000-8000-0000000000d1","startsAt":"2026-09-01"}');
select gestor.command_set_platform_plan_price('{"planId":"23200000-0000-4000-8000-0000000000d1","basePriceCents":10000}');

create temporary table pgtap_232_invoice on commit drop as
select (gestor.command_generate_saas_invoice(
  '{"tenantId":"23200000-0000-4000-8000-0000000000f1","competence":"2026-09"}')->>'invoiceId')::uuid as id;

create function pg_temp.invoice_state() returns text language sql as $$
  select status from gestor.platform_tenant_invoices where id = (select id from pgtap_232_invoice);
$$;
create function pg_temp.paid_event(p_event text) returns jsonb language sql as $$
  select jsonb_build_object('eventId', p_event, 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_232',
    'paymentStatus', 'RECEIVED', 'valueCents', 10000, 'category', 'PAYMENT',
    'externalReference', 'gf-saas:' || (select id from pgtap_232_invoice));
$$;

select ok(
  not has_function_privilege('authenticated', 'gestor.saas_invoices_to_reconcile(integer, integer, integer)', 'execute')
  and not has_function_privilege('anon', 'gestor.saas_invoices_to_reconcile(integer, integer, integer)', 'execute')
  and has_function_privilege('service_role', 'gestor.saas_invoices_to_reconcile(integer, integer, integer)', 'execute'),
  'lista só pelo servidor'
);

select gestor.saas_invoices_to_emit(100);
select gestor.saas_record_invoice_emission((select id from pgtap_232_invoice), 'EMITTED', 'pay_232', null, 'cus_232',
  'https://sandbox.asaas.com/i/pay_232');
select is(pg_temp.invoice_state(), 'OPEN', 'fatura emitida fica aberta');

select is(gestor.saas_invoices_to_reconcile(), '[]'::jsonb, 'flag desligada: lista vazia');
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('23200000-0000-4000-8000-0000000000e0', 'eva.gestor_saas_conciliacao', true);
select is(gestor.saas_invoices_to_reconcile(), '[]'::jsonb, 'dentro da carência: o webhook ainda pode chegar');

update gestor.platform_tenant_invoices set emitted_at = now() - interval '2 hours'
where id = (select id from pgtap_232_invoice);
create temporary table pgtap_232_batch on commit drop as select gestor.saas_invoices_to_reconcile() as r;
select is(jsonb_array_length((select r from pgtap_232_batch)), 1, 'fatura passada a carência é entregue');
select is((select r->0->>'paymentId' from pgtap_232_batch), 'pay_232', 'com o id da cobrança');
select is((select r->0->>'accountRef' from pgtap_232_batch), 'acc-pgtap-232', 'e a conta da fatura');
select is(gestor.saas_invoices_to_reconcile(), '[]'::jsonb, 'conferida agora: não volta na mesma rodada');

update gestor.platform_tenant_invoices set reconcile_checked_at = now() - interval '2 hours'
where id = (select id from pgtap_232_invoice);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-232', pg_temp.paid_event('gf_saas_reconcile_pay_232'))->>'outcome',
  'PAID', 'a conciliação dá baixa pela mesma função do webhook'
);
select is(pg_temp.invoice_state(), 'PAID', 'fatura paga');
select is(gestor.saas_invoices_to_reconcile(), '[]'::jsonb, 'fatura paga sai da lista');
select is(
  gestor.saas_apply_payment_event('acc-pgtap-232', pg_temp.paid_event('gf_saas_reconcile_pay_232'))->>'status',
  'DUPLICATE', 'a mesma conciliação não baixa duas vezes'
);
select is(
  gestor.saas_apply_payment_event('acc-pgtap-232', pg_temp.paid_event('evt_webhook_atrasado'))->>'outcome',
  'NO_CHANGE', 'o webhook que chega depois não muda a fatura'
);

select * from finish();
rollback;
