-- Base da Yatta API: grants, RLS, segredo no Vault e isolamento entre parceiros e ambientes.
begin;

create extension if not exists pgtap with schema extensions;

select plan(43);

-- Tabelas privadas, com RLS e sem acesso direto.
select has_table('private', 'eva_api_webhook_endpoints', 'destinos ficam em private');
select has_table('private', 'eva_api_events', 'eventos ficam em private');
select has_table('private', 'eva_api_webhook_deliveries', 'entregas ficam em private');
select has_table('private', 'eva_api_usage_counters', 'uso fica em private');
select ok(
  (select bool_and(relrowsecurity) from pg_class where oid in (
    'private.eva_api_webhook_endpoints'::regclass,
    'private.eva_api_events'::regclass,
    'private.eva_api_webhook_deliveries'::regclass,
    'private.eva_api_usage_counters'::regclass)),
  'as quatro tabelas têm RLS'
);
select ok(
  not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role)
    cross join unnest(array[
      'private.eva_api_webhook_endpoints', 'private.eva_api_events',
      'private.eva_api_webhook_deliveries', 'private.eva_api_usage_counters']) t(tbl)
    where has_table_privilege(r.role, t.tbl, 'SELECT')
       or has_table_privilege(r.role, t.tbl, 'INSERT')),
  'ninguém lê nem grava direto nas tabelas'
);
select ok(
  not exists (select 1 from information_schema.columns
    where table_schema = 'private' and table_name = 'eva_api_webhook_endpoints'
      and column_name in ('secret', 'secret_hash', 'secret_plain')),
  'a tabela de destinos guarda só o id do segredo no Vault'
);

-- RPCs públicas: só service_role (a Edge).
select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname in (
      'eva_api_core_me', 'eva_api_webhook_endpoint_list', 'eva_api_webhook_endpoint_get',
      'eva_api_webhook_endpoint_create', 'eva_api_webhook_endpoint_update',
      'eva_api_webhook_endpoint_delete', 'eva_api_webhook_endpoint_rotate_secret',
      'eva_api_webhook_endpoint_test', 'eva_api_event_list', 'eva_api_event_redeliver',
      'eva_api_usage_get', 'eva_api_webhook_deliveries_claim', 'eva_api_webhook_delivery_finish')
      and p.prosecdef
      and has_function_privilege('service_role', p.oid, 'EXECUTE')
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
      and not has_function_privilege('anon', p.oid, 'EXECUTE')),
  13,
  'as 13 RPCs da base são DEFINER e só service_role executa'
);

-- Helpers privados: ninguém de fora chama, nem a Edge.
select ok(
  not exists (select 1 from unnest(array[
      'private.eva_api_event_emit(uuid,text,jsonb,text,uuid)',
      'private.eva_api_usage_record(uuid,text,text,bigint,text,text,text)',
      'private.eva_api_webhook_secret_read(uuid)',
      'private.eva_api_webhook_secret_store(uuid,text)',
      'private.eva_api_webhook_secret_drop(uuid)',
      'private.eva_api_core_client(uuid,uuid)']) f(sig)
    cross join unnest(array['anon', 'authenticated', 'service_role']) r(role)
    where has_function_privilege(r.role, f.sig, 'EXECUTE')),
  'emit, uso, cofre e recorte são internos'
);

select is(
  (select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('public', 'private')
      and (p.proname like 'eva_api_webhook_%' or p.proname like 'eva_api_event_%'
        or p.proname like 'eva_api_usage_%' or p.proname like 'eva_api_core_%')
      and not coalesce(p.proconfig @> array['search_path=""'], false)),
  0,
  'toda função nova tem search_path vazio'
);

-- Cenário: tenant com dois parceiros; A tem credencial de produção e de sandbox.
insert into public.crm_empresas (id, name, slug)
values ('a1000000-0000-4000-8000-000000000001', 'Tenant API core', 'tenant-api-core-test');
insert into private.eva_api_partners (id, empresa_id, name) values
  ('a2000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001', 'Parceiro A'),
  ('a2000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001', 'Parceiro B');
insert into private.eva_api_clients (
  id, empresa_id, partner_id, partner_name, environment, client_id, secret_hash, secret_last4,
  scopes, status, created_by)
values
  ('a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-00000000000a', 'Parceiro A', 'production', 'yat_live_core_a',
   repeat('1', 64), '1111', array['webhooks.manage', 'events.read', 'usage.read'], 'authorized',
   gen_random_uuid()),
  ('a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-00000000000b', 'Parceiro B', 'production', 'yat_live_core_b',
   repeat('2', 64), '2222', array['webhooks.manage', 'events.read', 'usage.read'], 'authorized',
   gen_random_uuid()),
  ('a3000000-0000-4000-8000-00000000005a', 'a1000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-00000000000a', 'Parceiro A', 'sandbox', 'yat_test_core_a',
   repeat('3', 64), '3333', array['webhooks.manage', 'events.read', 'usage.read'], 'authorized',
   gen_random_uuid()),
  ('a3000000-0000-4000-8000-0000000000ff', 'a1000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-00000000000a', 'Parceiro A', 'production', 'yat_live_core_pend',
   repeat('4', 64), '4444', array['webhooks.manage'], 'pending', gen_random_uuid());

