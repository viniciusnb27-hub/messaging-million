-- Matriz de entrada, Eva (equipe): o que cada papel enxerga no banco. Sintético, volta no rollback.
-- IDs [EQP-NN] entram na tabela caso -> resultado do relatório da frente 11.
-- Uma empresa, três equipes e um vendedor sem carteira:
--   T1: supervisor S, vendedor V1;  T2: vendedor V2;  T3: franquia F, vendedor V3.
--   Dono (c_level), administrador, usuário suspenso (profiles.active = false) e V4 sem lead.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

set local session_replication_role = replica;
insert into auth.users(id, email) values
  ('a11e0000-0000-4000-8000-0000000000a1', 'mx-dono@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000a2', 'mx-admin@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000a3', 'mx-supervisor@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000a4', 'mx-franquia@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000a5', 'mx-suspenso@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000a6', 'mx-fora@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000b1', 'mx-vend1@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000b2', 'mx-vend2@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000b3', 'mx-vend3@example.invalid'),
  ('a11e0000-0000-4000-8000-0000000000b4', 'mx-vend4@example.invalid');
insert into public.profiles(id, name, active) values
  ('a11e0000-0000-4000-8000-0000000000a1', 'Dono', true),
  ('a11e0000-0000-4000-8000-0000000000a2', 'Admin', true),
  ('a11e0000-0000-4000-8000-0000000000a3', 'Supervisor', true),
  ('a11e0000-0000-4000-8000-0000000000a4', 'Franquia', true),
  ('a11e0000-0000-4000-8000-0000000000a5', 'Suspenso', false),
  ('a11e0000-0000-4000-8000-0000000000a6', 'Fora', true),
  ('a11e0000-0000-4000-8000-0000000000b1', 'Vend1', true),
  ('a11e0000-0000-4000-8000-0000000000b2', 'Vend2', true),
  ('a11e0000-0000-4000-8000-0000000000b3', 'Vend3', true),
  ('a11e0000-0000-4000-8000-0000000000b4', 'Vend4', true)
on conflict (id) do update set active = excluded.active;
insert into public.user_roles(user_id, role) values
  ('a11e0000-0000-4000-8000-0000000000a1', 'c_level'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000a2', 'admin'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000a3', 'supervisor'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000a4', 'franchise_manager'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000a5', 'admin'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000b1', 'seller'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000b2', 'seller'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000b3', 'seller'::public.app_role),
  ('a11e0000-0000-4000-8000-0000000000b4', 'seller'::public.app_role)
on conflict do nothing;
insert into public.crm_empresas(id, name, slug, active) values
  ('a11e0000-0000-4000-8000-00000000e001', 'Matriz Empresa', 'matriz-entrada', true),
  ('a11e0000-0000-4000-8000-00000000e002', 'Outra Empresa', 'matriz-entrada-outra', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000a1', 'admin', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000a2', 'admin', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000a3', 'operator', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000a4', 'operator', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000a5', 'admin', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000b1', 'seller', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000b2', 'seller', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000b3', 'seller', true),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000b4', 'seller', true),
  ('a11e0000-0000-4000-8000-00000000e002', 'a11e0000-0000-4000-8000-0000000000a6', 'admin', true);
insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, franchise_user_id) values
  ('a11e0000-0000-4000-8000-0000000000c1', 'a11e0000-0000-4000-8000-00000000e001', 'MX T1', 'a11e0000-0000-4000-8000-0000000000a3', null),
  ('a11e0000-0000-4000-8000-0000000000c2', 'a11e0000-0000-4000-8000-00000000e001', 'MX T2', 'a11e0000-0000-4000-8000-0000000000a2', null),
  ('a11e0000-0000-4000-8000-0000000000c3', 'a11e0000-0000-4000-8000-00000000e001', 'MX T3', 'a11e0000-0000-4000-8000-0000000000a2', 'a11e0000-0000-4000-8000-0000000000a4');
