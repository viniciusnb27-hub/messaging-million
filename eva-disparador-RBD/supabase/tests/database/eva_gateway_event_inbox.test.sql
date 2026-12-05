-- 20261107120000_eva_gateway_event_inbox. Sintético; tudo volta no rollback.
-- Caixa de eventos de gateway: corpo guardado sem acesso direto, flags desligadas, duplicado sem
-- efeito duplicado, provedor desligado sem baixa e rodada geral sem tocar nas fontes de provedor.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id, name, slug, active) values
  ('97320000-0000-4000-8000-0000000000e1', 'Caixa Gateway', 'caixa-gateway', true);
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, gateway,
  environment, account_ref, api_key_vault_name, webhook_token_sha256)
values ('97320000-0000-4000-8000-0000000000c1', '97320000-0000-4000-8000-0000000000e1', 'customer',
  '11222333000181', 'Caixa Gateway Ltda', 'paglog', 'production', 'acc-caixa-gw',
  'eva_gateway/paglog/production/97320000-aaaa',
  encode(extensions.digest('fixture-gateway-token-0001', 'sha256'), 'hex'));

create temp table gw_body(name text primary key, raw bytea) on commit drop;
grant all on gw_body to public;
insert into gw_body values
  ('one', convert_to('{"qualquer":"formato","nome":"Fulana"}', 'UTF8')),
  ('two', convert_to('corpo-que-nao-e-json', 'UTF8')),
  ('three', convert_to('terceiro-corpo', 'UTF8'));

create function pg_temp.receive(p_name text, p_token text default 'fixture-gateway-token-0001')
returns jsonb language sql as $$
  select public.eva_gateway_event_receive('paglog', 'acc-caixa-gw',
    encode(extensions.digest(p_token, 'sha256'), 'hex'),
    encode(extensions.digest(b.raw, 'sha256'), 'hex'), encode(b.raw, 'base64'),
    '{"x-provider-signature":"fixture"}'::jsonb)
  from gw_body b where b.name = p_name;
$$;

create function pg_temp.event_id(p_name text) returns uuid language sql as $$
  select e.event_id from private.eva_gateway_event_envelopes e
    join gw_body b on b.raw = e.raw_body where b.name = p_name;
$$;

create function pg_temp.canonical(p_event text, p_type text, p_charge text, p_amount text default '3990')
returns jsonb language sql as $$
  select jsonb_build_object('eventId', p_event, 'eventType', p_type, 'externalChargeId', p_charge,
    'occurredAt', '2026-11-05T12:00:00Z', 'amountCents', p_amount);
$$;

-- Superfície.
select extensions.ok(not has_table_privilege('authenticated', 'private.eva_gateway_event_envelopes', 'SELECT'), 'authenticated não lê o corpo');
select extensions.ok(not has_table_privilege('service_role', 'private.eva_gateway_event_envelopes', 'SELECT'), 'service_role não lê o corpo direto');
select extensions.ok(not has_table_privilege('service_role', 'private.eva_gateway_charge_settlements', 'INSERT'), 'baixa só pela RPC');
select extensions.ok((select relrowsecurity and relforcerowsecurity from pg_class
  where oid = 'private.eva_gateway_event_envelopes'::regclass), 'RLS ligada e forçada no corpo');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_gateway_event_receive(text,text,text,text,text,jsonb)', 'EXECUTE'), 'entrada só de serviço');
select extensions.ok(not has_function_privilege('anon', 'public.eva_gateway_event_claim(text,integer)', 'EXECUTE'), 'leitura só de serviço');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_gateway_event_finish(uuid,text,text,jsonb,text)', 'EXECUTE'), 'fechamento só de serviço');
select extensions.ok((select not enabled from private.eva_feature_flag_defaults where flag_key = 'eva.gateway_event_processing'), 'flag nasce desligada');
select extensions.is((select kind from private.eva_event_sources where code = 'paglog'), 'provider', 'provedor tem fonte própria');
select extensions.is((select count(*)::int from private.eva_event_sources where code = 'asaas'), 0, 'Asaas segue na caixa dele');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- Flag do provedor desligada: nada é gravado.
select extensions.is(pg_temp.receive('one')->>'reason', 'disabled', 'flag do provedor desligada');
select extensions.is((select count(*)::int from private.eva_gateway_event_envelopes), 0, 'nada gravado sem flag');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('97320000-0000-4000-8000-0000000000e1', 'eva.paglog_gateway', true);

select extensions.is(pg_temp.receive('one', 'fixture-token-errado-0001')->>'reason', 'unauthorized', 'token errado');
select extensions.is(public.eva_gateway_event_receive('paglog', 'acc-caixa-gw',
  encode(extensions.digest('fixture-gateway-token-0001', 'sha256'), 'hex'), repeat('0', 64),
  encode('x'::bytea, 'base64'), '{}'::jsonb)->>'reason', 'invalid', 'hash que não bate com o corpo');

