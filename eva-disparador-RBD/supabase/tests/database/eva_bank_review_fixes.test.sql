-- Cenários da revisão do trem bancário (migrations 2026110619*). Sintético; tudo volta no rollback.
-- Ordem sem saída, flag desligada, chave Pix trocada, falha sem caminho, pagamento em dobro, caminho
-- manual, comissão cancelada e dinheiro de teste.
begin;

create extension if not exists pgtap with schema extensions;
select no_plan();

-- Fixtures sintéticas. Gatilhos e FKs ficam desligados só enquanto o cenário é montado.
set local session_replication_role = replica;
insert into auth.users (id) values
  ('cc000000-0000-0000-0000-000000000001'),
  ('cc000000-0000-0000-0000-000000000002'),
  ('cc000000-0000-0000-0000-000000000003'),
  ('cc000000-0000-0000-0000-000000000004'),
  ('cc000000-0000-0000-0000-000000000005')
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('cc000000-0000-0000-0000-000000000001', 'Revisão Diretoria', 'review-owner@example.test', true),
  ('cc000000-0000-0000-0000-000000000002', 'Revisão Vendedor', 'review-seller@example.test', true),
  ('cc000000-0000-0000-0000-000000000003', 'Revisão Teste', 'review-sandbox@example.test', true),
  ('cc000000-0000-0000-0000-000000000004', 'Revisão Sem Carteira', 'review-nowallet@example.test', true),
  ('cc000000-0000-0000-0000-000000000005', 'Revisão Fora', 'review-outsider@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('cc000000-0000-0000-0000-000000000010', 'Revisão Tenant', 'review-tenant', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000002', 'seller', '{}'::jsonb, true),
  ('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000003', 'seller', '{}'::jsonb, true),
  ('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000004', 'seller', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;
insert into private.eva_finance_governance_members (empresa_id, user_id, governance_role, active, seeded_by) values
  ('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000001', 'c_level', true, 'pgtap')
on conflict (empresa_id, user_id) do update set active = true;

-- Produção (30), teste (31) e uma conta antiga de produção, já trocada (32).
insert into private.eva_billing_providers (code, name) values ('bank_test', 'Banco de teste')
  on conflict (code) do nothing;
insert into public.eva_bank_accounts (id, owner_kind, empresa_id, provider, environment, wallet_id, status) values
  ('cc000000-0000-0000-0000-000000000030', 'empresa', 'cc000000-0000-0000-0000-000000000010',
   'bank_test', 'production', 'wallet-prod', 'active'),
  ('cc000000-0000-0000-0000-000000000031', 'empresa', 'cc000000-0000-0000-0000-000000000010',
   'bank_test', 'sandbox', 'wallet-sandbox', 'active'),
  ('cc000000-0000-0000-0000-000000000032', 'empresa', 'cc000000-0000-0000-0000-000000000010',
   'bank_test', 'production', 'wallet-prod-old', 'replaced');
insert into public.eva_bank_accounts (id, owner_kind, user_id, provider, environment, wallet_id, status) values
  ('cc000000-0000-0000-0000-000000000040', 'person', 'cc000000-0000-0000-0000-000000000002',
   'bank_test', 'production', 'wallet-seller', 'active'),
  ('cc000000-0000-0000-0000-000000000041', 'person', 'cc000000-0000-0000-0000-000000000003',
   'bank_test', 'sandbox', 'wallet-seller-sandbox', 'active');
insert into public.eva_bank_accounts (id, owner_kind, user_id, status) values
  ('cc000000-0000-0000-0000-000000000042', 'person', 'cc000000-0000-0000-0000-000000000004', 'pending_validation');
set local session_replication_role = origin;

-- Comissão, saldo e ordem de um cenário. Cada n tem os próprios ids.
create function pg_temp.seed_order(
  p_n integer,
  p_user uuid,
  p_account uuid,
  p_status text,
  p_source uuid default null,
  p_started timestamptz default null,
  p_provider_payout_id text default null,
  p_provider_status text default null,
  p_with_key boolean default true
)
returns uuid
language plpgsql
as $$
declare
  v_id text := lpad(p_n::text, 12, '0');
begin
  set local session_replication_role = replica;
  insert into private.eva_sales_commission_settlements (
    id, entitlement_id, payment_id, sequence_number, amount_cents, status
  ) values (
    ('cc000001-0000-0000-0000-' || v_id)::uuid, ('cc000004-0000-0000-0000-' || v_id)::uuid,
    ('cc000005-0000-0000-0000-' || v_id)::uuid, 1, 1000, 'earned'
  );
  insert into public.eva_finance_wallet_entries (
    id, empresa_id, beneficiary_user_id, amount_cents, status, source_settlement_id
  ) values (
    ('cc000002-0000-0000-0000-' || v_id)::uuid, 'cc000000-0000-0000-0000-000000000010', p_user, 1000,
    'available', case when p_with_key then ('cc000001-0000-0000-0000-' || v_id)::uuid end
  );
  insert into public.eva_finance_payouts (
    id, empresa_id, beneficiary_user_id, amount_cents, status, wallet_entry_id, quorum_required,
    idempotency_key, beneficiary_bank_account_id, source_bank_account_id, provider, provider_payout_id,
    provider_status, processing_started_at, created_at
  ) values (
    ('cc000003-0000-0000-0000-' || v_id)::uuid, 'cc000000-0000-0000-0000-000000000010', p_user, 1000,
    p_status, ('cc000002-0000-0000-0000-' || v_id)::uuid, 1,
    case when p_with_key then 'eva-payout:review' || p_n end, p_account, p_source,
    case when p_source is not null then 'bank_test' end, p_provider_payout_id, p_provider_status,
    p_started, now() - (1000 - p_n) * interval '1 second'
  );
  set local session_replication_role = origin;
  return ('cc000003-0000-0000-0000-' || v_id)::uuid;
end;
$$;

create function pg_temp.as_user(p_user uuid)
returns void
language sql
as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
$$;

-- Superfície.
select ok(
  has_function_privilege('authenticated', 'public.eva_payout_reopen(uuid,text,boolean)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_bank_person_wallet_set(uuid,uuid,text,text,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_payout_reopen(uuid,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.eva_bank_person_wallet_set(uuid,uuid,text,text,text,text)', 'execute'),
  'authenticated executa as duas RPCs novas; anon não'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_bank_payout_expire_overdue()', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_payout_expire_overdue()', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_bank_connection_resolve_account(uuid,text,text,boolean)', 'execute')
  and has_function_privilege('service_role', 'public.eva_bank_connection_resolve_account(uuid,text,text,boolean)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_billing_account_read_secret(uuid,text)', 'execute')
  and has_function_privilege('service_role', 'public.eva_billing_account_read_secret(uuid,text)', 'execute'),
  'marcação por tempo e leitura de conta suspensa são só de service_role'
);
select is(
  (select count(*)::integer
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('eva_payout_reopen', 'eva_bank_person_wallet_set')
      and p.prosecdef
      and p.proconfig = array['search_path=""']),
  2,
  'as RPCs novas são DEFINER com search_path vazio'
);

-- 1. Ordem aberta sai pelo relógio: flag desligada, conta de origem trocada e sem consultar o banco.
select pg_temp.seed_order(1, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'processing', 'cc000000-0000-0000-0000-000000000032', now() - interval '73 hours');
select pg_temp.seed_order(2, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'uncertain', 'cc000000-0000-0000-0000-000000000032', now() - interval '73 hours', 'bank-2', 'PROCESSING');
select pg_temp.seed_order(3, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'uncertain', 'cc000000-0000-0000-0000-000000000032', now() - interval '71 hours', null, 'LOOKUP_NOT_FOUND');

select is(
  public.eva_bank_payout_expire_overdue() ->> 'marked',
  '2',
  'só ordem aberta há 72 horas é marcada, com a flag desligada'
);
select is(
  (select array_agg(p.status || ':' || coalesce(p.failure_code, '-') order by p.id)
     from public.eva_finance_payouts p where p.id in ('cc000003-0000-0000-0000-000000000001'::uuid, 'cc000003-0000-0000-0000-000000000002'::uuid, 'cc000003-0000-0000-0000-000000000003'::uuid)),
  array['uncertain:bank_review_timeout', 'uncertain:bank_review_timeout', 'uncertain:-'],
  'a ordem vencida vira trava humana; a dentro do prazo segue na consulta'
);
select is(
  (select count(*)::integer from public.eva_finance_audit_events a
    where a.event_type = 'bank.payout_review_required' and a.entity_id in ('cc000003-0000-0000-0000-000000000001'::uuid, 'cc000003-0000-0000-0000-000000000002'::uuid)),
  2,
  'a marcação fica na trilha'
);
select is(public.eva_bank_payout_expire_overdue() ->> 'marked', '0', 'marcar de novo não duplica');

-- A conta nova enxerga a ordem da antiga no mesmo ambiente; a de teste, não.
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('cc000000-0000-0000-0000-000000000010', 'eva.bank_payouts', true);
select is(
  (select array_agg(x ->> 'payoutId')
     from jsonb_array_elements(public.eva_bank_payout_reconcile_list('cc000000-0000-0000-0000-000000000030', 10)) x),
  array['cc000003-0000-0000-0000-000000000003'::uuid::text],
  'a conta nova consulta a ordem enviada pela antiga'
);
select is(
  public.eva_bank_payout_reconcile_list('cc000000-0000-0000-0000-000000000031', 10),
  '[]'::jsonb,
  'a conta de teste não consulta ordem de produção'
);
update public.eva_finance_payouts set status = 'uncertain', failure_code = 'bank_review_timeout',
       failure_reason = 'Fechada para o próximo cenário' where id = 'cc000003-0000-0000-0000-000000000003'::uuid;
delete from private.eva_feature_flag_overrides
 where empresa_id = 'cc000000-0000-0000-0000-000000000010' and flag_key = 'eva.bank_payouts';

-- 2. Flag desligada: a Diretoria vê e resolve; a lista avisa que a flag está desligada.
select pg_temp.seed_order(4, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'processing', 'cc000000-0000-0000-0000-000000000032', now() - interval '80 hours');
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select is(
  (public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') ->> 'enabled'),
  'false',
  'a lista diz que a flag está desligada'
);
select is(
  (select count(*)::integer
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'stuck') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000004'::uuid::text and x ->> 'failureCode' = 'bank_review_timeout'),
  1,
  'abrir a lista marca a ordem vencida, sem worker e sem flag'
);
select is(
  (select x ->> 'providerStatus'
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'stuck') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000002'::uuid::text),
  'PROCESSING',
  'a lista mostra o status do banco'
);
reset role;
select pg_temp.seed_order(5, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'processing', 'cc000000-0000-0000-0000-000000000032', now() - interval '80 hours');
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select is(
  public.eva_payout_resolve('cc000003-0000-0000-0000-000000000005'::uuid, 'paid', 'Conferido no extrato', 'bank-5') ->> 'status',
  'paid',
  'resolve a ordem vencida mesmo sem a lista ter sido aberta'
);

-- 5. 'failed' que o banco pode concluir: confirmação, e a chave antiga segura a ordem nova.
select throws_ok(
  format($$select public.eva_payout_resolve(%L, 'failed', 'O extrato não mostra a saída')$$, 'cc000003-0000-0000-0000-000000000002'::uuid),
  '55000', 'payout_bank_confirmation_required', 'ordem com id do banco não fecha como falha sem confirmar'
);
select throws_ok(
  format($$select public.eva_payout_resolve(%L, 'failed', 'O extrato não mostra a saída')$$, 'cc000003-0000-0000-0000-000000000001'::uuid),
  '55000', 'payout_bank_confirmation_required', 'ordem sem recusa firme não fecha como falha sem confirmar'
);
select is(
  public.eva_payout_resolve('cc000003-0000-0000-0000-000000000002'::uuid, 'failed', 'O extrato não mostra a saída', null, true) ->> 'status',
  'failed',
  'com a confirmação explícita fecha como falha'
);
reset role;
select ok(
  (select p.bank_key_open_until is not null and p.provider_status = 'PROCESSING'
     from public.eva_finance_payouts p where p.id = 'cc000003-0000-0000-0000-000000000002'::uuid),
  'a falha guarda o status do banco e a chave aberta'
);
select is(
  (select a.after_data ->> 'bankOutcomeConfirmed' from public.eva_finance_audit_events a
    where a.event_type = 'bank.payout_human_resolved' and a.entity_id = 'cc000003-0000-0000-0000-000000000002'::uuid),
  'true',
  'a confirmação fica na auditoria'
);

-- Ordem dentro do prazo: a chave antiga ainda pode concluir, e o saldo não abre outra ordem.
select pg_temp.seed_order(6, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'uncertain', 'cc000000-0000-0000-0000-000000000030', now() - interval '1 hour', 'bank-6', 'PROCESSING');
update public.eva_finance_payouts
   set failure_code = 'bank_lookup_ambiguous', failure_reason = 'Mais de um lançamento'
 where id = 'cc000003-0000-0000-0000-000000000006'::uuid;
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select lives_ok(
  format($$select public.eva_payout_resolve(%L, 'failed', 'O extrato não mostra a saída', null, true)$$, 'cc000003-0000-0000-0000-000000000006'::uuid),
  'a Diretoria fecha como falha, confirmando'
);
select throws_ok(
  format($$select public.eva_payout_reopen(%L, 'Pedido de nova ordem', true)$$, 'cc000003-0000-0000-0000-000000000006'::uuid),
  '55000', 'payout_old_key_open', 'não abre ordem nova enquanto a chave antiga pode concluir'
);
reset role;
select pg_temp.as_user('cc000000-0000-0000-0000-000000000002');
set local role authenticated;
select throws_ok(
  format($$select public.eva_finance_request_payout(%L, 'Pedido de novo')$$, 'cc000002-0000-0000-0000-000000000006'),
  '55000', 'payout_old_key_open', 'o vendedor também não abre outra ordem por fora'
);
reset role;
update public.eva_finance_payouts
   set bank_key_open_until = now() - interval '1 minute'
 where id = 'cc000003-0000-0000-0000-000000000006'::uuid;
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select throws_ok(
  format($$select public.eva_payout_reopen(%L, 'Pedido de nova ordem')$$, 'cc000003-0000-0000-0000-000000000006'::uuid),
  '55000', 'payout_old_key_confirmation_required', 'passado o prazo, ainda pede a confirmação'
);
select is(
  public.eva_payout_reopen('cc000003-0000-0000-0000-000000000006'::uuid, 'Conferido: a antiga não concluiu', true) ->> 'status',
  'requested',
  'prazo vencido e confirmação abrem a ordem nova'
);
reset role;

-- 4. A ordem que falhou tem caminho: aparece na lista e reabre por outra linha e outra chave.
select pg_temp.seed_order(7, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'processing', 'cc000000-0000-0000-0000-000000000030', now() - interval '1 minute');
update public.eva_finance_payouts
   set status = 'failed', provider_status = 'REJECTED', failure_code = 'bank_rejected',
       failure_reason = 'O banco recusou a transferência.'
 where id = 'cc000003-0000-0000-0000-000000000007'::uuid;
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select is(
  (select x ->> 'providerStatus'
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'failed') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000007'::uuid::text),
  'REJECTED',
  'a falha com a comissão viva aparece com o status do banco'
);
select is(
  public.eva_payout_reopen('cc000003-0000-0000-0000-000000000007'::uuid, 'Saldo reposto na conta') ->> 'status',
  'requested',
  'recusa firme reabre sem confirmação'
);
select is(
  (select count(*)::integer
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'failed') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000007'::uuid::text),
  0,
  'depois de reaberta a falha sai da lista'
);
select throws_ok(
  format($$select public.eva_payout_reopen(%L, 'Pedido repetido')$$, 'cc000003-0000-0000-0000-000000000007'::uuid),
  '55000', 'payout_already_reopened', 'não abre duas ordens para a mesma comissão'
);
reset role;
select ok(
  (select p.idempotency_key <> 'eva-payout:review7' and p.amount_cents = 1000 and p.status = 'requested'
     from public.eva_finance_payouts p
    where p.wallet_entry_id = 'cc000002-0000-0000-0000-000000000007' and p.id <> 'cc000003-0000-0000-0000-000000000007'::uuid),
  'a ordem nova tem outra chave e espera aprovação'
);
select is(
  (select a.actor_user_id from public.eva_finance_audit_events a
    where a.event_type = 'bank.payout_reopened' and a.entity_id = 'cc000003-0000-0000-0000-000000000007'::uuid),
  'cc000000-0000-0000-0000-000000000001'::uuid,
  'a reabertura fica na auditoria com quem fez'
);
select pg_temp.as_user('cc000000-0000-0000-0000-000000000002');
set local role authenticated;
select throws_ok(
  format($$select public.eva_payout_reopen(%L, 'Sou o vendedor')$$, 'cc000003-0000-0000-0000-000000000006'::uuid),
  '42501', 'payout_forbidden', 'quem não é da Diretoria não reabre'
);
reset role;

-- Comissão cancelada não reabre nem aparece.
select pg_temp.seed_order(8, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'processing', 'cc000000-0000-0000-0000-000000000030', now() - interval '1 minute');
update public.eva_finance_payouts
   set status = 'failed', provider_status = 'REJECTED', failure_code = 'bank_rejected'
 where id = 'cc000003-0000-0000-0000-000000000008'::uuid;
set local session_replication_role = replica;
update private.eva_sales_commission_settlements set status = 'reversed', reversed_at = now()
 where id = 'cc000001-0000-0000-0000-000000000008';
set local session_replication_role = origin;
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select throws_ok(
  format($$select public.eva_payout_reopen(%L, 'Pedido de nova ordem')$$, 'cc000003-0000-0000-0000-000000000008'::uuid),
  '55000', 'payout_commission_not_payable', 'comissão cancelada não abre ordem nova'
);

reset role;

-- 7. O id gravado não troca.
select pg_temp.seed_order(9, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040',
  'uncertain', 'cc000000-0000-0000-0000-000000000030', now() - interval '1 hour', 'bank-9', 'PROCESSING');
update public.eva_finance_payouts
   set failure_code = 'bank_lookup_mismatch', failure_reason = 'O extrato não bate'
 where id = 'cc000003-0000-0000-0000-000000000009'::uuid;
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select throws_ok(
  format($$select public.eva_payout_resolve(%L, 'paid', 'Conferido no extrato', 'bank-outro')$$, 'cc000003-0000-0000-0000-000000000009'::uuid),
  '22023', 'payout_provider_id_mismatch', 'não troca em silêncio o id gravado'
);
select is(
  public.eva_payout_resolve('cc000003-0000-0000-0000-000000000009'::uuid, 'paid', 'Conferido no extrato', 'bank-9') ->> 'status',
  'paid',
  'o mesmo id confirma a ordem'
);
reset role;

-- 6. Caminho manual legado.
select pg_temp.seed_order(10, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040', 'approved');
select pg_temp.seed_order(11, 'cc000000-0000-0000-0000-000000000001', null, 'approved', p_with_key => false);
select pg_temp.seed_order(12, 'cc000000-0000-0000-0000-000000000002', null, 'approved', p_with_key => false);
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select throws_ok(
  format($$select public.eva_finance_mark_payout_paid_manually(%L, 'Pago por fora')$$, 'cc000003-0000-0000-0000-000000000010'::uuid),
  '55000', 'payout_paid_requires_bank_id', 'ordem com chave não fica paga sem o id do banco'
);
select throws_ok(
  format($$select public.eva_finance_mark_payout_paid_manually(%L, 'Pago por fora')$$, 'cc000003-0000-0000-0000-000000000011'::uuid),
  '42501', 'payout_self_paid_forbidden', 'o beneficiário nunca marca a própria ordem, nem a antiga'
);
select is(
  (public.eva_finance_mark_payout_paid_manually('cc000003-0000-0000-0000-000000000012'::uuid, 'Comprovante 123')).status,
  'paid',
  'ordem antiga sem chave segue no caminho manual'
);
reset role;
select throws_ok(
  format($$update public.eva_finance_payouts set status = 'paid' where id = %L$$, 'cc000003-0000-0000-0000-000000000010'::uuid),
  '55000', 'payout_paid_requires_bank_id', 'a regra está na tabela, não só na RPC'
);
update public.eva_finance_payouts set status = 'cancelled' where id = 'cc000003-0000-0000-0000-000000000010'::uuid;

-- 3. Trocar só a chave Pix não prende a ordem aprovada.
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('cc000000-0000-0000-0000-000000000010', 'eva.bank_payouts', true);
select pg_temp.seed_order(13, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040', 'approved');
select pg_temp.as_user('cc000000-0000-0000-0000-000000000002');
set local role authenticated;
select is(
  public.eva_bank_my_pix_key_set('vendedor-revisao@example.test', 'EMAIL') ->> 'status',
  'active',
  'trocar a chave mantém a conta ativa'
);
reset role;
select is(
  (select array[a.status, a.wallet_id, a.environment, a.provider]
     from public.eva_bank_accounts a
    where a.user_id = 'cc000000-0000-0000-0000-000000000002' and a.status <> 'replaced'),
  array['active', 'wallet-seller', 'production', 'bank_test'],
  'a linha nova herda carteira, ambiente e provedor'
);
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select is(
  (select count(*)::integer
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'parked') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000013'::uuid::text),
  0,
  'com a mesma carteira a ordem não fica parada'
);
reset role;
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030') ->> 'payoutId',
  'cc000003-0000-0000-0000-000000000013'::uuid::text,
  'a ordem aprovada antes da troca da chave sai para a mesma carteira'
);
update public.eva_finance_payouts
   set status = 'paid', provider_payout_id = 'bank-13', provider = 'bank_test'
 where id = 'cc000003-0000-0000-0000-000000000013'::uuid;

-- 3. Pessoa sem carteira: a Diretoria registra e a ordem aprovada sai; ninguém registra a própria.
select pg_temp.seed_order(14, 'cc000000-0000-0000-0000-000000000004', 'cc000000-0000-0000-0000-000000000042', 'approved');
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select is(
  (select x ->> 'parkedReason'
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'parked') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000014'::uuid::text),
  'account_pending',
  'sem carteira a ordem aparece parada'
);
select throws_ok(
  $$select public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000001', 'bank_test', 'production', 'wallet-new', 'Minha própria conta')$$,
  '42501', 'bank_wallet_self_forbidden', 'ninguém registra a própria carteira'
);
select throws_ok(
  $$select public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000005', 'bank_test', 'production', 'wallet-new', 'Pessoa de fora')$$,
  '42501', 'bank_wallet_forbidden', 'pessoa de outra empresa não entra'
);
select throws_ok(
  $$select public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000004', 'bank_test', 'production', 'wallet-prod', 'Carteira da empresa')$$,
  '23505', 'bank_wallet_in_use', 'a carteira da empresa não vira conta de pessoa'
);
select throws_ok(
  $$select public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000004', 'bank_test', 'production', 'wallet-seller', 'Carteira de outro')$$,
  '23505', 'bank_wallet_in_use', 'a carteira de outra pessoa não é reaproveitada'
);
select throws_ok(
  $$select public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000004', 'bank_test', 'production', 'wallet-new', 'ok')$$,
  '22023', 'bank_wallet_reason_required', 'motivo é obrigatório'
);
select is(
  public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000004', 'bank_test', 'production', 'wallet-new', 'Conta aberta com o banco') ->> 'status',
  'active',
  'a Diretoria registra a carteira e ativa a conta'
);
select throws_ok(
  $$select public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000004', 'bank_test', 'production', 'wallet-other', 'Trocar a carteira')$$,
  '55000', 'bank_wallet_has_open_orders', 'não troca a carteira debaixo de ordem aprovada'
);
reset role;
select pg_temp.as_user('cc000000-0000-0000-0000-000000000002');
set local role authenticated;
select throws_ok(
  $$select public.eva_bank_person_wallet_set('cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000004', 'bank_test', 'production', 'wallet-x', 'Sou vendedor')$$,
  '42501', 'bank_wallet_forbidden', 'quem não é da Diretoria não registra'
);
reset role;
select is(
  (select e.actor_user_id from private.eva_bank_account_events e
    where e.bank_account_id = 'cc000000-0000-0000-0000-000000000042' and e.event_type = 'person.wallet_registered'),
  'cc000000-0000-0000-0000-000000000001'::uuid,
  'o registro da carteira fica na trilha da conta'
);
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030') ->> 'destinationWalletId',
  'wallet-new',
  'a ordem aprovada sai para a carteira registrada'
);
update public.eva_finance_payouts
   set status = 'paid', provider_payout_id = 'bank-14', provider = 'bank_test'
 where id = 'cc000003-0000-0000-0000-000000000014'::uuid;

-- 3. Conta ativa sem carteira ou sem ambiente não existe.
select throws_ok(
  $$insert into public.eva_bank_accounts (owner_kind, user_id, status) values ('person', 'cc000000-0000-0000-0000-000000000005', 'active')$$,
  '23514', null, 'conta ativa sem carteira não existe'
);
select throws_ok(
  $$insert into public.eva_bank_accounts (owner_kind, user_id, wallet_id, status) values ('person', 'cc000000-0000-0000-0000-000000000005', 'wallet-y', 'pending_validation')$$,
  '23514', null, 'carteira sem provedor e ambiente não existe'
);

-- 3. Carteira mudou de verdade: a ordem aprovada fica parada e volta como nova ordem, para nova aprovação.
select pg_temp.seed_order(15, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040', 'approved');
update public.eva_bank_accounts set wallet_id = 'wallet-seller-2'
 where user_id = 'cc000000-0000-0000-0000-000000000002' and status = 'active';
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030'),
  null,
  'a ordem não sai para carteira que a Diretoria não aprovou'
);
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select is(
  (select x ->> 'parkedReason'
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'parked') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000015'::uuid::text),
  'account_replaced',
  'a lista explica por que a ordem parou'
);
select is(
  public.eva_payout_reopen('cc000003-0000-0000-0000-000000000015'::uuid, 'Vendedor trocou de conta') ->> 'status',
  'requested',
  'a Diretoria devolve a ordem aprovada como nova ordem'
);
reset role;
select is(
  (select p.status from public.eva_finance_payouts p where p.id = 'cc000003-0000-0000-0000-000000000015'::uuid),
  'cancelled',
  'a ordem antiga fica cancelada, como trilha'
);
update public.eva_bank_accounts set wallet_id = 'wallet-seller'
 where user_id = 'cc000000-0000-0000-0000-000000000002' and status = 'active';

-- Ordem que o executor pega sozinho não volta por aqui.
select pg_temp.seed_order(16, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040', 'approved');
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select throws_ok(
  format($$select public.eva_payout_reopen(%L, 'Sem motivo real')$$, 'cc000003-0000-0000-0000-000000000016'::uuid),
  '55000', 'payout_not_parked', 'ordem aprovada pronta para sair não é reaberta'
);
reset role;

-- 8. Comissão cancelada, ou com falha aberta da ponte, não sai.
insert into private.eva_bank_bridge_failures (action, source_id, empresa_id, error_code, error_message) values
  ('settlement_reverse', 'cc000001-0000-0000-0000-000000000016', 'cc000000-0000-0000-0000-000000000010', 'XX000', 'falha');
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030'), null,
  'falha aberta da ponte segura a ordem'
);
update private.eva_bank_bridge_failures set resolved_at = now()
 where source_id = 'cc000001-0000-0000-0000-000000000016';

set local session_replication_role = replica;
insert into private.eva_sales_commission_entitlements (
  id, contract_id, empresa_id, seller_user_id, period_month, plan_version, production_cents,
  excess_cents, multiplier_bps, entitlement_cents, first_payment_at
) values (
  'cc000004-0000-0000-0000-000000000016', 'cc000006-0000-0000-0000-000000000016',
  'cc000000-0000-0000-0000-000000000010', 'cc000000-0000-0000-0000-000000000002', '2026-10-01', 1,
  1000, 0, 10000, 1000, '2026-10-10 15:00:00+00'
);
set local session_replication_role = origin;
insert into private.eva_bank_bridge_failures (action, source_id, empresa_id, error_code, error_message) values
  ('contract_cancel', 'cc000006-0000-0000-0000-000000000016', 'cc000000-0000-0000-0000-000000000010', 'XX000', 'falha');
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030'), null,
  'cancelamento de contrato que falhou também segura a ordem'
);
select pg_temp.as_user('cc000000-0000-0000-0000-000000000001');
set local role authenticated;
select is(
  (select x ->> 'parkedReason'
     from jsonb_array_elements(public.eva_payout_attention_list('cc000000-0000-0000-0000-000000000010') -> 'parked') x
    where x ->> 'id' = 'cc000003-0000-0000-0000-000000000016'::uuid::text),
  'commission_on_hold',
  'a ordem segura aparece para a Diretoria'
);
reset role;
update private.eva_bank_bridge_failures set resolved_at = now()
 where source_id = 'cc000006-0000-0000-0000-000000000016';

set local session_replication_role = replica;
update private.eva_sales_commission_settlements set status = 'reversed', reversed_at = now()
 where id = 'cc000001-0000-0000-0000-000000000016';
set local session_replication_role = origin;
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030'), null,
  'comissão que não está mais ganha não sai'
);
set local session_replication_role = replica;
update private.eva_sales_commission_settlements set status = 'earned', reversed_at = null
 where id = 'cc000001-0000-0000-0000-000000000016';
