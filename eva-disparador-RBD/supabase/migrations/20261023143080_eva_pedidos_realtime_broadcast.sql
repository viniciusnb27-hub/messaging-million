-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261019110000_mobipedidos_realtime_broadcast.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- R2-D: private Realtime Broadcast per restaurant (AGENTS.md §Realtime).
--
-- Topics (always private, never a global subscription of pedidos.orders and
-- never postgres_changes):
--   restaurant:{restaurant_id}:orders    orders (insert/update)
--   restaurant:{restaurant_id}:kds       kitchen_tickets (insert/update)
--   restaurant:{restaurant_id}:dispatch  deliveries (insert/update) and
--                                        delivery-type orders (insert/update)
--
-- Payloads carry NO PII: only ids, order_number, status/stage, version,
-- updated_at and a monotonic `cursor`. The client treats an event as a hint
-- and re-reads rows through RLS (backfill) when needed.
--
-- realtime.send() inserts into realtime.messages inside the order
-- transaction, so the broadcast is only emitted if the order commits. Realtime
-- is never on the critical path: every send is wrapped in an exception
-- handler that swallows errors (missing realtime schema, missing partition,
-- etc.) with a WARNING, so an order write can never fail because of Realtime.
--
-- Rollback: see docs/v2/REALTIME.md §Rollback.

create sequence if not exists pedidos_private.realtime_event_cursor_seq as bigint;
revoke all on sequence pedidos_private.realtime_event_cursor_seq from public, anon, authenticated;

-- Topic parsing ---------------------------------------------------------------

-- Returns the restaurant id of a well-formed topic of the given kind, or null.
-- Never raises (malformed topics and invalid uuids yield null).
create or replace function pedidos_private.realtime_topic_restaurant_id(p_topic text, p_kind text)
returns uuid
language plpgsql immutable
set search_path = ''
as $$
declare
  v_match text[];
begin
  if p_topic is null or p_kind is null or p_kind not in ('orders', 'kds', 'dispatch') then
    return null;
  end if;
  v_match := regexp_match(
    p_topic,
    '^restaurant:([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}):(orders|kds|dispatch)$'
  );
  if v_match is null or v_match[2] <> p_kind then
    return null;
  end if;
  return v_match[1]::uuid;
exception when others then
  return null;
end;
$$;

-- Authorization used by the realtime.messages policy. Roles per topic kind:
--   orders   owner/admin/manager/operator/cashier/viewer
--   kds      orders roles + kitchen
--   dispatch orders roles + courier
create or replace function pedidos_private.can_read_realtime_topic(p_topic text)
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_restaurant_id uuid;
  v_roles pedidos.membership_role[] := array[
    'merchant_owner', 'merchant_admin', 'manager', 'operator', 'cashier', 'viewer'
  ]::pedidos.membership_role[];
begin
  if p_topic is null then
    return false;
  end if;
  v_kind := split_part(p_topic, ':', 3);
  v_restaurant_id := pedidos_private.realtime_topic_restaurant_id(p_topic, v_kind);
  if v_restaurant_id is null then
    return false;
  end if;
  if v_kind = 'kds' then
    v_roles := v_roles || 'kitchen'::pedidos.membership_role;
  elsif v_kind = 'dispatch' then
    v_roles := v_roles || 'courier'::pedidos.membership_role;
  end if;
  return coalesce(pedidos_private.has_restaurant_role(v_restaurant_id, v_roles), false);
end;
$$;

revoke all on function pedidos_private.realtime_topic_restaurant_id(text, text) from public, anon, authenticated;
revoke all on function pedidos_private.can_read_realtime_topic(text) from public, anon, authenticated;
grant execute on function pedidos_private.can_read_realtime_topic(text) to authenticated;

-- Broadcast emitter -------------------------------------------------------------

create or replace function pedidos_private.realtime_broadcast(
  p_restaurant_id uuid,
  p_kind text,
  p_event text,
  p_payload jsonb
) returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_cursor bigint;
begin
  if p_restaurant_id is null or p_kind not in ('orders', 'kds', 'dispatch') then
    return;
  end if;
  begin
    v_cursor := nextval('pedidos_private.realtime_event_cursor_seq');
    perform realtime.send(
      p_payload || jsonb_build_object('cursor', v_cursor, 'restaurant_id', p_restaurant_id),
      p_event,
      'restaurant:' || p_restaurant_id::text || ':' || p_kind,
      true
    );
  exception when others then
    -- Realtime is best-effort and never blocks the order transaction.
    raise warning 'MP-RT-SEND-FAILED: % (%)', sqlerrm, sqlstate;
  end;
end;
$$;

revoke all on function pedidos_private.realtime_broadcast(uuid, text, text, jsonb) from public, anon, authenticated;

create or replace function pedidos_private.realtime_orders_broadcast()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_event text := case when tg_op = 'INSERT' then 'order.created' else 'order.updated' end;
  v_payload jsonb;
