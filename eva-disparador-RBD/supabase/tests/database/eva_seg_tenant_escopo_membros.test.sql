-- 20261026480000_eva_seg_tenant_escopo_membros (revisão de segurança 25/10, itens 7, 10, 11
-- e 24). Sintético, tudo volta no rollback. Empresa E1 com:
--   A  admin da empresa;  O  operador comum;
--   X  membro operator com papel global supervisor + sales_manager (o sales_manager veio de
--      outra empresa e antes tirava X do escopo de equipe);
--   S  membro com papel 'supervisor' na empresa, sem papel global;
--   M  membro 'sales_manager' na empresa com papel global supervisor;
--   C  membro operator com papel global supervisor + c_level (Diretoria);
--   SA Super Admin (papel global admin), membro operator.
-- U é membro só da empresa E2.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

set local session_replication_role = replica;
insert into auth.users(id, email) values
  ('42000000-0000-4000-8000-0000000000a1', 'seg-admin@example.invalid'),
  ('42000000-0000-4000-8000-0000000000a2', 'seg-operador@example.invalid'),
  ('42000000-0000-4000-8000-0000000000a3', 'seg-x@example.invalid'),
  ('42000000-0000-4000-8000-0000000000a4', 'seg-s@example.invalid'),
  ('42000000-0000-4000-8000-0000000000a5', 'seg-m@example.invalid'),
  ('42000000-0000-4000-8000-0000000000a6', 'seg-c@example.invalid'),
  ('42000000-0000-4000-8000-0000000000a7', 'seg-sa@example.invalid'),
  ('42000000-0000-4000-8000-0000000000b1', 'seg-u@example.invalid');
