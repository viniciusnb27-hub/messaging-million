-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/119_luto_cobranca_gateway.test.sql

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
select plan(40);

-- Frente H19 / L19: emissão no Asaas para a família e o boleto/Pix do mês
-- (migration 202610200210). Cliente Asaas gravado por pessoa e empresa,
-- rotina nova ISSUE_PLAN_GATEWAY_CHARGES, dias antes do vencimento pelo
-- planRules (padrão 5, pendente), chave liga/desliga billing.create_external_charges,
-- idempotência da emissão e o webhook do Asaas baixando a mensalidade emitida
-- por command_record_universal_payment. A chamada à API do Asaas é testada em
-- funeral-billing-worker/issue_test.ts; aqui a emissão é simulada gravando o id
-- do Asaas como faz o saveAsaasCharge. Dados fictícios.

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS). Tudo fictício.
-- Empresa A: planos (módulos funeral_assistance e telemedicine).
-- Empresa C: veículos (como o Celomar), sem módulo de planos.
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('19000000-0000-4000-8000-0000000000a1', 'Funerária Teste H19 Ltda', 'Funerária H19', 'pgtap-h19-luto', 'America/Sao_Paulo'),
  ('19000000-0000-4000-8000-0000000000a3', 'Veículos Teste H19 Ltda', 'Veículos H19', 'pgtap-h19-veiculos', 'America/Sao_Paulo');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('19000000-0000-4000-8000-0000000000f1', '19000000-0000-4000-8000-0000000000a1', 'pgtap-h19-luto', 'ACTIVE'),
  ('19000000-0000-4000-8000-0000000000f3', '19000000-0000-4000-8000-0000000000a3', 'pgtap-h19-veiculos', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('19000000-0000-4000-8000-0000000000f1', '19000000-0000-4000-8000-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('19000000-0000-4000-8000-0000000000f1', '19000000-0000-4000-8000-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('19000000-0000-4000-8000-0000000000f3', '19000000-0000-4000-8000-0000000000a3', 'vehicle_sales', 'OVERRIDE');

select gestor_private.apply_default_tenant_roles('19000000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('19000000-0000-4000-8000-0000000000a3');
select gestor_private.apply_funeral_telemedicine_template('19000000-0000-4000-8000-0000000000a1');

-- Carência fictícia só para o teste (os dias reais dependem do cliente).
update gestor.product_versions pv set waiting_period_days = 90
from gestor.products p
where p.id = pv.product_id and p.organization_id = '19000000-0000-4000-8000-0000000000a1' and p.code = 'FUNERAL';
update gestor.product_version_benefits pvb set waiting_period_days = 180
from gestor.product_versions pv, gestor.products p, gestor.benefits b
where pvb.product_version_id = pv.id and p.id = pv.product_id and b.id = pvb.benefit_id
  and p.organization_id = '19000000-0000-4000-8000-0000000000a1' and p.code = 'FUNERAL' and b.code = 'CREMATION';

insert into auth.users (id, email) values
  ('19000000-0000-4000-8000-0000000000c1', 'vendedora.h19@example.test'),
  ('19000000-0000-4000-8000-0000000000c2', 'financeiro.h19@example.test'),
  ('19000000-0000-4000-8000-0000000000c3', 'dono.h19@example.test'),
  ('19000000-0000-4000-8000-0000000000c4', 'dono.veiculos.h19@example.test');
insert into gestor.profiles (id, full_name) values
  ('19000000-0000-4000-8000-0000000000c1', 'Vendedora H19'),
  ('19000000-0000-4000-8000-0000000000c2', 'Financeiro H19'),
  ('19000000-0000-4000-8000-0000000000c3', 'Dono H19'),
  ('19000000-0000-4000-8000-0000000000c4', 'Dono Veículos H19')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('19000000-0000-4000-8000-0000000000e1', '19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000c1'),
  ('19000000-0000-4000-8000-0000000000e2', '19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000c2'),
  ('19000000-0000-4000-8000-0000000000e3', '19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000c3'),
  ('19000000-0000-4000-8000-0000000000e4', '19000000-0000-4000-8000-0000000000a3', '19000000-0000-4000-8000-0000000000c4')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('19000000-0000-4000-8000-0000000000e1'::uuid, '19000000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('19000000-0000-4000-8000-0000000000e2'::uuid, '19000000-0000-4000-8000-0000000000a1'::uuid, 'FINANCE'),
  ('19000000-0000-4000-8000-0000000000e3'::uuid, '19000000-0000-4000-8000-0000000000a1'::uuid, 'OWNER'),
  ('19000000-0000-4000-8000-0000000000e4'::uuid, '19000000-0000-4000-8000-0000000000a3'::uuid, 'OWNER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

insert into gestor.people (id, organization_id, full_name, status) values
  ('19000000-0000-4000-8000-0000000000b1', '19000000-0000-4000-8000-0000000000a1', 'Titular H19', 'ACTIVE'),
  ('19000000-0000-4000-8000-0000000000b2', '19000000-0000-4000-8000-0000000000a1', 'Dependente H19', 'ACTIVE'),
  ('19000000-0000-4000-8000-0000000000b5', '19000000-0000-4000-8000-0000000000a1', 'Vendedora H19', 'ACTIVE'),
  ('19000000-0000-4000-8000-0000000000b6', '19000000-0000-4000-8000-0000000000a1', 'Titular Dois H19', 'ACTIVE');
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('19000000-0000-4000-8000-0000000001f1', '19000000-0000-4000-8000-0000000000a1', 'Família H19', '19000000-0000-4000-8000-0000000000b1'),
  ('19000000-0000-4000-8000-0000000001f2', '19000000-0000-4000-8000-0000000000a1', 'Família Dois H19', '19000000-0000-4000-8000-0000000000b6');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('19000000-0000-4000-8000-0000000001f1', '19000000-0000-4000-8000-0000000000b1', 'TITULAR', true),
  ('19000000-0000-4000-8000-0000000001f1', '19000000-0000-4000-8000-0000000000b2', 'FILHO', false),
  ('19000000-0000-4000-8000-0000000001f2', '19000000-0000-4000-8000-0000000000b6', 'TITULAR', true);

insert into gestor.employees (id, organization_id, membership_id, person_id) values
  ('19000000-0000-4000-8000-0000000000d1', '19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000e1', '19000000-0000-4000-8000-0000000000b5');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status) values
  ('19000000-0000-4000-8000-000000000051', '19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000d1', 'PGTAP-H19', 'ACTIVE');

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
  where p.organization_id = '19000000-0000-4000-8000-0000000000a1' and p.code = p_code
$$;

create function pg_temp.sell(p_household uuid, p_offer text, p_items jsonb, p_day integer, p_key text)
returns jsonb language sql as $$
  select gestor.command_create_order(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-0000000000a1',
    'actorProfileId', '19000000-0000-4000-8000-0000000000c1',
    'householdId', p_household,
    'offerId', (select o.id from gestor.offers o
                where o.organization_id = '19000000-0000-4000-8000-0000000000a1' and o.code = p_offer),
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
  values ('19000000-0000-4000-8000-0000000000a1', p_contract, 'PAPER', 'pgtap-env-' || p_contract::text,
          'pgtap-env-' || p_contract::text, 'SENT');
  return gestor.command_mark_contract_signed(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-0000000000a1',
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
  select gestor_private.organization_today('19000000-0000-4000-8000-0000000000a1')
$$;

create temp table t_result (k text primary key, v jsonb);
grant all on t_result to public;

create function pg_temp.r(p_key text) returns jsonb language sql as $$ select v from t_result where k = p_key $$;

-- Comissão fictícia: 10% do 1º ciclo do plano funerário, elegível na hora.
insert into gestor.commission_rules (organization_id, code, product_code, version, mode, basis_points, basis,
  validation_days, effective_from, status)
values ('19000000-0000-4000-8000-0000000000a1', 'PGTAP_FUNERAL', 'FUNERAL', 1, 'PERCENTAGE', 1000, 'FIRST_PAYMENT',
  0, '2020-01-01', 'ACTIVE');

-- Gateway da empresa: Asaas.
insert into gestor.organization_payment_settings (organization_id, gateway)
values ('19000000-0000-4000-8000-0000000000a1', 'ASAAS')
on conflict (organization_id) do update set gateway = 'ASAAS';

-- Emite a cobrança de uma mensalidade (segunda via) e simula o id do Asaas.
create function pg_temp.charge(p_obligation uuid, p_key text, p_external text) returns uuid language plpgsql as $$
declare v jsonb;
begin
  v := gestor.command_create_universal_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-0000000000a1',
    'receivableObligationId', p_obligation, 'idempotencyKey', p_key, 'method', 'PIX'));
  update gestor.charges set external_id = p_external where id = (v->>'chargeId')::uuid;
  return (v->>'chargeId')::uuid;
end $$;
create function pg_temp.pay(p_external text, p_event text, p_amount bigint, p_paid timestamptz) returns jsonb language sql as $$
  select gestor.command_record_universal_payment(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-0000000000a1', 'provider', 'ASAAS',
    'providerEventId', p_event, 'externalChargeId', p_external, 'amountCents', p_amount::text,
    'paidAt', p_paid, 'rawPayload', '{}'::jsonb))
$$;
create function pg_temp.obligation(p_sub uuid, p_component text, p_sequence integer) returns uuid language sql as $$
  select ro.id from gestor.receivable_obligations ro
  join gestor.billing_components c on c.id = ro.billing_component_id
  where ro.billing_agreement_id = pg_temp.agreement(p_sub) and c.code = p_component and ro.sequence = p_sequence
$$;


-- ---------------------------------------------------------------------------
-- Ajudantes da H19
-- ---------------------------------------------------------------------------

create function pg_temp.candidates(p_org uuid, p_date date default null) returns jsonb language sql as $$
  select gestor.plan_gateway_charge_candidates(p_org, p_date, 200)
$$;
create function pg_temp.switch(p_on boolean) returns void language sql as $$
  insert into gestor.system_switches (organization_id, switch_key, enabled, reason)
  values ('19000000-0000-4000-8000-0000000000a1', 'billing.create_external_charges', p_on, 'pgtap')
  on conflict (organization_id, switch_key) do update set enabled = excluded.enabled
$$;
-- O que a rotina faz no banco: cobrança local pelo motor universal com a chave
-- da mensalidade; depois o saveAsaasCharge grava o id do Asaas.
create function pg_temp.issue(p_obligation uuid, p_external text) returns jsonb language plpgsql as $$
declare v jsonb; v_due date;
begin
  select due_date into v_due from gestor.receivable_obligations where id = p_obligation;
  v := gestor.command_create_universal_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-0000000000a1',
    'receivableObligationId', p_obligation,
    'method', 'BOLETO',
    'asOfDate', v_due,
    'chargeDueDate', v_due,
    'idempotencyKey', 'plan-gateway:' || p_obligation || ':' || v_due));
  if p_external is not null then
    update gestor.charges
    set provider = 'ASAAS', external_id = p_external, external_customer_id = 'cus_h19_fake',
        status = 'PENDING',
        provider_payload = jsonb_build_object('gateway', 'ASAAS', 'asaasPaymentId', p_external,
          'externalReference', 'flow:19000000-0000-4000-8000-0000000000a1:' || p_obligation)
    where id = (v->>'chargeId')::uuid;
  end if;
  return v;
end $$;
-- Evento normalizado como o asaas-webhook grava (já conferido na API).
create function pg_temp.webhook(p_event text, p_obligation uuid, p_payment text, p_amount bigint) returns jsonb
language sql as $$
  select gestor.command_receive_asaas_webhook(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-0000000000a1',
    'event', jsonb_build_object(
      'eventId', p_event,
      'eventType', 'PAYMENT_RECEIVED',
      'paymentId', p_payment,
      'paymentStatus', 'RECEIVED',
      'billingType', 'BOLETO',
      'valueCents', p_amount,
      'netValueCents', null,
      'originalValueCents', null,
      'externalReference', 'flow:19000000-0000-4000-8000-0000000000a1:' || p_obligation,
      'organizationId', '19000000-0000-4000-8000-0000000000a1',
      'receivableId', p_obligation,
      'paymentDate', pg_temp.today(),
      'dueDate', pg_temp.today(),
      'flowEventType', 'PAYMENT_SETTLED',
      'flowChargeStatus', 'PAID',
      'category', 'PAYMENT')))
