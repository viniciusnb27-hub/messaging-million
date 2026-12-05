-- MobiPedidos, núcleo de canais: evento duplicado, pedido repetido, corrida com operador,
-- cancelamento externo de pedido pago no canal, isolamento entre lojas, sku estável e outbox.
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;
select plan(57);

create or replace function pg_temp.as_user(p_user uuid) returns void
language sql as $$
  select set_config('request.jwt.claims',
    case when p_user is null then '' else jsonb_build_object('sub', p_user, 'role', 'authenticated')::text end,
    true);
$$;

create or replace function pg_temp.order_payload(p_external text, p_prepaid bigint, p_pending bigint)
returns jsonb language sql as $$
  select jsonb_build_object(
    'external_order_id', p_external,
    'display_code', '4821',
    'order_type', 'delivery',
    'confirm_deadline_at', '2026-11-08T12:08:00Z',
    'delivered_by', 'channel',
    'customer', jsonb_build_object('name', 'Cliente Canal', 'phone', '08007770000', 'localizer', '12345678'),
    'delivery_address', jsonb_build_object('street', 'Rua Fake', 'number', '1'),
    'items', jsonb_build_array(jsonb_build_object(
      'name', 'Pizza', 'quantity', 2, 'unit_price_cents', 2000,
      'modifiers', jsonb_build_array(jsonb_build_object(
        'modifier_name', 'Borda', 'option_name', 'Catupiry', 'price_adjustment_cents', 500)))),
    'subtotal_cents', 5000,
    'delivery_fee_cents', 700,
    'additional_fee_cents', 99,
    'discount_cents', 299,
    'total_cents', 5500,
    'channel_fee_cents', 1200,
    'payment', jsonb_build_object('method', 'credit_card', 'prepaid_cents', p_prepaid, 'pending_cents', p_pending)
  );
$$;

create or replace function pg_temp.order_a() returns uuid
language sql as $$
  select id from pedidos.orders
  where channel = 'ifood' and restaurant_id = 'c1000000-0000-4000-8000-000000000001'
    and external_display_code = '4821' order by created_at limit 1;
$$;

