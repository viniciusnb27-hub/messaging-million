-- Pente fino 09/11 (lote RLS v2, 20261117400000): a Diretoria de uma empresa não troca a carteira já
-- gravada de quem tem ordem aberta em outra empresa; primeira gravação e troca sem ordem aberta lá
-- seguem livres. Sintético; tudo volta no rollback.
begin;

create extension if not exists pgtap with schema extensions;
select plan(8);

-- Empresa A (10) e B (11). 01 é C-Level de A.
-- 03: franqueado sem vínculo de membro, com ordem aberta em A, sem carteira.
-- 04: vendedor só de commercial_team, com ordem aberta em A, com carteira.
-- 05: ativo em A e B, com carteira, ordem de B já encerrada.
-- 06: ativo em A e B, com carteira, ordem aberta em B.
-- 07: ativo em A e B, sem carteira, ordem aberta em B.
set local session_replication_role = replica;
insert into auth.users (id) values
  ('fe190000-0000-0000-0000-000000000001'),
  ('fe190000-0000-0000-0000-000000000003'),
  ('fe190000-0000-0000-0000-000000000004'),
  ('fe190000-0000-0000-0000-000000000005'),
  ('fe190000-0000-0000-0000-000000000006'),
  ('fe190000-0000-0000-0000-000000000007')
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('fe190000-0000-0000-0000-000000000001', 'V2 Diretoria', 'v2-owner@example.test', true),
  ('fe190000-0000-0000-0000-000000000003', 'V2 Franqueado', 'v2-franchise@example.test', true),
  ('fe190000-0000-0000-0000-000000000004', 'V2 Equipe', 'v2-team@example.test', true),
  ('fe190000-0000-0000-0000-000000000005', 'V2 Duas sem ordem', 'v2-both-closed@example.test', true),
  ('fe190000-0000-0000-0000-000000000006', 'V2 Duas com ordem', 'v2-both-open@example.test', true),
  ('fe190000-0000-0000-0000-000000000007', 'V2 Duas primeira', 'v2-both-first@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('fe190000-0000-0000-0000-000000000010', 'V2 A', 'v2-pente-a', true),
  ('fe190000-0000-0000-0000-000000000011', 'V2 B', 'v2-pente-b', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000005', 'seller', '{}'::jsonb, true),
  ('fe190000-0000-0000-0000-000000000011', 'fe190000-0000-0000-0000-000000000005', 'seller', '{}'::jsonb, true),
  ('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000006', 'seller', '{}'::jsonb, true),
  ('fe190000-0000-0000-0000-000000000011', 'fe190000-0000-0000-0000-000000000006', 'seller', '{}'::jsonb, true),
  ('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000007', 'seller', '{}'::jsonb, true),
  ('fe190000-0000-0000-0000-000000000011', 'fe190000-0000-0000-0000-000000000007', 'seller', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = excluded.active;
insert into public.commercial_teams (id, empresa_id, name, supervisor_user_id, active) values
  ('fe190000-0000-0000-0000-000000000020', 'fe190000-0000-0000-0000-000000000010', 'V2 Team', 'fe190000-0000-0000-0000-000000000003', true);
insert into public.commercial_team_members (team_id, seller_user_id, active) values
  ('fe190000-0000-0000-0000-000000000020', 'fe190000-0000-0000-0000-000000000004', true);
insert into private.eva_business_units (id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent,
  external_share_bps, franchise_owner_user_id, source_commercial_team_id, active) values
  ('fe190000-0000-0000-0000-000000000021', 'fe190000-0000-0000-0000-000000000010', 'v2-pente-u1', 'V2 Unidade',
   'franchise_external', 'management_only', 0, 3000, 'fe190000-0000-0000-0000-000000000003',
   'fe190000-0000-0000-0000-000000000020', true);
insert into private.eva_finance_governance_members (empresa_id, user_id, governance_role, active, seeded_by) values
  ('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000001', 'c_level', true, 'pgtap')
on conflict (empresa_id, user_id) do update set active = true;
insert into private.eva_billing_providers (code, name) values ('bank_test', 'Banco de teste')
  on conflict (code) do nothing;
insert into public.eva_bank_accounts (id, owner_kind, user_id, provider, environment, wallet_id, status) values
  ('fe190000-0000-0000-0000-000000000043', 'person', 'fe190000-0000-0000-0000-000000000003', null, null, null, 'pending_validation'),
  ('fe190000-0000-0000-0000-000000000044', 'person', 'fe190000-0000-0000-0000-000000000004', 'bank_test', 'production', 'v2-old-4', 'active'),
  ('fe190000-0000-0000-0000-000000000045', 'person', 'fe190000-0000-0000-0000-000000000005', 'bank_test', 'production', 'v2-old-5', 'active'),
  ('fe190000-0000-0000-0000-000000000046', 'person', 'fe190000-0000-0000-0000-000000000006', 'bank_test', 'production', 'v2-old-6', 'active'),
  ('fe190000-0000-0000-0000-000000000047', 'person', 'fe190000-0000-0000-0000-000000000007', null, null, null, 'pending_validation');
insert into public.eva_finance_payouts (
  id, empresa_id, beneficiary_user_id, amount_cents, status, wallet_entry_id, quorum_required, idempotency_key
) values
  ('fe190000-0000-0000-0000-000000000053', 'fe190000-0000-0000-0000-000000000010',
   'fe190000-0000-0000-0000-000000000003', 1000, 'requested', 'fe190000-0000-0000-0000-000000000063', 1, 'eva-payout:v2-a-3'),
  ('fe190000-0000-0000-0000-000000000054', 'fe190000-0000-0000-0000-000000000010',
   'fe190000-0000-0000-0000-000000000004', 1000, 'requested', 'fe190000-0000-0000-0000-000000000064', 1, 'eva-payout:v2-a-4'),
  ('fe190000-0000-0000-0000-000000000055', 'fe190000-0000-0000-0000-000000000011',
   'fe190000-0000-0000-0000-000000000005', 1000, 'cancelled', 'fe190000-0000-0000-0000-000000000065', 1, 'eva-payout:v2-b-5'),
  ('fe190000-0000-0000-0000-000000000056', 'fe190000-0000-0000-0000-000000000011',
   'fe190000-0000-0000-0000-000000000006', 1000, 'requested', 'fe190000-0000-0000-0000-000000000066', 1, 'eva-payout:v2-b-6'),
  ('fe190000-0000-0000-0000-000000000057', 'fe190000-0000-0000-0000-000000000011',
   'fe190000-0000-0000-0000-000000000007', 1000, 'requested', 'fe190000-0000-0000-0000-000000000067', 1, 'eva-payout:v2-b-7');
set local session_replication_role = origin;

select set_config('request.jwt.claims',
  json_build_object('sub', 'fe190000-0000-0000-0000-000000000001', 'role', 'authenticated')::text, true);
set local role authenticated;

-- Ataque: a Diretoria de A troca a carteira de quem tem ordem aberta em B.
select throws_ok(
  $$select public.eva_bank_person_wallet_set('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000006', 'bank_test', 'production', 'v2-new-6', 'Trocar carteira de quem recebe de B')$$,
  '42501', 'bank_wallet_other_empresa_open_orders', 'não troca a carteira de quem tem ordem aberta em outra empresa'
);

-- Caminho legítimo.
select is(
  public.eva_bank_person_wallet_set('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000005', 'bank_test', 'production', 'v2-new-5', 'Troca sem ordem aberta em B') ->> 'status',
  'active',
  'ativo em duas empresas, sem ordem aberta na outra: a troca passa'
);
select is(
  public.eva_bank_person_wallet_set('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000007', 'bank_test', 'production', 'v2-new-7', 'Primeira carteira') ->> 'status',
  'active',
  'ativo em duas empresas com ordem aberta na outra: a primeira gravação passa'
);
select is(
  public.eva_bank_person_wallet_set('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000003', 'bank_test', 'production', 'v2-new-3', 'Carteira do franqueado') ->> 'status',
  'active',
  'franqueado com ordem na empresa recebe a primeira carteira'
);
select is(
  public.eva_bank_person_wallet_set('fe190000-0000-0000-0000-000000000010', 'fe190000-0000-0000-0000-000000000004', 'bank_test', 'production', 'v2-new-4', 'Troca da equipe comercial') ->> 'status',
  'active',
  'vendedor de commercial_team com ordem aberta só nesta empresa troca a carteira'
);
reset role;

select is(
  (select a.wallet_id from public.eva_bank_accounts a where a.id = 'fe190000-0000-0000-0000-000000000046'),
  'v2-old-6',
  'a carteira recusada fica como estava'
);
select is(
  (select a.wallet_id from public.eva_bank_accounts a where a.id = 'fe190000-0000-0000-0000-000000000045'),
  'v2-new-5',
  'a troca permitida grava a carteira nova'
);
select is(
  (select count(*)::integer from private.eva_bank_account_events e
    where e.bank_account_id = 'fe190000-0000-0000-0000-000000000046'),
  0,
  'a recusa não deixa evento na trilha'
);

select * from finish();
rollback;