insert into public.profiles(id, name, active) values
  ('42000000-0000-4000-8000-0000000000a1', 'Admin', true),
  ('42000000-0000-4000-8000-0000000000a2', 'Operador', true),
  ('42000000-0000-4000-8000-0000000000a3', 'X', true),
  ('42000000-0000-4000-8000-0000000000a4', 'S', true),
  ('42000000-0000-4000-8000-0000000000a5', 'M', true),
  ('42000000-0000-4000-8000-0000000000a6', 'C', true),
  ('42000000-0000-4000-8000-0000000000a7', 'SA', true),
  ('42000000-0000-4000-8000-0000000000b1', 'U', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('42000000-0000-4000-8000-0000000000a3', 'supervisor'::public.app_role),
  ('42000000-0000-4000-8000-0000000000a3', 'sales_manager'::public.app_role),
  ('42000000-0000-4000-8000-0000000000a5', 'supervisor'::public.app_role),
  ('42000000-0000-4000-8000-0000000000a6', 'supervisor'::public.app_role),
  ('42000000-0000-4000-8000-0000000000a6', 'c_level'::public.app_role),
  ('42000000-0000-4000-8000-0000000000a7', 'admin'::public.app_role)
on conflict do nothing;
insert into public.crm_empresas(id, name, slug, active) values
  ('42000000-0000-4000-8000-00000000e001', 'Seg E1', 'seg-e1', true),
  ('42000000-0000-4000-8000-00000000e002', 'Seg E2', 'seg-e2', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000a1', 'admin', true),
  ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000a2', 'operator', true),
  ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000a3', 'operator', true),
  ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000a4', 'supervisor', true),
  ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000a5', 'sales_manager', true),
  ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000a6', 'operator', true),
  ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000a7', 'operator', true),
  ('42000000-0000-4000-8000-00000000e002', '42000000-0000-4000-8000-0000000000b1', 'operator', true);
set local session_replication_role = origin;

create function pg_temp.seg_claims(p_user uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
end;
$$;
create function pg_temp.seg_as(p_user uuid) returns void language plpgsql as $$
begin
  perform pg_temp.seg_claims(p_user);
  perform set_config('role', 'authenticated', true);
end;
$$;

-- Item 11 ----------------------------------------------------------------------------------
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a3');
select extensions.ok(private.eva_actor_is_team_scoped('42000000-0000-4000-8000-00000000e001'),
  'item 11: sales_manager global (de outra empresa) não tira o supervisor do escopo de equipe');
select extensions.ok(not private.crm_can_manage_empresa('42000000-0000-4000-8000-00000000e001'),
  'item 11: e ele não gere a empresa inteira');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a4');
select extensions.ok(private.eva_actor_is_team_scoped('42000000-0000-4000-8000-00000000e001'),
  'item 11: papel supervisor no vínculo da empresa é ator de equipe, sem papel global');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a5');
select extensions.ok(not private.eva_actor_is_team_scoped('42000000-0000-4000-8000-00000000e001'),
  'item 11: sales_manager no vínculo da empresa não é ator de equipe');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a6');
select extensions.ok(not private.eva_actor_is_team_scoped('42000000-0000-4000-8000-00000000e001'),
  'item 11: a Diretoria (c_level global) segue com a empresa inteira');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a2');
select extensions.ok(not private.eva_actor_is_team_scoped('42000000-0000-4000-8000-00000000e001'),
  'item 11: operador comum não muda');
select extensions.ok(private.crm_can_manage_empresa('42000000-0000-4000-8000-00000000e001'),
  'item 11: operador comum segue gerindo a empresa');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000b1');
select extensions.ok(not private.crm_can_manage_empresa('42000000-0000-4000-8000-00000000e001'),
  'quem é de outra empresa não gere esta');

-- Item 10 ----------------------------------------------------------------------------------
select extensions.is(
  (select count(*)::integer from pg_policies
    where schemaname = 'public' and cmd = 'SELECT'
      and (tablename, policyname) in (
        ('conversation_outcomes', 'conversation_outcomes_member_select'),
        ('conversation_insight_runs', 'conversation_insight_runs_member_select'),
        ('conversation_insights', 'conversation_insights_member_select'),
        ('conversation_insight_suggestions', 'conversation_insight_suggestions_member_select'),
        ('eva_ad_lead_campaigns', 'eva_ad_lead_campaigns_member_select'),
        ('eva_ad_lead_openings', 'eva_ad_lead_openings_member_select'))
      and qual like '%crm_can_manage_empresa(empresa_id)%'
      and qual not like '%operator%'),
  6, 'item 10: as seis policies de leitura usam crm_can_manage_empresa, sem role in (admin, operator)');

-- Item 24 ----------------------------------------------------------------------------------
select extensions.ok(
  not has_table_privilege('authenticated', 'public.crm_empresa_members', 'INSERT')
  and not has_column_privilege('authenticated', 'public.crm_empresa_members', 'user_id', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.crm_empresa_members', 'empresa_id', 'UPDATE')
  and has_column_privilege('authenticated', 'public.crm_empresa_members', 'role', 'UPDATE'),
  'item 24: o navegador não inclui membro nem troca user_id/empresa_id; muda só papel e status');
select extensions.ok(
  not exists (select 1 from pg_policies where schemaname = 'public'
              and tablename = 'crm_empresa_members' and policyname = 'crm_empresa_members_admin_manage'),
  'item 24: a policy for all do admin saiu');

select pg_temp.seg_as('42000000-0000-4000-8000-0000000000a1');
select extensions.throws_ok(
  $$ insert into public.crm_empresa_members(empresa_id, user_id, role)
     values ('42000000-0000-4000-8000-00000000e001', '42000000-0000-4000-8000-0000000000b1', 'seller') $$,
  '42501', null, 'item 24: o admin da empresa não inclui um user_id qualquer');
select extensions.throws_ok(
  $$ update public.crm_empresa_members set user_id = '42000000-0000-4000-8000-0000000000b1'
      where empresa_id = '42000000-0000-4000-8000-00000000e001'
        and user_id = '42000000-0000-4000-8000-0000000000a2' $$,
  '42501', null, 'item 24: nem troca o user_id de um vínculo existente');
select extensions.lives_ok(
  $$ update public.crm_empresa_members set role = 'seller'
      where empresa_id = '42000000-0000-4000-8000-00000000e001'
        and user_id = '42000000-0000-4000-8000-0000000000a2' $$,
  'item 24: o admin muda o papel de quem já é membro');
reset role;
select extensions.is(
  (select role from public.crm_empresa_members
    where empresa_id = '42000000-0000-4000-8000-00000000e001'
      and user_id = '42000000-0000-4000-8000-0000000000a2'),
  'seller', 'o papel mudou');

select pg_temp.seg_as('42000000-0000-4000-8000-0000000000a2');
update public.crm_empresa_members set role = 'admin'
 where empresa_id = '42000000-0000-4000-8000-00000000e001'
   and user_id = '42000000-0000-4000-8000-0000000000a2';
reset role;
select extensions.is(
  (select role from public.crm_empresa_members
    where empresa_id = '42000000-0000-4000-8000-00000000e001'
      and user_id = '42000000-0000-4000-8000-0000000000a2'),
  'seller', 'quem não é admin da empresa não se promove');

-- Item 7 -----------------------------------------------------------------------------------
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_device_register_allowed(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_device_register_allowed(uuid)', 'EXECUTE'),
  'item 7: só usuário logado consulta a trava do device-register');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a2');
select extensions.is(
  public.eva_device_register_allowed('42000000-0000-4000-8000-00000000e001'),
  '{"allowed": false, "super_admin": false}'::jsonb,
  'item 7: membro sem gestão não conecta instância existente');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a1');
select extensions.is(
  public.eva_device_register_allowed('42000000-0000-4000-8000-00000000e001'),
  '{"allowed": true, "super_admin": false}'::jsonb,
  'item 7: o admin da empresa conecta, mas não é Super Admin');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000b1');
select extensions.is(
  public.eva_device_register_allowed('42000000-0000-4000-8000-00000000e001')->>'allowed',
  'false', 'item 7: quem é de outra empresa não conecta aqui');
select pg_temp.seg_claims('42000000-0000-4000-8000-0000000000a7');
select extensions.is(
  public.eva_device_register_allowed('42000000-0000-4000-8000-00000000e001'),
  '{"allowed": true, "super_admin": true}'::jsonb,
  'item 7: o Super Admin conecta e pode trazer instância de fora');

select * from extensions.finish();
rollback;
