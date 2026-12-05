-- 20261107140000_eva_gateways_stark_c6. Sintético; tudo volta no rollback.
-- Stark e C6 nascem desligados (provedor, catálogo, flags) e o token composto não vaza pedaço do segredo.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('97410000-0000-4000-8000-0000000000a1', 'gateway-sc-owner@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('97410000-0000-4000-8000-0000000000a1', 'Dono Stark C6', true)
on conflict (id) do update set active = true, name = excluded.name;
insert into public.user_roles(user_id, role) values
  ('97410000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97410000-0000-4000-8000-0000000000a1', 'Synthetic stark c6 test')
on conflict (singleton) do update set user_id = excluded.user_id, active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('97410000-0000-4000-8000-0000000000e1', 'Stark C6 A', 'stark-c6-a', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active, permissions) values
  ('97410000-0000-4000-8000-0000000000e1', '97410000-0000-4000-8000-0000000000a1', 'admin', true, '{}');
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name) values
  ('97410000-0000-4000-8000-0000000000e1', '11222333000181', 'Stark C6 A Ltda');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('97410000-0000-4000-8000-0000000000e1', 'eva.gateway_por_empresa', true)
on conflict (empresa_id, flag_key) do update set enabled = true;

-- ── Superfície: tudo desligado ──────────────────────────────────────────────────────────────
select extensions.is((select count(*)::int from private.eva_billing_providers
  where code in ('stark', 'c6') and not enabled), 2, 'Stark e C6 são provedores desligados');
select extensions.ok((select count(*) = 2 and bool_and(lifecycle_state = 'disabled' and not external_calls_enabled)
  from public.eva_finance_gateway_provider_catalog where provider_key in ('stark', 'c6')),
  'Stark e C6 no catálogo, disabled e sem chamadas externas');
select extensions.is((select count(*)::int from private.eva_feature_flag_defaults
  where flag_key in ('eva.stark_gateway', 'eva.c6_gateway') and not enabled), 2, 'flags nascem desligadas');
select extensions.is((select count(*)::int from private.eva_event_sources
  where code in ('stark', 'c6') and kind = 'provider' and billing_provider = code), 2,
  'fonte de evento por provedor');
select extensions.lives_ok($$select 1 from public.eva_finance_gateway_provider_catalog
  where provider_key in ('asaas', 'paglog', 'stark', 'c6', 'mercado_pago')$$, 'catálogo segue legível');
select extensions.ok(
  (select pg_catalog.pg_get_constraintdef(c.oid) like '%stark%' and pg_catalog.pg_get_constraintdef(c.oid) like '%paglog%'
     and pg_catalog.pg_get_constraintdef(c.oid) like '%c6%' and pg_catalog.pg_get_constraintdef(c.oid) like '%asaas%'
   from pg_catalog.pg_constraint c
   where c.conname = 'eva_finance_gateway_provider_catalog_provider_key_check'),
  'CHECK do catálogo aceita os quatro');
select extensions.ok(not has_function_privilege('anon', 'public.eva_gateway_token_save(uuid,uuid,text,text)', 'EXECUTE'),
  'anon não grava token');
select extensions.ok(has_function_privilege('authenticated', 'public.eva_gateway_token_save(uuid,uuid,text,text)', 'EXECUTE'),
  'Diretoria grava pela RPC');
select extensions.is((select p.proconfig from pg_proc p where p.oid = 'public.eva_gateway_token_save(uuid,uuid,text,text)'::regprocedure),
  array['search_path=""'], 'token_save com search_path vazio');

