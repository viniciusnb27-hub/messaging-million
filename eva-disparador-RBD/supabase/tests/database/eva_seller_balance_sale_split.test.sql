begin;

create extension if not exists pgtap with schema extensions;
select plan(12);

select has_table('private', 'eva_sale_split_entries', 'split por pagamento existe');
select is(
  (select c.relrowsecurity and c.relforcerowsecurity
     from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'private' and c.relname = 'eva_sale_split_entries'),
  true, 'split com RLS forçada'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_sale_split_entries', 'select'),
  'cliente não lê o split direto'
);
select ok(
  not has_function_privilege('anon', 'public.eva_seller_balance_boxes(uuid)', 'execute'),
  'anon não lê caixinhas'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_seller_balance_boxes(uuid)', 'execute'),
  'usuário logado lê as próprias caixinhas'
);
select ok(
  not has_function_privilege('anon', 'public.eva_sale_split_month(uuid, date)', 'execute'),
  'anon não lê o split do mês'
);
select ok(
  not has_function_privilege('authenticated', 'private.eva_sale_split_record(uuid)', 'execute'),
  'cliente não grava split'
);

-- Fixtures sintéticas. Gatilhos e FKs ficam desligados só para o teste da conta do split.
set local session_replication_role = replica;
insert into private.eva_sale_split_entries (
  empresa_id, business_unit_id, share_entry_id, payment_id, contract_id, competence_month,
  gross_cents, tax_cents, lsx_cents, seller_cents, franchise_share_cents, franchise_net_cents, yatta_cents
) values (
  'cc000000-0000-0000-0000-000000000001', 'cc000000-0000-0000-0000-000000000002',
  'cc000000-0000-0000-0000-000000000003', 'cc000000-0000-0000-0000-000000000004',
  'cc000000-0000-0000-0000-000000000005', '2026-11-01',
  3990, 618, 690, 1330, 804, -526, 1878
);
select is(
  (select tax_cents + lsx_cents + seller_cents + franchise_net_cents + yatta_cents
     from private.eva_sale_split_entries
    where share_entry_id = 'cc000000-0000-0000-0000-000000000003'),
  3990::bigint, 'exemplo Individual fecha com o recebido, com franquia negativa no mês'
);
select throws_ok(
  $$insert into private.eva_sale_split_entries (
      empresa_id, business_unit_id, share_entry_id, payment_id, contract_id, competence_month,
      gross_cents, tax_cents, lsx_cents, seller_cents, franchise_share_cents, franchise_net_cents, yatta_cents
    ) values (
      'cc000000-0000-0000-0000-000000000001', 'cc000000-0000-0000-0000-000000000002',
      'cc000000-0000-0000-0000-000000000013', 'cc000000-0000-0000-0000-000000000014',
      'cc000000-0000-0000-0000-000000000005', '2026-11-01',
      3990, 618, 690, 1330, 804, -526, 1000
    )$$,
  '23514', null, 'split que não fecha com o recebido é recusado'
);
select throws_ok(
  $$insert into private.eva_sale_split_entries (
      empresa_id, business_unit_id, share_entry_id, payment_id, contract_id, competence_month,
      gross_cents, tax_cents, lsx_cents, seller_cents, franchise_share_cents, franchise_net_cents, yatta_cents
    ) values (
      'cc000000-0000-0000-0000-000000000001', 'cc000000-0000-0000-0000-000000000002',
      'cc000000-0000-0000-0000-000000000023', 'cc000000-0000-0000-0000-000000000024',
      'cc000000-0000-0000-0000-000000000005', '2026-11-01',
      3990, 618, 690, 1330, 804, 804, 548
    )$$,
  '23514', null, 'franquia líquida precisa descontar a comissão'
);
set local session_replication_role = origin;

select throws_ok(
  $$select public.eva_sale_split_month('cc000000-0000-0000-0000-000000000001')$$,
  '42501', null, 'sem sessão de C-Level não lê o split'
);
select throws_ok(
  $$select public.eva_seller_balance_boxes('cc000000-0000-0000-0000-000000000001')$$,
  '42501', null, 'sem sessão não lê caixinhas'
);

select * from finish();
rollback;
