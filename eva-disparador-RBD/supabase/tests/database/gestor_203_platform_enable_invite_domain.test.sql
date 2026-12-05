-- Provisionamento self-service: ligar/desligar, reenvio do convite OWNER expirado (caso do
-- Celomar, expirado em 25/10) e domínios. Cada mudança fica no histórico do registro e na
-- auditoria do gestor. Dados fictícios. Roda como postgres; papel e JWT simulados.
begin;
set local timezone to 'UTC';
select plan(20);

insert into public.crm_empresas (id, name, slug, active) values
  ('98203000-0000-4000-8000-0000000000e1', 'Operadora pgTAP 203', 'pgtap-gf203-operadora', true);
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98203000-0000-4000-8000-0000000000a1', 'admin@pgtapgf203.test', '{"full_name":"Admin"}', now());
insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('98203000-0000-4000-8000-0000000000a1', 'Admin', 'ACTIVE', false);
insert into gestor.platform_members (profile_id, role, status) values
  ('98203000-0000-4000-8000-0000000000a1', 'PLATFORM_ADMIN', 'ACTIVE');

create or replace function pg_temp.payload(p_slug text, p_host text) returns jsonb language sql as $$
  select jsonb_build_object(
    'vertical', 'luto', 'slug', p_slug, 'displayName', 'Cliente ' || p_slug,
    'reason', 'pgTAP 203', 'operatorEmpresaId', '98203000-0000-4000-8000-0000000000e1',
    'legal', jsonb_build_object('legalName', 'CLIENTE LTDA'),
    'domains', jsonb_build_array(jsonb_build_object('hostname', p_host, 'kind', 'APP')),
    'owner', jsonb_build_object('email', 'dono@' || p_slug || '.test'));
$$;
create or replace function pg_temp.tid(p_slug text) returns uuid language sql as $$
  select id from gestor.platform_tenants where slug = p_slug;
$$;
grant execute on function pg_temp.payload(text, text) to authenticated;
grant execute on function pg_temp.tid(text) to authenticated;

set local role authenticated;
set local request.jwt.claims to '{"sub":"98203000-0000-4000-8000-0000000000a1","role":"authenticated"}';
select lives_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf203-a', 'gestao.gf203-a.test'))$$,
  'cliente A provisionado');
select lives_ok($$select gestor.platform_provision_tenant(pg_temp.payload('gf203-b', 'gestao.gf203-b.test'))$$,
  'cliente B provisionado');

-- Liga/desliga.
select throws_ok($$select gestor.platform_set_tenant_enabled(pg_temp.tid('gf203-a'), true, '')$$,
  '22023', null, 'ligar exige motivo');
select is(
  gestor.platform_set_tenant_enabled(pg_temp.tid('gf203-a'), true, 'Contrato assinado') ->> 'enabled',
  'true', 'admin liga o cliente A'
);
select is(
  gestor.platform_set_tenant_enabled(pg_temp.tid('gf203-a'), true, 'Repetido') ->> 'enabled',
  'true', 'ligar de novo não muda nada'
);
reset role;
select is(
  (select r.enabled from private.eva_product_tenants r join gestor.organizations o on o.registry_tenant_id = r.id
   where o.slug = 'gf203-b'),
  false, 'ligar A não liga B'
);
select is(
  (select count(*)::integer from private.eva_product_tenant_events e
   join gestor.organizations o on o.registry_tenant_id = e.tenant_id
   where o.slug = 'gf203-a' and e.event_type = 'tenant.switched_on' and e.actor_role = 'platform_admin'),
  1, 'um evento de ligar no histórico'
);
select is(
  (select count(*)::integer from gestor.audit_logs a join gestor.organizations o on o.id = a.organization_id
   where o.slug = 'gf203-a' and a.operation = 'STATE_TRANSITION' and a.source = 'PLATFORM_ADMIN'),
  1, 'liga auditado no gestor'
);

-- Instância encerrada não liga.
update private.eva_product_tenants r set status = 'closed', enabled = false
from gestor.organizations o where o.registry_tenant_id = r.id and o.slug = 'gf203-b';
set local role authenticated;
select throws_ok($$select gestor.platform_set_tenant_enabled(pg_temp.tid('gf203-b'), true, 'Tentativa')$$,
  '55000', null, 'instância encerrada não liga');

