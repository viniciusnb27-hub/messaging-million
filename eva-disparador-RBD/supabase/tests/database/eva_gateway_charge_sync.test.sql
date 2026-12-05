-- 20261107130200_eva_gateway_charge_sync. Sintético; tudo volta no rollback.
-- Cobrança de provedor sem webhook: flags desligadas, reserva única, incerto travado, evento uma vez
-- por cobrança e status, baixa com alerta e rota de provedor sem mexer na regra do Asaas.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id, name, slug, active) values
  ('97330000-0000-4000-8000-0000000000e1', 'Cobranca Gateway', 'cobranca-gateway', true);
insert into public.eva_finance_tenant_legal_identities (empresa_id, cnpj, legal_name) values
  ('97330000-0000-4000-8000-0000000000e1', '11222333000181', 'Cobranca Gateway Ltda');
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, gateway,
  environment, account_ref, api_key_vault_name)
values ('97330000-0000-4000-8000-0000000000c1', '97330000-0000-4000-8000-0000000000e1', 'customer',
  '11222333000181', 'Cobranca Gateway Ltda', 'paglog', 'production', 'acc-cobranca-gw',
  'eva_gateway/paglog/production/97330000-aaaa');

create function pg_temp.account() returns uuid language sql as $$
  select '97330000-0000-4000-8000-0000000000c1'::uuid;
$$;

create function pg_temp.reserve(p_reference text, p_amount text default '9990')
returns jsonb language sql as $$
  select public.eva_gateway_charge_reserve(pg_temp.account(), jsonb_build_object(
    'externalReference', p_reference, 'amountCents', p_amount, 'dueDate', '2026-11-20', 'method', 'PIX'));
$$;

create function pg_temp.canonical(p_charge uuid, p_type text, p_external text, p_amount text default '9990')
returns jsonb language sql as $$
  select jsonb_build_object('eventId', 'sync:' || p_charge::text || ':' || p_type, 'eventType', p_type,
    'occurredAt', '2026-11-06T12:00:00Z', 'externalChargeId', p_external, 'amountCents', p_amount);
$$;

-- Superfície.
select extensions.ok(not has_table_privilege('service_role', 'private.eva_gateway_charges', 'SELECT'), 'service_role não lê a tabela direto');
select extensions.ok((select relrowsecurity and relforcerowsecurity from pg_class
  where oid = 'private.eva_gateway_charges'::regclass), 'RLS ligada e forçada');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_gateway_charge_reserve(uuid,jsonb)', 'EXECUTE'), 'reserva só de serviço');
select extensions.ok(not has_function_privilege('anon', 'public.eva_gateway_charge_sync_due(text,integer)', 'EXECUTE'), 'lote só de serviço');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_gateway_charge_sync_deliver(uuid,jsonb)', 'EXECUTE'), 'entrega só de serviço');
select extensions.ok((select not enabled from private.eva_feature_flag_defaults where flag_key = 'eva.gateway_charge_sync'), 'flag nasce desligada');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- Tudo desligado: nem reserva nem conta atendida.
select extensions.is(pg_temp.reserve('REF-1')->>'status', 'DISABLED', 'sem flag não reserva');
select extensions.is(private.eva_gateway_account_served(pg_temp.account()), false, 'conta não atendida');
select extensions.is((select count(*)::int from private.eva_gateway_charges), 0, 'nada gravado');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('97330000-0000-4000-8000-0000000000e1', 'eva.paglog_gateway', true),
  ('97330000-0000-4000-8000-0000000000e1', 'eva.gateway_event_processing', true),
  ('97330000-0000-4000-8000-0000000000e1', 'eva.gateway_charge_sync', true);

select extensions.is(pg_temp.reserve('REF-1')->>'status', 'DISABLED', 'provedor desligado não reserva');

update private.eva_billing_providers set enabled = true where code = 'paglog';

select extensions.is(private.eva_gateway_account_served(pg_temp.account()), false, 'conta em rascunho não é atendida');

update private.eva_billing_accounts set status = 'active' where id = pg_temp.account();

select extensions.is(private.eva_gateway_account_served(pg_temp.account()), true, 'conta atendida com tudo ligado');
select extensions.is((public.eva_payment_route_inputs('MOBIPEDIDOS', 'SUBSCRIPTION', '97330000-0000-4000-8000-0000000000e1', 'production')
  -> 'accounts' -> 0 ->> 'eventsServed'), 'true', 'retrato da rota traz eventsServed');

-- Uma referência, um envio.
select extensions.is(pg_temp.reserve('REF-1')->>'status', 'RESERVED', 'primeira reserva');
select extensions.is(pg_temp.reserve('REF-1')->>'status', 'DISPATCHING', 'repetir não autoriza outro envio');
select extensions.is(pg_temp.reserve('REF-1', '1000')->>'status', 'CONFLICT', 'mesma referência com outro valor');

-- Resultado incerto trava e abre alerta, e não libera outro envio.
select extensions.is(public.eva_gateway_charge_finish(
  (select id from private.eva_gateway_charges where external_reference = 'REF-1'), 'UNCERTAIN')->>'status',
  'REVIEW', 'incerto vai para conferência');
