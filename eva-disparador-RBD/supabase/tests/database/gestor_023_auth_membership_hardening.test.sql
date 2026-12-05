-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/023_auth_membership_hardening.test.sql
-- Frente 30 (202610170023): vínculo a tenant e papel só por fonte controlada
-- pelo servidor (convite ou app_metadata). user_metadata nunca concede acesso.
-- Roda como postgres; o JWT é simulado por request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(42);

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select has_table('gestor', 'organization_invitations', 'tabela de convites existe');
select ok((select relrowsecurity from pg_class where oid = 'gestor.organization_invitations'::regclass), 'convites com RLS');
select ok(
  not exists (
    select 1 from pg_trigger
    where tgrelid = 'auth.users'::regclass and tgname = 'on_auth_user_created_yatta_tenant'
  ),
  'gatilho antigo (user_metadata -> vínculo) removido'
);
select hasnt_trigger('auth', 'users', 'yatta_auth_user_10_profile', '[gestor] sem gatilho de perfil para todo usuário da EVA');
select has_trigger('auth', 'users', 'gestor_auth_user_membership', 'gatilho de vínculo existe');
select ok(
  not exists (
    select 1 from pg_trigger t
    where t.tgrelid = 'auth.users'::regclass
      and not t.tgisinternal
      and t.tgfoid = 'gestor_private.handle_auth_user_membership()'::regprocedure
      and exists (
        select 1 from unnest(t.tgattr::int2[]) a(attnum)
        join pg_attribute pa on pa.attrelid = t.tgrelid and pa.attnum = a.attnum
        where pa.attname = 'raw_user_meta_data'
      )
  ),
  'gatilho de vínculo não dispara por raw_user_meta_data'
);
select ok(
  not has_table_privilege('authenticated', 'gestor.organization_invitations', 'insert')
  and not has_table_privilege('authenticated', 'gestor.organization_invitations', 'update')
  and not has_table_privilege('authenticated', 'gestor.organization_invitations', 'delete')
  and not has_table_privilege('anon', 'gestor.organization_invitations', 'select'),
  'convites só são escritos pelos comandos'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_create_organization_invitation(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.grant_organization_role(uuid,uuid,uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.consume_organization_invitations(uuid)', 'execute'),
  'anon não convida; concessão interna fora do alcance do cliente'
);
select ok(
  not has_table_privilege('authenticated', 'auth.users', 'update')
  and not has_table_privilege('anon', 'auth.users', 'update'),
  'cliente não escreve auth.users (app_metadata só pelo service_role)'
);

-- ---------------------------------------------------------------------------
-- Fixtures: dois tenants com papéis OWNER (admin.full) e SELLER
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('23000000-0000-4000-8000-00000000000a', 'Tenant A 023', 'A 023', 'pgtap-023-a', 'UTC'),
  ('23000000-0000-4000-8000-00000000000b', 'Tenant B 023', 'B 023', 'pgtap-023-b', 'UTC');
insert into gestor.platform_tenants (organization_id, slug, status) values
  ('23000000-0000-4000-8000-00000000000a', 'pgtap-023-a', 'ACTIVE'),
  ('23000000-0000-4000-8000-00000000000b', 'pgtap-023-b', 'ACTIVE');
insert into gestor.units (id, organization_id, name, code) values
  ('23000000-0000-4000-8000-0000000000a9', '23000000-0000-4000-8000-00000000000a', 'Matriz A', 'MATRIZ');
insert into gestor.roles (id, organization_id, code, name) values
  ('23000000-0000-4000-8000-0000000000a1', '23000000-0000-4000-8000-00000000000a', 'OWNER', 'Proprietário'),
  ('23000000-0000-4000-8000-0000000000a2', '23000000-0000-4000-8000-00000000000a', 'SELLER', 'Vendedor'),
  ('23000000-0000-4000-8000-0000000000b1', '23000000-0000-4000-8000-00000000000b', 'OWNER', 'Proprietário');
insert into gestor.permissions (code, description) values ('admin.full', 'Acesso administrativo integral')
on conflict (code) do nothing;
insert into gestor.role_permissions (role_id, permission_id)
select r.id, p.id from gestor.roles r, gestor.permissions p
where r.id in ('23000000-0000-4000-8000-0000000000a1', '23000000-0000-4000-8000-0000000000b1')
  and p.code = 'admin.full';

-- Admin e vendedor do tenant A (vínculo gravado direto, como no provisionamento).
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('23000000-0000-4000-8000-000000000101', 'admin-a@pgtap023.test', '{"full_name":"Admin A"}', now()),
  ('23000000-0000-4000-8000-000000000102', 'vendedor-a@pgtap023.test', '{"full_name":"Vendedor A"}', now());
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
insert into gestor.organization_memberships (id, organization_id, profile_id, status) values
  ('23000000-0000-4000-8000-000000000111', '23000000-0000-4000-8000-00000000000a', '23000000-0000-4000-8000-000000000101', 'ACTIVE'),
  ('23000000-0000-4000-8000-000000000112', '23000000-0000-4000-8000-00000000000a', '23000000-0000-4000-8000-000000000102', 'ACTIVE');
insert into gestor.membership_roles (membership_id, role_id) values
  ('23000000-0000-4000-8000-000000000111', '23000000-0000-4000-8000-0000000000a1'),
  ('23000000-0000-4000-8000-000000000112', '23000000-0000-4000-8000-0000000000a2');

create or replace function pg_temp.members(target_user uuid) returns integer language sql as $$
  select count(*)::integer from gestor.organization_memberships where profile_id = target_user $$;
create or replace function pg_temp.roles_of(target_user uuid, target_org uuid) returns text language sql as $$
  select coalesce(string_agg(r.code::text, ',' order by r.code), '')
  from gestor.organization_memberships m
  join gestor.membership_roles mr on mr.membership_id = m.id
  join gestor.roles r on r.id = mr.role_id
  where m.profile_id = target_user and m.organization_id = target_org $$;

-- ---------------------------------------------------------------------------
-- user_metadata não concede vínculo (insert nem update)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values (
  '23000000-0000-4000-8000-000000000201', 'atacante@pgtap023.test',
  '{"full_name":"Atacante","gestor_tenant_slug":"pgtap-023-a","requested_role":"OWNER"}', now()
);
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
select is(pg_temp.members('23000000-0000-4000-8000-000000000201'), 0,
  'signUp com tenant_slug/requested_role no user_metadata não cria vínculo');
select is((select full_name from gestor.profiles where id = '23000000-0000-4000-8000-000000000201'), 'Atacante',
  'perfil continua sendo criado a partir do user_metadata');

update auth.users
set raw_user_meta_data = '{"full_name":"Atacante 2","gestor_tenant_slug":"pgtap-023-b","requested_role":"ADMIN"}'
where id = '23000000-0000-4000-8000-000000000201';
select is(pg_temp.members('23000000-0000-4000-8000-000000000201'), 0,
  'updateUser({data: tenant_slug/requested_role}) não cria vínculo');
select is((select full_name from gestor.profiles where id = '23000000-0000-4000-8000-000000000201'), 'Atacante',
  '[gestor] user_metadata não altera o perfil do GestorFlow');

-- Sem papel no user_metadata também não há papel padrão ADMIN.
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values (
  '23000000-0000-4000-8000-000000000202', 'sem-papel@pgtap023.test', '{"gestor_tenant_slug":"pgtap-023-a"}', now()
);
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
select is(pg_temp.members('23000000-0000-4000-8000-000000000202'), 0,
  'tenant_slug sem papel não gera vínculo com papel padrão');

-- ---------------------------------------------------------------------------
-- Comando de convite: permissão
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"23000000-0000-4000-8000-000000000102","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_create_organization_invitation('{"organizationId":"23000000-0000-4000-8000-00000000000a","email":"x@pgtap023.test","roleCode":"OWNER"}')$$,
  '42501', null, 'vendedor (sem admin.full) não convida'
);

set local request.jwt.claims to '{"sub":"23000000-0000-4000-8000-000000000101","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_create_organization_invitation('{"organizationId":"23000000-0000-4000-8000-00000000000b","email":"x@pgtap023.test","roleCode":"OWNER"}')$$,
  '42501', null, 'admin do tenant A não convida para o tenant B'
);
select throws_ok(
  $$select gestor.command_create_organization_invitation('{"tenantSlug":"pgtap-023-a","email":"x@pgtap023.test"}')$$,
  '22023', null, 'convite exige papel explícito'
);
select throws_ok(
  $$select gestor.command_create_organization_invitation('{"tenantSlug":"pgtap-023-a","email":"x@pgtap023.test","roleCode":"ADMIN"}')$$,
  'P0002', null, 'papel inexistente no tenant é recusado'
);
select is(
  (gestor.command_create_organization_invitation(
    '{"tenantSlug":"pgtap-023-a","email":"Novo@PGTAP023.test","roleCode":"SELLER"}'
  ))->>'accepted',
  'false',
  'admin do tenant cria convite para e-mail ainda sem conta'
);
select is(
  (select created_by from gestor.organization_invitations where email = 'novo@pgtap023.test'),
  '23000000-0000-4000-8000-000000000101'::uuid,
  'convite registra quem convidou'
);
set local request.jwt.claims to '';