-- ── Contas e token ──────────────────────────────────────────────────────────────────────────
create temp table gw_ids(name text primary key, id uuid) on commit drop;
grant all on gw_ids to public;
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97410000-0000-4000-8000-0000000000a1"}', true);
insert into gw_ids select 'stark', (public.eva_billing_account_upsert('97410000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('ownerKind', 'customer', 'gateway', 'stark', 'legalDocument', '11222333000181',
    'legalName', 'Stark C6 A Ltda', 'environment', 'sandbox', 'accountRef', 'acc-sc-stark',
    'apiKeyVaultName', 'eva_gateway/stark/sandbox/97410000-0000-4000-8000-0000000000e1-bbbb0001'),
  'Conta Stark sandbox')->>'id')::uuid;
insert into gw_ids select 'c6', (public.eva_billing_account_upsert('97410000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('ownerKind', 'customer', 'gateway', 'c6', 'legalDocument', '11222333000181',
    'legalName', 'Stark C6 A Ltda', 'environment', 'sandbox', 'accountRef', 'acc-sc-c6',
    'apiKeyVaultName', 'eva_gateway/c6/sandbox/97410000-0000-4000-8000-0000000000e1-bbbb0002'),
  'Conta C6 sandbox')->>'id')::uuid;
insert into gw_ids select 'asaas', (public.eva_billing_account_upsert('97410000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('ownerKind', 'customer', 'gateway', 'asaas', 'legalDocument', '11222333000181',
    'legalName', 'Stark C6 A Ltda', 'environment', 'sandbox', 'accountRef', 'acc-sc-asaas',
    'apiKeyVaultName', 'eva_gateway/asaas/sandbox/97410000-0000-4000-8000-0000000000e1-bbbb0003'),
  'Conta Asaas sandbox')->>'id')::uuid;
select extensions.is((select count(*)::int from gw_ids where id is not null), 3, 'contas Stark, C6 e Asaas cadastradas');

select extensions.throws_ok(format($$select public.eva_billing_account_set_status(%L, 'active', 'Ligar Stark')$$,
  (select id from gw_ids where name = 'stark')),
  '55000', 'eva_billing_account_provider_disabled', 'conta Stark não ativa com o provedor desligado');
select extensions.throws_ok(format($$select public.eva_billing_account_set_status(%L, 'active', 'Ligar C6')$$,
  (select id from gw_ids where name = 'c6')),
  '55000', 'eva_billing_account_provider_disabled', 'conta C6 não ativa com o provedor desligado');

-- Segredo composto (JSON compacto): maior que 4096 passa para Stark/C6 e a impressão não é pedaço dele.
select extensions.lives_ok(format($$select public.eva_gateway_token_save('97410000-0000-4000-8000-0000000000e1', %L,
  %L, 'Credenciais Stark')$$, (select id from gw_ids where name = 'stark'),
  '{"accessId":"project/5656565656565656","privateKey":"' || repeat('QUJD', 1500) || 'SEGREDOFIM"}'),
  'Stark aceita segredo composto grande');
select extensions.isnt((select a->'secret'->>'last4' from jsonb_array_elements(
     public.eva_gateway_contas('97410000-0000-4000-8000-0000000000e1')->'empresas') e,
     jsonb_array_elements(e->'accounts') a
   where a->>'id' = (select id::text from gw_ids where name = 'stark')),
  '"}', 'last4 da Stark não é o fim do segredo');
select extensions.ok((select a->'secret'->>'last4' ~ '^[0-9a-f]{4}$' from jsonb_array_elements(
     public.eva_gateway_contas('97410000-0000-4000-8000-0000000000e1')->'empresas') e,
     jsonb_array_elements(e->'accounts') a
   where a->>'id' = (select id::text from gw_ids where name = 'stark')),
  'last4 da Stark é impressão digital');
