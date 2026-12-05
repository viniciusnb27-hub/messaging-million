-- 20261026195000_eva_escopo_supervisor_franquia (frente G6: GES-06, GES-07, VEN-11). Sintético,
-- tudo volta no rollback. Uma empresa com três equipes:
--   T1: supervisor S (papel supervisor, membro operator), vendedor V1;
--   T2: vendedor V2 (de nenhum ator de equipe);
--   T3: franquia F (papel franchise_manager, membro operator), vendedor V3.
-- O operador comum O e o admin A continuam lendo a empresa inteira.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

set local session_replication_role = replica;
insert into auth.users(id, email) values
  ('26150000-0000-4000-8000-0000000000a1', 'g6-admin@example.invalid'),
  ('26150000-0000-4000-8000-0000000000a2', 'g6-supervisor@example.invalid'),
  ('26150000-0000-4000-8000-0000000000a3', 'g6-franquia@example.invalid'),
  ('26150000-0000-4000-8000-0000000000a4', 'g6-operador@example.invalid'),
  ('26150000-0000-4000-8000-0000000000b1', 'g6-vendedor-1@example.invalid'),
  ('26150000-0000-4000-8000-0000000000b2', 'g6-vendedor-2@example.invalid'),
  ('26150000-0000-4000-8000-0000000000b3', 'g6-vendedor-3@example.invalid');
insert into public.profiles(id, name, active) values
  ('26150000-0000-4000-8000-0000000000a1', 'Admin G6', true),
  ('26150000-0000-4000-8000-0000000000a2', 'Supervisor G6', true),
  ('26150000-0000-4000-8000-0000000000a3', 'Franquia G6', true),
  ('26150000-0000-4000-8000-0000000000a4', 'Operador G6', true),
  ('26150000-0000-4000-8000-0000000000b1', 'Vendedor 1', true),
  ('26150000-0000-4000-8000-0000000000b2', 'Vendedor 2', true),
  ('26150000-0000-4000-8000-0000000000b3', 'Vendedor 3', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('26150000-0000-4000-8000-0000000000a2', 'supervisor'::public.app_role),
  ('26150000-0000-4000-8000-0000000000a3', 'franchise_manager'::public.app_role),
  ('26150000-0000-4000-8000-0000000000b1', 'seller'::public.app_role),
  ('26150000-0000-4000-8000-0000000000b2', 'seller'::public.app_role),
  ('26150000-0000-4000-8000-0000000000b3', 'seller'::public.app_role)
on conflict do nothing;
insert into public.crm_empresas(id, name, slug, active) values
  ('26150000-0000-4000-8000-00000000e001', 'G6 Empresa', 'g6-empresa', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000a1', 'admin', true),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000a2', 'operator', true),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000a3', 'operator', true),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000a4', 'operator', true),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000b1', 'seller', true),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000b2', 'seller', true),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000b3', 'seller', true);

insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, franchise_user_id) values
  ('26150000-0000-4000-8000-0000000000c1', '26150000-0000-4000-8000-00000000e001', 'G6 T1', '26150000-0000-4000-8000-0000000000a2', null),
  ('26150000-0000-4000-8000-0000000000c2', '26150000-0000-4000-8000-00000000e001', 'G6 T2', '26150000-0000-4000-8000-0000000000a1', null),
  ('26150000-0000-4000-8000-0000000000c3', '26150000-0000-4000-8000-00000000e001', 'G6 T3', '26150000-0000-4000-8000-0000000000a1', '26150000-0000-4000-8000-0000000000a3');
insert into public.commercial_team_members(team_id, seller_user_id) values
  ('26150000-0000-4000-8000-0000000000c1', '26150000-0000-4000-8000-0000000000b1'),
  ('26150000-0000-4000-8000-0000000000c2', '26150000-0000-4000-8000-0000000000b2'),
  ('26150000-0000-4000-8000-0000000000c3', '26150000-0000-4000-8000-0000000000b3');

insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('26150000-0000-4000-8000-0000000000d1', 'G6 Funil', '26150000-0000-4000-8000-0000000000a1', '26150000-0000-4000-8000-00000000e001');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('26150000-0000-4000-8000-0000000000d2', '26150000-0000-4000-8000-0000000000d1', 'Novo', '26150000-0000-4000-8000-00000000e001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id) values
  ('26150000-0000-4000-8000-0000000000f1', '26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000d1', '26150000-0000-4000-8000-0000000000d2', 'Lead 1', '5541999990001', '26150000-0000-4000-8000-0000000000b1'),
  ('26150000-0000-4000-8000-0000000000f2', '26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000d1', '26150000-0000-4000-8000-0000000000d2', 'Lead 2', '5541999990002', '26150000-0000-4000-8000-0000000000b2'),
  ('26150000-0000-4000-8000-0000000000f3', '26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000d1', '26150000-0000-4000-8000-0000000000d2', 'Lead 3', '5541999990003', '26150000-0000-4000-8000-0000000000b3');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value) values
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000f1', 'phone', '5541999990001'),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000f2', 'phone', '5541999990002'),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000f3', 'phone', '5541999990003'),
  ('26150000-0000-4000-8000-00000000e001', '26150000-0000-4000-8000-0000000000f2', 'email', 'lead2@example.invalid');
set local session_replication_role = origin;

