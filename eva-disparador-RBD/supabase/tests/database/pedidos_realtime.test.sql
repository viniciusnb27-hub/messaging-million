-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_realtime.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- R2-D local-only test: private Realtime Broadcast per restaurant.
-- Proves that triggers write PII-free messages to the right private topic and
-- that the realtime.messages policy authorizes members of the restaurant only.
-- Run after the clean v2 baseline, never against a remote project.

begin;
create extension if not exists pgtap with schema extensions;
select plan(1);


create or replace function pg_temp.assert_eq(actual bigint, expected bigint, message text)
returns void language plpgsql as $$
begin
  if actual is distinct from expected then
    raise exception '%: expected %, got %', message, expected, actual;
  end if;
end;
$$;

create or replace function pg_temp.assert_true(value boolean, message text)
returns void language plpgsql as $$
begin
  if value is distinct from true then
    raise exception '%: expected true', message;
  end if;
end;
$$;

select pg_temp.assert_true(to_regclass('realtime.messages') is not null, 'realtime.messages exists in the local stack');
select pg_temp.assert_true(to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null, 'realtime.send exists');
select pg_temp.assert_true(
  exists (
    select 1 from pg_policies
    where schemaname = 'realtime' and tablename = 'messages'
      and policyname = 'mobipedidos_restaurant_broadcast_read'
  ),
  'restaurant broadcast read policy installed'
);

-- realtime.messages is partitioned by day and the Realtime service creates the
-- partitions; make sure today's exists inside this rolled-back transaction.
do $$
declare
  v_day date := (now() at time zone 'utc')::date;
  v_name text := 'messages_' || to_char(v_day, 'YYYY_MM_DD');
begin
  if to_regclass('realtime.' || v_name) is null then
    begin
      execute format(
        'create table realtime.%I partition of realtime.messages for values from (%L) to (%L)',
        v_name, v_day::timestamp, (v_day + 1)::timestamp
      );
    exception when others then
      raise notice 'partition not created: %', sqlerrm;
    end;
  end if;
end;
$$;

-- Topic parsing is strict and never raises.
select pg_temp.assert_true(
  pedidos_private.realtime_topic_restaurant_id('restaurant:7a000000-0000-4000-8000-000000000001:orders', 'orders')
    = '7a000000-0000-4000-8000-000000000001'::uuid,
  'well-formed topic parses'
);
select pg_temp.assert_true(pedidos_private.realtime_topic_restaurant_id('restaurant:not-a-uuid:orders', 'orders') is null, 'invalid uuid yields null');
select pg_temp.assert_true(pedidos_private.realtime_topic_restaurant_id('restaurant:7a000000-0000-4000-8000-000000000001:orders', 'kds') is null, 'kind mismatch yields null');
select pg_temp.assert_true(pedidos_private.realtime_topic_restaurant_id('restaurant:7a000000-0000-4000-8000-000000000001:orders:x', 'orders') is null, 'trailing segment yields null');
select pg_temp.assert_true(pedidos_private.realtime_topic_restaurant_id('orders', 'orders') is null, 'bare table name yields null');

-- Synthetic-only fixtures.
insert into pedidos.tenants (id, name, slug)
values
  ('79a00000-0000-4000-8000-000000000001', 'RT Tenant A', 'rt-tenant-a'),
  ('79a00000-0000-4000-8000-000000000002', 'RT Tenant B', 'rt-tenant-b');

insert into pedidos.restaurants (id, tenant_id, name, slug)
values
  ('7a000000-0000-4000-8000-000000000001', '79a00000-0000-4000-8000-000000000001', 'RT Restaurant A', 'rt-restaurant-a'),
  ('7a000000-0000-4000-8000-000000000002', '79a00000-0000-4000-8000-000000000002', 'RT Restaurant B', 'rt-restaurant-b');

insert into pedidos.memberships (id, tenant_id, restaurant_id, user_id, role)
values
  ('7b000000-0000-4000-8000-000000000001', '79a00000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', '7c000000-0000-4000-8000-000000000001', 'operator'),
  ('7b000000-0000-4000-8000-000000000002', '79a00000-0000-4000-8000-000000000002', '7a000000-0000-4000-8000-000000000002', '7c000000-0000-4000-8000-000000000002', 'operator'),
  ('7b000000-0000-4000-8000-000000000003', '79a00000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', '7c000000-0000-4000-8000-000000000003', 'kitchen'),
  ('7b000000-0000-4000-8000-000000000004', '79a00000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', '7c000000-0000-4000-8000-000000000004', 'courier');

