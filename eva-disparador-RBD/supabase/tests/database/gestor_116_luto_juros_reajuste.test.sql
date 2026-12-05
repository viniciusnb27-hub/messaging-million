-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/116_luto_juros_reajuste.test.sql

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
select plan(35);

-- Frente G15 / L29: multa, juros de mora e reajuste anual da mensalidade do
-- plano (migration 202610200040). Valores do planRules gravados pelo comando
-- (pendente = não cobra multa nem reajusta), teto de 2% de multa, juros ao
-- mês pro rata pelo cálculo do Flow, tolerância (dias sem multa, sentido do
-- Flow) separada da carência da Luto, segunda via, e reajuste só depois de 12
-- meses com aviso e registro. Todos os valores são fictícios.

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
create function pg_temp.obligation(p_sub uuid, p_component text, p_sequence integer) returns uuid language sql as $$
  select ro.id from gestor.receivable_obligations ro
  join gestor.billing_components c on c.id = ro.billing_component_id
  where ro.billing_agreement_id = pg_temp.agreement(p_sub) and c.code = p_component and ro.sequence = p_sequence
$$;
create function pg_temp.pay(p_obligation uuid, p_key text) returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v := gestor.command_record_plan_offline_payment(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1',
    'receivableObligationId', p_obligation,
    'amountCents', (select greatest(original_amount_cents - paid_amount_cents, 0) from gestor.receivable_obligations where id = p_obligation)::text,
    'paymentMethod', 'PIX', 'actorProfileId', '15000000-0000-4000-8000-0000000000c2',
    'idempotencyKey', p_key));
  perform set_config('request.jwt.claims', '', true);
  return v;
end $$;
create function pg_temp.set_rules(p_actor uuid, p_rules jsonb, p_apply boolean default false) returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p_actor, 'role', 'authenticated')::text, true);
  v := gestor.command_set_plan_billing_rules(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1', 'rules', p_rules,
    'applyLateTermsToPendingAgreements', p_apply));
  perform set_config('request.jwt.claims', '', true);
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------

select ok((select relrowsecurity from pg_class where oid = 'gestor.plan_price_adjustments'::regclass), 'RLS no registro de reajuste');
select ok((select relrowsecurity from pg_class where oid = 'gestor.price_index_rates'::regclass), 'RLS nos índices');
select ok(
  not has_table_privilege('authenticated', 'gestor.price_index_rates', 'INSERT')
  and not has_table_privilege('authenticated', 'gestor.plan_price_adjustments', 'UPDATE'),
  'índices e reajustes não são gravados pela tela'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef and (n.nspname, p.proname) in (
     ('gestor_private', 'plan_late_terms'), ('gestor_private', 'plan_apply_annual_adjustments'),
     ('gestor', 'command_create_universal_charge'), ('gestor', 'command_set_plan_billing_rules'))
     and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
              or coalesce(p.proconfig, array[]::text[]) @> array['search_path='])),
  0,
  'funções SECURITY DEFINER com search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_set_plan_billing_rules(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.plan_apply_annual_adjustments(uuid,date)', 'execute'),
  'gravação das regras e reajuste fora do alcance de visitante e da tela'
);

-- ---------------------------------------------------------------------------
-- Multa e juros
-- ---------------------------------------------------------------------------

select is(
  gestor_private.plan_late_terms('15000000-0000-4000-8000-0000000000a1'),
  '{"source": "PENDENTE_CLIENTE", "graceDays": 0, "lateFeeBasisPoints": 0, "lateInterestMonthlyBasisPoints": 0}'::jsonb,
  'sem resposta do cliente: não cobra multa nem juros'
);

