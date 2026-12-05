-- Trem GestorFlow multi-cliente (gf-cobranca): fatura SaaS a partir do metering,
-- idempotente por competência; fuso de São Paulo no corte do mês; emissão registrada
-- uma vez só.
begin;
set local timezone to 'UTC';
select plan(16);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('22200000-0000-4000-8000-0000000000a1', 'Cliente SaaS 222 Ltda', 'Cliente 222', 'pgtap-222-cliente');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('22200000-0000-4000-8000-0000000000f1', '22200000-0000-4000-8000-0000000000a1', 'pgtap-222-cliente', 'ACTIVE');
-- Instância aberta no registro central: sem ela o cliente não é faturado.
insert into public.crm_empresas (id, name, slug, active) values
  ('22200000-0000-4000-8000-0000000000e9', 'Operadora 222', 'pgtap-222-operadora', true);
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '22200000-0000-4000-8000-0000000000c9', (private.eva_product_canonical('GESTORFLOW')).id,
  '22200000-0000-4000-8000-0000000000e9', '22200000-0000-4000-8000-0000000000e9',
  'pgtap-222', 'Cliente 222', 'pilot', true, 'gestor_organization', '22200000-0000-4000-8000-0000000000a1';
update gestor.organizations set registry_tenant_id = '22200000-0000-4000-8000-0000000000c9'
where id = '22200000-0000-4000-8000-0000000000a1';
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 222'
on conflict (product_id) do update set enabled = true;

insert into gestor.platform_plans (id, code, name, billing_cycle, status) values
  ('22200000-0000-4000-8000-0000000000d1', 'PGTAP_222_MENSAL', 'Plano 222', 'MONTHLY', 'ACTIVE');
insert into gestor.platform_metric_catalog (metric_key, name, unit, aggregation, billable) values
  ('pgtap.users_222', 'Usuários 222', 'usuário', 'MAX', true);
insert into gestor.platform_plan_metric_prices (plan_id, metric_key, included_quantity, pricing_model) values
  ('22200000-0000-4000-8000-0000000000d1', 'pgtap.users_222', 5, 'PER_UNIT');
insert into gestor.platform_usage_events (tenant_id, organization_id, event_id, metric_key, quantity, occurred_at, source) values
  ('22200000-0000-4000-8000-0000000000f1', '22200000-0000-4000-8000-0000000000a1', 'e1', 'pgtap.users_222', 3, '2026-10-15 12:00:00+00', 'pgtap'),
  ('22200000-0000-4000-8000-0000000000f1', '22200000-0000-4000-8000-0000000000a1', 'e2', 'pgtap.users_222', 8, '2026-10-20 12:00:00+00', 'pgtap'),
  -- 31/10 23:30 em São Paulo: ainda é outubro.
  ('22200000-0000-4000-8000-0000000000f1', '22200000-0000-4000-8000-0000000000a1', 'e3', 'pgtap.users_222', 9, '2026-11-01 02:30:00+00', 'pgtap'),
  -- 01/11 00:30 em São Paulo: já é novembro, fica fora.
  ('22200000-0000-4000-8000-0000000000f1', '22200000-0000-4000-8000-0000000000a1', 'e4', 'pgtap.users_222', 50, '2026-11-01 03:30:00+00', 'pgtap');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.gestor_saas_billing';
set local request.jwt.claims to '{"role":"service_role"}';

select gestor.command_assign_tenant_plan('{"tenantId":"22200000-0000-4000-8000-0000000000f1","planId":"22200000-0000-4000-8000-0000000000d1","startsAt":"2026-09-01"}');
select gestor.command_set_platform_plan_price('{"planId":"22200000-0000-4000-8000-0000000000d1","basePriceCents":19900}');

select is(
  gestor.command_generate_saas_invoice('{"tenantId":"22200000-0000-4000-8000-0000000000f1","competence":"2026-10"}'),
  '{"status":"SKIPPED","reason":"price_not_defined","metricKey":"pgtap.users_222"}'::jsonb,
  'excedente sem preço unitário: SKIPPED (nada inventado)'
);

update gestor.platform_plan_metric_prices set unit_price_cents = 100
where plan_id = '22200000-0000-4000-8000-0000000000d1' and metric_key = 'pgtap.users_222';

create temporary table pgtap_222_first on commit drop as
select gestor.command_generate_saas_invoice('{"tenantId":"22200000-0000-4000-8000-0000000000f1","competence":"2026-10"}') as r;

select is((select r->>'status' from pgtap_222_first), 'CREATED', 'primeira geração cria');
-- 19900 + (9 - 5) * 100: o pico de outubro em São Paulo é 9; o 50 é de novembro.
select is((select (r->>'totalCents')::bigint from pgtap_222_first), 20300::bigint, 'total = base + excedente no fuso de São Paulo');

