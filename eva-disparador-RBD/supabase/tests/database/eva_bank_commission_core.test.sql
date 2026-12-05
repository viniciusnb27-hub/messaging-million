begin;

create extension if not exists pgtap with schema extensions;
select plan(149);

-- Fixtures sintéticas. Gatilhos e FKs ficam desligados só enquanto o cenário financeiro é montado.
set local session_replication_role = replica;
insert into auth.users (id) values
  ('ba000000-0000-0000-0000-000000000001'),
  ('ba000000-0000-0000-0000-000000000002'),
  ('ba000000-0000-0000-0000-000000000003'),
  ('ba000000-0000-0000-0000-000000000004'),
  ('ba000000-0000-0000-0000-000000000005'),
  ('ba000000-0000-0000-0000-000000000006'),
  ('ba000000-0000-0000-0000-000000000007'),
  ('ba000000-0000-0000-0000-000000000008'),
  ('ba000000-0000-0000-0000-000000000009')
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('ba000000-0000-0000-0000-000000000001', 'Bank Diretoria', 'bank-owner@example.test', true),
  ('ba000000-0000-0000-0000-000000000002', 'Bank Vendedor', 'bank-seller@example.test', true),
  ('ba000000-0000-0000-0000-000000000003', 'Bank Franquia A', 'bank-franchise-a@example.test', true),
  ('ba000000-0000-0000-0000-000000000004', 'Bank Sem Conta', 'bank-no-account@example.test', true),
  ('ba000000-0000-0000-0000-000000000005', 'Bank Franquia B', 'bank-franchise-b@example.test', true),
  ('ba000000-0000-0000-0000-000000000006', 'Bank Abate A', 'bank-offset-a@example.test', true),
  ('ba000000-0000-0000-0000-000000000007', 'Bank Abate B', 'bank-offset-b@example.test', true),
  ('ba000000-0000-0000-0000-000000000008', 'Bank Abate C', 'bank-offset-c@example.test', true),
  ('ba000000-0000-0000-0000-000000000009', 'Bank Abate D', 'bank-offset-d@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('ba000000-0000-0000-0000-000000000010', 'Bank Tenant', 'bank-tenant', true),
  ('ba000000-0000-0000-0000-000000000011', 'Bank Outro Tenant', 'bank-other-tenant', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000002', 'seller', '{}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000003', 'operator', '{}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000004', 'seller', '{}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000005', 'operator', '{}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000006', 'seller', '{"eva_finance_read": true}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000007', 'seller', '{"eva_finance_read": true}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000008', 'seller', '{"eva_finance_read": true}'::jsonb, true),
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000009', 'seller', '{"eva_finance_read": true}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('ba000000-0000-0000-0000-000000000003', 'franchise_manager'),
  ('ba000000-0000-0000-0000-000000000005', 'franchise_manager')
on conflict do nothing;
insert into private.eva_finance_governance_members (empresa_id, user_id, governance_role, active, seeded_by) values
  ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000001', 'c_level', true, 'pgtap')
on conflict (empresa_id, user_id) do update set active = true;
insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
  supervisor_user_id, franchise_owner_user_id, active
) values
  ('ba000000-0000-0000-0000-000000000201', 'ba000000-0000-0000-0000-000000000010', 'BANK-A', 'Bank Franquia A',
   'franchise_external', 'management_only', 0, 3000,
   'ba000000-0000-0000-0000-000000000003', 'ba000000-0000-0000-0000-000000000003', true),
  ('ba000000-0000-0000-0000-000000000202', 'ba000000-0000-0000-0000-000000000010', 'BANK-B', 'Bank Franquia B',
   'franchise_external', 'management_only', 0, 3000,
   'ba000000-0000-0000-0000-000000000005', 'ba000000-0000-0000-0000-000000000005', true),
  ('ba000000-0000-0000-0000-000000000203', 'ba000000-0000-0000-0000-000000000010', 'BANK-OWN', 'Bank Própria',
   'corporate_owned', 'full', 100, 0, null, null, true)
on conflict (id) do update set active = true;
insert into public.eva_finance_customers (id, empresa_id, person_kind, legal_name, legacy_source, legacy_id) values
  ('ba000000-0000-0000-0000-000000000301', 'ba000000-0000-0000-0000-000000000010', 'person', 'Bank customer', 'test', 'bank-customer');
insert into public.eva_finance_contracts (
  id, empresa_id, customer_id, seller_user_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id, business_unit_id, cancelled_at, cancellation_reason
)
select
  ('ba000000-0000-0000-0000-0000000004' || lpad(n::text, 2, '0'))::uuid,
  case when n = 13 then 'ba000000-0000-0000-0000-000000000011'::uuid
       else 'ba000000-0000-0000-0000-000000000010'::uuid end,
  'ba000000-0000-0000-0000-000000000301',
  'ba000000-0000-0000-0000-000000000002',
  'BANK-' || n,
  'active',
  3990,
  'test',
  'bank-' || n,
  case when n = 9 then 'ba000000-0000-0000-0000-000000000203'::uuid
       else 'ba000000-0000-0000-0000-000000000201'::uuid end,
  case when n = 7 then '2026-11-10 12:00:00+00'::timestamptz end,
  case when n = 7 then 'Cliente desistiu' end
from generate_series(1, 13) n;
insert into public.eva_finance_payments (id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
select
  ('ba000000-0000-0000-0000-0000000005' || lpad(n::text, 2, '0'))::uuid,
  case when n = 30 then 'ba000000-0000-0000-0000-000000000011'::uuid
       else 'ba000000-0000-0000-0000-000000000010'::uuid end,
  ('ba000000-0000-0000-0000-0000000006' || lpad(n::text, 2, '0'))::uuid,
  'fixture',
  'bank-pay-' || n,
  'confirmed',
  3990,
  '2026-10-10 15:00:00+00'
from generate_series(1, 31) n;
insert into public.eva_finance_receivables (
  empresa_id, payment_id, gross_amount_cents, tax_amount_cents, net_amount_cents, status, available_at, source_contract_id
)
select
  case when n = 30 then 'ba000000-0000-0000-0000-000000000011'::uuid
       else 'ba000000-0000-0000-0000-000000000010'::uuid end,
  ('ba000000-0000-0000-0000-0000000005' || lpad(n::text, 2, '0'))::uuid,
  3990, 0, 3990, 'available', '2026-10-10 15:00:00+00',
  ('ba000000-0000-0000-0000-0000000004' || lpad(least(n, 12)::text, 2, '0'))::uuid
from generate_series(1, 31) n;
-- Conta dos vendedores do abatimento: a aprovação exige, e o valor da chave não importa aqui.
insert into public.eva_bank_accounts (owner_kind, user_id, provider, environment, wallet_id, status) values
  ('person', 'ba000000-0000-0000-0000-000000000006', 'bank_test', 'sandbox', 'wallet-core-6', 'active'),
  ('person', 'ba000000-0000-0000-0000-000000000007', 'bank_test', 'sandbox', 'wallet-core-7', 'active'),
  ('person', 'ba000000-0000-0000-0000-000000000008', 'bank_test', 'sandbox', 'wallet-core-8', 'active'),
  ('person', 'ba000000-0000-0000-0000-000000000009', 'bank_test', 'sandbox', 'wallet-core-9', 'active');
-- Saldo do motor legado no pagamento 10: a ponte precisa recusar, para não pagar em dobro.
insert into public.eva_finance_wallet_entries (
  id, empresa_id, beneficiary_user_id, commission_id, source_payment_id, amount_cents, status
) values (
  'ba000000-0000-0000-0000-000000000701', 'ba000000-0000-0000-0000-000000000010',
  'ba000000-0000-0000-0000-000000000002', 'ba000000-0000-0000-0000-000000000702',
  'ba000000-0000-0000-0000-000000000510', 1330, 'pending_approval'
);
set local session_replication_role = origin;

create function pg_temp.seed_settlement(
  p_contract integer,
  p_payment integer,
  p_amount bigint,
  p_sequence smallint default 1,
  p_seller uuid default 'ba000000-0000-0000-0000-000000000002',
  p_empresa uuid default 'ba000000-0000-0000-0000-000000000010'
) returns uuid
language plpgsql
as $$
declare
  v_entitlement uuid;
  v_settlement uuid;
begin
  insert into private.eva_sales_commission_entitlements (
    empresa_id, seller_user_id, period_month, plan_version, production_cents, excess_cents,
    multiplier_bps, entitlement_cents, contract_id, first_payment_at
  ) values (
    p_empresa, p_seller, '2026-10-01', 1, 3990, 3990, 10000, 3990,
    ('ba000000-0000-0000-0000-0000000004' || lpad(p_contract::text, 2, '0'))::uuid,
    '2026-10-10 15:00:00+00'
  ) returning id into v_entitlement;
  insert into private.eva_sales_commission_settlements (
    entitlement_id, payment_id, sequence_number, amount_cents, status
  ) values (
    v_entitlement,
    ('ba000000-0000-0000-0000-0000000005' || lpad(p_payment::text, 2, '0'))::uuid,
    p_sequence, p_amount, 'earned'
  ) returning id into v_settlement;
  return v_settlement;
end;
$$;

create function pg_temp.payout_of(p_payment integer) returns uuid
language sql
as $$
  select p.id
    from public.eva_finance_payouts p
    join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
   where w.source_payment_id = ('ba000000-0000-0000-0000-0000000005' || lpad(p_payment::text, 2, '0'))::uuid
     and w.source_settlement_id is not null
   order by p.created_at desc
   limit 1;
$$;

create function pg_temp.pay(p_payment integer) returns void
language plpgsql
as $$
declare
  v_payout uuid := pg_temp.payout_of(p_payment);
begin
  -- Quem grava o pagamento é o executor: o gatilho recusa o beneficiário marcando a própria ordem.
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  update public.eva_finance_payouts set status = 'approved' where id = v_payout and status = 'requested';
  update public.eva_finance_payouts set status = 'processing' where id = v_payout;
  update public.eva_finance_payouts set status = 'paid', provider_payout_id = 'bank-' || id::text where id = v_payout;
end;
$$;

create function pg_temp.reverse(p_settlement uuid, p_reason text) returns void
language sql
as $$
  update private.eva_sales_commission_settlements
     set status = 'reversed', reversed_at = now(), reversal_reason = p_reason
   where id = p_settlement;
$$;

-- Comissão paga e cancelada: devolve o id do débito.
create function pg_temp.make_debt(p_payment integer, p_amount bigint, p_seller uuid) returns uuid
language plpgsql
as $$
declare
  v_settlement uuid := pg_temp.seed_settlement(2, p_payment, p_amount, 1::smallint, p_seller);
begin
  perform pg_temp.pay(p_payment);
  perform pg_temp.reverse(v_settlement, 'Cliente cancelou depois de pago');
  return (select c.id from public.eva_bank_commission_clawbacks c where c.settlement_id = v_settlement);
end;
$$;

-- O resumo do vendedor: a RPC filtra por auth.uid().
create function pg_temp.balance(p_seller uuid)
returns table (available_cents bigint, pending_cents bigint, requested_cents bigint, paid_cents bigint)
language plpgsql
as $$
begin
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', p_seller, 'role', 'authenticated')::text, true);
  return query
    select * from public.eva_finance_my_financial_summary('ba000000-0000-0000-0000-000000000010');
end;
$$;

create temporary table bank_ids (name text primary key, id uuid not null);

-- Superfície, privilégios e travas.
select has_table('public', 'eva_bank_accounts', 'conta bancária existe');
select has_table('public', 'eva_franchise_ledger_entries', 'razão da franquia existe');
select has_table('public', 'eva_bank_commission_clawbacks', 'débito de comissão paga existe');
select has_function('public', 'eva_bank_my_account', array[]::text[], 'eva_bank_my_account existe');
select has_function('public', 'eva_bank_my_pix_key_set', array['text', 'text'], 'eva_bank_my_pix_key_set existe');
select has_function('public', 'eva_franchise_balance', array['uuid'], 'eva_franchise_balance existe');
select has_function('public', 'eva_payout_pending_list', array['uuid'], 'eva_payout_pending_list existe');
select has_function('public', 'eva_payout_approve', array['uuid', 'text'], 'eva_payout_approve existe');
select is(
  (select count(*)::integer
     from pg_catalog.pg_proc p
     join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prosecdef
      and p.proname in ('eva_bank_my_account', 'eva_franchise_balance', 'eva_payout_pending_list', 'eva_payout_approve')),
  4,
  'as RPCs de leitura e de aprovação são DEFINER: authenticated não tem USAGE em private'
);
select ok(
  not has_function_privilege('anon', 'public.eva_bank_my_account()', 'execute')
  and not has_function_privilege('anon', 'public.eva_bank_my_pix_key_set(text,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_franchise_balance(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_payout_pending_list(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_payout_approve(uuid,text)', 'execute'),
  'anon não executa nenhuma RPC'
);
select ok(
  has_function_privilege('service_role', 'public.eva_bank_bridge_retry(integer)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_bridge_retry(integer)', 'execute'),
  'só service_role repete a ponte'
);
select is(
  (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key = 'eva.bank_payouts'),
  false,
  'a flag nasce desligada'
);
select is(
  (select count(*)::integer
     from pg_catalog.pg_class c
    where c.oid in (
      'public.eva_bank_accounts'::regclass, 'public.eva_franchise_ledger_entries'::regclass,
      'public.eva_bank_commission_clawbacks'::regclass, 'private.eva_bank_account_events'::regclass,
      'private.eva_bank_bridge_failures'::regclass
    ) and c.relrowsecurity),
  5,
  'as tabelas novas têm RLS'
);
select ok(
  not has_column_privilege('authenticated', 'public.eva_bank_accounts', 'pix_key_vault_name', 'select')
  and not has_column_privilege('authenticated', 'public.eva_bank_accounts', 'credential_vault_name', 'select'),
  'o cliente não lê nome de segredo'
);
select ok(
  not has_table_privilege('authenticated', 'public.eva_franchise_ledger_entries', 'insert')
  and not has_table_privilege('authenticated', 'public.eva_bank_accounts', 'update')
  and not has_table_privilege('authenticated', 'public.eva_bank_commission_clawbacks', 'update'),
  'o cliente não escreve em conta, razão nem débito'
);
select has_trigger('public', 'eva_finance_payouts', 'eva_finance_block_unverified_franchise_payout',
  'a trava de ordem de 20261015065849 continua');
select has_trigger('public', 'eva_finance_wallet_entries', 'eva_finance_block_unverified_franchise_wallet_credit',
  'a trava de saldo de 20261015065849 continua');
select has_trigger('public', 'eva_finance_contracts', 'eva_bank_contract_cancel',
  'cancelar contrato passa pela ponte');

-- Flag desligada: nada grava.
insert into bank_ids select 'flag_off', pg_temp.seed_settlement(1, 1, 1330);
select is(
  (select count(*)::integer from public.eva_finance_wallet_entries w
    where w.source_settlement_id = (select id from bank_ids where name = 'flag_off')),
  0,
  'com a flag desligada a comissão não vira saldo'
);

select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_bank_my_account() ->> 'status', 'disabled', 'conta responde desligada');
select is((public.eva_bank_my_account() ->> 'debtCents')::bigint, 0::bigint, 'desligada, o débito responde zero');
select throws_ok(
  $$select public.eva_bank_my_pix_key_set('12345678909', 'CPF')$$,
  '55000', 'bank_payouts_disabled', 'a chave não grava com a flag desligada'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_franchise_balance('ba000000-0000-0000-0000-000000000010') ->> 'enabled', 'false',
  'extrato responde desligado');
reset role;

insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('ba000000-0000-0000-0000-000000000010', 'eva.bank_payouts', true);

select is(
  (select count(*)::integer from public.eva_finance_wallet_entries w
    where w.source_settlement_id = (select id from bank_ids where name = 'flag_off')),
  0,
  'ligar a flag não traz o histórico, que foi pago fora da EVA'
);

-- Conta do vendedor.
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_bank_my_account() ->> 'status', 'missing', 'vendedor sem conta');
select throws_ok(
  $$select public.eva_bank_my_pix_key_set('123', 'CPF')$$,
  '22023', 'bank_pix_key_invalid', 'CPF inválido é recusado sem ecoar o valor'
);
select throws_ok(
  $$select public.eva_bank_my_pix_key_set('12345678909', 'BOLETO')$$,
  '22023', 'bank_pix_key_type_invalid', 'tipo inválido é recusado'
);
select is(
  public.eva_bank_my_pix_key_set('123.456.789-09', 'cpf') ->> 'pixKeyMasked',
  '***.456.789-**',
  'a chave volta mascarada'
);
select is(public.eva_bank_my_account() ->> 'pixKeyMasked', '***.456.789-**', 'a leitura devolve só a máscara');
select is(
  (select count(*)::integer from public.eva_bank_accounts a where a.user_id = 'ba000000-0000-0000-0000-000000000001'),
  0,
  'a RLS esconde a conta de outra pessoa'
);
reset role;