set local session_replication_role = origin;
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030') ->> 'payoutId',
  'cc000003-0000-0000-0000-000000000016'::uuid::text,
  'comissão ganha e sem falha aberta sai'
);
update public.eva_finance_payouts
   set status = 'paid', provider_payout_id = 'bank-16', provider = 'bank_test'
 where id = 'cc000003-0000-0000-0000-000000000016'::uuid;

-- 9. Dinheiro de teste nunca quita ordem real.
select pg_temp.seed_order(17, 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000040', 'approved');
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000031'), null,
  'a conta de teste não pega ordem de conta de produção'
);
select is(
  (select array_agg(x ->> 'environment' order by x ->> 'environment')
     from jsonb_array_elements(public.eva_bank_payout_scopes('bank_test')) x),
  array['production'],
  'só abre escopo no ambiente com trabalho; a outra conta ativa em outro ambiente não fecha a empresa'
);
select pg_temp.seed_order(18, 'cc000000-0000-0000-0000-000000000003', 'cc000000-0000-0000-0000-000000000041', 'approved');
select is(
  (select array_agg(x ->> 'environment' order by x ->> 'environment')
     from jsonb_array_elements(public.eva_bank_payout_scopes('bank_test')) x),
  array['production', 'sandbox'],
  'cada ambiente abre o próprio escopo'
);
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000031') ->> 'payoutId',
  'cc000003-0000-0000-0000-000000000018'::uuid::text,
  'a conta de teste pega só a ordem da conta de teste'
);
select is(
  public.eva_bank_payout_claim('cc000000-0000-0000-0000-000000000030') ->> 'payoutId',
  'cc000003-0000-0000-0000-000000000017'::uuid::text,
  'a conta de produção pega a ordem de produção'
);

