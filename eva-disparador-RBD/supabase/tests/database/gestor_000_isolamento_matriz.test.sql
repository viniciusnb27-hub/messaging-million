-- GestorFlow no banco da EVA: matriz de isolamento produto x cliente x papel (núcleo).
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
--
-- Duas empresas cliente do GestorFlow (A = perfil Celomar, B = perfil Luto) e um usuário só da
-- EVA (paciente/vendedora), todos em auth.users da EVA. Prova que:
--   * nada do GestorFlow fica em public nem num schema "app";
--   * toda tabela do gestor tem RLS ligada e pelo menos uma policy;
--   * gestor_private não é usável por anon e nenhuma policy do gestor libera anon/public;
--   * cada papel só vê e altera a própria empresa;
--   * o usuário só da EVA não vê nada do gestor;
--   * nenhum gatilho em auth.users chama funções do gestor, exceto o vínculo por convite;
--   * entrar no gestor não cria acesso na EVA (user_roles / eva_user_product_access).
-- Dados fictícios. Roda como postgres; papel e JWT simulados com set local role e
-- request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(44);

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select has_schema('gestor', 'schema gestor existe');
select has_schema('gestor_private', 'schema gestor_private existe');
select hasnt_schema('app', 'nenhum schema app no banco da EVA');
select is(
  (select count(*)::integer from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public'
     and c.relname in ('organizations', 'organization_memberships', 'membership_roles', 'platform_tenants',
       'tenant_domains', 'tenant_branding', 'tenant_module_entitlements', 'organization_invitations')),
  0,
  'tabelas do GestorFlow não ficam em public'
);
select is(
  (select string_agg(c.relname, ',' order by c.relname) from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'gestor' and c.relkind in ('r', 'p') and not c.relrowsecurity),
  null,
  'toda tabela do gestor tem RLS ligada'
);
select is(
  (select string_agg(c.relname, ',' order by c.relname) from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'gestor' and c.relkind in ('r', 'p')
     and not exists (select 1 from pg_policies p where p.schemaname = 'gestor' and p.tablename = c.relname)),
  null,
  'toda tabela do gestor tem pelo menos uma policy'
);
select ok(not has_schema_privilege('anon', 'gestor_private', 'usage'), 'anon sem acesso a gestor_private');
select is(
  (select string_agg(c.relname, ',' order by c.relname) from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'gestor' and c.relkind in ('r', 'p')
     and (has_table_privilege('anon', c.oid, 'truncate') or has_table_privilege('authenticated', c.oid, 'truncate'))),
  null,
  'anon e authenticated sem TRUNCATE (ignora RLS) nas tabelas do gestor'
);
select is(
  (select string_agg(p.proname, ',' order by p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'gestor_private'
     and p.proname in ('next_number', 'generate_due_invoices', 'mark_overdue_invoices', 'emit_delinquency_events')
     and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))),
  null,
  'rotinas internas por organization_id só para service_role'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor'
     and ('anon' = any(roles) or 'public' = any(roles))
     and permissive = 'PERMISSIVE'
     and tablename in ('organizations', 'organization_memberships', 'profiles', 'people', 'households',
       'contracts', 'subscriptions', 'charges', 'invoices', 'audit_logs', 'platform_tenants')),
  0,
  'nenhuma policy permissiva para anon/public nas tabelas centrais'
);
select is(
  (select count(*)::integer from pg_trigger t
   join pg_proc p on p.oid = t.tgfoid
   join pg_namespace n on n.oid = p.pronamespace
   where t.tgrelid = 'auth.users'::regclass and not t.tgisinternal
     and n.nspname in ('gestor', 'gestor_private')
     and p.proname <> 'handle_auth_user_membership'),
  0,
  'nenhum gatilho em auth.users chama o gestor, exceto o vínculo por convite'
);

-- ---------------------------------------------------------------------------
-- Funções auxiliares (temporárias)
-- ---------------------------------------------------------------------------
create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;

