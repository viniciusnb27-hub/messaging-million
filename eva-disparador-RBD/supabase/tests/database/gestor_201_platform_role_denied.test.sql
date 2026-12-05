-- Provisionamento self-service: papel negado. Só PLATFORM_OWNER/PLATFORM_ADMIN ativo e logado
-- provisiona, liga/desliga, mexe em domínio, convida e lista. Usuário comum, SUPPORT,
-- admin suspenso, service_role (chave de serviço no navegador) e anon recebem 42501.
-- Dados fictícios. Roda como postgres; papel e JWT simulados.
begin;
select plan(12);

insert into public.crm_empresas (id, name, slug, active) values
  ('98201000-0000-4000-8000-0000000000e1', 'Operadora pgTAP 201', 'pgtap-gf201-operadora', true);
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98201000-0000-4000-8000-0000000000a1', 'admin@pgtapgf201.test', '{"full_name":"Admin"}', now()),
  ('98201000-0000-4000-8000-0000000000a2', 'comum@pgtapgf201.test', '{"full_name":"Comum"}', now()),
  ('98201000-0000-4000-8000-0000000000a3', 'suporte@pgtapgf201.test', '{"full_name":"Suporte"}', now()),
  ('98201000-0000-4000-8000-0000000000a4', 'suspenso@pgtapgf201.test', '{"full_name":"Suspenso"}', now());
insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('98201000-0000-4000-8000-0000000000a1', 'Admin', 'ACTIVE', false),
  ('98201000-0000-4000-8000-0000000000a2', 'Comum', 'ACTIVE', false),
  ('98201000-0000-4000-8000-0000000000a3', 'Suporte', 'ACTIVE', false),
  ('98201000-0000-4000-8000-0000000000a4', 'Suspenso', 'ACTIVE', false);
insert into gestor.platform_members (profile_id, role, status) values
  ('98201000-0000-4000-8000-0000000000a1', 'PLATFORM_ADMIN', 'ACTIVE'),
  ('98201000-0000-4000-8000-0000000000a3', 'SUPPORT', 'ACTIVE'),
  ('98201000-0000-4000-8000-0000000000a4', 'PLATFORM_ADMIN', 'SUSPENDED');

create or replace function pg_temp.payload(p_slug text) returns jsonb language sql as $$
  select jsonb_build_object(
    'vertical', 'patrimonio', 'slug', p_slug, 'displayName', 'Cliente ' || p_slug,
    'reason', 'pgTAP 201', 'operatorEmpresaId', '98201000-0000-4000-8000-0000000000e1',
    'legal', jsonb_build_object('legalName', 'CLIENTE ' || upper(p_slug) || ' LTDA'));
$$;
grant execute on function pg_temp.payload(text) to anon, authenticated, service_role;

-- Um tenant criado pelo admin, alvo das tentativas negadas.
set local role authenticated;
set local request.jwt.claims to '{"sub":"98201000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(
  gestor.platform_provision_tenant(pg_temp.payload('gf201-alvo')) ->> 'tenantSlug',
  'gf201-alvo',
  'admin da plataforma provisiona'
);
reset role;

create or replace function pg_temp.alvo() returns uuid language sql as $$
  select id from gestor.platform_tenants where slug = 'gf201-alvo';
$$;
grant execute on function pg_temp.alvo() to anon, authenticated, service_role;

-- Usuário comum (logado, sem papel de plataforma).
set local role authenticated;
set local request.jwt.claims to '{"sub":"98201000-0000-4000-8000-0000000000a2","role":"authenticated"}';
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf201-comum'))$$,
  '42501', null, 'usuário comum não provisiona');
select throws_ok($$select gestor.platform_set_tenant_enabled(pg_temp.alvo(), true, 'tentativa')$$,
  '42501', null, 'usuário comum não liga cliente');
select throws_ok($$select gestor.platform_set_tenant_domain(pg_temp.alvo(), 'x.gf201.test', 'APP', true, false)$$,
  '42501', null, 'usuário comum não mexe em domínio');
select throws_ok($$select gestor.platform_resend_owner_invite(pg_temp.alvo(), 'eu@pgtapgf201.test', 7)$$,
  '42501', null, 'usuário comum não se convida como dono');
select throws_ok($$select gestor.platform_list_tenants()$$,
  '42501', null, 'usuário comum não lista clientes');

-- SUPPORT não é admin.
set local request.jwt.claims to '{"sub":"98201000-0000-4000-8000-0000000000a3","role":"authenticated"}';
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf201-suporte'))$$,
  '42501', null, 'SUPPORT não provisiona');

-- Admin suspenso.
set local request.jwt.claims to '{"sub":"98201000-0000-4000-8000-0000000000a4","role":"authenticated"}';
select throws_ok($$select gestor.platform_set_tenant_enabled(pg_temp.alvo(), true, 'tentativa')$$,
  '42501', null, 'admin suspenso não liga cliente');
reset role;

-- service_role (chave de serviço vinda do navegador) e anon.
set local role service_role;
set local request.jwt.claims to '{"role":"service_role"}';
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf201-service'))$$,
  '42501', null, 'service_role não provisiona');
reset role;
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf201-anon'))$$,
  '42501', null, 'anon não provisiona');
reset role;

-- Postgres com JWT de service_role (sem usuário) também é recusado pela checagem interna.
set local request.jwt.claims to '{"role":"service_role"}';
select throws_ok($$select gestor.platform_set_tenant_enabled(pg_temp.alvo(), true, 'tentativa')$$,
  '42501', null, 'sem usuário logado a checagem recusa mesmo com EXECUTE');
set local request.jwt.claims to '';

select is(
  (select count(*)::integer from gestor.platform_tenants where slug::text like 'gf201-%'),
  1,
  'só o tenant do admin existe; nenhuma tentativa negada gravou'
);

select * from finish();
rollback;
