-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/115_luto_inadimplencia.test.sql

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
select plan(33);

-- Frente G15 / L28: inadimplência do plano (migration 202610200030).
-- X, Y e Z do planRules (pendentes = nunca), chave subscriptions.auto_suspend,
-- suspensão da telemedicina com aviso à EVA/LSX pelo outbox, suspensão da
-- cobertura funeral, cancelamento, reativação quando o cliente paga e a
-- rotina SUSPEND_BENEFITS (antes DELEGATED). Dados e dias fictícios.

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
-- Baixa manual pelo servidor (o financeiro informado em actorProfileId).
create function pg_temp.pay(p_obligation uuid, p_key text) returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v := gestor.command_record_plan_offline_payment(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1',
    'receivableObligationId', p_obligation,
    'amountCents', (select greatest(original_amount_cents - paid_amount_cents, 0) from gestor.receivable_obligations where id = p_obligation)::text,
    'paymentMethod', 'PIX', 'channel', 'COUNTER',
    'actorProfileId', '15000000-0000-4000-8000-0000000000c2',
    'idempotencyKey', p_key));
  perform set_config('request.jwt.claims', '', true);
  return v;
end $$;
-- Mensalidades do 2º mês da família vencidas há N dias (atraso de verdade).
create function pg_temp.overdue_since(p_days integer) returns void language sql as $$
  update gestor.receivable_obligations ro
  set due_date = pg_temp.today() - p_days, status = 'OPEN'
  from gestor.billing_agreements ba
  where ba.id = ro.billing_agreement_id
    and ba.household_id = '15000000-0000-4000-8000-0000000001f1'
    and ro.sequence = 2 and ro.status <> 'PAID'
$$;
create function pg_temp.status(p_sub uuid) returns text language sql as $$
  select status || coalesce(':' || suspension_reason, '') from gestor.subscriptions where id = p_sub
$$;

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------