$$;
create function pg_temp.process(p_event text) returns jsonb language sql as $$
  select gestor.command_process_asaas_webhook_event(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-0000000000a1', 'eventId', p_event))
$$;

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------

select has_table('gestor', 'person_gateway_customers', 'cliente do gateway por pessoa');
select ok((select relrowsecurity from pg_class where oid = 'gestor.person_gateway_customers'::regclass),
  'RLS ligada no cliente do gateway por pessoa');
select ok(
  not has_table_privilege('authenticated', 'gestor.person_gateway_customers', 'SELECT')
  and not has_table_privilege('authenticated', 'gestor.person_gateway_customers', 'INSERT')
  and not has_table_privilege('anon', 'gestor.person_gateway_customers', 'SELECT')
  and has_table_privilege('service_role', 'gestor.person_gateway_customers', 'INSERT'),
  'cliente do gateway por pessoa: só o servidor lê e grava'
);
select ok(
  has_function_privilege('service_role', 'gestor.plan_gateway_charge_candidates(uuid, date, integer)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.plan_gateway_charge_candidates(uuid, date, integer)', 'execute')
  and not has_function_privilege('anon', 'gestor.plan_gateway_charge_candidates(uuid, date, integer)', 'execute')
  and has_function_privilege('service_role', 'gestor_private.plan_gateway_lead_days(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.plan_gateway_lead_days(uuid)', 'execute'),
  'funções da rotina só para o servidor'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef and (n.nspname, p.proname) in (
     ('gestor_private', 'plan_gateway_lead_days'), ('gestor', 'plan_gateway_charge_candidates'))
     and (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
          or coalesce(p.proconfig, array[]::text[]) @> array['search_path='])),
  2,
  'funções SECURITY DEFINER com search_path vazio'
);
select is(
  (select count(*)::integer
   from unnest(array[
     'GENERATE_INVOICES', 'CREATE_EXTERNAL_CHARGES', 'MARK_OVERDUE', 'EMIT_DELINQUENCY_EVENTS',
     'SUSPEND_BENEFITS', 'END_WAITING_PERIODS', 'MAKE_COMMISSIONS_ELIGIBLE', 'RECONCILE_MANUAL',
     'DELIVER_EVA_OUTBOX', 'RETRY_INTEGRATIONS', 'MONITOR_DEAD_LETTERS', 'CHECK_PROVIDER_HEALTH',
     'PURGE_TEMPORARY_FILES', 'GENERATE_ASSET_RECEIVABLES', 'MARK_ASSET_RECEIVABLES_OVERDUE',
     'EXPIRE_PUBLIC_PAYMENT_SESSIONS', 'RUN_COLLECTION_CADENCE', 'EXPIRE_VEHICLE_RESERVATIONS',
     'ISSUE_PLAN_GATEWAY_CHARGES']) t
   where position(quote_literal(t) in (
     select pg_get_constraintdef(oid) from pg_constraint where conname = 'scheduled_jobs_job_type_check')) > 0),
  19,
  'lista inteira de tipos de rotina, com o tipo novo'
);
select throws_ok(
  $$insert into gestor.scheduled_jobs (organization_id, job_type, schedule_expression, next_run_at)
    values ('19000000-0000-4000-8000-0000000000a3', 'TIPO_INVENTADO', '0 8 * * *', now())$$,
  '23514', null, 'tipo de rotina fora da lista continua recusado'
);

