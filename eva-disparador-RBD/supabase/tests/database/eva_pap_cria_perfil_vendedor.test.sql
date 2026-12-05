-- 20261115720000: ligar o PAP cria o perfil de vendedor quando falta (com o vínculo registrado).
-- Sem vínculo a RPC recusa (employment_link_missing); sem perfil e desligar não cria nada; o vínculo
-- grava o employment_type só na criação; só o C-Level dono altera. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
-- C: C-Level dono. G: gestor da empresa (não é C-Level). P1: membro sem perfil, com vínculo PJ.
-- P2: membro sem perfil e sem vínculo.
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('cf000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'cf-clevel@example.invalid', now(), now()),
  ('cf000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'cf-g@example.invalid', now(), now()),
  ('cf000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'cf-p1@example.invalid', now(), now()),
  ('cf000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'cf-p2@example.invalid', now(), now()),
  ('cf000000-0000-4000-8000-000000000005', 'authenticated', 'authenticated', 'cf-p3@example.invalid', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('cf000000-0000-4000-8000-000000000001', 'Dono CLevel', true),
  ('cf000000-0000-4000-8000-000000000002', 'Gestor', true),
  ('cf000000-0000-4000-8000-000000000003', 'Paula Sem Perfil', true),
  ('cf000000-0000-4000-8000-000000000004', 'Pedro Sem Vinculo', true),
  ('cf000000-0000-4000-8000-000000000005', 'Inês Inativa', true)
on conflict (id) do update set name = excluded.name, active = true;

set local session_replication_role = replica;
insert into public.user_roles(user_id, role) values
  ('cf000000-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'cf000000-0000-4000-8000-000000000001', 'Synthetic PAP perfil test')
on conflict (singleton) do update set user_id = excluded.user_id, active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('cf100000-0000-4000-8000-00000000000a', 'CF empresa A', 'cf-empresa-a', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('cf100000-0000-4000-8000-00000000000a', 'cf000000-0000-4000-8000-000000000002', 'admin', true),
  ('cf100000-0000-4000-8000-00000000000a', 'cf000000-0000-4000-8000-000000000003', 'seller', true),
  ('cf100000-0000-4000-8000-00000000000a', 'cf000000-0000-4000-8000-000000000004', 'seller', true),
  ('cf100000-0000-4000-8000-00000000000a', 'cf000000-0000-4000-8000-000000000005', 'seller', false);
set local session_replication_role = origin;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('cf100000-0000-4000-8000-00000000000a', 'eva.users_employment_link', true)
on conflict (empresa_id, flag_key) do update set enabled = true;

-- ── Não C-Level ──────────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf000000-0000-4000-8000-000000000002"}', true);
set local role authenticated;
select throws_ok($$ select public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000003', true) $$,
  '42501', null, 'não C-Level não liga o PAP (42501)');
reset role;

-- ── C-Level ──────────────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;

-- Sem vínculo: recusa e não cria perfil.
select throws_ok($$ select public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000004', true) $$,
  '22023', 'Marque o vínculo (CLT, PJ ou MEI) antes de ligar o PAP.',
  'sem vínculo: PAP recusado com a mensagem do vínculo');

-- Sem perfil e desligar: unchanged, nada criado.
select is(public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000004', false) ->> 'status', 'unchanged',
  'sem perfil e desligar: unchanged');

-- Com vínculo: cria o perfil.
select is(public.eva_user_employment_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000003', 'PJ', date '2026-01-10', '11.222.333/0001-81') ->> 'status',
  'updated', 'C-Level registra o vínculo PJ de quem não tem perfil');
select is(public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000003', true, 'Vai fazer porta a porta') ->> 'profileCreated', 'true',
  'com vínculo: ligar o PAP cria o perfil de vendedor');

-- Membro inativo com vínculo: perfil não é criado.
select is(public.eva_user_employment_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000005', 'CLT', date '2026-01-10') ->> 'status', 'updated',
  'C-Level registra o vínculo do membro inativo');
select throws_ok($$ select public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000005', true) $$,
  '22023', 'Só é possível criar o perfil de vendedor de membro ativo.',
  'membro inativo: perfil não é criado');

-- Vínculo muda depois: o perfil criado não é tocado (comissão não muda retroativamente).
select is(public.eva_user_employment_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000003', 'MEI', date '2026-02-01', '11.222.333/0001-81') ->> 'status',
  'updated', 'C-Level troca o vínculo para MEI');

-- Desligar volta para interno.
select is(public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000003', false) ->> 'workMode', 'internal',
  'desligar o PAP volta para interno');
reset role;

select is((select count(*)::int from private.eva_sales_seller_profiles
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and seller_user_id = 'cf000000-0000-4000-8000-000000000004'), 0,
  'recusa e unchanged não criaram perfil');
select is((select count(*)::int from private.eva_sales_seller_profiles
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and seller_user_id = 'cf000000-0000-4000-8000-000000000003' and active), 1,
  'perfil criado está ativo');
select is((select employment_type from private.eva_sales_seller_profiles
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and seller_user_id = 'cf000000-0000-4000-8000-000000000003'), 'pj',
  'employment_type do perfil fica o da criação; trocar o vínculo depois não o sincroniza');
select is((select before_state from private.eva_user_work_link_events
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and user_id = 'cf000000-0000-4000-8000-000000000003' and kind = 'field_mode'
            order by seq limit 1), '{"workMode": null}'::jsonb,
  'histórico da criação: before_state com workMode nulo');
select is((select after_state ->> 'workMode' from private.eva_user_work_link_events
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and user_id = 'cf000000-0000-4000-8000-000000000003' and kind = 'field_mode'
            order by seq limit 1), 'field',
  'histórico da criação: after_state field');
select is((select count(*)::int from private.eva_user_work_link_events
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and user_id = 'cf000000-0000-4000-8000-000000000004'), 0,
  'recusa e unchanged não gravaram histórico');

-- Perfil criado vale para a auditoria quando o PAP está ligado.
set local role authenticated;
select lives_ok($$ select public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000003', true) $$,
  'C-Level liga o PAP de novo no perfil já criado');
reset role;
select is(private.eva_sale_audit_applies('cf100000-0000-4000-8000-00000000000a', null, 'seller_portal',
    'cf000000-0000-4000-8000-000000000003'), true,
  'PAP ligado no perfil criado: venda pelo portal é auditada');

-- ── Unidade de negócio do perfil criado ──────────────────────────────────────────────────
-- Uma BU ativa: o perfil novo recebe a unidade. Duas ou mais: fica NULL e a lista avisa.
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('cf000000-0000-4000-8000-000000000006', 'authenticated', 'authenticated', 'cf-p4@example.invalid', now(), now()),
  ('cf000000-0000-4000-8000-000000000007', 'authenticated', 'authenticated', 'cf-p5@example.invalid', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('cf000000-0000-4000-8000-000000000006', 'Paulo BU Unica', true),
  ('cf000000-0000-4000-8000-000000000007', 'Pietra BU Varias', true)
on conflict (id) do update set name = excluded.name, active = true;
set local session_replication_role = replica;
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('cf100000-0000-4000-8000-00000000000a', 'cf000000-0000-4000-8000-000000000006', 'seller', true),
  ('cf100000-0000-4000-8000-00000000000a', 'cf000000-0000-4000-8000-000000000007', 'seller', true);
insert into private.eva_business_units(id, empresa_id, code, name, unit_type) values
  ('cf800000-0000-4000-8000-000000000001', 'cf100000-0000-4000-8000-00000000000a', 'cf-bu1', 'CF BU 1', 'corporate_owned');
set local session_replication_role = origin;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"cf000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;
select lives_ok($$ select public.eva_user_employment_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000006', 'CLT', date '2026-01-10') $$, 'vínculo CLT do usuário P4');
select lives_ok($$ select public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000006', true) $$, 'PAP ligado para P4 (uma só BU)');
reset role;
select is((select business_unit_id from private.eva_sales_seller_profiles
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and seller_user_id = 'cf000000-0000-4000-8000-000000000006'),
  'cf800000-0000-4000-8000-000000000001'::uuid,
  'empresa com uma só BU ativa: perfil criado recebe a unidade');

set local session_replication_role = replica;
insert into private.eva_business_units(id, empresa_id, code, name, unit_type) values
  ('cf800000-0000-4000-8000-000000000002', 'cf100000-0000-4000-8000-00000000000a', 'cf-bu2', 'CF BU 2', 'corporate_owned');
set local session_replication_role = origin;
set local role authenticated;
select lives_ok($$ select public.eva_user_employment_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000007', 'CLT', date '2026-01-10') $$, 'vínculo CLT do usuário P5');
select lives_ok($$ select public.eva_user_field_mode_set('cf100000-0000-4000-8000-00000000000a',
    'cf000000-0000-4000-8000-000000000007', true) $$, 'PAP ligado para P5 (várias BUs)');
select is((select u ->> 'businessUnitMissing' from jsonb_array_elements(
      public.eva_user_work_profile_list('cf100000-0000-4000-8000-00000000000a') -> 'users') u
    where u ->> 'userId' = 'cf000000-0000-4000-8000-000000000007'), 'true',
  'várias BUs: a lista avisa businessUnitMissing no perfil criado sem unidade');
select is((select u ->> 'businessUnitMissing' from jsonb_array_elements(
      public.eva_user_work_profile_list('cf100000-0000-4000-8000-00000000000a') -> 'users') u
    where u ->> 'userId' = 'cf000000-0000-4000-8000-000000000006'), 'false',
  'perfil com unidade: sem aviso');
reset role;
select is((select business_unit_id from private.eva_sales_seller_profiles
            where empresa_id = 'cf100000-0000-4000-8000-00000000000a'
              and seller_user_id = 'cf000000-0000-4000-8000-000000000007'),
  null::uuid, 'empresa com várias BUs ativas: perfil criado fica sem unidade');

select * from finish();
rollback;
