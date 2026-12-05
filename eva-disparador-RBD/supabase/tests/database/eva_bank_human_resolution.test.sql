-- 20261107130300_eva_bank_human_resolution. Sintético; tudo volta no rollback.
-- Saída humana da ordem travada e da cobrança em conferência: só Diretoria, com motivo e auditoria,
-- sem depender das flags e sem reenvio; 'failed' devolve o que foi reservado.
begin;

create extension if not exists pgtap with schema extensions;
select no_plan();

-- Fixtures sintéticas. Gatilhos e FKs ficam desligados só enquanto o cenário é montado.
set local session_replication_role = replica;
insert into auth.users (id) values
  ('bd000000-0000-0000-0000-000000000001'),
  ('bd000000-0000-0000-0000-000000000002'),
  ('bd000000-0000-0000-0000-000000000003'),
  ('bd000000-0000-0000-0000-000000000004')
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('bd000000-0000-0000-0000-000000000001', 'Resolve Diretoria', 'resolve-owner@example.test', true),
  ('bd000000-0000-0000-0000-000000000002', 'Resolve Vendedor', 'resolve-seller@example.test', true),
  ('bd000000-0000-0000-0000-000000000003', 'Resolve Outra Diretoria', 'resolve-other@example.test', true),
  ('bd000000-0000-0000-0000-000000000004', 'Resolve Vendedor Ativo', 'resolve-active@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('bd000000-0000-0000-0000-000000000010', 'Resolve Tenant', 'resolve-tenant', true),
  ('bd000000-0000-0000-0000-000000000011', 'Resolve Outro Tenant', 'resolve-other-tenant', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('bd000000-0000-0000-0000-000000000010', 'bd000000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('bd000000-0000-0000-0000-000000000010', 'bd000000-0000-0000-0000-000000000002', 'seller', '{}'::jsonb, true),
  ('bd000000-0000-0000-0000-000000000010', 'bd000000-0000-0000-0000-000000000004', 'seller', '{}'::jsonb, true),
  ('bd000000-0000-0000-0000-000000000011', 'bd000000-0000-0000-0000-000000000003', 'admin', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;
insert into private.eva_finance_governance_members (empresa_id, user_id, governance_role, active, seeded_by) values
  ('bd000000-0000-0000-0000-000000000010', 'bd000000-0000-0000-0000-000000000001', 'c_level', true, 'pgtap'),
  ('bd000000-0000-0000-0000-000000000011', 'bd000000-0000-0000-0000-000000000003', 'c_level', true, 'pgtap')
on conflict (empresa_id, user_id) do update set active = true;
insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
  supervisor_user_id, franchise_owner_user_id, active
) values (
  'bd000000-0000-0000-0000-000000000020', 'bd000000-0000-0000-0000-000000000010', 'RESOLVE', 'Resolve Unidade',
  'corporate_owned', 'full', 100, 0, null, null, true
);
insert into private.eva_billing_providers (code, name) values ('bank_test', 'Banco de teste')
  on conflict (code) do nothing;
insert into public.eva_bank_accounts (id, owner_kind, empresa_id, provider, environment, wallet_id, status) values
  ('bd000000-0000-0000-0000-000000000030', 'empresa', 'bd000000-0000-0000-0000-000000000010',
   'bank_test', 'sandbox', 'wallet-resolve-source', 'active');
insert into public.eva_bank_accounts (id, owner_kind, user_id, provider, environment, wallet_id, status) values
  ('bd000000-0000-0000-0000-000000000031', 'person', 'bd000000-0000-0000-0000-000000000002',
   'bank_test', 'sandbox', 'wallet-resolve-pending', 'pending_validation'),
  ('bd000000-0000-0000-0000-000000000032', 'person', 'bd000000-0000-0000-0000-000000000004',
   'bank_test', 'sandbox', 'wallet-resolve-active', 'active');

-- 1 a 3: comissão de 1000 com 300 abatidos, ordem de 700. 4: ordem de quem resolve. 5: ainda em consulta.
-- 6: aprovada parada. 7: aprovada com conta ativa. 8: manual, sem chave. 9: já paga, dona do id 'bank-used'.
insert into private.eva_sales_commission_settlements (
  id, entitlement_id, payment_id, sequence_number, amount_cents, status
)
select
  ('bd000000-0000-0000-0000-00000000005' || n)::uuid,
  ('bd000000-0000-0000-0000-0000000000e' || n)::uuid,
  ('bd000000-0000-0000-0000-0000000000f' || n)::uuid,
  1, 1000, case when n = 3 then 'reversed' else 'earned' end
from unnest(array[1, 2, 3, 6, 7]) n;
insert into public.eva_finance_wallet_entries (
  id, empresa_id, beneficiary_user_id, amount_cents, status, source_settlement_id
)
select
  ('bd000000-0000-0000-0000-00000000004' || n)::uuid,
  'bd000000-0000-0000-0000-000000000010',
  case when n = 4 then 'bd000000-0000-0000-0000-000000000001'::uuid
       when n in (7, 9) then 'bd000000-0000-0000-0000-000000000004'::uuid
       else 'bd000000-0000-0000-0000-000000000002'::uuid end,
  1000,
  'available',
  case when n <= 3 or n in (6, 7) then ('bd000000-0000-0000-0000-00000000005' || n)::uuid end
from generate_series(1, 9) n;
insert into public.eva_bank_commission_clawbacks (
  id, empresa_id, settlement_id, wallet_entry_id, seller_user_id, amount_cents, status, reason, allocation
)
select
  ('bd000000-0000-0000-0000-00000000008' || n)::uuid,
  'bd000000-0000-0000-0000-000000000010',
  ('bd000000-0000-0000-0000-0000000000a' || n)::uuid,
  ('bd000000-0000-0000-0000-0000000000b' || n)::uuid,
  'bd000000-0000-0000-0000-000000000002',
  300, 'allocated', 'Débito antigo', '{"sellerCents": 300}'::jsonb
from generate_series(1, 3) n;
insert into public.eva_bank_clawback_offsets (
  id, empresa_id, seller_user_id, clawback_id, settlement_id, wallet_entry_id, amount_cents
)
select
  ('bd000000-0000-0000-0000-00000000009' || n)::uuid,
  'bd000000-0000-0000-0000-000000000010',
  'bd000000-0000-0000-0000-000000000002',
  ('bd000000-0000-0000-0000-00000000008' || n)::uuid,
  ('bd000000-0000-0000-0000-00000000005' || n)::uuid,
  ('bd000000-0000-0000-0000-00000000004' || n)::uuid,
  300
from generate_series(1, 3) n;
insert into public.eva_finance_payouts (
  id, empresa_id, beneficiary_user_id, amount_cents, status, wallet_entry_id, idempotency_key,
  beneficiary_bank_account_id, provider, provider_payout_id, failure_code, failure_reason, created_at
)
select
  ('bd000000-0000-0000-0000-00000000006' || n)::uuid,
  'bd000000-0000-0000-0000-000000000010',
  case when n = 4 then 'bd000000-0000-0000-0000-000000000001'::uuid
       when n in (7, 9) then 'bd000000-0000-0000-0000-000000000004'::uuid
       else 'bd000000-0000-0000-0000-000000000002'::uuid end,
  case when n <= 3 then 700 else 1000 end,
  case when n <= 5 then 'uncertain' when n = 9 then 'paid' else 'approved' end,
  ('bd000000-0000-0000-0000-00000000004' || n)::uuid,
  case when n <> 8 then 'eva-payout:resolve' || n end,
  case when n in (7, 9) then 'bd000000-0000-0000-0000-000000000032'::uuid
       when n = 6 then 'bd000000-0000-0000-0000-000000000031'::uuid end,
  case when n <= 5 or n = 9 then 'bank_test' end,
  case when n = 2 then 'bank-accepted' when n = 9 then 'bank-used' end,
  case when n <= 4 then 'bank_lookup_ambiguous' end,
  case when n <= 4 then 'O extrato mostra mais de um lançamento para esta ordem.' end,
  now() + (n || ' minutes')::interval
from generate_series(1, 9) n;
-- Comissão 3: cancelada durante o envio. A franquia carrega o adiantamento no razão.
insert into public.eva_bank_commission_clawbacks (
  id, empresa_id, settlement_id, wallet_entry_id, payout_id, seller_user_id, business_unit_id,
  amount_cents, status, reason
) values (
  'bd000000-0000-0000-0000-000000000093', 'bd000000-0000-0000-0000-000000000010',
  'bd000000-0000-0000-0000-000000000053', 'bd000000-0000-0000-0000-000000000043',
  'bd000000-0000-0000-0000-000000000063', 'bd000000-0000-0000-0000-000000000002',
  'bd000000-0000-0000-0000-000000000020', 1000, 'awaiting_payout_outcome', 'Contrato cancelado'
);
insert into public.eva_franchise_ledger_entries (
  empresa_id, business_unit_id, kind, amount_cents, event_key, description, settlement_id
) values (
  'bd000000-0000-0000-0000-000000000010', 'bd000000-0000-0000-0000-000000000020', 'commission_advance',
  -1000, 'commission_advance:bd000000-0000-0000-0000-000000000053', 'Comissão de vendedor adiantada pela Yatta',
  'bd000000-0000-0000-0000-000000000053'
);

insert into private.eva_billing_accounts (
  id, empresa_id, owner_kind, legal_document, legal_name, gateway, environment, account_ref,
  api_key_vault_name, status
) values (
  'bd000000-0000-0000-0000-000000000021', 'bd000000-0000-0000-0000-000000000010', 'customer',
  '11222333000181', 'Resolve Tenant', 'bank_test', 'sandbox', 'acc-resolve',
  'eva_gateway/resolve-test', 'active'
);
insert into private.eva_gateway_charges (
  id, provider_key, billing_account_id, empresa_id, external_reference, external_charge_id,
  amount_cents, due_date, method, status, review_reason, sync_failures, last_sync_error
)
select
  ('bd000000-0000-0000-0000-0000000000c' || n)::uuid,
  'bank_test',
  'bd000000-0000-0000-0000-000000000021',
  'bd000000-0000-0000-0000-000000000010',
  'REF-RESOLVE-' || n,
  case when n = 2 then 'ext-recorded' end,
  9990, '2026-11-20', 'PIX', 'REVIEW',
  case when n = 2 then 'gateway_charge_amount_mismatch' else 'gateway_charge_outcome_unknown' end,
  3, 'read_failed'
from generate_series(1, 3) n;
insert into public.eva_data_quality_issues (
  empresa_id, entity_type, entity_id, issue_code, severity, status, resolved_at
) values
  ('bd000000-0000-0000-0000-000000000010', 'finance.gateway_charge', 'bd000000-0000-0000-0000-0000000000c1',
   'cobranca_travada', 'ERROR', 'OPEN', null),
  ('bd000000-0000-0000-0000-000000000010', 'finance.gateway_charge', 'bd000000-0000-0000-0000-0000000000c1',
   'cobranca_travada', 'ERROR', 'RESOLVED', now() - interval '1 day');
set local session_replication_role = origin;

-- Superfície.
select ok(
  not has_function_privilege('anon', 'public.eva_payout_attention_list(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_payout_resolve(uuid,text,text,text,boolean)', 'execute')
  and not has_function_privilege('anon', 'public.eva_gateway_charge_review_list(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_gateway_charge_review_resolve(uuid,text,text,text)', 'execute'),
  'anon não executa'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_payout_attention_list(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_payout_resolve(uuid,text,text,text,boolean)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_gateway_charge_review_list(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_gateway_charge_review_resolve(uuid,text,text,text)', 'execute'),
  'authenticated executa; o acesso é conferido por dentro'
);
select is(
  (select count(*)::integer
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('eva_payout_attention_list', 'eva_payout_resolve',
                        'eva_gateway_charge_review_list', 'eva_gateway_charge_review_resolve')
      and p.prosecdef
      and p.proconfig = array['search_path=""']),
  4,
  'as quatro são DEFINER com search_path vazio'
);

-- Quem não é da Diretoria, ou é de outra empresa, não passa nem com a flag desligada.
select set_config('request.jwt.claims', '{"sub":"bd000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_payout_attention_list('bd000000-0000-0000-0000-000000000010')$$,
  '42501', 'payout_forbidden', 'vendedor não lista'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'paid', 'Conferido no extrato', 'bank-x')$$,
  '42501', 'payout_forbidden', 'vendedor não resolve a própria ordem'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_list('bd000000-0000-0000-0000-000000000010')$$,
  '42501', 'gateway_charge_forbidden', 'vendedor não lista cobranças'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c1', 'FAILED', 'Conferido no painel')$$,
  '42501', 'gateway_charge_forbidden', 'vendedor não resolve cobrança'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"bd000000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'failed', 'Conferido no extrato')$$,
  '42501', 'payout_forbidden', 'Diretoria de outra empresa não resolve ordem'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c1', 'FAILED', 'Conferido no painel')$$,
  '42501', 'gateway_charge_forbidden', 'Diretoria de outra empresa não resolve cobrança'
);
reset role;

select set_config('request.jwt.claims', '{"role":"anon"}', true);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'failed', 'Conferido no extrato')$$,
  '42501', 'payout_forbidden', 'sem sessão não resolve'
);

-- Flag desligada não esconde a saída humana: lê tudo, e diz que a flag está desligada.
select set_config('request.jwt.claims', '{"sub":"bd000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select array[
     jsonb_array_length(l -> 'stuck')::text, jsonb_array_length(l -> 'parked')::text, l ->> 'enabled'
   ] from public.eva_payout_attention_list('bd000000-0000-0000-0000-000000000010') l),
  array['4', '1', 'false'],
  'flag desligada lista as ordens abertas'
);
select ok(
  position('bank_payouts_disabled' in (
    select p.prosrc from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'eva_payout_resolve'
  )) = 0,
  'flag desligada não prende ordem travada'
);
select is(
  (select array[jsonb_array_length(l -> 'items')::text, l ->> 'enabled']
     from public.eva_gateway_charge_review_list('bd000000-0000-0000-0000-000000000010') l),
  array['3', 'false'],
  'flag desligada lista a cobrança em conferência'
);
select ok(
  position('gateway_charge_sync_disabled' in (
    select p.prosrc from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'eva_gateway_charge_review_resolve'
  )) = 0,
  'flag desligada não prende cobrança em conferência'
);
reset role;

insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled) values
  ('bd000000-0000-0000-0000-000000000010', 'eva.bank_payouts', true),
  ('bd000000-0000-0000-0000-000000000010', 'eva.gateway_charge_sync', true);

set local role authenticated;

-- Lista: travadas e paradas, cada uma com o motivo.
select is(
  (select array_agg(x ->> 'id' order by x ->> 'id')
     from jsonb_array_elements(
       public.eva_payout_attention_list('bd000000-0000-0000-0000-000000000010') -> 'stuck') x),
  array[
    'bd000000-0000-0000-0000-000000000061', 'bd000000-0000-0000-0000-000000000062',
    'bd000000-0000-0000-0000-000000000063', 'bd000000-0000-0000-0000-000000000064'
  ],
  'só ordem incerta com failure_code é travada'
);
select is(
  public.eva_payout_attention_list('bd000000-0000-0000-0000-000000000010') -> 'stuck' -> 0 ->> 'failureCode',
  'bank_lookup_ambiguous',
  'a travada traz o motivo'
);
select is(
  (select count(*)::integer
     from jsonb_array_elements(
       public.eva_payout_attention_list('bd000000-0000-0000-0000-000000000010') -> 'stuck') x
    where (x ->> 'ownPayout')::boolean),
  1,
  'a tela sabe qual ordem é de quem lê'
);
select is(
  jsonb_array_length(public.eva_payout_attention_list('bd000000-0000-0000-0000-000000000010') -> 'parked'),
  1,
  'parada só a aprovada com chave e conta fora de active'
);
select is(
  (public.eva_payout_attention_list('bd000000-0000-0000-0000-000000000010') -> 'parked' -> 0)
    - 'createdAt' - 'kind' - 'beneficiaryName',
  '{"id": "bd000000-0000-0000-0000-000000000066", "amountCents": 1000, "parkedReason": "account_pending",
    "beneficiaryUserId": "bd000000-0000-0000-0000-000000000002", "ownPayout": false}'::jsonb,
  'a parada traz o motivo e nenhum dado da conta'
);