select ok(
  not exists (
    select 1 from public.eva_bank_accounts a
     where a.user_id = 'ba000000-0000-0000-0000-000000000002'
       and to_jsonb(a)::text like '%12345678909%'
  ),
  'a tabela não guarda o valor da chave'
);
select ok(
  not exists (select 1 from private.eva_bank_account_events e where e.metadata::text like '%12345678909%')
  and exists (
    select 1 from private.eva_bank_account_events e
     join public.eva_bank_accounts a on a.id = e.bank_account_id
     where a.user_id = 'ba000000-0000-0000-0000-000000000002'
  ),
  'a trilha registra a troca sem o valor da chave'
);
select ok(
  exists (
    select 1 from vault.secrets s
     join public.eva_bank_accounts a on a.pix_key_vault_name = s.name
     where a.user_id = 'ba000000-0000-0000-0000-000000000002'
  ),
  'a chave está no Vault'
);

-- Ponte: comissão vira saldo, ordem e débito, uma vez só.
insert into bank_ids select 'paid', pg_temp.seed_settlement(2, 2, 1330);
select is(
  (select w.status from public.eva_finance_wallet_entries w
    where w.source_settlement_id = (select id from bank_ids where name = 'paid')),
  'available',
  'a comissão vira saldo disponível'
);
select ok(
  exists (
    select 1 from public.eva_finance_payouts p
     where p.id = pg_temp.payout_of(2)
       and p.status = 'requested'
       and p.quorum_required = 1
       and p.amount_cents = 1330
       and p.beneficiary_name = 'Bank Vendedor'
       and p.idempotency_key = 'eva-settlement:' || (select id from bank_ids where name = 'paid')::text
  ),
  'a ordem nasce pedida, com quórum 1 e chave de idempotência'
);
select is(
  (select sum(l.amount_cents)::bigint from public.eva_franchise_ledger_entries l
    where l.settlement_id = (select id from bank_ids where name = 'paid')),
  -1330::bigint,
  'a franquia é debitada em tempo real'
);
select is(
  private.eva_bank_settlement_bridge((select id from bank_ids where name = 'paid')) ->> 'created',
  'false',
  'reexecutar a ponte não cria saldo'
);
select is(
  (select count(*)::integer
     from public.eva_finance_payouts p
     join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
    where w.source_settlement_id = (select id from bank_ids where name = 'paid'))
  + (select count(*)::integer from public.eva_franchise_ledger_entries l
      where l.settlement_id = (select id from bank_ids where name = 'paid')),
  2,
  'reexecutar a ponte não duplica ordem nem débito'
);
insert into bank_ids select 'own_unit', pg_temp.seed_settlement(9, 9, 500);
select is(
  (select count(*)::integer from public.eva_franchise_ledger_entries l
    where l.settlement_id = (select id from bank_ids where name = 'own_unit')),
  0,
  'venda de unidade própria não debita franquia'
);

