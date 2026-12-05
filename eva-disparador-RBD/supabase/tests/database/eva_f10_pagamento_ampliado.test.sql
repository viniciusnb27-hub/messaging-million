-- F10 (Trem 47): cartão recorrente (20261031236000), estorno com aprovação (236100),
-- fechamento automático do mês (236200) e dinheiro por CNPJ (236300).
-- Fixtures sintéticas, desfeitas no rollback; nenhuma chamada externa.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Fixtures ──
-- 1 dono único · 2 financeiro (c_level, pede) · 3 supervisor (aprova) · 4 de fora
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
select ('f1000000-0000-4000-8000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000', 'authenticated',
  'authenticated', 'f10-u' || n || '@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 4) n
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
select ('f1000000-0000-4000-8000-00000000000' || n)::uuid, 'F10 U' || n, 'f10-u' || n || '@example.test', true
from generate_series(1, 4) n
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('f1100000-0000-4000-8000-000000000001', 'F10 Tenant', 'f10-tenant', true),
  ('f1100000-0000-4000-8000-000000000002', 'F10 Tenant B', 'f10-tenant-b', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('f1100000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'admin', '{}'::jsonb, true),
  ('f1100000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'c_level', '{}'::jsonb, true),
  ('f1100000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000003', 'supervisor', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true, role = excluded.role;
insert into public.user_roles (user_id, role) values ('f1000000-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
-- Supervisor = papel supervisor com equipe ativa (mesma definição da F1).
insert into public.user_roles (user_id, role) values ('f1000000-0000-4000-8000-000000000003', 'supervisor')
on conflict do nothing;
insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, active) values
  ('f1b00000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'Equipe F10',
   'f1000000-0000-4000-8000-000000000003', true);
insert into private.eva_business_units (id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent,
  external_share_bps, supervisor_user_id, franchise_owner_user_id, active) values
  ('f1c00000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'F10-REV', 'Revenda F10',
   'franchise_external', 'management_only', 0, 3000, 'f1000000-0000-4000-8000-000000000003',
   'f1000000-0000-4000-8000-000000000003', true);
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f1000000-0000-4000-8000-000000000001', true, 'f1000000-0000-4000-8000-000000000001', 'f10 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

select set_config('f10.product', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);

set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('f1400000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', gen_random_uuid(), gen_random_uuid(), 'Lead F10');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id, source_lead_id) values
  ('f1500000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'person', 'Cliente F10', '5541988810001', 'f10', 'c1',
   'f1400000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id, commercial_snapshot, activated_at, product_id, source_lead_id) values
  ('f1600000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'f1500000-0000-4000-8000-000000000001', 'F10-1',
   'active', 5990, 'f10', 'k1', '{"patientPlan":{"totalLives":1}}', '2026-09-01', current_setting('f10.product')::uuid,
   'f1400000-0000-4000-8000-000000000001');
-- 20261109110005: o supervisor só aprova estorno de contrato vendido por alguém da equipe dele.
update public.eva_finance_contracts set seller_user_id = 'f1000000-0000-4000-8000-000000000001'
 where id = 'f1600000-0000-4000-8000-000000000001';
insert into public.commercial_team_members(team_id, seller_user_id, active)
values ('f1b00000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', true);
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('f1700000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000001', 1,
   (now() at time zone 'America/Sao_Paulo')::date - 5, 5990, 'paid', 'f10', 'i1'),
  ('f1700000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000001', 2,
   (now() at time zone 'America/Sao_Paulo')::date + 25, 5990, 'pending', 'f10', 'i2');
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, gateway, environment,
  account_ref, api_key_vault_name, status) values
  ('f1d00000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'customer', '11222333000181',
   'Cliente CNPJ F10', 'asaas', 'production', 'acct-cli-f10', 'f10/cliente', 'active');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id, commercial_snapshot, activated_at, product_id, source_lead_id, billing_account_id) values
  ('f1600000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000001', 'f1500000-0000-4000-8000-000000000001', 'F10-2',
   'active', 9990, 'f10', 'k2', '{"patientPlan":{"totalLives":1}}', '2026-09-01', current_setting('f10.product')::uuid,
   'f1400000-0000-4000-8000-000000000001', 'f1d00000-0000-4000-8000-000000000001');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('f1700000-0000-4000-8000-000000000003', 'f1100000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000002', 1,
   (now() at time zone 'America/Sao_Paulo')::date - 5, 9990, 'paid', 'f10', 'i3');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('f1800000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'f1700000-0000-4000-8000-000000000001', 'asaas',
   'pay_f10_1', 'confirmed', 5990, now() - interval '2 hours'),
  ('f1800000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000001', 'f1700000-0000-4000-8000-000000000002', 'asaas',
   'pay_f10_2p', 'confirmed', 2000, now() - interval '1 hour'),
  ('f1800000-0000-4000-8000-000000000003', 'f1100000-0000-4000-8000-000000000001', 'f1700000-0000-4000-8000-000000000003', 'asaas',
   'pay_f10_cli', 'confirmed', 9990, now() - interval '1 hour');
-- Assinatura no cartão (FKs da intenção desligadas no modo replica) e a recusa na caixa.
insert into private.eva_patient_plan_subscriptions(id, contract_id, intent_id, empresa_id, product_id, actor_user_id,
  external_reference, amount_cents, first_due_date, account_ref, provider_subscription_id, provider_customer_id, status, billing_type) values
  ('f1900000-0000-4000-8000-000000000001', 'f1600000-0000-4000-8000-000000000001', gen_random_uuid(), 'f1100000-0000-4000-8000-000000000001',
   current_setting('f10.product')::uuid, 'f1000000-0000-4000-8000-000000000002', 'f10-ref-1', 5990,
   (now() at time zone 'America/Sao_Paulo')::date - 5, 'acct-f10', 'sub_f10_1', 'cus_f10_1', 'CREATED', 'CREDIT_CARD');
insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, normalized_event) values
  ('f1a00000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'acct-f10', 'evt_f10_refused',
   '{"eventId":"evt_f10_refused","eventType":"PAYMENT_CREDIT_CARD_CAPTURE_REFUSED","paymentId":"pay_f10_2","paymentStatus":"PENDING","grossAmountCents":5990,"netAmountCents":null,"externalReference":"f10-ref-1","paymentDate":null,"subscriptionId":"sub_f10_1","category":"OBSERVE"}'::jsonb),
  ('f1a00000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000001', 'acct-f10', 'evt_f10_other',
   '{"eventId":"evt_f10_other","eventType":"PAYMENT_CREATED","paymentId":"pay_f10_3","paymentStatus":"PENDING","grossAmountCents":5990,"netAmountCents":null,"externalReference":"f10-ref-1","paymentDate":null,"subscriptionId":"sub_f10_1","category":"OBSERVE"}'::jsonb);
set local session_replication_role = origin;

create function pg_temp.as_user(p_n integer) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"f1000000-0000-4000-8000-00000000000%s","role":"authenticated"}', p_n), true),
         set_config('request.jwt.claim.sub', format('f1000000-0000-4000-8000-00000000000%s', p_n), true),
         set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.as_service() returns void language sql as $$
  select set_config('request.jwt.claims', '{"role":"service_role"}', true),
         set_config('request.jwt.claim.sub', '', true),
         set_config('request.jwt.claim.role', 'service_role', true);
$$;
grant execute on function pg_temp.as_user(integer), pg_temp.as_service() to authenticated, service_role;

-- ── Flags, grants e RLS ──
select is((select string_agg(flag_key || '=' || enabled, ',' order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.pagamento_cartao', 'eva.checkout_tela_unica', 'eva.pagamento_cartao_aviso_recusa',
      'eva.finance_estorno', 'eva.finance_month_close_auto', 'eva.finance_dinheiro_por_cnpj')),
  'eva.checkout_tela_unica=false,eva.finance_dinheiro_por_cnpj=false,eva.finance_estorno=false,eva.finance_month_close_auto=false,eva.pagamento_cartao=false,eva.pagamento_cartao_aviso_recusa=false',
  'todas as flags novas nascem desligadas');
select ok(not has_function_privilege('anon', 'public.eva_patient_payment_options()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_finance_refund_request(uuid,uuid,bigint,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_finance_cnpj_money_summary(uuid,date)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_card_refusal_tick(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_finance_refund_dispatch_finish(uuid,integer,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_finance_month_close_auto_tick(timestamptz,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_finance_month_close_auto_tick(timestamptz,integer)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_finance_refund_request(uuid,uuid,bigint,text)', 'EXECUTE'),
  'grants: ticks e resultado do Asaas só service_role; pedidos só authenticated');
select ok((select bool_and(relrowsecurity) from pg_class where oid in
    ('private.eva_finance_refund_requests'::regclass, 'private.eva_patient_card_refusal_notices'::regclass)),
  'tabelas novas com RLS');

-- ── Cartão: a função do pagamento lê a forma gravada; tudo o que existe segue PIX ──
select is((select column_default from information_schema.columns where table_schema = 'private'
    and table_name = 'eva_patient_plan_subscriptions' and column_name = 'billing_type'), '''PIX''::text',
  'assinatura nasce PIX');
select ok(pg_get_functiondef('public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure)
    like '%''billingType'',s.billing_type%'
  and pg_get_functiondef('public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure)
    like '%is distinct from s.billing_type%'
  and pg_get_functiondef('public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure)
    like '%patient_subscription_card_disabled%'
  and pg_get_functiondef('public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure)
    like '%eva.pagamento_cartao%'
  and pg_get_functiondef('public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure)
    like '%eva.asaas_cartao_confirmado%patient_subscription_card_requires_confirmed%'
  and pg_get_functiondef('public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure)
    not like '%is distinct from ''PIX''%',
  'contexto e recibo usam a forma gravada; cartão só com eva.pagamento_cartao e eva.asaas_cartao_confirmado');
select ok(pg_get_functiondef('public.eva_patient_payment_options()'::regprocedure) like '%eva.asaas_cartao_confirmado%',
  'portal só oferece cartão com a baixa do cartão confirmado ligada');
select is((select prosecdef from pg_proc where oid = 'public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure),
  true, 'segurança da função do pagamento intacta');

-- ── Aviso de recusa no cartão ──
select pg_temp.as_user(2);
set local role authenticated;
select throws_ok($$select public.eva_patient_card_refusal_tick(10)$$, '42501', null, 'tick de recusa não é do usuário');
reset role;
select pg_temp.as_service();
set local role service_role;
select is((public.eva_patient_card_refusal_tick(10)->>'noticed')::integer, 0, 'flag desligada: nenhum aviso');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1100000-0000-4000-8000-000000000001', 'eva.pagamento_cartao_aviso_recusa', true);
set local role service_role;
select is((public.eva_patient_card_refusal_tick(10)->>'noticed')::integer, 1, 'recusa vira um aviso');
select is((public.eva_patient_card_refusal_tick(10)->>'scanned')::integer, 0, 'cursor: a rodada seguinte só lê eventos novos');
reset role;
select is((select payload->>'motivo' from public.eva_event_ledger where event_type = 'patient.card.charge_refused'
    and aggregate_id = 'f1600000-0000-4000-8000-000000000001'), 'cartao_recusado', 'evento com motivo para a régua/Flow');
select is((select count(*)::integer from private.eva_finance_asaas_event_inbox where empresa_id = 'f1100000-0000-4000-8000-000000000001'),
  2, 'caixa de eventos intocada');
select is((select last_inbox_id from private.eva_patient_card_refusal_cursors where empresa_id = 'f1100000-0000-4000-8000-000000000001'),
  'f1a00000-0000-4000-8000-000000000001'::uuid, 'cursor parado no último evento de recusa lido');

-- ── Estorno com aprovação ──
select pg_temp.as_user(2);
set local role authenticated;
select throws_ok($$select public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000001', 1000, 'cliente desistiu')$$, '55000', 'finance_refund_disabled', 'flag desligada: sem pedido');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1100000-0000-4000-8000-000000000001', 'eva.finance_estorno', true);
select pg_temp.as_user(4);
set local role authenticated;
select throws_ok($$select public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000001', 1000, 'cliente desistiu')$$, '42501', 'finance_refund_access_denied', 'de fora não pede');
reset role;
select pg_temp.as_user(2);
set local role authenticated;
select throws_ok($$select public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000001', 6000, 'cliente desistiu')$$, '22023', 'finance_refund_amount_invalid', 'não passa do valor pago');
select throws_ok($$select public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000001', 1000, 'x')$$, '22023', 'finance_refund_reason_required', 'motivo obrigatório');
select throws_ok($$select public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000001', 1000, 'cliente desistiu')$$, '22023', 'finance_refund_partial_disabled', 'parcial é recusado: só estorno integral');
select is(public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000001', 5990, 'cliente desistiu')->>'status', 'REQUESTED', 'pedido registrado');
select throws_ok($$select public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000001', 5990, 'outro pedido')$$, '23505', 'finance_refund_already_open', 'um pedido aberto por pagamento');
create temp table f10_req on commit drop as
  select (x->>'id')::uuid as id from jsonb_array_elements(
    public.eva_finance_refund_list('f1100000-0000-4000-8000-000000000001')->'items') x;
grant select on f10_req to authenticated, service_role;
select throws_ok(format($$select public.eva_finance_refund_decide(%L, true)$$, (select id from f10_req)),
  '42501', 'finance_refund_self_approval', 'quem pediu não aprova');
reset role;
select pg_temp.as_user(4);
set local role authenticated;
select throws_ok(format($$select public.eva_finance_refund_decide(%L, true)$$, (select id from f10_req)),
  '42501', 'finance_refund_access_denied', 'de fora não aprova');
reset role;
select pg_temp.as_user(3);
set local role authenticated;
select is(public.eva_finance_refund_decide((select id from f10_req), true, 'ok')->>'status', 'APPROVED', 'supervisor aprova');
select throws_ok(format($$select public.eva_finance_refund_dispatch_claim(%L)$$, (select id from f10_req)),
  '42501', 'finance_refund_access_denied', 'supervisor sem escrita financeira não executa');
reset role;
select pg_temp.as_user(2);
set local role authenticated;
create temp table f10_claim on commit drop as select public.eva_finance_refund_dispatch_claim((select id from f10_req)) as c;
grant select on f10_claim to authenticated, service_role;
select is((select c->>'mode' || ':' || (c->>'productCode') || ':' || (c->>'providerPaymentId') || ':' || (c->>'amountCents') from f10_claim),
  'DISPATCH:MOBIMEDICAL:pay_f10_1:5990', 'execução reservada com o pagamento do Asaas');
select throws_ok(format($$select public.eva_finance_refund_dispatch_finish(%L, 1, 'REFUNDED')$$, (select id from f10_req)),
  '42501', null, 'usuário não grava o resultado do Asaas');
reset role;
select pg_temp.as_service();
set local role service_role;
select is(public.eva_finance_refund_dispatch_finish((select id from f10_req), (select (c->>'version')::integer from f10_claim),
  'RELEASED', null, 'refund_effects_disabled')->>'status', 'APPROVED', 'sem permissão de efeito: volta a aprovado');
reset role;
select pg_temp.as_user(2);
set local role authenticated;
truncate f10_claim;
insert into f10_claim select public.eva_finance_refund_dispatch_claim((select id from f10_req));
reset role;
select pg_temp.as_service();
set local role service_role;
select throws_ok(format($$select public.eva_finance_refund_dispatch_finish(%L, 1, 'REFUNDED')$$, (select id from f10_req)),
  '22023', 'finance_refund_not_dispatching', 'versão antiga não grava');
select is(public.eva_finance_refund_dispatch_finish((select id from f10_req), (select (c->>'version')::integer from f10_claim),
  'REFUNDED', 'REFUNDED', null)->>'status', 'REFUNDED', 'estorno feito');
reset role;
select pg_temp.as_user(2);
set local role authenticated;
select is((select (x->>'refundedCents')::integer from jsonb_array_elements(
    public.eva_finance_refund_list('f1100000-0000-4000-8000-000000000001')->'refundable') x
    where x->>'paymentId' = 'f1800000-0000-4000-8000-000000000001'), 5990, 'lista mostra o já estornado');
reset role;
select is((select string_agg(event_type, ',' order by occurred_at, event_type) from public.eva_event_ledger
    where aggregate_type = 'finance.refund_request' and aggregate_id = (select id from f10_req)),
  'finance.refund.approved,finance.refund.dispatching,finance.refund.dispatching,finance.refund.refunded,finance.refund.released,finance.refund.requested',
  'trilha completa de quem pediu, aprovou e executou');
select is((select status from public.eva_finance_payments where id = 'f1800000-0000-4000-8000-000000000001'),
  'confirmed', 'o pagamento só muda pela caixa do Asaas');

-- Conta de cobrança do cliente: a chave da EVA nunca estorna outra carteira.
select pg_temp.as_user(2);
set local role authenticated;
select throws_ok($$select public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
  'f1800000-0000-4000-8000-000000000003', 1000, 'cliente desistiu')$$, '22023', 'finance_refund_customer_billing_account',
  'pagamento na conta do CNPJ cliente é recusado');
select ok(not exists (select 1 from jsonb_array_elements(
    public.eva_finance_refund_list('f1100000-0000-4000-8000-000000000001')->'refundable') x
    where x->>'paymentId' = 'f1800000-0000-4000-8000-000000000003'), 'nem aparece para estornar');
-- Incerto com saída humana.
create temp table f10_req2 on commit drop as
  select (public.eva_finance_refund_request('f1100000-0000-4000-8000-000000000001',
    'f1800000-0000-4000-8000-000000000002', 2000, 'estorno de outro pagamento')->>'id')::uuid as id;
grant select on f10_req2 to authenticated, service_role;
reset role;
select pg_temp.as_user(3);
set local role authenticated;
select is(public.eva_finance_refund_decide((select id from f10_req2), true)->>'status', 'APPROVED',
  'supervisor com equipe ativa aprova');
reset role;
select pg_temp.as_user(2);
set local role authenticated;
truncate f10_claim;
insert into f10_claim select public.eva_finance_refund_dispatch_claim((select id from f10_req2));
reset role;
select pg_temp.as_service();
set local role service_role;
select is(public.eva_finance_refund_dispatch_finish((select id from f10_req2), (select (c->>'version')::integer from f10_claim),
  'UNKNOWN', 'RECEIVED', 'refund_partial_needs_review')->>'status', 'UNKNOWN', 'resultado incerto');
reset role;
select pg_temp.as_user(2);
set local role authenticated;
select throws_ok(format($$select public.eva_finance_refund_resolve(%L, 'REFUNDED', 'conferido no Asaas')$$, (select id from f10_req2)),
  '42501', 'finance_refund_self_resolve', 'quem pediu não fecha o próprio incerto');
reset role;
select pg_temp.as_user(4);
set local role authenticated;
select throws_ok(format($$select public.eva_finance_refund_resolve(%L, 'REFUNDED', 'conferido no Asaas')$$, (select id from f10_req2)),
  '42501', 'finance_refund_access_denied', 'de fora não fecha o incerto');
reset role;
select pg_temp.as_user(3);
set local role authenticated;
select throws_ok(format($$select public.eva_finance_refund_resolve(%L, 'REFUNDED', 'x')$$, (select id from f10_req2)),
  '22023', 'finance_refund_reason_required', 'fechar exige motivo');
select is(public.eva_finance_refund_resolve((select id from f10_req2), 'REFUNDED', 'conferido no painel do Asaas')->>'status',
  'REFUNDED', 'aprovador fecha o incerto depois de conferir');
reset role;
-- Supervisor sem equipe ativa deixa de aprovar.
update public.commercial_teams set active = false where id = 'f1b00000-0000-4000-8000-000000000001';
select pg_temp.as_user(3);
select is(private.eva_finance_refund_approver('f1100000-0000-4000-8000-000000000001'), false,
  'papel supervisor sem equipe ativa não aprova');
update public.commercial_teams set active = true where id = 'f1b00000-0000-4000-8000-000000000001';

-- ── 20261109110005 (6.3-A): o aprovador depende do contrato ──
select ok(strpos(pg_get_functiondef('public.eva_finance_refund_decide(uuid,boolean,text)'::regprocedure),
    'private.eva_finance_refund_can_decide(r.payment_id)') > 0
  and strpos(pg_get_functiondef('public.eva_finance_refund_resolve(uuid,text,text)'::regprocedure),
    'private.eva_finance_refund_can_decide(r.payment_id)') > 0,
  'aprovar e fechar o incerto passam pela regra do contrato');
select ok(not has_function_privilege('authenticated', 'private.eva_finance_refund_can_decide(uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_finance_refund_can_decide(uuid)', 'EXECUTE'),
  'nenhum papel da API executa a regra direto');
select pg_temp.as_user(3);
select is(private.eva_finance_refund_can_decide('f1800000-0000-4000-8000-000000000001'), true,
  'supervisor decide o contrato de um vendedor da equipe dele');
update public.commercial_team_members set active = false where team_id = 'f1b00000-0000-4000-8000-000000000001';
select is(private.eva_finance_refund_can_decide('f1800000-0000-4000-8000-000000000001'), false,
  'vendedor que saiu da equipe: o supervisor não decide mais');
update public.commercial_team_members set active = true where team_id = 'f1b00000-0000-4000-8000-000000000001';
update public.commercial_teams set supervisor_user_id = 'f1000000-0000-4000-8000-000000000002'
 where id = 'f1b00000-0000-4000-8000-000000000001';
insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, active) values
  ('f1b00000-0000-4000-8000-000000000002', 'f1100000-0000-4000-8000-000000000001', 'Outra equipe F10',
   'f1000000-0000-4000-8000-000000000003', true);
select is(private.eva_finance_refund_approver('f1100000-0000-4000-8000-000000000001'), true,
  'o supervisor de outra equipe segue aprovador da empresa');
select is(private.eva_finance_refund_can_decide('f1800000-0000-4000-8000-000000000001'), false,
  'mas não decide o estorno de cliente de outra equipe');
update public.commercial_teams set supervisor_user_id = 'f1000000-0000-4000-8000-000000000003'
 where id = 'f1b00000-0000-4000-8000-000000000001';
update public.eva_finance_contracts set seller_user_id = null where id = 'f1600000-0000-4000-8000-000000000001';
select is(private.eva_finance_refund_can_decide('f1800000-0000-4000-8000-000000000001'), false,
  'contrato sem vendedor: o supervisor não decide');
select pg_temp.as_user(2);
select is(private.eva_finance_refund_can_decide('f1800000-0000-4000-8000-000000000001'), true,
  'contrato sem vendedor: a Diretoria decide');
select is(private.eva_finance_refund_can_decide('f1800000-0000-4000-8000-0000000000ff'), false,
  'pagamento inexistente nunca autoriza');
update public.eva_finance_contracts set seller_user_id = 'f1000000-0000-4000-8000-000000000001'
 where id = 'f1600000-0000-4000-8000-000000000001';

-- ── Fechamento automático do mês (caminho do sistema, sem se passar por ninguém) ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1100000-0000-4000-8000-000000000001', 'eva.finance_month_close', true),
       ('f1100000-0000-4000-8000-000000000001', 'eva.finance_month_close_auto', true),
       ('f1100000-0000-4000-8000-000000000002', 'eva.finance_month_close', true),
       ('f1100000-0000-4000-8000-000000000002', 'eva.finance_month_close_auto', true);
-- Caso 1: nunca fechou à mão: pula, com motivo.
select pg_temp.as_service();
set local role service_role;
create temp table f10_tick on commit drop as select public.eva_finance_month_close_auto_tick('2026-10-15 12:00:00-03', 500) as t;
reset role;
select ok((select (t->>'skipped')::integer >= 2 and (t->>'frozen')::integer = 0 and t->>'periodMonth' = '2026-09-01' from f10_tick),
  'caso 1: sem fechamento à mão antes, as duas empresas são puladas');
select is((select payload->>'reason' from public.eva_event_ledger where empresa_id = 'f1100000-0000-4000-8000-000000000001'
    and event_type = 'finance.month_close.auto_skipped'), 'no_manual_close_yet', 'motivo do pulo no ledger');
insert into private.eva_finance_month_closes(empresa_id, period_month, version, snapshot, snapshot_sha256, reason, closed_by)
values ('f1100000-0000-4000-8000-000000000001', '2026-08-01', 1, '{}'::jsonb, repeat('0', 64), 'fechamento agosto',
  'f1000000-0000-4000-8000-000000000002');
-- Caso 2: A fecha sozinha (com o extrato da franquia); B continua pulada no mesmo tick.
select pg_temp.as_service();
set local role service_role;
truncate f10_tick;
insert into f10_tick select public.eva_finance_month_close_auto_tick('2026-10-15 12:00:00-03', 500);
select is(auth.uid(), null::uuid, 'o tick não assume a identidade de ninguém');
reset role;
select is((select closed_by_system::text || ':' || coalesce(closed_by::text, 'null') || ':' || version from private.eva_finance_month_closes
    where empresa_id = 'f1100000-0000-4000-8000-000000000001' and period_month = '2026-09-01'),
  'true:null:1', 'caso 2: setembro fechado pelo sistema, sem pessoa no closed_by');
select is((select coalesce(actor_user_id::text, 'null') || ':' || (payload->>'actor') || ':' || (payload->>'referenceUserId')
    from public.eva_event_ledger where empresa_id = 'f1100000-0000-4000-8000-000000000001' and event_type = 'finance.month_close.auto_frozen'),
  'null:system:eva_finance_month_close_auto_tick:f1000000-0000-4000-8000-000000000002', 'ledger: ator é o sistema; a pessoa só como referência');
select ok((select snapshot ? 'dre' and not snapshot ? 'closeEnabled' and (snapshot#>>'{franchise,totals,units}')::integer = 1
    from private.eva_finance_month_closes
    where empresa_id = 'f1100000-0000-4000-8000-000000000001' and period_month = '2026-09-01'), 'fotografia é a DRE do mês, com a franquia');
select ok(not exists (select 1 from private.eva_finance_month_closes where empresa_id = 'f1100000-0000-4000-8000-000000000002'),
  'empresa B (nunca fechou à mão) segue sem fechamento');
select pg_temp.as_service();
set local role service_role;
select is((public.eva_finance_month_close_auto_tick('2026-10-15 12:00:00-03', 500)->>'frozen')::integer, 0, 'mês fechado não fecha de novo');
-- Caso 3: falha (mês ainda não acabou) vira auto_failed com motivo, sem fotografia.
select ok((public.eva_finance_month_close_auto_tick(now() + interval '45 days', 500)->>'failed')::integer >= 1, 'caso 3: falha contada');
reset role;
select is((select payload->>'reason' from public.eva_event_ledger where empresa_id = 'f1100000-0000-4000-8000-000000000001'
    and event_type = 'finance.month_close.auto_failed'), 'finance_month_close_month_not_ended', 'motivo da falha no ledger');
select throws_ok($$insert into private.eva_finance_month_closes(empresa_id, period_month, version, snapshot, snapshot_sha256, reason, closed_by)
  values ('f1100000-0000-4000-8000-000000000002', '2026-07-01', 1, '{}', repeat('0', 64), 'sem ninguem', null)$$,
  '23514', null, 'fechamento sem pessoa só se for do sistema');
select pg_temp.as_user(2);
set local role authenticated;
select throws_ok($$select public.eva_finance_month_close_auto_tick(now(), 10)$$, '42501', null, 'tick não é do usuário');
select is((public.eva_finance_month_close_report('f1100000-0000-4000-8000-000000000001', '2026-09-01')->>'periodMonth'),
  '2026-09-01', 'pessoa continua lendo a DRE como antes');
reset role;
select pg_temp.as_user(4);
set local role authenticated;
select throws_ok($$select public.eva_finance_month_close_report('f1100000-0000-4000-8000-000000000001', '2026-09-01')$$,
  '42501', 'finance_month_close_access_denied', 'de fora segue sem DRE');
reset role;

-- ── Dinheiro por CNPJ ──
select pg_temp.as_user(2);
set local role authenticated;
select throws_ok($$select public.eva_finance_cnpj_money_summary('f1100000-0000-4000-8000-000000000001', null)$$,
  '42501', 'finance_cnpj_money_access_denied', 'só o dono único vê');
reset role;
select pg_temp.as_user(1);
set local role authenticated;
select is(public.eva_finance_cnpj_money_summary('f1100000-0000-4000-8000-000000000001', null)->>'enabled', 'false',
  'flag desligada: painel vazio');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1100000-0000-4000-8000-000000000001', 'eva.finance_dinheiro_por_cnpj', true);
select pg_temp.as_user(1);
set local role authenticated;
create temp table f10_cnpj on commit drop as
  select public.eva_finance_cnpj_money_summary('f1100000-0000-4000-8000-000000000001', null) as s;
select is((select x->>'ownerKind' || ':' || (x->>'receivedCents') || ':' || (x->>'openCents')
    from f10_cnpj, jsonb_array_elements(s->'rows') x
    where x->>'empresaId' = 'f1100000-0000-4000-8000-000000000001' and (x->>'legacyAccount')::boolean),
  'platform:7990:3990', 'conta da Eva é dinheiro próprio; a receber desconta o já pago na parcela');
select is((select x->>'ownerKind' || ':' || (x->>'legalDocument') || ':' || (x->>'receivedCents')
    from f10_cnpj, jsonb_array_elements(s->'rows') x where x->>'billingAccountId' = 'f1d00000-0000-4000-8000-000000000001'),
  'customer:11222333000181:9990', 'conta do CNPJ cliente é dinheiro de cliente');
select ok((select (s#>>'{totals,customer,receivedCents}')::bigint = 9990 and (s#>>'{totals,own,receivedCents}')::bigint >= 7990 from f10_cnpj),
  'totais separados: próprio × cliente');
reset role;

select * from extensions.finish();
rollback;