-- Validações, sem mudar nada.
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'processing', 'Conferido no extrato')$$,
  '22023', 'payout_resolution_invalid', 'só paid ou failed: nunca volta para envio'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'failed', '  ok  ')$$,
  '22023', 'payout_reason_required', 'motivo é obrigatório'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'paid', 'Conferido no extrato')$$,
  '22023', 'payout_provider_id_required', 'pago sem id do banco é recusado'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'paid', 'Conferido no extrato', 'bank-used')$$,
  '23505', 'payout_provider_id_in_use', 'um lançamento não prova duas ordens'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000064', 'failed', 'Minha própria ordem')$$,
  '42501', 'payout_self_resolution_forbidden', 'ninguém resolve a própria ordem'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000065', 'failed', 'Conferido no extrato')$$,
  '55000', 'payout_not_stuck', 'incerta ainda em consulta não é da pessoa'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000066', 'failed', 'Conferido no extrato')$$,
  '55000', 'payout_not_stuck', 'aprovada parada não se resolve por aqui'
);

-- Pago: baixa o saldo e realiza o abatimento.
select is(
  public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'paid', 'Conferido no extrato', 'bank-paid') ->> 'status',
  'paid',
  'a Diretoria fecha como paga'
);
select throws_ok(
  $$select public.eva_payout_resolve('bd000000-0000-0000-0000-000000000061', 'failed', 'Conferido no extrato')$$,
  '55000', 'payout_not_stuck', 'ordem resolvida não muda de novo'
);