insert into pedidos.menus (id, restaurant_id, name)
values
  ('7d000000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', 'RT Menu A'),
  ('7d000000-0000-4000-8000-000000000002', '7a000000-0000-4000-8000-000000000002', 'RT Menu B');

insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status, published_at)
values
  ('7e000000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', '7d000000-0000-4000-8000-000000000001', 1, 'published', now()),
  ('7e000000-0000-4000-8000-000000000002', '7a000000-0000-4000-8000-000000000002', '7d000000-0000-4000-8000-000000000002', 1, 'published', now());

insert into pedidos.orders (
  id, tenant_id, restaurant_id, menu_version_id, tracking_token_hash,
  order_number, order_type, payment_method, subtotal_cents, total_cents,
  customer_display_name, delivery_address, notes
)
values
  ('7f000000-0000-4000-8000-000000000001', '79a00000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', '7e000000-0000-4000-8000-000000000001', 'rt-token-a', 'RT-A-001', 'delivery', 'pix', 1000, 1000, 'Synthetic Customer A', '{"street":"Synthetic St 1"}'::jsonb, 'synthetic note'),
  ('7f000000-0000-4000-8000-000000000002', '79a00000-0000-4000-8000-000000000002', '7a000000-0000-4000-8000-000000000002', '7e000000-0000-4000-8000-000000000002', 'rt-token-b', 'RT-B-001', 'pickup', 'pix', 2000, 2000, 'Synthetic Customer B', null, null);

insert into pedidos.kitchen_tickets (id, tenant_id, restaurant_id, order_id)
values ('7f100000-0000-4000-8000-000000000001', '79a00000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', '7f000000-0000-4000-8000-000000000001');

insert into pedidos.deliveries (id, tenant_id, restaurant_id, order_id)
values ('7f200000-0000-4000-8000-000000000001', '79a00000-0000-4000-8000-000000000001', '7a000000-0000-4000-8000-000000000001', '7f000000-0000-4000-8000-000000000001');

update pedidos.orders set status = 'confirmed', version = version + 1
where id = '7f000000-0000-4000-8000-000000000001';

-- An update that changes neither status nor version does not broadcast.
update pedidos.orders set payment_status = 'pending'
where id = '7f000000-0000-4000-8000-000000000001';

-- Trigger output: right topics, events and private flag.
select pg_temp.assert_eq(
  (select count(*) from realtime.messages
   where topic = 'restaurant:7a000000-0000-4000-8000-000000000001:orders' and extension = 'broadcast' and private),
  2, 'orders topic got order.created + order.updated'
);
select pg_temp.assert_eq(
  (select count(*) from realtime.messages
   where topic = 'restaurant:7a000000-0000-4000-8000-000000000001:orders' and event = 'order.updated'
     and payload->>'status' = 'confirmed' and (payload->>'version')::int = 2),
  1, 'order.updated carries status and version'
);
select pg_temp.assert_eq(
  (select count(*) from realtime.messages where topic = 'restaurant:7a000000-0000-4000-8000-000000000001:kds' and event = 'ticket.created'),
  1, 'kds topic got ticket.created'
);
-- R2-H: order events are mirrored to the kds topic (order.created + order.updated).
select pg_temp.assert_eq(
  (select count(*) from realtime.messages where topic = 'restaurant:7a000000-0000-4000-8000-000000000001:kds' and event like 'order.%'),
  2, 'kds topic got the order events'
);
select pg_temp.assert_eq(
  (select count(*) from realtime.messages where topic = 'restaurant:7a000000-0000-4000-8000-000000000001:dispatch'),
  3, 'dispatch topic got delivery order events + delivery.created'
);
select pg_temp.assert_eq(
  (select count(*) from realtime.messages where topic = 'restaurant:7a000000-0000-4000-8000-000000000002:dispatch'),
  0, 'pickup order does not reach dispatch'
);
select pg_temp.assert_eq(
  (select count(*) from realtime.messages where topic = 'orders' or topic like '%public:orders%'),
  0, 'no global orders topic'
);

