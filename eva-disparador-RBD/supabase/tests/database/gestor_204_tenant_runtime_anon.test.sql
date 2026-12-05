-- Contrato com o runtime (CONTRATO-TENANT-RUNTIME.md): gestor.get_tenant_runtime(p_host).
-- anon recebe só dado público (slug, vertical, marca, módulos, suporte) e null para host
-- desconhecido, cliente desligado, produto desligado ou domínio desativado. anon não lê as
-- tabelas por trás. Dados fictícios. Roda como postgres; papel e JWT simulados.
begin;
select plan(17);

create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;
grant execute on function pg_temp.visible(text) to anon;

insert into public.crm_empresas (id, name, slug, active) values
  ('98204000-0000-4000-8000-0000000000e1', 'Operadora pgTAP 204', 'pgtap-gf204-operadora', true);
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98204000-0000-4000-8000-0000000000a1', 'admin@pgtapgf204.test', '{"full_name":"Admin"}', now());
insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('98204000-0000-4000-8000-0000000000a1', 'Admin', 'ACTIVE', false);
insert into gestor.platform_members (profile_id, role, status) values
  ('98204000-0000-4000-8000-0000000000a1', 'PLATFORM_ADMIN', 'ACTIVE');

set local role authenticated;
set local request.jwt.claims to '{"sub":"98204000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select lives_ok($$select gestor.platform_provision_tenant(jsonb_build_object(
    'vertical', 'juridico', 'slug', 'gf204-adv', 'displayName', 'Advocacia pgTAP',
    'reason', 'pgTAP 204', 'operatorEmpresaId', '98204000-0000-4000-8000-0000000000e1',
    'legal', jsonb_build_object('legalName', 'ADVOCACIA PGTAP SOCIEDADE', 'taxId', '12345678000190'),
    'brand', jsonb_build_object('name', 'Advocacia pgTAP', 'primaryColor', '#0A0B0C', 'secondaryColor', '#D0E0F0'),
    'support', jsonb_build_object('email', 'contato@gf204.test', 'whatsapp', '5511988887777'),
    'modules', jsonb_build_array('dashboard', 'contracts', 'customers'),
    'domains', jsonb_build_array(jsonb_build_object('hostname', 'app.gf204-adv.test', 'kind', 'APP')),
    'owner', jsonb_build_object('email', 'socio@gf204.test')))$$,
  'cliente jurídico provisionado');
reset role;
set local request.jwt.claims to '';

create or replace function pg_temp.tid() returns uuid language sql as $$
  select id from gestor.platform_tenants where slug = 'gf204-adv';
$$;
grant execute on function pg_temp.tid() to authenticated;

set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select is(gestor.get_tenant_runtime('desconhecido.gf204.test'), null::jsonb, 'host desconhecido: null');
select is(gestor.get_tenant_runtime(''), null::jsonb, 'host vazio: null');
select is(gestor.get_tenant_runtime(null), null::jsonb, 'host nulo: null');
select is(gestor.get_tenant_runtime('app.gf204-adv.test'), null::jsonb, 'cliente recém-criado (desligado): null');
reset role;

-- Liga o cliente; o produto ainda está desligado.
set local role authenticated;
set local request.jwt.claims to '{"sub":"98204000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select lives_ok($$select gestor.platform_set_tenant_enabled(pg_temp.tid(), true, 'Contrato assinado')$$, 'admin liga');
reset role;
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select is(gestor.get_tenant_runtime('app.gf204-adv.test'), null::jsonb, 'produto desligado: null');
reset role;

insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 204'
on conflict (product_id) do update set enabled = true;

set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select is(
  gestor.get_tenant_runtime('APP.gf204-adv.test.'),
  jsonb_build_object(
    'tenant_slug', 'gf204-adv',
    'vertical', 'juridico',
    'brand', jsonb_build_object('name', 'Advocacia pgTAP', 'logo_url', null,
      'primary_color', '#0A0B0C', 'secondary_color', '#D0E0F0'),
    'modules', jsonb_build_array('contracts', 'customers', 'dashboard'),
    'support', jsonb_build_object('email', 'contato@gf204.test', 'whatsapp', '5511988887777')
  ),
  'ligado: só o recorte público, host normalizado'
);
select is(
  gestor.get_tenant_runtime('app.gf204-adv.test:8443') ->> 'tenant_slug',
  'gf204-adv', 'porta no host é ignorada'
);
select ok(
  gestor.get_tenant_runtime('app.gf204-adv.test')::text !~* '(socio@|12345678|0190|ADVOCACIA PGTAP SOCIEDADE|organization|registry|98204000)',
  'nenhum dado interno, legal ou do dono no runtime'
);
select is(pg_temp.visible('select 1 from gestor.tenant_domains'), 0, 'anon não lê tenant_domains');
select is(pg_temp.visible('select 1 from gestor.tenant_branding'), 0, 'anon não lê tenant_branding');
select is(pg_temp.visible('select 1 from gestor.platform_tenants'), 0, 'anon não lê platform_tenants');
reset role;

-- Módulo desligado no registro (C-Level) some do runtime.
update private.eva_product_tenant_modules m set enabled = false
from gestor.organizations o
where o.slug = 'gf204-adv' and m.tenant_id = o.registry_tenant_id and m.module_code = 'contracts';
set local role anon;
select is(
  gestor.get_tenant_runtime('app.gf204-adv.test') -> 'modules',
  jsonb_build_array('customers', 'dashboard'), 'módulo desligado no registro sai do runtime'
);
reset role;

-- Domínio desativado e cliente desligado voltam a null.
update gestor.tenant_domains set verification_status = 'DISABLED' where hostname = 'app.gf204-adv.test';
set local role anon;
select is(gestor.get_tenant_runtime('app.gf204-adv.test'), null::jsonb, 'domínio desativado: null');
reset role;
update gestor.tenant_domains set verification_status = 'PENDING' where hostname = 'app.gf204-adv.test';
set local role authenticated;
set local request.jwt.claims to '{"sub":"98204000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select lives_ok($$select gestor.platform_set_tenant_enabled(pg_temp.tid(), false, 'Pausa')$$, 'admin desliga');
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select is(gestor.get_tenant_runtime('app.gf204-adv.test'), null::jsonb, 'cliente desligado de novo: null');
reset role;

select * from finish();
rollback;