begin
  v_payload := jsonb_build_object(
    'entity', 'order',
    'id', new.id,
    'order_id', new.id,
    'order_number', new.order_number,
    'status', new.status,
    'version', new.version,
    'updated_at', new.updated_at
  );
  perform pedidos_private.realtime_broadcast(new.restaurant_id, 'orders', v_event, v_payload);
  if new.order_type = 'delivery' then
    perform pedidos_private.realtime_broadcast(new.restaurant_id, 'dispatch', v_event, v_payload);
  end if;
  return null;
end;
$$;

create or replace function pedidos_private.realtime_kitchen_tickets_broadcast()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  perform pedidos_private.realtime_broadcast(
    new.restaurant_id,
    'kds',
    case when tg_op = 'INSERT' then 'ticket.created' else 'ticket.updated' end,
    jsonb_build_object(
      'entity', 'kitchen_ticket',
      'id', new.id,
      'order_id', new.order_id,
      'stage', new.stage,
      'version', new.version,
      'updated_at', new.updated_at
    )
  );
  return null;
end;
$$;

create or replace function pedidos_private.realtime_deliveries_broadcast()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  perform pedidos_private.realtime_broadcast(
    new.restaurant_id,
    'dispatch',
    case when tg_op = 'INSERT' then 'delivery.created' else 'delivery.updated' end,
    jsonb_build_object(
      'entity', 'delivery',
      'id', new.id,
      'order_id', new.order_id,
      'courier_id', new.courier_id,
      'status', new.status,
      'updated_at', new.updated_at
    )
  );
  return null;
end;
$$;

revoke all on function pedidos_private.realtime_orders_broadcast() from public, anon, authenticated;
revoke all on function pedidos_private.realtime_kitchen_tickets_broadcast() from public, anon, authenticated;
revoke all on function pedidos_private.realtime_deliveries_broadcast() from public, anon, authenticated;

drop trigger if exists orders_realtime_broadcast_insert on pedidos.orders;
drop trigger if exists orders_realtime_broadcast_update on pedidos.orders;
create trigger orders_realtime_broadcast_insert
  after insert on pedidos.orders
  for each row execute function pedidos_private.realtime_orders_broadcast();
create trigger orders_realtime_broadcast_update
  after update on pedidos.orders
  for each row
  when (old.status is distinct from new.status or old.version is distinct from new.version)
  execute function pedidos_private.realtime_orders_broadcast();

drop trigger if exists kitchen_tickets_realtime_broadcast_insert on pedidos.kitchen_tickets;
drop trigger if exists kitchen_tickets_realtime_broadcast_update on pedidos.kitchen_tickets;
create trigger kitchen_tickets_realtime_broadcast_insert
  after insert on pedidos.kitchen_tickets
  for each row execute function pedidos_private.realtime_kitchen_tickets_broadcast();
create trigger kitchen_tickets_realtime_broadcast_update
  after update on pedidos.kitchen_tickets
  for each row
  when (old.stage is distinct from new.stage or old.version is distinct from new.version)
  execute function pedidos_private.realtime_kitchen_tickets_broadcast();

drop trigger if exists deliveries_realtime_broadcast_insert on pedidos.deliveries;
drop trigger if exists deliveries_realtime_broadcast_update on pedidos.deliveries;
create trigger deliveries_realtime_broadcast_insert
  after insert on pedidos.deliveries
  for each row execute function pedidos_private.realtime_deliveries_broadcast();
create trigger deliveries_realtime_broadcast_update
  after update on pedidos.deliveries
  for each row
  when (old.status is distinct from new.status or old.courier_id is distinct from new.courier_id)
  execute function pedidos_private.realtime_deliveries_broadcast();

-- Authorization on realtime.messages ---------------------------------------------
-- Guarded: realtime.messages is created by the Realtime service migrations. On a
-- stack without it the policies are skipped with a NOTICE (the SQL test fails
-- loudly in that case, so CI would catch it).

do $$
begin
  if to_regclass('realtime.messages') is null or to_regprocedure('realtime.topic()') is null then
    raise notice 'realtime.messages not present; skipping MobiPedidos realtime policies';
    return;
  end if;

  -- On hosted Supabase realtime.messages belongs to supabase_realtime_admin and
  -- already has RLS enabled; `postgres` may create policies but not ALTER it.
  -- Only enable RLS where it is off (local stacks / fresh installs).
  if not (select c.relrowsecurity from pg_class c where c.oid = 'realtime.messages'::regclass) then
    execute 'alter table realtime.messages enable row level security';
  end if;

  execute 'drop policy if exists mobipedidos_restaurant_broadcast_read on realtime.messages';
  -- Read (receive) only Broadcast on topics of a restaurant the user belongs to
  -- with a suitable role. No insert policy: browsers cannot broadcast; only the
  -- database triggers above emit events. Presence is not authorized.
  execute $policy$
    create policy mobipedidos_restaurant_broadcast_read
      on realtime.messages
      for select
      to authenticated
      using (
        realtime.messages.extension = 'broadcast'
        and realtime.messages.topic = (select realtime.topic())
        and (select pedidos_private.can_read_realtime_topic(realtime.topic()))
      )
  $policy$;
end;
$$;