-- Falhou com a comissão viva.
select is(
  public.eva_payout_resolve('bd000000-0000-0000-0000-000000000062', 'failed', 'O extrato não mostra a saída', null, true) ->> 'status',
  'failed',
  'a Diretoria fecha como falha'
);

-- Falhou com a comissão cancelada durante o envio.
select is(
  public.eva_payout_resolve('bd000000-0000-0000-0000-000000000063', 'failed', 'O extrato não mostra a saída', null, true) ->> 'status',
  'failed',
  'falha com a comissão cancelada'
);
reset role;

select is(
  (select array[p.status, p.provider_payout_id, p.provider_status, coalesce(p.failure_code, 'sem-falha')]
     from public.eva_finance_payouts p where p.id = 'bd000000-0000-0000-0000-000000000061'),
  array['paid', 'bank-paid', 'HUMAN_RESOLVED', 'sem-falha'],
  'pago grava o id do banco e sai da trava'
);
select is(
  (select w.status from public.eva_finance_wallet_entries w where w.id = 'bd000000-0000-0000-0000-000000000041'),
  'withdrawn',
  'pago baixa o saldo'
);
select is(
  (select o.status from public.eva_bank_clawback_offsets o where o.id = 'bd000000-0000-0000-0000-000000000091'),
  'settled',
  'pago realiza o abatimento'
);
select is(
  (select a.actor_user_id from public.eva_finance_audit_events a
    where a.event_type = 'bank.payout_human_resolved' and a.entity_id = 'bd000000-0000-0000-0000-000000000061'),
  'bd000000-0000-0000-0000-000000000001'::uuid,
  'a auditoria grava quem resolveu'
);
select is(
  (select a.reason || '|' || (a.before_data ->> 'failureCode') || '|' || (a.after_data ->> 'resent')
     from public.eva_finance_audit_events a
    where a.event_type = 'bank.payout_human_resolved' and a.entity_id = 'bd000000-0000-0000-0000-000000000061'),
  'Conferido no extrato|bank_lookup_ambiguous|false',
  'a auditoria grava o motivo, o estado anterior e que nada foi reenviado'
);