-- ---------------------------------------------------------------------------
-- Rotina padrão: só empresa de planos
-- ---------------------------------------------------------------------------

select is(
  (select enabled::text || ':' || schedule_expression || ':' || (configuration->>'requires_provider')
   from gestor.scheduled_jobs
   where organization_id = '19000000-0000-4000-8000-0000000000a1' and job_type = 'ISSUE_PLAN_GATEWAY_CHARGES'),
  'true:0 8 * * *:ASAAS',
  'empresa de planos ganha a rotina de emissão no Asaas'
);
select is(
  (select count(*)::integer from gestor.scheduled_jobs
   where organization_id = '19000000-0000-4000-8000-0000000000a3' and job_type = 'ISSUE_PLAN_GATEWAY_CHARGES'),
  0,
  'empresa de veículos (como o Celomar) não ganha a rotina'
);
select is(
  (select count(*)::integer from gestor_private.default_scheduled_jobs()),
  13,
  'lista padrão inteira (11 de antes + a da H19 + a da J2, 202610200410)'
);

-- ---------------------------------------------------------------------------
-- Dias antes do vencimento (planRules)
-- ---------------------------------------------------------------------------

select is(gestor_private.plan_gateway_lead_days('19000000-0000-4000-8000-0000000000a1'),
  '{"days": 5, "source": "PENDENTE_CLIENTE", "pending": true}'::jsonb,
  'sem planRules: 5 dias, marcado como pendente');
