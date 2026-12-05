-- Provisionamento self-service: criação pelo admin da plataforma a partir do template.
-- Prova que o cliente nasce desligado, com marca, módulos (subconjunto do template),
-- domínio, dados legais só em hash + 4 dígitos, convite OWNER e auditoria; e que slug ou
-- domínio repetido, vertical desconhecida e módulo fora do template são recusados.
-- Dados fictícios. Roda como postgres; papel e JWT simulados.
begin;
set local timezone to 'UTC';
select plan(24);

insert into public.crm_empresas (id, name, slug, active) values
  ('98202000-0000-4000-8000-0000000000e1', 'Operadora pgTAP 202', 'pgtap-gf202-operadora', true);
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98202000-0000-4000-8000-0000000000a1', 'admin@pgtapgf202.test', '{"full_name":"Admin"}', now()),
  ('98202000-0000-4000-8000-0000000000b1', 'dono.existente@pgtapgf202.test', '{"full_name":"Dono"}', now());
insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('98202000-0000-4000-8000-0000000000a1', 'Admin', 'ACTIVE', false);
insert into gestor.platform_members (profile_id, role, status) values
  ('98202000-0000-4000-8000-0000000000a1', 'PLATFORM_OWNER', 'ACTIVE');

create or replace function pg_temp.payload(p_slug text, p_host text, p_vertical text default 'patrimonio')
returns jsonb language sql as $$
  select jsonb_build_object(
    'vertical', p_vertical, 'slug', p_slug, 'displayName', 'Acme ' || p_slug,
    'reason', 'pgTAP 202', 'operatorEmpresaId', '98202000-0000-4000-8000-0000000000e1',
    'legal', jsonb_build_object('legalName', 'ACME LTDA', 'taxId', '12.345.678/0001-90'),
    'brand', jsonb_build_object('name', 'Acme Gestão', 'logoUrl', 'https://cdn.acme.test/logo.png',
      'primaryColor', '#112233', 'secondaryColor', '#445566'),
    'support', jsonb_build_object('email', 'Suporte@Acme.test', 'whatsapp', '+55 (11) 99999-0000'),
    'modules', jsonb_build_array('dashboard', 'customers', 'billing'),
    'domains', jsonb_build_array(jsonb_build_object('hostname', p_host, 'kind', 'APP')),
    'owner', jsonb_build_object('email', 'Dono@Acme.test', 'expiresInDays', 5));
$$;
grant execute on function pg_temp.payload(text, text, text) to authenticated;

set local role authenticated;
set local request.jwt.claims to '{"sub":"98202000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select is(
  (gestor.platform_provision_tenant(pg_temp.payload('gf202-acme', 'gestao.gf202-acme.test')
    || jsonb_build_object('idempotencyKey', 'gf202-acme-1'))) ->> 'enabled',
  'false',
  'provisiona e responde desligado'
);

-- Recusas (nada é sobrescrito).
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf202-acme', 'outro.gf202.test'))$$,
  '23505', null, 'slug repetido é recusado');
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf202-outro', 'gestao.gf202-acme.test'))$$,
  '23505', null, 'domínio de outro cliente é recusado');
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf202-x', 'x.gf202.test', 'padaria'))$$,
  '22023', null, 'vertical desconhecida é recusada');
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf202-y', 'y.gf202.test')
    || '{"modules":["telemedicine"]}'::jsonb)$$,
  '22023', null, 'módulo fora do template é recusado');
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('Slug Ruim', 'z.gf202.test'))$$,
  '22023', null, 'slug inválido é recusado');
select throws_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf202-w', 'w.gf202.test') - 'reason')$$,
  '22023', null, 'sem motivo é recusado');

-- Mesma chave de idempotência devolve o resultado anterior.
select is(
  (gestor.platform_provision_tenant(pg_temp.payload('gf202-acme', 'gestao.gf202-acme.test')
    || jsonb_build_object('idempotencyKey', 'gf202-acme-1'))) ->> 'replayed',
  'true',
  'repetição com a mesma chave não cria de novo'
);

