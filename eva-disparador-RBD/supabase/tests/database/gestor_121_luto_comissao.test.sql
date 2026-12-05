-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/121_luto_comissao.test.sql
begin;
select plan(81);

-- Frente H30 / L30: comissão recorrente e fechamento (migration
-- 202610200230). Sem regra nada novo nasce; com regra (planRules ou tabela)
-- cada mensalidade paga gera comissão do vendedor e do supervisor; estorno por
-- cancelamento e por atraso; lote do período, aprovação, pago fora do sistema
-- e relatório por vendedor; cada um vê só o que pode. Dados fictícios.

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS). Tudo fictício.
-- Empresa A: planos. Empresa C: veículos (como o Celomar).
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('12100000-0000-4000-8000-0000000000a1', 'Funerária Teste H30 Ltda', 'Funerária H30', 'pgtap-h30-luto', 'America/Sao_Paulo'),
  ('12100000-0000-4000-8000-0000000000a3', 'Veículos Teste H30 Ltda', 'Veículos H30', 'pgtap-h30-veiculos', 'America/Sao_Paulo');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('12100000-0000-4000-8000-0000000000f1', '12100000-0000-4000-8000-0000000000a1', 'pgtap-h30-luto', 'ACTIVE'),
  ('12100000-0000-4000-8000-0000000000f3', '12100000-0000-4000-8000-0000000000a3', 'pgtap-h30-veiculos', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('12100000-0000-4000-8000-0000000000f1', '12100000-0000-4000-8000-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('12100000-0000-4000-8000-0000000000f1', '12100000-0000-4000-8000-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('12100000-0000-4000-8000-0000000000f3', '12100000-0000-4000-8000-0000000000a3', 'vehicle_sales', 'OVERRIDE');

select gestor_private.apply_default_tenant_roles('12100000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('12100000-0000-4000-8000-0000000000a3');
select gestor_private.apply_funeral_telemedicine_template('12100000-0000-4000-8000-0000000000a1');

insert into auth.users (id, email) values
  ('12100000-0000-4000-8000-0000000000c1', 'vendedor.h30@example.test'),
  ('12100000-0000-4000-8000-0000000000c2', 'financeiro.h30@example.test'),
  ('12100000-0000-4000-8000-0000000000c3', 'dono.h30@example.test'),
  ('12100000-0000-4000-8000-0000000000c4', 'dono.veiculos.h30@example.test'),
  ('12100000-0000-4000-8000-0000000000c5', 'supervisora.h30@example.test'),
  ('12100000-0000-4000-8000-0000000000c6', 'vendedora.dois.h30@example.test');
insert into gestor.profiles (id, full_name) values
  ('12100000-0000-4000-8000-0000000000c1', 'Vendedor H30'),
  ('12100000-0000-4000-8000-0000000000c2', 'Financeiro H30'),
  ('12100000-0000-4000-8000-0000000000c3', 'Dono H30'),
  ('12100000-0000-4000-8000-0000000000c4', 'Dono Veículos H30'),
  ('12100000-0000-4000-8000-0000000000c5', 'Supervisora H30'),
  ('12100000-0000-4000-8000-0000000000c6', 'Vendedora Dois H30')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('12100000-0000-4000-8000-0000000000e1', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000c1'),
  ('12100000-0000-4000-8000-0000000000e2', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000c2'),
  ('12100000-0000-4000-8000-0000000000e3', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000c3'),
  ('12100000-0000-4000-8000-0000000000e4', '12100000-0000-4000-8000-0000000000a3', '12100000-0000-4000-8000-0000000000c4'),
  ('12100000-0000-4000-8000-0000000000e5', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000c5'),
  ('12100000-0000-4000-8000-0000000000e6', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000c6')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('12100000-0000-4000-8000-0000000000e1'::uuid, '12100000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('12100000-0000-4000-8000-0000000000e2'::uuid, '12100000-0000-4000-8000-0000000000a1'::uuid, 'FINANCE'),
  ('12100000-0000-4000-8000-0000000000e3'::uuid, '12100000-0000-4000-8000-0000000000a1'::uuid, 'OWNER'),
  ('12100000-0000-4000-8000-0000000000e4'::uuid, '12100000-0000-4000-8000-0000000000a3'::uuid, 'OWNER'),
  ('12100000-0000-4000-8000-0000000000e5'::uuid, '12100000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('12100000-0000-4000-8000-0000000000e6'::uuid, '12100000-0000-4000-8000-0000000000a1'::uuid, 'SELLER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

insert into gestor.people (id, organization_id, full_name, status) values
  ('12100000-0000-4000-8000-0000000000b0', '12100000-0000-4000-8000-0000000000a1', 'Titular Zero H30', 'ACTIVE'),
  ('12100000-0000-4000-8000-0000000000b1', '12100000-0000-4000-8000-0000000000a1', 'Titular Um H30', 'ACTIVE'),
  ('12100000-0000-4000-8000-0000000000b2', '12100000-0000-4000-8000-0000000000a1', 'Titular Dois H30', 'ACTIVE'),
  ('12100000-0000-4000-8000-0000000000b5', '12100000-0000-4000-8000-0000000000a1', 'Vendedor H30', 'ACTIVE'),
  ('12100000-0000-4000-8000-0000000000b7', '12100000-0000-4000-8000-0000000000a1', 'Supervisora H30', 'ACTIVE'),
  ('12100000-0000-4000-8000-0000000000b8', '12100000-0000-4000-8000-0000000000a1', 'Vendedora Dois H30', 'ACTIVE');
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('12100000-0000-4000-8000-0000000001f0', '12100000-0000-4000-8000-0000000000a1', 'Família Zero H30', '12100000-0000-4000-8000-0000000000b0'),
  ('12100000-0000-4000-8000-0000000001f1', '12100000-0000-4000-8000-0000000000a1', 'Família Um H30', '12100000-0000-4000-8000-0000000000b1'),
  ('12100000-0000-4000-8000-0000000001f2', '12100000-0000-4000-8000-0000000000a1', 'Família Dois H30', '12100000-0000-4000-8000-0000000000b2');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('12100000-0000-4000-8000-0000000001f0', '12100000-0000-4000-8000-0000000000b0', 'TITULAR', true),
  ('12100000-0000-4000-8000-0000000001f1', '12100000-0000-4000-8000-0000000000b1', 'TITULAR', true),
  ('12100000-0000-4000-8000-0000000001f2', '12100000-0000-4000-8000-0000000000b2', 'TITULAR', true);

insert into gestor.employees (id, organization_id, membership_id, person_id) values
  ('12100000-0000-4000-8000-0000000000d1', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000e1', '12100000-0000-4000-8000-0000000000b5'),
  ('12100000-0000-4000-8000-0000000000d5', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000e5', '12100000-0000-4000-8000-0000000000b7'),
  ('12100000-0000-4000-8000-0000000000d6', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000e6', '12100000-0000-4000-8000-0000000000b8');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status, team_role) values
  ('12100000-0000-4000-8000-000000000055', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000d5', 'PGTAP-H30-SUP', 'ACTIVE', 'SUPERVISOR'),
  ('12100000-0000-4000-8000-000000000056', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000d6', 'PGTAP-H30-S2', 'ACTIVE', 'SELLER');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status, team_role, supervisor_seller_id) values
  ('12100000-0000-4000-8000-000000000051', '12100000-0000-4000-8000-0000000000a1', '12100000-0000-4000-8000-0000000000d1', 'PGTAP-H30-S1', 'ACTIVE', 'SELLER',
   '12100000-0000-4000-8000-000000000055');

-- Item com as linhas de preço da plan-sale (1 vida). Valores fictícios:
-- adesão R$ 500,00 em 10 parcelas (R$ 50,00), manutenção R$ 10,00 ao mês,
-- telemedicina R$ 39,90 ao mês.
create function pg_temp.item(p_code text, p_person uuid) returns jsonb language sql as $$
  select jsonb_build_object(
    'productId', p.id,
    'productVersionId', pv.id,
    'pricingRuleId', pr.id,
    'productCode', p.product_type,
    'firstCycleCents', case when p_code = 'FUNERAL' then '6000' else '3990' end,
    'recurringCents', case when p_code = 'FUNERAL' then '1000' else '3990' end,
    'pricingSnapshot', jsonb_build_object(
      'engineVersion', '1.0',
      'lines', case when p_code = 'FUNERAL' then jsonb_build_array(
        jsonb_build_object('componentCode', 'FUNERAL_ADHESION', 'productCode', 'FUNERAL', 'label', 'Adesão funerária',
          'quantity', 1, 'unitAmountCents', '50000', 'totalAmountCents', '50000', 'cadence', 'INSTALLMENT', 'installments', 10),
        jsonb_build_object('componentCode', 'FUNERAL_MAINTENANCE', 'productCode', 'FUNERAL', 'label', 'Manutenção mensal',
          'quantity', 1, 'unitAmountCents', '1000', 'totalAmountCents', '1000', 'cadence', 'RECURRING', 'installments', 1)
      ) else jsonb_build_array(
        jsonb_build_object('componentCode', 'TELEMEDICINE_MONTHLY', 'productCode', 'TELEMEDICINE', 'label', 'Telemedicina',
          'quantity', 1, 'unitAmountCents', '3990', 'totalAmountCents', '3990', 'cadence', 'RECURRING', 'installments', 1)
      ) end
    ),
    'members', jsonb_build_array(jsonb_build_object('personId', p_person))
  )
  from gestor.products p
  join gestor.product_versions pv on pv.product_id = p.id and pv.version = 1
  join gestor.pricing_rules pr on pr.product_version_id = pv.id and pr.version = 1
  where p.organization_id = '12100000-0000-4000-8000-0000000000a1' and p.code = p_code
$$;

create function pg_temp.sell(p_household uuid, p_offer text, p_item jsonb, p_seller uuid, p_key text)
returns jsonb language sql as $$
  select gestor.command_create_order(jsonb_build_object(
    'organizationId', '12100000-0000-4000-8000-0000000000a1',
    'actorProfileId', '12100000-0000-4000-8000-0000000000c3',
    'householdId', p_household,
    'sellerId', p_seller,
    'offerId', (select o.id from gestor.offers o
                where o.organization_id = '12100000-0000-4000-8000-0000000000a1' and o.code = p_offer),
    'billingDay', least(extract(day from gestor_private.organization_today('12100000-0000-4000-8000-0000000000a1'))::integer, 28),
    'source', 'MANUAL',
    'idempotencyKey', p_key,
    'pricingSnapshot', jsonb_build_object('engineVersion', '1.0'),
    'totalFirstCycleCents', p_item->>'firstCycleCents',
    'recurringTotalCents', p_item->>'recurringCents',
    'items', jsonb_build_array(p_item)
  ))
$$;

create function pg_temp.sign(p_contract uuid) returns jsonb language plpgsql as $$
begin
  insert into gestor.signature_envelopes (organization_id, contract_id, provider, external_id, idempotency_key, status)
  values ('12100000-0000-4000-8000-0000000000a1', p_contract, 'PAPER', 'pgtap-h30-env-' || p_contract::text,
          'pgtap-h30-env-' || p_contract::text, 'SENT');
  return gestor.command_mark_contract_signed(jsonb_build_object(
    'organizationId', '12100000-0000-4000-8000-0000000000a1',
    'externalEnvelopeId', 'pgtap-h30-env-' || p_contract::text,
    'signedAt', now(),
    'providerEventId', 'pgtap-h30-sign-' || p_contract::text
  ));
end $$;

create temp table t_result (k text primary key, v jsonb);
grant all on t_result to public;
create function pg_temp.r(p_key text) returns jsonb language sql as $$ select v from t_result where k = p_key $$;

create function pg_temp.sub(p_key text) returns uuid language sql as $$
  select (s->>'id')::uuid from jsonb_array_elements(pg_temp.r(p_key)->'subscriptions') s limit 1
$$;
create function pg_temp.contract(p_key text) returns uuid language sql as $$
  select (s->>'contractId')::uuid from jsonb_array_elements(pg_temp.r(p_key)->'subscriptions') s limit 1
$$;
create function pg_temp.item_id(p_key text) returns uuid language sql as $$
  select order_item_id from gestor.subscriptions where id = pg_temp.sub(p_key)
$$;
create function pg_temp.obligation(p_key text, p_component text, p_sequence integer) returns uuid language sql as $$
  select ro.id from gestor.receivable_obligations ro
  join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
  join gestor.billing_components c on c.id = ro.billing_component_id
  where ba.subscription_id = pg_temp.sub(p_key) and c.code = p_component and ro.sequence = p_sequence
$$;
-- Data de hoje da empresa (lida como postgres; o usuário logado não chama gestor_private.*).
create temp table t_today as select gestor_private.organization_today('12100000-0000-4000-8000-0000000000a1') as d;
grant select on t_today to public;
create function pg_temp.today() returns date language sql as $$ select d from t_today $$;

-- Baixa manual pelo servidor em nome do financeiro (valor exato da mensalidade).
create function pg_temp.pay(p_key text, p_component text, p_sequence integer, p_idem text,
  p_paid timestamptz default now() - interval '1 day')
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v := gestor.command_record_plan_offline_payment(jsonb_build_object(
    'organizationId', '12100000-0000-4000-8000-0000000000a1',
    'actorProfileId', '12100000-0000-4000-8000-0000000000c2',
    'receivableObligationId', pg_temp.obligation(p_key, p_component, p_sequence),
    'amountCents', (select original_amount_cents from gestor.receivable_obligations
                    where id = pg_temp.obligation(p_key, p_component, p_sequence))::text,
    'paymentMethod', 'CASH',
    'paidAt', p_paid,
    'idempotencyKey', p_idem
  ));
  perform set_config('request.jwt.claims', '', true);
  return v;
end $$;

create function pg_temp.as_user(p_profile text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', case when p_profile = '' then ''
    else jsonb_build_object('sub', p_profile, 'role', 'authenticated')::text end, true);
end $$;

-- Lançamentos de um item (como postgres): "papel:tipo:parcela:valor:situação".
create function pg_temp.entries(p_key text) returns text language sql as $$
  select coalesce(string_agg(
    ce.beneficiary_role || ':' || coalesce(ce.charge_kind, 'LEGADO') || ':' || coalesce(ce.installment_number::text, '-')
      || ':' || ce.amount_cents || ':' || ce.status,
    ',' order by ce.beneficiary_role, ce.charge_kind nulls first, ce.installment_number, ce.amount_cents), '')
  from gestor.commission_entries ce where ce.order_item_id = pg_temp.item_id(p_key)
$$;

-- Comissão antiga (G15/0009), fictícia: 10% do 1º ciclo do plano funerário.
insert into gestor.commission_rules (organization_id, code, product_code, version, mode, basis_points, basis,
  validation_days, effective_from, status)
values ('12100000-0000-4000-8000-0000000000a1', 'PGTAP_H30_FUNERAL', 'FUNERAL', 1, 'PERCENTAGE', 1000, 'FIRST_PAYMENT',
  0, '2020-01-01', 'ACTIVE');

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------

select ok(
  (select relrowsecurity from pg_class where oid = 'gestor.commission_plan_rules'::regclass)
  and (select relrowsecurity from pg_class where oid = 'gestor.commission_item_reversals'::regclass)
  and (select relrowsecurity from pg_class where oid = 'gestor.commission_payout_items'::regclass),
  'RLS nas tabelas novas e nos itens do lote'
);
select ok(
  not has_table_privilege('authenticated', 'gestor.commission_entries', 'INSERT')
  and not has_table_privilege('authenticated', 'gestor.commission_entries', 'UPDATE')
  and not has_table_privilege('authenticated', 'gestor.commission_rules', 'INSERT')
  and not has_table_privilege('authenticated', 'gestor.commission_plan_rules', 'INSERT')
  and not has_table_privilege('authenticated', 'gestor.commission_payout_batches', 'INSERT')
  and not has_table_privilege('authenticated', 'gestor.commission_payout_batches', 'UPDATE')
  and not has_table_privilege('authenticated', 'gestor.commission_payout_items', 'INSERT'),
  'comissão, regra e lote não são gravados direto pela tela'
);
select ok(
  has_function_privilege('authenticated', 'gestor.command_create_commission_batch(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_create_commission_batch(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.commission_seller_report(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.commission_context(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.commission_sync_subscription(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.commission_reverse_order_item(uuid, uuid, uuid, text, jsonb)', 'execute'),
  'comandos para usuário logado; visitante não; geração e estorno só do servidor'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef
     and ((n.nspname = 'gestor_private' and p.proname like 'commission\_%')
       or (n.nspname = 'gestor' and p.proname in (
         'commission_context', 'command_save_commission_plan_rule', 'command_retire_commission_plan_rule',
         'command_create_commission_batch', 'command_approve_commission_batch',
         'command_mark_commission_batch_paid', 'command_cancel_commission_batch', 'commission_seller_report'))
       or (n.nspname = 'gestor_private' and p.proname in ('make_commissions_eligible', 'plan_try_activate_subscription', 'plan_after_payment')))
     and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
              or coalesce(p.proconfig, array[]::text[]) @> array['search_path='])),
  0,
  'funções SECURITY DEFINER com search_path vazio'
);

-- ---------------------------------------------------------------------------
-- Sem regra recorrente: só a comissão do 1º pagamento, como antes
-- ---------------------------------------------------------------------------

insert into t_result values ('f0', pg_temp.sell('12100000-0000-4000-8000-0000000001f0', 'FUNERAL_ONLY',
  pg_temp.item('FUNERAL', '12100000-0000-4000-8000-0000000000b0'), '12100000-0000-4000-8000-000000000056', 'pgtap-h30-f0'));
select pg_temp.sign(pg_temp.contract('f0'));
select pg_temp.pay('f0', 'FUNERAL_ADHESION', 1, 'pgtap-h30-f0-a1');
insert into t_result values ('f0m1', pg_temp.pay('f0', 'FUNERAL_MAINTENANCE', 1, 'pgtap-h30-f0-m1'));
select is(pg_temp.r('f0m1') #>> '{plan,activation,activated}', 'true', 'família zero ativa com o 1º ciclo pago');
select is(pg_temp.r('f0m1') #>> '{plan,activation,recurringCommission,reason}', 'NO_RULE',
  'sem regra recorrente: nada novo é gerado');
select is(pg_temp.entries('f0'), 'SELLER:LEGADO:-:600:ELIGIBLE', 'só a comissão do 1º pagamento (10% do 1º ciclo), como hoje');
select pg_temp.pay('f0', 'FUNERAL_MAINTENANCE', 2, 'pgtap-h30-f0-m2');
select is(pg_temp.entries('f0'), 'SELLER:LEGADO:-:600:ELIGIBLE', 'mensalidade seguinte sem regra: nenhuma comissão nova');
select is(
  (select count(*)::integer from gestor.commission_entries where organization_id = '12100000-0000-4000-8000-0000000000a1'),
  1,
  'empresa sem regra recorrente tem só o lançamento antigo'
);

-- ---------------------------------------------------------------------------
-- Regra pelo planRules (valores fictícios só do teste)
-- ---------------------------------------------------------------------------

-- Regra incompleta (PENDENTE_CLIENTE): continua não configurada.
insert into gestor.plan_billing_rules (organization_id, rules)
values ('12100000-0000-4000-8000-0000000000a1', jsonb_build_object('commission', jsonb_build_object(
  'effectiveFrom', (pg_temp.today() - 10)::text,
  'byProduct', jsonb_build_object('FUNERAL', jsonb_build_object(
    'type', 'PERCENTAGE', 'basisPoints', 1000, 'base', 'BOTH', 'monthlyInstallmentsCount', 'PENDENTE_CLIENTE')),
  'payout', jsonb_build_object('validationDays', 0)
)));
select ok(gestor_private.commission_plan_config('12100000-0000-4000-8000-0000000000a1', 'FUNERAL', pg_temp.today()) is null,
  'campo pendente: regra não configurada');
select is(
  gestor_private.commission_config_missing('12100000-0000-4000-8000-0000000000a1', 'FUNERAL', pg_temp.today()),
  array['commission.byProduct.FUNERAL.monthlyInstallmentsCount'],
  'a tela recebe o campo que falta'
);

-- 10% de cada mensalidade (adesão e só a 1ª manutenção), elegível no
-- pagamento; supervisor R$ 5,00 fixo por parcela de adesão; estorno se
-- cancelar em até 90 dias ou atrasar em até 120 dias.
update gestor.plan_billing_rules
set rules = jsonb_build_object('commission', jsonb_build_object(
  'effectiveFrom', (pg_temp.today() - 10)::text,
  'eligibility', 'EACH_PAYMENT_CONFIRMED',
  'byProduct', jsonb_build_object('FUNERAL', jsonb_build_object(
    'type', 'PERCENTAGE', 'basisPoints', 1000, 'fixedCents', null, 'base', 'BOTH', 'monthlyInstallmentsCount', 1)),
  'supervisor', jsonb_build_object('enabled', true, 'rule', jsonb_build_object(
    'type', 'FIXED', 'basisPoints', null, 'fixedCents', 500, 'base', 'ADHESION', 'monthlyInstallmentsCount', null)),
  'payout', jsonb_build_object('validationDays', 0),
  'reversal', jsonb_build_object('onCancellationWithinDays', 90, 'onDelinquencyWithinDays', 120)
))
where organization_id = '12100000-0000-4000-8000-0000000000a1';
select is(
  gestor_private.commission_plan_config('12100000-0000-4000-8000-0000000000a1', 'FUNERAL', pg_temp.today())->>'source',
  'PLAN_RULES',
  'regra completa no planRules vale'
);
select ok(gestor_private.commission_plan_config('12100000-0000-4000-8000-0000000000a1', 'FUNERAL', pg_temp.today() - 11) is null,
  'antes de effectiveFrom a regra não vale');

-- Família zero (já tinha a comissão antiga): o 1º ciclo não paga de novo.
select pg_temp.pay('f0', 'FUNERAL_ADHESION', 2, 'pgtap-h30-f0-a2');
select is(pg_temp.entries('f0'), 'SELLER:LEGADO:-:600:ELIGIBLE,SELLER:ADHESION:2:500:ELIGIBLE',
  'com regra: só a parcela 2 da adesão gera; 1º ciclo (já comissionado) e 2ª manutenção (acima do limite) não');

-- Família um: vendedor com supervisora.
insert into t_result values ('f1', pg_temp.sell('12100000-0000-4000-8000-0000000001f1', 'FUNERAL_ONLY',
  pg_temp.item('FUNERAL', '12100000-0000-4000-8000-0000000000b1'), '12100000-0000-4000-8000-000000000051', 'pgtap-h30-f1'));
select pg_temp.sign(pg_temp.contract('f1'));
insert into t_result values ('f1a1', pg_temp.pay('f1', 'FUNERAL_ADHESION', 1, 'pgtap-h30-f1-a1'));
select is(pg_temp.r('f1a1') #>> '{plan,commission,reason}', 'NOT_ACTIVATED', 'plano ainda não ativo: comissão espera a ativação');
select is(pg_temp.entries('f1'), '', 'nada antes da ativação');
insert into t_result values ('f1m1', pg_temp.pay('f1', 'FUNERAL_MAINTENANCE', 1, 'pgtap-h30-f1-m1'));
select is(pg_temp.r('f1m1') #>> '{plan,activation,activated}', 'true', 'família um ativa');
select ok(pg_temp.r('f1m1') #> '{plan,activation,commission}' = 'null'::jsonb,
  'com regra recorrente a comissão antiga do 1º pagamento não é gerada');
select is(pg_temp.entries('f1'),
  'SELLER:ADHESION:1:500:ELIGIBLE,SELLER:MONTHLY:1:100:ELIGIBLE,SUPERVISOR:ADHESION:1:500:ELIGIBLE',
  'ativação gera a comissão do vendedor (10%) e da supervisora (fixo) do 1º ciclo');
select is(
  (select origin_seller_id from gestor.commission_entries
   where order_item_id = pg_temp.item_id('f1') and beneficiary_role = 'SUPERVISOR'),
  '12100000-0000-4000-8000-000000000051'::uuid,
  'comissão da supervisora guarda o vendedor da venda'
);
select is(
  (select count(*)::integer from gestor.integration_outbox
   where organization_id = '12100000-0000-4000-8000-0000000000a1'
     and event_type = 'commission.eligible.v1' and aggregate_id in (
       select id from gestor.commission_entries where order_item_id = pg_temp.item_id('f1'))),
  3,
  'EVA avisada de cada comissão elegível'
);
select pg_temp.pay('f1', 'FUNERAL_ADHESION', 2, 'pgtap-h30-f1-a2');
select is(pg_temp.entries('f1'),
  'SELLER:ADHESION:1:500:ELIGIBLE,SELLER:ADHESION:2:500:ELIGIBLE,SELLER:MONTHLY:1:100:ELIGIBLE,SUPERVISOR:ADHESION:1:500:ELIGIBLE,SUPERVISOR:ADHESION:2:500:ELIGIBLE',
  'cada parcela paga gera a própria comissão'
);
select is((gestor_private.commission_sync_subscription(pg_temp.sub('f1')))->>'generated', '0', 'gerar de novo não duplica');

-- ---------------------------------------------------------------------------
-- Quem vê o quê
-- ---------------------------------------------------------------------------

set local role authenticated;
select pg_temp.as_user('12100000-0000-4000-8000-0000000000c1');
select is((select count(*)::integer from gestor.commission_entries), 3, 'vendedor vê só as próprias comissões');
select is((select count(*)::integer from gestor.commission_entries where beneficiary_role = 'SUPERVISOR'), 0,
  'vendedor não vê a comissão da supervisora');
select is(gestor.commission_context('{"tenantSlug":"pgtap-h30-luto"}'::jsonb)->>'scope', 'OWN', 'escopo do vendedor: OWN');
select is((select count(*)::integer from gestor.commission_payout_batches), 0, 'vendedor não lê lotes');
select throws_ok(
  $$select gestor.command_create_commission_batch(jsonb_build_object('tenantSlug', 'pgtap-h30-luto',
    'periodStart', (pg_temp.today() - 30)::text, 'periodEnd', pg_temp.today()::text))$$,
  '42501', null, 'vendedor não cria lote'
);
select throws_ok(
  $$update gestor.commission_entries set status = 'PAID'$$,
  '42501', null, 'vendedor não altera comissão direto'
);

select pg_temp.as_user('12100000-0000-4000-8000-0000000000c5');
select is((select count(*)::integer from gestor.commission_entries), 5, 'supervisora vê as próprias e as da equipe');
select is(gestor.commission_context('{"tenantSlug":"pgtap-h30-luto"}'::jsonb)->>'scope', 'TEAM', 'escopo da supervisora: TEAM');

select pg_temp.as_user('12100000-0000-4000-8000-0000000000c6');
select is((select count(*)::integer from gestor.commission_entries), 2, 'outra vendedora vê só as dela');

select pg_temp.as_user('12100000-0000-4000-8000-0000000000c2');
select is((select count(*)::integer from gestor.commission_entries), 7, 'financeiro vê todas');
select is(
  (gestor.commission_context('{"tenantSlug":"pgtap-h30-luto"}'::jsonb))->>'canManage',
  'true',
  'financeiro pode fechar lotes'
);
select is(
  (select string_agg(p->>'productCode' || '=' || (p->>'configured'), ',' order by p->>'productCode')
   from jsonb_array_elements(gestor.commission_context('{"tenantSlug":"pgtap-h30-luto"}'::jsonb)->'products') p),
  'FUNERAL=true,TELEMEDICINE=false',
  'contexto mostra a regra de cada produto'
);

-- ---------------------------------------------------------------------------
-- Fechamento: lote, aprovação, pago fora do sistema
-- ---------------------------------------------------------------------------

select throws_ok(
  $$select gestor.command_create_commission_batch(jsonb_build_object('tenantSlug', 'pgtap-h30-luto',
    'periodStart', pg_temp.today()::text, 'periodEnd', (pg_temp.today() + 1)::text))$$,
  '22023', null, 'período que termina depois de hoje é recusado'
);
select lives_ok(
  $$insert into t_result values ('b1', gestor.command_create_commission_batch(jsonb_build_object(
    'tenantSlug', 'pgtap-h30-luto', 'periodStart', (pg_temp.today() - 40)::text, 'periodEnd', pg_temp.today()::text,
    'idempotencyKey', 'pgtap' || '-h30-lote-0001')))$$,
  'financeiro cria o lote do período'
);
select is(
  (pg_temp.r('b1')->>'status') || ':' || (pg_temp.r('b1')->>'entryCount') || ':' || (pg_temp.r('b1')->>'totalCents'),
  'DRAFT:7:3200',
  'lote em rascunho com as 7 comissões elegíveis (R$ 32,00)'
);
select is(
  gestor.command_create_commission_batch(jsonb_build_object(
    'tenantSlug', 'pgtap-h30-luto', 'periodStart', (pg_temp.today() - 40)::text, 'periodEnd', pg_temp.today()::text,
    'idempotencyKey', 'pgtap' || '-h30-lote-0001'))->>'duplicate',
  'true',
  'mesma chave devolve o mesmo lote'
);
select throws_ok(
  $$select gestor.command_create_commission_batch(jsonb_build_object('tenantSlug', 'pgtap-h30-luto',
    'periodStart', (pg_temp.today() - 40)::text, 'periodEnd', pg_temp.today()::text))$$,
  'P0002', null, 'comissão já em lote não entra em outro'
);
select throws_ok(
  $$select gestor.command_mark_commission_batch_paid(jsonb_build_object('batchId', pg_temp.r('b1')->>'batchId'))$$,
  '22023', null, 'lote em rascunho não pode ser marcado como pago'
);
select is(
  gestor.command_approve_commission_batch(jsonb_build_object('batchId', pg_temp.r('b1')->>'batchId'))->>'status',
  'APPROVED',
  'financeiro aprova o lote'
);
select throws_ok(
  $$select gestor.command_approve_commission_batch(jsonb_build_object('batchId', pg_temp.r('b1')->>'batchId'))$$,
  '22023', null, 'lote aprovado não é aprovado de novo'
);
select is(
  gestor.command_mark_commission_batch_paid(jsonb_build_object('batchId', pg_temp.r('b1')->>'batchId',
    'paymentReference', 'PIX-FICTICIO-001', 'notes', 'Pago pelo banco, fora do sistema'))->>'status',
  'PAID',
  'lote marcado como pago fora do sistema'
);
select throws_ok(
  $$select gestor.command_cancel_commission_batch(jsonb_build_object('batchId', pg_temp.r('b1')->>'batchId',
    'reason', 'teste'))$$,
  '22023', null, 'lote pago não pode ser cancelado'
);
select is(
  (select string_agg(r->>'sellerName' || '=' || (r->>'netCents') || '/' || (r->>'paidCents'), ',' order by r->>'sellerName')
   from jsonb_array_elements(gestor.commission_seller_report(jsonb_build_object(
     'tenantSlug', 'pgtap-h30-luto', 'batchId', pg_temp.r('b1')->>'batchId'))->'sellers') r),
  'Supervisora H30=1000/1000,Vendedor H30=1100/1100,Vendedora Dois H30=1100/1100',
  'relatório do lote por vendedor'
);
reset role;
select pg_temp.as_user('');

select is(
  (select count(*)::integer from gestor.commission_entries
   where organization_id = '12100000-0000-4000-8000-0000000000a1' and status = 'PAID'),
  7,
  'comissões do lote ficam pagas'
);
select is(
  (select row(b.payment_reference, b.paid_by, b.approved_by)::text from gestor.commission_payout_batches b
   where b.id = (pg_temp.r('b1')->>'batchId')::uuid),
  row('PIX-FICTICIO-001', '12100000-0000-4000-8000-0000000000c2'::uuid, '12100000-0000-4000-8000-0000000000c2'::uuid)::text,
  'lote guarda a referência, quem aprovou e quem marcou como pago'
);
select is(
  (select string_agg(metadata->>'action', ',' order by id) from gestor.audit_logs
   where source = 'COMMISSION' and table_name = 'commission_payout_batches'
     and record_id = pg_temp.r('b1')->>'batchId'),
  'CREATE_BATCH,APPROVE_BATCH,MARK_BATCH_PAID',
  'auditoria de cada passo do fechamento, com quem fez'
);
select ok(
  (select bool_and(actor_profile_id = '12100000-0000-4000-8000-0000000000c2') from gestor.audit_logs
   where source = 'COMMISSION' and record_id = pg_temp.r('b1')->>'batchId'),
  'auditoria registra o financeiro como autor'
);

set local role authenticated;
select pg_temp.as_user('12100000-0000-4000-8000-0000000000c1');
select is(
  (select string_agg(r->>'sellerName' || '=' || (r->>'netCents'), ',')
   from jsonb_array_elements(gestor.commission_seller_report(jsonb_build_object(
     'tenantSlug', 'pgtap-h30-luto', 'batchId', pg_temp.r('b1')->>'batchId'))->'sellers') r),
  'Vendedor H30=1100',
  'no relatório o vendedor vê só a própria linha'
);
select is(
  (select count(*)::integer from gestor.commission_entry_directory where batch_status = 'PAID'),
  3,
  'vendedor vê na lista que as comissões dele foram pagas'
);
select pg_temp.as_user('12100000-0000-4000-8000-0000000000c5');
select is(
  (select string_agg(r->>'sellerName' || '=' || (r->>'netCents'), ',' order by r->>'sellerName')
   from jsonb_array_elements(gestor.commission_seller_report(jsonb_build_object(
     'tenantSlug', 'pgtap-h30-luto', 'batchId', pg_temp.r('b1')->>'batchId'))->'sellers') r),
  'Supervisora H30=1000,Vendedor H30=1100',
  'no relatório a supervisora vê a própria linha e a da equipe'
);
reset role;
select pg_temp.as_user('');

-- ---------------------------------------------------------------------------
-- Regra pela tabela (tela), elegível depois de X dias, estorno no cancelamento
-- ---------------------------------------------------------------------------

set local role authenticated;
select pg_temp.as_user('12100000-0000-4000-8000-0000000000c1');
select throws_ok(
  $$select gestor.command_save_commission_plan_rule(jsonb_build_object('tenantSlug', 'pgtap-h30-luto',
    'productCode', 'TELEMEDICINE', 'type', 'FIXED', 'fixedCents', 2000, 'base', 'MONTHLY',
    'monthlyInstallmentsCount', 12, 'eligibilityDays', 7, 'effectiveFrom', pg_temp.today()::text))$$,
  '42501', null, 'vendedor não cadastra regra'
);
select pg_temp.as_user('12100000-0000-4000-8000-0000000000c2');
select throws_ok(
  $$select gestor.command_save_commission_plan_rule(jsonb_build_object('tenantSlug', 'pgtap-h30-luto',
    'productCode', 'TELEMEDICINE', 'type', 'FIXED', 'fixedCents', 2000, 'base', 'MONTHLY',
    'eligibilityDays', 7, 'effectiveFrom', pg_temp.today()::text))$$,
  '22023', null, 'regra sem o número de mensalidades é recusada'
);
select lives_ok(
  $$insert into t_result values ('rule', gestor.command_save_commission_plan_rule(jsonb_build_object(
    'tenantSlug', 'pgtap-h30-luto', 'productCode', 'TELEMEDICINE', 'type', 'FIXED', 'fixedCents', 2000,
    'base', 'MONTHLY', 'monthlyInstallmentsCount', 12, 'eligibilityDays', 7,
    'reversal', jsonb_build_object('onCancellationWithinDays', 30, 'onDelinquencyWithinDays', null),
    'effectiveFrom', pg_temp.today()::text)))$$,
  'financeiro cadastra a regra da telemedicina'
);
select is(pg_temp.r('rule') #>> '{config,source}', 'COMMISSION_RULE', 'regra da tabela em vigor');
select is(
  (gestor.command_save_commission_plan_rule(jsonb_build_object(
    'tenantSlug', 'pgtap-h30-luto', 'productCode', 'TELEMEDICINE', 'type', 'FIXED', 'fixedCents', 2000,
    'base', 'MONTHLY', 'monthlyInstallmentsCount', 12, 'eligibilityDays', 7,
    'reversal', jsonb_build_object('onCancellationWithinDays', 30),
    'effectiveFrom', pg_temp.today()::text)))->>'version',
  '2',
  'salvar de novo cria a versão 2'
);
reset role;
select pg_temp.as_user('');
select is(
  (select string_agg(version || ':' || status, ',' order by version) from gestor.commission_plan_rules
   where organization_id = '12100000-0000-4000-8000-0000000000a1' and product_code = 'TELEMEDICINE'),
  '1:RETIRED,2:ACTIVE',
  'versão anterior encerrada, nada apagado'
);

insert into t_result values ('f2', pg_temp.sell('12100000-0000-4000-8000-0000000001f2', 'TELEMEDICINE_ONLY',
  pg_temp.item('TELEMEDICINE', '12100000-0000-4000-8000-0000000000b2'), '12100000-0000-4000-8000-000000000051', 'pgtap-h30-f2'));
select pg_temp.sign(pg_temp.contract('f2'));
select pg_temp.pay('f2', 'TELEMEDICINE_MONTHLY', 1, 'pgtap-h30-f2-m1', now());
select is(pg_temp.entries('f2'), 'SELLER:MONTHLY:1:2000:AWAITING_ELIGIBILITY',
  'regra da tabela: R$ 20,00 por mensalidade, aguardando 7 dias; sem supervisor na regra');
select is(
  (gestor_private.make_commissions_eligible('12100000-0000-4000-8000-0000000000a1', now() + interval '8 days'))->>'eligible',
  '1',
  'rotina libera a comissão depois dos dias da regra'
);
select is(pg_temp.entries('f2'), 'SELLER:MONTHLY:1:2000:ELIGIBLE', 'comissão elegível');

update gestor.subscriptions set status = 'CANCELLED', cancelled_at = now(), cancellation_reason = 'CUSTOMER_REQUEST'
where id = pg_temp.sub('f2');
select is(pg_temp.entries('f2'), 'SELLER:MONTHLY:1:2000:REVERSED', 'cancelado em até 30 dias: comissão estornada');
select is(
  (select reason || ':' || reversed_entries || ':' || clawback_entries from gestor.commission_item_reversals
   where order_item_id = pg_temp.item_id('f2')),
  'CANCELLED_WITHIN_DAYS:1:0',
  'estorno registrado no item'
);
select is((gestor_private.commission_sync_subscription(pg_temp.sub('f2')))->>'reason', 'ITEM_REVERSED',
  'item estornado não gera comissão nova');

-- ---------------------------------------------------------------------------
-- Atraso dentro do prazo depois do pagamento: desconto no próximo lote
-- ---------------------------------------------------------------------------

update gestor.receivable_obligations set status = 'OPEN'
where id = pg_temp.obligation('f1', 'FUNERAL_MAINTENANCE', 2);
insert into t_result values ('late', gestor_private.commission_apply_reversals(
  '12100000-0000-4000-8000-0000000000a1',
  (select ro.due_date + coalesce(ba.grace_days, 0) + 1
   from gestor.receivable_obligations ro join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
   where ro.id = pg_temp.obligation('f1', 'FUNERAL_MAINTENANCE', 2))
));
select is((pg_temp.r('late')->>'delinquent')::integer >= 1, true, 'rotina encontra a família um em atraso');
select is(
  (select reason || ':' || reversed_entries || ':' || clawback_entries from gestor.commission_item_reversals
   where order_item_id = pg_temp.item_id('f1')),
  'DELINQUENT_WITHIN_DAYS:0:5',
  'comissões já pagas viram desconto (linha negativa)'
);
select is(
  (select string_agg(ce.beneficiary_role || ':' || ce.amount_cents || ':' || ce.status, ',' order by ce.beneficiary_role, ce.amount_cents)
   from gestor.commission_entries ce where ce.order_item_id = pg_temp.item_id('f1') and ce.amount_cents < 0),
  'SELLER:-500:ELIGIBLE,SELLER:-500:ELIGIBLE,SELLER:-100:ELIGIBLE,SUPERVISOR:-500:ELIGIBLE,SUPERVISOR:-500:ELIGIBLE',
  'descontos do vendedor e da supervisora'
);
select is(
  (select count(*)::integer from gestor.commission_entries
   where order_item_id = pg_temp.item_id('f1') and amount_cents > 0 and status = 'PAID' and reversed_at is not null),
  5,
  'a comissão paga continua registrada como paga, marcada como estornada'
);

set local role authenticated;
select pg_temp.as_user('12100000-0000-4000-8000-0000000000c2');
select lives_ok(
  $$insert into t_result values ('b2', gestor.command_create_commission_batch(jsonb_build_object(
    'tenantSlug', 'pgtap-h30-luto', 'periodStart', pg_temp.today()::text, 'periodEnd', pg_temp.today()::text)))$$,
  'lote seguinte com os descontos'
);
select is((pg_temp.r('b2')->>'entryCount') || ':' || (pg_temp.r('b2')->>'totalCents'), '5:-2100',
  'lote dos descontos soma -R$ 21,00');
select is(
  (select string_agg(r->>'sellerName' || '=' || (r->>'clawbackCents'), ',' order by r->>'sellerName')
   from jsonb_array_elements(gestor.commission_seller_report(jsonb_build_object(
     'tenantSlug', 'pgtap-h30-luto', 'batchId', pg_temp.r('b2')->>'batchId'))->'sellers') r),
  'Supervisora H30=-1000,Vendedor H30=-1100',
  'relatório mostra o desconto de cada um'
);
select throws_ok(
  $$select gestor.command_cancel_commission_batch(jsonb_build_object('batchId', pg_temp.r('b2')->>'batchId'))$$,
  '22023', null, 'cancelar exige motivo'
);
select is(
  gestor.command_cancel_commission_batch(jsonb_build_object('batchId', pg_temp.r('b2')->>'batchId',
    'reason', 'Conferência do período'))->>'status',
  'CANCELLED',
  'financeiro cancela o lote em rascunho'
);
select is(
  (gestor.command_create_commission_batch(jsonb_build_object(
    'tenantSlug', 'pgtap-h30-luto', 'periodStart', pg_temp.today()::text, 'periodEnd', pg_temp.today()::text)))->>'entryCount',
  '5',
  'depois do cancelamento as comissões entram em outro lote'
);
reset role;
select pg_temp.as_user('');
select is(
  (select count(*)::integer from gestor.commission_payout_items i
   where i.batch_id = (pg_temp.r('b2')->>'batchId')::uuid and i.released_at is not null),
  5,
  'itens do lote cancelado ficam guardados (liberados, não apagados)'
);

-- ---------------------------------------------------------------------------
-- Celomar (veículos) não usa e não muda
-- ---------------------------------------------------------------------------

set local role authenticated;
select pg_temp.as_user('12100000-0000-4000-8000-0000000000c4');
select is(gestor.commission_context('{"tenantSlug":"pgtap-h30-veiculos"}'::jsonb)->>'planTenant', 'false',
  'empresa de veículos: sem comissão de planos');
select throws_ok(
  $$select gestor.command_create_commission_batch(jsonb_build_object('tenantSlug', 'pgtap-h30-veiculos',
    'periodStart', (pg_temp.today() - 30)::text, 'periodEnd', pg_temp.today()::text))$$,
  '42501', null, 'empresa de veículos não fecha lote de comissão de planos'
);
select throws_ok(
  $$select gestor.commission_context('{"tenantSlug":"pgtap-h30-luto"}'::jsonb)$$,
  'P0002', null, 'dono do Celomar não enxerga a empresa de planos'
);
select is((select count(*)::integer from gestor.commission_entries), 0, 'dono do Celomar não vê comissão da Luto');
reset role;
select pg_temp.as_user('');
select is(
  gestor_private.make_commissions_eligible('12100000-0000-4000-8000-0000000000a3', now()),
  '{"eligible": 0}'::jsonb,
  'rotina de comissão no Celomar faz só o de antes'
);

select * from finish();
rollback;
