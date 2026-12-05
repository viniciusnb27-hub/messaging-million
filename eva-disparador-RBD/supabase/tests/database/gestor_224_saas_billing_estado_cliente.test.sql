-- Trem GestorFlow multi-cliente (gf-cobranca): só cliente ativo e com a instância aberta no
-- registro central é faturado; a fila devolve fatura presa, recalcula vencimento e não usa
-- id de cliente Asaas de outra conta.
begin;
select plan(15);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('22400000-0000-4000-8000-0000000000a1', 'Cliente SaaS 224 Ltda', 'Cliente 224', 'pgtap-224-cliente');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('22400000-0000-4000-8000-0000000000f1', '22400000-0000-4000-8000-0000000000a1', 'pgtap-224-cliente', 'ACTIVE');
-- Instância aberta no registro central: sem ela o cliente não é faturado.
insert into public.crm_empresas (id, name, slug, active) values
  ('22400000-0000-4000-8000-0000000000e9', 'Operadora 224', 'pgtap-224-operadora', true);
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '22400000-0000-4000-8000-0000000000c9', (private.eva_product_canonical('GESTORFLOW')).id,
  '22400000-0000-4000-8000-0000000000e9', '22400000-0000-4000-8000-0000000000e9',
  'pgtap-224', 'Cliente 224', 'pilot', true, 'gestor_organization', '22400000-0000-4000-8000-0000000000a1';
update gestor.organizations set registry_tenant_id = '22400000-0000-4000-8000-0000000000c9'
where id = '22400000-0000-4000-8000-0000000000a1';
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 224'
on conflict (product_id) do update set enabled = true;
insert into gestor.platform_plans (id, code, name, billing_cycle, status) values
  ('22400000-0000-4000-8000-0000000000d1', 'PGTAP_224_MENSAL', 'Plano 224', 'MONTHLY', 'ACTIVE');
insert into public.crm_empresas (id, name, slug, active)
values ('22400000-0000-4000-8000-0000000000e0', 'Yatta 224', 'pgtap-224-yatta', true);
insert into public.eva_finance_tenant_legal_identities (empresa_id, cnpj, legal_name)
values ('22400000-0000-4000-8000-0000000000e0', '22400000000100', 'Yatta 224 Ltda');
insert into private.eva_billing_accounts (id, empresa_id, owner_kind, legal_document, legal_name, environment, account_ref, api_key_vault_name, status)
values ('22400000-0000-4000-8000-0000000000b0', '22400000-0000-4000-8000-0000000000e0', 'platform', '22400000000100',
  'Yatta 224 Ltda', 'sandbox', 'acc-pgtap-224', 'asaas/pgtap-224', 'active');
update gestor.platform_saas_billing_settings set billing_account_id = '22400000-0000-4000-8000-0000000000b0';
insert into gestor.platform_tenant_billing_profiles (tenant_id, legal_name, legal_document) values
  ('22400000-0000-4000-8000-0000000000f1', 'Cliente SaaS 224 Ltda', '22400000000191');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.gestor_saas_billing';
set local request.jwt.claims to '{"role":"service_role"}';
select gestor.command_assign_tenant_plan('{"tenantId":"22400000-0000-4000-8000-0000000000f1","planId":"22400000-0000-4000-8000-0000000000d1","startsAt":"2026-09-01"}');
select gestor.command_set_platform_plan_price('{"planId":"22400000-0000-4000-8000-0000000000d1","basePriceCents":10000}');

create function pg_temp.generate(p_competence text) returns jsonb language sql as $$
  select gestor.command_generate_saas_invoice(jsonb_build_object(
    'tenantId', '22400000-0000-4000-8000-0000000000f1', 'competence', p_competence));
$$;

update gestor.platform_tenants set status = 'SUSPENDED' where id = '22400000-0000-4000-8000-0000000000f1';
select is(pg_temp.generate('2026-08'), '{"status":"SKIPPED","reason":"tenant_not_billable"}'::jsonb,
  'cliente suspenso: SKIPPED');
update gestor.platform_tenants set status = 'TRIAL' where id = '22400000-0000-4000-8000-0000000000f1';
select is(pg_temp.generate('2026-08')->>'reason', 'tenant_not_billable', 'cliente em teste: SKIPPED');
update gestor.platform_tenants set status = 'ACTIVE' where id = '22400000-0000-4000-8000-0000000000f1';

