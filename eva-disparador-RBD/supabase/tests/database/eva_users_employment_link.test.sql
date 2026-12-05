-- 20261114000000: gestão de usuários do C-Level com PAP (vendedor externo) e vínculo trabalhista.
-- Só o C-Level dono altera; a franquia (org.manage na própria empresa) lê; outra franquia não lê.
-- Ligar o PAP grava work_mode = 'field' e faz private.eva_sale_audit_applies valer para a venda
-- pelo portal. Histórico só de inclusão. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(34);

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
-- C: C-Level dono. FA: gestor da franquia A (org.manage em A). FB: gestor da franquia B.
-- S: vendedora interna em A (perfil de vendedor). N: membro de A sem perfil de vendedor.
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('ce000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'ce-clevel@example.invalid', now(), now()),
  ('ce000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'ce-fa@example.invalid', now(), now()),
  ('ce000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'ce-fb@example.invalid', now(), now()),
  ('ce000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'ce-s@example.invalid', now(), now()),
  ('ce000000-0000-4000-8000-000000000005', 'authenticated', 'authenticated', 'ce-n@example.invalid', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('ce000000-0000-4000-8000-000000000001', 'Dono CLevel', true),
  ('ce000000-0000-4000-8000-000000000002', 'Gestor A', true),
  ('ce000000-0000-4000-8000-000000000003', 'Gestor B', true),
  ('ce000000-0000-4000-8000-000000000004', 'Sara Vendedora', true),
  ('ce000000-0000-4000-8000-000000000005', 'Nilo Sem Perfil', true)
on conflict (id) do update set name = excluded.name, active = true;

set local session_replication_role = replica;
insert into public.user_roles(user_id, role) values
  ('ce000000-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'ce000000-0000-4000-8000-000000000001', 'Synthetic employment link test')
on conflict (singleton) do update set user_id = excluded.user_id, active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('ce100000-0000-4000-8000-00000000000a', 'CE franquia A', 'ce-franquia-a', true),
  ('ce100000-0000-4000-8000-00000000000b', 'CE franquia B', 'ce-franquia-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('ce100000-0000-4000-8000-00000000000a', 'ce000000-0000-4000-8000-000000000002', 'admin', true),
  ('ce100000-0000-4000-8000-00000000000b', 'ce000000-0000-4000-8000-000000000003', 'admin', true),
  ('ce100000-0000-4000-8000-00000000000a', 'ce000000-0000-4000-8000-000000000004', 'seller', true),
  ('ce100000-0000-4000-8000-00000000000a', 'ce000000-0000-4000-8000-000000000005', 'supervisor', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('ce100000-0000-4000-8000-00000000000a', 'ce000000-0000-4000-8000-000000000002', 'org.manage', 'grant', 'fixture'),
  ('ce100000-0000-4000-8000-00000000000b', 'ce000000-0000-4000-8000-000000000003', 'org.manage', 'grant', 'fixture');
insert into private.eva_sales_seller_profiles(empresa_id, seller_user_id, employment_type, work_mode, active) values
  ('ce100000-0000-4000-8000-00000000000a', 'ce000000-0000-4000-8000-000000000004', 'CLT', 'internal', true);
set local session_replication_role = origin;

-- ── Estrutura e grants ───────────────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.users_employment_link'),
  false, 'flag eva.users_employment_link nasce desligada');
select ok(not exists (
    select 1 from unnest(array['anon', 'authenticated']) r(role_name),
         unnest(array['private.eva_user_employment_links', 'private.eva_user_work_link_events']) t(tbl),
         unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p(priv)
     where has_table_privilege(r.role_name, t.tbl, p.priv)),
  'anon e authenticated não alcançam as tabelas de vínculo e histórico');
select ok((select bool_and(c.relrowsecurity) from pg_class c
            where c.oid in ('private.eva_user_employment_links'::regclass, 'private.eva_user_work_link_events'::regclass)),
  'RLS ligada nas duas tabelas');
select ok(not exists (
    select 1 from unnest(array[
      'public.eva_user_work_profile_list(uuid)', 'public.eva_user_work_history(uuid,uuid)',
      'public.eva_user_field_mode_set(uuid,uuid,boolean,text)',
      'public.eva_user_employment_set(uuid,uuid,text,date,text,text)']) f(sig)
     where has_function_privilege('anon', f.sig, 'EXECUTE')
        or not has_function_privilege('authenticated', f.sig, 'EXECUTE')),
  'RPCs: EXECUTE para authenticated e nunca para anon');
select ok(not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name),
         unnest(array['private.eva_user_work_can_read(uuid)', 'private.eva_user_work_assert_write(uuid,uuid)']) f(sig)
     where has_function_privilege(r.role_name, f.sig, 'EXECUTE')),
  'guardas private sem EXECUTE para os papéis da API');
select ok(not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('eva_user_work_profile_list', 'eva_user_work_history',
       'eva_user_field_mode_set', 'eva_user_employment_set')
       and not (p.prosecdef and coalesce(p.proconfig, '{}') @> array['search_path=""'])),
  'RPCs são SECURITY DEFINER com search_path vazio');

-- Antes: vendedora interna pelo portal não é PAP.
select is(private.eva_sale_audit_applies('ce100000-0000-4000-8000-00000000000a', null, 'seller_portal',
    'ce000000-0000-4000-8000-000000000004'), false,
  'antes do PAP: venda pelo portal da vendedora interna não é auditada');

-- ── Flag desligada trava leitura e escrita ───────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"ce000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;
select throws_ok($$ select public.eva_user_work_profile_list('ce100000-0000-4000-8000-00000000000a') $$,
  '42501', null, 'flag OFF: listagem recusada');
select throws_ok($$ select public.eva_user_field_mode_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', true) $$,
  '0A000', null, 'flag OFF: escrita recusada (0A000)');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('ce100000-0000-4000-8000-00000000000a', 'eva.users_employment_link', true),
  ('ce100000-0000-4000-8000-00000000000b', 'eva.users_employment_link', true)
on conflict (empresa_id, flag_key) do update set enabled = true;

-- ── C-Level edita ────────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"ce000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;
select is((public.eva_user_work_profile_list('ce100000-0000-4000-8000-00000000000a') ->> 'canEdit'), 'true',
  'C-Level: canEdit = true');
select is((select u ->> 'fieldEnabled' from jsonb_array_elements(
      public.eva_user_work_profile_list('ce100000-0000-4000-8000-00000000000a') -> 'users') u
    where u ->> 'userId' = 'ce000000-0000-4000-8000-000000000004'), 'false',
  'C-Level vê a vendedora com PAP desligado');
select is(public.eva_user_field_mode_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', true, 'Vai fazer porta a porta') ->> 'workMode', 'field',
  'C-Level liga o PAP (work_mode = field)');
select is(public.eva_user_employment_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', 'pj', date '2026-01-10', '11.222.333/0001-81', 'Contrato PJ')
    -> 'employment' ->> 'cnpj', '11222333000181',
  'C-Level grava vínculo PJ com CNPJ só em dígitos');
select throws_ok($$ select public.eva_user_employment_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', 'PJ', date '2026-01-10', '11111111111111') $$,
  '22023', null, 'CNPJ com dígitos repetidos é recusado');
select throws_ok($$ select public.eva_user_employment_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', 'ESTAGIO', date '2026-01-10') $$,
  '22023', null, 'tipo fora de CLT/PJ/MEI é recusado');
select is(public.eva_user_employment_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', 'CLT', date '2026-02-01', '11.222.333/0001-81')
    -> 'employment' ->> 'cnpj', null,
  'CLT descarta o CNPJ');
select is(public.eva_user_employment_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', 'CLT', date '2026-02-01') ->> 'status', 'unchanged',
  'mesmo vínculo de novo: unchanged, sem histórico');
select throws_ok($$ select public.eva_user_field_mode_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000005', true) $$,
  '22023', null, 'PAP recusado para quem não tem perfil de vendedor');
select throws_ok($$ select public.eva_user_employment_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000003', 'PJ', date '2026-01-10') $$,
  '22023', null, 'usuário de outra empresa é recusado (not_member)');
reset role;

-- Ligar o PAP faz a auditoria valer para a venda pelo portal.
select is((select work_mode from private.eva_sales_seller_profiles
            where empresa_id = 'ce100000-0000-4000-8000-00000000000a'
              and seller_user_id = 'ce000000-0000-4000-8000-000000000004'), 'field',
  'perfil de vendedor gravado com work_mode = field');
select is(private.eva_sale_audit_applies('ce100000-0000-4000-8000-00000000000a', null, 'seller_portal',
    'ce000000-0000-4000-8000-000000000004'), true,
  'com PAP: venda pelo portal passa na eva_sale_audit_applies');
select is((select employment_type from private.eva_sales_seller_profiles
            where empresa_id = 'ce100000-0000-4000-8000-00000000000a'
              and seller_user_id = 'ce000000-0000-4000-8000-000000000004'), 'CLT',
  'employment_type da comissão não é tocado');
select is((select string_agg(kind || ':' || coalesce(after_state ->> 'workMode', after_state ->> 'type')
                               || ':' || actor_user_id::text, ',' order by seq)
             from private.eva_user_work_link_events
            where user_id = 'ce000000-0000-4000-8000-000000000004'),
  'field_mode:field:ce000000-0000-4000-8000-000000000001,employment:PJ:ce000000-0000-4000-8000-000000000001,employment:CLT:ce000000-0000-4000-8000-000000000001',
  'histórico grava as 3 alterações com o C-Level como autor');
select throws_ok($$ delete from private.eva_user_work_link_events $$, '42501', null,
  'histórico é só de inclusão (delete bloqueado)');
select throws_ok($$ update private.eva_user_work_link_events set reason = 'x' $$, '42501', null,
  'histórico é só de inclusão (update bloqueado)');

-- ── Franquia A lê e não edita ────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"ce000000-0000-4000-8000-000000000002"}', true);
set local role authenticated;
select is((select (r ->> 'canEdit') || '|' || (u -> 'employment' ->> 'type')
             from (select public.eva_user_work_profile_list('ce100000-0000-4000-8000-00000000000a') r) x,
                  jsonb_array_elements(x.r -> 'users') u
            where u ->> 'userId' = 'ce000000-0000-4000-8000-000000000004'), 'false|CLT',
  'franquia A vê o vínculo dos seus usuários, sem edição');
select is(jsonb_array_length(public.eva_user_work_history('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004')), 3,
  'franquia A lê o histórico dos seus usuários');
select throws_ok($$ select public.eva_user_employment_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', 'PJ', date '2026-01-10') $$,
  '42501', null, 'franquia não altera o vínculo');
select throws_ok($$ select public.eva_user_field_mode_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', false) $$,
  '42501', null, 'franquia não liga nem desliga o PAP');
reset role;

-- Vendedora de A sem org.manage não lê.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"ce000000-0000-4000-8000-000000000004"}', true);
set local role authenticated;
select throws_ok($$ select public.eva_user_work_profile_list('ce100000-0000-4000-8000-00000000000a') $$,
  '42501', null, 'vendedor sem org.manage não lê a listagem');
reset role;
-- Gestor de A com vínculo inativo não lê.
update public.crm_empresa_members set active = false
 where empresa_id = 'ce100000-0000-4000-8000-00000000000a' and user_id = 'ce000000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"ce000000-0000-4000-8000-000000000002"}', true);
set local role authenticated;
select throws_ok($$ select public.eva_user_work_profile_list('ce100000-0000-4000-8000-00000000000a') $$,
  '42501', null, 'gestor com vínculo inativo não lê');
reset role;

-- ── Franquia B não lê A ──────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"ce000000-0000-4000-8000-000000000003"}', true);
set local role authenticated;
select throws_ok($$ select public.eva_user_work_profile_list('ce100000-0000-4000-8000-00000000000a') $$,
  '42501', null, 'outra franquia não lê a listagem');
select throws_ok($$ select public.eva_user_work_history('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004') $$,
  '42501', null, 'outra franquia não lê o histórico');
reset role;

-- ── Desligar o PAP volta à modalidade anterior ───────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"ce000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;
select is(public.eva_user_field_mode_set('ce100000-0000-4000-8000-00000000000a',
    'ce000000-0000-4000-8000-000000000004', false) ->> 'workMode', 'internal',
  'desligar o PAP volta para internal');
reset role;

select * from finish();
rollback;
