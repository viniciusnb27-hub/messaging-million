begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Fixtures: dono (O), membro comum (M); operadora EVA (P), restaurante (R).
insert into auth.users(id, email) values
  ('97300000-0000-4000-8000-0000000000a1', 'inbox-owner@example.invalid'),
  ('97300000-0000-4000-8000-0000000000a2', 'inbox-member@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97300000-0000-4000-8000-0000000000a1', true), ('97300000-0000-4000-8000-0000000000a2', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97300000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97300000-0000-4000-8000-0000000000a1', 'Synthetic inbox test')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug, active) values
  ('97300000-0000-4000-8000-0000000000e0', 'Inbox Operadora', 'inbox-operadora', true),
  ('97300000-0000-4000-8000-0000000000e1', 'Inbox Restaurante', 'inbox-restaurante', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('97300000-0000-4000-8000-0000000000e0', '97300000-0000-4000-8000-0000000000a2', 'admin', true);

-- Superfície.
select ok(not has_table_privilege('authenticated', 'private.eva_event_inbox', 'SELECT'), 'authenticated não lê a caixa');
select ok(not has_function_privilege('authenticated', 'public.eva_event_inbox_receive(text,text,text,text,uuid,timestamptz,jsonb)', 'EXECUTE'), 'entrada só de serviço');
select ok(not has_function_privilege('authenticated', 'public.eva_event_inbox_process(text,integer)', 'EXECUTE'), 'processamento só de serviço');
select ok(not has_function_privilege('authenticated', 'public.eva_finance_asaas_inbox_requeue_correlated(integer)', 'EXECUTE'), 'destrave Asaas só de serviço');
select ok(not has_function_privilege('anon', 'public.eva_event_inbox_summary()', 'EXECUTE'), 'anon não vê painel');
select ok(not has_function_privilege('service_role', 'private.eva_event_inbox_enqueue(text,text,text,uuid,uuid,uuid,timestamptz,jsonb)', 'EXECUTE'), 'enqueue interno não exposto');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- Pedido chega antes do restaurante existir no registro: espera, não se perde.
create temp table inbox_ids(name text primary key, id uuid) on commit drop;
grant all on inbox_ids to public;
insert into inbox_ids select 'order1', (public.eva_event_inbox_receive('mobipedidos', 'mobipedidos.order.billable.v1', 'order-1',
  'CARDAPIO_DIGITAL', null, now(), jsonb_build_object('tenant_id', 'tenant-r', 'order_id', 'order-1',
    'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1', 'quantity', 1, 'order_total_cents', 5590, 'test', false))->>'id')::uuid;
select is((public.eva_event_inbox_receive('mobipedidos', 'mobipedidos.order.billable.v1', 'order-1', 'MOBIPEDIDOS', null, now(), '{}'::jsonb)->>'duplicate'),
  'true', 'mesmo pedido duas vezes é duplicado');
select is((select count(*)::int from private.eva_event_inbox where event_key = 'order-1'), 1, 'um evento por pedido');
select is((select p.code from private.eva_event_inbox i join public.eva_products p on p.id = i.product_id where i.event_key = 'order-1'),
  'MOBIPEDIDOS', 'apelido CARDAPIO_DIGITAL vira MOBIPEDIDOS');

-- Estorno que chega antes do positivo também espera.
insert into inbox_ids select 'reversal1', (public.eva_event_inbox_receive('mobipedidos', 'mobipedidos.order.billable_reversed.v1', 'order-1',
  'MOBIPEDIDOS', null, now(), jsonb_build_object('tenant_id', 'tenant-r', 'order_id', 'order-1', 'quantity', -1))->>'id')::uuid;
insert into inbox_ids select 'test1', (public.eva_event_inbox_receive('mobipedidos', 'mobipedidos.order.billable.v1', 'order-test',
  'MOBIPEDIDOS', null, now(), jsonb_build_object('tenant_id', 'tenant-r', 'order_id', 'order-test', 'test', true))->>'id')::uuid;

select is(public.eva_event_inbox_process('mobipedidos', 100)->>'waiting', '2', 'pedido e estorno sem restaurante ficam esperando');
select is((select status from private.eva_event_inbox where id = (select id from inbox_ids where name = 'test1')), 'IGNORED', 'pedido de teste é ignorado');
select is((select last_error from private.eva_event_inbox where id = (select id from inbox_ids where name = 'order1')), 'product_tenant_unknown', 'motivo registrado');
select ok((select next_attempt_at > now() from private.eva_event_inbox where id = (select id from inbox_ids where name = 'order1')), 'espera antes de tentar de novo');
select is(public.eva_event_inbox_process('mobipedidos', 100)->>'claimed', '0', 'evento em espera não ocupa a fila');

-- O restaurante entra no registro; na próxima rodada o pedido é contado.
insert into private.eva_product_tenants(id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, external_kind, external_ref)
select '97300000-0000-4000-8000-0000000000b1', id, '97300000-0000-4000-8000-0000000000e0', '97300000-0000-4000-8000-0000000000e1',
  'inbox-restaurante', 'Restaurante R', 'pedidos_tenant', 'tenant-r'
from public.eva_products where code = 'MOBIPEDIDOS';
-- Na mesma transação now() é igual para todos: a ordem vem de next_attempt_at.
update private.eva_event_inbox set next_attempt_at = now() - interval '2 seconds' where id = (select id from inbox_ids where name = 'order1');
update private.eva_event_inbox set next_attempt_at = now() - interval '1 second' where id = (select id from inbox_ids where name = 'reversal1');
select is(public.eva_event_inbox_process('mobipedidos', 1)->>'processed', '1', 'lote respeita o limite');
update private.eva_event_inbox set next_attempt_at = now() - interval '1 second' where status = 'WAITING';
select is(public.eva_event_inbox_process('mobipedidos', 100)->>'processed', '1', 'estorno processado depois do positivo');
select is((select coalesce(sum(quantity), 0)::int from private.eva_billing_usage_entries where product_tenant_id = '97300000-0000-4000-8000-0000000000b1'),
  0, 'pedido estornado soma zero');
select is((select count(*)::int from private.eva_billing_usage_entries where operator_empresa_id = '97300000-0000-4000-8000-0000000000e0'),
  2, 'consumo fica na operadora (conta da EVA)');
select is((select customer_gmv_cents from private.eva_billing_usage_entries where quantity = 1 and external_ref = 'order-1'),
  5590::bigint, 'valor do pedido guardado como GMV do restaurante');
select throws_ok($$update private.eva_billing_usage_entries set quantity = 1$$, '55000', 'eva_billing_usage_entries_append_only', 'consumo não é alterado');

-- Evento que nunca resolve vira DEAD.
insert into inbox_ids select 'orphan', (public.eva_event_inbox_receive('mobipedidos', 'mobipedidos.order.billable.v1', 'order-orphan',
  'MOBIPEDIDOS', null, now(), jsonb_build_object('tenant_id', 'tenant-desconhecido', 'order_id', 'order-orphan'))->>'id')::uuid;
update private.eva_event_inbox set received_at = now() - interval '8 days' where id = (select id from inbox_ids where name = 'orphan');
select is(public.eva_event_inbox_process('mobipedidos', 100)->>'dead', '1', 'esgotado vira DEAD');

-- Asaas: HELD por falta de correlação volta à fila só quando a correlação existe.
insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, normalized_event, status, hold_reason)
values
  ('97300000-0000-4000-8000-0000000000c1', '97300000-0000-4000-8000-0000000000e0', 'acc-inbox', 'evt-held-1',
   '{"paymentId":"pay-1"}'::jsonb, 'HELD', 'canonical_correlation_missing_or_mismatched'),
  ('97300000-0000-4000-8000-0000000000c2', '97300000-0000-4000-8000-0000000000e0', 'acc-inbox', 'evt-held-2',
   '{"paymentId":"pay-2"}'::jsonb, 'HELD', 'canonical_correlation_missing_or_mismatched'),
  ('97300000-0000-4000-8000-0000000000c3', '97300000-0000-4000-8000-0000000000e0', 'acc-inbox', 'evt-held-3',
   '{"paymentId":"pay-3"}'::jsonb, 'HELD', 'amount_mismatch');
insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('FINANCE_CONTROL', 'FINANCE', 'Synthetic finance control', 'HIGH') on conflict (code) do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('97300000-0000-4000-8000-0000000000d1', 'Inbox pipeline', '97300000-0000-4000-8000-0000000000a1', '97300000-0000-4000-8000-0000000000e0');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('97300000-0000-4000-8000-0000000000d2', '97300000-0000-4000-8000-0000000000d1', 'Clientes', '97300000-0000-4000-8000-0000000000e0');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('97300000-0000-4000-8000-0000000000d3', '97300000-0000-4000-8000-0000000000e0', '97300000-0000-4000-8000-0000000000d1',
   '97300000-0000-4000-8000-0000000000d2', 'Synthetic beneficiary');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, source_lead_id) values
  ('97300000-0000-4000-8000-0000000000d4', '97300000-0000-4000-8000-0000000000e0', 'person', 'Synthetic beneficiary',
   '97300000-0000-4000-8000-0000000000d3');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, gross_amount_cents) values
  ('97300000-0000-4000-8000-0000000000d5', '97300000-0000-4000-8000-0000000000e0', '97300000-0000-4000-8000-0000000000d4',
   '97300000-0000-4000-8000-0000000000d3', 'INBOX-1', 'active', 5990);
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, external_charge_id) values
  ('97300000-0000-4000-8000-0000000000d6', '97300000-0000-4000-8000-0000000000e0', '97300000-0000-4000-8000-0000000000d5',
   1, current_date, 5990, 'pending', 'pay-1');
insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key, payload, status,
  required_capability, risk_class, external_effect, reason_code, actor_user_id)
select '97300000-0000-4000-8000-0000000000d7', '97300000-0000-4000-8000-0000000000e0', p.id, 'patient.plan.subscription.transition',
  'finance.contract', '97300000-0000-4000-8000-0000000000d5', 'inbox-command-1', '{}', 'EXECUTED', 'patient.plan.self', 'HIGH',
  false, 'FINANCE_CONTROL', '97300000-0000-4000-8000-0000000000a1'
from public.eva_products p where p.code = 'MOBIMEDICAL';
insert into private.eva_finance_asaas_payment_correlations(empresa_id, account_ref, provider_payment_id, external_reference, installment_id,
  product_id, beneficiary_client_id, entitlement_type, remaining_uses, valid_until, source_contract_id, expected_amount_cents, command_id)
select '97300000-0000-4000-8000-0000000000e0', 'acc-inbox', 'pay-1', 'inbox-ref-1', '97300000-0000-4000-8000-0000000000d6',
  p.id, '97300000-0000-4000-8000-0000000000d3', 'PA', null, now() + interval '1 month', '97300000-0000-4000-8000-0000000000d5', 5990,
  '97300000-0000-4000-8000-0000000000d7'
from public.eva_products p where p.code = 'MOBIMEDICAL';
select is(public.eva_finance_asaas_inbox_requeue_correlated(100)->>'requeued', '1', 'só o evento com correlação volta');
select is((select status from private.eva_finance_asaas_event_inbox where id = '97300000-0000-4000-8000-0000000000c1'), 'PENDING_PROCESSING', 'volta para a fila atual');
select is((select status from private.eva_finance_asaas_event_inbox where id = '97300000-0000-4000-8000-0000000000c2'), 'HELD', 'sem correlação continua retido');
select is((select status from private.eva_finance_asaas_event_inbox where id = '97300000-0000-4000-8000-0000000000c3'), 'HELD', 'outro motivo continua retido');