select set_config('bank.payout_2', pg_temp.payout_of(2)::text, true);

-- Participação entra no razão pelas referências congeladas, sem liberar a trava.
insert into private.eva_franchise_share_entries (
  empresa_id, business_unit_id, payment_id, gross_received_cents, tax_cents, eligible_base_cents, share_cents
) values (
  'ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000201',
  'ba000000-0000-0000-0000-000000000502', 3990, 618, 2682, 804
);
select is(
  (select count(*)::integer from public.eva_finance_wallet_entries w
    where w.source_franchise_closing_id is not null
      and w.empresa_id = 'ba000000-0000-0000-0000-000000000010'),
  0,
  'a participação não cria saldo de fechamento'
);

select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_franchise_balance('ba000000-0000-0000-0000-000000000010') ->> 'balanceCents')::bigint,
  -526::bigint,
  'a franquia vê saldo negativo: participação menos comissão adiantada'
);
select is(
  jsonb_array_length(public.eva_franchise_balance('ba000000-0000-0000-0000-000000000010') -> 'entries'),
  2,
  'o extrato traz os lançamentos da franquia'
);
select ok(
  (public.eva_franchise_balance('ba000000-0000-0000-0000-000000000010') -> 'entries' -> 0)
    ?& array['id', 'kind', 'amountCents', 'createdAt', 'description'],
  'o lançamento tem o formato combinado com a tela'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_franchise_balance('ba000000-0000-0000-0000-000000000010') ->> 'balanceCents')::bigint,
  0::bigint,
  'outra franquia não vê o razão da primeira'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_franchise_balance('ba000000-0000-0000-0000-000000000010') ->> 'balanceCents')::bigint,
  0::bigint,
  'vendedor não vê o razão da franquia'
);
select throws_ok(
  $$select public.eva_payout_pending_list('ba000000-0000-0000-0000-000000000010')$$,
  '42501', 'payout_forbidden', 'vendedor não lista pagamentos pendentes'
);
select throws_ok(
  format('select public.eva_payout_approve(%L, %L)', current_setting('bank.payout_2'), 'autoaprovação'),
  '42501', 'payout_forbidden', 'vendedor não aprova'
);
select throws_ok(
  $$insert into public.eva_franchise_ledger_entries(empresa_id, business_unit_id, kind, amount_cents, event_key, description)
    values ('ba000000-0000-0000-0000-000000000010', 'ba000000-0000-0000-0000-000000000201', 'share_credit', 1, 'pgtap:forged', 'forjado')$$,
  '42501', null, 'cliente não forja lançamento'
);
reset role;

-- Aprovação: qualquer Diretoria, quórum 1, conta obrigatória.
insert into bank_ids select 'no_account',
  pg_temp.seed_settlement(3, 3, 700, 1::smallint, 'ba000000-0000-0000-0000-000000000004');
insert into bank_ids select 'self',
  pg_temp.seed_settlement(4, 4, 700, 1::smallint, 'ba000000-0000-0000-0000-000000000001');
select set_config('bank.payout_3', pg_temp.payout_of(3)::text, true);
select set_config('bank.payout_4', pg_temp.payout_of(4)::text, true);

select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select ok(
  (select bool_or(item ->> 'beneficiaryName' = 'Bank Vendedor' and (item ->> 'amountCents')::bigint = 1330
      and item ->> 'kind' = 'commission')
     from jsonb_array_elements(
       public.eva_payout_pending_list('ba000000-0000-0000-0000-000000000010') -> 'items'
     ) item),
  'a Diretoria lista o pendente com nome, valor e tipo'
);
select is(
  (public.eva_franchise_balance('ba000000-0000-0000-0000-000000000010') ->> 'balanceCents')::bigint,
  -1926::bigint,
  'a Diretoria vê o saldo somado das franquias'
);
select throws_ok(
  format('select public.eva_payout_approve(%L, %L)', current_setting('bank.payout_3'), 'aprovado pela Diretoria'),
  'P0001', 'bank_account_required', 'sem conta do vendedor não aprova'
);
select throws_ok(
  format('select public.eva_payout_approve(%L, %L)', current_setting('bank.payout_4'), 'aprovando o próprio'),
  'P0001', null, 'quem recebe não aprova o próprio pagamento'
);
select is(
  public.eva_payout_approve(current_setting('bank.payout_2')::uuid, 'Conferido pela Diretoria') ->> 'status',
  'approved',
  'uma aprovação basta'
);
reset role;