select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef and (n.nspname, p.proname) in (
     ('gestor_private', 'plan_apply_delinquency'), ('gestor_private', 'plan_apply_delinquency_for_household'),
     ('gestor_private', 'mark_plan_obligations_overdue'), ('gestor_private', 'run_safe_job_handler'))
     and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
              or coalesce(p.proconfig, array[]::text[]) @> array['search_path='])),
  0,
  'funções SECURITY DEFINER com search_path vazio'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.plan_apply_delinquency(uuid,date)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.run_safe_job_handler(uuid)', 'execute'),
  'rotinas só para o servidor'
);
select ok(
  exists (select 1 from gestor_private.default_scheduled_jobs() where job_type = 'SUSPEND_BENEFITS'),
  'SUSPEND_BENEFITS entra na lista padrão de rotinas de planos'
);
select ok(
  exists (select 1 from gestor.scheduled_jobs
          where organization_id = '15000000-0000-4000-8000-0000000000a1' and job_type = 'SUSPEND_BENEFITS'),
  'empresa de planos ganha a rotina SUSPEND_BENEFITS'
);
select ok(
  not exists (select 1 from gestor.scheduled_jobs
              where organization_id = '15000000-0000-4000-8000-0000000000a3' and job_type = 'SUSPEND_BENEFITS'),
  'empresa de veículos não ganha SUSPEND_BENEFITS'
);
-- Todos os tipos de rotina continuam aceitos e tratados (lista repetida).
select is(
  (select count(*)::integer from unnest(array[
     'GENERATE_INVOICES','MARK_OVERDUE','EMIT_DELINQUENCY_EVENTS','SUSPEND_BENEFITS','END_WAITING_PERIODS',
     'MAKE_COMMISSIONS_ELIGIBLE','GENERATE_ASSET_RECEIVABLES','MARK_ASSET_RECEIVABLES_OVERDUE',
     'EXPIRE_PUBLIC_PAYMENT_SESSIONS','EXPIRE_VEHICLE_RESERVATIONS'
   ]) t(job_type)
   where position('''' || t.job_type || '''' in pg_get_functiondef('gestor_private.run_safe_job_handler(uuid)'::regprocedure)) > 0),
  10,
  'run_safe_job_handler mantém todos os tipos de rotina'
);

-- ---------------------------------------------------------------------------
-- Família 1 (combo) ativa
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
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-g15-ina-0001'));
create function pg_temp.funeral() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'FUNERAL') $$;
create function pg_temp.tele() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'TELEMEDICINE') $$;
select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'FUNERAL'));
select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'TELEMEDICINE'));
select pg_temp.pay(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_ADHESION', 1), 'pgtap-g15-ina-p01');
select pg_temp.pay(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_MAINTENANCE', 1), 'pgtap-g15-ina-p02');
select pg_temp.pay(pg_temp.obligation(pg_temp.tele(), 'TELEMEDICINE_MONTHLY', 1), 'pgtap-g15-ina-p03');
update gestor.subscriptions set status = 'ACTIVE' where id = pg_temp.tele();
select is(
  pg_temp.status(pg_temp.funeral()) || ',' || pg_temp.status(pg_temp.tele()),
  'WAITING_CARENCY,ACTIVE',
  'família com o plano ativo'
);

-- ---------------------------------------------------------------------------
-- Sem política (planRules pendente): nada acontece
-- ---------------------------------------------------------------------------

select pg_temp.overdue_since(40);
update gestor.system_switches set enabled = true
where organization_id = '15000000-0000-4000-8000-0000000000a1' and switch_key = 'subscriptions.auto_suspend';
insert into t_result values ('nopolicy', gestor_private.plan_apply_delinquency('15000000-0000-4000-8000-0000000000a1', null));
select is(
  (pg_temp.r('nopolicy')->>'suspended')::integer + (pg_temp.r('nopolicy')->>'cancelled')::integer,
  0,
  'sem X, Y e Z configurados ninguém é suspenso nem cancelado'
);
select is(pg_temp.r('nopolicy')->'policy'->>'suspendTelemedicineAfterDays', null::text, 'política pendente aparece como null');
select is(
  (select status from gestor.receivable_obligations where id = pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_MAINTENANCE', 2)),
  'OVERDUE',
  'a rotina marca a mensalidade vencida como OVERDUE'
);

-- Política fictícia: telemedicina com 15 dias, cobertura com 30, cancela com 90.
insert into gestor.plan_billing_rules (organization_id, rules) values (
  '15000000-0000-4000-8000-0000000000a1',
  '{"delinquencyPolicy": {"suspendTelemedicineAfterDays": 15, "suspendFuneralCoverageAfterDays": 30, "cancelAfterDays": 90}}'::jsonb
);

-- Chave subscriptions.auto_suspend desligada: só conta.
update gestor.system_switches set enabled = false
where organization_id = '15000000-0000-4000-8000-0000000000a1' and switch_key = 'subscriptions.auto_suspend';
select pg_temp.overdue_since(20);
insert into t_result values ('dry', gestor_private.run_safe_job_handler((select id from gestor.scheduled_jobs
  where organization_id = '15000000-0000-4000-8000-0000000000a1' and job_type = 'SUSPEND_BENEFITS')));
select is(
  (pg_temp.r('dry')->>'dryRun') || ':' || (pg_temp.r('dry')->>'candidates') || ':' || (pg_temp.r('dry')->>'suspended'),
  'true:1:0',
  'chave auto_suspend desligada: SUSPEND_BENEFITS só conta quem seria suspenso'
);
select isnt(pg_temp.r('dry')->>'status', 'DELEGATED', 'SUSPEND_BENEFITS não devolve mais DELEGATED');
select is(pg_temp.status(pg_temp.tele()), 'ACTIVE', 'com a chave desligada nada muda');

-- Chave ligada: 20 dias de atraso suspende só a telemedicina.
update gestor.system_switches set enabled = true
where organization_id = '15000000-0000-4000-8000-0000000000a1' and switch_key = 'subscriptions.auto_suspend';
insert into t_result values ('x', gestor_private.plan_apply_delinquency('15000000-0000-4000-8000-0000000000a1', null));
select is(
  pg_temp.status(pg_temp.funeral()) || ',' || pg_temp.status(pg_temp.tele()),
  'WAITING_CARENCY,SUSPENDED:DELINQUENCY_TELEMEDICINE',
  'com X dias suspende a telemedicina e mantém a cobertura funeral'
);
select is(
  (select payload->>'action' || ':' || jsonb_array_length(payload->'lives') from gestor.integration_outbox
   where aggregate_id = pg_temp.tele() and destination = 'EVA' and event_type = 'telemedicine.subscription.suspended.v1'),
  'INACTIVATE:1',
  'EVA/LSX recebe o pedido para inativar as vidas pelo outbox'
);
select is(
  (select string_agg(status, ',') from gestor.subscription_members where subscription_id = pg_temp.tele()),
  'SUSPENDED',
  'vida da telemedicina suspensa'
);

-- 40 dias: suspende também a cobertura funeral.
select pg_temp.overdue_since(40);
select gestor_private.plan_apply_delinquency('15000000-0000-4000-8000-0000000000a1', null);
select is(
  pg_temp.status(pg_temp.funeral()),
  'SUSPENDED:DELINQUENCY_FUNERAL',
  'com Y dias suspende a cobertura funeral'
);
select is(
  (select string_agg(distinct status, ',') from gestor.funeral_coverages where subscription_id = pg_temp.funeral()),
  'SUSPENDED',
  'coberturas por benefício suspensas'
);
select is(
  (select status from gestor.contracts where id = pg_temp.contract(pg_temp.r('combo'), 'FUNERAL')),
  'SUSPENDED',
  'contrato funeral suspenso'
);
select is(
  (select contract_status from gestor.customer_accounts where household_id = '15000000-0000-4000-8000-0000000001f1'),
  'SUSPENDED',
  'cliente aparece como suspenso'
);
-- Rodar de novo não repete nada.
select gestor_private.plan_apply_delinquency('15000000-0000-4000-8000-0000000000a1', null);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where aggregate_id in (pg_temp.funeral(), pg_temp.tele()) and event_type like '%.suspended.v1'),
  2,
  'rodar de novo não repete a suspensão nem o aviso'
);

-- ---------------------------------------------------------------------------
-- Reativação quando o cliente paga
-- ---------------------------------------------------------------------------

select pg_temp.pay(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_MAINTENANCE', 2), 'pgtap-g15-ina-p04');
select is(
  pg_temp.status(pg_temp.funeral()),
  'SUSPENDED:DELINQUENCY_FUNERAL',
  'pagamento parcial do atraso não reativa'
);
select pg_temp.pay(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_ADHESION', 2), 'pgtap-g15-ina-p05');
select pg_temp.pay(pg_temp.obligation(pg_temp.tele(), 'TELEMEDICINE_MONTHLY', 2), 'pgtap-g15-ina-p06');
select is(
  pg_temp.status(pg_temp.funeral()) || ',' || pg_temp.status(pg_temp.tele()),
  'WAITING_CARENCY,ACTIVE',
  'atraso quitado: plano reativado na hora'
);
select is(
  (select string_agg(distinct status, ',') from gestor.funeral_coverages where subscription_id = pg_temp.funeral()),
  'ACTIVE',
  'coberturas reativadas'
);
select is(
  (select payload->>'action' from gestor.integration_outbox
   where aggregate_id = pg_temp.tele() and event_type = 'telemedicine.subscription.reactivated.v1'),
  'ACTIVATE',
  'EVA/LSX recebe o pedido para reativar as vidas'
);
select is(
  (select contract_status from gestor.customer_accounts where household_id = '15000000-0000-4000-8000-0000000001f1'),
  'ACTIVE',
  'cliente volta a ativo'
);

-- Suspensão manual (outro motivo) não é desfeita pelo pagamento.
update gestor.subscriptions set status = 'SUSPENDED', suspension_reason = 'MANUAL' where id = pg_temp.tele();
select gestor_private.plan_apply_delinquency_for_household('15000000-0000-4000-8000-0000000000a1',
  '15000000-0000-4000-8000-0000000001f1', null, false);
select is(pg_temp.status(pg_temp.tele()), 'SUSPENDED:MANUAL', 'suspensão manual fica como está');

-- ---------------------------------------------------------------------------
-- Cancelamento com Z dias (família 2)
-- ---------------------------------------------------------------------------

insert into t_result values ('f2', pg_temp.sell(
  '15000000-0000-4000-8000-0000000001f2', 'FUNERAL_ONLY',
  jsonb_build_array(pg_temp.item('FUNERAL', jsonb_build_array(
    jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b6')))),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-g15-ina-0002'));
create function pg_temp.f2() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('f2'), 'FUNERAL') $$;
select pg_temp.sign(pg_temp.contract(pg_temp.r('f2'), 'FUNERAL'));
select pg_temp.pay(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_ADHESION', 1), 'pgtap-g15-ina-p07');
select pg_temp.pay(pg_temp.obligation(pg_temp.f2(), 'FUNERAL_MAINTENANCE', 1), 'pgtap-g15-ina-p08');
update gestor.receivable_obligations set due_date = pg_temp.today() - 100, status = 'OPEN'
where billing_agreement_id = pg_temp.agreement(pg_temp.f2()) and sequence = 2;
select gestor_private.plan_apply_delinquency('15000000-0000-4000-8000-0000000000a1', null);
select is(
  (select status || ':' || cancellation_reason from gestor.subscriptions where id = pg_temp.f2()),
  'CANCELLED:DELINQUENCY',
  'com Z dias o plano é cancelado'
);
select is(
  (select string_agg(distinct ro.status, ',' order by ro.status) from gestor.receivable_obligations ro
   where ro.billing_agreement_id = (select id from gestor.billing_agreements where subscription_id = pg_temp.f2())
     and ro.status not in ('PAID')),
  'CANCELLED,OVERDUE',
  'mensalidades futuras canceladas; a dívida vencida continua cobrável'
);
select is(
  (select status from gestor.billing_agreements where subscription_id = pg_temp.f2()),
  'SUSPENDED',
  'acordo fica SUSPENDED (a segunda via mostra o atraso)'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where aggregate_id = pg_temp.f2() and event_type = 'subscription.cancelled.v1'),
  1,
  'EVA avisada do cancelamento'
);
select is(
  (select contract_status from gestor.customer_accounts where household_id = '15000000-0000-4000-8000-0000000001f2'),
  'TERMINATED',
  'cliente sem plano ativo aparece como encerrado'
);

-- Empresa de veículos.
insert into gestor.scheduled_jobs (organization_id, job_type, schedule_expression, next_run_at)
values ('15000000-0000-4000-8000-0000000000a3', 'SUSPEND_BENEFITS', '0 7 * * *', now());
select is(
  gestor_private.run_safe_job_handler((select id from gestor.scheduled_jobs
    where organization_id = '15000000-0000-4000-8000-0000000000a3' and job_type = 'SUSPEND_BENEFITS'))->>'skipped',
  'NOT_PLAN_TENANT',
  'empresa de veículos não passa pela inadimplência de planos'
);

select * from finish();
rollback;