insert into pedidos.tenants (id, name, slug) values
  ('c0000000-0000-4000-8000-000000000001', 'Canal A', 'canal-a'),
  ('c0000000-0000-4000-8000-000000000002', 'Canal B', 'canal-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c1000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 'Loja A', 'loja-canal-a'),
  ('c1000000-0000-4000-8000-000000000002', 'c0000000-0000-4000-8000-000000000002', 'Loja B', 'loja-canal-b');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('c0000000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001', 'c2000000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('c0000000-0000-4000-8000-000000000002', 'c1000000-0000-4000-8000-000000000002', 'c2000000-0000-4000-8000-000000000002', 'merchant_owner');
insert into pedidos.channel_connections (id, tenant_id, restaurant_id, channel_code, status, external_merchant_id) values
  ('c3000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001', 'ifood', 'active', 'merchant-a'),
  ('c3000000-0000-4000-8000-000000000002', 'c0000000-0000-4000-8000-000000000002', 'c1000000-0000-4000-8000-000000000002', 'ifood', 'sandbox', 'merchant-b');

-- Flag desligada.
select throws_ok(
  $$select pedidos.mobipedidos_channel_ingest_order('c3000000-0000-4000-8000-000000000001', pg_temp.order_payload('off', 5500, 0))$$,
  'P0001', 'MP-CHANNEL-503-DISABLED', 'ingestão recusa com a flag desligada');
update pedidos_private.runtime_flags set enabled = true where key = 'channels_ingest_enabled';

-- Segredo não entra em configuration.
select throws_ok(
  $$update pedidos.channel_connections set configuration = '{"client_secret": "x"}' where id = 'c3000000-0000-4000-8000-000000000001'$$,
  '23514', null, 'configuration recusa chave de segredo');

-- Resolução da loja pelo merchant externo.
select is(
  pedidos.mobipedidos_channel_resolve_connection('ifood', 'merchant-b') ->> 'restaurant_id',
  'c1000000-0000-4000-8000-000000000002', 'merchant externo resolve a loja certa');
select throws_ok(
  $$select pedidos.mobipedidos_channel_resolve_connection('ifood', 'desconhecido')$$,
  'P0001', 'MP-CHANNEL-404-CONNECTION', 'merchant desconhecido não resolve');

-- Evento duplicado.
select is(pedidos.mobipedidos_channel_receive_event('c3000000-0000-4000-8000-000000000001',
  '{"external_event_id":"ev-1","external_order_id":"ext-1","event_type":"order.placed"}') ->> 'duplicate', 'false', 'primeiro evento grava');
select is(pedidos.mobipedidos_channel_receive_event('c3000000-0000-4000-8000-000000000001',
  '{"external_event_id":"ev-1","external_order_id":"ext-1","event_type":"order.placed"}') ->> 'duplicate', 'true', 'evento repetido é descartado');
select is((select count(*) from pedidos_private.channel_event_inbox where external_event_id = 'ev-1' and connection_id = 'c3000000-0000-4000-8000-000000000001'), 1::bigint, 'uma linha por evento');
select is(pedidos.mobipedidos_channel_receive_event('c3000000-0000-4000-8000-000000000002',
  '{"external_event_id":"ev-1","event_type":"order.placed"}') ->> 'duplicate', 'false', 'mesmo id em outra conexão é outro evento');
select is(jsonb_array_length(pedidos.mobipedidos_channel_claim_events(50, 60)), 2, 'claim entrega os dois eventos');
select is(jsonb_array_length(pedidos.mobipedidos_channel_claim_events(50, 60)), 0, 'lease impede claim duplo');
select is(pedidos.mobipedidos_channel_finish_event(
  (select id from pedidos_private.channel_event_inbox where connection_id = 'c3000000-0000-4000-8000-000000000001'),
  'retry', 'detalhe 404') ->> 'status', 'received', 'retry volta para a fila');
select ok((select available_at > now() from pedidos_private.channel_event_inbox
  where connection_id = 'c3000000-0000-4000-8000-000000000001'), 'backoff adia a nova tentativa');

-- Pedido repetido, pago no canal.
select is(pedidos.mobipedidos_channel_ingest_order('c3000000-0000-4000-8000-000000000001',
  pg_temp.order_payload('ext-1', 5500, 0)) ->> 'duplicate', 'false', 'pedido externo criado');
select is(pedidos.mobipedidos_channel_ingest_order('c3000000-0000-4000-8000-000000000001',
  pg_temp.order_payload('ext-1', 5500, 0)) ->> 'duplicate', 'true', 'pedido repetido devolve o mesmo vínculo');
select is((select count(*) from pedidos.external_order_links where external_order_id = 'ext-1'), 1::bigint, 'um vínculo por id externo');

-- Encaixes do trem: entrega do canal não abre despacho local, e o agendamento só aceita a lista fechada.
select throws_ok($$insert into pedidos.deliveries (tenant_id, restaurant_id, order_id)
  select l.tenant_id, l.restaurant_id, l.order_id from pedidos.external_order_links l where l.external_order_id = 'ext-1'$$,
  'P0001', 'MP-DELIVERY-409-CHANNEL_DELIVERY', 'pedido entregue pelo canal não abre entrega local');
select throws_ok($$insert into pedidos.delivery_dispatches (tenant_id, restaurant_id, order_id, attempt_no)
  select l.tenant_id, l.restaurant_id, l.order_id, 1 from pedidos.external_order_links l where l.external_order_id = 'ext-1'$$,
  'P0001', 'MP-DELIVERY-409-CHANNEL_DELIVERY', 'pedido entregue pelo canal não chama motoboy');
select throws_like($$select pedidos_private.mobipedidos_schedule_worker('https://exemplo.supabase.co', 'outro')$$,
  'worker não permitido%', 'agendamento recusa worker fora da lista');
select ok(pedidos_private.mobipedidos_worker_http_command('https://exemplo.supabase.co', 'pix') like '%vault.decrypted_secrets%',
  'comando do cron lê o segredo do Vault');
select ok(not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_schedule_worker(text, text, text)', 'execute'),
  'authenticated não agenda worker');
select is((select count(*) from pedidos.orders where channel = 'ifood'), 1::bigint, 'um pedido por id externo');
select is(
  (select row(o.status::text, o.payment_status::text, o.payment_method::text, o.paid_on_channel, o.total_cents, o.channel_fee_cents, o.is_test)::text
   from pedidos.orders o where o.channel = 'ifood'),
  '(new,paid,online,t,5500,1200,f)', 'pago no canal, taxa fora do total, pedido real');
select is((select count(*) from pedidos.kitchen_tickets k join pedidos.orders o on o.id = k.order_id where o.channel = 'ifood'), 1::bigint, 'pedido externo entra na cozinha');
select is((select count(*) from pedidos.order_payments p join pedidos.orders o on o.id = p.order_id where o.channel = 'ifood'), 0::bigint, 'pago no canal não entra no caixa da loja');
select is((select c.localizer from pedidos_private.channel_order_contacts c join pedidos.orders o on o.id = c.order_id where o.channel = 'ifood'), '12345678', 'localizador em tabela privada');
select throws_ok(
  $$select pedidos.mobipedidos_channel_ingest_order('c3000000-0000-4000-8000-000000000001',
    pg_temp.order_payload('ext-bad', 5500, 0) || '{"total_cents": 1}')$$,
  'P0001', 'MP-CHANNEL-422-TOTALS', 'total incoerente é recusado');

-- Limite do plano não derruba pedido já aceito pelo canal.
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status, limits)
values ('c0000000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001', 'sub-canal-a', 'MOBIPEDIDOS', 'active', '{"orders_per_month": 1}');
select is(pedidos.mobipedidos_channel_ingest_order('c3000000-0000-4000-8000-000000000001',
  pg_temp.order_payload('ext-limite', 5500, 0) || '{"display_code": "9999"}') ->> 'duplicate', 'false', 'limite do plano não recusa pedido do canal');

-- Mesmo id externo em outra loja é outro pedido.
select is(pedidos.mobipedidos_channel_ingest_order('c3000000-0000-4000-8000-000000000002',
  pg_temp.order_payload('ext-1', 0, 5500)) ->> 'duplicate', 'false', 'idempotência é por loja');
select is((select row(o.payment_status::text, o.paid_on_channel, o.is_test)::text from pedidos.orders o
  where o.restaurant_id = 'c1000000-0000-4000-8000-000000000002'), '(pending,f,t)', 'pagamento na entrega fica pendente; sandbox é teste');

-- Corrida com operador local.
select pg_temp.as_user('c2000000-0000-4000-8000-000000000001');
select lives_ok(format($$select pedidos.mobipedidos_transition_order(%L, 1, 'confirm', 'canal-confirm-000001')$$, pg_temp.order_a()),
  'operador confirma pedido externo');
select pg_temp.as_user(null);
select is((select count(*) from pedidos_private.outbox_events where event_type = 'mobipedidos.channel.command.v1'
  and payload ->> 'command' = 'confirm'), 1::bigint, 'confirmação local vira comando de saída');
select is(pedidos.mobipedidos_channel_apply_status('c3000000-0000-4000-8000-000000000001', 'ext-1', 'confirmed', 'CONFIRMED') ->> 'status',
  'confirmed', 'confirmação do canal depois da local é neutra');
select is((select version from pedidos.orders where id = pg_temp.order_a()), 2, 'versão não anda em repetição');
select is((select count(*) from pedidos_private.outbox_events where event_type = 'mobipedidos.channel.command.v1'), 1::bigint, 'status do canal não ecoa');
select is(pedidos.mobipedidos_channel_apply_status('c3000000-0000-4000-8000-000000000001', 'ext-1', 'ready', 'READY') ->> 'status',
  'ready', 'canal adianta o pedido pela máquina de estado');
select is(pedidos.mobipedidos_channel_apply_status('c3000000-0000-4000-8000-000000000001', 'ext-1', 'confirmed', 'CONFIRMED') ->> 'outcome',
  'noop', 'evento atrasado não volta o status');

-- Operador não cancela direto; pede ao canal, com motivo vindo do canal.
select pg_temp.as_user('c2000000-0000-4000-8000-000000000001');
select throws_ok(format($$select pedidos.mobipedidos_channel_request_cancellation(%L, 4, '503')$$, pg_temp.order_a()),
  'P0001', 'MP-CHANNEL-409-REASONS_UNAVAILABLE', 'sem motivos do canal não há pedido de cancelamento');
select pg_temp.as_user(null);
select pedidos.mobipedidos_channel_set_reasons('c3000000-0000-4000-8000-000000000001', 'ext-1', '[{"code":"503","description":"Item indisponível"}]');
select pg_temp.as_user('c2000000-0000-4000-8000-000000000001');
select throws_ok(format($$select pedidos.mobipedidos_channel_request_cancellation(%L, 4, '999')$$, pg_temp.order_a()),
  'P0001', 'MP-CHANNEL-400-REASON', 'motivo fora da lista é recusado');
select is(pedidos.mobipedidos_channel_request_cancellation(pg_temp.order_a(), 4, '503') ->> 'cancellation_state',
  'requested', 'cancelamento pedido ao canal');
select pg_temp.as_user(null);
select is((select status::text from pedidos.orders where id = pg_temp.order_a()), 'ready', 'pedido segue até o canal responder');

-- Cancelamento externo de pedido pago: vale fora da janela local, sem estorno aqui.
select is(pedidos.mobipedidos_channel_apply_status('c3000000-0000-4000-8000-000000000001', 'ext-1', 'cancelled', 'CANCELLED', '503') ->> 'status',
  'cancelled', 'canal cancela pedido pago já pronto');
select is((select row(k.stage::text, o.payment_status::text, l.cancellation_state)::text
  from pedidos.orders o join pedidos.kitchen_tickets k on k.order_id = o.id join pedidos.external_order_links l on l.order_id = o.id
  where o.id = pg_temp.order_a()),
  '(cancelled,paid,cancelled)', 'cozinha cancelada; dinheiro segue com o canal');
select is((select b.state from pedidos_private.order_billable_events b where b.order_id = pg_temp.order_a()), 'reversed', 'medição estornada');
select is(pedidos.mobipedidos_channel_apply_status('c3000000-0000-4000-8000-000000000001', 'ext-1', 'cancelled', 'CANCELLED') ->> 'outcome',
  'noop', 'cancelamento repetido é neutro');
select pg_temp.as_user('c2000000-0000-4000-8000-000000000001');
select throws_ok(format($$select pedidos.mobipedidos_transition_order(%L, 4, 'start_preparing', 'canal-stale-0000001')$$, pg_temp.order_a()),
  'P0001', null, 'operador com versão velha perde a corrida');
select pg_temp.as_user(null);

-- Pedido externo não cancela pelo caminho local, mesmo sem pagamento.
select pg_temp.as_user('c2000000-0000-4000-8000-000000000002');
select throws_ok(format($$select pedidos.mobipedidos_transition_order(%L, 1, 'cancel', 'canal-local-cancel-01', 'x')$$,
  (select id from pedidos.orders where restaurant_id = 'c1000000-0000-4000-8000-000000000002')),
  'P0001', 'MP-CHANNEL-409-CANCEL_VIA_CHANNEL', 'cancelamento local de pedido externo é recusado');
select pg_temp.as_user(null);

-- Isolamento entre lojas.
select throws_ok(
  $$select pedidos.mobipedidos_channel_apply_status('c3000000-0000-4000-8000-000000000002', 'ext-limite', 'cancelled')$$,
  'P0001', 'MP-CHANNEL-404-ORDER', 'conexão não alcança pedido de outra loja');
select pg_temp.as_user('c2000000-0000-4000-8000-000000000002');
select throws_ok($$select pedidos.mobipedidos_channel_overview('c1000000-0000-4000-8000-000000000001')$$,
  'P0001', 'MP-CHANNEL-403-FORBIDDEN', 'lojista não lê canais de outra loja');
select throws_ok(format($$select pedidos.mobipedidos_channel_order_contact(%L)$$, pg_temp.order_a()),
  'P0001', 'MP-CHANNEL-403-FORBIDDEN', 'lojista não lê contato de outra loja');
select pg_temp.as_user(null);
select ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_channel_ingest_order(uuid, jsonb)', 'execute'),
  'authenticated não chama comando de serviço');