create or replace function pg_temp.affected(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute q;
  get diagnostics v = row_count;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;

-- Linhas da EVA (se a tabela existir) para um usuário: entrar no gestor não cria acesso na EVA.
create or replace function pg_temp.eva_rows(target_table text, target_user uuid) returns integer language plpgsql as $$
declare v integer;
begin
  if to_regclass(target_table) is null then
    return 0;
  end if;
  execute format('select count(*)::integer from %s where user_id = $1', target_table) into v using target_user;
  return v;
end $$;

grant execute on function pg_temp.visible(text), pg_temp.affected(text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Dados (como postgres)
-- ---------------------------------------------------------------------------
-- A: 00000000-0000-4000-8a00-0000000000a0   B: 00000000-0000-4000-8a00-0000000000b0
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('00000000-0000-4000-8a00-0000000000a0', 'Empresa A Teste Ltda', 'Empresa A', 'pgtap-000-a', 'America/Sao_Paulo'),
  ('00000000-0000-4000-8a00-0000000000b0', 'Empresa B Teste Ltda', 'Empresa B', 'pgtap-000-b', 'America/Sao_Paulo');
insert into gestor.units (id, organization_id, name, code) values
  ('00000000-0000-4000-8a00-0000000000a9', '00000000-0000-4000-8a00-0000000000a0', 'Matriz A', 'MATRIZ'),
  ('00000000-0000-4000-8a00-0000000000b9', '00000000-0000-4000-8a00-0000000000b0', 'Matriz B', 'MATRIZ');
insert into gestor.platform_tenants (organization_id, slug, status) values
  ('00000000-0000-4000-8a00-0000000000a0', 'pgtap-000-a', 'ACTIVE'),
  ('00000000-0000-4000-8a00-0000000000b0', 'pgtap-000-b', 'ACTIVE');
do $$
begin
  perform gestor_private.apply_default_tenant_roles('00000000-0000-4000-8a00-0000000000a0');
  perform gestor_private.apply_default_tenant_roles('00000000-0000-4000-8a00-0000000000b0');
end $$;

-- Usuários: dono A (...a1), vendedor A (...a2), dono B (...b1), só EVA (...e1).
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('00000000-0000-4000-8a00-0000000000a1', 'dono.a@pgtap000.test', '{"full_name":"Dono A"}', now()),
  ('00000000-0000-4000-8a00-0000000000a2', 'vendedor.a@pgtap000.test', '{"full_name":"Vendedor A"}', now()),
  ('00000000-0000-4000-8a00-0000000000b1', 'dono.b@pgtap000.test', '{"full_name":"Dono B"}', now()),
  ('00000000-0000-4000-8a00-0000000000e1', 'paciente.eva@pgtap000.test', '{"full_name":"Paciente EVA"}', now());

select is(
  (select count(*)::integer from gestor.profiles where id = '00000000-0000-4000-8a00-0000000000e1'),
  0,
  'cadastro na EVA sem convite não cria perfil no gestor'
);

insert into gestor.profiles (id, full_name, status, mfa_required) values
  ('00000000-0000-4000-8a00-0000000000a1', 'Dono A', 'ACTIVE', false),
  ('00000000-0000-4000-8a00-0000000000a2', 'Vendedor A', 'ACTIVE', false),
  ('00000000-0000-4000-8a00-0000000000b1', 'Dono B', 'ACTIVE', false)
on conflict (id) do nothing;
insert into gestor.organization_memberships (id, organization_id, profile_id, default_unit_id, status) values
  ('00000000-0000-4000-8a00-00000000a1a1', '00000000-0000-4000-8a00-0000000000a0', '00000000-0000-4000-8a00-0000000000a1', '00000000-0000-4000-8a00-0000000000a9', 'ACTIVE'),
  ('00000000-0000-4000-8a00-00000000a2a2', '00000000-0000-4000-8a00-0000000000a0', '00000000-0000-4000-8a00-0000000000a2', '00000000-0000-4000-8a00-0000000000a9', 'ACTIVE'),
  ('00000000-0000-4000-8a00-00000000b1b1', '00000000-0000-4000-8a00-0000000000b0', '00000000-0000-4000-8a00-0000000000b1', '00000000-0000-4000-8a00-0000000000b9', 'ACTIVE');
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from gestor.organization_memberships m
join gestor.roles r on r.organization_id = m.organization_id
where (m.id = '00000000-0000-4000-8a00-00000000a1a1' and r.code = 'OWNER')
   or (m.id = '00000000-0000-4000-8a00-00000000a2a2' and r.code = 'SELLER')
   or (m.id = '00000000-0000-4000-8a00-00000000b1b1' and r.code = 'OWNER');

insert into gestor.people (id, organization_id, full_name) values
  ('00000000-0000-4000-8a00-00000000aa01', '00000000-0000-4000-8a00-0000000000a0', 'Cliente da A'),
  ('00000000-0000-4000-8a00-00000000bb01', '00000000-0000-4000-8a00-0000000000b0', 'Cliente da B');

select is(
  (select count(*)::integer from gestor.membership_roles mr
   join gestor.organization_memberships m on m.id = mr.membership_id
   where m.profile_id in ('00000000-0000-4000-8a00-0000000000a1', '00000000-0000-4000-8a00-0000000000a2',
     '00000000-0000-4000-8a00-0000000000b1')),
  3,
  'fixture: três vínculos com papel'
);

-- ---------------------------------------------------------------------------
-- Dono A
-- ---------------------------------------------------------------------------
set local role authenticated;
set local request.jwt.claims to '{"sub":"00000000-0000-4000-8a00-0000000000a1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 1, 'dono A vê só a própria empresa');
select is(pg_temp.visible($q$select 1 from gestor.organizations where id = '00000000-0000-4000-8a00-0000000000b0'$q$), 0, 'dono A não vê a empresa B');
select is(pg_temp.visible('select 1 from gestor.people'), 1, 'dono A vê só as pessoas da A');
select is(pg_temp.visible($q$select 1 from gestor.people where organization_id = '00000000-0000-4000-8a00-0000000000b0'$q$), 0, 'dono A não vê pessoas da B');
select is(pg_temp.visible($q$select 1 from gestor.organization_memberships where organization_id = '00000000-0000-4000-8a00-0000000000b0'$q$), 0, 'dono A não vê vínculos da B');
select is(pg_temp.visible('select 1 from gestor.units'), 1, 'dono A vê só a unidade da A');
select is(pg_temp.affected($q$update gestor.people set full_name = 'invadido' where id = '00000000-0000-4000-8a00-00000000bb01'$q$), 0, 'dono A não altera pessoa da B');
select is(pg_temp.affected($q$delete from gestor.people where id = '00000000-0000-4000-8a00-00000000bb01'$q$), 0, 'dono A não apaga pessoa da B');
select throws_ok(
  $q$insert into gestor.people (organization_id, full_name) values ('00000000-0000-4000-8a00-0000000000b0', 'intruso')$q$,
  null,
  'dono A não cria pessoa na B'
);
select is(pg_temp.visible('select 1 from gestor.platform_tenants'), pg_temp.visible($q$select 1 from gestor.platform_tenants where organization_id = '00000000-0000-4000-8a00-0000000000a0'$q$), 'dono A não vê o cadastro de plataforma da B');

-- ---------------------------------------------------------------------------
-- Vendedor A
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"00000000-0000-4000-8a00-0000000000a2","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 1, 'vendedor A vê só a própria empresa');
select is(pg_temp.visible($q$select 1 from gestor.people where organization_id = '00000000-0000-4000-8a00-0000000000b0'$q$), 0, 'vendedor A não vê pessoas da B');
select is(pg_temp.affected($q$update gestor.people set full_name = 'invadido' where id = '00000000-0000-4000-8a00-00000000bb01'$q$), 0, 'vendedor A não altera pessoa da B');

-- ---------------------------------------------------------------------------
-- Dono B
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"00000000-0000-4000-8a00-0000000000b1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 1, 'dono B vê só a própria empresa');
select is(pg_temp.visible('select 1 from gestor.people'), 1, 'dono B vê só as pessoas da B');
select is(pg_temp.visible($q$select 1 from gestor.people where organization_id = '00000000-0000-4000-8a00-0000000000a0'$q$), 0, 'dono B não vê pessoas da A');
select is(pg_temp.affected($q$update gestor.people set full_name = 'invadido' where id = '00000000-0000-4000-8a00-00000000aa01'$q$), 0, 'dono B não altera pessoa da A');

-- ---------------------------------------------------------------------------
-- Usuário só da EVA (sem vínculo no gestor)
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"00000000-0000-4000-8a00-0000000000e1","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 0, 'usuário só da EVA não vê empresas do gestor');
select is(pg_temp.visible('select 1 from gestor.people'), 0, 'usuário só da EVA não vê pessoas do gestor');
select is(pg_temp.visible('select 1 from gestor.organization_memberships'), 0, 'usuário só da EVA não vê vínculos do gestor');
select is(pg_temp.visible('select 1 from gestor.profiles'), 0, 'usuário só da EVA não vê perfis do gestor');
select is(pg_temp.visible('select 1 from gestor.units'), 0, 'usuário só da EVA não vê unidades do gestor');
select is(pg_temp.affected($q$update gestor.people set full_name = 'invadido'$q$), 0, 'usuário só da EVA não altera pessoas do gestor');
select throws_ok(
  $q$insert into gestor.people (organization_id, full_name) values ('00000000-0000-4000-8a00-0000000000a0', 'intruso')$q$,
  null,
  'usuário só da EVA não cria pessoa no gestor'
);

-- ---------------------------------------------------------------------------
-- Visitante (anon)
-- ---------------------------------------------------------------------------
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select is(pg_temp.visible('select 1 from gestor.organizations'), 0, 'anon não vê empresas');
select is(pg_temp.visible('select 1 from gestor.people'), 0, 'anon não vê pessoas');
select is(pg_temp.visible('select 1 from gestor.organization_memberships'), 0, 'anon não vê vínculos');
select is(pg_temp.affected($q$update gestor.people set full_name = 'invadido'$q$), 0, 'anon não altera pessoas');

-- ---------------------------------------------------------------------------
-- O gestor não cria acesso na EVA
-- ---------------------------------------------------------------------------
reset role;
set local request.jwt.claims to '';
select is(pg_temp.eva_rows('public.user_roles', '00000000-0000-4000-8a00-0000000000a1'), 0, 'dono A não ganha papel na EVA');
select is(pg_temp.eva_rows('public.eva_user_product_access', '00000000-0000-4000-8a00-0000000000a1'), 0, 'dono A não ganha produto na EVA');
select is(
  (select count(*)::integer from gestor.people where full_name = 'invadido'),
  0,
  'nenhuma pessoa foi alterada por quem não devia'
);

select * from finish();
rollback;
