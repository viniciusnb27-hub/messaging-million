-- Wrappers public da conciliação e da baixa SaaS (20261110391000): só service_role executa,
-- e a lista de conciliação continua vazia com eva.gestor_saas_conciliacao desligada.
begin;
select plan(7);

select ok(
  has_function_privilege('service_role',
    'public.eva_gestor_saas_invoices_to_reconcile(integer, integer, integer)', 'execute'),
  'service_role executa a lista de conciliação'
);
select ok(
  not has_function_privilege('authenticated',
    'public.eva_gestor_saas_invoices_to_reconcile(integer, integer, integer)', 'execute'),
  'authenticated não executa a lista de conciliação'
);
select ok(
  not has_function_privilege('anon',
    'public.eva_gestor_saas_invoices_to_reconcile(integer, integer, integer)', 'execute'),
  'anon não executa a lista de conciliação'
);
select ok(
  has_function_privilege('service_role',
    'public.eva_gestor_saas_apply_payment_event(text, jsonb)', 'execute'),
  'service_role executa a baixa SaaS'
);
select ok(
  not has_function_privilege('authenticated',
    'public.eva_gestor_saas_apply_payment_event(text, jsonb)', 'execute'),
  'authenticated não executa a baixa SaaS'
);
select ok(
  not has_function_privilege('anon',
    'public.eva_gestor_saas_apply_payment_event(text, jsonb)', 'execute'),
  'anon não executa a baixa SaaS'
);

-- Só leitura: a flag nasce desligada na migration 20261107100000; o teste não mexe nas tabelas de flag.
set local role service_role;
select is(
  public.eva_gestor_saas_invoices_to_reconcile(20),
  '[]'::jsonb,
  'flag desligada: o wrapper devolve lista vazia, sem erro'
);
reset role;

select * from finish();
rollback;