select extensions.lives_ok(format($$select public.eva_gateway_token_save('97410000-0000-4000-8000-0000000000e1', %L,
  %L, 'Credenciais C6')$$, (select id from gw_ids where name = 'c6'),
  '{"clientId":"cid-123456","clientSecret":"sec-123456","certificate":"' || repeat('Q', 6000) || '","privateKey":"chave-fim"}'),
  'C6 aceita segredo composto grande');
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97410000-0000-4000-8000-0000000000e1', %L,
  %L, 'Acima do limite')$$, (select id from gw_ids where name = 'c6'), repeat('Q', 16385)),
  '22023', 'gateway_token_invalid', 'C6 recusa acima de 16384');
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97410000-0000-4000-8000-0000000000e1', %L,
  %L, 'Asaas segue em 4096')$$, (select id from gw_ids where name = 'asaas'), repeat('Q', 4097)),
  '22023', 'gateway_token_invalid', 'Asaas mantém o limite de 4096');
select extensions.is((public.eva_gateway_token_save('97410000-0000-4000-8000-0000000000e1',
  (select id from gw_ids where name = 'asaas'), 'chave-sandbox-sc-9876', 'Token Asaas')->>'last4'),
  '9876', 'Asaas segue devolvendo os 4 últimos do token');
select extensions.ok(
  public.eva_gateway_contas('97410000-0000-4000-8000-0000000000e1')::text not like '%SEGREDOFIM%'
  and public.eva_gateway_contas('97410000-0000-4000-8000-0000000000e1')::text not like '%chave-fim%',
  'leitura nunca devolve segredo');
select extensions.throws_ok(format($$select public.eva_gateway_token_save('97410000-0000-4000-8000-0000000000e1', %L,
  'com espaço no meio', 'Token inválido')$$, (select id from gw_ids where name = 'stark')),
  '22023', 'gateway_token_invalid', 'segredo com espaço recusado');
reset role;

-- ── Evento preso à conta ────────────────────────────────────────────────────────────────────
create temp table gw_body(name text primary key, raw bytea) on commit drop;
grant all on gw_body to public;
insert into gw_body values ('paid', convert_to('{"event":{"id":"1"}}', 'UTF8'));

create function pg_temp.event_id() returns uuid language sql as $$
  select e.event_id from private.eva_gateway_event_envelopes e
    join gw_body b on b.raw = e.raw_body where b.name = 'paid';
$$;

create function pg_temp.settle(p_charge text, p_amount text) returns jsonb language sql as $$
  select public.eva_gateway_event_finish(pg_temp.event_id(), 'PROCESSED', null,
    jsonb_build_object('eventId', 'stark-evt-1', 'eventType', 'PAYMENT_CONFIRMED',
      'externalChargeId', p_charge, 'occurredAt', '2026-11-06T12:00:00Z', 'amountCents', p_amount),
    'charge_settlement');
$$;