select is(
  (select count(*)::integer from public.eva_finance_payout_approvals a
    where a.payout_id = pg_temp.payout_of(2) and a.decision = 'approved'),
  1,
  'a aprovação fica em eva_finance_payout_approvals'
);
insert into bank_ids
select 'first_account', p.beneficiary_bank_account_id
  from public.eva_finance_payouts p where p.id = pg_temp.payout_of(2);
select is(
  (select a.status from public.eva_bank_accounts a where a.id = (select id from bank_ids where name = 'first_account')),
  'pending_validation',
  'a ordem aprovada fotografa a conta do vendedor'
);

select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  public.eva_bank_my_pix_key_set('vendedor@example.test', 'EMAIL') ->> 'pixKeyMasked',
  'v***@example.test',
  'o vendedor troca a chave'
);
reset role;
select ok(
  (select p.beneficiary_bank_account_id = (select id from bank_ids where name = 'first_account')
     from public.eva_finance_payouts p where p.id = pg_temp.payout_of(2))
  and (select a.status = 'replaced' from public.eva_bank_accounts a
        where a.id = (select id from bank_ids where name = 'first_account')),
  'trocar a chave não redireciona a ordem já aprovada'
);

-- Conta bloqueada não vira conta nova trocando a chave.
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select lives_ok($$select public.eva_bank_my_pix_key_set('11988887777', 'PHONE')$$, 'telefone é aceito');
reset role;
update public.eva_bank_accounts set status = 'blocked' where user_id = 'ba000000-0000-0000-0000-000000000004';
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_bank_my_pix_key_set('11988886666', 'PHONE')$$,
  '55000', 'bank_account_blocked', 'conta bloqueada não troca a chave'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format('select public.eva_payout_approve(%L, %L)', current_setting('bank.payout_3'), 'aprovado pela Diretoria'),
  'P0001', 'bank_account_required', 'conta bloqueada não recebe'
);
reset role;

-- Estados: 'uncertain' continua sendo ordem viva e 'paid' é definitivo.
update public.eva_finance_payouts set status = 'processing' where id = pg_temp.payout_of(2);
update public.eva_finance_payouts set status = 'uncertain' where id = pg_temp.payout_of(2);
select throws_ok(
  format(
    $$insert into public.eva_finance_payouts(empresa_id, beneficiary_user_id, amount_cents, wallet_entry_id)
      select p.empresa_id, p.beneficiary_user_id, p.amount_cents, p.wallet_entry_id
        from public.eva_finance_payouts p where p.id = %L$$,
    pg_temp.payout_of(2)
  ),
  '23505', null, 'ordem incerta bloqueia uma segunda ordem do mesmo saldo'
);
select throws_ok(
  format($$update public.eva_finance_payouts set status = 'requested' where id = %L$$, pg_temp.payout_of(2)),
  '55000', 'payout_invalid_transition', 'ordem incerta não volta para pedida'
);
select throws_ok(
  format($$update public.eva_finance_payouts set idempotency_key = 'eva-other-key' where id = %L$$, pg_temp.payout_of(2)),
  '55000', 'payout_idempotency_key_immutable', 'a chave de idempotência não muda'
);
select throws_ok(
  format($$update public.eva_finance_payouts set amount_cents = 1 where id = %L$$, pg_temp.payout_of(2)),
  '55000', 'payout_terms_immutable', 'o valor não muda depois da aprovação'
);
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
update public.eva_finance_payouts set status = 'paid', provider_payout_id = 'bank-' || id::text where id = pg_temp.payout_of(2);
select is(
  (select w.status from public.eva_finance_wallet_entries w
    where w.source_settlement_id = (select id from bank_ids where name = 'paid')),
  'withdrawn',
  'ordem paga baixa o saldo'
);
select throws_ok(
  format($$update public.eva_finance_payouts set status = 'failed' where id = %L$$, pg_temp.payout_of(2)),
  '55000', 'payout_invalid_transition', 'ordem paga não vira falha'
);

-- Cancelamento antes do pagamento: desfaz tudo.
insert into bank_ids select 'unpaid', pg_temp.seed_settlement(5, 5, 900);
update private.eva_sales_commission_settlements
   set status = 'reversed', reversed_at = now(), reversal_reason = 'Cliente cancelou'
 where id = (select id from bank_ids where name = 'unpaid');
select is(
  (select p.status from public.eva_finance_payouts p where p.id = pg_temp.payout_of(5)),
  'cancelled',
  'a ordem pendente é cancelada'
);
select ok(
  (select w.status = 'reversed' from public.eva_finance_wallet_entries w
    where w.source_settlement_id = (select id from bank_ids where name = 'unpaid'))
  and (select sum(l.amount_cents) = 0 and count(*) = 2 from public.eva_franchise_ledger_entries l
        where l.settlement_id = (select id from bank_ids where name = 'unpaid')),
  'o saldo some e o débito da franquia volta'
);
select is(
  private.eva_bank_settlement_reverse((select id from bank_ids where name = 'unpaid')) ->> 'reversed',
  'false',
  'reverter de novo não faz nada'
);

-- Em envio: espera o resultado da ordem. Vem antes do débito do vendedor, que abateria estas comissões.
insert into bank_ids select 'in_flight_failed', pg_temp.seed_settlement(6, 6, 800);
update public.eva_finance_payouts set status = 'approved' where id = pg_temp.payout_of(6);
update public.eva_finance_payouts set status = 'processing' where id = pg_temp.payout_of(6);
update private.eva_sales_commission_settlements
   set status = 'reversed', reversed_at = now(), reversal_reason = 'Cancelou durante o envio'
 where id = (select id from bank_ids where name = 'in_flight_failed');
select is(
  (select c.status from public.eva_bank_commission_clawbacks c
    where c.settlement_id = (select id from bank_ids where name = 'in_flight_failed')),
  'awaiting_payout_outcome',
  'cancelar durante o envio espera o resultado'
);
update public.eva_finance_payouts set status = 'failed' where id = pg_temp.payout_of(6);
select ok(
  (select c.status = 'voided' from public.eva_bank_commission_clawbacks c
    where c.settlement_id = (select id from bank_ids where name = 'in_flight_failed'))
  and (select w.status = 'reversed' from public.eva_finance_wallet_entries w
        where w.source_settlement_id = (select id from bank_ids where name = 'in_flight_failed'))
  and (select sum(l.amount_cents) = 0 from public.eva_franchise_ledger_entries l
        where l.settlement_id = (select id from bank_ids where name = 'in_flight_failed')),
  'a falha do envio encerra o débito e devolve o razão'
);

insert into bank_ids select 'in_flight_paid', pg_temp.seed_settlement(8, 8, 600);
update public.eva_finance_payouts set status = 'approved' where id = pg_temp.payout_of(8);
update public.eva_finance_payouts set status = 'processing' where id = pg_temp.payout_of(8);
update public.eva_finance_payouts set status = 'uncertain' where id = pg_temp.payout_of(8);
update private.eva_sales_commission_settlements
   set status = 'reversed', reversed_at = now(), reversal_reason = 'Cancelou com envio incerto'
 where id = (select id from bank_ids where name = 'in_flight_paid');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
update public.eva_finance_payouts set status = 'paid', provider_payout_id = 'bank-' || id::text where id = pg_temp.payout_of(8);
select is(
  (select c.status from public.eva_bank_commission_clawbacks c
    where c.settlement_id = (select id from bank_ids where name = 'in_flight_paid')),
  'allocated',
  'envio incerto que se confirma pago vira débito aplicado'
);

-- Cancelamento depois de pago: quem recebeu devolve o que recebeu.
update private.eva_sales_commission_settlements
   set status = 'reversed', reversed_at = now(), reversal_reason = 'Cliente cancelou depois de pago'
 where id = (select id from bank_ids where name = 'paid');
select ok(
  exists (
    select 1 from public.eva_bank_commission_clawbacks c
     where c.settlement_id = (select id from bank_ids where name = 'paid')
       and c.status = 'allocated'
       and c.amount_cents = 1330
       and c.business_unit_id = 'ba000000-0000-0000-0000-000000000201'
  ),
  'comissão paga e cancelada vira débito aplicado ao recebedor'
);
select ok(
  (select w.status = 'withdrawn' from public.eva_finance_wallet_entries w
    where w.source_settlement_id = (select id from bank_ids where name = 'paid')),
  'o saldo já pago continua registrado como pago'
);