update private.eva_product_tenants set enabled = false where id = '22400000-0000-4000-8000-0000000000c9';
select is(pg_temp.generate('2026-08'), '{"status":"SKIPPED","reason":"tenant_closed"}'::jsonb,
  'instância desligada: SKIPPED');
update private.eva_product_tenants set enabled = true where id = '22400000-0000-4000-8000-0000000000c9';

update gestor.organizations set registry_tenant_id = null where id = '22400000-0000-4000-8000-0000000000a1';
select is(pg_temp.generate('2026-08')->>'reason', 'tenant_closed', 'sem registro central: SKIPPED');
update gestor.organizations set registry_tenant_id = '22400000-0000-4000-8000-0000000000c9'
where id = '22400000-0000-4000-8000-0000000000a1';

select is(
  (select count(*)::integer from gestor.platform_tenant_invoices where tenant_id = '22400000-0000-4000-8000-0000000000f1'),
  0, 'SKIPPED não grava fatura'
);
select throws_ok(
  $$select pg_temp.generate(to_char(timezone('America/Sao_Paulo', now()), 'YYYY-MM'))$$,
  '22023', 'competence must be a closed month', 'mês em aberto é recusado'
);

create temporary table pgtap_224_invoice on commit drop as
select (pg_temp.generate('2026-09')->>'invoiceId')::uuid as id;

-- Fatura gerada antes de o cliente ser suspenso não é emitida.
update gestor.platform_tenants set status = 'SUSPENDED' where id = '22400000-0000-4000-8000-0000000000f1';
select is(jsonb_array_length(gestor.saas_invoices_to_emit(100)), 0, 'cliente suspenso sai da fila');
select is(
  (select emission_status || '/' || emission_error_code from gestor.platform_tenant_invoices
   where id = (select id from pgtap_224_invoice)),
  'SKIPPED/tenant_not_billable', 'fatura fica SKIPPED com o motivo'
);

-- Fila: reserva, vencimento recalculado e devolução.
update gestor.platform_tenants set status = 'ACTIVE' where id = '22400000-0000-4000-8000-0000000000f1';
update gestor.platform_tenant_invoices
set emission_status = 'PENDING', emission_error_code = null, due_date = '2026-10-10'
where id = (select id from pgtap_224_invoice);
select is(
  jsonb_array_length(gestor.saas_invoices_to_emit(100, array[(select id from pgtap_224_invoice)])),
  0, 'fatura já tratada na rodada não volta'
);
select is(
  (gestor.saas_invoices_to_emit(100)->0->>'dueDate')::date,
  (timezone('America/Sao_Paulo', now()))::date + 3,
  'vencimento já passado é recalculado'
);
select is(jsonb_array_length(gestor.saas_invoices_to_emit(100)), 0, 'fatura reservada não sai duas vezes');
select is(
  gestor.saas_release_invoice_emission((select id from pgtap_224_invoice), 'emission_interrupted')->>'changed',
  'true', 'erro inesperado devolve a fatura'
);
select is(
  (select emission_status || '/' || emission_attempts from gestor.platform_tenant_invoices
   where id = (select id from pgtap_224_invoice)),
  'PENDING/1', 'devolvida a PENDING com a tentativa contada'
);

-- Presa em EMITTING: volta sozinha depois de 30 minutos.
update gestor.platform_tenant_invoices
set emission_status = 'EMITTING', emission_reserved_at = timezone('utc', now()) - interval '31 minutes'
where id = (select id from pgtap_224_invoice);
select is(jsonb_array_length(gestor.saas_invoices_to_emit(100)), 1, 'reserva antiga volta para a fila');

-- Id de cliente de outra conta não é usado.
update gestor.platform_tenant_billing_profiles
set asaas_customer_id = 'cus_outra_conta', asaas_customer_account_id = null,
    asaas_customer_environment = 'sandbox'
where tenant_id = '22400000-0000-4000-8000-0000000000f1';
update gestor.platform_tenant_invoices
set emission_status = 'PENDING' where id = (select id from pgtap_224_invoice);
select is(
  gestor.saas_invoices_to_emit(100)->0->'payer'->>'asaasCustomerId', null,
  'cliente Asaas de outra conta não é reaproveitado'
);

select * from finish();
rollback;
