-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/114_luto_pagamento.test.sql

-- Dias 29 a 31 (America/Sao_Paulo): este teste vende com dia de cobrança = dia de hoje, no máximo 28.
-- Nesses dias o 1º vencimento cai no mês seguinte e as datas esperadas não valem; o teste se dispensa
-- (pgTAP skip) em vez de falhar o CI três dias por mês. Nos demais dias roda inteiro.
select (extract(day from timezone('America/Sao_Paulo', now())) > 28) as dia_alto \gset
\if :dia_alto
begin;
select plan(1);
select skip('dias 29 a 31: vencimento do 1º mês cai no mês seguinte', 1);
select * from finish();
rollback;
\quit
\endif
begin;
select plan(45);

-- Frente G15 / L16: a mensalidade paga ativa o plano (migration
-- 202610200020). Pagamento pelo Asaas (command_record_universal_payment, o
-- mesmo comando que o webhook chama) e baixa manual no balcão; ativação só com
-- contrato assinado, carência por benefício, comissão pela regra existente,
-- avisos à EVA e pagamento em duplicidade sem duplicar nada. Dados fictícios.

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS). Tudo fictício.
-- Empresa A: planos (módulos funeral_assistance e telemedicine).
-- Empresa C: veículos (como o Celomar), sem módulo de planos.
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('15000000-0000-4000-8000-0000000000a1', 'Funerária Teste G15 Ltda', 'Funerária G15', 'pgtap-g15-luto', 'America/Sao_Paulo'),
  ('15000000-0000-4000-8000-0000000000a3', 'Veículos Teste G15 Ltda', 'Veículos G15', 'pgtap-g15-veiculos', 'America/Sao_Paulo');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('15000000-0000-4000-8000-0000000000f1', '15000000-0000-4000-8000-0000000000a1', 'pgtap-g15-luto', 'ACTIVE'),
  ('15000000-0000-4000-8000-0000000000f3', '15000000-0000-4000-8000-0000000000a3', 'pgtap-g15-veiculos', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('15000000-0000-4000-8000-0000000000f1', '15000000-0000-4000-8000-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('15000000-0000-4000-8000-0000000000f1', '15000000-0000-4000-8000-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('15000000-0000-4000-8000-0000000000f3', '15000000-0000-4000-8000-0000000000a3', 'vehicle_sales', 'OVERRIDE');

select gestor_private.apply_default_tenant_roles('15000000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('15000000-0000-4000-8000-0000000000a3');
select gestor_private.apply_funeral_telemedicine_template('15000000-0000-4000-8000-0000000000a1');

-- Carência fictícia só para o teste (os dias reais dependem do cliente).
update gestor.product_versions pv set waiting_period_days = 90
from gestor.products p
where p.id = pv.product_id and p.organization_id = '15000000-0000-4000-8000-0000000000a1' and p.code = 'FUNERAL';
update gestor.product_version_benefits pvb set waiting_period_days = 180
from gestor.product_versions pv, gestor.products p, gestor.benefits b
where pvb.product_version_id = pv.id and p.id = pv.product_id and b.id = pvb.benefit_id
  and p.organization_id = '15000000-0000-4000-8000-0000000000a1' and p.code = 'FUNERAL' and b.code = 'CREMATION';

insert into auth.users (id, email) values
  ('15000000-0000-4000-8000-0000000000c1', 'vendedora.g15@example.test'),
  ('15000000-0000-4000-8000-0000000000c2', 'financeiro.g15@example.test'),
  ('15000000-0000-4000-8000-0000000000c3', 'dono.g15@example.test'),
  ('15000000-0000-4000-8000-0000000000c4', 'dono.veiculos.g15@example.test');
insert into gestor.profiles (id, full_name) values
  ('15000000-0000-4000-8000-0000000000c1', 'Vendedora G15'),
  ('15000000-0000-4000-8000-0000000000c2', 'Financeiro G15'),
  ('15000000-0000-4000-8000-0000000000c3', 'Dono G15'),
  ('15000000-0000-4000-8000-0000000000c4', 'Dono Veículos G15')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('15000000-0000-4000-8000-0000000000e1', '15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-0000000000c1'),
  ('15000000-0000-4000-8000-0000000000e2', '15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-0000000000c2'),
  ('15000000-0000-4000-8000-0000000000e3', '15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-0000000000c3'),
  ('15000000-0000-4000-8000-0000000000e4', '15000000-0000-4000-8000-0000000000a3', '15000000-0000-4000-8000-0000000000c4')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('15000000-0000-4000-8000-0000000000e1'::uuid, '15000000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('15000000-0000-4000-8000-0000000000e2'::uuid, '15000000-0000-4000-8000-0000000000a1'::uuid, 'FINANCE'),
  ('15000000-0000-4000-8000-0000000000e3'::uuid, '15000000-0000-4000-8000-0000000000a1'::uuid, 'OWNER'),
  ('15000000-0000-4000-8000-0000000000e4'::uuid, '15000000-0000-4000-8000-0000000000a3'::uuid, 'OWNER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

insert into gestor.people (id, organization_id, full_name, status) values
  ('15000000-0000-4000-8000-0000000000b1', '15000000-0000-4000-8000-0000000000a1', 'Titular G15', 'ACTIVE'),
  ('15000000-0000-4000-8000-0000000000b2', '15000000-0000-4000-8000-0000000000a1', 'Dependente G15', 'ACTIVE'),
  ('15000000-0000-4000-8000-0000000000b5', '15000000-0000-4000-8000-0000000000a1', 'Vendedora G15', 'ACTIVE'),
  ('15000000-0000-4000-8000-0000000000b6', '15000000-0000-4000-8000-0000000000a1', 'Titular Dois G15', 'ACTIVE');
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('15000000-0000-4000-8000-0000000001f1', '15000000-0000-4000-8000-0000000000a1', 'Família G15', '15000000-0000-4000-8000-0000000000b1'),
  ('15000000-0000-4000-8000-0000000001f2', '15000000-0000-4000-8000-0000000000a1', 'Família Dois G15', '15000000-0000-4000-8000-0000000000b6');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('15000000-0000-4000-8000-0000000001f1', '15000000-0000-4000-8000-0000000000b1', 'TITULAR', true),
  ('15000000-0000-4000-8000-0000000001f1', '15000000-0000-4000-8000-0000000000b2', 'FILHO', false),
  ('15000000-0000-4000-8000-0000000001f2', '15000000-0000-4000-8000-0000000000b6', 'TITULAR', true);

insert into gestor.employees (id, organization_id, membership_id, person_id) values
  ('15000000-0000-4000-8000-0000000000d1', '15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-0000000000e1', '15000000-0000-4000-8000-0000000000b5');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status) values
  ('15000000-0000-4000-8000-000000000051', '15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-0000000000d1', 'PGTAP-G15', 'ACTIVE');

-- Item da venda com as linhas de preço que a plan-sale grava (2 vidas:
-- adesão de 2 x R$ 500,00 em 10 parcelas e manutenção de 1% ao mês;
-- telemedicina de 2 x R$ 39,90). Valores fictícios.
create function pg_temp.item(p_code text, p_members jsonb) returns jsonb language sql as $$
  select jsonb_build_object(
    'productId', p.id,
    'productVersionId', pv.id,
    'pricingRuleId', pr.id,
    'productCode', p.product_type,
    'firstCycleCents', case when p_code = 'FUNERAL' then '11000' else '7980' end,
    'recurringCents', case when p_code = 'FUNERAL' then '1000' else '7980' end,
    'pricingSnapshot', jsonb_build_object(
      'engineVersion', '1.0',
      'lines', case when p_code = 'FUNERAL' then jsonb_build_array(
        jsonb_build_object('componentCode', 'FUNERAL_ADHESION', 'productCode', 'FUNERAL', 'label', 'Adesão funerária',
          'quantity', 2, 'unitAmountCents', '50000', 'totalAmountCents', '100000', 'cadence', 'INSTALLMENT', 'installments', 10),
        jsonb_build_object('componentCode', 'FUNERAL_MAINTENANCE', 'productCode', 'FUNERAL', 'label', 'Manutenção mensal',
          'quantity', 1, 'unitAmountCents', '1000', 'totalAmountCents', '1000', 'cadence', 'RECURRING', 'installments', 1)
      ) else jsonb_build_array(
        jsonb_build_object('componentCode', 'TELEMEDICINE_MONTHLY', 'productCode', 'TELEMEDICINE', 'label', 'Telemedicina',
          'quantity', 2, 'unitAmountCents', '3990', 'totalAmountCents', '7980', 'cadence', 'RECURRING', 'installments', 1)
      ) end
    ),
    'members', p_members
  )
  from gestor.products p
  join gestor.product_versions pv on pv.product_id = p.id and pv.version = 1
  join gestor.pricing_rules pr on pr.product_version_id = pv.id and pr.version = 1
  where p.organization_id = '15000000-0000-4000-8000-0000000000a1' and p.code = p_code
$$;

create function pg_temp.sell(p_household uuid, p_offer text, p_items jsonb, p_day integer, p_key text)
returns jsonb language sql as $$
  select gestor.command_create_order(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1',
    'actorProfileId', '15000000-0000-4000-8000-0000000000c1',
    'householdId', p_household,
    'offerId', (select o.id from gestor.offers o
                where o.organization_id = '15000000-0000-4000-8000-0000000000a1' and o.code = p_offer),
    'billingDay', p_day,
    'source', 'MANUAL',
    'idempotencyKey', p_key,
    'pricingSnapshot', jsonb_build_object('engineVersion', '1.0'),
    'totalFirstCycleCents', (select sum((i->>'firstCycleCents')::bigint) from jsonb_array_elements(p_items) i)::text,
    'recurringTotalCents', (select sum((i->>'recurringCents')::bigint) from jsonb_array_elements(p_items) i)::text,
    'items', p_items
  ))
$$;

-- Assinatura do contrato pelo mesmo comando da assinatura eletrônica/papel.
create function pg_temp.sign(p_contract uuid) returns jsonb language plpgsql as $$
begin
  insert into gestor.signature_envelopes (organization_id, contract_id, provider, external_id, idempotency_key, status)
  values ('15000000-0000-4000-8000-0000000000a1', p_contract, 'PAPER', 'pgtap-env-' || p_contract::text,
          'pgtap-env-' || p_contract::text, 'SENT');
  return gestor.command_mark_contract_signed(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1',
    'externalEnvelopeId', 'pgtap-env-' || p_contract::text,
    'signedAt', now(),
    'providerEventId', 'pgtap-sign-' || p_contract::text
  ));
end $$;

create function pg_temp.sub(p_order jsonb, p_code text) returns uuid language sql as $$
  select (s->>'id')::uuid from jsonb_array_elements(p_order->'subscriptions') s where s->>'productCode' = p_code
$$;
create function pg_temp.contract(p_order jsonb, p_code text) returns uuid language sql as $$
  select (s->>'contractId')::uuid from jsonb_array_elements(p_order->'subscriptions') s where s->>'productCode' = p_code
$$;
create function pg_temp.agreement(p_sub uuid) returns uuid language sql as $$
  select id from gestor.billing_agreements where subscription_id = p_sub and status <> 'CANCELLED'
$$;
create function pg_temp.today() returns date language sql as $$
  select gestor_private.organization_today('15000000-0000-4000-8000-0000000000a1')
$$;

create temp table t_result (k text primary key, v jsonb);
grant all on t_result to public;

create function pg_temp.r(p_key text) returns jsonb language sql as $$ select v from t_result where k = p_key $$;

-- Comissão fictícia: 10% do 1º ciclo do plano funerário, elegível na hora.
insert into gestor.commission_rules (organization_id, code, product_code, version, mode, basis_points, basis,
  validation_days, effective_from, status)
values ('15000000-0000-4000-8000-0000000000a1', 'PGTAP_FUNERAL', 'FUNERAL', 1, 'PERCENTAGE', 1000, 'FIRST_PAYMENT',
  0, '2020-01-01', 'ACTIVE');

-- Gateway da empresa: Asaas.
insert into gestor.organization_payment_settings (organization_id, gateway)
values ('15000000-0000-4000-8000-0000000000a1', 'ASAAS')
on conflict (organization_id) do update set gateway = 'ASAAS';

-- Emite a cobrança de uma mensalidade (segunda via) e simula o id do Asaas.
create function pg_temp.charge(p_obligation uuid, p_key text, p_external text) returns uuid language plpgsql as $$
declare v jsonb;
begin
  v := gestor.command_create_universal_charge(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1',
    'receivableObligationId', p_obligation, 'idempotencyKey', p_key, 'method', 'PIX'));
  update gestor.charges set external_id = p_external where id = (v->>'chargeId')::uuid;
  return (v->>'chargeId')::uuid;
end $$;
create function pg_temp.pay(p_external text, p_event text, p_amount bigint, p_paid timestamptz) returns jsonb language sql as $$
  select gestor.command_record_universal_payment(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1', 'provider', 'ASAAS',
    'providerEventId', p_event, 'externalChargeId', p_external, 'amountCents', p_amount::text,
    'paidAt', p_paid, 'rawPayload', '{}'::jsonb))