insert into gestor.plan_billing_rules (organization_id, rules)
values ('19000000-0000-4000-8000-0000000000a1', '{"pricing": {"dueDate": {"sendDaysBefore": "PENDENTE_CLIENTE"}}}'::jsonb);
select is(gestor_private.plan_gateway_lead_days('19000000-0000-4000-8000-0000000000a1')->>'days', '5',
  'PENDENTE_CLIENTE: padrão de 5 dias');
update gestor.plan_billing_rules set rules = '{"pricing": {"dueDate": {"sendDaysBefore": 3}}}'::jsonb
where organization_id = '19000000-0000-4000-8000-0000000000a1';
select is(gestor_private.plan_gateway_lead_days('19000000-0000-4000-8000-0000000000a1'),
  '{"days": 3, "source": "planRules.pricing.dueDate.sendDaysBefore", "pending": false}'::jsonb,
  'planRules com número: vale o número');
update gestor.plan_billing_rules set rules = '{"pricing": {"dueDate": {"sendDaysBefore": "PENDENTE_CLIENTE"}}}'::jsonb
where organization_id = '19000000-0000-4000-8000-0000000000a1';

-- ---------------------------------------------------------------------------
-- Venda da família 1 (titular + dependente) e mensalidades
-- ---------------------------------------------------------------------------