select is(
  (select array[p.status, p.failure_code, p.failure_reason, p.provider_payout_id]
     from public.eva_finance_payouts p where p.id = 'bd000000-0000-0000-0000-000000000062'),
  array['failed', 'bank_lookup_ambiguous', 'O extrato não mostra a saída', 'bank-accepted'],
  'falha mantém o código e o id já conhecido'
);
select is(
  (select w.status from public.eva_finance_wallet_entries w where w.id = 'bd000000-0000-0000-0000-000000000042'),
  'available',
  'comissão viva: o saldo volta para o vendedor'
);
select is(
  (select o.status from public.eva_bank_clawback_offsets o where o.id = 'bd000000-0000-0000-0000-000000000092'),
  'reserved',
  'comissão viva: o abatimento segue preso à mesma comissão'
);

select is(
  (select w.status from public.eva_finance_wallet_entries w where w.id = 'bd000000-0000-0000-0000-000000000043'),
  'reversed',
  'comissão cancelada: o saldo é desfeito'
);
select is(
  (select c.status from public.eva_bank_commission_clawbacks c where c.id = 'bd000000-0000-0000-0000-000000000093'),
  'voided',
  'comissão cancelada: não nasce débito por dinheiro que não saiu'
);
select is(
  (select o.status from public.eva_bank_clawback_offsets o where o.id = 'bd000000-0000-0000-0000-000000000093'),
  'released',
  'comissão cancelada: o abatimento volta a valer'
);
select is(
  (select sum(l.amount_cents)::bigint from public.eva_franchise_ledger_entries l
    where l.business_unit_id = 'bd000000-0000-0000-0000-000000000020'),
  0::bigint,
  'comissão cancelada: o razão da franquia volta a zero'
);

