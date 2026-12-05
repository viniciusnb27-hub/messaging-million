-- Celomar e Luto no banco da EVA (20261023153000_gestor_clientes_celomar_luto).
-- Registra os dois clientes com uma operadora de teste (o banco local/CI não tem a Yatta) e
-- prova que:
--   * a função de registro não é usável pela API e é idempotente;
--   * as instâncias nascem pilot e desligadas, ligadas à organização, com domínios e módulos;
--   * padrões seguros: rotinas, integrações e segunda via pública desligadas;
--   * o convite OWNER pelo servidor dá acesso só à própria empresa;
--   * isolamento Celomar x Luto x MobiMedical: cada dono só vê a própria empresa, o membro da
--     MobiMedical não vê nada do gestor e os donos não veem empresas da EVA;
--   * suspender uma instância fecha só aquele cliente.
-- Dados fictícios. Roda como postgres; papel e JWT simulados.
begin;
set local timezone to 'UTC';
select plan(36);

create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;
grant execute on function pg_temp.visible(text) to authenticated;

create or replace function pg_temp.spec(p_code text) returns jsonb language sql as $$
  select s from jsonb_array_elements(gestor_private.eva_client_seed_specs()) s
  where s->>'productCode' = p_code;
$$;

-- Operadora de teste e MobiMedical (empresa da EVA com um membro).
insert into public.crm_empresas (id, name, slug, active) values
  ('98200000-0000-4000-8000-0000000000e1', 'Operadora pgTAP', 'pgtap-clientes-operadora', true),
  ('98200000-0000-4000-8000-0000000000e2', 'MobiMedical pgTAP', 'pgtap-clientes-mobimedical', true);

insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98200000-0000-4000-8000-0000000000a1', 'dono.celomar@pgtapclientes.test', '{"full_name":"Dono Celomar"}', now()),
  ('98200000-0000-4000-8000-0000000000b1', 'dono.luto@pgtapclientes.test', '{"full_name":"Dono Luto"}', now()),
  ('98200000-0000-4000-8000-0000000000c1', 'equipe.mobi@pgtapclientes.test', '{"full_name":"Equipe Mobi"}', now());
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('98200000-0000-4000-8000-0000000000e2', '98200000-0000-4000-8000-0000000000c1', 'admin', '{}', true);

-- ---------------------------------------------------------------------------
-- Função de registro
-- ---------------------------------------------------------------------------
select ok(
  not has_function_privilege('authenticated', 'gestor_private.register_eva_client(uuid, jsonb)', 'execute')
    and not has_function_privilege('anon', 'gestor_private.register_eva_client(uuid, jsonb)', 'execute'),
  'registro de cliente fora da API (anon/authenticated)'
);
select ok(
  not has_function_privilege('service_role', 'gestor_private.register_eva_client(uuid, jsonb)', 'execute'),
  'registro de cliente nem pelo service_role'
);

-- Operadora do deploy: com empresas e sem a MobiMedical a migration falha; com ela, é ela.
select ok(
  not has_function_privilege('authenticated', 'gestor_private.eva_clients_operator()', 'execute')
    and not has_function_privilege('service_role', 'gestor_private.eva_clients_operator()', 'execute'),
  'operadora do deploy fora da API'
);
select throws_ok(
  'select gestor_private.eva_clients_operator()',
  '55000',
  null,
  'banco com empresas e sem a MobiMedical: falha em vez de pular Celomar e Luto'
);
insert into public.crm_empresas (id, name, slug, active) values
  ('98200000-0000-4000-8000-0000000000e3', 'MobiMedical', 'mobimedical-67043320000108', true)
on conflict (slug) do nothing;
select is(
  gestor_private.eva_clients_operator(),
  (select id from public.crm_empresas where slug = 'mobimedical-67043320000108'),
  'operadora é a MobiMedical'
);

create temp table registro on commit drop as
select s->>'productCode' as code,
  gestor_private.register_eva_client('98200000-0000-4000-8000-0000000000e1', s) as r
from jsonb_array_elements(gestor_private.eva_client_seed_specs()) s;

select is(
  (select string_agg(code || ':' || (r->>'provisioned') || ':' || (r->>'registered'), ',' order by code) from registro),
  'CRUZEIRO_LIFE:true:true,GESTORFLOW:true:true',
  'Celomar (GESTORFLOW) e Luto (CRUZEIRO_LIFE) provisionados e registrados'
);
select is(
  (select string_agg((
     (gestor_private.register_eva_client('98200000-0000-4000-8000-0000000000e1', pg_temp.spec(code))
       ->> 'registryTenantId') = (r->>'registryTenantId')
     and not (gestor_private.register_eva_client('98200000-0000-4000-8000-0000000000e1', pg_temp.spec(code))
       ->> 'registered')::boolean)::text, ',')
   from registro),
  'true,true',
  'segunda execução não cria nada e devolve a mesma instância'
);

