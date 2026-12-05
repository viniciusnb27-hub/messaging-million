-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/122_luto_regua.test.sql
begin;
select plan(49);

-- Frente H31 / L31: régua de cobrança das mensalidades do plano (migration
-- 202610200240). Passos e textos do planRules (pendentes = nada sai), aprovação
-- do dono, mensalidade agrupada por família e vencimento, horário comercial,
-- opt-in do WhatsApp e pedido de não receber, parada quando a mensalidade é
-- paga, tarefa e revisão manual, portão do envio, textos sem "parcela",
-- "veículo" ou "aluguel" e isolamento do Celomar (veículos). Tudo fictício.

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS). Tudo fictício.
-- Empresa A: planos (módulos funeral_assistance e telemedicine).
-- Empresa C: veículos (como o Celomar), sem módulo de planos.
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('31000000-0000-4000-8000-0000000000a1', 'Funerária Teste H31 Ltda', 'Funerária H31', 'pgtap-h31-luto', 'America/Sao_Paulo'),
  ('31000000-0000-4000-8000-0000000000a3', 'Veículos Teste H31 Ltda', 'Veículos H31', 'pgtap-h31-veiculos', 'America/Sao_Paulo');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('31000000-0000-4000-8000-0000000000f1', '31000000-0000-4000-8000-0000000000a1', 'pgtap-h31-luto', 'ACTIVE'),
  ('31000000-0000-4000-8000-0000000000f3', '31000000-0000-4000-8000-0000000000a3', 'pgtap-h31-veiculos', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('31000000-0000-4000-8000-0000000000f1', '31000000-0000-4000-8000-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('31000000-0000-4000-8000-0000000000f1', '31000000-0000-4000-8000-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('31000000-0000-4000-8000-0000000000f3', '31000000-0000-4000-8000-0000000000a3', 'vehicle_sales', 'OVERRIDE');

select gestor_private.apply_default_tenant_roles('31000000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('31000000-0000-4000-8000-0000000000a3');
select gestor_private.apply_funeral_telemedicine_template('31000000-0000-4000-8000-0000000000a1');

-- Carência fictícia só para o teste (os dias reais dependem do cliente).
update gestor.product_versions pv set waiting_period_days = 90
from gestor.products p
where p.id = pv.product_id and p.organization_id = '31000000-0000-4000-8000-0000000000a1' and p.code = 'FUNERAL';
update gestor.product_version_benefits pvb set waiting_period_days = 180
from gestor.product_versions pv, gestor.products p, gestor.benefits b
where pvb.product_version_id = pv.id and p.id = pv.product_id and b.id = pvb.benefit_id
  and p.organization_id = '31000000-0000-4000-8000-0000000000a1' and p.code = 'FUNERAL' and b.code = 'CREMATION';

insert into auth.users (id, email) values
  ('31000000-0000-4000-8000-0000000000c1', 'vendedora.h31@example.test'),
  ('31000000-0000-4000-8000-0000000000c2', 'financeiro.h31@example.test'),
  ('31000000-0000-4000-8000-0000000000c3', 'dono.h31@example.test'),
  ('31000000-0000-4000-8000-0000000000c4', 'dono.veiculos.h31@example.test');
insert into gestor.profiles (id, full_name) values
  ('31000000-0000-4000-8000-0000000000c1', 'Vendedora H31'),
  ('31000000-0000-4000-8000-0000000000c2', 'Financeiro H31'),
  ('31000000-0000-4000-8000-0000000000c3', 'Dono H31'),
  ('31000000-0000-4000-8000-0000000000c4', 'Dono Veículos H31')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('31000000-0000-4000-8000-0000000000e1', '31000000-0000-4000-8000-0000000000a1', '31000000-0000-4000-8000-0000000000c1'),
  ('31000000-0000-4000-8000-0000000000e2', '31000000-0000-4000-8000-0000000000a1', '31000000-0000-4000-8000-0000000000c2'),
  ('31000000-0000-4000-8000-0000000000e3', '31000000-0000-4000-8000-0000000000a1', '31000000-0000-4000-8000-0000000000c3'),
  ('31000000-0000-4000-8000-0000000000e4', '31000000-0000-4000-8000-0000000000a3', '31000000-0000-4000-8000-0000000000c4')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('31000000-0000-4000-8000-0000000000e1'::uuid, '31000000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('31000000-0000-4000-8000-0000000000e2'::uuid, '31000000-0000-4000-8000-0000000000a1'::uuid, 'FINANCE'),
  ('31000000-0000-4000-8000-0000000000e3'::uuid, '31000000-0000-4000-8000-0000000000a1'::uuid, 'OWNER'),
  ('31000000-0000-4000-8000-0000000000e4'::uuid, '31000000-0000-4000-8000-0000000000a3'::uuid, 'OWNER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

insert into gestor.people (id, organization_id, full_name, status) values
  ('31000000-0000-4000-8000-0000000000b1', '31000000-0000-4000-8000-0000000000a1', 'Titular H31', 'ACTIVE'),
  ('31000000-0000-4000-8000-0000000000b2', '31000000-0000-4000-8000-0000000000a1', 'Dependente H31', 'ACTIVE'),
  ('31000000-0000-4000-8000-0000000000b5', '31000000-0000-4000-8000-0000000000a1', 'Vendedora H31', 'ACTIVE'),
  ('31000000-0000-4000-8000-0000000000b6', '31000000-0000-4000-8000-0000000000a1', 'Titular Dois H31', 'ACTIVE');
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('31000000-0000-4000-8000-0000000001f1', '31000000-0000-4000-8000-0000000000a1', 'Família H31', '31000000-0000-4000-8000-0000000000b1'),
  ('31000000-0000-4000-8000-0000000001f2', '31000000-0000-4000-8000-0000000000a1', 'Família Dois H31', '31000000-0000-4000-8000-0000000000b6');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('31000000-0000-4000-8000-0000000001f1', '31000000-0000-4000-8000-0000000000b1', 'TITULAR', true),
  ('31000000-0000-4000-8000-0000000001f1', '31000000-0000-4000-8000-0000000000b2', 'FILHO', false),
  ('31000000-0000-4000-8000-0000000001f2', '31000000-0000-4000-8000-0000000000b6', 'TITULAR', true);

insert into gestor.employees (id, organization_id, membership_id, person_id) values
  ('31000000-0000-4000-8000-0000000000d1', '31000000-0000-4000-8000-0000000000a1', '31000000-0000-4000-8000-0000000000e1', '31000000-0000-4000-8000-0000000000b5');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status) values
  ('31000000-0000-4000-8000-000000000051', '31000000-0000-4000-8000-0000000000a1', '31000000-0000-4000-8000-0000000000d1', 'PGTAP-H31', 'ACTIVE');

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
  where p.organization_id = '31000000-0000-4000-8000-0000000000a1' and p.code = p_code
$$;

create function pg_temp.sell(p_household uuid, p_offer text, p_items jsonb, p_day integer, p_key text)
returns jsonb language sql as $$
  select gestor.command_create_order(jsonb_build_object(
    'organizationId', '31000000-0000-4000-8000-0000000000a1',
    'actorProfileId', '31000000-0000-4000-8000-0000000000c1',
    'householdId', p_household,
    'offerId', (select o.id from gestor.offers o
                where o.organization_id = '31000000-0000-4000-8000-0000000000a1' and o.code = p_offer),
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
  values ('31000000-0000-4000-8000-0000000000a1', p_contract, 'PAPER', 'pgtap-env-' || p_contract::text,
          'pgtap-env-' || p_contract::text, 'SENT');
  return gestor.command_mark_contract_signed(jsonb_build_object(
    'organizationId', '31000000-0000-4000-8000-0000000000a1',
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
  select gestor_private.organization_today('31000000-0000-4000-8000-0000000000a1')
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
    'organizationId', '31000000-0000-4000-8000-0000000000a1',
    'receivableObligationId', p_obligation,
    'amountCents', (select greatest(original_amount_cents - paid_amount_cents, 0) from gestor.receivable_obligations where id = p_obligation)::text,
    'paymentMethod', 'PIX', 'channel', 'COUNTER',
    'actorProfileId', '31000000-0000-4000-8000-0000000000c2',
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
    and ba.household_id = '31000000-0000-4000-8000-0000000001f1'
    and ro.sequence = 2 and ro.status <> 'PAID'
$$;
create function pg_temp.status(p_sub uuid) returns text language sql as $$
  select status || coalesce(':' || suspension_reason, '') from gestor.subscriptions where id = p_sub
$$;


-- ---------------------------------------------------------------------------
-- Ajudantes da régua
-- ---------------------------------------------------------------------------

create function pg_temp.org() returns uuid language sql as $$ select '31000000-0000-4000-8000-0000000000a1'::uuid $$;
create function pg_temp.at(p_day date, p_hour integer, p_minute integer default 0) returns timestamptz language sql as $$
  select (p_day + make_time(p_hour, p_minute, 0)) at time zone 'America/Sao_Paulo'
$$;
create function pg_temp.run(p_now timestamptz) returns jsonb language sql as $$
  select gestor.command_run_collection_cadence(jsonb_build_object('organizationId', pg_temp.org(), 'now', p_now))
$$;
-- Leitura da tela como o servidor (a função exige membro ou service_role).
create function pg_temp.effective(p_org uuid) returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v := gestor.collection_cadence_effective(p_org);
  perform set_config('request.jwt.claims', '', true);
  return v;
end $$;
create function pg_temp.acct(p_household uuid) returns uuid language sql as $$
  select id from gestor.customer_accounts where household_id = p_household
$$;
create function pg_temp.fam1() returns uuid language sql as $$ select pg_temp.acct('31000000-0000-4000-8000-0000000001f1') $$;
create function pg_temp.fam2() returns uuid language sql as $$ select pg_temp.acct('31000000-0000-4000-8000-0000000001f2') $$;
-- Mensalidade nº p_sequence da família vencendo em p_due (todas as obrigações dela).
create function pg_temp.set_due(p_household uuid, p_sequence integer, p_due date) returns void language sql as $$
  update gestor.receivable_obligations ro
  set due_date = p_due, status = 'OPEN'
  from gestor.billing_agreements ba
  where ba.id = ro.billing_agreement_id and ba.household_id = p_household
    and ro.sequence = p_sequence and ro.status <> 'PAID'
$$;
create function pg_temp.dispatch(p_account uuid, p_step text) returns gestor.plan_collection_dispatches language sql as $$
  select * from gestor.plan_collection_dispatches where customer_account_id = p_account and step_code = p_step
  order by created_at desc limit 1
$$;
create function pg_temp.messages(p_account uuid, p_status text default null) returns integer language sql as $$
  select count(*)::integer from gestor.notification_messages
  where aggregate_type = 'CUSTOMER_ACCOUNT' and aggregate_id = p_account
    and metadata->>'source' = 'COLLECTION_CADENCE'
    and (p_status is null or status = p_status)
$$;
create function pg_temp.preference(p_account uuid, p_channel text, p_enabled boolean, p_consent text) returns jsonb
language plpgsql as $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v := gestor.command_set_plan_collection_preference(jsonb_build_object(
    'organizationId', pg_temp.org(), 'customerAccountId', p_account,
    'channel', p_channel, 'enabled', p_enabled, 'consentReference', p_consent));
  perform set_config('request.jwt.claims', '', true);
  return v;
end $$;

-- planRules como sai do config hoje: tudo pendente do cliente e sem aprovação.
create function pg_temp.pending_rules() returns jsonb language sql as $$
  select '{
    "collectionCadence": {
      "approvedByOwner": false,
      "steps": [
        {"code": "LEMBRETE_ANTES", "offsetDays": "PENDENTE_CLIENTE", "action": "NOTIFY", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_REMINDER_BEFORE_DUE", "enabled": false},
        {"code": "VENCE_HOJE", "offsetDays": "PENDENTE_CLIENTE", "action": "NOTIFY", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_DUE_TODAY", "enabled": false},
        {"code": "ATRASO_PRIMEIRO_AVISO", "offsetDays": "PENDENTE_CLIENTE", "action": "NOTIFY", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_OVERDUE_FIRST", "enabled": false},
        {"code": "ATRASO_COM_TAREFA", "offsetDays": "PENDENTE_CLIENTE", "action": "NOTIFY_AND_TASK", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_OVERDUE_FOLLOW_UP", "enabled": false},
        {"code": "REVISAO_MANUAL", "offsetDays": "PENDENTE_CLIENTE", "action": "MANUAL_REVIEW", "channels": [], "template": null, "enabled": false}
      ],
      "messages": {
        "PLAN_REMINDER_BEFORE_DUE": {"subject": "PENDENTE_CLIENTE", "whatsapp": "PENDENTE_CLIENTE", "email": "PENDENTE_CLIENTE"},
        "PLAN_DUE_TODAY": {"subject": "PENDENTE_CLIENTE", "whatsapp": "PENDENTE_CLIENTE", "email": "PENDENTE_CLIENTE"},
        "PLAN_OVERDUE_FIRST": {"subject": "PENDENTE_CLIENTE", "whatsapp": "PENDENTE_CLIENTE", "email": "PENDENTE_CLIENTE"},
        "PLAN_OVERDUE_FOLLOW_UP": {"subject": "PENDENTE_CLIENTE", "whatsapp": "PENDENTE_CLIENTE", "email": "PENDENTE_CLIENTE"}
      }
    }
  }'::jsonb
$$;

-- Respostas fictícias (formato do bloco example) e aprovação do dono.
create function pg_temp.answered_rules(p_approved boolean) returns jsonb language sql as $$
  select jsonb_build_object('collectionCadence', jsonb_build_object(
    'approvedByOwner', p_approved,
    'steps', '[
      {"code": "LEMBRETE_ANTES", "offsetDays": -3, "action": "NOTIFY", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_REMINDER_BEFORE_DUE", "enabled": true},
      {"code": "VENCE_HOJE", "offsetDays": 0, "action": "NOTIFY", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_DUE_TODAY", "enabled": true},
      {"code": "ATRASO_PRIMEIRO_AVISO", "offsetDays": 1, "action": "NOTIFY", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_OVERDUE_FIRST", "enabled": true},
      {"code": "ATRASO_COM_TAREFA", "offsetDays": 7, "action": "NOTIFY_AND_TASK", "channels": ["WHATSAPP", "EMAIL"], "template": "PLAN_OVERDUE_FOLLOW_UP", "enabled": true},
      {"code": "REVISAO_MANUAL", "offsetDays": 15, "action": "MANUAL_REVIEW", "channels": [], "template": null, "enabled": true}
    ]'::jsonb,
    'messages', '{
      "PLAN_REMINDER_BEFORE_DUE": {
        "subject": "Lembrete: mensalidade do plano vence em {{monthly.dueDate}}",
        "whatsapp": "Olá, {{customer.firstName}}! A mensalidade do {{plan.name}} da sua família com a {{organization.name}} vence em {{monthly.dueDate}}. Valor: {{amount.updated}}. Segunda via: {{links.secondCopy}}.",
        "email": "Olá, {{customer.firstName}}. A mensalidade do {{plan.name}} da sua família vence em {{monthly.dueDate}}. Valor: {{amount.updated}}. Segunda via: {{links.secondCopy}}."
      },
      "PLAN_DUE_TODAY": {
        "subject": "A mensalidade do plano vence hoje",
        "whatsapp": "Olá, {{customer.firstName}}! A mensalidade do {{plan.name}} da sua família vence hoje. Valor: {{amount.updated}}.",
        "email": "Olá, {{customer.firstName}}. A mensalidade do {{plan.name}} da sua família vence hoje. Valor: {{amount.updated}}."
      },
      "PLAN_OVERDUE_FIRST": {
        "subject": "Mensalidade do plano em aberto",
        "whatsapp": "Olá, {{customer.firstName}}. A mensalidade do {{plan.name}} venceu em {{monthly.dueDate}}. Valor atualizado: {{amount.updated}}.",
        "email": "Olá, {{customer.firstName}}. A mensalidade do {{plan.name}} venceu em {{monthly.dueDate}}. Valor atualizado: {{amount.updated}}."
      },
      "PLAN_OVERDUE_FOLLOW_UP": {
        "subject": "Mensalidade do plano em atraso há {{monthly.daysLate}} dias",
        "whatsapp": "Olá, {{customer.firstName}}. A mensalidade do {{plan.name}} da sua família está em atraso desde {{monthly.dueDate}}. Valor atualizado: {{amount.updated}}.",
        "email": "Olá, {{customer.firstName}}. A mensalidade do {{plan.name}} da sua família está em atraso desde {{monthly.dueDate}}. Valor atualizado: {{amount.updated}}."
      }
    }'::jsonb
  ))
$$;

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------

select has_table('gestor', 'plan_collection_dispatches', 'tabela de agendamento das mensalidades existe');
select ok((select relrowsecurity from pg_class where oid = 'gestor.plan_collection_dispatches'::regclass), 'RLS ativa no agendamento das mensalidades');
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor' and tablename = 'plan_collection_dispatches' and cmd <> 'SELECT'),
  0,
  'agendamento das mensalidades só é gravado pelos comandos'
);
select ok(
  not has_table_privilege('authenticated', 'gestor.plan_collection_dispatches', 'INSERT')
  and not has_table_privilege('anon', 'gestor.plan_collection_dispatches', 'SELECT'),
  'usuário logado não grava e visitante não lê o agendamento'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.prosecdef and (n.nspname, p.proname) in (
     ('gestor_private', 'collection_plan_only_tenant'), ('gestor_private', 'plan_collection_approved'), ('gestor_private', 'plan_collection_steps'),
     ('gestor_private', 'plan_collection_text'), ('gestor_private', 'plan_collection_monthly'), ('gestor_private', 'plan_collection_message_values'),
     ('gestor_private', 'plan_collection_destination'), ('gestor_private', 'run_plan_collection_cadence'),
     ('gestor_private', 'plan_collection_message_gate'), ('gestor_private', 'stop_plan_collection'),
     ('gestor_private', 'plan_collection_stop_on_settlement'), ('gestor_private', 'ensure_plan_collection_job'),
     ('gestor_private', 'plan_billing_rules_collection_job'),
     ('gestor', 'command_queue_plan_collection_messages'), ('gestor', 'command_create_plan_collection_task'),
     ('gestor', 'command_run_collection_cadence'), ('gestor', 'collection_message_gate'),
     ('gestor', 'collection_cadence_effective'), ('gestor', 'command_set_plan_collection_preference'))
     and not (coalesce(p.proconfig, array[]::text[]) @> array['search_path=""']
              or coalesce(p.proconfig, array[]::text[]) @> array['search_path='])),
  0,
  'funções SECURITY DEFINER com search_path vazio'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.run_plan_collection_cadence(uuid,timestamptz,integer)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.command_queue_plan_collection_messages(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_set_plan_collection_preference(jsonb)', 'execute'),
  'execução da régua só pelo servidor; visitante não muda preferência'
);
select is(
  (select count(*)::integer from gestor.collection_cadence_steps where organization_id is null),
  7,
  'passos globais de veículos continuam os mesmos 7'
);
select is(
  (select count(*)::integer from gestor.notification_templates
   where organization_id is null
     and code::text in ('PLAN_REMINDER_BEFORE_DUE', 'PLAN_DUE_TODAY', 'PLAN_OVERDUE_FIRST', 'PLAN_OVERDUE_FOLLOW_UP')),
  0,
  'nenhum texto global novo: os textos da mensalidade vêm do planRules'
);

-- ---------------------------------------------------------------------------
-- Massa: família 1 (combo funeral + telemedicina) e família 2 (só funeral)
-- ---------------------------------------------------------------------------

insert into t_result values ('combo', pg_temp.sell(
  '31000000-0000-4000-8000-0000000001f1', 'COMBO',
  jsonb_build_array(
    pg_temp.item('FUNERAL', jsonb_build_array(
      jsonb_build_object('personId', '31000000-0000-4000-8000-0000000000b1'),
      jsonb_build_object('personId', '31000000-0000-4000-8000-0000000000b2'))),
    pg_temp.item('TELEMEDICINE', jsonb_build_array(
      jsonb_build_object('personId', '31000000-0000-4000-8000-0000000000b1')))
  ),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-h31-0001'));
select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'FUNERAL'));
select pg_temp.sign(pg_temp.contract(pg_temp.r('combo'), 'TELEMEDICINE'));
insert into t_result values ('f2', pg_temp.sell(
  '31000000-0000-4000-8000-0000000001f2', 'FUNERAL_ONLY',
  jsonb_build_array(pg_temp.item('FUNERAL', jsonb_build_array(
    jsonb_build_object('personId', '31000000-0000-4000-8000-0000000000b6')))),
  least(extract(day from pg_temp.today())::integer, 28), 'pgtap-h31-0002'));
select pg_temp.sign(pg_temp.contract(pg_temp.r('f2'), 'FUNERAL'));

-- Todas as mensalidades longe; cada cenário traz uma para perto.
update gestor.receivable_obligations set due_date = pg_temp.today() + 200
where organization_id = pg_temp.org();

-- Contatos do titular (cifrados de mentira) e opt-in do WhatsApp da família 1.
insert into gestor.person_contacts (organization_id, person_id, kind, value_ciphertext, value_hash, value_masked, is_primary) values
  (pg_temp.org(), '31000000-0000-4000-8000-0000000000b1', 'WHATSAPP', 'v1.fake.whatsapp.f1', 'pgtap-h31-hash-1', '(11) *****-0001', true),
  (pg_temp.org(), '31000000-0000-4000-8000-0000000000b1', 'EMAIL', 'v1.fake.email.f1', null, 't***@example.test', false),
  (pg_temp.org(), '31000000-0000-4000-8000-0000000000b6', 'WHATSAPP', 'v1.fake.whatsapp.f2', 'pgtap-h31-hash-2', '(11) *****-0002', true),
  (pg_temp.org(), '31000000-0000-4000-8000-0000000000b6', 'EMAIL', 'v1.fake.email.f2', null, 'd***@example.test', false);
select pg_temp.preference(pg_temp.fam1(), 'WHATSAPP', true, 'termo de adesão, cláusula de comunicação');

-- Parcela de veículo na empresa de planos (não deveria existir; prova que o
-- robô das parcelas não manda nada para ela). Guards de módulo desligados só
-- nesta transação.
alter table gestor.business_assets disable trigger business_assets_vertical_module_guard;
alter table gestor.asset_agreements disable trigger asset_agreements_vertical_module_guard;
alter table gestor.receivable_plans disable trigger receivable_plans_vertical_module_guard;
alter table gestor.receivable_installments disable trigger receivable_installments_vertical_module_guard;
insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4,
  billing_contact_ciphertext, billing_contact_hash, billing_contact_masked, billing_email_ciphertext, billing_email_masked
) values
  ('31000000-0000-4000-8000-000000000a01', pg_temp.org(), 'LEGAL_ENTITY', 'Cliente Parcela H31', 'CNPJ', 'pgtap-h31-cp-1', '0001',
   'v1.fake.whatsapp.cp1', 'pgtap-h31-cp-hash-1', '(11) *****-0101', 'v1.fake.email.cp1', 'c***@example.test'),
  ('31000000-0000-4000-8000-000000000a03', '31000000-0000-4000-8000-0000000000a3', 'LEGAL_ENTITY', 'Comprador H31', 'CNPJ', 'pgtap-h31-cp-3', '0003',
   'v1.fake.whatsapp.cp3', 'pgtap-h31-cp-hash-3', '(11) *****-0303', 'v1.fake.email.cp3', 'v***@example.test');
insert into gestor.business_assets (id, organization_id, code, asset_type, name) values
  ('31000000-0000-4000-8000-000000000a11', pg_temp.org(), 'H31-1', 'VEHICLE', 'Bem de teste H31'),
  ('31000000-0000-4000-8000-000000000a13', '31000000-0000-4000-8000-0000000000a3', 'H31-3', 'VEHICLE', 'Bem de teste H31 C');
insert into gestor.asset_agreements (id, organization_id, number, agreement_type, asset_id, counterparty_id, status) values
  ('31000000-0000-4000-8000-000000000a21', pg_temp.org(), 'H31-VS-1', 'VEHICLE_SALE',
   '31000000-0000-4000-8000-000000000a11', '31000000-0000-4000-8000-000000000a01', 'ACTIVE'),
  ('31000000-0000-4000-8000-000000000a23', '31000000-0000-4000-8000-0000000000a3', 'H31-VS-3', 'VEHICLE_SALE',
   '31000000-0000-4000-8000-000000000a13', '31000000-0000-4000-8000-000000000a03', 'ACTIVE');
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, late_fee_basis_points, status
) values
  ('31000000-0000-4000-8000-000000000a31', pg_temp.org(), '31000000-0000-4000-8000-000000000a21',
   '31000000-0000-4000-8000-000000000a01', 'VEHICLE_SALE', 'MONTHLY', 300000, 2, pg_temp.today() + 3, 200, 'ACTIVE'),
  ('31000000-0000-4000-8000-000000000a33', '31000000-0000-4000-8000-0000000000a3', '31000000-0000-4000-8000-000000000a23',
   '31000000-0000-4000-8000-000000000a03', 'VEHICLE_SALE', 'MONTHLY', 300000, 2, pg_temp.today() + 3, 200, 'ACTIVE');
insert into gestor.receivable_installments (id, organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status) values
  ('31000000-0000-4000-8000-000000000a41', pg_temp.org(), '31000000-0000-4000-8000-000000000a31', 1, pg_temp.today() + 3, 150000, 'OPEN'),
  ('31000000-0000-4000-8000-000000000a43', '31000000-0000-4000-8000-0000000000a3', '31000000-0000-4000-8000-000000000a33', 1, pg_temp.today() + 3, 150000, 'OPEN');

-- ---------------------------------------------------------------------------
-- planRules pendente: nada sai
-- ---------------------------------------------------------------------------

insert into gestor.plan_billing_rules (organization_id, rules) values (pg_temp.org(), pg_temp.pending_rules());
select pg_temp.set_due('31000000-0000-4000-8000-0000000001f1', 1, pg_temp.today() + 3);

select is(
  (select count(*)::integer || '/' || count(*) filter (where enabled)::integer from gestor_private.plan_collection_steps(pg_temp.org())),
  '5/0',
  'cinco passos da Luto, todos desligados enquanto pendentes'
);
select ok(
  (select pending @> array['offsetDays', 'enabled', 'approvedByOwner']
   from gestor_private.plan_collection_steps(pg_temp.org()) where step_code = 'LEMBRETE_ANTES'),
  'passo mostra o que falta: dias, ligar e aprovação do dono'
);
select is(
  (select jsonb_array_length(pg_temp.effective(pg_temp.org())->'steps')),
  0,
  'empresa só de planos não vê os passos padrão de veículos'
);
select is(
  (select (pg_temp.effective(pg_temp.org())->'planCadence')->>'approvedByOwner'
     || ':' || jsonb_array_length(pg_temp.effective(pg_temp.org())->'planCadence'->'steps')),
  'false:5',
  'tela recebe a régua da Luto (desligada, cinco passos)'
);
select ok(
  not exists (select 1 from gestor.scheduled_jobs where organization_id = pg_temp.org() and job_type = 'RUN_COLLECTION_CADENCE'),
  'sem aprovação do dono a empresa de planos não ganha a rotina da régua'
);
insert into t_result values ('pending', pg_temp.run(pg_temp.at(pg_temp.today(), 10)));
select is(
  (pg_temp.r('pending')->'planMonthly'->>'planned')::integer
    + (select count(*)::integer from gestor.plan_collection_dispatches where organization_id = pg_temp.org()),
  0,
  'régua pendente não agenda nada'
);

-- Dono aprovou, mas os dias continuam pendentes do cliente.
update gestor.plan_billing_rules
set rules = jsonb_set(pg_temp.pending_rules(), '{collectionCadence,approvedByOwner}', 'true')
where organization_id = pg_temp.org();
select is(
  (select count(*)::integer from gestor_private.plan_collection_steps(pg_temp.org()) where enabled),
  0,
  'aprovação sem os dias do cliente ainda não liga nenhum passo'
);

-- Dias e textos respondidos, aprovação do dono.
update gestor.plan_billing_rules set rules = pg_temp.answered_rules(true) where organization_id = pg_temp.org();
select is(
  (select schedule_expression || ' ' || enabled::text from gestor.scheduled_jobs
   where organization_id = pg_temp.org() and job_type = 'RUN_COLLECTION_CADENCE'),
  '*/15 * * * * true',
  'aprovação do dono cria a rotina da régua (a cada 15 minutos)'
);
select is(
  (select count(*)::integer from gestor_private.plan_collection_steps(pg_temp.org()) where enabled),
  5,
  'com dias, textos e aprovação os cinco passos ligam'
);
select ok(
  (pg_temp.effective(pg_temp.org())->'planCadence'->'messages'->'PLAN_DUE_TODAY'->>'whatsapp') like '%mensalidade%',
  'tela recebe o texto da mensalidade do planRules'
);

-- ---------------------------------------------------------------------------
-- Lembrete 3 dias antes, 10h: uma mensagem por família e vencimento
-- ---------------------------------------------------------------------------

insert into t_result values ('a', pg_temp.run(pg_temp.at(pg_temp.today(), 10)));
select is(
  (pg_temp.r('a')->'planMonthly'->>'planned')::integer || '/' || (pg_temp.r('a')->'planMonthly'->>'dispatched')::integer,
  '1/1',
  'um passo agendado e enviado para a família (combo agrupado)'
);
select is(
  (select cardinality(obligation_ids) from pg_temp.dispatch(pg_temp.fam1(), 'LEMBRETE_ANTES')),
  3,
  'a mensalidade junta adesão, manutenção e telemedicina do mesmo vencimento'
);
select is(pg_temp.messages(pg_temp.fam1(), 'QUEUED'), 2, 'WhatsApp e e-mail na fila');
select ok(
  (select body_text like 'Olá, Titular!%' and body_text like '%mensalidade%' and body_text like '%família%'
     and body_text like '%R$ 189,80%' and body_text like '%/segunda-via%'
     and body_text !~* '(parcela|ve[ií]culo|aluguel|placa)'
   from gestor.notification_messages
   where aggregate_id = pg_temp.fam1() and channel = 'WHATSAPP'),
  'texto da Luto: primeiro nome, mensalidade, família, valor somado e segunda via, sem parcela nem veículo'
);
select ok(
  (select bool_and(metadata->>'source' = 'COLLECTION_CADENCE' and metadata ? 'planDispatchId'
     and metadata->>'cadenceKind' = 'PLAN_MONTHLY' and template_id is null)
   from gestor.notification_messages where aggregate_id = pg_temp.fam1()),
  'mensagens saem pela régua (categoria COLLECTION na EVA) com o texto do planRules'
);
select ok(
  (select subject like 'Lembrete: mensalidade do plano vence em%' from gestor.notification_messages
   where aggregate_id = pg_temp.fam1() and channel = 'EMAIL'),
  'e-mail com assunto da mensalidade'
);
insert into t_result values ('a2', pg_temp.run(pg_temp.at(pg_temp.today(), 10, 15)));
select is(
  (pg_temp.r('a2')->'planMonthly'->>'planned')::integer + (pg_temp.r('a2')->'planMonthly'->>'dispatched')::integer
    + pg_temp.messages(pg_temp.fam1()),
  2,
  'rodar de novo não repete o passo nem a mensagem'
);

-- Portão do envio (notification-worker).
insert into t_result values ('gate_send', gestor.collection_message_gate(jsonb_build_object(
  'messageId', (select id from gestor.notification_messages where aggregate_id = pg_temp.fam1() and channel = 'WHATSAPP'),
  'now', pg_temp.at(pg_temp.today(), 10, 30))));
select is(pg_temp.r('gate_send')->>'decision', 'SEND', 'portão libera no horário comercial');
insert into t_result values ('gate_defer', gestor.collection_message_gate(jsonb_build_object(
  'messageId', (select id from gestor.notification_messages where aggregate_id = pg_temp.fam1() and channel = 'WHATSAPP'),
  'now', pg_temp.at(pg_temp.today(), 7))));
select is(pg_temp.r('gate_defer')->>'decision', 'DEFER', 'antes das 8h o portão adia para o início da janela');

-- O robô das parcelas (veículos) não mandou nada para a empresa de planos.
select is(
  (select count(*)::integer from gestor.collection_dispatches where organization_id = pg_temp.org()),
  0,
  'parcela na empresa de planos não entra na régua de veículos'
);
select is(
  (select count(*)::integer from gestor.notification_messages
   where organization_id = pg_temp.org() and coalesce(metadata->>'templateCode', '') like 'COLLECTION\_%'),
  0,
  'nenhum texto padrão de veículos sai para a empresa de planos'
);

-- ---------------------------------------------------------------------------
-- Pagamento para a régua
-- ---------------------------------------------------------------------------

create function pg_temp.funeral() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'FUNERAL') $$;
create function pg_temp.tele() returns uuid language sql as $$ select pg_temp.sub(pg_temp.r('combo'), 'TELEMEDICINE') $$;
select pg_temp.pay(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_ADHESION', 1), 'pgtap-h31-p01');
select is(pg_temp.messages(pg_temp.fam1(), 'QUEUED'), 2, 'pagamento parcial da mensalidade não para a régua');
select pg_temp.pay(pg_temp.obligation(pg_temp.funeral(), 'FUNERAL_MAINTENANCE', 1), 'pgtap-h31-p02');
select pg_temp.pay(pg_temp.obligation(pg_temp.tele(), 'TELEMEDICINE_MONTHLY', 1), 'pgtap-h31-p03');
select is(
  (select count(*)::integer from gestor.notification_messages
   where aggregate_id = pg_temp.fam1() and status = 'CANCELLED' and metadata->>'cancelReason' = 'MENSALIDADE_PAGA'),
  2,
  'mensalidade paga cancela as mensagens na fila'
);
insert into t_result values ('paid', pg_temp.run(pg_temp.at(pg_temp.today() + 3, 10)));
select is(
  (select count(*)::integer from gestor.plan_collection_dispatches where customer_account_id = pg_temp.fam1()),
  1,
  'mensalidade paga não recebe o aviso do dia do vencimento'
);

-- ---------------------------------------------------------------------------
-- Família 2: horário comercial, pedido de não receber e WhatsApp sem opt-in
-- ---------------------------------------------------------------------------

select pg_temp.set_due('31000000-0000-4000-8000-0000000001f2', 1, pg_temp.today());
select pg_temp.preference(pg_temp.fam2(), 'EMAIL', false, null);
insert into t_result values ('b1', pg_temp.run(pg_temp.at(pg_temp.today(), 6)));
select is(
  (select status || ' ' || to_char(scheduled_at at time zone 'America/Sao_Paulo', 'HH24:MI')
   from pg_temp.dispatch(pg_temp.fam2(), 'VENCE_HOJE')),
  'SCHEDULED 08:00',
  'às 6h o aviso do dia fica para as 8h'
);
select is(
  (select status || ' ' || status_reason from pg_temp.dispatch(pg_temp.fam2(), 'LEMBRETE_ANTES')),
  'SKIPPED JANELA_PERDIDA',
  'lembrete com o dia já passado é pulado, nunca enviado atrasado'
);
insert into t_result values ('b2', pg_temp.run(pg_temp.at(pg_temp.today(), 8, 30)));
select is(
  (select (outcome->'channels'->'WHATSAPP'->>'reason') || ' ' || (outcome->'channels'->'EMAIL'->>'reason')
   from pg_temp.dispatch(pg_temp.fam2(), 'VENCE_HOJE')),
  'SEM_OPT_IN OPT_OUT',
  'WhatsApp sem opt-in e e-mail com pedido de não receber não saem'
);
select is(pg_temp.messages(pg_temp.fam2()), 0, 'nenhuma mensagem para a família 2');
select throws_ok(
  $$select pg_temp.preference(pg_temp.fam2(), 'WHATSAPP', true, null)$$,
  'Informe a referência do consentimento do WhatsApp',
  'opt-in do WhatsApp exige a referência do consentimento'
);

-- ---------------------------------------------------------------------------
-- Atraso: aviso com tarefa (7 dias) e revisão manual (15 dias)
-- ---------------------------------------------------------------------------

select pg_temp.set_due('31000000-0000-4000-8000-0000000001f1', 2, pg_temp.today() - 7);
insert into t_result values ('d', pg_temp.run(pg_temp.at(pg_temp.today(), 10)));
select is(
  (select status || ' ' || status_reason from pg_temp.dispatch(pg_temp.fam1(), 'ATRASO_PRIMEIRO_AVISO')),
  'SKIPPED JANELA_PERDIDA',
  'aviso de 1 dia de atraso perdido não sai depois'
);
select ok(
  (select t.title like 'Cobrar mensalidade em atraso — %' and t.task_type = 'COLLECTION'
     and t.description like 'Mensalidade do plano (%' and t.description !~* '(parcela|ve[ií]culo|aluguel)'
   from gestor.customer_tasks t
   where t.id = (select customer_task_id from pg_temp.dispatch(pg_temp.fam1(), 'ATRASO_COM_TAREFA'))),
  'tarefa de cobrança da mensalidade para a equipe, sem falar em parcela'
);
select ok(
  (select body_text like '%em atraso desde%' from gestor.notification_messages
   where aggregate_id = pg_temp.fam1() and channel = 'WHATSAPP' and status = 'QUEUED'),
  'aviso de atraso na fila do WhatsApp'
);
select is(
  (pg_temp.preference(pg_temp.fam1(), 'WHATSAPP', false, null)->>'messagesCancelled')::integer,
  1,
  'pedido de não receber cancela o WhatsApp que estava na fila'
);

select pg_temp.set_due('31000000-0000-4000-8000-0000000001f2', 2, pg_temp.today() - 15);
insert into t_result values ('e', pg_temp.run(pg_temp.at(pg_temp.today(), 10)));
select ok(
  (select i.issue_type = 'MANUAL_REVIEW_REQUIRED' and i.entity_type = 'CUSTOMER_ACCOUNT' and i.entity_id = pg_temp.fam2()
   from gestor.operational_issues i
   where i.id = (select operational_issue_id from pg_temp.dispatch(pg_temp.fam2(), 'REVISAO_MANUAL'))),
  'revisão manual abre pendência da família'
);
select is(
  (select t.task_type || ' ' || t.priority from gestor.customer_tasks t
   where t.id = (select customer_task_id from pg_temp.dispatch(pg_temp.fam2(), 'REVISAO_MANUAL'))),
  'MANUAL_REVIEW URGENT',
  'revisão manual cria tarefa urgente'
);

-- ---------------------------------------------------------------------------
-- Textos e aprovação
-- ---------------------------------------------------------------------------

select ok(
  not gestor_private.plan_collection_text_allowed('Sua parcela vence hoje')
  and not gestor_private.plan_collection_text_allowed('Aluguel do veículo')
  and gestor_private.plan_collection_text_allowed('A mensalidade do plano da família vence hoje'),
  'texto com parcela, veículo ou aluguel é recusado'
);
update gestor.plan_billing_rules
set rules = jsonb_set(rules, '{collectionCadence,messages,PLAN_DUE_TODAY,whatsapp}', '"Sua parcela vence hoje"')
where organization_id = pg_temp.org();
select is(
  (select count(*)::integer from gestor_private.plan_collection_text(pg_temp.org(), 'PLAN_DUE_TODAY', 'WHATSAPP', 'body')),
  0,
  'texto proibido no planRules não é usado'
);
update gestor.plan_billing_rules
set rules = jsonb_set(rules, '{collectionCadence,approvedByOwner}', 'false')
where organization_id = pg_temp.org();
insert into t_result values ('gate_off', gestor.collection_message_gate(jsonb_build_object(
  'messageId', (select id from gestor.notification_messages
                where aggregate_id = pg_temp.fam1() and channel = 'EMAIL' and status = 'QUEUED'),
  'now', pg_temp.at(pg_temp.today(), 11))));
select is(
  pg_temp.r('gate_off')->>'decision' || ' ' || (pg_temp.r('gate_off')->>'reason'),
  'CANCEL REGUA_NAO_APROVADA',
  'dono desligou a aprovação: o que estava na fila não sai'
);

-- ---------------------------------------------------------------------------
-- Celomar (empresa de veículos): nada muda
-- ---------------------------------------------------------------------------

select ok(
  not (pg_temp.effective('31000000-0000-4000-8000-0000000000a3') ? 'planCadence')
  and jsonb_array_length(pg_temp.effective('31000000-0000-4000-8000-0000000000a3')->'steps') = 7,
  'empresa de veículos vê a régua padrão de veículos e nada da Luto'
);
select is(
  gestor_private.run_plan_collection_cadence('31000000-0000-4000-8000-0000000000a3', now(), 10)->>'skipped',
  'NOT_PLAN_TENANT',
  'parte da mensalidade não roda para a empresa de veículos'
);
insert into t_result values ('celomar', gestor.command_run_collection_cadence(jsonb_build_object(
  'organizationId', '31000000-0000-4000-8000-0000000000a3', 'now', pg_temp.at(pg_temp.today(), 10))));
select ok(
  (pg_temp.r('celomar')->>'planned')::integer = 1
  and not (pg_temp.r('celomar') ? 'planMonthly')
  and exists (select 1 from gestor.collection_dispatches
              where receivable_installment_id = '31000000-0000-4000-8000-000000000a43'
                and step_code = 'D_MINUS_3' and template_code = 'COLLECTION_REMINDER_BEFORE_DUE'),
  'empresa de veículos continua com o lembrete padrão de parcelas'
);

select * from finish();
rollback;
