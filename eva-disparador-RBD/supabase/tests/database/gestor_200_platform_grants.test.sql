-- Provisionamento self-service do GestorFlow (20261106151000_gestor_platform_provisioning):
-- privilégios. RPCs platform_* só para authenticated (o papel é conferido dentro); núcleo e
-- helpers fora da API; get_tenant_runtime aberto para anon.
begin;
select plan(14);

select ok(
  not has_function_privilege('anon', 'gestor.platform_provision_tenant(jsonb)', 'execute'),
  'anon não executa platform_provision_tenant'
);
select ok(
  not has_function_privilege('service_role', 'gestor.platform_provision_tenant(jsonb)', 'execute'),
  'service_role não executa platform_provision_tenant'
);
select ok(
  has_function_privilege('authenticated', 'gestor.platform_provision_tenant(jsonb)', 'execute'),
  'authenticated executa platform_provision_tenant (papel conferido dentro)'
);
select ok(
  not has_function_privilege('anon', 'gestor.platform_set_tenant_enabled(uuid, boolean, text)', 'execute')
    and not has_function_privilege('service_role', 'gestor.platform_set_tenant_enabled(uuid, boolean, text)', 'execute'),
  'platform_set_tenant_enabled fora de anon e service_role'
);
select ok(
  not has_function_privilege('anon', 'gestor.platform_resend_owner_invite(uuid, text, integer)', 'execute')
    and not has_function_privilege('service_role', 'gestor.platform_resend_owner_invite(uuid, text, integer)', 'execute'),
  'platform_resend_owner_invite fora de anon e service_role'
);
select ok(
  not has_function_privilege('anon', 'gestor.platform_set_tenant_domain(uuid, text, text, boolean, boolean)', 'execute'),
  'platform_set_tenant_domain fora de anon'
);
select ok(
  not has_function_privilege('anon', 'gestor.platform_list_tenants()', 'execute'),
  'platform_list_tenants fora de anon'
);
select ok(
  not has_function_privilege('anon', 'gestor.platform_vertical_templates()', 'execute'),
  'templates fora de anon'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.platform_provision_core(uuid, jsonb, uuid, text, text, boolean)', 'execute')
    and not has_function_privilege('service_role', 'gestor_private.platform_provision_core(uuid, jsonb, uuid, text, text, boolean)', 'execute'),
  'núcleo de provisão fora da API'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.platform_issue_owner_invite(uuid, text, integer, uuid, boolean)', 'execute'),
  'emissão de convite fora da API'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.platform_require_admin()', 'execute'),
  'checagem de admin fora da API'
);
select ok(
  not has_function_privilege('service_role', 'gestor_private.register_eva_client(uuid, jsonb)', 'execute'),
  'seed fixo continua fora da API'
);
select ok(
  has_function_privilege('anon', 'gestor.get_tenant_runtime(text)', 'execute'),
  'anon resolve o runtime pelo host'
);
select is(
  (select prosecdef from pg_proc where oid = 'gestor.platform_vertical_templates()'::regprocedure),
  false,
  'templates é SECURITY INVOKER'
);

select * from finish();
rollback;