-- Convite para quem já tem conta confirmada é consumido na hora.
select is(
  (gestor.platform_provision_tenant(pg_temp.payload('gf202-luto', 'gestao.gf202-luto.test', 'luto')
    - 'modules' || jsonb_build_object('owner', jsonb_build_object('email', 'dono.existente@pgtapgf202.test')))
    #>> '{invitation,accepted}'),
  'true',
  'dono que já tem conta recebe o acesso na hora'
);
reset role;
set local request.jwt.claims to '';

create temp table t on commit drop as
select pt.id as tenant_id, pt.organization_id as org_id, o.registry_tenant_id as reg_id
from gestor.platform_tenants pt join gestor.organizations o on o.id = pt.organization_id
where pt.slug = 'gf202-acme';

select is((select enabled from private.eva_product_tenants where id = (select reg_id from t)), false,
  'instância nasce desligada');
select is((select status from private.eva_product_tenants where id = (select reg_id from t)), 'pilot',
  'instância nasce pilot');
select is((select p.code from private.eva_product_tenants r join public.eva_products p on p.id = r.product_id
           where r.id = (select reg_id from t)), 'GESTORFLOW', 'produto GESTORFLOW');
select is((select vertical_template_code from gestor.platform_tenants where id = (select tenant_id from t)),
  'ASSET_RECEIVABLES_V1', 'template patrimonio aplicado');
select is(
  (select array_agg(module_code::text order by module_code::text) from gestor.tenant_module_entitlements
   where tenant_id = (select tenant_id from t) and enabled),
  array['billing', 'customers', 'dashboard'],
  'só os módulos escolhidos'
);
select is(
  (select row(b.product_name, b.logo_url, b.primary_color, b.secondary_color, b.support_email::text, b.support_whatsapp)::text
   from gestor.tenant_branding b where b.tenant_id = (select tenant_id from t)),
  row('Acme Gestão', 'https://cdn.acme.test/logo.png', '#112233', '#445566', 'suporte@acme.test', '+5511999990000')::text,
  'marca e suporte gravados'
);
select is(
  (select hostname::text from gestor.tenant_domains where tenant_id = (select tenant_id from t)),
  'gestao.gf202-acme.test', 'domínio no gestor'
);
select is(
  (select hostname from private.eva_product_tenant_domains where tenant_id = (select reg_id from t)),
  'gestao.gf202-acme.test', 'domínio espelhado no registro'
);
select is(
  (select tax_id_last4 from gestor.organizations where id = (select org_id from t)),
  '0190', 'documento só com 4 últimos dígitos'
);
select ok(
  (select tax_id_hash is not null and tax_id_hash !~ '12345678' from gestor.organizations where id = (select org_id from t)),
  'documento guardado em hash'
);
select is(
  (select count(*)::integer from gestor.organization_invitations i join gestor.roles r on r.id = i.role_id
   where i.organization_id = (select org_id from t) and r.code::text = 'OWNER' and i.email::text = 'dono@acme.test'
     and i.accepted_at is null and i.revoked_at is null and i.expires_at > now() + interval '4 days'),
  1, 'convite OWNER pendente por 5 dias'
);
select ok(
  not exists (select 1 from gestor.scheduled_jobs where organization_id = (select org_id from t) and enabled),
  'nenhuma rotina ligada'
);
select is(
  (select count(*)::integer from gestor.audit_logs where organization_id = (select org_id from t)
     and source = 'PLATFORM_ADMIN' and metadata ->> 'action' = 'platform.provision_tenant'
     and actor_profile_id = '98202000-0000-4000-8000-0000000000a1'),
  1, 'provisão auditada com o admin'
);
select is(
  (select actor_role || ':' || actor_user_id::text from private.eva_product_tenant_events
   where tenant_id = (select reg_id from t) and event_type = 'tenant.created'),
  'platform_admin:98202000-0000-4000-8000-0000000000a1', 'histórico do registro com o admin'
);
select is(
  (select count(*)::integer from gestor.tenant_provisioning_runs where idempotency_key = 'gf202-acme-1' and status = 'SUCCEEDED'),
  1, 'execução registrada uma vez'
);

select * from finish();
rollback;