$$;
create function pg_temp.obligation(p_sub uuid, p_component text, p_sequence integer) returns uuid language sql as $$
  select ro.id from gestor.receivable_obligations ro
  join gestor.billing_components c on c.id = ro.billing_component_id
  where ro.billing_agreement_id = pg_temp.agreement(p_sub) and c.code = p_component and ro.sequence = p_sequence
$$;

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------

select has_function('gestor', 'command_record_universal_payment', array['jsonb'], 'baixa universal mantém a assinatura (jsonb)');
select ok(
  has_function_privilege('service_role', 'gestor.command_record_universal_payment(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.command_record_universal_payment(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_record_universal_payment(jsonb)', 'execute'),
  'baixa universal continua só para o servidor (webhook)'
);
select ok(
  has_function_privilege('authenticated', 'gestor.command_record_plan_offline_payment(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_record_plan_offline_payment(jsonb)', 'execute'),
  'baixa manual: usuário logado (com permissão) sim, visitante não'
);
select ok((select relrowsecurity from pg_class where oid = 'gestor.plan_offline_payments'::regclass), 'RLS na baixa manual');
select ok(
  not has_table_privilege('authenticated', 'gestor.plan_offline_payments', 'INSERT')
  and not has_table_privilege('authenticated', 'gestor.plan_offline_payments', 'UPDATE')
  and not has_table_privilege('authenticated', 'gestor.plan_offline_payments', 'DELETE'),
  'baixa manual não é gravada nem apagada direto pela tela'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef and (n.nspname, p.proname) in (
     ('gestor_private', 'plan_try_activate_subscription'), ('gestor_private', 'plan_after_payment'), ('gestor_private', 'plan_allocate_payment'),
     ('gestor', 'command_record_universal_payment'), ('gestor', 'command_record_plan_offline_payment'))
     and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
              or coalesce(p.proconfig, array[]::text[]) @> array['search_path='])),
  0,
  'funções SECURITY DEFINER com search_path vazio'
);