-- Nenhum reenvio: a nova ordem é aberta pela Diretoria, em outra linha, com outra chave e pelo líquido.
select is(
  (select count(*)::integer from public.eva_finance_payouts p
    where p.wallet_entry_id = 'bd000000-0000-0000-0000-000000000042'),
  1,
  'resolver não abre ordem nova'
);
update public.eva_finance_payouts set bank_key_open_until = now() - interval '1 minute'
 where id = 'bd000000-0000-0000-0000-000000000062';
select set_config('request.jwt.claims', '{"sub":"bd000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_payout_reopen('bd000000-0000-0000-0000-000000000062', 'Conferido: a ordem antiga não concluiu', true)$$,
  'a Diretoria abre a nova ordem do saldo devolvido'
);
reset role;
select is(
  (select p.amount_cents from public.eva_finance_payouts p
    where p.wallet_entry_id = 'bd000000-0000-0000-0000-000000000042' and p.status = 'requested'),
  700::bigint,
  'a nova ordem sai pelo líquido'
);
select ok(
  (select p.idempotency_key <> 'eva-payout:resolve2' from public.eva_finance_payouts p
    where p.wallet_entry_id = 'bd000000-0000-0000-0000-000000000042' and p.status = 'requested'),
  'a nova ordem tem outra chave'
);

