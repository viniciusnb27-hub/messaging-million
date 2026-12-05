-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/107_luto_provision.test.sql
-- L14: provisão da empresa pela linha de comando (migration
-- 202610190010_luto_provision_public_wrapper).
--
-- tools/provision (tenant:provision) chama gestor.command_provision_tenant,
-- porta pública só do service_role para gestor_private.provision_yatta_tenant. Prova que:
--   * visitante (anon) e usuário logado (authenticated) não executam a porta;
--   * o service_role cria a Luto com o catálogo da Cruzeiro (produtos, ofertas,
--     preços de rascunho), papéis padrão, domínio de teste e módulos;
--   * rodar de novo não duplica nada (idempotente);
--   * o Celomar também é provisionado pela mesma porta e não recebe o
--     catálogo da Cruzeiro;
--   * o administrador de teste fica como convite pendente, sem usuário no Auth.
--
-- Dados fictícios (cópia reduzida de tenants/luto-cruzeiro.test.json com slug
-- próprio do teste). Roda como postgres; papéis simulados com "set local role"
-- e request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(34);

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------
select has_function('gestor', 'command_provision_tenant', array['jsonb'], 'porta pública da provisão existe');
select is_definer('gestor', 'command_provision_tenant', array['jsonb'], 'porta da provisão é SECURITY DEFINER');
select is(
  (select coalesce(array_to_string(p.proconfig, ','), '')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'gestor' and p.proname = 'command_provision_tenant'),
  'search_path=""',
  'porta da provisão fixa search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_provision_tenant(jsonb)', 'execute'),
  'anon não executa a provisão'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.command_provision_tenant(jsonb)', 'execute'),
  'authenticated não executa a provisão'
);
select ok(
  not has_function_privilege('public', 'gestor.command_provision_tenant(jsonb)', 'execute'),
  'public não executa a provisão'
);
select ok(
  has_function_privilege('service_role', 'gestor.command_provision_tenant(jsonb)', 'execute'),
  'service_role executa a provisão'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.provision_yatta_tenant(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.provision_yatta_tenant(jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor_private.provision_yatta_tenant(jsonb)', 'execute'),
  'função interna continua só do service_role'
);

-- ---------------------------------------------------------------------------
-- Configurações fictícias
-- ---------------------------------------------------------------------------
create temporary table cfg (code text primary key, body jsonb not null) on commit drop;
grant select on cfg to anon, authenticated, service_role;
insert into cfg values
('luto', $json${
  "schemaVersion": 1,
  "slug": "pgtap-107-luto",
  "product": {
    "code": "YATTA_GESTOR_NEGOCIOS",
    "planCode": "BUSINESS_VERTICAL",
    "verticalTemplateCode": "FUNERAL_TELEMEDICINE_V1",
    "releaseChannel": "pilot",
    "commercialProductCode": "CRUZEIRO_LIFE",
    "commercialProductName": "Cruzeiro Life"
  },
  "organization": {
    "legalName": "Luto Teste 107 Ltda",
    "tradeName": "Luto Teste 107",
    "timezone": "America/Sao_Paulo",
    "locale": "pt-BR",
    "currency": "BRL"
  },
  "units": [{ "code": "MATRIZ", "name": "Unidade Principal", "timezone": "America/Sao_Paulo" }],
  "branding": {
    "productName": "Cruzeiro Life — Gestão de Benefícios",
    "shortName": "Cruzeiro Life",
    "primaryColor": "#101A2E",
    "accentColor": "#B89245",
    "supportEmail": "suporte.teste@luto-teste.invalid"
  },
  "domains": [{ "hostname": "pgtap-107.luto-teste.invalid", "kind": "APP", "primary": true }],
  "modules": ["dashboard", "customers", "sales", "sellers", "catalog", "contracts",
              "telemedicine", "funeral_assistance", "settings"],
  "integrations": {
    "eva": { "mode": "FAKE", "enabled": true },
    "manual": { "mode": "FAKE", "enabled": true },
    "mobimedical": { "mode": "FAKE", "enabled": true },
    "signature": { "mode": "FAKE", "enabled": true }
  },
  "businessConfig": { "productionSalesBlocked": true },
  "initialAdmin": { "email": "admin.teste@luto-teste.invalid", "fullName": "Administrador de Teste" },
  "metadata": { "environment": "test" },
  "publicPaymentPortal": { "enabled": true, "requireOtp": true }
}$json$),
('celomar', $json${
  "schemaVersion": 1,
  "slug": "pgtap-107-celomar",
  "product": {
    "code": "YATTA_GESTOR_NEGOCIOS",
    "planCode": "BUSINESS_VERTICAL",
    "verticalTemplateCode": "ASSET_RECEIVABLES_V1",
    "releaseChannel": "pilot"
  },
  "organization": {
    "legalName": "Celomar Teste 107 Ltda",
    "tradeName": "Celomar Teste 107",
    "timezone": "America/Sao_Paulo"
  },
  "units": [{ "code": "MATRIZ", "name": "Matriz", "timezone": "America/Sao_Paulo" }],
  "branding": { "productName": "EVA Flow", "primaryColor": "#101A2E", "accentColor": "#B89245" },
  "domains": [{ "hostname": "pgtap-107.celomar-teste.invalid", "kind": "APP", "primary": true }],
  "modules": ["dashboard", "customers", "vehicle_sales", "vehicle_rentals", "settings"],
  "integrations": { "eva": { "mode": "FAKE", "enabled": true }, "manual": { "mode": "FAKE", "enabled": false } },
  "businessConfig": { "productionSalesBlocked": true }
}$json$);

-- ---------------------------------------------------------------------------
-- Quem não é servidor não provisiona
-- ---------------------------------------------------------------------------
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select throws_ok(
  $$select gestor.command_provision_tenant((select body from cfg where code = 'luto'))$$,
  '42501', null, 'visitante não provisiona empresa'
);
set local role authenticated;
set local request.jwt.claims to '{"sub":"10700000-0000-4000-8000-000000000001","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_provision_tenant((select body from cfg where code = 'luto'))$$,
  '42501', null, 'usuário logado não provisiona empresa'
);
reset role;
set local request.jwt.claims to '';
select is(
  (select count(*)::integer from gestor.organizations where slug in ('pgtap-107-luto', 'pgtap-107-celomar')),
  0,
  'nenhuma empresa criada pelas tentativas recusadas'
);

-- ---------------------------------------------------------------------------
-- Servidor provisiona a Luto (o que tenant:provision faz)
-- ---------------------------------------------------------------------------
create temporary table run (n integer primary key, result jsonb) on commit drop;
grant insert, select on run to service_role;
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';

select throws_ok(
  $$select gestor.command_provision_tenant('[]'::jsonb)$$,
  '22023', null, 'configuração que não é objeto é recusada'
);
select lives_ok(
  $$insert into run values (1, gestor.command_provision_tenant((select body from cfg where code = 'luto')))$$,
  'servidor provisiona a Luto pela porta pública'
);
select is((select result->>'status' from run where n = 1), 'ACTIVE', 'provisão devolve status ACTIVE');
select is((select result->>'slug' from run where n = 1), 'pgtap-107-luto', 'provisão devolve o slug');
select is((select result->>'commercialProductCode' from run where n = 1), 'CRUZEIRO_LIFE', 'produto comercial Cruzeiro Life');
reset role;
set local request.jwt.claims to '';

select is(
  (select status from gestor.platform_tenants where slug = 'pgtap-107-luto'),
  'ACTIVE',
  'tenant da Luto ativo'
);
select is(
  (select string_agg(code::text, ',' order by code) from gestor.offers
   where organization_id = (select (result->>'organizationId')::uuid from run where n = 1)),
  'COMBO,FUNERAL_ONLY,TELEMEDICINE_ONLY',
  'ofertas do catálogo da Cruzeiro criadas'
);
select is(
  (select string_agg(product_type, ',' order by product_type) from gestor.products
   where organization_id = (select (result->>'organizationId')::uuid from run where n = 1)),
  'FUNERAL,TELEMEDICINE',
  'produtos funeral e telemedicina criados'
);
select ok(
  (select bool_and(coalesce((pr.metadata->>'productionPricePending')::boolean, false))
   from gestor.pricing_rules pr
   where pr.organization_id = (select (result->>'organizationId')::uuid from run where n = 1)),
  'preços do catálogo marcados como pendentes'
);
select ok(
  (select count(*) from gestor.roles
   where organization_id = (select (result->>'organizationId')::uuid from run where n = 1)
     and code::text in ('OWNER', 'FINANCE', 'SELLER', 'SERVICE')) = 4,
  'papéis padrão criados'
);
select is(
  (select count(*)::integer from gestor.tenant_module_entitlements
   where tenant_id = (select (result->>'tenantId')::uuid from run where n = 1) and enabled),
  9,
  'módulos do tenant liberados'
);
select is(
  (select domain_type from gestor.tenant_domains where hostname = 'pgtap-107.luto-teste.invalid'),
  'APP',
  'domínio de teste gravado'
);
select is(
  (select string_agg(provider || '=' || mode, ',' order by provider) from gestor.integration_connections
   where organization_id = (select (result->>'organizationId')::uuid from run where n = 1)),
  'EVA=FAKE,MANUAL=FAKE,MOBIMEDICAL=FAKE,SIGNATURE=FAKE',
  'integrações em modo FAKE'
);

-- ---------------------------------------------------------------------------
-- Idempotência
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select lives_ok(
  $$insert into run values (2, gestor.command_provision_tenant((select body from cfg where code = 'luto')))$$,
  'provisionar de novo não falha'
);
reset role;
set local request.jwt.claims to '';
select is(
  (select result->>'tenantId' from run where n = 2),
  (select result->>'tenantId' from run where n = 1),
  'segunda provisão devolve o mesmo tenant'
);
select is(
  (select count(*)::integer from gestor.organizations where slug = 'pgtap-107-luto')
  + (select count(*)::integer from gestor.offers
     where organization_id = (select (result->>'organizationId')::uuid from run where n = 1))
  + (select count(*)::integer from gestor.products
     where organization_id = (select (result->>'organizationId')::uuid from run where n = 1))
  + (select count(*)::integer from gestor.units
     where organization_id = (select (result->>'organizationId')::uuid from run where n = 1)),
  1 + 3 + 2 + 1,
  'nada duplicado na segunda provisão'
);

-- ---------------------------------------------------------------------------
-- Celomar pela mesma porta, sem o catálogo da Cruzeiro
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select lives_ok(
  $$insert into run values (3, gestor.command_provision_tenant((select body from cfg where code = 'celomar')))$$,
  'servidor provisiona o Celomar pela porta pública'
);
reset role;
set local request.jwt.claims to '';
select is(
  (select status from gestor.platform_tenants where slug = 'pgtap-107-celomar'),
  'ACTIVE',
  'tenant do Celomar ativo'
);
select is(
  (select count(*)::integer from gestor.offers
   where organization_id = (select (result->>'organizationId')::uuid from run where n = 3)
     and code::text in ('FUNERAL_ONLY', 'TELEMEDICINE_ONLY', 'COMBO'))
  + (select count(*)::integer from gestor.products
     where organization_id = (select (result->>'organizationId')::uuid from run where n = 3)
       and product_type in ('FUNERAL', 'TELEMEDICINE')),
  0,
  'Celomar não recebe o catálogo da Cruzeiro'
);
select isnt(
  (select result->>'organizationId' from run where n = 3),
  (select result->>'organizationId' from run where n = 1),
  'Luto e Celomar são empresas diferentes'
);

-- ---------------------------------------------------------------------------
-- Administrador de teste: convite pendente, sem usuário no Auth
-- ---------------------------------------------------------------------------
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select is(
  (gestor.command_create_organization_invitation(
    '{"tenantSlug":"pgtap-107-luto","email":"admin.teste@luto-teste.invalid","roleCode":"OWNER","expiresInDays":7}'
  ))->>'accepted',
  'false',
  'servidor grava o convite do administrador de teste'
);
reset role;
set local request.jwt.claims to '';
select is(
  (select count(*)::integer from gestor.organization_invitations i
   join gestor.roles r on r.id = i.role_id
   where i.organization_id = (select (result->>'organizationId')::uuid from run where n = 1)
     and i.email = 'admin.teste@luto-teste.invalid'
     and r.code = 'OWNER'
     and i.accepted_at is null and i.revoked_at is null),
  1,
  'convite do administrador de teste fica pendente como OWNER'
);
select is(
  (select count(*)::integer from auth.users where email = 'admin.teste@luto-teste.invalid'),
  0,
  'nenhum usuário criado no Auth para o administrador de teste'
);

select * from finish();
rollback;