-- ---------------------------------------------------------------------------
-- Pagamento pelo Asaas (webhook → command_record_universal_payment)
-- ---------------------------------------------------------------------------

insert into t_result values ('combo', pg_temp.sell(
  '15000000-0000-4000-8000-0000000001f1', 'COMBO',
  jsonb_build_array(
    pg_temp.item('FUNERAL', jsonb_build_array(
      jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b1'),
      jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b2'))),
    pg_temp.item('TELEMEDICINE', jsonb_build_array(
      jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b1')))
  ),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-g15-pag-0001'));
create function pg_temp.funeral() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'FUNERAL') $$;
create function pg_temp.tele() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'TELEMEDICINE') $$;
select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'FUNERAL'));
select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'TELEMEDICINE'));

insert into t_result values ('ch1', to_jsonb(
  pg_temp.charge(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_ADHESION', 1), 'pgtap-g15-ch-0001', 'pay_g15_001')));
select is(
  (select provider from gestor.charges where id = (pg_temp.r('ch1') #>> '{}')::uuid),
  'ASAAS',
  'segunda via grava o gateway da empresa'
);
select pg_temp.charge(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_MAINTENANCE', 1), 'pgtap-g15-ch-0002', 'pay_g15_002');

-- Só a parcela da adesão: o 1º ciclo ainda não está pago.
insert into t_result values ('pay1', pg_temp.pay('pay_g15_001', 'ASAAS:pay_g15_001', 10000, now() - interval '5 days'));
select is(
  pg_temp.r('pay1') #>> '{plan,activation,reason}',
  'FIRST_CYCLE_NOT_PAID',
  'pagamento de parte do 1º ciclo não ativa o plano'
);
select is(
  (select status from gestor.receivable_obligations where id = pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_ADHESION', 1)),
  'PAID',
  'o valor pago vai para a mensalidade da fatura paga'
);
select is(
  (select status from gestor.receivable_obligations where id = pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_MAINTENANCE', 1)),
  'OPEN',
  'a outra mensalidade do mês continua aberta'
);

insert into t_result values ('pay2', pg_temp.pay('pay_g15_002', 'ASAAS:pay_g15_002', 1000, now() - interval '5 days'));
select is(
  pg_temp.r('pay2') #>> '{plan,activation,activated}',
  'true',
  '1º ciclo pago com contrato assinado: plano ativado'
);
select is(
  (select row(s.status, s.waiting_period_ends_at, s.snapshot #>> '{waitingPeriod,basis}')::text
   from gestor.subscriptions s where s.id = pg_temp.funeral()),
  row('WAITING_CARENCY', pg_temp.today() - 5 + 90, 'FIRST_PAYMENT_CONFIRMED')::text,
  'carência começa no pagamento (padrão com o planRules pendente) com os dias do catálogo'
);
select is(
  (select string_agg(b.code || '=' || (fc.waiting_period_ends_at - (pg_temp.today() - 5)), ',' order by b.code)
   from gestor.funeral_coverages fc join gestor.benefits b on b.id = fc.benefit_id
   where fc.subscription_id = pg_temp.funeral() and b.code in ('CREMATION', 'TRANSFER')),
  'CREMATION=180,TRANSFER=90',
  'datas da carência por benefício'
);
select is(
  (select string_agg(sm.status || ':' || (sm.waiting_period_ends_at - (pg_temp.today() - 5)), ',')
   from gestor.subscription_members sm where sm.subscription_id = pg_temp.funeral()),
  'WAITING_CARENCY:90,WAITING_CARENCY:90',
  'pessoas do plano em carência'
);
select is(
  (select status from gestor.contracts where id = pg_temp.contract(pg_temp.r('combo'), 'FUNERAL')),
  'ACTIVE',
  'contrato ativo'
);
select is(
  (select string_agg(ce.status || ':' || ce.amount_cents || ':' || (ce.payment_transaction_id is not null)::text, ',')
   from gestor.commission_entries ce
   join gestor.subscriptions s on s.order_item_id = ce.order_item_id
   where s.id = pg_temp.funeral()),
  'ELIGIBLE:1100:true',
  'comissão elegível pela regra existente (10% do 1º ciclo)'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where aggregate_id = pg_temp.funeral() and event_type = 'funeral.subscription.activated.v1' and destination = 'EVA'),
  1,
  'EVA avisada da ativação do plano funerário'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where destination = 'EVA' and event_type = 'commission.eligible.v1' and organization_id = '15000000-0000-4000-8000-0000000000a1'),
  1,
  'EVA avisada da comissão elegível'
);

-- Pagamento repetido (mesmo evento do Asaas): nada duplica.
select is(
  pg_temp.pay('pay_g15_002', 'ASAAS:pay_g15_002', 1000, now())->>'duplicate',
  'true',
  'evento repetido é reconhecido como duplicado'
);
select is(
  (select count(*)::integer from gestor.commission_entries ce
   join gestor.subscriptions s on s.order_item_id = ce.order_item_id where s.id = pg_temp.funeral()),
  1,
  'pagamento em duplicidade não duplica a comissão'
);
select is(
  (select count(*)::integer from gestor.payment_allocations pa
   join gestor.receivable_obligations ro on ro.id = pa.receivable_obligation_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())),
  2,
  'pagamento em duplicidade não duplica a alocação'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where aggregate_id = pg_temp.funeral() and event_type = 'funeral.subscription.activated.v1'),
  1,
  'pagamento em duplicidade não repete o aviso de ativação'
);
select is(
  (gestor_private.plan_try_activate_subscription(pg_temp.funeral(), now(), null, 'TESTE'))->>'reason',
  'NOT_PENDING_PAYMENT',
  'plano já ativo não é ativado de novo'
);

-- Telemedicina: status PROVISIONING e vidas para a EVA/LSX.
select pg_temp.charge(pg_temp.obligation(pg_temp.tele(), 'TELEMEDICINE_MONTHLY', 1), 'pgtap-g15-ch-0003', 'pay_g15_003');
select pg_temp.pay('pay_g15_003', 'ASAAS:pay_g15_003', 7980, now());
select is(
  (select status from gestor.subscriptions where id = pg_temp.tele()),
  'PROVISIONING',
  'telemedicina paga fica em PROVISIONING (a EVA ativa a vida)'
);
select is(
  (select jsonb_array_length(payload->'lives') from gestor.integration_outbox
   where aggregate_id = pg_temp.tele() and event_type = 'telemedicine.subscription.provisioning.v1'),
  1,
  'aviso à EVA leva a lista de vidas (sem CPF)'
);
select ok(
  (select position('cpf' in lower(payload::text)) = 0 from gestor.integration_outbox
   where aggregate_id = pg_temp.tele() and event_type = 'telemedicine.subscription.provisioning.v1'),
  'aviso da telemedicina não leva CPF'
);

-- ---------------------------------------------------------------------------
-- Baixa manual no balcão
-- ---------------------------------------------------------------------------

-- Família 2: regra fictícia de carência a partir da venda (SALE_DATE).
insert into gestor.plan_billing_rules (organization_id, rules)
values ('15000000-0000-4000-8000-0000000000a1', '{"waitingPeriods": {"startsAt": "SALE_DATE"}}'::jsonb);
insert into t_result values ('f2', pg_temp.sell(
  '15000000-0000-4000-8000-0000000001f2', 'FUNERAL_ONLY',
  jsonb_build_array(pg_temp.item('FUNERAL', jsonb_build_array(
    jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b6')))),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-g15-pag-0002'));
create function pg_temp.f2() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('f2'), 'FUNERAL') $$;

-- Assinatura em PENDING_PAYMENT com o contrato ainda sem assinatura.
update gestor.subscriptions set status = 'PENDING_PAYMENT' where id = pg_temp.f2();
select ok(pg_temp.agreement(pg_temp.f2()) is not null, 'acordo criado para a família 2');
-- Cobrança aberta no Asaas antes da baixa manual.
select pg_temp.charge(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_MAINTENANCE', 1), 'pgtap-g15-ch-0004', 'pay_g15_004');

create function pg_temp.offline(p_obligation uuid, p_amount bigint, p_key text, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select gestor.command_record_plan_offline_payment(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1',
    'receivableObligationId', p_obligation,
    'amountCents', p_amount::text,
    'paymentMethod', 'CASH',
    'channel', 'COLLECTOR',
    'collectedBy', 'Cobrador Fictício',
    'receiptNumber', 'REC-0001',
    'paidAt', now() - interval '10 days',
    'idempotencyKey', p_key
  ) || p_extra)
$$;

-- Vendedora não dá baixa; empresa de veículos não usa.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"15000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
select throws_ok(
  $$select pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_ADHESION', 1), 10000, 'pgtap-g15-off-0000')$$, '42501', null, 'vendedora não registra baixa manual');
select set_config('request.jwt.claims', '{"sub":"15000000-0000-4000-8000-0000000000c4","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_record_plan_offline_payment(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a3',
    'receivableObligationId', gen_random_uuid(), 'amountCents', '100', 'paymentMethod', 'CASH',
    'idempotencyKey', 'pgtap' || '-g15-off-celomar'))$$, '42501', null, 'empresa de veículos não usa a baixa manual de planos');

-- Financeiro registra.
select set_config('request.jwt.claims', '{"sub":"15000000-0000-4000-8000-0000000000c2","role":"authenticated"}', true);
select throws_ok(
  $$select pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_ADHESION', 1), 10001, 'pgtap-g15-off-9999')$$, '22023', null, 'valor acima do devido é recusado');
select throws_ok(
  $$select pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_ADHESION', 1), 10000, 'pgtap-g15-off-9998',
    '{"paymentMethod": "CHEQUE"}'::jsonb)$$, '22023', null, 'forma de pagamento desconhecida é recusada');
select throws_ok(
  $$select pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_ADHESION', 1), 10000, 'pgtap-g15-off-9997',
    jsonb_build_object('receiptFileId', gen_random_uuid()))$$, '22023', null, 'comprovante de outra empresa (ou inexistente) é recusado');
select lives_ok(
  $$insert into t_result values ('off1', pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_ADHESION', 1), 10000, 'pgtap-g15-off-0001'))$$,
  'financeiro registra a baixa manual da adesão'
);
select is(
  pg_temp.r('off1') #>> '{plan,activation,reason}',
  'CONTRACT_NOT_SIGNED',
  'contrato sem assinatura: a baixa fica registrada e o plano não ativa'
);
select lives_ok(
  $$insert into t_result values ('off2', pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_MAINTENANCE', 1), 1000, 'pgtap-g15-off-0002'))$$,
  'financeiro registra a baixa manual da manutenção'
);
select is(
  pg_temp.r('off2') #>> '{plan,activation,reason}',
  'CONTRACT_NOT_SIGNED',
  'continua sem ativar com o 1º ciclo pago e o contrato sem assinatura'
);
-- Repetição com a mesma chave devolve a mesma baixa.
select is(
  pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_MAINTENANCE', 1), 1000, 'pgtap-g15-off-0002')->>'duplicate',
  'true',
  'mesma chave: baixa repetida não grava de novo'
);
select throws_ok(
  $$select pg_temp.offline(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_MAINTENANCE', 1), 1000, 'pgtap-g15-off-0003')$$, '23505', null, 'mensalidade já paga não aceita outra baixa');
reset role;

select is(
  (select count(*)::integer from gestor.plan_offline_payments
   where billing_agreement_id = pg_temp.agreement(pg_temp.f2())),
  2,
  'duas baixas manuais registradas, sem duplicar'
);
select is(
  (select row(p.payment_method, p.channel, p.collected_by, p.receipt_number, p.registered_by)::text
   from gestor.plan_offline_payments p where p.idempotency_key = 'pgtap-g15-off-0001'),
  row('CASH', 'COLLECTOR', 'Cobrador Fictício', 'REC-0001', '15000000-0000-4000-8000-0000000000c2'::uuid)::text,
  'baixa guarda forma, canal, cobrador, recibo e quem registrou'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where destination = 'ASAAS' and event_type = 'CHARGE_CANCELLATION_REQUESTED'
     and payload->>'reason' = 'PLAN_PAID_OFFLINE'),
  1,
  'cobrança aberta no Asaas é cancelada depois da baixa manual'
);
select is(
  (select status from gestor.invoices where id = (
     select invoice_id from gestor.receivable_obligations
     where id = pg_temp.obligation(pg_temp.f2(), 'FUNERAL_MAINTENANCE', 1))),
  'PAID',
  'fatura da mensalidade fica paga'
);

-- Assinatura do contrato depois do pagamento: ativa na hora.
select lives_ok($$select pg_temp.sign(pg_temp.contract(pg_temp.r('f2'), 'FUNERAL'))$$, 'contrato da família 2 assinado depois');
select is(
  (select row(s.status, s.waiting_period_ends_at, s.snapshot #>> '{waitingPeriod,basis}')::text
   from gestor.subscriptions s where s.id = pg_temp.f2()),
  row('WAITING_CARENCY', pg_temp.today() + 90, 'SALE_DATE')::text,
  'assinado depois do pagamento: ativa; carência pela data da venda (planRules SALE_DATE)'
);
select is(
  (select count(*)::integer from gestor.commission_entries ce
   join gestor.subscriptions s on s.order_item_id = ce.order_item_id where s.id = pg_temp.f2()),
  1,
  'comissão também na baixa manual'
);

select * from finish();
rollback;