-- Aplicar de novo não cobra duas vezes.
select is(
  private.eva_bank_clawback_apply(
    (select c.id from public.eva_bank_commission_clawbacks c
      where c.settlement_id = (select id from bank_ids where name = 'paid'))
  ) ->> 'applied',
  'false',
  'débito já aplicado não é cobrado de novo'
);
select ok(
  (select sum(l.amount_cents) = 0 from public.eva_franchise_ledger_entries l
    where l.settlement_id = (select id from bank_ids where name = 'paid'))
  and exists (
    select 1 from public.eva_finance_wallet_entries w
     where w.beneficiary_user_id = 'ba000000-0000-0000-0000-000000000002'
       and w.entry_kind = 'reversal' and w.amount_cents = -1330 and w.status = 'available'
  ),
  'quem recebeu perde: o vendedor devolve e a franquia recebe de volta'
);

-- Cancelamento do contrato: só do mês do cancelamento em diante.
select ok(
  private.eva_bank_settlement_cancelled_by_contract('2026-11-01 02:00:00+00', 1::smallint, '2026-10-20 12:00:00+00')
  and not private.eva_bank_settlement_cancelled_by_contract('2026-11-01 02:00:00+00', 1::smallint, '2026-11-05 12:00:00+00'),
  'o mês é contado em America/Sao_Paulo'
);
insert into bank_ids select 'contract_month_1', pg_temp.seed_settlement(7, 7, 1330, 1::smallint);
insert into bank_ids select 'contract_month_2', pg_temp.seed_settlement(7, 11, 1330, 2::smallint);
select private.eva_bank_contract_cancel_settlements('ba000000-0000-0000-0000-000000000407');
select ok(
  (select s.status = 'earned' from private.eva_sales_commission_settlements s
    where s.id = (select id from bank_ids where name = 'contract_month_1'))
  and (select s.status = 'reversed' from private.eva_sales_commission_settlements s
        where s.id = (select id from bank_ids where name = 'contract_month_2')),
  'cancelar em novembro mantém outubro e reverte novembro'
);

-- Falha na ponte não derruba a baixa do pagamento e pode ser repetida.
select lives_ok(
  $$insert into bank_ids select 'legacy', pg_temp.seed_settlement(10, 10, 1330)$$,
  'a comissão é gravada mesmo com a ponte recusando'
);
select ok(
  exists (
    select 1 from private.eva_bank_bridge_failures f
     where f.action = 'settlement_bridge'
       and f.source_id = (select id from bank_ids where name = 'legacy')
       and f.error_message = 'bank_legacy_commission_conflict'
       and f.resolved_at is null
  )
  and not exists (
    select 1 from public.eva_finance_wallet_entries w
     where w.source_settlement_id = (select id from bank_ids where name = 'legacy')
  ),
  'saldo legado no mesmo pagamento fica registrado e não paga em dobro'
);
-- A comissão legada da fixture não existe: o FK reavalia a linha criada na mesma transação.
set local session_replication_role = replica;
update public.eva_finance_wallet_entries set status = 'rejected'
 where id = 'ba000000-0000-0000-0000-000000000701';
set local session_replication_role = origin;
select public.eva_bank_bridge_retry(10);
select ok(
  exists (
    select 1 from public.eva_finance_wallet_entries w
     where w.source_settlement_id = (select id from bank_ids where name = 'legacy')
  )
  and exists (
    select 1 from private.eva_bank_bridge_failures f
     where f.source_id = (select id from bank_ids where name = 'legacy') and f.resolved_at is not null
  ),
  'resolvida a causa, a repetição fecha a falha'
);

select throws_ok(
  $$delete from public.eva_franchise_ledger_entries where empresa_id = 'ba000000-0000-0000-0000-000000000010'$$,
  '55000', 'eva_franchise_ledger_append_only', 'o razão só acrescenta'
);

-- Abatimento do débito nas próximas comissões. Cada vendedor abaixo começa sem débito.
select ok(
  (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = 'public.eva_bank_clawback_offsets'::regclass)
  and has_table_privilege('authenticated', 'public.eva_bank_clawback_offsets', 'select')
  and not has_table_privilege('authenticated', 'public.eva_bank_clawback_offsets', 'insert')
  and not has_table_privilege('authenticated', 'public.eva_bank_clawback_offsets', 'update')
  and not has_table_privilege('anon', 'public.eva_bank_clawback_offsets', 'select'),
  'a trilha de abatimento tem RLS e o cliente só lê'
);

-- Vendedor 6: abatimento parcial, ordem pelo líquido, pagamento e cancelamento depois de pago.
insert into bank_ids select 'a_debt', pg_temp.make_debt(15, 1000, 'ba000000-0000-0000-0000-000000000006');
select is(
  (select b.available_cents from pg_temp.balance('ba000000-0000-0000-0000-000000000006') b),
  -1000::bigint,
  'o débito aparece como saldo negativo'
);
insert into bank_ids select 'a_partial',
  pg_temp.seed_settlement(2, 16, 1500, 1::smallint, 'ba000000-0000-0000-0000-000000000006');
select ok(
  exists (
    select 1 from public.eva_finance_payouts p
     where p.id = pg_temp.payout_of(16)
       and p.status = 'requested'
       and p.amount_cents = 500
       and p.idempotency_key = 'eva-settlement:' || (select id from bank_ids where name = 'a_partial')::text
  ),
  'a ordem sai pelo líquido da comissão menos o débito'
);
select ok(
  exists (
    select 1 from public.eva_bank_clawback_offsets o
     where o.clawback_id = (select id from bank_ids where name = 'a_debt')
       and o.settlement_id = (select id from bank_ids where name = 'a_partial')
       and o.amount_cents = 1000 and o.status = 'reserved'
  ),
  'o rastro diz qual débito abateu qual comissão'
);
select ok(
  (select w.amount_cents = 1500 and w.status = 'available' from public.eva_finance_wallet_entries w
    where w.source_settlement_id = (select id from bank_ids where name = 'a_partial'))
  and (select sum(l.amount_cents) = -1500 from public.eva_franchise_ledger_entries l
        where l.settlement_id = (select id from bank_ids where name = 'a_partial')),
  'saldo e razão da franquia seguem pelo valor cheio ganho'
);
select ok(
  (select b.available_cents = 500 and b.requested_cents = 500
     from pg_temp.balance('ba000000-0000-0000-0000-000000000006') b),
  'com a ordem aberta o saldo é o líquido, sem inflar'
);
select is(
  private.eva_bank_settlement_bridge((select id from bank_ids where name = 'a_partial')) ->> 'offsetCents',
  '0',
  'reexecutar a ponte não abate de novo'
);
select ok(
  (select count(*) = 1 and sum(o.amount_cents) = 1000 from public.eva_bank_clawback_offsets o
    where o.settlement_id = (select id from bank_ids where name = 'a_partial'))
  and (select p.amount_cents = 500 from public.eva_finance_payouts p where p.id = pg_temp.payout_of(16)),
  'a reexecução mantém um abatimento e o valor da ordem'
);
select set_config('bank.payout_16', pg_temp.payout_of(16)::text, true);
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_finance_review_payout(current_setting('bank.payout_16')::uuid, 'approved', 'Líquido conferido')).status,
  'approved',
  'a Diretoria aprova ordem menor que a comissão'
);
reset role;
select throws_ok(
  format($$update public.eva_finance_payouts set amount_cents = 400 where id = %L$$, pg_temp.payout_of(16)),
  '55000', 'payout_terms_immutable', 'ordem aprovada não muda de valor'
);
select pg_temp.pay(16);
select ok(
  (select o.status = 'settled' and o.settled_at is not null from public.eva_bank_clawback_offsets o
    where o.settlement_id = (select id from bank_ids where name = 'a_partial'))
  and (select w.entry_kind = 'adjustment' and w.amount_cents = 1000 and w.status = 'available'
         from public.eva_bank_clawback_offsets o
         join public.eva_finance_wallet_entries w on w.id = o.credit_wallet_entry_id
        where o.settlement_id = (select id from bank_ids where name = 'a_partial')),
  'o pagamento baixa o débito com um crédito ligado ao abatimento'
);
select ok(
  (select b.available_cents = 0 and b.requested_cents = 0 and b.paid_cents = 1500
     from pg_temp.balance('ba000000-0000-0000-0000-000000000006') b),
  'depois de pago o saldo zera: 1000 da primeira ordem e 500 da ordem líquida'
);
select pg_temp.reverse((select id from bank_ids where name = 'a_partial'), 'Cancelou depois de abatida e paga');
select ok(
  (select c.amount_cents = 1500 and c.status = 'allocated' from public.eva_bank_commission_clawbacks c
    where c.settlement_id = (select id from bank_ids where name = 'a_partial'))
  and (select b.available_cents = -1500 from pg_temp.balance('ba000000-0000-0000-0000-000000000006') b),
  'depois de paga, o débito novo é o valor cheio ganho, inclusive a parte abatida'
);
select is(
  (select o.status from public.eva_bank_clawback_offsets o
    where o.settlement_id = (select id from bank_ids where name = 'a_partial')),
  'settled',
  'abatimento realizado não é devolvido, para não contar duas vezes'
);
select is(
  (select count(*)::integer from public.eva_finance_audit_events a
    where a.entity_type = 'clawback_offset'
      and a.entity_id = (select o.id from public.eva_bank_clawback_offsets o
                          where o.settlement_id = (select id from bank_ids where name = 'a_partial'))
      and a.event_type in ('bank.clawback_offset_reserved', 'bank.clawback_offset_settled')),
  2,
  'reserva e baixa ficam na auditoria'
);