insert into public.commercial_team_members(team_id, seller_user_id) values
  ('a11e0000-0000-4000-8000-0000000000c1', 'a11e0000-0000-4000-8000-0000000000b1'),
  ('a11e0000-0000-4000-8000-0000000000c2', 'a11e0000-0000-4000-8000-0000000000b2'),
  ('a11e0000-0000-4000-8000-0000000000c3', 'a11e0000-0000-4000-8000-0000000000b3');
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('a11e0000-0000-4000-8000-0000000000d1', 'MX Funil', 'a11e0000-0000-4000-8000-0000000000a1', 'a11e0000-0000-4000-8000-00000000e001');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('a11e0000-0000-4000-8000-0000000000d2', 'a11e0000-0000-4000-8000-0000000000d1', 'Novo', 'a11e0000-0000-4000-8000-00000000e001');
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('a11e0000-0000-4000-8000-0000000000d1', 'a11e0000-0000-4000-8000-0000000000b1', 0, 'a11e0000-0000-4000-8000-00000000e001'),
  ('a11e0000-0000-4000-8000-0000000000d1', 'a11e0000-0000-4000-8000-0000000000b2', 1, 'a11e0000-0000-4000-8000-00000000e001'),
  ('a11e0000-0000-4000-8000-0000000000d1', 'a11e0000-0000-4000-8000-0000000000b3', 2, 'a11e0000-0000-4000-8000-00000000e001'),
  ('a11e0000-0000-4000-8000-0000000000d1', 'a11e0000-0000-4000-8000-0000000000b4', 3, 'a11e0000-0000-4000-8000-00000000e001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id) values
  ('a11e0000-0000-4000-8000-0000000000f1', 'a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000d1', 'a11e0000-0000-4000-8000-0000000000d2', 'Lead 1', '5541999990001', 'a11e0000-0000-4000-8000-0000000000b1'),
  ('a11e0000-0000-4000-8000-0000000000f2', 'a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000d1', 'a11e0000-0000-4000-8000-0000000000d2', 'Lead 2', '5541999990002', 'a11e0000-0000-4000-8000-0000000000b2'),
  ('a11e0000-0000-4000-8000-0000000000f3', 'a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000d1', 'a11e0000-0000-4000-8000-0000000000d2', 'Lead 3', '5541999990003', 'a11e0000-0000-4000-8000-0000000000b3');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value) values
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000f1', 'phone', '5541999990001'),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000f2', 'phone', '5541999990002'),
  ('a11e0000-0000-4000-8000-00000000e001', 'a11e0000-0000-4000-8000-0000000000f3', 'phone', '5541999990003');
set local session_replication_role = origin;