-- Cobrança.
select set_config('request.jwt.claims', '{"sub":"bd000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  jsonb_array_length(public.eva_gateway_charge_review_list('bd000000-0000-0000-0000-000000000010') -> 'items'),
  3,
  'lista as cobranças em conferência'
);
select is(
  public.eva_gateway_charge_review_list('bd000000-0000-0000-0000-000000000010') -> 'items' -> 0 ->> 'reviewReason',
  'gateway_charge_outcome_unknown',
  'a cobrança traz o motivo'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c1', 'DISPATCHING', 'Conferido no painel')$$,
  '22023', 'gateway_charge_resolution_invalid', 'só OPEN ou FAILED: nunca volta para envio'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c1', 'OPEN', 'ok')$$,
  '22023', 'gateway_charge_reason_required', 'motivo é obrigatório'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c1', 'OPEN', 'Conferido no painel')$$,
  '22023', 'gateway_charge_external_id_required', 'OPEN sem id externo é recusado'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c2', 'OPEN', 'Conferido no painel', 'ext-outro')$$,
  '22023', 'gateway_charge_external_id_mismatch', 'não troca o id que veio do provedor'
);
select is(
  public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c1', 'OPEN', 'Conferido no painel', 'ext-1') ->> 'status',
  'OPEN',
  'a conferência devolve a cobrança para a consulta'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c3', 'OPEN', 'Conferido no painel', 'ext-1')$$,
  '23505', 'gateway_charge_external_id_in_use', 'um id externo não vale para duas cobranças'
);
select throws_ok(
  $$select public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c1', 'FAILED', 'Conferido no painel')$$,
  '55000', 'gateway_charge_not_in_review', 'cobrança resolvida não muda de novo'
);
select is(
  public.eva_gateway_charge_review_resolve('bd000000-0000-0000-0000-0000000000c2', 'FAILED', 'Cobrança não existe no painel') ->> 'status',
  'FAILED',
  'a conferência fecha a cobrança como falha'
);
reset role;

select is(
  (select array[g.status, g.external_charge_id, coalesce(g.review_reason, 'sem-motivo'), g.sync_failures::text]
     from private.eva_gateway_charges g where g.id = 'bd000000-0000-0000-0000-0000000000c1'),
  array['OPEN', 'ext-1', 'sem-motivo', '0'],
  'OPEN grava o id e limpa a conferência'
);
select ok(
  (select g.next_sync_at is not null from private.eva_gateway_charges g
    where g.id = 'bd000000-0000-0000-0000-0000000000c1'),
  'OPEN volta só para a consulta'
);
select is(
  (select array[g.status, g.external_charge_id]
     from private.eva_gateway_charges g where g.id = 'bd000000-0000-0000-0000-0000000000c2'),
  array['FAILED', 'ext-recorded'],
  'FAILED mantém o id conhecido'
);
select is(
  (select count(*)::integer from private.eva_gateway_charges g
    where g.empresa_id = 'bd000000-0000-0000-0000-000000000010'),
  3,
  'nenhuma cobrança nova: a referência segue gasta'
);
select is(
  (select array_agg(i.status order by i.status) from public.eva_data_quality_issues i
    where i.entity_id = 'bd000000-0000-0000-0000-0000000000c1' and i.issue_code = 'cobranca_travada'),
  array['RESOLVED'],
  'o alerta fecha, também na segunda conferência da mesma cobrança'
);
select is(
  (select a.actor_user_id::text || '|' || a.reason || '|' || (a.before_data ->> 'reviewReason') || '|' || (a.after_data ->> 'status')
     from public.eva_finance_audit_events a
    where a.event_type = 'gateway.charge_human_resolved' and a.entity_id = 'bd000000-0000-0000-0000-0000000000c1'),
  'bd000000-0000-0000-0000-000000000001|Conferido no painel|gateway_charge_outcome_unknown|OPEN',
  'a auditoria da cobrança grava quem, por quê e o antes e depois'
);

select * from finish();
rollback;
