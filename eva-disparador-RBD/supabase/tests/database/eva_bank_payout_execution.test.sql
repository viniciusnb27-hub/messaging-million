begin;

create extension if not exists pgtap with schema extensions;
select plan(18);

-- Fixtures sintéticas. Gatilhos e FKs ficam desligados só enquanto o cenário é montado.
set local session_replication_role = replica;
insert into auth.users (id) values ('bb000000-0000-0000-0000-000000000001') on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('bb000000-0000-0000-0000-000000000001', 'Payout Vendedor', 'payout-seller@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('bb000000-0000-0000-0000-000000000010', 'Payout Tenant', 'payout-tenant', true)
on conflict (id) do update set active = true;
insert into private.eva_billing_accounts (
  id, empresa_id, owner_kind, legal_document, legal_name, gateway, environment, account_ref,
  api_key_vault_name, status
) values (
  'bb000000-0000-0000-0000-000000000020', 'bb000000-0000-0000-0000-000000000010', 'customer',
  '11222333000181', 'Payout Tenant', 'bank_test', 'sandbox', 'wallet-source',
  'eva_gateway/bank-test', 'active'
);
insert into public.eva_bank_accounts (id, owner_kind, empresa_id, provider, environment, wallet_id, status) values
  ('bb000000-0000-0000-0000-000000000030', 'empresa', 'bb000000-0000-0000-0000-000000000010',
   'bank_test', 'sandbox', 'wallet-source', 'active');
insert into public.eva_bank_accounts (id, owner_kind, user_id, provider, environment, wallet_id, status) values
  ('bb000000-0000-0000-0000-000000000031', 'person', 'bb000000-0000-0000-0000-000000000001',
   'bank_test', 'sandbox', 'wallet-seller', 'pending_validation');
insert into private.eva_sales_commission_settlements (
  id, entitlement_id, payment_id, sequence_number, amount_cents, status
)
select
  ('bb000000-0000-0000-0000-00000000005' || n)::uuid,
  ('bb000000-0000-0000-0000-0000000000e' || n)::uuid,
  ('bb000000-0000-0000-0000-0000000000f' || n)::uuid,
  1, 1000 * n, 'earned'
from generate_series(1, 3) n;
insert into public.eva_finance_wallet_entries (
  id, empresa_id, beneficiary_user_id, amount_cents, status, source_settlement_id
)
select
  ('bb000000-0000-0000-0000-00000000004' || n)::uuid,
  'bb000000-0000-0000-0000-000000000010',
  'bb000000-0000-0000-0000-000000000001',
  1000 * n,
  'available',
  ('bb000000-0000-0000-0000-00000000005' || n)::uuid
from generate_series(1, 3) n;
insert into public.eva_finance_payouts (
  id, empresa_id, beneficiary_user_id, amount_cents, status, wallet_entry_id, idempotency_key,
  beneficiary_bank_account_id, created_at
)
select
  ('bb000000-0000-0000-0000-00000000006' || n)::uuid,
  'bb000000-0000-0000-0000-000000000010',
  'bb000000-0000-0000-0000-000000000001',
  1000 * n,
  'approved',
  ('bb000000-0000-0000-0000-00000000004' || n)::uuid,
  'eva-payout:bb00000' || n,
  'bb000000-0000-0000-0000-000000000031',
  now() + (n || ' minutes')::interval
from generate_series(1, 3) n;
-- Ordem antiga, sem chave: continua no caminho manual.
insert into public.eva_finance_wallet_entries (id, empresa_id, beneficiary_user_id, amount_cents, status) values
  ('bb000000-0000-0000-0000-000000000049', 'bb000000-0000-0000-0000-000000000010',
   'bb000000-0000-0000-0000-000000000001', 9000, 'available');
insert into public.eva_finance_payouts (
  id, empresa_id, beneficiary_user_id, amount_cents, status, wallet_entry_id, created_at
) values (
  'bb000000-0000-0000-0000-000000000069', 'bb000000-0000-0000-0000-000000000010',
  'bb000000-0000-0000-0000-000000000001', 9000, 'approved',
  'bb000000-0000-0000-0000-000000000049', now() - interval '1 day'
);
set local session_replication_role = origin;

select ok(
  not has_function_privilege('anon', 'public.eva_bank_payout_claim(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_payout_claim(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_payout_outcome(uuid,text,text,text,text,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_payout_reconcile_list(uuid,integer)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_payout_scopes(text)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_connection_resolve(uuid,text,text)', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_payout_claim(uuid)', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_payout_outcome(uuid,text,text,text,text,text,text)', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_payout_reconcile_list(uuid,integer)', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_payout_scopes(text)', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_connection_resolve(uuid,text,text)', 'execute'),
  'só service_role executa as RPCs do executor'
);

select is(
  public.eva_bank_connection_resolve('bb000000-0000-0000-0000-000000000010', 'bank_test', 'sandbox'),
  jsonb_build_object(
    'billingAccountId', 'bb000000-0000-0000-0000-000000000020',
    'accountRef', 'wallet-source',
    'credentialSecretName', 'eva_gateway/bank-test'
  ),
  'a conexão devolve a conta e o nome do segredo'
);
select is(
  public.eva_bank_connection_resolve('bb000000-0000-0000-0000-000000000010', 'bank_test', 'production'),
  null,
  'outro ambiente não resolve conta'
);

select is(public.eva_bank_payout_scopes('bank_test'), '[]'::jsonb, 'flag desligada não abre escopo');
select is(
  public.eva_bank_payout_claim('bb000000-0000-0000-0000-000000000030'), null,
  'flag desligada não pega ordem'
);

insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('bb000000-0000-0000-0000-000000000010', 'eva.bank_payouts', true);

select is(
  jsonb_array_length(public.eva_bank_payout_scopes('bank_test')), 1,
  'flag ligada abre o escopo da conta de origem'
);
select is(
  public.eva_bank_payout_claim('bb000000-0000-0000-0000-000000000030'), null,
  'conta do beneficiário não ativa não libera a ordem'
);

update public.eva_bank_accounts set status = 'active' where id = 'bb000000-0000-0000-0000-000000000031';

select is(
  public.eva_bank_payout_claim('bb000000-0000-0000-0000-000000000030') ->> 'destinationWalletId',
  'wallet-seller',
  'a ordem sai para a carteira do vendedor'
);
select is(
  (select array_agg(p.status order by p.id)
     from public.eva_finance_payouts p
    where p.empresa_id = 'bb000000-0000-0000-0000-000000000010'),
  array['processing', 'approved', 'approved', 'approved'],
  'só a ordem mais antiga com chave entra em envio; a manual fica como está'
);

select throws_ok(
  $$select public.eva_bank_payout_outcome('bb000000-0000-0000-0000-000000000061', 'processing', 'paid', null, 'COMPLETED', null, null)$$,
  '22023', 'bank_payout_outcome_incomplete', 'pago sem id do banco é recusado'
);

select is(
  public.eva_bank_payout_outcome(
    'bb000000-0000-0000-0000-000000000061', 'processing', 'uncertain', 'bank-1', 'PROCESSING', null, null
  ) ->> 'recorded',
  'true',
  'aceite do banco fica incerto'
);
select is(
  public.eva_bank_payout_outcome(
    'bb000000-0000-0000-0000-000000000061', 'processing', 'failed', null, 'REJECTED', 'bank_rejected', 'x'
  ) ->> 'recorded',
  'false',
  'resultado de estado vencido não grava'
);
select is(
  public.eva_bank_payout_reconcile_list('bb000000-0000-0000-0000-000000000030', 10) -> 0 ->> 'providerPayoutId',
  'bank-1',
  'a ordem incerta entra na reconciliação'
);

select is(
  public.eva_bank_payout_outcome(
    'bb000000-0000-0000-0000-000000000061', 'uncertain', 'paid', 'bank-1', 'COMPLETED', null, null
  ) ->> 'status',
  'paid',
  'o extrato confirma o pagamento'
);
select is(
  (select w.status from public.eva_finance_wallet_entries w where w.id = 'bb000000-0000-0000-0000-000000000041'),
  'withdrawn',
  'ordem paga baixa o saldo'
);

-- Executor que caiu: a ordem parada vira incerta, nunca volta para envio.
select public.eva_bank_payout_claim('bb000000-0000-0000-0000-000000000030');
update public.eva_finance_payouts
   set processing_started_at = now() - interval '16 minutes'
 where id = 'bb000000-0000-0000-0000-000000000062';
select is(
  public.eva_bank_payout_reconcile_list('bb000000-0000-0000-0000-000000000030', 10) -> 0 ->> 'payoutId',
  'bb000000-0000-0000-0000-000000000062',
  'envio parado há 15 minutos vira incerto'
);

select public.eva_bank_payout_outcome(
  'bb000000-0000-0000-0000-000000000062', 'uncertain', 'uncertain', null, 'LOOKUP_AMBIGUOUS',
  'bank_lookup_ambiguous', 'Mais de um lançamento'
);
select is(
  public.eva_bank_payout_reconcile_list('bb000000-0000-0000-0000-000000000030', 10), '[]'::jsonb,
  'ordem travada sai da reconciliação'
);
select is(
  public.eva_bank_payout_outcome(
    'bb000000-0000-0000-0000-000000000062', 'uncertain', 'paid', 'bank-2', 'COMPLETED', null, null
  ) ->> 'recorded',
  'false',
  'ordem travada só muda por pessoa'
);

select * from finish();
rollback;