create temporary table t_ctx (key text primary key, value jsonb) on commit drop;
grant all on t_ctx to service_role;

set local role service_role;

insert into t_ctx values ('create_a', public.eva_api_webhook_endpoint_create(
  'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
  'core-test-key-000001', repeat('a', 64), 'https://parceiro-a.example/hook',
  array['life.activated', 'life.activated']));

select ok(
  (select value -> 'result' ->> 'secret' like 'whsec_%' from t_ctx where key = 'create_a'),
  'criação devolve o segredo uma vez'
);
select is(
  (select value -> 'result' -> 'events' from t_ctx where key = 'create_a'),
  '["life.activated"]'::jsonb,
  'eventos repetidos viram um só'
);
select is(
  public.eva_api_webhook_endpoint_create(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    'core-test-key-000001', repeat('a', 64), 'https://parceiro-a.example/hook',
    array['life.activated']) -> 'result' ->> 'id',
  (select value -> 'result' ->> 'id' from t_ctx where key = 'create_a'),
  'mesma chave e mesmo corpo devolvem o mesmo destino'
);
select is(
  public.eva_api_webhook_endpoint_create(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    'core-test-key-000001', repeat('b', 64), 'https://outro.example/hook',
    array['life.activated']) ->> 'error',
  'idempotency_conflict',
  'mesma chave com corpo diferente é conflito'
);
select is(
  public.eva_api_webhook_endpoint_create(
    'a3000000-0000-4000-8000-0000000000ff', 'a1000000-0000-4000-8000-000000000001',
    'core-test-key-000009', repeat('a', 64), 'https://parceiro-a.example/hook',
    array['life.activated']) ->> 'error',
  'client_not_found',
  'credencial pendente não cria destino'
);
select is(
  public.eva_api_webhook_endpoint_create(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    'core-test-key-000002', repeat('c', 64), 'http://parceiro-a.example/hook',
    array['life.activated']) ->> 'error',
  'url_invalid',
  'o banco também recusa URL sem https'
);

