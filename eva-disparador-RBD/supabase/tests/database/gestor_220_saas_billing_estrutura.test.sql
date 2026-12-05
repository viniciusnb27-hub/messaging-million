-- Trem GestorFlow multi-cliente (gf-cobranca): estrutura da cobrança SaaS da Yatta
-- (migration 20261106151010). Prova que tudo nasce desligado, que as tabelas novas
-- têm RLS e que as funções de serviço não abrem para authenticated nem anon.
begin;
select plan(16);

select ok(
  exists (select 1 from private.eva_feature_flag_defaults
          where flag_key = 'eva.gestor_saas_billing' and not enabled),
  'flag eva.gestor_saas_billing nasce desligada'
);
select ok(not gestor_private.saas_billing_enabled(), 'cobrança SaaS desligada por padrão');
select is(
  (select job_enabled from gestor.platform_saas_billing_settings where id),
  false,
  'job mensal registrado e desligado'
);
select is(
  (select job_name from gestor.platform_saas_billing_settings where id),
  'gestor-saas-billing-worker',
  'job aponta para o worker da cobrança SaaS'
);
select ok(
  (select c.relrowsecurity from pg_class c where c.oid = 'gestor.platform_saas_billing_settings'::regclass),
  'RLS ligada na configuração'
);
select ok(
  (select c.relrowsecurity from pg_class c where c.oid = 'gestor.platform_tenant_billing_profiles'::regclass),
  'RLS ligada no perfil de cobrança'
);
select ok(
  not has_table_privilege('authenticated', 'gestor.platform_tenant_billing_profiles', 'insert')
  and not has_table_privilege('authenticated', 'gestor.platform_tenant_billing_profiles', 'update')
  and not has_table_privilege('authenticated', 'gestor.platform_saas_billing_settings', 'update')
  and not has_table_privilege('anon', 'gestor.platform_tenant_billing_profiles', 'select'),
  'escrita direta fechada para authenticated e anon'
);
select ok(
  not exists (select 1 from gestor.platform_plans where code in ('YATTA_GESTOR_PRO','YATTA_GESTOR_VERTICAL_PRO','FLOW_MODULAR')
              and base_price_cents is not null),
  'nenhum preço inventado nos planos da semente'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.saas_generate_invoice(uuid, date)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.saas_generate_invoice(uuid, date)', 'execute'),
  'geração interna só para o servidor'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.saas_invoices_to_emit(integer, uuid[])', 'execute')
  and not has_function_privilege('authenticated', 'gestor.saas_record_invoice_emission(uuid, text, text, text, text, text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.saas_generate_due_invoices(text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.saas_billing_runtime()', 'execute'),
  'funções do worker só para service_role'
);
select ok(
  has_function_privilege('service_role', 'gestor.saas_invoices_to_emit(integer, uuid[])', 'execute')
  and has_function_privilege('service_role', 'gestor.saas_record_invoice_emission(uuid, text, text, text, text, text)', 'execute'),
  'service_role executa as funções do worker'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_set_platform_plan_price(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_assign_tenant_plan(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_generate_saas_invoice(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.saas_billing_overview(jsonb)', 'execute'),
  'anon não executa nenhum comando da cobrança SaaS'
);
select ok(
  exists (select 1 from pg_indexes where schemaname = 'gestor'
          and indexname = 'platform_tenant_invoices_billing_period_uidx'),
  'uma fatura por período (índice único)'
);
select is(gestor_private.saas_competence('2026-10'), '2026-10-01'::date, 'competência YYYY-MM vira o primeiro dia');
select throws_ok($$select gestor_private.saas_competence('2026-13')$$, '22023', null, 'competência inválida recusada');

set local request.jwt.claims to '{"role":"service_role"}';
select is(gestor.saas_billing_runtime()->>'enabled', 'false', 'runtime do worker informa flag desligada');

select * from finish();
rollback;