insert into t_result values ('f1', pg_temp.sell(
  '19000000-0000-4000-8000-0000000001f1', 'FUNERAL_ONLY',
  jsonb_build_array(pg_temp.item('FUNERAL', jsonb_build_array(
    jsonb_build_object('personId', '19000000-0000-4000-8000-0000000000b1'),
    jsonb_build_object('personId', '19000000-0000-4000-8000-0000000000b2')))),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-h19-venda-0001'));
create function pg_temp.f1() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('f1'), 'FUNERAL') $$;
select pg_temp.sign(pg_temp.contract(pg_temp.r('f1'), 'FUNERAL'));
create function pg_temp.adhesion(p_sequence integer) returns uuid language sql as $$
  select pg_temp.obligation(pg_temp.f1(), 'FUNERAL_ADHESION', p_sequence) $$;
create function pg_temp.maintenance(p_sequence integer) returns uuid language sql as $$
  select pg_temp.obligation(pg_temp.f1(), 'FUNERAL_MAINTENANCE', p_sequence) $$;
create function pg_temp.due(p_obligation uuid) returns date language sql as $$
  select due_date from gestor.receivable_obligations where id = p_obligation $$;

-- ---------------------------------------------------------------------------
-- Quem recebe candidatos
-- ---------------------------------------------------------------------------

select is(pg_temp.candidates('19000000-0000-4000-8000-0000000000a3')->>'skipped', 'NOT_PLAN_TENANT',
  'empresa de veículos: nenhuma mensalidade de plano');

update gestor.organization_payment_settings set gateway = 'MANUAL'
where organization_id = '19000000-0000-4000-8000-0000000000a1';
select pg_temp.switch(true);
select is(pg_temp.candidates('19000000-0000-4000-8000-0000000000a1', pg_temp.due(pg_temp.adhesion(1)))->>'skipped',
  'GATEWAY_NOT_ASAAS', 'empresa de planos que não usa Asaas: nada a emitir');
update gestor.organization_payment_settings set gateway = 'ASAAS'
where organization_id = '19000000-0000-4000-8000-0000000000a1';

-- Chave desligada: só conta.
select pg_temp.switch(false);
insert into t_result values ('off', pg_temp.candidates('19000000-0000-4000-8000-0000000000a1',
  pg_temp.due(pg_temp.adhesion(2)) - 3));
select is(
  (pg_temp.r('off')->>'dryRun') || ':' || jsonb_array_length(pg_temp.r('off')->'candidates') || ':' || (pg_temp.r('off')->>'opened'),
  'true:0:0',
  'chave billing.create_external_charges desligada: não emite e não abre nada'
);
select is(
  (select status from gestor.receivable_obligations where id = pg_temp.adhesion(2)),
  'PLANNED',
  'chave desligada: mensalidade do mês seguinte segue PLANNED'
);

-- Chave ligada.
select pg_temp.switch(true);
insert into t_result values ('on', pg_temp.candidates('19000000-0000-4000-8000-0000000000a1',
  pg_temp.due(pg_temp.adhesion(1))));
select is(
  (select string_agg(c->>'obligationId', ',' order by c->>'obligationId')
   from jsonb_array_elements(pg_temp.r('on')->'candidates') c),
  (select string_agg(id::text, ',' order by id::text) from unnest(array[pg_temp.adhesion(1), pg_temp.maintenance(1)]) id),
  'chave ligada: as mensalidades OPEN que vencem na janela'
);
select is(
  (select string_agg(distinct (c->>'payerPersonId') || '@' || (c->>'householdId'), ',')
   from jsonb_array_elements(pg_temp.r('on')->'candidates') c),
  '19000000-0000-4000-8000-0000000000b1@19000000-0000-4000-8000-0000000001f1',
  'quem paga é a pessoa titular da família'
);
select is(
  (pg_temp.r('on')->>'leadDays') || ':' || (pg_temp.r('on')->>'leadDaysPending') || ':' || (pg_temp.r('on')->>'splitEnabled'),
  '5:true:false',
  'janela de 5 dias (pendente) e divisão do pagamento desligada'
);
select ok(
  position('Titular' in pg_temp.r('on')::text) = 0 and position('cpf' in lower(pg_temp.r('on')::text)) = 0,
  'candidatos sem nome nem CPF'
);
select is(
  (select count(*)::integer from jsonb_array_elements(pg_temp.candidates('19000000-0000-4000-8000-0000000000a1',
     pg_temp.due(pg_temp.adhesion(1)) - 6)->'candidates')),
  0,
  'fora da janela (mais de 5 dias antes): nada a emitir'
);

-- ---------------------------------------------------------------------------
-- Emissão: valor do motor universal e idempotência
-- ---------------------------------------------------------------------------

insert into t_result values ('ch1', pg_temp.issue(pg_temp.adhesion(1), null));
select is(
  (select c.provider || ':' || c.method || ':' || c.amount_cents || ':' || c.due_date
   from gestor.charges c where c.id = (pg_temp.r('ch1')->>'chargeId')::uuid),
  'ASAAS:BOLETO:10000:' || pg_temp.due(pg_temp.adhesion(1)),
  'cobrança local com o valor do motor universal e o vencimento da mensalidade'
);
select is(
  pg_temp.issue(pg_temp.adhesion(1), 'pay_h19_001')->>'chargeId',
  pg_temp.r('ch1')->>'chargeId',
  'mesma chave: a mesma cobrança local (rotina idempotente)'
);
select is(
  (select count(*)::integer from gestor.charges c
   join gestor.receivable_obligations ro on ro.invoice_id = c.invoice_id
   where ro.id = pg_temp.adhesion(1)),
  1,
  'uma cobrança só para a mensalidade'
);
select is(
  (select string_agg(c->>'obligationId', ',')
   from jsonb_array_elements(pg_temp.candidates('19000000-0000-4000-8000-0000000000a1',
     pg_temp.due(pg_temp.adhesion(1)))->'candidates') c),
  pg_temp.maintenance(1)::text,
  'mensalidade já emitida no Asaas sai da lista (não emite de novo)'
);

-- Cliente Asaas gravado por pessoa, empresa e ambiente.
insert into gestor.person_gateway_customers (organization_id, person_id, environment, external_customer_id)
values ('19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000b1', 'SANDBOX', 'cus_h19_fake');
select throws_ok(
  $$insert into gestor.person_gateway_customers (organization_id, person_id, environment, external_customer_id)
    values ('19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000b1', 'SANDBOX', 'cus_outro')$$,
  '23505', null, 'um cliente Asaas por pessoa, empresa e ambiente'
);
select lives_ok(
  $$insert into gestor.person_gateway_customers (organization_id, person_id, environment, external_customer_id)
    values ('19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000b1', 'PRODUCTION', 'cus_prod_fake')$$,
  'outro ambiente do Asaas tem o próprio cliente'
);
select throws_ok(
  $$insert into gestor.person_gateway_customers (organization_id, person_id, environment, external_customer_id)
    values ('19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-0000000000b2', 'SANDBOX', 'cus com espaço')$$,
  '23514', null, 'id do cliente Asaas validado'
);

-- ---------------------------------------------------------------------------
-- Webhook do Asaas: reconhece a mensalidade e baixa pelo motor universal
-- ---------------------------------------------------------------------------

select is(
  pg_temp.webhook('evt_h19_0001', pg_temp.adhesion(1), 'pay_h19_001', 10000)->>'duplicate',
  'false',
  'webhook grava o evento da mensalidade emitida'
);
insert into t_result values ('proc1', pg_temp.process('evt_h19_0001'));
select is(
  (pg_temp.r('proc1')->>'outcome') || ':' || (pg_temp.r('proc1')->>'path') || ':' || (pg_temp.r('proc1')->>'receivableObligationId'),
  'payment_recorded:UNIVERSAL:' || pg_temp.adhesion(1),
  'baixa pelo caminho universal na mensalidade do externalReference'
);
select is(
  (select status from gestor.receivable_obligations where id = pg_temp.adhesion(1)),
  'PAID',
  'mensalidade paga'
);
select is(
  (select pt.amount_cents::text || ':' || pt.charge_id::text from gestor.payment_transactions pt
   where pt.provider_event_id = 'ASAAS:pay_h19_001'),
  '10000:' || (pg_temp.r('ch1')->>'chargeId'),
  'command_record_universal_payment registrou o pagamento na cobrança emitida'
);

-- Manutenção do 1º ciclo: emitida e paga pelo webhook ativa o plano.
select pg_temp.issue(pg_temp.maintenance(1), 'pay_h19_002');
select pg_temp.webhook('evt_h19_0002', pg_temp.maintenance(1), 'pay_h19_002', 1000);
insert into t_result values ('proc2', pg_temp.process('evt_h19_0002'));
select is(pg_temp.r('proc2')->>'outcome', 'payment_recorded', 'segunda mensalidade baixada');
select is(
  (select status from gestor.subscriptions where id = pg_temp.f1()),
  'WAITING_CARENCY',
  '1º ciclo pago pelo Asaas com contrato assinado: plano ativado (em carência)'
);
select is(
  pg_temp.webhook('evt_h19_0002', pg_temp.maintenance(1), 'pay_h19_002', 1000)->>'duplicate',
  'true',
  'evento repetido do Asaas é reconhecido como duplicado'
);
select is(
  (select count(*)::integer from gestor.payment_transactions where provider_event_id = 'ASAAS:pay_h19_002'),
  1,
  'evento repetido não baixa duas vezes'
);
select is(
  jsonb_array_length(pg_temp.candidates('19000000-0000-4000-8000-0000000000a1',
    pg_temp.due(pg_temp.adhesion(1)))->'candidates'),
  0,
  'mensalidades pagas não voltam para a emissão'
);

-- ---------------------------------------------------------------------------
-- Mês seguinte: abre (PLANNED -> OPEN) dentro de X dias e emite
-- ---------------------------------------------------------------------------

insert into t_result values ('next', pg_temp.candidates('19000000-0000-4000-8000-0000000000a1',
  pg_temp.due(pg_temp.adhesion(2)) - 3));
select is(
  (pg_temp.r('next')->>'opened') || ':' || jsonb_array_length(pg_temp.r('next')->'candidates'),
  '2:2',
  'chave ligada: mensalidades que vencem em até 5 dias abrem e entram na lista'
);
select is(
  (select string_agg(status, ',' order by status) from gestor.receivable_obligations
   where id in (pg_temp.adhesion(2), pg_temp.maintenance(2), pg_temp.adhesion(3))),
  'OPEN,OPEN,PLANNED',
  'só abre o que está dentro da janela'
);

select * from finish();
rollback;