-- Isolamento entre parceiros.
select is(
  jsonb_array_length(public.eva_api_webhook_endpoint_list(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001', 50, null)
    -> 'data'),
  0,
  'B não lista destino de A'
);
select is(
  public.eva_api_webhook_endpoint_get(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a')) ->> 'error',
  'endpoint_not_found',
  'B não lê destino de A'
);
select is(
  public.eva_api_webhook_endpoint_update(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a'),
    'core-test-key-b00001', repeat('d', 64), null, null, false) ->> 'error',
  'endpoint_not_found',
  'B não altera destino de A'
);
select is(
  public.eva_api_webhook_endpoint_rotate_secret(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a'),
    'core-test-key-b00002', repeat('e', 64)) ->> 'error',
  'endpoint_not_found',
  'B não troca o segredo de A'
);
select is(
  public.eva_api_webhook_endpoint_test(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a'),
    'core-test-key-b00003', repeat('f', 64)) ->> 'error',
  'endpoint_not_found',
  'B não testa destino de A'
);
select is(
  public.eva_api_webhook_endpoint_delete(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a')) ->> 'error',
  'endpoint_not_found',
  'B não remove destino de A'
);
select is(
  public.eva_api_webhook_endpoint_list(
    'a3000000-0000-4000-8000-00000000000b', '99999999-0000-4000-8000-000000000001', 50, null)
    ->> 'error',
  'client_not_found',
  'credencial em outro tenant não vale'
);

-- Isolamento entre ambientes do mesmo parceiro.
select is(
  jsonb_array_length(public.eva_api_webhook_endpoint_list(
    'a3000000-0000-4000-8000-00000000005a', 'a1000000-0000-4000-8000-000000000001', 50, null)
    -> 'data'),
  0,
  'a credencial de sandbox de A não vê destino de produção'
);

-- Leitura e lista nunca levam segredo.
select ok(
  not (public.eva_api_webhook_endpoint_get(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a')) -> 'result'
    ? 'secret'),
  'leitura não devolve segredo'
);
select ok(
  not (public.eva_api_webhook_endpoint_list(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001', 50, null)
    -> 'data' -> 0 ? 'secret'),
  'lista não devolve segredo'
);

-- Eventos: emit grava entrega só para o destino do parceiro dono.
reset role;
insert into t_ctx values ('event_a', to_jsonb(private.eva_api_event_emit(
  'a2000000-0000-4000-8000-00000000000a', 'life.activated', '{"lifeId":"x"}'::jsonb)));
insert into t_ctx values ('event_other_type', to_jsonb(private.eva_api_event_emit(
  'a2000000-0000-4000-8000-00000000000a', 'order.created', '{}'::jsonb)));

select is(
  (select count(*)::int from private.eva_api_webhook_deliveries d
    join private.eva_api_webhook_endpoints e on e.id = d.endpoint_id
    where d.event_id = (select (value #>> '{}')::uuid from t_ctx where key = 'event_a')
      and e.partner_id = 'a2000000-0000-4000-8000-00000000000a'),
  1,
  'emit cria uma entrega para o destino de A que escuta o tipo'
);
select is(
  (select count(*)::int from private.eva_api_webhook_deliveries
    where event_id = (select (value #>> '{}')::uuid from t_ctx where key = 'event_other_type')),
  0,
  'destino não recebe tipo que não assinou'
);
select ok(
  (select private.eva_api_webhook_secret_read(e.secret_id) =
      (select value -> 'result' ->> 'secret' from t_ctx where key = 'create_a')
    from private.eva_api_webhook_endpoints e
    where e.id = (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a')),
  'o segredo cifrado no Vault é o que o parceiro recebeu'
);

set local role service_role;
select is(
  jsonb_array_length(public.eva_api_event_list(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    50, null, null) -> 'data'),
  2,
  'A lista os próprios eventos'
);
select is(
  jsonb_array_length(public.eva_api_event_list(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
    50, null, null) -> 'data'),
  0,
  'B não lista eventos de A'
);
select is(
  jsonb_array_length(public.eva_api_event_list(
    'a3000000-0000-4000-8000-00000000005a', 'a1000000-0000-4000-8000-000000000001',
    50, null, null) -> 'data'),
  0,
  'sandbox de A não lista eventos de produção'
);
select is(
  public.eva_api_event_redeliver(
    'a3000000-0000-4000-8000-00000000000b', 'a1000000-0000-4000-8000-000000000001',
    (select (value #>> '{}')::uuid from t_ctx where key = 'event_a'),
    'core-test-key-b00004', repeat('a', 64)) ->> 'error',
  'event_not_found',
  'B não reenvia evento de A'
);
select is(
  (public.eva_api_event_redeliver(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    (select (value #>> '{}')::uuid from t_ctx where key = 'event_a'),
    'core-test-key-000003', repeat('a', 64)) -> 'result' ->> 'queued')::int,
  1,
  'A reenvia o próprio evento'
);

-- Despacho: o claim lê o segredo do Vault; o finish agenda nova tentativa.
insert into t_ctx values ('claim', public.eva_api_webhook_deliveries_claim(10));
select ok(
  (select bool_and(item ->> 'secret' like 'whsec_%') and count(*) >= 1
    from t_ctx, jsonb_array_elements(value) item where key = 'claim'),
  'o despacho recebe o segredo para assinar'
);
select is(
  public.eva_api_webhook_delivery_finish(
    (select (value -> 0 ->> 'deliveryId')::bigint from t_ctx where key = 'claim'),
    false, 500, 'non_2xx') ->> 'status',
  'pending',
  'falha volta para a fila com espera'
);

-- Troca de segredo guarda o anterior por 24 horas.
select ok(
  public.eva_api_webhook_endpoint_rotate_secret(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a'),
    'core-test-key-000004', repeat('a', 64)) -> 'result' ->> 'secret'
  <> (select value -> 'result' ->> 'secret' from t_ctx where key = 'create_a'),
  'a troca devolve um segredo novo'
);
reset role;
select ok(
  (select previous_secret_id is not null
      and previous_secret_expires_at between now() + interval '23 hours' and now() + interval '25 hours'
    from private.eva_api_webhook_endpoints
    where id = (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a')),
  'o segredo anterior vale por 24 horas'
);

-- Uso por parceiro.
select is(
  private.eva_api_usage_record('a2000000-0000-4000-8000-00000000000a', 'mobimedical',
    'active_lives', 5, 'production', 'add', '2026-11')
  + private.eva_api_usage_record('a2000000-0000-4000-8000-00000000000a', 'mobimedical',
    'active_lives', 7, 'production', 'add', '2026-11'),
  17::bigint,
  'add soma ao contador do mês'
);
set local role service_role;
select is(
  public.eva_api_usage_get('a3000000-0000-4000-8000-00000000000a',
    'a1000000-0000-4000-8000-000000000001', '2026-11') -> 'metrics',
  '[{"metric":"active_lives","product":"mobimedical","quantity":12}]'::jsonb,
  'A vê o próprio consumo'
);
select is(
  public.eva_api_usage_get('a3000000-0000-4000-8000-00000000000b',
    'a1000000-0000-4000-8000-000000000001', '2026-11') -> 'metrics',
  '[]'::jsonb,
  'B não vê o consumo de A'
);

-- Remoção cancela o pendente e tira o segredo do cofre.
select is(
  public.eva_api_webhook_endpoint_delete(
    'a3000000-0000-4000-8000-00000000000a', 'a1000000-0000-4000-8000-000000000001',
    (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a')) ->> 'deleted',
  'true',
  'A remove o próprio destino'
);
reset role;
select ok(
  (select private.eva_api_webhook_secret_read(secret_id) is null
      and not exists (select 1 from private.eva_api_webhook_deliveries d
        where d.endpoint_id = e.id and d.status in ('pending', 'delivering'))
    from private.eva_api_webhook_endpoints e
    where e.id = (select (value -> 'result' ->> 'id')::uuid from t_ctx where key = 'create_a')),
  'destino removido não tem segredo no cofre nem entrega pendente'
);

select * from finish();
rollback;