create function pg_temp.g6_as(p_user uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end;
$$;
-- Os helpers de private são chamados pelas policies; o navegador não tem USAGE no schema.
-- Aqui eles rodam com o JWT do ator, mas sem trocar o papel.
create function pg_temp.g6_claims(p_user uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
end;
$$;

-- Leads cujas identidades o ator enxerga, e equipes que ele enxerga, como texto ordenado.
create function pg_temp.g6_identity_leads() returns text language sql as $$
  select coalesce(string_agg(distinct right(lead_id::text, 2), ',' order by right(lead_id::text, 2)), '')
  from public.crm_lead_identities where empresa_id = '26150000-0000-4000-8000-00000000e001'
$$;
create function pg_temp.g6_teams() returns text language sql as $$
  select coalesce(string_agg(right(id::text, 2), ',' order by right(id::text, 2)), '')
  from public.commercial_teams where empresa_id = '26150000-0000-4000-8000-00000000e001'
$$;
create function pg_temp.g6_team_members() returns text language sql as $$
  select coalesce(string_agg(right(team_id::text, 2), ',' order by right(team_id::text, 2)), '')
  from public.commercial_team_members
  where team_id::text like '26150000-%'
$$;

-- Supervisor
select pg_temp.g6_claims('26150000-0000-4000-8000-0000000000a2');
select extensions.ok(private.eva_actor_is_team_scoped('26150000-0000-4000-8000-00000000e001'),
  'supervisor membro operator é ator de equipe');
select extensions.ok(not private.crm_can_manage_empresa('26150000-0000-4000-8000-00000000e001'),
  'GES-07: operator do supervisor não vale como gestão da empresa inteira');
select extensions.ok(not private.user_has_empresa_capability(
    '26150000-0000-4000-8000-0000000000a2', '26150000-0000-4000-8000-00000000e001', 'reports:view'),
  'GES-07: supervisor sem relatório da empresa pelo papel');
select pg_temp.g6_as('26150000-0000-4000-8000-0000000000a2');
select extensions.is(pg_temp.g6_identity_leads(), 'f1',
  'GES-06: supervisor lê telefone/e-mail só dos leads da equipe dele');
select extensions.is(pg_temp.g6_teams(), 'c1', 'supervisor vê só a própria equipe');
reset role;

-- Gestor de franquia
select pg_temp.g6_as('26150000-0000-4000-8000-0000000000a3');
select extensions.is(pg_temp.g6_teams(), 'c3', 'VEN-11: gestor de franquia vê só a equipe da unidade dele');
select extensions.is(pg_temp.g6_team_members(), 'c3', 'VEN-11: e só os membros dessa equipe');
select extensions.is(pg_temp.g6_identity_leads(), 'f3', 'gestor de franquia lê identidade só dos leads da unidade');
reset role;

-- Vendedor
select pg_temp.g6_as('26150000-0000-4000-8000-0000000000b1');
select extensions.is(pg_temp.g6_identity_leads(), 'f1', 'vendedor lê identidade só do próprio lead');
select extensions.is(pg_temp.g6_teams(), '', 'vendedor não lista equipes');
reset role;

-- Quem lê a empresa inteira continua igual
select pg_temp.g6_claims('26150000-0000-4000-8000-0000000000a4');
select extensions.ok(not private.eva_actor_is_team_scoped('26150000-0000-4000-8000-00000000e001'),
  'operador comum não é ator de equipe');
select extensions.ok(private.crm_can_manage_empresa('26150000-0000-4000-8000-00000000e001'),
  'operador comum mantém a gestão da empresa');
select extensions.ok(private.user_has_empresa_capability(
    '26150000-0000-4000-8000-0000000000a4', '26150000-0000-4000-8000-00000000e001', 'reports:view'),
  'operador comum mantém relatório da empresa');
select pg_temp.g6_as('26150000-0000-4000-8000-0000000000a4');
select extensions.is(pg_temp.g6_identity_leads(), 'f1,f2,f3', 'operador comum lê todas as identidades');
select extensions.is(pg_temp.g6_teams(), 'c1,c2,c3', 'operador comum vê todas as equipes');
reset role;

select pg_temp.g6_as('26150000-0000-4000-8000-0000000000a1');
select extensions.is(pg_temp.g6_identity_leads(), 'f1,f2,f3', 'admin da empresa lê todas as identidades');
select extensions.is(pg_temp.g6_teams(), 'c1,c2,c3', 'admin da empresa vê todas as equipes');
reset role;

-- Supervisor promovido a C-Level (papel de empresa inteira) volta a ler tudo.
insert into public.user_roles(user_id, role) values
  ('26150000-0000-4000-8000-0000000000a2', 'c_level'::public.app_role);
select pg_temp.g6_claims('26150000-0000-4000-8000-0000000000a2');
select extensions.ok(not private.eva_actor_is_team_scoped('26150000-0000-4000-8000-00000000e001'),
  'papel de empresa inteira tira o ator do escopo de equipe');
select pg_temp.g6_as('26150000-0000-4000-8000-0000000000a2');
select extensions.is(pg_temp.g6_teams(), 'c1,c2,c3', 'e as equipes voltam pelo operator');
reset role;

-- Catálogo: helpers fora do anon, policy restritiva no lugar.
select extensions.ok(
  not has_function_privilege('anon', 'private.eva_actor_is_team_scoped(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_crm_lead_identity_visible(uuid,uuid)', 'EXECUTE'),
  'anon não executa os helpers de escopo');
select extensions.ok(
  exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'crm_lead_identities'
          and policyname = 'crm_lead_identities_lead_scope' and permissive = 'RESTRICTIVE' and cmd = 'SELECT'),
  'crm_lead_identities tem a policy restritiva de escopo por lead');

select * from extensions.finish();
rollback;