-- No PII: only allow-listed keys, and none of the customer values leak.
select pg_temp.assert_eq(
  (select count(*) from realtime.messages m, jsonb_object_keys(m.payload) k
   where m.topic like 'restaurant:7a000000-0000-4000-8000-00000000000_:%'
     and k not in ('entity', 'id', 'order_id', 'order_number', 'status', 'stage', 'version',
                   'updated_at', 'cursor', 'restaurant_id', 'courier_id')),
  0, 'payload keys are allow-listed'
);
select pg_temp.assert_eq(
  (select count(*) from realtime.messages
   where topic like 'restaurant:7a000000-0000-4000-8000-00000000000_:%'
     and (payload::text ilike '%Synthetic Customer%' or payload::text ilike '%Synthetic St%'
          or payload::text ilike '%synthetic note%' or payload::text ilike '%rt-token%')),
  0, 'payload carries no customer data'
);
select pg_temp.assert_true(
  (select bool_and((payload->>'cursor')::bigint > 0) from realtime.messages
   where topic like 'restaurant:7a000000-0000-4000-8000-00000000000_:%'),
  'every payload has a positive cursor'
);
select pg_temp.assert_true(
  (select max((payload->>'cursor')::bigint) filter (where event = 'order.updated')
        > max((payload->>'cursor')::bigint) filter (where event = 'order.created')
   from realtime.messages where topic = 'restaurant:7a000000-0000-4000-8000-000000000001:orders'),
  'cursor is monotonic'
);

-- Authorization: authorization is evaluated per topic via realtime.topic().
create or replace function pg_temp.visible(p_user uuid, p_topic text)
returns bigint language plpgsql as $$
declare
  v_count bigint;
begin
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', p_user::text, 'role', 'authenticated')::text, true);
  perform set_config('realtime.topic', p_topic, true);
  execute 'set local role authenticated';
  select count(*) into v_count from realtime.messages where topic = p_topic;
  execute 'reset role';
  return v_count;
end;
$$;
grant execute on function pg_temp.visible(uuid, text) to authenticated;

-- Operator of A reads its orders topic.
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000001', 'restaurant:7a000000-0000-4000-8000-000000000001:orders'), 2, 'member reads own orders topic');
-- Operator of A cannot read restaurant B (another tenant).
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000001', 'restaurant:7a000000-0000-4000-8000-000000000002:orders'), 0, 'member denied other tenant topic');
-- Operator of B cannot read restaurant A.
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000002', 'restaurant:7a000000-0000-4000-8000-000000000001:orders'), 0, 'tenant B denied tenant A topic');
-- Operator of B reads its own topic (order.created of the pickup order).
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000002', 'restaurant:7a000000-0000-4000-8000-000000000002:orders'), 1, 'tenant B reads own topic');
-- Topic spoofing: realtime.topic set to an allowed topic does not expose rows of another topic.
select set_config('request.jwt.claim.sub', '7c000000-0000-4000-8000-000000000002', true);
select set_config('realtime.topic', 'restaurant:7a000000-0000-4000-8000-000000000002:orders', true);
set local role authenticated;
select pg_temp.assert_eq(
  (select count(*) from realtime.messages where topic = 'restaurant:7a000000-0000-4000-8000-000000000001:orders'),
  0, 'spoofed realtime.topic does not leak other topic rows'
);
reset role;
-- Kitchen reads kds but not orders; courier reads dispatch but not kds.
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000003', 'restaurant:7a000000-0000-4000-8000-000000000001:kds'), 3, 'kitchen reads kds (ticket.created + order events, R2-H)');
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000003', 'restaurant:7a000000-0000-4000-8000-000000000001:orders'), 0, 'kitchen denied orders topic');
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000004', 'restaurant:7a000000-0000-4000-8000-000000000001:dispatch'), 3, 'courier reads dispatch');
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000004', 'restaurant:7a000000-0000-4000-8000-000000000001:kds'), 0, 'courier denied kds');
-- Operator reads dispatch and kds of its restaurant.
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000001', 'restaurant:7a000000-0000-4000-8000-000000000001:kds'), 3, 'operator reads kds');
-- Unknown user and malformed topics are denied without errors.
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-0000000000ff', 'restaurant:7a000000-0000-4000-8000-000000000001:orders'), 0, 'non-member denied');
select pg_temp.assert_eq(pg_temp.visible('7c000000-0000-4000-8000-000000000001', 'restaurant:garbage:orders'), 0, 'malformed topic denied');

-- Browsers cannot broadcast: no insert policy for authenticated.
select pg_temp.assert_true(
  not exists (
    select 1 from pg_policies
    where schemaname = 'realtime' and tablename = 'messages'
      and policyname like 'mobipedidos%' and cmd in ('INSERT', 'ALL', 'UPDATE', 'DELETE')
  ),
  'no write policy on realtime.messages'
);

-- Realtime failure never fails the order transaction.
select pg_temp.assert_true(
  (select prosecdef from pg_proc where oid = 'pedidos_private.realtime_broadcast(uuid, text, text, jsonb)'::regprocedure),
  'broadcast runs as definer'
);
select pedidos_private.realtime_broadcast('7a000000-0000-4000-8000-000000000001', 'not-a-kind', 'x', '{}'::jsonb);

select pass('pedidos_realtime: todas as checagens passaram');
select * from finish();
rollback;
