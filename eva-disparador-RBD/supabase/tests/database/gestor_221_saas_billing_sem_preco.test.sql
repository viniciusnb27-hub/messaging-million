-- Trem GestorFlow multi-cliente (gf-cobranca): sem flag ou sem preço definido pelo
-- dono, nenhuma fatura SaaS é gerada (nada gravado, competência continua livre).
begin;
select plan(9);

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('22100000-0000-4000-8000-0000000000a1', 'Cliente SaaS 221 Ltda', 'Cliente 221', 'pgtap-221-cliente');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('22100000-0000-4000-8000-0000000000f1', '22100000-0000-4000-8000-0000000000a1', 'pgtap-221-cliente', 'ACTIVE');
-- Instância aberta no registro central: sem ela o cliente não é faturado.
insert into public.crm_empresas (id, name, slug, active) values
  ('22100000-0000-4000-8000-0000000000e9', 'Operadora 221', 'pgtap-221-operadora', true);
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '22100000-0000-4000-8000-0000000000c9', (private.eva_product_canonical('GESTORFLOW')).id,
  '22100000-0000-4000-8000-0000000000e9', '22100000-0000-4000-8000-0000000000e9',
  'pgtap-221', 'Cliente 221', 'pilot', true, 'gestor_organization', '22100000-0000-4000-8000-0000000000a1';
update gestor.organizations set registry_tenant_id = '22100000-0000-4000-8000-0000000000c9'
where id = '22100000-0000-4000-8000-0000000000a1';
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 221'
on conflict (product_id) do update set enabled = true;

insert into gestor.platform_plans (id, code, name, billing_cycle, status) values
  ('22100000-0000-4000-8000-0000000000d1', 'PGTAP_221_MENSAL', 'Plano 221', 'MONTHLY', 'ACTIVE');

set local request.jwt.claims to '{"role":"service_role"}';

select is(
  gestor.command_generate_saas_invoice('{"tenantId":"22100000-0000-4000-8000-0000000000f1","competence":"2026-10"}')->>'status',
  'DISABLED',
  'flag desligada: não gera'
);

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.gestor_saas_billing';

select is(
  gestor.command_generate_saas_invoice('{"tenantId":"22100000-0000-4000-8000-0000000000f1","competence":"2026-10"}')->>'reason',
  'no_active_subscription',
  'sem assinatura: não gera'
);

select lives_ok(
  $$select gestor.command_assign_tenant_plan('{"tenantId":"22100000-0000-4000-8000-0000000000f1","planId":"22100000-0000-4000-8000-0000000000d1","startsAt":"2026-09-01"}')$$,
  'dono vincula plano ao tenant'
);
select lives_ok(
  $$select gestor.command_assign_tenant_plan('{"tenantId":"22100000-0000-4000-8000-0000000000f1","planId":"22100000-0000-4000-8000-0000000000d1","startsAt":"2026-09-01"}')$$,
  'vincular de novo é idempotente'
);
select is(
  (select count(*)::integer from gestor.platform_tenant_subscriptions
   where tenant_id = '22100000-0000-4000-8000-0000000000f1'),
  1,
  'uma assinatura só'
);

select is(
  gestor.command_generate_saas_invoice('{"tenantId":"22100000-0000-4000-8000-0000000000f1","competence":"2026-10"}'),
  '{"status":"SKIPPED","reason":"price_not_defined"}'::jsonb,
  'preço vazio: SKIPPED price_not_defined'
);
select is(
  (select count(*)::integer from gestor.platform_billing_periods where tenant_id = '22100000-0000-4000-8000-0000000000f1')
  + (select count(*)::integer from gestor.platform_tenant_invoices where tenant_id = '22100000-0000-4000-8000-0000000000f1'),
  0,
  'nada gravado sem preço'
);

-- Preço definido pelo dono: agora a mesma competência gera.
select lives_ok(
  $$select gestor.command_set_platform_plan_price('{"planId":"22100000-0000-4000-8000-0000000000d1","basePriceCents":15000}')$$,
  'dono define o preço do plano'
);
select is(
  gestor.command_generate_saas_invoice('{"tenantId":"22100000-0000-4000-8000-0000000000f1","competence":"2026-10"}')->>'status',
  'CREATED',
  'com preço a competência gera'
);

select * from finish();
rollback;
