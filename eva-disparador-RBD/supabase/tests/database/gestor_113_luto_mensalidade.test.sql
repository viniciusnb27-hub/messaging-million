-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/113_luto_mensalidade.test.sql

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
select plan(46);

-- Frente G15 / L15: mensalidade do plano no motor universal de cobrança
-- (migration 202610200010). Acordo da assinatura assinada, cronogramas
-- separados para adesão e manutenção, abertura do mês, data de São Paulo no
-- catálogo modelo, gateway da empresa na cobrança antiga e isolamento da
-- empresa de veículos. Todos os dados são fictícios.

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

-- ---------------------------------------------------------------------------
-- Catálogo modelo: data de São Paulo (fuso da empresa), chaves e rotinas
-- ---------------------------------------------------------------------------

-- Duas empresas em fusos 26 horas distantes: com current_date (UTC) as datas
-- seriam iguais; com o dia da empresa, nunca são.
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('15000000-0000-4000-8000-0000000000a5', 'Fuso Leste G15', 'Fuso Leste', 'pgtap-g15-leste', 'Etc/GMT-14'),
  ('15000000-0000-4000-8000-0000000000a6', 'Fuso Oeste G15', 'Fuso Oeste', 'pgtap-g15-oeste', 'Etc/GMT+12');
select gestor_private.apply_funeral_telemedicine_template('15000000-0000-4000-8000-0000000000a5');
select gestor_private.apply_funeral_telemedicine_template('15000000-0000-4000-8000-0000000000a6');

select is(
  (select string_agg(distinct (o.effective_from = gestor_private.organization_today(o.organization_id))::text, ',')
   from gestor.offers o where o.organization_id in ('15000000-0000-4000-8000-0000000000a5', '15000000-0000-4000-8000-0000000000a6')),
  'true',
  'ofertas começam no dia da empresa, não no dia UTC do servidor'
);
select isnt(
  (select effective_from from gestor.offers where organization_id = '15000000-0000-4000-8000-0000000000a5' and code = 'COMBO'),
  (select effective_from from gestor.offers where organization_id = '15000000-0000-4000-8000-0000000000a6' and code = 'COMBO'),
  'empresas em fusos diferentes têm datas de início diferentes'
);
select is(
  (select count(*)::integer from gestor.pricing_rules pr
   where pr.organization_id = '15000000-0000-4000-8000-0000000000a5'
     and pr.effective_from = gestor_private.organization_today(pr.organization_id)),
  2,
  'preços começam no dia da empresa'
);

-- Oferta gravada "amanhã" (como acontecia em UTC à noite) volta para hoje.
update gestor.offers set effective_from = pg_temp.today() + 1
where organization_id = '15000000-0000-4000-8000-0000000000a1';
select gestor_private.apply_funeral_telemedicine_template('15000000-0000-4000-8000-0000000000a1');
select is(
  (select count(*)::integer from gestor.offers
   where organization_id = '15000000-0000-4000-8000-0000000000a1' and effective_from = pg_temp.today()),
  3,
  'reaplicar o modelo corrige a data de início gravada à frente'
);
select is(
  (select count(*)::integer from gestor.system_switches
   where organization_id = '15000000-0000-4000-8000-0000000000a1' and not enabled),
  10,
  'empresa de planos ganha as 10 chaves liga/desliga, todas desligadas'
);
select ok(
  exists (select 1 from gestor.scheduled_jobs
          where organization_id = '15000000-0000-4000-8000-0000000000a1' and job_type = 'GENERATE_INVOICES'),
  'empresa de planos ganha as rotinas padrão'
);

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------