-- 10. Conta de cobrança exata: suspensa só para leitura.
set local session_replication_role = replica;
insert into private.eva_billing_accounts (
  id, empresa_id, owner_kind, legal_document, legal_name, gateway, environment, account_ref,
  api_key_vault_name, status
) values (
  'cc000000-0000-0000-0000-000000000050', 'cc000000-0000-0000-0000-000000000010', 'customer',
  '11222333000181', 'Revisão Tenant', 'bank_test', 'sandbox', 'acc-suspended',
  'eva_gateway/review-suspended', 'suspended'
);
set local session_replication_role = origin;
select is(
  public.eva_bank_connection_resolve_account('cc000000-0000-0000-0000-000000000050', 'bank_test', 'sandbox'),
  null,
  'sem pedir leitura, conta suspensa não resolve'
);
select is(
  public.eva_bank_connection_resolve_account('cc000000-0000-0000-0000-000000000050', 'bank_test', 'sandbox', true) ->> 'accountRef',
  'acc-suspended',
  'a leitura da cobrança viva resolve a conta suspensa pelo id'
);
select is(
  public.eva_bank_connection_resolve_account('cc000000-0000-0000-0000-000000000050', 'bank_test', 'production', true),
  null,
  'outro ambiente não resolve nem para leitura'
);

select * from finish();
rollback;
