begin;

create extension if not exists pgtap with schema extensions;
select plan(25);

-- Fixture-only identifiers; everything rolls back with this transaction.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('f2c00000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'centros-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f2c00000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'centros-operator@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('f2c00000-0000-0000-0000-000000000001', 'Centros Owner', 'centros-owner@example.test', true),
  ('f2c00000-0000-0000-0000-000000000002', 'Centros Operator', 'centros-operator@example.test', true)
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active) values
  ('f2c00000-0000-0000-0000-000000000010', 'Centros Tenant A', 'centros-tenant-a', true),
  ('f2c00000-0000-0000-0000-000000000020', 'Centros Tenant B', 'centros-tenant-b', true)
on conflict (id) do update set active = true;

-- O dono é membro só da empresa A.
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('f2c00000-0000-0000-0000-000000000010', 'f2c00000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('f2c00000-0000-0000-0000-000000000010', 'f2c00000-0000-0000-0000-000000000002', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = excluded.active;

insert into public.user_roles (user_id, role) values
  ('f2c00000-0000-0000-0000-000000000001', 'c_level'),
  ('f2c00000-0000-0000-0000-000000000002', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f2c00000-0000-0000-0000-000000000001', true, 'f2c00000-0000-0000-0000-000000000001', 'centros pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

insert into public.eva_product_catalog(product_key, name) values ('f2-centros-produto', 'Produto do teste de centros')
on conflict (product_key) do nothing;

insert into private.eva_finance_chart_accounts(empresa_id, code, name, account_group, dre_section, version) values
  ('f2c00000-0000-0000-0000-000000000010', '1.01', 'Receita recorrente', 'revenue', 'gross_revenue', 1),
  ('f2c00000-0000-0000-0000-000000000010', '2.01', 'Impostos sobre receita', 'deduction', 'deductions', 1)
on conflict (empresa_id, code, version) do nothing;

-- Centro de outra empresa, para provar o isolamento do rateio.
insert into private.eva_finance_centers(id, empresa_id, center_kind, code, name)
values ('f2c00000-0000-0000-0000-000000000099', 'f2c00000-0000-0000-0000-000000000020', 'cost', 'telemedicina', 'Telemedicina B');

-- Estrutura e grants.
select has_table('private', 'eva_finance_cost_allocations', 'tabela de rateio existe');
select has_trigger('public', 'eva_finance_payables', 'eva_finance_payables_fill_cost_center', 'trigger de centro nas contas a pagar');
select ok(
  not has_function_privilege('anon', 'public.eva_finance_cost_center_result(uuid,date)', 'execute'),
  'anon não lê o resultado por centro'
);
select ok(
  not has_function_privilege('anon', 'public.eva_finance_cost_allocation_set(uuid,text,jsonb)', 'execute'),
  'anon não grava rateio'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_finance_cost_allocations', 'select'),
  'cliente não lê a tabela de rateio direto'
);
select ok(
  not has_function_privilege('authenticated', 'private.eva_finance_payable_fill_cost_center()', 'execute'),
  'cliente não executa a função do trigger'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.finance_cost_centers'),
  false, 'flag nasce desligada'
);

-- Quem não é o dono não cria centros.
select set_config('request.jwt.claims', '{"sub":"f2c00000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_finance_cost_center_setup_defaults('f2c00000-0000-0000-0000-000000000010')$$,
  '42501', 'revenda_owner_required', 'operador não cria centros'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"f2c00000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  jsonb_array_length(public.eva_finance_cost_center_setup_defaults('f2c00000-0000-0000-0000-000000000010')->'centers'),
  5, 'dono cria os cinco centros padrão'
);
select is(
  jsonb_array_length(public.eva_finance_cost_center_setup_defaults('f2c00000-0000-0000-0000-000000000010')->'centers'),
  5, 'criar de novo é idempotente'
);
select throws_ok(
  $$select public.eva_finance_cost_center_result('f2c00000-0000-0000-0000-000000000020', date '2026-09-01')$$,
  '42501', 'revenda_owner_required', 'dono não lê empresa da qual não é membro'
);
reset role;

select is(
  (select a.share_bps from private.eva_finance_cost_allocations a
     join private.eva_finance_centers c on c.id = a.center_id
    where a.empresa_id = 'f2c00000-0000-0000-0000-000000000010' and a.supplier_key = 'lsx_invoice' and c.code = 'telemedicina'),
  10000, 'rateio inicial: LSX 100% Telemedicina'
);

-- Os ids vêm antes da troca de papel: authenticated não lê o schema private.
select max(id::text) filter (where code = 'corporativo') as center_corporativo,
       max(id::text) filter (where code = 'telemedicina') as center_telemedicina,
       max(id::text) filter (where code = 'mobipedidos') as center_mobipedidos
  from private.eva_finance_centers where empresa_id = 'f2c00000-0000-0000-0000-000000000010' \gset
set local role authenticated;
select throws_ok(
  format($$select public.eva_finance_cost_allocation_set('f2c00000-0000-0000-0000-000000000010', 'infra_github',
    '[{"centerId":"%s","shareBps":9000}]'::jsonb)$$,
    :'center_corporativo'),
  '23514', 'cost_allocation_sum_invalid', 'rateio que não soma 10000 é recusado'
);
select throws_ok(
  $$select public.eva_finance_cost_allocation_set('f2c00000-0000-0000-0000-000000000010', 'infra_github',
    '[{"centerId":"f2c00000-0000-0000-0000-000000000099","shareBps":10000}]'::jsonb)$$,
  '22023', 'cost_allocation_center_invalid', 'centro de outra empresa é recusado'
);
select lives_ok(
  format($$select public.eva_finance_cost_allocation_set('f2c00000-0000-0000-0000-000000000010', 'infra_github',
    '[{"centerId":"%s","shareBps":5000},{"centerId":"%s","shareBps":3000},{"centerId":"%s","shareBps":2000}]'::jsonb)$$,
    :'center_corporativo',
    :'center_telemedicina',
    :'center_mobipedidos'),
  'rateio 50/30/20 do GitHub é aceito'
);
select lives_ok(
  $$select public.eva_finance_cost_center_save('f2c00000-0000-0000-0000-000000000010', 'telemedicina',
    'Telemedicina (MobiMedical)', true, array['f2-centros-produto'])$$,
  'produto passa a levar receita para Telemedicina'
);
select throws_ok(
  $$select public.eva_finance_cost_center_save('f2c00000-0000-0000-0000-000000000010', 'corporativo',
    'Corporativo / Infra compartilhada', false, array[]::text[])$$,
  '23503', 'cost_center_in_use', 'centro com rateio não pode ser desativado'
);
reset role;

-- A soma é garantida no banco, mesmo fora da RPC.
set constraints private.eva_finance_cost_allocations_sum_check immediate;
select throws_ok(
  format($$insert into private.eva_finance_cost_allocations(empresa_id, supplier_key, center_id, share_bps)
    values ('f2c00000-0000-0000-0000-000000000010', 'infra_teste', '%s', 6000)$$,
    (select id from private.eva_finance_centers where empresa_id = 'f2c00000-0000-0000-0000-000000000010' and code = 'freemobi')),
  '23514', 'cost_allocation_sum_invalid', 'linha solta que não fecha 10000 é recusada'
);
set constraints private.eva_finance_cost_allocations_sum_check deferred;

-- Flag desligada: o trigger não preenche nada.
insert into public.eva_finance_payables(empresa_id, description, due_date, amount_cents, competence_date, legacy_source, legacy_id)
values ('f2c00000-0000-0000-0000-000000000010', 'GitHub 2026-08', date '2026-09-05', 500, date '2026-08-01', 'infra_github', '2026-08');
select is(
  (select cost_center_id from public.eva_finance_payables
    where empresa_id = 'f2c00000-0000-0000-0000-000000000010' and legacy_source = 'infra_github' and legacy_id = '2026-08'),
  null, 'flag desligada: centro fica vazio'
);

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f2c00000-0000-0000-0000-000000000010', 'eva.finance_cost_centers', true);

insert into public.eva_finance_payables(empresa_id, description, due_date, amount_cents, competence_date, legacy_source, legacy_id)
values ('f2c00000-0000-0000-0000-000000000010', 'GitHub 2026-09', date '2026-10-05', 10001, date '2026-09-01', 'infra_github', '2026-09');
select is(
  (select c.code from public.eva_finance_payables p join private.eva_finance_centers c on c.id = p.cost_center_id
    where p.empresa_id = 'f2c00000-0000-0000-0000-000000000010' and p.legacy_source = 'infra_github' and p.legacy_id = '2026-09'),
  'corporativo', 'flag ligada: centro de maior fatia é preenchido'
);

insert into public.eva_finance_payables(empresa_id, description, due_date, amount_cents, competence_date, legacy_source, legacy_id, cost_center_id)
values ('f2c00000-0000-0000-0000-000000000010', 'LSX 2026-09', date '2026-09-25', 345000, date '2026-09-01', 'lsx_invoice', '2026-09',
  (select id from private.eva_finance_centers where empresa_id = 'f2c00000-0000-0000-0000-000000000010' and code = 'freemobi'));
select is(
  (select c.code from public.eva_finance_payables p join private.eva_finance_centers c on c.id = p.cost_center_id
    where p.empresa_id = 'f2c00000-0000-0000-0000-000000000010' and p.legacy_source = 'lsx_invoice' and p.legacy_id = '2026-09'),
  'freemobi', 'centro informado nunca é trocado'
);

-- Conta sem fornecedor nem centro fica "sem centro".
insert into public.eva_finance_payables(empresa_id, description, due_date, amount_cents, competence_date)
values ('f2c00000-0000-0000-0000-000000000010', 'Despesa avulsa', date '2026-09-10', 700, date '2026-09-01');

-- Razão: receita do produto mapeado vai para Telemedicina; a sem produto fica sem centro.
insert into private.eva_finance_management_entries(
  empresa_id, event_key, line_key, entry_date, competence_month, account_code, direction, amount_cents, product_key, source_entity_type
) values
  ('f2c00000-0000-0000-0000-000000000010', 'f2:rev:1', 'revenue', date '2026-09-10', date '2026-09-01', '1.01', 'credit', 50000, 'f2-centros-produto', 'f2_fixture'),
  ('f2c00000-0000-0000-0000-000000000010', 'f2:rev:2', 'revenue', date '2026-09-11', date '2026-09-01', '1.01', 'credit', 7000, null, 'f2_fixture');

set local role authenticated;
select is(
  (select (c->>'costCents')::bigint from jsonb_array_elements(
     public.eva_finance_cost_center_result('f2c00000-0000-0000-0000-000000000010', date '2026-09-15')->'centers') c
    where c->>'code' = 'corporativo'),
  5001::bigint, 'arredondamento do rateio vai para a maior fatia'
);
select is(
  (select sum((c->>'costCents')::bigint)::bigint from jsonb_array_elements(
     public.eva_finance_cost_center_result('f2c00000-0000-0000-0000-000000000010', date '2026-09-15')->'centers') c)
  +(public.eva_finance_cost_center_result('f2c00000-0000-0000-0000-000000000010', date '2026-09-15')->'unassigned'->>'costCents')::bigint,
  (10001 + 345000 + 700)::bigint, 'custo rateado + sem centro bate com as contas do mês'
);
select is(
  (select c->>'revenueCents' from jsonb_array_elements(
     public.eva_finance_cost_center_result('f2c00000-0000-0000-0000-000000000010', date '2026-09-15')->'centers') c
    where c->>'code' = 'telemedicina'),
  '50000', 'receita do produto mapeado vai para Telemedicina'
);
select is(
  public.eva_finance_cost_center_result('f2c00000-0000-0000-0000-000000000010', date '2026-09-15')->'unassigned'->>'revenueCents',
  '7000', 'receita sem centro não é espalhada'
);
reset role;

select * from finish();
rollback;