-- ---------------------------------------------------------------------------
-- Convite válido cria vínculo com o papel do convite, só com e-mail confirmado
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data) values (
  '23000000-0000-4000-8000-000000000301', 'novo@pgtap023.test',
  '{"full_name":"Novo","gestor_tenant_slug":"pgtap-023-b","requested_role":"OWNER"}'
);
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
select is(pg_temp.members('23000000-0000-4000-8000-000000000301'), 0,
  'e-mail não confirmado não consome o convite');

update auth.users set email_confirmed_at = now() where id = '23000000-0000-4000-8000-000000000301';
select is(pg_temp.roles_of('23000000-0000-4000-8000-000000000301', '23000000-0000-4000-8000-00000000000a'), 'SELLER',
  'confirmação do e-mail consome o convite com o papel do convite (não o do user_metadata)');
select is(pg_temp.members('23000000-0000-4000-8000-000000000301'), 1,
  'nenhum vínculo no tenant pedido pelo user_metadata');
select is(
  (select default_unit_id from gestor.organization_memberships where profile_id = '23000000-0000-4000-8000-000000000301'),
  '23000000-0000-4000-8000-0000000000a9'::uuid,
  'vínculo recebe a unidade ativa do tenant'
);
select is(
  (select accepted_by from gestor.organization_invitations where email = 'novo@pgtap023.test'),
  '23000000-0000-4000-8000-000000000301'::uuid,
  'convite marcado como usado por esse usuário'
);
select is(gestor_private.consume_organization_invitations('23000000-0000-4000-8000-000000000301'), 0,
  'convite é de uso único');

