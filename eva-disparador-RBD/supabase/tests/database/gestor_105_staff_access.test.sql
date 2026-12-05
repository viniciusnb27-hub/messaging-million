-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/105_staff_access.test.sql
-- Frente L34 (202610180050): acessos da equipe sobre os convites da 202610170023.
-- Admin convida; não-admin é barrado; convite de uma empresa não dá acesso a
-- outra; conta confirmada só entra com o próprio aceite; user_metadata não
-- muda nada; troca de papel, desligar e religar com travas (próprio acesso,
-- último admin) e auditoria.
-- Roda como postgres; o JWT é simulado por request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(78);

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------
select has_function('gestor', 'query_staff_access', array['jsonb'], 'consulta de acessos existe');
select has_function('gestor', 'query_can_manage_staff_access', array['jsonb'], 'consulta de permissão existe');
select has_function('gestor', 'command_change_staff_role', array['jsonb'], 'comando de troca de papel existe');
select has_function('gestor', 'command_set_staff_access_status', array['jsonb'], 'comando de desligar/religar existe');
select is_definer('gestor', 'command_change_staff_role', array['jsonb'], 'troca de papel é SECURITY DEFINER');
select is_definer('gestor', 'command_set_staff_access_status', array['jsonb'], 'desligar/religar é SECURITY DEFINER');
select ok(
  not has_function_privilege('anon', 'gestor.query_staff_access(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.query_can_manage_staff_access(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_change_staff_role(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_set_staff_access_status(jsonb)', 'execute'),
  'anon não executa nada de acessos'
);
select ok(
  has_function_privilege('authenticated', 'gestor.query_staff_access(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.command_change_staff_role(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.command_set_staff_access_status(jsonb)', 'execute'),
  'usuário logado chama os comandos (a permissão é conferida dentro)'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.staff_access_organization(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.role_has_admin(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.other_active_admins(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.can_manage_staff_access(uuid)', 'execute'),
  'auxiliares internos fora do alcance do cliente'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_invite_staff(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.query_my_staff_invitations()', 'execute')
  and not has_function_privilege('anon', 'gestor.command_accept_staff_invitation(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.command_invite_staff(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.query_my_staff_invitations()', 'execute')
  and has_function_privilege('authenticated', 'gestor.command_accept_staff_invitation(jsonb)', 'execute'),
  'convite e aceite: anon fora, usuário logado dentro (permissão conferida dentro)'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.command_create_organization_invitation(jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor.command_create_organization_invitation(jsonb)', 'execute'),
  'convite com aceite na hora (0023) fica só para o backend'
);
select ok(
  not exists (
    select 1 from pg_policies
    where schemaname = 'gestor' and tablename = 'organization_memberships' and cmd in ('UPDATE', 'ALL')
  ),
  'cliente não altera vínculo direto (sem política de escrita)'
);
select ok(
  not exists (
    select 1 from pg_policies
    where schemaname = 'gestor' and tablename = 'membership_roles' and cmd in ('INSERT', 'UPDATE', 'DELETE', 'ALL')
  ),
  'cliente não altera papéis direto (sem política de escrita)'
);

-- ---------------------------------------------------------------------------
-- Fixtures: empresa A (OWNER com admin.full, SELLER) e empresa B (OWNER)
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('10500000-0000-4000-8000-00000000000a', 'Empresa A 105', 'A 105', 'pgtap-105-a', 'UTC'),
  ('10500000-0000-4000-8000-00000000000b', 'Empresa B 105', 'B 105', 'pgtap-105-b', 'UTC');
insert into gestor.platform_tenants (organization_id, slug, status) values
  ('10500000-0000-4000-8000-00000000000a', 'pgtap-105-a', 'ACTIVE'),
  ('10500000-0000-4000-8000-00000000000b', 'pgtap-105-b', 'ACTIVE');
insert into gestor.roles (id, organization_id, code, name) values
  ('10500000-0000-4000-8000-0000000000a1', '10500000-0000-4000-8000-00000000000a', 'OWNER', 'Proprietário'),
  ('10500000-0000-4000-8000-0000000000a2', '10500000-0000-4000-8000-00000000000a', 'SELLER', 'Vendedor'),
  ('10500000-0000-4000-8000-0000000000b1', '10500000-0000-4000-8000-00000000000b', 'OWNER', 'Proprietário'),
  ('10500000-0000-4000-8000-0000000000b2', '10500000-0000-4000-8000-00000000000b', 'SELLER', 'Vendedor');
insert into gestor.permissions (code, description) values ('admin.full', 'Acesso administrativo integral')
on conflict (code) do nothing;
insert into gestor.role_permissions (role_id, permission_id)
select r.id, p.id from gestor.roles r, gestor.permissions p
where r.id in ('10500000-0000-4000-8000-0000000000a1', '10500000-0000-4000-8000-0000000000b1')
  and p.code = 'admin.full';

insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('10500000-0000-4000-8000-000000000101', 'admin-a@pgtap105.test', '{"full_name":"Admin A"}', now()),
  ('10500000-0000-4000-8000-000000000102', 'vendedor-a@pgtap105.test', '{"full_name":"Vendedor A"}', now()),
  ('10500000-0000-4000-8000-000000000103', 'admin-b@pgtap105.test', '{"full_name":"Admin B"}', now()),
  ('10500000-0000-4000-8000-000000000104', 'vendedor-b@pgtap105.test', '{"full_name":"Vendedor B"}', now());
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
insert into gestor.organization_memberships (id, organization_id, profile_id, status) values
  ('10500000-0000-4000-8000-000000000111', '10500000-0000-4000-8000-00000000000a', '10500000-0000-4000-8000-000000000101', 'ACTIVE'),
  ('10500000-0000-4000-8000-000000000112', '10500000-0000-4000-8000-00000000000a', '10500000-0000-4000-8000-000000000102', 'ACTIVE'),
  ('10500000-0000-4000-8000-000000000113', '10500000-0000-4000-8000-00000000000b', '10500000-0000-4000-8000-000000000103', 'ACTIVE'),
  ('10500000-0000-4000-8000-000000000114', '10500000-0000-4000-8000-00000000000b', '10500000-0000-4000-8000-000000000104', 'ACTIVE');
insert into gestor.membership_roles (membership_id, role_id) values
  ('10500000-0000-4000-8000-000000000111', '10500000-0000-4000-8000-0000000000a1'),
  ('10500000-0000-4000-8000-000000000112', '10500000-0000-4000-8000-0000000000a2'),
  ('10500000-0000-4000-8000-000000000113', '10500000-0000-4000-8000-0000000000b1'),
  ('10500000-0000-4000-8000-000000000114', '10500000-0000-4000-8000-0000000000b2');

create or replace function pg_temp.members(target_user uuid) returns integer language sql as $$
  select count(*)::integer from gestor.organization_memberships where profile_id = target_user $$;
create or replace function pg_temp.roles_of(target_user uuid, target_org uuid) returns text language sql as $$
  select coalesce(string_agg(r.code::text, ',' order by r.code), '')
  from gestor.organization_memberships m
  join gestor.membership_roles mr on mr.membership_id = m.id
  join gestor.roles r on r.id = mr.role_id
  where m.profile_id = target_user and m.organization_id = target_org $$;
create or replace function pg_temp.status_of(target_membership uuid) returns text language sql as $$
  select status from gestor.organization_memberships where id = target_membership $$;

-- ---------------------------------------------------------------------------
-- Quem pode gerenciar
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000101","role":"authenticated"}';
select ok(gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-a"}'), 'admin de A gerencia A');
select ok(not gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-b"}'), 'admin de A não gerencia B');
select ok(not gestor.query_can_manage_staff_access('{"tenantSlug":"nao-existe"}'), 'tenant inexistente responde false (sem erro)');
select ok(
  not gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-a","organizationId":"10500000-0000-4000-8000-00000000000b"}'),
  'slug e organização trocados não liberam nada'
);

set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000102","role":"authenticated"}';
select ok(not gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-a"}'), 'vendedor não gerencia acessos');
select throws_ok(
  $$select gestor.query_staff_access('{"tenantSlug":"pgtap-105-a"}')$$,
  '42501', null, 'vendedor não lista a equipe'
);

-- ---------------------------------------------------------------------------
-- Convite: admin convida; não-admin barrado
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select gestor.command_invite_staff('{"tenantSlug":"pgtap-105-a","email":"novo@pgtap105.test","roleCode":"OWNER"}')$$,
  '42501', null, 'vendedor não convida'
);

set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000101","role":"authenticated"}';
select is(
  (gestor.command_invite_staff(
    '{"tenantSlug":"pgtap-105-a","email":"novo@pgtap105.test","roleCode":"SELLER"}'
  ))->>'roleCode',
  'SELLER',
  'admin de A convida funcionário com papel'
);
select is(
  jsonb_array_length((gestor.query_staff_access('{"tenantSlug":"pgtap-105-a"}'))->'invitations'),
  1,
  'convite pendente aparece na lista da empresa A'
);
select is(
  (gestor.query_staff_access('{"tenantSlug":"pgtap-105-a"}'))->'invitations'->0->>'roleCode',
  'SELLER',
  'lista mostra o papel do convite'
);
select is(
  jsonb_array_length((gestor.query_staff_access('{"tenantSlug":"pgtap-105-a"}'))->'members'),
  2,
  'lista traz só os membros da empresa A'
);
select ok(
  not ((gestor.query_staff_access('{"tenantSlug":"pgtap-105-a"}'))::text like '%pgtap105.test%admin-b%')
  and not ((gestor.query_staff_access('{"tenantSlug":"pgtap-105-a"}'))::text like '%admin-b@pgtap105.test%'),
  'lista da empresa A não mostra ninguém da empresa B'
);
select throws_ok(
  $$select gestor.query_staff_access('{"tenantSlug":"pgtap-105-b"}')$$,
  '42501', null, 'admin de A não lista a empresa B'
);
select throws_ok(
  $$select gestor.command_invite_staff('{"tenantSlug":"pgtap-105-b","email":"x@pgtap105.test","roleCode":"OWNER"}')$$,
  '42501', null, 'admin de A não convida para a empresa B'
);
set local request.jwt.claims to '';

-- ---------------------------------------------------------------------------
-- Convite de uma empresa não dá acesso a outra; user_metadata não muda nada
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, raw_user_meta_data) values (
  '10500000-0000-4000-8000-000000000201', 'novo@pgtap105.test',
  '{"full_name":"Novo","tenant_slug":"pgtap-105-b","requested_role":"OWNER","tenant_role":"OWNER"}'
);
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
update auth.users set email_confirmed_at = now() where id = '10500000-0000-4000-8000-000000000201';
select is(pg_temp.roles_of('10500000-0000-4000-8000-000000000201', '10500000-0000-4000-8000-00000000000a'), 'SELLER',
  'convite de A vira vínculo SELLER em A');
select is(pg_temp.members('10500000-0000-4000-8000-000000000201'), 1, 'convite de A não cria vínculo em B');

set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000201","role":"authenticated"}';
select ok(not gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-b"}'), 'convidado de A não gerencia B');
select ok(not gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-a"}'), 'convidado SELLER não gerencia A');
select ok(not gestor_private.is_active_member('10500000-0000-4000-8000-00000000000b'), 'convidado de A não é membro de B');
set local request.jwt.claims to '';

-- O próprio usuário reescreve o user_metadata (updateUser({ data })).
update auth.users
set raw_user_meta_data = '{"full_name":"Novo 2","tenant_slug":"pgtap-105-b","requested_role":"OWNER","tenant_role":"OWNER","roles":["OWNER"]}'
where id = '10500000-0000-4000-8000-000000000201';
select is(pg_temp.members('10500000-0000-4000-8000-000000000201'), 1, 'user_metadata alterado não cria vínculo novo');
select is(pg_temp.roles_of('10500000-0000-4000-8000-000000000201', '10500000-0000-4000-8000-00000000000a'), 'SELLER',
  'user_metadata alterado não muda o papel');
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000201","role":"authenticated"}';
select ok(not gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-a"}'),
  'user_metadata alterado não dá admin.full');
select throws_ok(
  $$select gestor.command_change_staff_role('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000112","roleCode":"OWNER"}')$$,
  '42501', null, 'não-admin não troca papel'
);
select throws_ok(
  $$select gestor.command_set_staff_access_status('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000112","status":"SUSPENDED"}')$$,
  '42501', null, 'não-admin não desliga ninguém'
);
set local request.jwt.claims to '';

-- ---------------------------------------------------------------------------
-- Troca de papel
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000101","role":"authenticated"}';
select is(
  (gestor.command_change_staff_role(
    '{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000112","roleCode":"OWNER","reason":"promoção"}'
  ))->>'roleCode',
  'OWNER',
  'admin troca o papel do vendedor'
);
select is(pg_temp.roles_of('10500000-0000-4000-8000-000000000102', '10500000-0000-4000-8000-00000000000a'), 'OWNER',
  'papel antigo é substituído (sem acumular)');
select ok(
  exists (
    select 1 from gestor.audit_logs
    where table_name = 'organization_memberships'
      and record_id = '10500000-0000-4000-8000-000000000112'
      and metadata->>'action' = 'STAFF_ROLE_CHANGED'
      and actor_profile_id = '10500000-0000-4000-8000-000000000101'
  ),
  'troca de papel fica na auditoria com quem fez'
);
select throws_ok(
  $$select gestor.command_change_staff_role('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000111","roleCode":"SELLER"}')$$,
  '55000', 'staff_access:self_change', 'admin não troca o próprio papel'
);
select throws_ok(
  $$select gestor.command_change_staff_role('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000114","roleCode":"OWNER"}')$$,
  'P0002', null, 'vínculo de outra empresa não é encontrado'
);
select throws_ok(
  $$select gestor.command_change_staff_role('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000112","roleCode":"ADMIN"}')$$,
  'P0002', null, 'papel inexistente na empresa é recusado'
);
select throws_ok(
  $$select gestor.command_change_staff_role('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000201","roleCode":"OWNER"}')$$,
  'P0002', null, 'id que não é vínculo da empresa é recusado'
);
-- Papel de B não serve para vínculo de A, nem pelo código.
select throws_ok(
  $$select gestor.command_change_staff_role('{"tenantSlug":"pgtap-105-b","membershipId":"10500000-0000-4000-8000-000000000112","roleCode":"SELLER"}')$$,
  '42501', null, 'admin de A não usa o tenant B para mexer em vínculo'
);

-- ---------------------------------------------------------------------------
-- Desligar e religar
-- ---------------------------------------------------------------------------
select is(
  (gestor.command_set_staff_access_status(
    '{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000112","status":"SUSPENDED","reason":"desligado"}'
  ))->>'status',
  'SUSPENDED',
  'admin desliga um membro'
);
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000102","role":"authenticated"}';
select ok(not gestor_private.is_active_member('10500000-0000-4000-8000-00000000000a'), 'membro desligado perde o acesso na hora');
select ok(not gestor.query_can_manage_staff_access('{"tenantSlug":"pgtap-105-a"}'), 'admin desligado não gerencia mais');
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000101","role":"authenticated"}';
select ok(
  exists (select 1 from gestor.organization_memberships where id = '10500000-0000-4000-8000-000000000112'),
  'desligar não apaga o vínculo'
);
select throws_ok(
  $$select gestor.command_set_staff_access_status('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000111","status":"SUSPENDED"}')$$,
  '55000', 'staff_access:self_change', 'admin não desliga a si mesmo'
);
select throws_ok(
  $$select gestor.command_set_staff_access_status('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000112","status":"ENDED"}')$$,
  '22023', null, 'situação fora de SUSPENDED/ACTIVE é recusada'
);
select is(
  (gestor.command_set_staff_access_status(
    '{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000112","status":"ACTIVE"}'
  ))->>'status',
  'ACTIVE',
  'admin religa o membro suspenso'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where record_id = '10500000-0000-4000-8000-000000000112'
     and metadata->>'action' in ('STAFF_ACCESS_SUSPENDED', 'STAFF_ACCESS_REACTIVATED')),
  2,
  'desligar e religar ficam na auditoria'
);
-- Convite pendente perde efeito ao desligar.
select lives_ok(
  $$select gestor.command_invite_staff('{"tenantSlug":"pgtap-105-a","email":"pendente@pgtap105.test","roleCode":"SELLER"}')$$,
  'admin convida e-mail que ainda não confirmou a conta'
);
insert into auth.users (id, email, raw_user_meta_data) values
  ('10500000-0000-4000-8000-000000000301', 'pendente@pgtap105.test', '{}');
-- [gestor] perfil explícito: no banco da EVA não há gatilho de perfil para todo usuário.
insert into gestor.profiles (id, full_name, status, mfa_required)
select u.id, coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), split_part(u.email, '@', 1)), 'ACTIVE', false
from auth.users u on conflict (id) do nothing;
insert into gestor.organization_memberships (id, organization_id, profile_id, status) values
  ('10500000-0000-4000-8000-000000000311', '10500000-0000-4000-8000-00000000000a', '10500000-0000-4000-8000-000000000301', 'ACTIVE');
select lives_ok(
  $$select gestor.command_set_staff_access_status('{"tenantSlug":"pgtap-105-a","membershipId":"10500000-0000-4000-8000-000000000311","status":"SUSPENDED"}')$$,
  'admin desliga membro com convite pendente'
);
select ok(
  (select revoked_at is not null from gestor.organization_invitations where email = 'pendente@pgtap105.test'),
  'desligar revoga convite pendente do mesmo e-mail na empresa'
);
set local request.jwt.claims to '';

-- ---------------------------------------------------------------------------
-- Conta confirmada de outra empresa: convite fica pendente até o aceite
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000101","role":"authenticated"}';
select ok(
  not ((gestor.command_invite_staff(
    '{"tenantSlug":"pgtap-105-a","email":"Vendedor-B@pgtap105.test","roleCode":"SELLER"}'
  )) ? 'accepted'),
  'resposta do convite não diz se o e-mail já tem conta'
);
select is(pg_temp.members('10500000-0000-4000-8000-000000000104'), 1,
  'conta confirmada de outra empresa não entra em A sem aceitar');
select ok(
  not ((gestor.query_staff_access('{"tenantSlug":"pgtap-105-a"}'))->'members')::text like '%Vendedor B%',
  'lista de A não mostra o nome de quem ainda não aceitou'
);
select is(
  (select count(*)::integer from gestor.organization_invitations
   where organization_id = '10500000-0000-4000-8000-00000000000a'
     and email = 'vendedor-b@pgtap105.test' and accepted_at is null and revoked_at is null),
  1,
  'convite fica pendente'
);
select throws_ok(
  $$select gestor.command_invite_staff('{"tenantSlug":"pgtap-105-a","email":"vendedor-a@pgtap105.test","roleCode":"SELLER"}')$$,
  '55000', 'staff_access:already_member', 'quem já está na equipe não é convidado de novo (papel não acumula)'
);
select throws_ok(
  $$select gestor.command_invite_staff('{"tenantSlug":"pgtap-105-a","email":"pendente@pgtap105.test","roleCode":"SELLER"}')$$,
  '55000', 'staff_access:member_suspended', 'membro desligado é religado, não convidado'
);

set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000104","role":"authenticated"}';
select is(jsonb_array_length(gestor.query_my_staff_invitations()), 1, 'convidado vê o próprio convite');
select is(gestor.query_my_staff_invitations()->0->>'organizationName', 'A 105', 'convite mostra a empresa');

set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000103","role":"authenticated"}';
select is(jsonb_array_length(gestor.query_my_staff_invitations()), 0, 'outra pessoa não vê o convite');
select throws_ok(
  format(
    $$select gestor.command_accept_staff_invitation('{"invitationId":"%s"}')$$,
    (select id from gestor.organization_invitations
     where email = 'vendedor-b@pgtap105.test' and accepted_at is null and revoked_at is null)
  ),
  'P0002', null, 'outra pessoa não aceita convite alheio'
);

set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000104","role":"authenticated"}';
select is(
  (gestor.command_accept_staff_invitation(jsonb_build_object('invitationId', (
    select id from gestor.organization_invitations
    where email = 'vendedor-b@pgtap105.test' and accepted_at is null and revoked_at is null
  ))))->>'tenantSlug',
  'pgtap-105-a',
  'convidado aceita o convite'
);
select is(pg_temp.roles_of('10500000-0000-4000-8000-000000000104', '10500000-0000-4000-8000-00000000000a'), 'SELLER',
  'aceite cria o vínculo com o papel do convite');
select ok(gestor_private.is_active_member('10500000-0000-4000-8000-00000000000a'), 'depois do aceite a pessoa entra em A');
select ok(
  exists (
    select 1 from gestor.audit_logs
    where metadata->>'action' = 'STAFF_INVITATION_ACCEPTED'
      and actor_profile_id = '10500000-0000-4000-8000-000000000104'
  ),
  'aceite fica na auditoria'
);
select throws_ok(
  format(
    $$select gestor.command_accept_staff_invitation('{"invitationId":"%s"}')$$,
    (select id from gestor.organization_invitations where email = 'vendedor-b@pgtap105.test' and accepted_at is not null)
  ),
  '55000', 'invitation already accepted', 'convite é de uso único'
);
set local request.jwt.claims to '';

-- Convites gravados direto (como o backend faria) para os casos de borda.
insert into gestor.organization_memberships (organization_id, profile_id, status) values
  ('10500000-0000-4000-8000-00000000000a', '10500000-0000-4000-8000-000000000103', 'SUSPENDED');
insert into gestor.organization_invitations (id, organization_id, email, role_id, expires_at, created_via) values
  ('10500000-0000-4000-8000-000000000901', '10500000-0000-4000-8000-00000000000b', 'pendente@pgtap105.test',
   '10500000-0000-4000-8000-0000000000b2', now() + interval '7 days', 'SERVICE'),
  ('10500000-0000-4000-8000-000000000902', '10500000-0000-4000-8000-00000000000b', 'vendedor-a@pgtap105.test',
   '10500000-0000-4000-8000-0000000000b2', now() - interval '1 day', 'SERVICE'),
  ('10500000-0000-4000-8000-000000000903', '10500000-0000-4000-8000-00000000000a', 'admin-b@pgtap105.test',
   '10500000-0000-4000-8000-0000000000a1', now() + interval '7 days', 'SERVICE');

set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000301","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_accept_staff_invitation('{"invitationId":"10500000-0000-4000-8000-000000000901"}')$$,
  'P0002', null, 'e-mail não confirmado não aceita convite'
);
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000102","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_accept_staff_invitation('{"invitationId":"10500000-0000-4000-8000-000000000902"}')$$,
  '55000', 'staff_access:invitation_expired', 'convite vencido não é aceito'
);
set local request.jwt.claims to '{"sub":"10500000-0000-4000-8000-000000000103","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_accept_staff_invitation('{"invitationId":"10500000-0000-4000-8000-000000000903"}')$$,
  '55000', 'staff_access:member_inactive', 'convite não religa nem soma papel em acesso desligado'
);
set local request.jwt.claims to '';
select is(pg_temp.roles_of('10500000-0000-4000-8000-000000000103', '10500000-0000-4000-8000-00000000000a'), '',
  'acesso desligado segue sem papel novo');

-- ---------------------------------------------------------------------------
-- A empresa nunca fica sem administrador ativo
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"role":"service_role"}';
select throws_ok(
  $$select gestor.command_set_staff_access_status('{"tenantSlug":"pgtap-105-b","membershipId":"10500000-0000-4000-8000-000000000113","status":"SUSPENDED"}')$$,
  '55000', 'staff_access:last_admin', 'último admin ativo não pode ser desligado'
);
select throws_ok(
  $$select gestor.command_change_staff_role('{"tenantSlug":"pgtap-105-b","membershipId":"10500000-0000-4000-8000-000000000113","roleCode":"SELLER"}')$$,
  '55000', 'staff_access:last_admin', 'último admin ativo não perde o papel de admin'
);
set local request.jwt.claims to '';
select is(pg_temp.status_of('10500000-0000-4000-8000-000000000113'), 'ACTIVE', 'admin de B segue ativo');

select * from finish();
rollback;