update private.eva_billing_accounts
   set webhook_token_sha256 = encode(extensions.digest('fixture-stark-token-0001', 'sha256'), 'hex')
 where id = (select id from gw_ids where name = 'stark');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('97410000-0000-4000-8000-0000000000e1', 'eva.stark_gateway', true),
  ('97410000-0000-4000-8000-0000000000e1', 'eva.gateway_event_processing', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
update private.eva_billing_providers set enabled = true where code = 'stark';

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is((select public.eva_gateway_event_receive('stark', 'acc-sc-stark',
    encode(extensions.digest('fixture-stark-token-0001', 'sha256'), 'hex'),
    encode(extensions.digest(b.raw, 'sha256'), 'hex'), encode(b.raw, 'base64'),
    '{"digital-signature":"fixture"}'::jsonb)->>'accepted' from gw_body b),
  'true', 'evento da Stark guardado');

create temp table gw_claimed on commit drop as
  select public.eva_gateway_event_claim('stark', 10)->'events'->0 as event;
select extensions.is((select event->>'accountRef' from gw_claimed), 'acc-sc-stark',
  'a leitura diz a conta do evento');
select extensions.is((select event->>'environment' from gw_claimed), 'sandbox',
  'a leitura diz o ambiente da conta');

select extensions.is(pg_temp.settle('invoice/1', '5000')->>'status', 'WAITING',
  'cobrança que a conta não emitiu fica esperando');
select extensions.is((select last_error from private.eva_event_inbox where id = pg_temp.event_id()),
  'gateway_charge_unknown', 'motivo: cobrança desconhecida');

insert into private.eva_gateway_charges(provider_key, billing_account_id, empresa_id, external_reference,
  external_charge_id, amount_cents, due_date, method, status, next_sync_at)
select 'c6', g.id, '97410000-0000-4000-8000-0000000000e1', 'REF-OUTRA-CONTA', 'invoice/2', 5000,
  '2026-11-20', 'PIX', 'OPEN', now() from gw_ids g where g.name = 'c6';
select extensions.is(pg_temp.settle('invoice/2', '5000')->>'status', 'WAITING',
  'cobrança de outra conta da mesma empresa não baixa');

insert into private.eva_gateway_charges(provider_key, billing_account_id, empresa_id, external_reference,
  external_charge_id, amount_cents, due_date, method, status, next_sync_at)
select 'stark', g.id, '97410000-0000-4000-8000-0000000000e1', 'REF-STARK-1', 'invoice/1', 5000,
  '2026-11-20', 'PIX', 'OPEN', now() from gw_ids g where g.name = 'stark';
select extensions.is(pg_temp.settle('invoice/1', '4000')->>'status', 'WAITING',
  'valor diferente do emitido fica esperando');
select extensions.is((select last_error from private.eva_event_inbox where id = pg_temp.event_id()),
  'gateway_charge_amount_mismatch', 'motivo: valor diferente');
select extensions.is((select count(*)::int from private.eva_gateway_charge_settlements
  where external_charge_id in ('invoice/1', 'invoice/2')), 0, 'nenhuma baixa na trava');

select extensions.is(pg_temp.settle('invoice/1', '5000')->>'settled', 'true',
  'cobrança da conta com o mesmo valor dá baixa');
select extensions.is((select count(*)::int from private.eva_gateway_charge_settlements
  where external_charge_id = 'invoice/1'), 1, 'uma baixa só');

-- ── Token: vale a Diretoria da dona da conta ────────────────────────────────────────────────
-- O dono único tem '*' em toda empresa, então a recusa real por empresa não aparece com ele: aqui a
-- regra é trocada, só neste teste, para provar que a empresa conferida é a da conta.
insert into public.crm_empresas(id, name, slug, active) values
  ('97410000-0000-4000-8000-0000000000e2', 'Stark C6 B', 'stark-c6-b', true);
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, gateway,
  environment, account_ref, api_key_vault_name)
values ('97410000-0000-4000-8000-0000000000c2', '97410000-0000-4000-8000-0000000000e2', 'customer',
  '11222333000181', 'Stark C6 B Ltda', 'stark', 'sandbox', 'acc-sc-stark-b',
  'eva_gateway/stark/sandbox/97410000-0000-4000-8000-0000000000e2-bbbb0009');
create or replace function private.eva_gateway_assert_diretoria(p_empresa_id uuid)
returns uuid language plpgsql stable security definer set search_path = '' as $$
begin
  if p_empresa_id = '97410000-0000-4000-8000-0000000000e2' then
    raise exception 'gateway_diretoria_required' using errcode = '42501';
  end if;
  return auth.uid();
end;
$$;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97410000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;
select extensions.throws_ok($$select public.eva_gateway_token_save('97410000-0000-4000-8000-0000000000e1',
  '97410000-0000-4000-8000-0000000000c2', 'token-de-outra-empresa-1234', 'Conta de outra empresa')$$,
  '42501', 'gateway_diretoria_required', 'empresa própria não abre a conta de outra');
reset role;
select extensions.is((select count(*)::int from private.eva_billing_account_secrets
  where billing_account_id = '97410000-0000-4000-8000-0000000000c2'), 0, 'nenhum segredo gravado');

select * from extensions.finish();
rollback;