-- Vendedor 7: débito maior que o ganho, comissão quitada sem ordem.
insert into bank_ids select 'b_debt', pg_temp.make_debt(17, 1000, 'ba000000-0000-0000-0000-000000000007');
insert into bank_ids select 'b_full',
  pg_temp.seed_settlement(2, 18, 600, 1::smallint, 'ba000000-0000-0000-0000-000000000007');
select ok(
  pg_temp.payout_of(18) is null
  and (select w.status = 'withdrawn' and w.amount_cents = 600 from public.eva_finance_wallet_entries w
        where w.source_settlement_id = (select id from bank_ids where name = 'b_full'))
  and (select o.status = 'settled' and o.amount_cents = 600 from public.eva_bank_clawback_offsets o
        where o.settlement_id = (select id from bank_ids where name = 'b_full')),
  'abatimento que consome tudo não abre ordem e a comissão fica quitada'
);
select ok(
  (select b.available_cents = -400 and b.requested_cents = 0
     from pg_temp.balance('ba000000-0000-0000-0000-000000000007') b),
  'o saldo devedor restante segue visível'
);
select ok(
  exists (
    select 1 from public.eva_finance_audit_events a
     where a.event_type = 'bank.commission_settled_by_offset'
       and a.after_data ->> 'settlementId' = (select id from bank_ids where name = 'b_full')::text
  ),
  'a quitação sem pagamento fica na auditoria'
);
select is(
  private.eva_bank_settlement_bridge((select id from bank_ids where name = 'b_full')) ->> 'created',
  'false',
  'reexecutar a ponte da comissão quitada não cria nada'
);
select ok(
  pg_temp.payout_of(18) is null
  and (select count(*) = 1 from public.eva_bank_clawback_offsets o
        where o.settlement_id = (select id from bank_ids where name = 'b_full')),
  'a comissão quitada segue sem ordem e com um abatimento'
);
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000007","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select s.available_cents from public.eva_finance_my_financial_summary('ba000000-0000-0000-0000-000000000010') s),
  -400::bigint,
  'o próprio vendedor vê o saldo devedor no resumo'
);
select is(
  (select count(*)::integer from public.eva_bank_clawback_offsets o
    where o.seller_user_id = 'ba000000-0000-0000-0000-000000000007'),
  1,
  'o vendedor lê o próprio abatimento'
);
select is(
  (select count(*)::integer from public.eva_bank_clawback_offsets o
    where o.seller_user_id <> 'ba000000-0000-0000-0000-000000000007'),
  0,
  'o vendedor não lê abatimento de outro'
);
select throws_ok(
  format(
    $$select public.eva_finance_request_payout(%L, 'Sacar o crédito')$$,
    (select o.credit_wallet_entry_id from public.eva_bank_clawback_offsets o
      where o.seller_user_id = 'ba000000-0000-0000-0000-000000000007')
  ),
  '55000', 'bank_offset_credit_not_payable', 'o crédito que baixa o débito não vira ordem'
);
reset role;

-- Comissão quitada e depois cancelada: o débito volta, e o mais antigo é abatido primeiro.
insert into bank_ids select 'b_small',
  pg_temp.seed_settlement(2, 19, 300, 1::smallint, 'ba000000-0000-0000-0000-000000000007');
select pg_temp.reverse((select id from bank_ids where name = 'b_full'), 'Cancelou a comissão quitada');
select ok(
  (select c.amount_cents = 600 and c.status = 'allocated' from public.eva_bank_commission_clawbacks c
    where c.settlement_id = (select id from bank_ids where name = 'b_full'))
  and (select b.available_cents = -700 from pg_temp.balance('ba000000-0000-0000-0000-000000000007') b),
  'comissão quitada e cancelada devolve o débito pelo valor cheio'
);
update public.eva_bank_commission_clawbacks
   set created_at = now() - interval '1 day'
 where id = (select id from bank_ids where name = 'b_debt');
insert into bank_ids select 'b_two_debts',
  pg_temp.seed_settlement(2, 20, 900, 1::smallint, 'ba000000-0000-0000-0000-000000000007');
select ok(
  (select p.amount_cents = 200 from public.eva_finance_payouts p where p.id = pg_temp.payout_of(20))
  and (select array_agg(o.amount_cents order by o.created_at) = array[100, 600]::bigint[]
         and (array_agg(o.clawback_id order by o.created_at))[1] = (select id from bank_ids where name = 'b_debt')
         from public.eva_bank_clawback_offsets o
        where o.settlement_id = (select id from bank_ids where name = 'b_two_debts')),
  'uma comissão abate dois débitos, o mais antigo primeiro'
);
select is(
  (select b.available_cents from pg_temp.balance('ba000000-0000-0000-0000-000000000007') b),
  200::bigint,
  'o saldo fecha com a ordem depois de dois abatimentos'
);

-- Vendedor 8: comissão abatida e revertida antes de pagar devolve o débito.
insert into bank_ids select 'c_debt', pg_temp.make_debt(21, 1000, 'ba000000-0000-0000-0000-000000000008');
insert into bank_ids select 'c_unpaid',
  pg_temp.seed_settlement(2, 22, 1500, 1::smallint, 'ba000000-0000-0000-0000-000000000008');
select pg_temp.reverse((select id from bank_ids where name = 'c_unpaid'), 'Cancelou antes de pagar');
select ok(
  (select p.status = 'cancelled' from public.eva_finance_payouts p where p.id = pg_temp.payout_of(22))
  and (select o.status = 'released' and o.released_at is not null and o.credit_wallet_entry_id is null
         from public.eva_bank_clawback_offsets o
        where o.settlement_id = (select id from bank_ids where name = 'c_unpaid'))
  and not exists (
    select 1 from public.eva_bank_commission_clawbacks c
     where c.settlement_id = (select id from bank_ids where name = 'c_unpaid')
  ),
  'revertida antes de pagar: ordem cancelada, abatimento devolvido e nenhum débito novo'
);
select is(
  (select b.available_cents from pg_temp.balance('ba000000-0000-0000-0000-000000000008') b),
  -1000::bigint,
  'o débito volta inteiro ao saldo'
);
select ok(
  exists (
    select 1 from public.eva_finance_audit_events a
     where a.event_type = 'bank.clawback_offset_released'
       and a.after_data ->> 'settlementId' = (select id from bank_ids where name = 'c_unpaid')::text
  ),
  'a devolução fica na auditoria'
);
insert into bank_ids select 'c_again',
  pg_temp.seed_settlement(2, 23, 400, 1::smallint, 'ba000000-0000-0000-0000-000000000008');