-- ---------------------------------------------------------------------------
-- Registro, organização e padrões seguros
-- ---------------------------------------------------------------------------
select is(
  (select string_agg(p.code || ':' || t.slug || ':' || t.status || ':' || t.enabled, ',' order by p.code)
   from private.eva_product_tenants t join public.eva_products p on p.id = t.product_id
   where t.operator_empresa_id = '98200000-0000-4000-8000-0000000000e1'),
  'CRUZEIRO_LIFE:luto-cruzeiro:pilot:false,GESTORFLOW:celomar:pilot:false',
  'instâncias pilot e desligadas'
);
select is(
  (select count(*)::integer from registro r
   join gestor.organizations o on o.id = (r.r->>'organizationId')::uuid
   join private.eva_product_tenants t on t.id = o.registry_tenant_id
   where t.external_kind = 'gestor_organization' and t.external_ref = o.id::text),
  2,
  'cada organização ligada à própria instância'
);
select is(
  (select string_agg(d.hostname || ':' || d.domain_type || ':' || d.verification_status, ',' order by d.hostname)
   from private.eva_product_tenant_domains d
   join registro r on (r.r->>'registryTenantId')::uuid = d.tenant_id),
  'celomarautomoveis.com:PORTAL:PENDING,gestao.celomarautomoveis.com:APP:PENDING,luto-teste.yattatecnologia.com:APP:PENDING',
  'domínios: Celomar (gestão e site) e Luto só no endereço de testes'
);
select ok(
  (select count(*) from private.eva_product_tenant_modules m
   join registro r on (r.r->>'registryTenantId')::uuid = m.tenant_id where r.code = 'GESTORFLOW' and m.enabled
     and m.module_code in ('vehicle_sales', 'vehicle_rentals')) = 2
  and (select count(*) from private.eva_product_tenant_modules m
   join registro r on (r.r->>'registryTenantId')::uuid = m.tenant_id where r.code = 'CRUZEIRO_LIFE' and m.enabled
     and m.module_code in ('funeral_assistance', 'telemedicine')) = 2,
  'módulos de cada vertical no registro'
);
select is(
  (select count(*)::integer from private.eva_product_tenant_events e
   join registro r on (r.r->>'registryTenantId')::uuid = e.tenant_id where e.event_type = 'tenant.created'),
  2,
  'histórico com a criação de cada instância'
);
select is(
  (select string_agg(e.slug || ':' || e.active, ',' order by e.slug)
   from public.crm_empresas e join registro r on (r.r->>'clientEmpresaId')::uuid = e.id),
  'celomar-automoveis:true,luto-cruzeiro-do-sul:true',
  'empresas clientes na EVA'
);
select is(
  (select count(*)::integer from public.crm_empresa_members m
   join registro r on (r.r->>'clientEmpresaId')::uuid = m.empresa_id),
  0,
  'empresas clientes nascem sem membros na EVA'
);
select ok(
  (select count(*) from gestor.scheduled_jobs j join registro r on (r.r->>'organizationId')::uuid = j.organization_id) > 0,
  'rotinas padrão criadas'
);
select is(
  (select count(*)::integer from gestor.scheduled_jobs j
   join registro r on (r.r->>'organizationId')::uuid = j.organization_id where j.enabled),
  0,
  'nenhuma rotina ligada'
);
select is(
  (select count(*)::integer from gestor.integration_connections c
   join registro r on (r.r->>'organizationId')::uuid = c.organization_id
   where c.mode not in ('FAKE', 'SANDBOX') or (c.provider <> 'MANUAL' and c.status <> 'DISCONNECTED')),
  0,
  'integrações desligadas (só o MANUAL simulado do modelo)'
);
select is(
  (select count(*)::integer from gestor.organization_payment_settings s
   join registro r on (r.r->>'organizationId')::uuid = s.organization_id),
  0,
  'sem gateway configurado (cobrança MANUAL)'
);
select is(
  (select count(*)::integer from gestor.tenant_feature_flags f
   join registro r on (r.r->>'organizationId')::uuid = f.organization_id
   where f.flag_key = 'public_payment_portal' and f.enabled),
  0,
  'segunda via pública desligada'
);
select is(
  (select count(*)::integer from gestor.organization_invitations i
   join registro r on (r.r->>'organizationId')::uuid = i.organization_id),
  0,
  'nenhum convite criado pelo registro'
);