-- Consumidor do outbox: comando de pedido cancelado é pulado; o de cancelamento é entregue.
select is((select string_agg(x -> 'payload' ->> 'command', ',') from jsonb_array_elements(pedidos.mobipedidos_channel_claim_outbox(50, 60)) x),
  'cancel', 'só o comando de cancelamento sai depois do cancelamento externo');
select is(pedidos.mobipedidos_channel_finish_outbox(
  (select id from pedidos_private.outbox_events where event_type = 'mobipedidos.channel.command.v1' and status = 'processing'),
  false, false, 'recusado') ->> 'status', 'dead_letter', 'falha definitiva vai para dead letter');

-- SKU estável entre publicações.
select pg_temp.as_user('c2000000-0000-4000-8000-000000000001');
select lives_ok($$select pedidos.mobipedidos_publish_menu('c1000000-0000-4000-8000-000000000001',
  '{"name":"Cardápio","categories":[{"name":"Pizzas","products":[{"name":"Calabresa","price_cents":4000}]}]}')$$, 'primeira publicação');
create temp table first_sku on commit drop as
  select id, sku from pedidos.products where restaurant_id = 'c1000000-0000-4000-8000-000000000001';
select lives_ok($$select pedidos.mobipedidos_publish_menu('c1000000-0000-4000-8000-000000000001',
  '{"name":"Cardápio","categories":[{"name":"Pizzas","products":[{"name":"Calabresa","price_cents":4500}]}]}')$$, 'segunda publicação');
select is((select count(distinct p.id) from pedidos.products p join first_sku f on f.sku = p.sku
  where p.restaurant_id = 'c1000000-0000-4000-8000-000000000001'), 2::bigint, 'novo id de produto, mesmo sku');
select pedidos.mobipedidos_menu_open_draft('c1000000-0000-4000-8000-000000000001');
select lives_ok(format($$select pedidos.mobipedidos_menu_publish_draft('c1000000-0000-4000-8000-000000000001', %s)$$,
  (select draft_revision from pedidos.menu_versions where restaurant_id = 'c1000000-0000-4000-8000-000000000001' and status = 'draft')),
  'publicação pelo editor');
select is((select count(distinct p.id) from pedidos.products p join first_sku f on f.sku = p.sku
  where p.restaurant_id = 'c1000000-0000-4000-8000-000000000001'), 3::bigint, 'rascunho herda o sku por origin_id');
select pg_temp.as_user(null);

select * from finish();
rollback;