-- Corpo guardado em bytes exatos, mesmo fora de JSON; repetição não grava de novo.
select extensions.is(pg_temp.receive('one')->>'duplicate', 'false', 'primeiro recebimento');
select extensions.is(pg_temp.receive('one')->>'duplicate', 'true', 'mesmo corpo é duplicado');
select extensions.is(pg_temp.receive('two')->>'accepted', 'true', 'formato desconhecido é guardado');
select extensions.is(pg_temp.receive('three')->>'accepted', 'true', 'terceiro evento');
select extensions.is((select count(*)::int from private.eva_gateway_event_envelopes), 3, 'um envelope por corpo');
select extensions.is((select e.raw_body from private.eva_gateway_event_envelopes e where e.event_id = pg_temp.event_id('two')),
  (select raw from gw_body where name = 'two'), 'bytes exatos');
select extensions.is((select i.status from private.eva_event_inbox i where i.id = pg_temp.event_id('one')), 'RECEIVED', 'evento pendente');
select extensions.ok((select not (i.payload::text like '%Fulana%') from private.eva_event_inbox i where i.id = pg_temp.event_id('one')),
  'corpo fora da caixa geral');

-- Rodada geral da caixa não toca em fonte de provedor.
select extensions.is(public.eva_event_inbox_process(null, 100)->>'ignored', '0', 'rodada geral não marca IGNORED');
select extensions.is((select i.status from private.eva_event_inbox i where i.id = pg_temp.event_id('one')), 'RECEIVED', 'segue pendente depois da rodada geral');

-- Flag de processamento desligada: nada é lido.
select extensions.is(public.eva_gateway_event_claim('paglog', 10)->'events', '[]'::jsonb, 'sem flag nada é lido');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('97320000-0000-4000-8000-0000000000e1', 'eva.gateway_event_processing', true);

select extensions.is(jsonb_array_length(public.eva_gateway_event_claim('paglog', 10)->'events'), 3, 'com flag os eventos são lidos');
select extensions.is(public.eva_gateway_event_claim('paglog', 10)->'events', '[]'::jsonb, 'evento reservado não volta na mesma hora');

-- Adapter bloqueado: pendente, sem baixa, sem virar DEAD.
select extensions.is(public.eva_gateway_event_finish(pg_temp.event_id('one'), 'WAITING', 'provider_adapter_blocked')->>'status', 'WAITING', 'adapter bloqueado fica pendente');
update private.eva_event_inbox set attempts = 100, received_at = now() - interval '30 days' where id = pg_temp.event_id('one');
select extensions.is(public.eva_gateway_event_finish(pg_temp.event_id('one'), 'WAITING', 'provider_adapter_blocked')->>'status', 'WAITING', 'pendente não vence');

-- Provedor desligado: nem com evento verificado há baixa.
select extensions.is(public.eva_gateway_event_finish(pg_temp.event_id('one'), 'PROCESSED', null,
  pg_temp.canonical('evt-1', 'PAYMENT_CONFIRMED', 'charge-1'), 'charge_settlement')->>'status', 'WAITING', 'provedor desligado não baixa');
select extensions.is((select last_error from private.eva_event_inbox where id = pg_temp.event_id('one')), 'provider_disabled', 'motivo registrado');
select extensions.is((select count(*)::int from private.eva_gateway_charge_settlements), 0, 'nenhuma baixa com provedor desligado');

update private.eva_billing_providers set enabled = true where code = 'paglog';

-- Baixa só de cobrança emitida pela conta (20261107140000).
insert into private.eva_gateway_charges(provider_key, billing_account_id, empresa_id, external_reference,
  external_charge_id, amount_cents, due_date, method, status, next_sync_at)
values ('paglog', '97320000-0000-4000-8000-0000000000c1', '97320000-0000-4000-8000-0000000000e1',
  'REF-CAIXA-1', 'charge-1', 3990, '2026-11-20', 'PIX', 'OPEN', now());

-- Baixa uma vez só.
select extensions.is(public.eva_gateway_event_finish(pg_temp.event_id('one'), 'PROCESSED', null,
  pg_temp.canonical('evt-1', 'PAYMENT_CONFIRMED', 'charge-1'), 'charge_settlement')->>'settled', 'true', 'baixa aplicada');
select extensions.is(public.eva_gateway_event_finish(pg_temp.event_id('one'), 'PROCESSED', null,
  pg_temp.canonical('evt-1', 'PAYMENT_CONFIRMED', 'charge-1'), 'charge_settlement')->>'settled', 'false', 'evento fechado não baixa de novo');
select extensions.is(public.eva_gateway_event_finish(pg_temp.event_id('two'), 'PROCESSED', null,
  pg_temp.canonical('evt-1', 'PAYMENT_CONFIRMED', 'charge-9'), 'charge_settlement')->>'status', 'IGNORED', 'mesmo id do provedor com outro corpo');
select extensions.is(public.eva_gateway_event_finish(pg_temp.event_id('three'), 'PROCESSED', null,
  pg_temp.canonical('evt-3', 'PAYMENT_SETTLED', 'charge-1'), 'charge_settlement')->>'status', 'IGNORED', 'mesma cobrança não baixa duas vezes');
select extensions.is((select count(*)::int from private.eva_gateway_charge_settlements), 1, 'uma baixa só');
select extensions.is((select amount_cents from private.eva_gateway_charge_settlements), 3990::bigint, 'valor em centavos');

select extensions.throws_ok(
  $$select public.eva_gateway_event_finish(gen_random_uuid(), 'WAITING', 'Motivo Livre')$$,
  '22023', 'eva_gateway_event_invalid_finish', 'motivo é código, nunca texto do provedor');

select * from extensions.finish();
rollback;