-- ---------------------------------------------------------------------------
-- Convite OWNER pelo servidor (fluxo de convite da EVA)
-- ---------------------------------------------------------------------------
select throws_ok(
  $q$select gestor.command_create_organization_invitation('{"tenantSlug":"celomar-patrimonio","email":"dono.celomar@pgtapclientes.test","roleCode":"OWNER"}')$q$,
  '42501',
  null,
  'sem service_role não convida'
);
set local request.jwt.claims to '{"role":"service_role"}';
select is(
  (gestor.command_create_organization_invitation(
    '{"tenantSlug":"celomar-patrimonio","email":"dono.celomar@pgtapclientes.test","roleCode":"OWNER","expiresInDays":7}'
  ))->>'accepted',
  'true',
  'convite OWNER do Celomar consumido pela conta confirmada'
);
select is(
  (gestor.command_create_organization_invitation(
    '{"tenantSlug":"luto-cruzeiro","email":"dono.luto@pgtapclientes.test","roleCode":"OWNER","expiresInDays":7}'
  ))->>'accepted',
  'true',
  'convite OWNER da Luto consumido pela conta confirmada'
);
set local request.jwt.claims to '';

-- Uma pessoa em cada empresa.
insert into gestor.people (organization_id, full_name)
select (r->>'organizationId')::uuid, 'Pessoa ' || code from registro;

-- ---------------------------------------------------------------------------
-- Fechado até o dono ligar
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"98200000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 0, 'desligado: dono do Celomar não entra');
reset role;

-- Liga instâncias e produtos (o que o dono faz depois do deploy).
update private.eva_product_tenants set enabled = true
where operator_empresa_id = '98200000-0000-4000-8000-0000000000e1';
insert into private.eva_product_switches (product_id, enabled, reason)
select p.id, true, 'pgTAP clientes' from public.eva_products p where p.code in ('GESTORFLOW', 'CRUZEIRO_LIFE')
on conflict (product_id) do update set enabled = true;

-- ---------------------------------------------------------------------------
-- Isolamento Celomar x Luto x MobiMedical
-- ---------------------------------------------------------------------------
-- A tabela temporária é do postgres: o id da Luto sai dela antes de trocar de papel.
select set_config('test.luto_org', (select r->>'organizationId' from registro where code = 'CRUZEIRO_LIFE'), true);
set local role authenticated;
set local request.jwt.claims to '{"sub":"98200000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(
  (select string_agg(slug, ',') from gestor.organizations),
  'celomar-patrimonio',
  'dono do Celomar vê só o Celomar'
);
select is(
  (select string_agg(full_name, ',') from gestor.people),
  'Pessoa GESTORFLOW',
  'dono do Celomar vê só as pessoas do Celomar'
);
select throws_ok(
  format($q$insert into gestor.people (organization_id, full_name) values (%L, 'Intrusa')$q$,
    current_setting('test.luto_org')),
  '42501',
  null,
  'dono do Celomar não grava na Luto'
);
select is(pg_temp.visible('select 1 from public.crm_empresas'), 0, 'dono do Celomar não vê empresas da EVA');
select is(public.eva_my_product_instances(null), '[]'::jsonb, 'dono do Celomar sem instância aberta pela EVA');

set local request.jwt.claims to '{"sub":"98200000-0000-4000-8000-0000000000b1","role":"authenticated"}';
select is(
  (select string_agg(slug, ',') from gestor.organizations),
  'luto-cruzeiro',
  'dono da Luto vê só a Luto'
);
select is(
  (select string_agg(full_name, ',') from gestor.people),
  'Pessoa CRUZEIRO_LIFE',
  'dono da Luto vê só as pessoas da Luto'
);

set local request.jwt.claims to '{"sub":"98200000-0000-4000-8000-0000000000c1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 0, 'equipe da MobiMedical não vê empresas do gestor');
select is(pg_temp.visible('select 1 from gestor.people'), 0, 'equipe da MobiMedical não vê pessoas do gestor');
select is(public.eva_my_product_instances(null), '[]'::jsonb, 'equipe da MobiMedical sem instância do Celomar ou da Luto');
reset role;

-- ---------------------------------------------------------------------------
-- Suspender a Luto fecha só a Luto
-- ---------------------------------------------------------------------------
update private.eva_product_tenants t set status = 'suspended'
from registro r where r.code = 'CRUZEIRO_LIFE' and t.id = (r.r->>'registryTenantId')::uuid;

set local role authenticated;
set local request.jwt.claims to '{"sub":"98200000-0000-4000-8000-0000000000b1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.people'), 0, 'Luto suspensa: dono da Luto não vê pessoas');
set local request.jwt.claims to '{"sub":"98200000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.people'), 1, 'Luto suspensa: Celomar segue aberto');
reset role;

select * from finish();
rollback;