select ok(
  pg_temp.payout_of(23) is null
  and (select b.available_cents = -600 from pg_temp.balance('ba000000-0000-0000-0000-000000000008') b),
  'o débito devolvido volta a ser abatido na comissão seguinte'
);

-- Revertida durante o envio: a falha devolve o abatimento e o pagamento cobra o valor cheio.
insert into bank_ids select 'c_failed',
  pg_temp.seed_settlement(2, 24, 800, 1::smallint, 'ba000000-0000-0000-0000-000000000008');
select is(
  (select p.amount_cents from public.eva_finance_payouts p where p.id = pg_temp.payout_of(24)),
  200::bigint,
  'a ordem desta comissão é o que sobra do débito livre'
);
update public.eva_finance_payouts set status = 'approved' where id = pg_temp.payout_of(24);
update public.eva_finance_payouts set status = 'processing' where id = pg_temp.payout_of(24);
select pg_temp.reverse((select id from bank_ids where name = 'c_failed'), 'Cancelou durante o envio');
select ok(
  (select c.status = 'awaiting_payout_outcome' and c.amount_cents = 800 from public.eva_bank_commission_clawbacks c
    where c.settlement_id = (select id from bank_ids where name = 'c_failed'))
  and (select o.status = 'reserved' from public.eva_bank_clawback_offsets o
        where o.settlement_id = (select id from bank_ids where name = 'c_failed')),
  'em envio o abatimento fica reservado até o resultado'
);
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000008","role":"authenticated"}', true);
set local role authenticated;
select ok(
  (public.eva_bank_my_account() ->> 'negativeBalanceCents')::bigint
    <= -((public.eva_bank_my_account() ->> 'debtCents')::bigint + 800),
  'comissão cancelada em envio já entra negativa no saldo'
);
reset role;
update public.eva_finance_payouts set status = 'failed' where id = pg_temp.payout_of(24);
select ok(
  (select o.status = 'released' from public.eva_bank_clawback_offsets o
    where o.settlement_id = (select id from bank_ids where name = 'c_failed'))
  and (select b.available_cents = -600 from pg_temp.balance('ba000000-0000-0000-0000-000000000008') b),
  'a falha do envio devolve o débito abatido'
);
insert into bank_ids select 'c_paid',
  pg_temp.seed_settlement(2, 25, 800, 1::smallint, 'ba000000-0000-0000-0000-000000000008');
update public.eva_finance_payouts set status = 'approved' where id = pg_temp.payout_of(25);
update public.eva_finance_payouts set status = 'processing' where id = pg_temp.payout_of(25);
select pg_temp.reverse((select id from bank_ids where name = 'c_paid'), 'Cancelou durante o envio');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
update public.eva_finance_payouts set status = 'paid', provider_payout_id = 'bank-' || id::text where id = pg_temp.payout_of(25);
select ok(
  (select c.status = 'allocated' and c.amount_cents = 800 from public.eva_bank_commission_clawbacks c
    where c.settlement_id = (select id from bank_ids where name = 'c_paid'))
  and (select o.status = 'settled' from public.eva_bank_clawback_offsets o
        where o.settlement_id = (select id from bank_ids where name = 'c_paid'))
  and (select b.available_cents = -800 from pg_temp.balance('ba000000-0000-0000-0000-000000000008') b),
  'revertida em envio e paga: abatimento baixado e débito novo pelo valor cheio'
);

-- Saldo devedor na tela do vendedor: só o débito de auth.uid().
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000008","role":"authenticated"}', true);
set local role authenticated;
select ok(
  (public.eva_bank_my_account() ->> 'debtCents')::bigint > 0
  and (public.eva_bank_my_account() ->> 'debtCents')::bigint = (
    select coalesce(sum((c.allocation ->> 'sellerCents')::bigint), 0)
         - coalesce((select sum(o.amount_cents) from public.eva_bank_clawback_offsets o
                      where o.seller_user_id = 'ba000000-0000-0000-0000-000000000008' and o.status = 'settled'), 0)
      from public.eva_bank_commission_clawbacks c
     where c.seller_user_id = 'ba000000-0000-0000-0000-000000000008' and c.status = 'allocated'
  ),
  'o vendedor com comissão cancelada e paga vê o próprio saldo devedor'
);
select ok(
  (public.eva_bank_my_account() ->> 'negativeBalanceCents')::bigint < 0
  and jsonb_array_length(public.eva_bank_my_account() -> 'cancellations') > 0
  and not exists (
    select 1 from jsonb_array_elements(public.eva_bank_my_account() -> 'cancellations') c
     where c.value ->> 'saleLabel' not like 'Contrato %' or (c.value ->> 'amountCents')::bigint >= 0
  ),
  'o saldo fica negativo e cada cancelamento mostra a venda'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000009","role":"authenticated"}', true);
set local role authenticated;
select is((public.eva_bank_my_account() ->> 'debtCents')::bigint, 0::bigint, 'outro vendedor não vê débito alheio');
select is(public.eva_bank_my_account() -> 'cancellations', '[]'::jsonb, 'outro vendedor não vê venda cancelada alheia');
reset role;

-- O débito é por empresa e por vendedor.
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('ba000000-0000-0000-0000-000000000011', 'eva.bank_payouts', true);
insert into bank_ids select 'other_tenant', pg_temp.seed_settlement(
  13, 30, 300, 1::smallint, 'ba000000-0000-0000-0000-000000000008', 'ba000000-0000-0000-0000-000000000011'
);
select ok(
  (select p.amount_cents = 300 from public.eva_finance_payouts p where p.id = pg_temp.payout_of(30))
  and not exists (
    select 1 from public.eva_bank_clawback_offsets o
     where o.settlement_id = (select id from bank_ids where name = 'other_tenant')
  ),
  'o débito de uma empresa não abate comissão de outra'
);
insert into bank_ids select 'other_seller',
  pg_temp.seed_settlement(2, 31, 300, 1::smallint, 'ba000000-0000-0000-0000-000000000009');
select is(
  (select p.amount_cents from public.eva_finance_payouts p where p.id = pg_temp.payout_of(31)),
  300::bigint,
  'o débito de um vendedor não abate comissão de outro'
);

-- Vendedor 9: débito novo alcança a ordem pedida, nunca a aprovada.
insert into bank_ids select 'd_requested_1',
  pg_temp.seed_settlement(2, 26, 300, 1::smallint, 'ba000000-0000-0000-0000-000000000009');
insert into bank_ids select 'd_requested_2',
  pg_temp.seed_settlement(2, 27, 500, 1::smallint, 'ba000000-0000-0000-0000-000000000009');
insert into bank_ids select 'd_approved',
  pg_temp.seed_settlement(2, 28, 900, 1::smallint, 'ba000000-0000-0000-0000-000000000009');
update public.eva_finance_payouts set status = 'approved' where id = pg_temp.payout_of(28);
update public.eva_finance_payouts
   set created_at = now() - interval '2 day' where id = pg_temp.payout_of(31);
update public.eva_finance_payouts
   set created_at = now() - interval '1 day' where id = pg_temp.payout_of(26);
insert into bank_ids select 'd_debt', pg_temp.make_debt(29, 800, 'ba000000-0000-0000-0000-000000000009');
select ok(
  (select p.status = 'cancelled' from public.eva_finance_payouts p where p.id = pg_temp.payout_of(31))
  and (select p.status = 'cancelled' from public.eva_finance_payouts p where p.id = pg_temp.payout_of(26))
  and (select w.status = 'withdrawn' from public.eva_finance_wallet_entries w
        where w.source_settlement_id = (select id from bank_ids where name = 'd_requested_1')),
  'ordem pedida que o débito consome é cancelada e a comissão fica quitada'
);
select is(
  (select p.amount_cents from public.eva_finance_payouts p where p.id = pg_temp.payout_of(27)),
  300::bigint,
  'a ordem pedida seguinte cai pelo que sobrou do débito'
);
select ok(
  (select p.amount_cents = 900 and p.status = 'approved' from public.eva_finance_payouts p where p.id = pg_temp.payout_of(28))
  and not exists (
    select 1 from public.eva_bank_clawback_offsets o
     where o.settlement_id = (select id from bank_ids where name = 'd_approved')
  ),
  'o débito novo não mexe em ordem aprovada'
);
select ok(
  (select b.available_cents = 1200 and b.requested_cents = 1200
     from pg_temp.balance('ba000000-0000-0000-0000-000000000009') b),
  'o saldo fecha com as ordens abertas'
);

-- Ordem pedida de novo sai pelo líquido, não pelo valor cheio do saldo.
select set_config('bank.payout_27', pg_temp.payout_of(27)::text, true);
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_finance_review_payout(current_setting('bank.payout_27')::uuid, 'rejected', 'Revisar depois')).status,
  'rejected',
  'a Diretoria rejeita a ordem líquida'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000009","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_finance_request_payout(
    (select w.id from public.eva_finance_wallet_entries w
      where w.source_payment_id = 'ba000000-0000-0000-0000-000000000527'),
    'Pedido de novo'
  )).amount_cents,
  300::bigint,
  'pedir de novo não recupera a parte abatida'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"ba000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  format(
    $$select public.eva_finance_review_payout(%L, 'approved', 'Conferido')$$,
    (select p.id from public.eva_finance_payouts p
      join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
     where w.source_payment_id = 'ba000000-0000-0000-0000-000000000527' and p.status = 'requested')
  ),
  'a Diretoria aprova a ordem pedida de novo'
);
select throws_ok(
  format(
    $$select public.eva_finance_mark_payout_paid_manually(%L, 'Pago fora do banco')$$,
    (select p.id from public.eva_finance_payouts p
      join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
     where w.source_payment_id = 'ba000000-0000-0000-0000-000000000527' and p.status = 'approved')
  ),
  '55000', 'payout_paid_requires_bank_id',
  'a baixa manual não fecha ordem de comissão: ela tem chave no banco'
);
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
update public.eva_finance_payouts p
   set status = 'paid', provider_payout_id = 'bank-d-requested-2'
  from public.eva_finance_wallet_entries w
 where w.id = p.wallet_entry_id
   and w.source_payment_id = 'ba000000-0000-0000-0000-000000000527'
   and p.status = 'approved';