-- ---------------------------------------------------------------------------
-- Convites inválidos: expirado, já usado, revogado, de outro e-mail
-- ---------------------------------------------------------------------------
insert into gestor.organization_invitations (organization_id, email, role_id, expires_at, accepted_at, accepted_by, revoked_at) values
  ('23000000-0000-4000-8000-00000000000a', 'expirado@pgtap023.test', '23000000-0000-4000-8000-0000000000a1', now() - interval '1 minute', null, null, null),
  ('23000000-0000-4000-8000-00000000000a', 'usado@pgtap023.test', '23000000-0000-4000-8000-0000000000a1', now() + interval '1 day', now(), '23000000-0000-4000-8000-000000000101', null),
  ('23000000-0000-4000-8000-00000000000a', 'revogado@pgtap023.test', '23000000-0000-4000-8000-0000000000a1', now() + interval '1 day', null, null, now()),
  ('23000000-0000-4000-8000-00000000000a', 'convidado@pgtap023.test', '23000000-0000-4000-8000-0000000000a1', now() + interval '1 day', null, null, null);

insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('23000000-0000-4000-8000-000000000401', 'expirado@pgtap023.test', '{}', now()),
  ('23000000-0000-4000-8000-000000000402', 'usado@pgtap023.test', '{}', now()),
  ('23000000-0000-4000-8000-000000000403', 'revogado@pgtap023.test', '{}', now()),
  ('23000000-0000-4000-8000-000000000404', 'outro@pgtap023.test', '{}', now());
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;

select is(pg_temp.members('23000000-0000-4000-8000-000000000401'), 0, 'convite expirado não funciona');
select is(pg_temp.members('23000000-0000-4000-8000-000000000402'), 0, 'convite já usado não funciona');
select is(pg_temp.members('23000000-0000-4000-8000-000000000403'), 0, 'convite revogado não funciona');
select is(pg_temp.members('23000000-0000-4000-8000-000000000404'), 0, 'convite de outro e-mail não funciona');
select ok(
  (select accepted_at is null from gestor.organization_invitations where email = 'convidado@pgtap023.test'),
  'convite de outro e-mail segue pendente'
);