-- Família 2 assina antes das regras: acordo nasce com termos pendentes.
insert into t_result values ('f2', pg_temp.sell(
  '15000000-0000-4000-8000-0000000001f2', 'FUNERAL_ONLY',
  jsonb_build_array(pg_temp.item('FUNERAL', jsonb_build_array(
    jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b6')))),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-g15-jur-0002'));
select pg_temp.sign(pg_temp.contract(pg_temp.r('f2'), 'FUNERAL'));
select is(
  (select row(late_fee_basis_points, grace_days, terms_snapshot->>'lateInterestMonthlyBasisPoints', terms_snapshot->>'lateTermsSource')::text
   from gestor.billing_agreements where subscription_id = pg_temp.sub(pg_temp.r('f2'), 'FUNERAL')),
  '(0,0,0,PENDENTE_CLIENTE)',
  'acordo criado sem regras: multa e juros zerados e marcados como pendentes'
);

-- Gravação das regras (valores fictícios só para o teste).
select throws_ok(
  $$select pg_temp.set_rules('15000000-0000-4000-8000-0000000000c2', '{}'::jsonb)$$, '42501', null, 'financeiro sem admin.full não grava as regras do plano');
select throws_ok(
  $$select pg_temp.set_rules('15000000-0000-4000-8000-0000000000c3', '{"lateCharges": {"lateFeeBasisPoints": 300}}'::jsonb)$$, '22023', null, 'multa acima de 2% é recusada');
select throws_ok(
  $$select gestor.command_set_plan_billing_rules(jsonb_build_object(
      'organizationId', '15000000-0000-4000-8000-0000000000a3', 'actorProfileId', '15000000-0000-4000-8000-0000000000c4',
      'rules', '{}'::jsonb))$$, '42501', null, 'empresa de veículos não grava regras de plano');
insert into t_result values ('rules', pg_temp.set_rules('15000000-0000-4000-8000-0000000000c3', '{
  "lateCharges": {"lateFeeBasisPoints": 200, "lateInterestMonthlyBasisPoints": 100, "graceDays": 2,
                  "legalLimits": {"lateFeeBasisPointsMax": 200}},
  "annualAdjustment": {"index": "PENDENTE_CLIENTE", "fixedRateBasisPoints": 500, "month": "CONTRACT_ANNIVERSARY",
                       "noticeDays": 30, "appliesTo": "PENDENTE_CLIENTE", "negativeIndex": "PENDENTE_CLIENTE"}
}'::jsonb, true));
select is(
  (pg_temp.r('rules')->>'revision') || ':' || (pg_temp.r('rules')->>'agreementsSynced'),
  '1:1',
  'dono grava as regras; acordo com termos pendentes recebe a multa e os juros'
);
select is(
  (select row(late_fee_basis_points, grace_days, terms_snapshot->>'lateInterestMonthlyBasisPoints', terms_snapshot->>'lateTermsSource')::text
   from gestor.billing_agreements where subscription_id = pg_temp.sub(pg_temp.r('f2'), 'FUNERAL')),
  '(200,2,100,PLAN_RULES)',
  'acordo pendente atualizado com as regras gravadas'
);

-- Multa acima do teto gravada direto na tabela: o banco limita a 2%.
update gestor.plan_billing_rules set rules = jsonb_set(rules, '{lateCharges,lateFeeBasisPoints}', '500')
where organization_id = '15000000-0000-4000-8000-0000000000a1';
select is(
  (gestor_private.plan_late_terms('15000000-0000-4000-8000-0000000000a1')->>'lateFeeBasisPoints')::integer,
  200,
  'multa nunca passa de 2% (CDC)'
);
update gestor.plan_billing_rules set rules = jsonb_set(rules, '{lateCharges,lateFeeBasisPoints}', '200')
where organization_id = '15000000-0000-4000-8000-0000000000a1';

-- Família 1 assina com as regras gravadas.
insert into t_result values ('f1', pg_temp.sell(
  '15000000-0000-4000-8000-0000000001f1', 'FUNERAL_ONLY',
  jsonb_build_array(pg_temp.item('FUNERAL', jsonb_build_array(
    jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b1'),
    jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b2')))),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-g15-jur-0001'));
create function pg_temp.f1() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('f1'), 'FUNERAL') $$;
select pg_temp.sign(pg_temp.contract(pg_temp.r('f1'), 'FUNERAL'));
select is(
  (select row(late_fee_basis_points, daily_interest_basis_points, grace_days,
              terms_snapshot->>'lateInterestMonthlyBasisPoints')::text
   from gestor.billing_agreements where subscription_id = pg_temp.f1()),
  '(200,0,2,100)',
  'acordo novo nasce com multa, juros ao mês e tolerância do planRules'
);

-- Mensalidade de R$ 10,00 vencida há 12 dias: multa 2% = 20, juros 1% ao mês
-- pro rata = 1000 x 100 x 12 / 300000 = 4.
update gestor.receivable_obligations set due_date = pg_temp.today() - 12
where id = pg_temp.obligation(pg_temp.f1(), 'FUNERAL_MAINTENANCE', 1);
insert into gestor.organization_payment_settings (organization_id, gateway)
values ('15000000-0000-4000-8000-0000000000a1', 'ASAAS')
on conflict (organization_id) do update set gateway = 'ASAAS';
insert into t_result values ('ch', gestor.command_create_universal_charge(jsonb_build_object(
  'organizationId', '15000000-0000-4000-8000-0000000000a1',
  'receivableObligationId', pg_temp.obligation(pg_temp.f1(), 'FUNERAL_MAINTENANCE', 1),
  'idempotencyKey', 'pgtap' || '-g15-jur-ch01', 'method', 'PIX')));
select is(
  (select row(ii.pricing_snapshot->>'baseCents', ii.pricing_snapshot->>'lateFeeCents', ii.pricing_snapshot->>'interestCents', ii.line_type)::text
   from gestor.invoice_items ii where ii.id = (pg_temp.r('ch')->>'invoiceItemId')::uuid),
  '(1000,20,4,MAINTENANCE)',
  'segunda via cobra multa de 2% e juros de 1% ao mês pro rata, com o tipo da linha'
);
select is(
  (select row(late_fee_cents, interest_cents, updated_amount_cents)::text
   from gestor.app_public_payment_directory_v2
   where receivable_obligation_id = pg_temp.obligation(pg_temp.f1(), 'FUNERAL_MAINTENANCE', 1)),
  '(20,4,1024)',
  'diretório da segunda via mostra o mesmo valor atualizado'
);
select is(
  (select provider from gestor.charges where id = (pg_temp.r('ch')->>'chargeId')::uuid),
  'ASAAS',
  'cobrança da segunda via no gateway da empresa'
);

-- Dentro da tolerância (2 dias): sem multa nem juros.
update gestor.receivable_obligations set due_date = pg_temp.today() - 2
where id = pg_temp.obligation(pg_temp.f1(), 'FUNERAL_ADHESION', 1);
select is(
  (select row(late_fee_cents, interest_cents)::text from gestor.app_public_payment_directory_v2
   where receivable_obligation_id = pg_temp.obligation(pg_temp.f1(), 'FUNERAL_ADHESION', 1)),
  '(0,0)',
  'dentro da tolerância (dias sem multa, sentido do Flow) não há encargo'
);

-- Pagamento do valor atualizado: multa e juros viram ajuste da mensalidade e
-- não pagam a mensalidade seguinte.
update gestor.charges set external_id = 'pay_g15_jur_01' where id = (pg_temp.r('ch')->>'chargeId')::uuid;
select gestor.command_record_universal_payment(jsonb_build_object(
  'organizationId', '15000000-0000-4000-8000-0000000000a1', 'provider', 'ASAAS',
  'providerEventId', 'ASAAS:pay_g15_jur_01', 'externalChargeId', 'pay_g15_jur_01',
  'amountCents', '1024', 'paidAt', now(), 'rawPayload', '{}'::jsonb));
select is(
  (select string_agg(adjustment_type || '=' || amount_cents, ',' order by adjustment_type)
   from gestor.receivable_adjustments
   where receivable_obligation_id = pg_temp.obligation(pg_temp.f1(), 'FUNERAL_MAINTENANCE', 1)),
  'INTEREST=4,LATE_FEE=20',
  'multa e juros pagos ficam registrados na própria mensalidade'
);
select is(
  (select count(*)::integer from gestor.payment_allocations pa
   where pa.payment_transaction_id = (select id from gestor.payment_transactions where provider_event_id = 'ASAAS:pay_g15_jur_01')),
  1,
  'pagamento todo alocado na mensalidade paga'
);

-- Acordo antigo do Flow (sem juros ao mês): conta diária de antes.
insert into gestor.billing_agreements (id, organization_id, number, agreement_kind, source_kind, household_id,
  customer_account_id, status, starts_at, first_due_date, late_fee_basis_points, daily_interest_basis_points)
values ('15000000-0000-4000-8000-000000000d01', '15000000-0000-4000-8000-0000000000a1', 'PGTAP-FLOW-JUROS',
  'ONE_TIME', 'MANUAL', '15000000-0000-4000-8000-0000000001f2',
  (select id from gestor.customer_accounts where household_id = '15000000-0000-4000-8000-0000000001f2'),
  'ACTIVE', current_date - 30, current_date - 10, 200, 10);
insert into gestor.receivable_obligations (organization_id, billing_agreement_id, sequence, due_date, description,
  original_amount_cents, status)
values ('15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-000000000d01', 1, current_date - 10,
  'Parcela Flow', 10000, 'OVERDUE');
select is(
  (select row(late_fee_cents, interest_cents)::text from gestor.app_public_payment_directory_v2
   where agreement_number = 'PGTAP-FLOW-JUROS'),
  '(200,100)',
  'acordo do Flow continua com multa e juro diário de antes'
);

-- ---------------------------------------------------------------------------
-- Reajuste anual
-- ---------------------------------------------------------------------------

select pg_temp.pay(pg_temp.obligation(pg_temp.f1(), 'FUNERAL_ADHESION', 1), 'pgtap-g15-jur-p01');
select is((select status from gestor.subscriptions where id = pg_temp.f1()), 'WAITING_CARENCY', 'família 1 ativa');

-- Contrato com menos de 12 meses: nada.
select is(
  (gestor_private.plan_apply_annual_adjustments('15000000-0000-4000-8000-0000000000a1', pg_temp.today())->>'notified')::integer,
  0,
  'contrato com menos de 12 meses não é reajustado'
);

-- Contrato ativado há 12 meses menos 10 dias: aniversário em 10 dias, aviso
-- de 30 dias. O aviso sai hoje e a data de valer anda para hoje + 30.
update gestor.subscriptions set active_at = (pg_temp.today() - interval '12 months' + interval '10 days')::date + time '12:00'
where id = pg_temp.f1();
insert into t_result values ('adj1', gestor_private.plan_apply_annual_adjustments('15000000-0000-4000-8000-0000000000a1', pg_temp.today()));
select is((pg_temp.r('adj1')->>'notified')::integer, 1, 'reajuste avisado ao cliente');
select is(
  (select row(status, effective_date, rate_basis_points, notice_days)::text from gestor.plan_price_adjustments
   where subscription_id = pg_temp.f1()),
  row('NOTIFIED', pg_temp.today() + 30, 500, 30)::text,
  'aviso atrasado: o reajuste só vale depois dos dias de aviso'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where aggregate_id = pg_temp.f1() and event_type = 'subscription.price_adjustment.notice.v1'),
  1,
  'aviso do reajuste sai pela EVA'
);
select is(
  (gestor_private.plan_apply_annual_adjustments('15000000-0000-4000-8000-0000000000a1', pg_temp.today() + 29)->>'applied')::integer,
  0,
  'antes da data de valer nada muda'
);
insert into t_result values ('before', to_jsonb((
  select original_amount_cents from gestor.receivable_obligations ro
  where ro.id = pg_temp.obligation(pg_temp.f1(), 'FUNERAL_MAINTENANCE', 1))));
select is(
  (gestor_private.plan_apply_annual_adjustments('15000000-0000-4000-8000-0000000000a1', pg_temp.today() + 30)->>'applied')::integer,
  1,
  'na data de valer o reajuste é aplicado'
);
select is(
  (select string_agg(code || '=' || amount_cents, ',' order by code) from gestor.billing_components
   where billing_agreement_id = pg_temp.agreement(pg_temp.f1())),
  'FUNERAL_ADHESION=10000,FUNERAL_MAINTENANCE=1050',
  'manutenção reajustada em 5%; adesão (preço de venda) fica igual com appliesTo pendente'
);
select ok(
  (select bool_and(ro.original_amount_cents = 1050) from gestor.receivable_obligations ro
   join gestor.billing_components c on c.id = ro.billing_component_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.f1()) and c.code = 'FUNERAL_MAINTENANCE'
     and ro.due_date >= pg_temp.today() + 30 and ro.status = 'PLANNED'),
  'mensalidades futuras com o valor novo'
);
select is(
  (select original_amount_cents from gestor.receivable_obligations
   where id = pg_temp.obligation(pg_temp.f1(), 'FUNERAL_MAINTENANCE', 1)),
  (pg_temp.r('before') #>> '{}')::bigint,
  'mensalidade já cobrada não muda'
);
select is(
  (select status || ':' || obligations_updated::text from gestor.plan_price_adjustments where subscription_id = pg_temp.f1()),
  (select 'APPLIED:' || count(*)::text from gestor.receivable_obligations ro
   join gestor.billing_components c on c.id = ro.billing_component_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.f1()) and c.code = 'FUNERAL_MAINTENANCE'
     and ro.due_date >= pg_temp.today() + 30 and ro.status = 'PLANNED'),
  'reajuste aplicado fica registrado'
);
select is(
  (gestor_private.plan_apply_annual_adjustments('15000000-0000-4000-8000-0000000000a1', pg_temp.today() + 31)->>'applied')::integer,
  0,
  'o mesmo reajuste não é aplicado duas vezes'
);

-- Índice sem taxa publicada: espera; com taxa negativa: mantém o preço.
select pg_temp.set_rules('15000000-0000-4000-8000-0000000000c3', '{
  "annualAdjustment": {"index": "IPCA", "month": "CONTRACT_ANNIVERSARY", "noticeDays": 30}
}'::jsonb);
update gestor.subscriptions set active_at = (pg_temp.today() - interval '12 months' + interval '40 days')::date + time '12:00'
where id = pg_temp.sub(pg_temp.r('f2'), 'FUNERAL');
update gestor.subscriptions set status = 'ACTIVE' where id = pg_temp.sub(pg_temp.r('f2'), 'FUNERAL');
select is(
  (gestor_private.plan_apply_annual_adjustments('15000000-0000-4000-8000-0000000000a1', pg_temp.today() + 15)->>'awaitingIndex')::integer,
  1,
  'reajuste por índice espera a taxa publicada'
);
insert into gestor.price_index_rates (index_code, reference_month, twelve_month_basis_points, source) values
  ('IPCA', (date_trunc('month', pg_temp.today() + 40) - interval '1 month')::date, -120, 'pgtap (fictício)');
select gestor_private.plan_apply_annual_adjustments('15000000-0000-4000-8000-0000000000a1', pg_temp.today() + 15);
select is(
  (select row(status, rate_basis_points, index_code)::text from gestor.plan_price_adjustments
   where subscription_id = pg_temp.sub(pg_temp.r('f2'), 'FUNERAL')),
  '(NOTIFIED,0,IPCA)',
  'índice negativo não baixa o preço (negativeIndex pendente = manter)'
);

select * from finish();
rollback;