select ok(
  (select o.status = 'settled' from public.eva_bank_clawback_offsets o
    where o.settlement_id = (select id from bank_ids where name = 'd_requested_2'))
  and (select b.available_cents = 900 from pg_temp.balance('ba000000-0000-0000-0000-000000000009') b),
  'a ordem menor que a comissão, paga pelo banco, também baixa o débito'
);

-- A tabela recusa conta errada e reescrita, e as invariantes fecham em todos os vendedores.
select throws_ok(
  format(
    $$insert into public.eva_bank_clawback_offsets(empresa_id, seller_user_id, clawback_id, settlement_id, wallet_entry_id, amount_cents)
      select o.empresa_id, o.seller_user_id, o.clawback_id, o.settlement_id, o.wallet_entry_id, 1
        from public.eva_bank_clawback_offsets o where o.clawback_id = %L limit 1$$,
    (select id from bank_ids where name = 'd_debt')
  ),
  '23514', 'bank_offset_exceeds_debt', 'não abate mais que o débito'
);
select throws_ok(
  $$update public.eva_bank_clawback_offsets set amount_cents = 1 where status = 'settled'$$,
  '55000', 'bank_offset_append_only', 'abatimento baixado não muda'
);
select throws_ok(
  $$delete from public.eva_bank_clawback_offsets where status = 'released'$$,
  '55000', 'bank_offset_append_only', 'abatimento não é apagado'
);
select is(
  (select count(*)::integer
     from public.eva_finance_payouts p
     join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
    where w.source_settlement_id is not null
      and p.status in ('requested', 'approved', 'processing', 'uncertain', 'paid')
      and p.amount_cents <> w.amount_cents - coalesce((
        select sum(o.amount_cents) from public.eva_bank_clawback_offsets o
         where o.wallet_entry_id = w.id and o.status <> 'released'
      ), 0)),
  0,
  'toda ordem viva é a comissão menos o abatimento'
);
select is(
  (select count(*)::integer from public.eva_bank_commission_clawbacks c
    where (select coalesce(sum(o.amount_cents), 0) from public.eva_bank_clawback_offsets o
            where o.clawback_id = c.id and o.status <> 'released') > c.amount_cents),
  0,
  'nenhum débito foi abatido além do valor'
);

-- Diário de movimentos: chave gasta nunca reenvia.
select ok(
  has_function_privilege('service_role', 'public.eva_bank_movement_claim(uuid,text,text,text,text)', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_movement_settle(uuid,text,text,text,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_movement_claim(uuid,text,text,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_movement_settle(uuid,text,text,text,jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.eva_bank_movement_claim(uuid,text,text,text,text)', 'execute'),
  'só service_role usa o diário'
);
select ok(
  (select c.relrowsecurity and c.relforcerowsecurity from pg_catalog.pg_class c
    where c.oid = 'private.eva_bank_movement_journal'::regclass)
  and not has_table_privilege('service_role', 'private.eva_bank_movement_journal', 'select'),
  'o diário tem RLS forçada e sem acesso direto'
);
select is(
  public.eva_bank_movement_claim('ba000000-0000-0000-0000-000000000010', 'paglog', 'sandbox', 'key-1', repeat('a', 64)) ->> 'state',
  'CLAIMED',
  'a primeira chamada fica com a chave'
);
select ok(
  public.eva_bank_movement_claim('ba000000-0000-0000-0000-000000000010', 'paglog', 'sandbox', 'key-1', repeat('b', 64))
    = jsonb_build_object('state', 'EXISTING', 'fingerprint', repeat('a', 64)),
  'a segunda recebe EXISTING com o hash original e sem resultado'
);
select is(
  public.eva_bank_movement_claim('ba000000-0000-0000-0000-000000000010', 'paglog', 'production', 'key-1', repeat('a', 64)) ->> 'state',
  'CLAIMED',
  'a chave tem escopo na conexão'
);
select throws_ok(
  $$select public.eva_bank_movement_settle('ba000000-0000-0000-0000-000000000010', 'paglog', 'sandbox', 'key-1',
    '{"idempotencyKey":"key-1","status":"UNKNOWN"}')$$,
  '22023', 'bank_movement_status_invalid', 'UNKNOWN não é resultado'
);
select throws_ok(
  $$select public.eva_bank_movement_settle('ba000000-0000-0000-0000-000000000010', 'paglog', 'sandbox', 'key-never',
    '{"idempotencyKey":"key-never","status":"COMPLETED"}')$$,
  'P0002', 'bank_movement_not_claimed', 'resultado sem claim é recusado'
);
select is(
  public.eva_bank_movement_settle('ba000000-0000-0000-0000-000000000010', 'paglog', 'sandbox', 'key-1',
    '{"idempotencyKey":"key-1","kind":"PIX_OUT","status":"COMPLETED","externalId":"ext-1","amountCents":"1330","raw":{"pixKey":"12345678909"}}') ->> 'settled',
  'true',
  'o resultado é gravado'
);
select ok(
  (public.eva_bank_movement_claim('ba000000-0000-0000-0000-000000000010', 'paglog', 'sandbox', 'key-1', repeat('a', 64)) -> 'movement' ->> 'externalId') = 'ext-1'
  and not exists (select 1 from private.eva_bank_movement_journal j where j.movement::text like '%12345678909%'),
  'a repetição devolve o resultado, sem a chave Pix que veio no raw'
);
select throws_ok(
  $$select public.eva_bank_movement_settle('ba000000-0000-0000-0000-000000000010', 'paglog', 'sandbox', 'key-1',
    '{"idempotencyKey":"key-1","status":"REJECTED"}')$$,
  '55000', 'bank_movement_already_settled', 'resultado definitivo não muda'
);
select throws_ok(
  $$delete from private.eva_bank_movement_journal where idempotency_key = 'key-1'$$,
  '55000', 'bank_movement_journal_append_only', 'apagar não libera a chave'
);

select * from finish();
rollback;