select has_column('gestor', 'billing_components', 'billing_schedule_id', 'componente aponta para o cronograma');
select ok((select relrowsecurity from pg_class where oid = 'gestor.plan_billing_rules'::regclass), 'RLS em plan_billing_rules');
select is_definer('gestor_private', 'ensure_subscription_billing_agreement', array['uuid'], 'acordo da assinatura é SECURITY DEFINER');
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef and (n.nspname, p.proname) in (
     ('gestor_private', 'generate_billing_obligations'), ('gestor_private', 'ensure_subscription_billing_agreement'),
     ('gestor_private', 'open_plan_obligations'), ('gestor_private', 'plan_generate_invoices'), ('gestor_private', 'plan_rules'),
     ('gestor', 'command_create_billing'), ('gestor_private', 'apply_funeral_telemedicine_template'))
     and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
              or coalesce(p.proconfig, array[]::text[]) @> array['search_path='])),
  0,
  'funções SECURITY DEFINER com search_path vazio'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.ensure_subscription_billing_agreement(uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.plan_generate_invoices(uuid,date)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.generate_billing_obligations(uuid,date)', 'execute'),
  'gerador e acordo só para o servidor'
);
select ok(
  not has_table_privilege('authenticated', 'gestor.plan_billing_rules', 'INSERT')
  and not has_table_privilege('anon', 'gestor.plan_billing_rules', 'SELECT'),
  'regras do plano: tela só lê; visitante não lê'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_create_billing(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.command_create_billing(jsonb)', 'execute'),
  'cobrança antiga mantém as permissões da 202610170005'
);

-- Leitura do planRules: pendente vale como não configurado.
select is(gestor_private.plan_rule_int('{"a":{"b":"PENDENTE_CLIENTE"}}'::jsonb, array['a','b']), null::integer, 'PENDENTE_CLIENTE vale null');
select is(gestor_private.plan_rule_int('{"a":{"b":15}}'::jsonb, array['a','b']), 15, 'número inteiro é lido');
select is(gestor_private.plan_rule_text('{"a":"EXEMPLO_ILUSTRATIVO"}'::jsonb, array['a']), null::text, 'marcador de exemplo vale null');

-- ---------------------------------------------------------------------------
-- Venda e assinatura: acordo e primeiras mensalidades
-- ---------------------------------------------------------------------------

insert into t_result values ('combo', pg_temp.sell(
  '15000000-0000-4000-8000-0000000001f1', 'COMBO',
  jsonb_build_array(
    pg_temp.item('FUNERAL', jsonb_build_array(
      jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b1'),
      jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b2'))),
    pg_temp.item('TELEMEDICINE', jsonb_build_array(
      jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b1'),
      jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b2')))
  ),
  least(extract(day from pg_temp.today())::integer, 28),
  'pgtap-g15-venda-0001'));
insert into t_result values ('day', to_jsonb(least(extract(day from pg_temp.today())::integer, 28)));
insert into t_result values ('first_due', to_jsonb(case
  when gestor_private.plan_due_date(pg_temp.today(), (select (v #>> '{}')::integer from t_result where k = 'day'), 0) >= pg_temp.today()
    then gestor_private.plan_due_date(pg_temp.today(), (select (v #>> '{}')::integer from t_result where k = 'day'), 0)
  else gestor_private.plan_due_date(pg_temp.today(), (select (v #>> '{}')::integer from t_result where k = 'day'), 1)
end));
create function pg_temp.r(p_key text) returns jsonb language sql as $$ select v from t_result where k = p_key $$;
create function pg_temp.funeral() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'FUNERAL') $$;
create function pg_temp.tele() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'TELEMEDICINE') $$;

select is(
  (select count(*)::integer from gestor.billing_agreements
   where subscription_id in (pg_temp.funeral(), pg_temp.tele())),
  0,
  'venda ainda sem assinatura não gera mensalidade'
);

select lives_ok($$select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'FUNERAL'))$$, 'contrato funeral assinado');
select lives_ok($$select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'TELEMEDICINE'))$$, 'contrato da telemedicina assinado');

select is(
  (select string_agg(s.status, ',' order by s.product_code) from gestor.subscriptions s
   where s.id in (pg_temp.funeral(), pg_temp.tele())),
  'PENDING_PAYMENT,PENDING_PAYMENT',
  'assinaturas aguardam o 1º pagamento'
);
select is(
  (select row(ba.source_kind, ba.status, ba.agreement_kind, ba.due_day, ba.first_due_date)::text
   from gestor.billing_agreements ba where ba.subscription_id = pg_temp.funeral()),
  row('SUBSCRIPTION', 'ACTIVE', 'HYBRID', (pg_temp.r('day') #>> '{}')::integer, (pg_temp.r('first_due') #>> '{}')::date)::text,
  'assinatura assinada ganha acordo SUBSCRIPTION no dia de vencimento escolhido na venda'
);
select ok(
  (select ba.customer_account_id is not null and ba.household_id = '15000000-0000-4000-8000-0000000001f1'
   from gestor.billing_agreements ba where ba.subscription_id = pg_temp.funeral()),
  'acordo ligado à família e à conta do cliente (segunda via)'
);
select is(
  (select string_agg(s.code || ':' || s.frequency || ':' || coalesce(s.installment_count::text, '-'), ',' order by s.code)
   from gestor.billing_agreement_schedules s where s.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())),
  'ADESAO_FUNERAL_ADHESION:MONTHLY:10,MENSAL:MONTHLY:-',
  'adesão parcelada e manutenção mensal em cronogramas separados'
);
select is(
  (select count(*)::integer from gestor.billing_components c
   join gestor.billing_agreement_schedules s on s.id = c.billing_schedule_id
   where c.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())),
  2,
  'cada componente aponta para o próprio cronograma'
);
select is(
  (select count(*)::integer from gestor.receivable_obligations ro
   join gestor.billing_components c on c.id = ro.billing_component_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())
     and ro.billing_schedule_id is distinct from c.billing_schedule_id),
  0,
  'gerador não mistura adesão e manutenção (cada mensalidade no cronograma do componente)'
);
select is(
  (select string_agg(ro.description || '=' || ro.original_amount_cents, ' | ' order by c.code)
   from gestor.receivable_obligations ro
   join gestor.billing_components c on c.id = ro.billing_component_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())
     and ro.due_date = (pg_temp.r('first_due') #>> '{}')::date),
  'Adesão funerária — parcela 1 de 10=10000 | Manutenção mensal=1000',
  '1º vencimento: 1ª parcela da adesão e a manutenção, com os valores da venda'
);
select is(
  (select ro.status from gestor.receivable_obligations ro
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())
     and ro.due_date = (pg_temp.r('first_due') #>> '{}')::date limit 1),
  'OPEN',
  'a mensalidade do 1º vencimento nasce aberta'
);
select ok(
  (select bool_and(ro.status = 'PLANNED') from gestor.receivable_obligations ro
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())
     and ro.due_date > (date_trunc('month', greatest(pg_temp.today(), (pg_temp.r('first_due') #>> '{}')::date)) + interval '1 month - 1 day')::date),
  'mensalidades dos meses seguintes nascem PLANNED'
);
select is(
  (select ro.original_amount_cents from gestor.receivable_obligations ro
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.tele())
     and ro.due_date = (pg_temp.r('first_due') #>> '{}')::date),
  7980::bigint,
  'telemedicina ganha o próprio acordo, com a mensalidade da venda'
);

-- Abertura do mês (PLANNED → OPEN) pelo GENERATE_INVOICES.
select is(
  gestor_private.open_plan_obligations('15000000-0000-4000-8000-0000000000a1',
    ((pg_temp.r('first_due') #>> '{}')::date + interval '1 month')::date, null) > 0,
  true,
  'no mês seguinte a rotina abre a mensalidade do mês'
);
select is(
  (select ro.status from gestor.receivable_obligations ro
   join gestor.billing_components c on c.id = ro.billing_component_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral())
     and c.code = 'FUNERAL_MAINTENANCE' and ro.sequence = 2),
  'OPEN',
  'manutenção do 2º mês aberta'
);

-- GENERATE_INVOICES pela rotina compartilhada.
select ok(
  (gestor_private.run_safe_job_handler((select id from gestor.scheduled_jobs
     where organization_id = '15000000-0000-4000-8000-0000000000a1' and job_type = 'GENERATE_INVOICES'))) ? 'plans',
  'GENERATE_INVOICES roda também a mensalidade dos planos'
);
select is(
  (gestor_private.plan_generate_invoices('15000000-0000-4000-8000-0000000000a1', pg_temp.today())->>'generated')::integer,
  0,
  'rodar de novo no mesmo dia não duplica mensalidade'
);
select is(
  (gestor_private.plan_generate_invoices('15000000-0000-4000-8000-0000000000a1', pg_temp.today() + 400)->>'generated')::integer > 0,
  true,
  'mais à frente a rotina gera os meses seguintes'
);
select is(
  (select count(*)::integer from gestor.receivable_obligations ro
   join gestor.billing_components c on c.id = ro.billing_component_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral()) and c.code = 'FUNERAL_ADHESION'),
  10,
  'adesão para em 10 parcelas'
);
select is(
  (select s.status from gestor.billing_agreement_schedules s
   where s.billing_agreement_id = pg_temp.agreement(pg_temp.funeral()) and s.code = 'ADESAO_FUNERAL_ADHESION'),
  'COMPLETED',
  'cronograma da adesão termina depois da última parcela'
);
select is(
  (select sum(ro.original_amount_cents)::bigint from gestor.receivable_obligations ro
   join gestor.billing_components c on c.id = ro.billing_component_id
   where ro.billing_agreement_id = pg_temp.agreement(pg_temp.funeral()) and c.code = 'FUNERAL_ADHESION'),
  100000::bigint,
  'soma das parcelas é o total da adesão'
);

-- Resto de centavos na última parcela.
insert into gestor.billing_agreements (id, organization_id, number, agreement_kind, source_kind, household_id,
  status, starts_at, first_due_date)
values ('15000000-0000-4000-8000-000000000b01', '15000000-0000-4000-8000-0000000000a1', 'PGTAP-RESTO',
  'FIXED_INSTALLMENTS', 'MANUAL', '15000000-0000-4000-8000-0000000001f2', 'ACTIVE', '2026-01-01', '2026-01-10');
insert into gestor.billing_agreement_schedules (id, organization_id, billing_agreement_id, code, frequency,
  first_due_date, installment_count, status)
values ('15000000-0000-4000-8000-000000000b02', '15000000-0000-4000-8000-0000000000a1',
  '15000000-0000-4000-8000-000000000b01', 'ADESAO', 'MONTHLY', '2026-01-10', 3, 'ACTIVE');
insert into gestor.billing_components (organization_id, billing_agreement_id, billing_schedule_id, code,
  component_kind, label, calculation_mode, amount_cents, frequency, configuration)
values ('15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-000000000b01',
  '15000000-0000-4000-8000-000000000b02', 'ADESAO', 'INSTALLMENT', 'Adesão', 'FIXED', 3333, 'MONTHLY',
  '{"totalAmountCents": 10000, "installments": 3}'::jsonb);
select gestor_private.generate_billing_obligations('15000000-0000-4000-8000-000000000b02', '2026-12-31');
select is(
  (select string_agg(original_amount_cents::text, ',' order by sequence) from gestor.receivable_obligations
   where billing_schedule_id = '15000000-0000-4000-8000-000000000b02'),
  '3333,3333,3334',
  'resto dos centavos vai na última parcela'
);

-- Acordo antigo do Flow (componente sem cronograma): regra antiga mantida.
insert into gestor.billing_agreements (id, organization_id, number, agreement_kind, source_kind, household_id,
  status, starts_at, first_due_date)
values ('15000000-0000-4000-8000-000000000c01', '15000000-0000-4000-8000-0000000000a1', 'PGTAP-FLOW',
  'RECURRING', 'MANUAL', '15000000-0000-4000-8000-0000000001f2', 'ACTIVE', '2026-01-01', '2026-01-05');
insert into gestor.billing_agreement_schedules (id, organization_id, billing_agreement_id, code, frequency,
  first_due_date, installment_count, status)
values ('15000000-0000-4000-8000-000000000c02', '15000000-0000-4000-8000-0000000000a1',
  '15000000-0000-4000-8000-000000000c01', 'MENSAL', 'MONTHLY', '2026-01-05', 2, 'ACTIVE');
insert into gestor.billing_components (organization_id, billing_agreement_id, code, component_kind, label,
  calculation_mode, amount_cents, frequency)
values ('15000000-0000-4000-8000-0000000000a1', '15000000-0000-4000-8000-000000000c01', 'ALUGUEL',
  'RECURRING_FEE', 'Aluguel', 'FIXED', 5000, 'MONTHLY');
select is(
  (gestor_private.generate_billing_obligations('15000000-0000-4000-8000-000000000c02', '2026-12-31')->>'generated')::integer,
  2,
  'acordo sem componente ligado gera pela frequência, como antes'
);

-- ---------------------------------------------------------------------------
-- Sem cobrança em dobro e gateway da empresa
-- ---------------------------------------------------------------------------

select throws_like(
  format($$select gestor.command_create_billing(jsonb_build_object(
    'organizationId', '15000000-0000-4000-8000-0000000000a1', 'orderId', %L,
    'householdId', '15000000-0000-4000-8000-0000000001f1', 'idempotencyKey', 'pgtap' || '-g15-cob-0001',
    'method', 'PIX', 'dueDate', current_date,
    'quote', jsonb_build_object('grandFirstCycleCents', '18980', 'discountTotalCents', '0', 'lines', '[]'::jsonb)))$$,
    pg_temp.r('combo')->>'id'),
  '%already billed by the universal billing engine%',
  'cobrança antiga recusada quando o pedido já está no motor universal'
);

-- Venda nova da família 2, sem assinatura: cobrança antiga usa o gateway da empresa.
insert into t_result values ('f2', pg_temp.sell(
  '15000000-0000-4000-8000-0000000001f2', 'FUNERAL_ONLY',
  jsonb_build_array(pg_temp.item('FUNERAL', jsonb_build_array(
    jsonb_build_object('personId', '15000000-0000-4000-8000-0000000000b6')))),
  10, 'pgtap-g15-venda-0002'));
insert into gestor.organization_payment_settings (organization_id, gateway)
values ('15000000-0000-4000-8000-0000000000a1', 'ASAAS')
on conflict (organization_id) do update set gateway = 'ASAAS';
insert into t_result values ('f2_billing', gestor.command_create_billing(jsonb_build_object(
  'organizationId', '15000000-0000-4000-8000-0000000000a1', 'orderId', pg_temp.r('f2')->>'id',
  'householdId', '15000000-0000-4000-8000-0000000001f2', 'idempotencyKey', 'pgtap' || '-g15-cob-0002',
  'method', 'PIX', 'dueDate', current_date,
  'quote', jsonb_build_object('grandFirstCycleCents', '11000', 'discountTotalCents', '0', 'lines', '[]'::jsonb))));
select is(
  (select provider from gestor.charges where id = (pg_temp.r('f2_billing')->>'chargeId')::uuid),
  'ASAAS',
  'cobrança funerária grava o gateway da empresa, não MANUAL fixo'
);
select lives_ok($$select pg_temp.sign(pg_temp.contract(pg_temp.r('f2'), 'FUNERAL'))$$, 'contrato da família 2 assinado');
select is(
  (select count(*)::integer from gestor.billing_agreements where subscription_id = pg_temp.sub(pg_temp.r('f2'), 'FUNERAL')),
  0,
  'pedido com a 1ª cobrança antiga não ganha acordo universal (sem cobrar em dobro)'
);
select is(
  gestor_private.ensure_subscription_billing_agreement(pg_temp.sub(pg_temp.r('f2'), 'FUNERAL'))->>'skipped',
  'LEGACY_BILLING',
  'motivo registrado: cobrança antiga'
);

-- Empresa de veículos (Celomar) fica de fora.
select is(
  gestor_private.plan_generate_invoices('15000000-0000-4000-8000-0000000000a3', null)->>'skipped',
  'NOT_PLAN_TENANT',
  'empresa de veículos não roda a mensalidade de planos'
);
select is(
  (select count(*)::integer from gestor.system_switches where organization_id = '15000000-0000-4000-8000-0000000000a3'),
  0,
  'empresa de veículos não ganha chaves de planos'
);

select * from finish();
rollback;