create function pg_temp.como(p_user uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
-- Leads da empresa que o ator enxerga, como lista ordenada (f1,f2,f3) ou "-".
create function pg_temp.leads() returns text language sql as $$
  select coalesce(string_agg(right(id::text, 2), ',' order by right(id::text, 2)), '-')
  from public.crm_leads where empresa_id = 'a11e0000-0000-4000-8000-00000000e001' $$;
-- Telefone/e-mail que o ator lê: supervisor e franquia leem a identidade só dos leads do seu escopo
-- (as telas deles usam as RPCs de leitura; a tabela de leads é da carteira e da gestão).
create function pg_temp.identidades() returns text language sql as $$
  select coalesce(string_agg(distinct right(lead_id::text, 2), ',' order by right(lead_id::text, 2)), '-')
  from public.crm_lead_identities where empresa_id = 'a11e0000-0000-4000-8000-00000000e001' $$;
create function pg_temp.equipes() returns text language sql as $$
  select coalesce(string_agg(right(id::text, 2), ',' order by right(id::text, 2)), '-')
  from public.commercial_teams where empresa_id = 'a11e0000-0000-4000-8000-00000000e001' $$;

-- [EQP-10] Superadmin / Diretoria (c_level) vê tudo.
select pg_temp.como('a11e0000-0000-4000-8000-0000000000a1');
select extensions.is(pg_temp.leads(), 'f1,f2,f3', '[EQP-10] Diretoria (c_level) vê todos os leads da empresa');
select extensions.is(pg_temp.equipes(), 'c1,c2,c3', '[EQP-10] Diretoria vê todas as equipes');
reset role;

-- [EQP-11] Administrador vê tudo da própria empresa.
select pg_temp.como('a11e0000-0000-4000-8000-0000000000a2');
select extensions.is(pg_temp.leads(), 'f1,f2,f3', '[EQP-11] administrador vê todos os leads da empresa');
select extensions.is(pg_temp.equipes(), 'c1,c2,c3', '[EQP-11] administrador vê todas as equipes');
reset role;

-- [EQP-12] Supervisor só vê a própria equipe.
select pg_temp.como('a11e0000-0000-4000-8000-0000000000a3');
select extensions.is(pg_temp.identidades(), 'f1', '[EQP-12] supervisor lê contato só dos leads da equipe dele');
select extensions.is(pg_temp.equipes(), 'c1', '[EQP-12] supervisor vê só a própria equipe');
reset role;

-- [EQP-13] Vendedor só vê a própria carteira.
select pg_temp.como('a11e0000-0000-4000-8000-0000000000b1');
select extensions.is(pg_temp.leads(), 'f1', '[EQP-13] vendedor 1 vê só o próprio lead');
select extensions.is(pg_temp.equipes(), '-', '[EQP-13] vendedor não lista equipes');
reset role;
select pg_temp.como('a11e0000-0000-4000-8000-0000000000b2');
select extensions.is(pg_temp.leads(), 'f2', '[EQP-13] vendedor 2 vê só o próprio lead');
reset role;
select pg_temp.como('a11e0000-0000-4000-8000-0000000000b4');
select extensions.is(pg_temp.leads(), '-', '[EQP-13] vendedor sem carteira não vê lead nenhum');
reset role;

-- [EQP-14] Franqueado só vê a sua franquia.
select pg_temp.como('a11e0000-0000-4000-8000-0000000000a4');
select extensions.is(pg_temp.identidades(), 'f3', '[EQP-14] franqueado lê contato só dos leads da franquia dele');
select extensions.is(pg_temp.equipes(), 'c3', '[EQP-14] franqueado vê só a equipe da franquia');
reset role;

-- [EQP-15] Quem é de outra empresa não vê nada desta.
select pg_temp.como('a11e0000-0000-4000-8000-0000000000a6');
select extensions.is(pg_temp.leads(), '-', '[EQP-15] administrador de outra empresa não vê os leads');
select extensions.is(pg_temp.equipes(), '-', '[EQP-15] nem as equipes');
reset role;

-- [EQP-16] Conta suspensa (perfil inativo): o app barra pela tela "Acesso desativado"
-- (useUserRole.active) e o banco não pode dar mais do que dava.
select pg_temp.como('a11e0000-0000-4000-8000-0000000000a5');
select extensions.is(pg_temp.leads(), '-', '[EQP-16] conta suspensa (perfil inativo) não lê nenhum lead, mesmo sendo administradora');
reset role;

-- [EQP-17] Usuário não autenticado (anon) não lê CRM.
set local role anon;
select extensions.throws_ok($$select count(*) from public.crm_leads$$, '42501', null, '[EQP-17] anon não lê leads');
select extensions.throws_ok($$select count(*) from public.commercial_teams$$, '42501', null, '[EQP-17] anon não lê equipes');
reset role;

-- [EQP-18] Papel decide quem é "ator de equipe" e quem gere a empresa inteira.
select extensions.ok(private.eva_actor_is_team_scoped('a11e0000-0000-4000-8000-00000000e001') is not null, '[EQP-18] helper de escopo existe');
select set_config('request.jwt.claims', json_build_object('sub', 'a11e0000-0000-4000-8000-0000000000a3', 'role', 'authenticated')::text, true);
select extensions.ok(private.eva_actor_is_team_scoped('a11e0000-0000-4000-8000-00000000e001'), '[EQP-18] supervisor é ator de equipe');
select extensions.ok(not private.crm_can_manage_empresa('a11e0000-0000-4000-8000-00000000e001'), '[EQP-18] supervisor não gere a empresa inteira');
select set_config('request.jwt.claims', json_build_object('sub', 'a11e0000-0000-4000-8000-0000000000a2', 'role', 'authenticated')::text, true);
select extensions.ok(private.crm_can_manage_empresa('a11e0000-0000-4000-8000-00000000e001'), '[EQP-18] administrador gere a empresa inteira');
select set_config('request.jwt.claims', json_build_object('sub', 'a11e0000-0000-4000-8000-0000000000b1', 'role', 'authenticated')::text, true);
select extensions.ok(not private.crm_can_manage_empresa('a11e0000-0000-4000-8000-00000000e001'), '[EQP-18] vendedor não gere a empresa');

select * from extensions.finish();
rollback;
