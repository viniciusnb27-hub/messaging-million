-- MobiPedidos, avaliações de canal: flag, idempotência do sync, isolamento por loja,
-- resposta pelo outbox e alerta de nota baixa. Dados sintéticos, desfeitos no fim.
-- Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;
select plan(22);

create or replace function pg_temp.as_user(p_user uuid) returns void
language sql as $$
  select set_config('request.jwt.claims',
    case when p_user is null then '' else jsonb_build_object('sub', p_user, 'role', 'authenticated')::text end,
    true);
$$;

insert into pedidos.tenants (id, name, slug) values
  ('d0000000-0000-4000-8000-000000000001', 'Aval A', 'aval-a'),
  ('d0000000-0000-4000-8000-000000000002', 'Aval B', 'aval-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('d1000000-0000-4000-8000-000000000001', 'd0000000-0000-4000-8000-000000000001', 'Loja A', 'loja-aval-a'),
  ('d1000000-0000-4000-8000-000000000002', 'd0000000-0000-4000-8000-000000000002', 'Loja B', 'loja-aval-b');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('d0000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'd2000000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('d0000000-0000-4000-8000-000000000002', 'd1000000-0000-4000-8000-000000000002', 'd2000000-0000-4000-8000-000000000002', 'merchant_owner');
insert into pedidos.channel_connections (id, tenant_id, restaurant_id, channel_code, status, external_merchant_id) values
  ('d3000000-0000-4000-8000-000000000001', 'd0000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'ifood', 'active', 'merchant-aval-a'),
  ('d3000000-0000-4000-8000-000000000002', 'd0000000-0000-4000-8000-000000000002', 'd1000000-0000-4000-8000-000000000002', 'ifood', 'active', 'merchant-aval-b');

-- Flags nascem desligadas.
select is(pedidos_private.mobipedidos_reviews_flag_on(),
  false, 'flag de avaliações nasce desligada');
select throws_ok(
  $$select pedidos.mobipedidos_channel_reviews_upsert('d3000000-0000-4000-8000-000000000001', '[]')$$,
  'P0001', 'MP-CHANNEL-503-DISABLED', 'sem a flag de canais o sync recusa');
update pedidos_private.runtime_flags set enabled = true where key = 'channels_ingest_enabled';
select throws_ok(
  $$select pedidos.mobipedidos_channel_reviews_upsert('d3000000-0000-4000-8000-000000000001', '[]')$$,
  'P0001', 'MP-CHANNEL-503-REVIEWS_DISABLED', 'sem a flag de avaliações o sync recusa');
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.integration_mobipedidos_ifood_reviews';

-- Sync idempotente.
select is(pedidos.mobipedidos_channel_reviews_upsert('d3000000-0000-4000-8000-000000000001',
  '[{"external_review_id":"rv-1","rating":5,"comment":"ótimo","reviewed_at":"2026-11-01T10:00:00Z"},
    {"external_review_id":"rv-2","rating":2,"comment":"frio","reviewed_at":"2026-11-02T10:00:00Z"}]',
  '{"average_rating":3.5,"total_reviews":2}') ->> 'inserted', '2', 'primeira página grava duas avaliações');
select is(pedidos.mobipedidos_channel_reviews_upsert('d3000000-0000-4000-8000-000000000001',
  '[{"external_review_id":"rv-1","rating":5,"comment":"ótimo"},{"external_review_id":"rv-2","rating":2,"comment":"frio"}]')
  ->> 'inserted', '0', 'repetir a página não duplica');
select is((select count(*) from pedidos.channel_reviews where connection_id = 'd3000000-0000-4000-8000-000000000001'),
  2::bigint, 'uma linha por id de avaliação');
select is((select count(*) from pedidos_private.audit_log where action = 'review.low_rating'),
  1::bigint, 'nota baixa gera um registro, e só na primeira vez');
select is((select total_reviews from pedidos.channel_review_summaries where connection_id = 'd3000000-0000-4000-8000-000000000001'),
  2, 'resumo gravado');
select throws_ok(
  $$select pedidos.mobipedidos_channel_reviews_upsert('d3000000-0000-4000-8000-000000000001',
    '[{"external_review_id":"rv-x","rating":9}]')$$,
  'P0001', 'MP-CHANNEL-400-REVIEWS', 'nota fora de 1 a 5 é recusada');
select is(pedidos.mobipedidos_channel_reviews_upsert('d3000000-0000-4000-8000-000000000002',
  '[{"external_review_id":"rv-1","rating":4}]') ->> 'inserted', '1', 'mesmo id em outra loja é outra avaliação');

-- Isolamento por loja.
select pg_temp.as_user('d2000000-0000-4000-8000-000000000001');
select is(jsonb_array_length(pedidos.mobipedidos_channel_reviews_list('d1000000-0000-4000-8000-000000000001') -> 'reviews'),
  2, 'lojista A vê as próprias avaliações');
select throws_ok(
  $$select pedidos.mobipedidos_channel_reviews_list('d1000000-0000-4000-8000-000000000002')$$,
  'P0001', 'MP-CHANNEL-403-FORBIDDEN', 'lojista A não lista a loja B');
select ok((select relrowsecurity and relforcerowsecurity from pg_class where oid = 'pedidos.channel_reviews'::regclass) and exists (select 1 from pg_policies where schemaname = 'pedidos' and tablename = 'channel_reviews'), 'RLS forçada com policy por loja');

-- Resposta pelo outbox.
select is(pedidos.mobipedidos_channel_review_reply(
  (select id from pedidos.channel_reviews where external_review_id = 'rv-2'), 'Sentimos muito!') ->> 'reply_state',
  'queued', 'resposta entra na fila');
select is(pedidos.mobipedidos_channel_review_reply(
  (select id from pedidos.channel_reviews where external_review_id = 'rv-2'), 'Outra') ->> 'duplicate',
  'true', 'segunda resposta não duplica o comando');
select throws_ok(
  $$select pedidos.mobipedidos_channel_review_reply(
    (select id from pedidos.channel_reviews where external_review_id = 'rv-1'
      and connection_id = 'd3000000-0000-4000-8000-000000000001'), '   ')$$,
  'P0001', 'MP-CHANNEL-400-REPLY_TEXT', 'texto vazio é recusado');
select pg_temp.as_user('d2000000-0000-4000-8000-000000000002');
select throws_ok(
  $$select pedidos.mobipedidos_channel_review_reply(
    (select id from pedidos.channel_reviews where external_review_id = 'rv-1'
      and connection_id = 'd3000000-0000-4000-8000-000000000001'), 'x')$$,
  'P0001', 'MP-CHANNEL-403-FORBIDDEN', 'lojista B não responde avaliação da loja A');
select pg_temp.as_user(null);
select is((select count(*) from pedidos_private.outbox_events where event_type = 'mobipedidos.channel.review_reply.v1'),
  1::bigint, 'um comando de resposta no outbox');
select is((select string_agg(x -> 'payload' ->> 'external_merchant_id', ',')
  from jsonb_array_elements(pedidos.mobipedidos_channel_reviews_claim_replies(10, 60)) x),
  'merchant-aval-a', 'claim entrega o comando com o merchant da loja');
select is(pedidos.mobipedidos_channel_reviews_finish_reply(
  (select id from pedidos_private.outbox_events where event_type = 'mobipedidos.channel.review_reply.v1'), true) ->> 'status',
  'delivered', 'entrega marca o comando');
select is((select reply_state from pedidos.channel_reviews where external_review_id = 'rv-2'
  and connection_id = 'd3000000-0000-4000-8000-000000000001'), 'sent', 'avaliação fica respondida');
select ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_channel_reviews_upsert(uuid, jsonb, jsonb)', 'execute'),
  'authenticated não chama o sync');

select * from finish();
rollback;