-- Fonte desconhecida é recusada; provedor novo entra como fonte própria.
select throws_ok($$select public.eva_event_inbox_receive('fonte_inexistente', 'x.y.z', 'k1', null, null, now(), '{}'::jsonb)$$,
  '23503', null, 'fonte não cadastrada é recusada');

-- Contas de cliente: sem conta ativa, nada a fazer.
select is(jsonb_array_length(public.eva_billing_customer_accounts_inbox_process(25)->'accounts'), 0, 'sem conta de cliente ativa');

-- Painel e reprocessamento: só o dono.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select throws_ok($$select public.eva_event_inbox_summary()$$, '42501', 'eva_billing_account_owner_required', 'membro não vê painel');
select throws_ok(format($$select public.eva_event_inbox_requeue(array[%L]::uuid[], 'tentar de novo')$$, (select id from inbox_ids where name = 'orphan')),
  '42501', 'eva_billing_account_owner_required', 'membro não reprocessa');
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97300000-0000-4000-8000-0000000000a1"}', true);
select ok(jsonb_array_length(public.eva_event_inbox_summary()->'recentDead') >= 1, 'dono vê os DEAD');
select is(public.eva_event_inbox_requeue(array[(select id from inbox_ids where name = 'orphan'), '97300000-0000-4000-8000-0000000000c2']::uuid[],
  'Restaurante cadastrado')->>'productEvents', '1', 'dono reprocessa evento DEAD');
reset role;
select is((select status from private.eva_event_inbox where id = (select id from inbox_ids where name = 'orphan')), 'RECEIVED', 'DEAD volta para a fila');
select is((select status from private.eva_finance_asaas_event_inbox where id = '97300000-0000-4000-8000-0000000000c2'), 'PENDING_PROCESSING', 'Asaas HELD volta pela mão do dono');

select * from finish();
rollback;