select extensions.is(pg_temp.reserve('REF-1')->>'status', 'REVIEW', 'travada não libera envio');
select extensions.is((select count(*)::int from public.eva_data_quality_issues
  where entity_type = 'finance.gateway_charge' and issue_code = 'cobranca_travada'
    and evidence->>'motivo' = 'gateway_charge_outcome_unknown'), 1, 'alerta aberto');

-- Envio sem resultado gravado: a varredura trava.
select pg_temp.reserve('REF-2');
update private.eva_gateway_charges set created_at = now() - interval '1 hour' where external_reference = 'REF-2';
select extensions.is(public.eva_gateway_charge_sync_due('paglog', 10)->'items', '[]'::jsonb, 'nada aberto ainda');
select extensions.is((select status from private.eva_gateway_charges where external_reference = 'REF-2'), 'REVIEW', 'envio perdido vai para conferência');

-- Cobrança aberta: entra no lote, reservada, uma vez.
select pg_temp.reserve('REF-3');
select extensions.is(public.eva_gateway_charge_finish(
  (select id from private.eva_gateway_charges where external_reference = 'REF-3'), 'OPEN',
  '{"externalChargeId":"inv-3","paymentUrl":"https://pay.example.invalid/3"}'::jsonb)->>'status', 'OPEN', 'cobrança aberta');
update private.eva_gateway_charges set next_sync_at = now() - interval '1 minute' where external_reference = 'REF-3';
select extensions.is(jsonb_array_length(public.eva_gateway_charge_sync_due('paglog', 10)->'items'), 1, 'aberta entra no lote');
select extensions.is(public.eva_gateway_charge_sync_due('paglog', 10)->'items', '[]'::jsonb, 'reservada não volta na mesma hora');

-- Falha de leitura adia, sem fechar.
select extensions.is(public.eva_gateway_charge_sync_note(
  (select id from private.eva_gateway_charges where external_reference = 'REF-3'), 'FAILED', 'charge_read_failed')->>'status', 'OPEN', 'falha mantém aberta');
select extensions.is((select sync_failures from private.eva_gateway_charges where external_reference = 'REF-3'), 1, 'falha contada');

-- Valor diferente do cobrado não vira evento.
select pg_temp.reserve('REF-4');
select public.eva_gateway_charge_finish((select id from private.eva_gateway_charges where external_reference = 'REF-4'), 'OPEN',
  '{"externalChargeId":"inv-4"}'::jsonb);
select extensions.is(public.eva_gateway_charge_sync_deliver((select id from private.eva_gateway_charges where external_reference = 'REF-4'),
  pg_temp.canonical((select id from private.eva_gateway_charges where external_reference = 'REF-4'), 'PAYMENT_CONFIRMED', 'inv-4', '1'))->>'status',
  'REVIEW', 'valor divergente trava');

-- Evento uma vez por cobrança e status, e a baixa pelo caminho normal.
select extensions.is(public.eva_gateway_charge_sync_deliver((select id from private.eva_gateway_charges where external_reference = 'REF-3'),
  pg_temp.canonical((select id from private.eva_gateway_charges where external_reference = 'REF-3'), 'PAYMENT_CONFIRMED', 'inv-3'))->>'delivered',
  'true', 'evento entregue');
select extensions.is(public.eva_gateway_charge_sync_deliver((select id from private.eva_gateway_charges where external_reference = 'REF-3'),
  pg_temp.canonical((select id from private.eva_gateway_charges where external_reference = 'REF-3'), 'PAYMENT_CONFIRMED', 'inv-3'))->>'delivered',
  'false', 'releitura não duplica');
select extensions.is((select count(*)::int from private.eva_event_inbox where event_type = 'gateway.charge.synced'), 1, 'um evento na caixa');
select extensions.is((select status from private.eva_gateway_charges where external_reference = 'REF-3'), 'PAID', 'cobrança sai do lote');

select extensions.is(public.eva_gateway_event_claim('paglog', 10)->'events'->0->>'origin', 'sync', 'caixa diz a origem');
select extensions.is(public.eva_gateway_event_finish(
  (select id from private.eva_event_inbox where event_type = 'gateway.charge.synced'), 'PROCESSED', null,
  pg_temp.canonical((select id from private.eva_gateway_charges where external_reference = 'REF-3'), 'PAYMENT_CONFIRMED', 'inv-3'),
  'charge_settlement')->>'settled', 'true', 'baixa aplicada');
select extensions.is((select count(*)::int from private.eva_gateway_charge_settlements), 1, 'uma baixa');
select extensions.is((select count(*)::int from public.eva_data_quality_issues
  where entity_type = 'finance.gateway_settlement' and evidence->>'motivo' = 'gateway_settlement_unlinked'), 1,
  'baixa sem recebível abre alerta');

select extensions.throws_ok(
  $$select public.eva_gateway_charge_sync_note(gen_random_uuid(), 'FAILED', 'Motivo Livre')$$,
  '22023', 'eva_gateway_charge_invalid_note', 'motivo é código, nunca texto do provedor');

select * from extensions.finish();
rollback;