-- ---------------------------------------------------------------------------
-- Usuário já existente: confirmado consome na hora; não confirmado espera;
-- vínculo suspenso não é reativado
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('23000000-0000-4000-8000-000000000501', 'existente@pgtap023.test', '{}', now()),
  ('23000000-0000-4000-8000-000000000502', 'pendente@pgtap023.test', '{}', null),
  ('23000000-0000-4000-8000-000000000503', 'suspenso@pgtap023.test', '{}', now());
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
insert into gestor.organization_memberships (organization_id, profile_id, status) values
  ('23000000-0000-4000-8000-00000000000a', '23000000-0000-4000-8000-000000000503', 'SUSPENDED');

set local request.jwt.claims to '{"sub":"23000000-0000-4000-8000-000000000101","role":"authenticated"}';
select is(
  (gestor.command_create_organization_invitation(
    '{"organizationId":"23000000-0000-4000-8000-00000000000a","email":"existente@pgtap023.test","roleCode":"SELLER"}'
  ))->>'accepted',
  'true',
  'convite para usuário confirmado já existente é consumido na hora'
);
select is(
  (gestor.command_create_organization_invitation(
    '{"organizationId":"23000000-0000-4000-8000-00000000000a","email":"pendente@pgtap023.test","roleCode":"SELLER"}'
  ))->>'accepted',
  'false',
  'usuário existente sem e-mail confirmado não recebe vínculo'
);
select is(
  (gestor.command_create_organization_invitation(
    '{"organizationId":"23000000-0000-4000-8000-00000000000a","email":"suspenso@pgtap023.test","roleCode":"OWNER"}'
  ))->>'accepted',
  'true',
  'convite para usuário com vínculo suspenso é consumido'
);
set local request.jwt.claims to '';

select is(pg_temp.roles_of('23000000-0000-4000-8000-000000000501', '23000000-0000-4000-8000-00000000000a'), 'SELLER',
  'usuário existente recebe o papel do convite');
select is(pg_temp.members('23000000-0000-4000-8000-000000000502'), 0, 'usuário pendente segue sem vínculo');
select is(
  (select status from gestor.organization_memberships where profile_id = '23000000-0000-4000-8000-000000000503'),
  'SUSPENDED',
  'convite não reativa vínculo suspenso'
);

-- ---------------------------------------------------------------------------
-- app_metadata (escrito só pelo service_role)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data, email_confirmed_at) values
  ('23000000-0000-4000-8000-000000000601', 'operador@pgtap023.test', '{"full_name":"Operador"}',
   '{"provider":"email","gestor_tenant_slug":"pgtap-023-a","gestor_tenant_role":"OWNER"}', now()),
  ('23000000-0000-4000-8000-000000000602', 'sem-role-app@pgtap023.test', '{}',
   '{"provider":"email","gestor_tenant_slug":"pgtap-023-a"}', now());
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
select is(pg_temp.roles_of('23000000-0000-4000-8000-000000000601', '23000000-0000-4000-8000-00000000000a'), 'OWNER',
  'app_metadata do service_role na criação concede o papel indicado');
select is(pg_temp.members('23000000-0000-4000-8000-000000000602'), 0,
  'app_metadata sem tenant_role não concede papel padrão');

update auth.users
set raw_app_meta_data = coalesce(raw_app_meta_data, '{}'::jsonb) || '{"gestor_tenant_slug":"pgtap-023-b","gestor_tenant_role":"OWNER"}'
where id = '23000000-0000-4000-8000-000000000201';
select is(pg_temp.roles_of('23000000-0000-4000-8000-000000000201', '23000000-0000-4000-8000-00000000000b'), 'OWNER',
  'app_metadata atualizado pelo service_role concede vínculo a usuário existente');

set local request.jwt.claims to '{"role":"service_role"}';
select is(
  (gestor.command_create_organization_invitation(
    '{"tenantSlug":"pgtap-023-b","email":"admin-b@pgtap023.test","roleCode":"OWNER","expiresInDays":3}'
  ))->>'accepted',
  'false',
  'service_role cria convite do admin inicial'
);
set local request.jwt.claims to '';
select is(
  (select created_via from gestor.organization_invitations where email = 'admin-b@pgtap023.test'),
  'SERVICE',
  'convite do backend fica marcado como SERVICE'
);

select * from finish();
rollback;