-- Convite expirado (como o do Celomar): reenvio sem e-mail usa o do último convite.
reset role;
update gestor.organization_invitations i set expires_at = timezone('utc', now()) - interval '9 days'
from gestor.organizations o where o.id = i.organization_id and o.slug = 'gf203-a';
set local role authenticated;
select is(
  (select t ->> 'ownerInvite' from jsonb_array_elements(gestor.platform_list_tenants()) t
   where t ->> 'slug' = 'gf203-a')::jsonb ->> 'state',
  'EXPIRED', 'lista mostra o convite expirado'
);
select is(
  gestor.platform_resend_owner_invite(pg_temp.tid('gf203-a')) ->> 'email',
  'dono@gf203-a.test', 'reenvio usa o e-mail do último convite'
);
reset role;
select is(
  (select count(*)::integer from gestor.organization_invitations i join gestor.organizations o on o.id = i.organization_id
   where o.slug = 'gf203-a' and i.revoked_at is null and i.accepted_at is null and i.expires_at > now()),
  1, 'um convite válido; o expirado foi revogado'
);

-- E-mail livre não vira OWNER na hora, mesmo de usuário já confirmado; com OWNER ativo, recusa.
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('98203000-0000-4000-8000-0000000000a2', 'outro@pgtapgf203.test', '{"full_name":"Outro"}', now());
set local role authenticated;
select is(
  gestor.platform_resend_owner_invite(pg_temp.tid('gf203-b'), 'outro@pgtapgf203.test') ->> 'accepted',
  'false', 'e-mail novo fica pendente, sem consumir o convite'
);
reset role;
select is(
  (select count(*)::integer from gestor.organization_memberships m
   join gestor.organizations o on o.id = m.organization_id
   where o.slug = 'gf203-b' and m.profile_id = '98203000-0000-4000-8000-0000000000a2'),
  0, 'reenvio não cria vínculo'
);
insert into gestor.organization_memberships (id, organization_id, profile_id)
select '98203000-0000-4000-8000-0000000000b1', o.id, '98203000-0000-4000-8000-0000000000a1'
from gestor.organizations o where o.slug = 'gf203-b';
insert into gestor.membership_roles (membership_id, role_id)
select '98203000-0000-4000-8000-0000000000b1', r.id
from gestor.roles r join gestor.organizations o on o.id = r.organization_id
where o.slug = 'gf203-b' and r.code = 'OWNER';
set local role authenticated;
select throws_ok(
  $$select gestor.platform_resend_owner_invite(pg_temp.tid('gf203-b'), 'terceiro@pgtapgf203.test')$$,
  '55000', 'organization already has an active owner', 'com OWNER ativo o reenvio é recusado'
);
reset role;

-- Domínios.
set local role authenticated;
select lives_ok($$select gestor.platform_set_tenant_domain(pg_temp.tid('gf203-a'), 'Portal.GF203-A.test', 'PORTAL', true, false)$$,
  'inclui domínio do portal');
select throws_ok($$select gestor.platform_set_tenant_domain(pg_temp.tid('gf203-a'), 'gestao.gf203-b.test', 'APP', true, false)$$,
  '23505', null, 'domínio de outro cliente é recusado');
select throws_ok($$select gestor.platform_set_tenant_domain(pg_temp.tid('gf203-a'), 'nao é host', 'APP', true, false)$$,
  '22023', null, 'hostname inválido é recusado');
select lives_ok($$select gestor.platform_set_tenant_domain(pg_temp.tid('gf203-a'), 'gestao.gf203-a.test', 'APP', true, true)$$,
  'remove domínio');
reset role;
select is(
  (select array_agg(d.hostname::text || ':' || d.domain_type order by d.hostname::text) from gestor.tenant_domains d
   join gestor.platform_tenants t on t.id = d.tenant_id where t.slug = 'gf203-a'),
  array['portal.gf203-a.test:PORTAL'], 'domínios do A após incluir e remover'
);

select * from finish();
rollback;