select is(
  (select r from (select gestor.command_generate_saas_invoice('{"tenantId":"22200000-0000-4000-8000-0000000000f1","competence":"2026-10"}') as r) x)->>'invoiceId',
  (select r->>'invoiceId' from pgtap_222_first),
  'repetir a competência devolve a mesma fatura'
);
select is(
  gestor.command_generate_saas_invoice('{"tenantId":"22200000-0000-4000-8000-0000000000f1","competence":"2026-10-20"}')->>'status',
  'EXISTING',
  'qualquer dia do mês cai na mesma competência'
);
select is(
  (select count(*)::integer from gestor.platform_tenant_invoices where tenant_id = '22200000-0000-4000-8000-0000000000f1'),
  1, 'uma fatura por competência'
);
select is(
  (select count(*)::integer from gestor.platform_billing_periods where tenant_id = '22200000-0000-4000-8000-0000000000f1'),
  1, 'um período por competência'
);
select is(
  (select array_agg(item_type || ':' || total_amount_cents order by item_type)
   from gestor.platform_tenant_invoice_items
   where tenant_invoice_id = (select (r->>'invoiceId')::uuid from pgtap_222_first)),
  array['BASE_PLAN:19900', 'USAGE:400'],
  'itens: mensalidade e excedente'
);
select is(
  (select due_date from gestor.platform_tenant_invoices where id = (select (r->>'invoiceId')::uuid from pgtap_222_first)),
  '2026-11-10'::date,
  'vencimento no dia 10 do mês seguinte'
);
select is(
  (select status || '/' || emission_status from gestor.platform_tenant_invoices
   where id = (select (r->>'invoiceId')::uuid from pgtap_222_first)),
  'DRAFT/PENDING',
  'fatura nasce rascunho, pendente de emissão'
);

select ok(
  coalesce((gestor.saas_generate_due_invoices('2026-10')->'counts'->>'existing')::integer, 0) >= 1
  and (select count(*) from gestor.platform_tenant_invoices where tenant_id = '22200000-0000-4000-8000-0000000000f1') = 1,
  'rodada mensal não duplica'
);

-- A fila só entrega fatura com conta Yatta e perfil de cobrança.
insert into public.crm_empresas(id, name, slug, active)
values ('22200000-0000-4000-8000-0000000000e0', 'Yatta 222', 'pgtap-222-yatta', true);
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name)
values ('22200000-0000-4000-8000-0000000000e0', '22200000000100', 'Yatta 222 Ltda');
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, environment, account_ref, api_key_vault_name, status)
values ('22200000-0000-4000-8000-0000000000b0', '22200000-0000-4000-8000-0000000000e0', 'platform', '22200000000100',
  'Yatta 222 Ltda', 'sandbox', 'acc-pgtap-222', 'asaas/pgtap-222', 'active');
update gestor.platform_saas_billing_settings set billing_account_id = '22200000-0000-4000-8000-0000000000b0';
insert into gestor.platform_tenant_billing_profiles (tenant_id, legal_name, legal_document) values
  ('22200000-0000-4000-8000-0000000000f1', 'Cliente SaaS 222 Ltda', '22200000000191');

select is(
  (select count(*)::integer from jsonb_array_elements(gestor.saas_invoices_to_emit(100)) i
   where i->>'invoiceId' = (select r->>'invoiceId' from pgtap_222_first)),
  1,
  'fatura aparece na fila de emissão'
);

select is(
  gestor.saas_record_invoice_emission((select (r->>'invoiceId')::uuid from pgtap_222_first), 'EMITTED', 'pay_pgtap_222')->>'changed',
  'true', 'emissão registrada'
);
select is(
  gestor.saas_record_invoice_emission((select (r->>'invoiceId')::uuid from pgtap_222_first), 'FAILED', null, 'asaas_unavailable')->>'changed',
  'false', 'falha depois de emitida não reabre a fatura'
);
select is(
  (select status || '/' || emission_status || '/' || external_billing_reference from gestor.platform_tenant_invoices
   where id = (select (r->>'invoiceId')::uuid from pgtap_222_first)),
  'OPEN/EMITTED/pay_pgtap_222',
  'fatura emitida fica aberta com o id do Asaas'
);
select is(
  (select count(*)::integer from jsonb_array_elements(gestor.saas_invoices_to_emit(100)) i
   where i->>'invoiceId' = (select r->>'invoiceId' from pgtap_222_first)),
  0,
  'emitida sai da fila'
);

select * from finish();
rollback;
