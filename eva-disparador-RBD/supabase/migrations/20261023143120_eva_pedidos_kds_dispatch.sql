-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261019150000_mobipedidos_kds_dispatch.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- Round 2 / R2-H: KDS (kitchen display) and dispatch (couriers + deliveries).
--
-- 1. Order transitions move to one internal path,
--    pedidos_private.mobipedidos_apply_order_transition(), used by
--    pedidos.mobipedidos_transition_order (same signature and behaviour as
--    20261018100000), by the KDS command and by the dispatch command, so the
--    order state machine, kitchen ticket sync, order_status_history,
--    audit_log, outbox and billing meter stay in one place. The internal path
--    adds one transition, `recall` (ready -> preparing), reachable only from
--    the KDS (docs/v2/STATE_MACHINES.md).
-- 2. KDS: pedidos.mobipedidos_kds_advance_ticket() moves a kitchen ticket
--    new -> preparing -> ready (bump) and ready -> preparing (recall) with
--    optimistic ticket version and idempotency key. Roles: merchant_owner,
--    merchant_admin, manager, operator, kitchen. The order follows the
--    ticket through the internal transition path.
-- 3. Dispatch: couriers get an optional link to a membership
--    (couriers.membership_id, unique, FK + covering index) plus version.
--    deliveries get version, picked_up_at, failed_at, failure_reason.
--    New append-only pedidos.delivery_status_history.
--    Commands: mobipedidos_create_courier / mobipedidos_update_courier
--    (owner/admin/manager) and mobipedidos_dispatch_delivery
--    (assign / unassign / pick_up / deliver / fail) for owner, admin,
--    manager, operator, and for the courier linked to the delivery
--    (pick_up / deliver / fail of its own deliveries only).
-- 4. pedidos.mobipedidos_order_customer_details (same signature) also returns
--    name + address (no phone suffix) to a courier for orders whose ACTIVE
--    delivery (assigned / in_transit) is assigned to its linked courier row.
-- 5. Realtime: the deliveries broadcast also carries `version` and fires on
--    version changes. Payloads stay PII-free.
--
-- No new column on pedidos.orders (column grants of 20261019100000 unchanged).
-- Rollback: see the PR body ("Rollback (SQL)").

begin;

-- ---------------------------------------------------------------------------
-- 1. Schema.
-- ---------------------------------------------------------------------------
alter table pedidos.couriers add column if not exists membership_id uuid references pedidos.memberships(id);
alter table pedidos.couriers add column if not exists version integer not null default 1;
alter table pedidos.couriers add column if not exists updated_at timestamptz not null default now();
alter table pedidos.couriers drop constraint if exists couriers_version_check;
alter table pedidos.couriers add constraint couriers_version_check check (version > 0);
alter table pedidos.couriers drop constraint if exists couriers_membership_key;
-- One courier row per membership. The unique index (non partial) also
-- covers the FK, as v2_pii_scope.sql requires.
alter table pedidos.couriers add constraint couriers_membership_key unique (membership_id);

drop trigger if exists couriers_updated_at on pedidos.couriers;
create trigger couriers_updated_at before update on pedidos.couriers
  for each row execute function pedidos.set_updated_at();

alter table pedidos.deliveries add column if not exists version integer not null default 1;
alter table pedidos.deliveries add column if not exists picked_up_at timestamptz;
alter table pedidos.deliveries add column if not exists failed_at timestamptz;
alter table pedidos.deliveries add column if not exists failure_reason text;
alter table pedidos.deliveries drop constraint if exists deliveries_version_check;
alter table pedidos.deliveries add constraint deliveries_version_check check (version > 0);
alter table pedidos.deliveries drop constraint if exists deliveries_failure_reason_check;
alter table pedidos.deliveries add constraint deliveries_failure_reason_check
  check (failure_reason is null or length(failure_reason) between 1 and 80);

create index if not exists deliveries_restaurant_status_idx on pedidos.deliveries (restaurant_id, status, updated_at desc);

create table if not exists pedidos.delivery_status_history (
  event_cursor bigint generated always as identity primary key,
  id uuid not null unique default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  delivery_id uuid not null references pedidos.deliveries(id),
  order_id uuid not null references pedidos.orders(id),
  courier_id uuid references pedidos.couriers(id),
  command text not null check (command in ('assign', 'unassign', 'pick_up', 'deliver', 'fail')),
  from_status pedidos.delivery_status,
  to_status pedidos.delivery_status not null,
  changed_by uuid,
  reason_code text check (reason_code is null or length(reason_code) <= 80),
  occurred_at timestamptz not null default now(),
  constraint delivery_status_history_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id)
);

create index if not exists delivery_status_history_tenant_restaurant_fk_idx on pedidos.delivery_status_history (tenant_id, restaurant_id);
create index if not exists delivery_status_history_restaurant_cursor_idx on pedidos.delivery_status_history (restaurant_id, event_cursor);
create index if not exists delivery_status_history_delivery_fk_idx on pedidos.delivery_status_history (delivery_id, occurred_at desc);
create index if not exists delivery_status_history_order_fk_idx on pedidos.delivery_status_history (order_id);
create index if not exists delivery_status_history_courier_fk_idx on pedidos.delivery_status_history (courier_id);

alter table pedidos.delivery_status_history enable row level security;
alter table pedidos.delivery_status_history force row level security;
revoke all on pedidos.delivery_status_history from public, anon, authenticated;
grant select on pedidos.delivery_status_history to authenticated;

drop policy if exists delivery_history_member_select on pedidos.delivery_status_history;
create policy delivery_history_member_select on pedidos.delivery_status_history for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','courier','viewer']::pedidos.membership_role[]));

drop trigger if exists delivery_status_history_append_only on pedidos.delivery_status_history;
create trigger delivery_status_history_append_only
  before update or delete on pedidos.delivery_status_history
  for each row execute function pedidos_private.mobipedidos_reject_mutation();
drop trigger if exists delivery_status_history_no_truncate on pedidos.delivery_status_history;
create trigger delivery_status_history_no_truncate
  before truncate on pedidos.delivery_status_history
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

-- Dispatchers (operator included) read the courier list.
drop policy if exists couriers_member_select on pedidos.couriers;
create policy couriers_member_select on pedidos.couriers for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id, array['merchant_owner','merchant_admin','manager','operator','courier','viewer']::pedidos.membership_role[]));

-- ---------------------------------------------------------------------------
-- 2. Internal helpers.
-- ---------------------------------------------------------------------------

-- Outbox insert for any aggregate (mobipedidos_enqueue is fixed to 'order').
create or replace function pedidos_private.mobipedidos_enqueue_entity(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_event_type text,
  p_aggregate_type text,
  p_aggregate_id uuid,
  p_payload jsonb
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
begin
  insert into pedidos_private.outbox_events (
    tenant_id, restaurant_id, event_type, aggregate_type, aggregate_id, payload, payload_hash
  ) values (
    p_tenant_id, p_restaurant_id, p_event_type, p_aggregate_type, p_aggregate_id, p_payload,
    pedidos_private.mobipedidos_sha256(p_payload::text)
  )
  returning id into v_id;
  return v_id;
end;
$$;

-- Idempotency key format shared by the commands of this migration.
create or replace function pedidos_private.mobipedidos_valid_idempotency_key(p_key text)
returns boolean
language sql immutable set search_path = ''
as $$
  select p_key is not null and length(p_key) between 16 and 200 and p_key ~ '^[A-Za-z0-9._:-]+$';
$$;

-- The single order transition path. The caller has already authorized the
-- actor, checked idempotency and the order version. Locks the order row,
-- applies the closed state machine and writes ticket sync, history, audit,
-- outbox and the billing meter. Returns the updated order row.
create or replace function pedidos_private.mobipedidos_apply_order_transition(
  p_order_id uuid,
  p_command text,
  p_actor uuid,
  p_role pedidos.membership_role,
  p_reason_code text,
  p_request_id text,
  p_source text
) returns pedidos.orders
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_from pedidos.order_status;
  v_from_version integer;
  v_target pedidos.order_status;
  v_stage pedidos.ticket_stage;
  v_positive_id uuid;
  v_reversal_reason text;
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not found then
    raise exception 'MP-ORDER-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  v_from := v_order.status;
  v_from_version := v_order.version;
  v_target := case
    when p_command = 'confirm' and v_from = 'new' then 'confirmed'
    when p_command = 'start_preparing' and v_from = 'confirmed' then 'preparing'
    when p_command = 'mark_ready' and v_from = 'preparing' then 'ready'
    when p_command = 'recall' and v_from = 'ready' then 'preparing'
    when p_command = 'dispatch' and v_from = 'ready' and v_order.order_type = 'delivery' then 'out_for_delivery'
    when p_command = 'complete' and v_from = 'ready' and v_order.order_type in ('pickup', 'dine_in') then 'completed'
    when p_command = 'complete' and v_from = 'out_for_delivery' and v_order.order_type = 'delivery' then 'completed'
    when p_command = 'cancel' and v_from in ('new', 'confirmed', 'preparing') then 'cancelled'
  end::pedidos.order_status;

  if p_command = 'cancel' and v_target is not null and v_order.payment_status = 'paid' then
    raise exception 'MP-ORDER-409-PAID' using errcode = 'P0001';
  end if;
  if v_target is null then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  update pedidos.orders
  set status = v_target, version = version + 1
  where id = v_order.id
  returning * into v_order;

  v_stage := case v_target
    when 'preparing' then 'preparing'
    when 'ready' then 'ready'
    when 'out_for_delivery' then 'completed'
    when 'completed' then 'completed'
    when 'cancelled' then 'cancelled'
  end::pedidos.ticket_stage;
  if v_stage is not null then
    update pedidos.kitchen_tickets
    set stage = v_stage, version = version + 1
    where order_id = v_order.id and stage is distinct from v_stage;
  end if;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, reason_code, metadata
  ) values (
    v_order.tenant_id, v_order.restaurant_id, v_order.id, v_from, v_target, p_actor, p_reason_code,
    jsonb_build_object('source', p_source, 'command', p_command, 'version', v_order.version, 'test', v_order.is_test)
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_order.tenant_id, v_order.restaurant_id, p_actor, 'order.transition.' || p_command, 'order', v_order.id,
    jsonb_build_object('status', v_from, 'version', v_from_version),
    jsonb_build_object('status', v_target, 'version', v_order.version, 'reason_code', p_reason_code,
                       'role', p_role, 'source', p_source),
    p_request_id
  );

  perform pedidos_private.mobipedidos_enqueue(
    v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.' || v_target::text || '.v1', v_order.id,
    jsonb_build_object(
      'tenant_id', v_order.tenant_id,
      'restaurant_id', v_order.restaurant_id,
      'order_id', v_order.id,
      'order_number', v_order.order_number,
      'from_status', v_from,
      'status', v_target,
      'version', v_order.version,
      'order_type', v_order.order_type,
      'reason_code', p_reason_code,
      'test', v_order.is_test,
      'event_version', 1
    )
  );

  -- Billing meter: not_billable -> billable -> reversed. Test orders never bill.
  if v_target = 'confirmed' and not v_order.is_test
    and not exists (select 1 from pedidos_private.order_billable_events b where b.order_id = v_order.id) then
    v_positive_id := pedidos_private.mobipedidos_enqueue(
      v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.billable.v1', v_order.id,
      jsonb_build_object(
        'tenant_id', v_order.tenant_id,
        'restaurant_id', v_order.restaurant_id,
        'order_id', v_order.id,
        'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1',
        'quantity', 1,
        'channel', 'own_site',
        'order_total_cents', v_order.total_cents,
        'confirmation_reason', 'merchant_confirmed',
        'test', false,
        'event_version', 1
      )
    );
    insert into pedidos_private.order_billable_events (order_id, state, positive_event_id)
    values (v_order.id, 'billable', v_positive_id);
  elsif v_target = 'cancelled' then
    select b.positive_event_id into v_positive_id
    from pedidos_private.order_billable_events b
    where b.order_id = v_order.id and b.state = 'billable'
    for update;
    if found then
      v_reversal_reason := case
        when p_reason_code in ('cancelled_within_window', 'merchant_unavailable', 'fraud_confirmed', 'governed_credit')
          then p_reason_code
        else 'merchant_unavailable'
      end;
      perform pedidos_private.mobipedidos_enqueue(
        v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.billable_reversed.v1', v_order.id,
        jsonb_build_object(
          'tenant_id', v_order.tenant_id,
          'restaurant_id', v_order.restaurant_id,
          'order_id', v_order.id,
          'positive_event_id', v_positive_id,
          'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1',
          'quantity', -1,
          'reason', v_reversal_reason,
          'event_version', 1
        )
      );
      update pedidos_private.order_billable_events
      set state = 'reversed', updated_at = now()
      where order_id = v_order.id;
    end if;
  end if;

  return v_order;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. pedidos.mobipedidos_transition_order: same contract, now on the internal
--    path. `recall` is not accepted here (KDS only).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_transition_order(
  p_order_id uuid,
  p_expected_version integer,
  p_command text,
  p_idempotency_key text,
  p_reason_code text default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order pedidos.orders%rowtype;
  v_role pedidos.membership_role;
  v_allowed pedidos.membership_role[];
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_order_id is null or p_expected_version is null or p_command is null
    or p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or (p_reason_code is not null and length(p_reason_code) > 80) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if p_command not in ('confirm', 'start_preparing', 'mark_ready', 'dispatch', 'complete', 'cancel') then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not found then
    raise exception 'MP-ORDER-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select m.role into v_role
  from pedidos.memberships m
  where m.user_id = v_uid and m.restaurant_id = v_order.restaurant_id and m.status = 'active';
  if not found then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_allowed := case p_command
    when 'confirm' then array['merchant_owner', 'merchant_admin', 'manager', 'operator']
    when 'cancel' then array['merchant_owner', 'merchant_admin', 'manager', 'operator']
    when 'start_preparing' then array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'kitchen']
    when 'mark_ready' then array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'kitchen']
    else array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'courier']
  end::pedidos.membership_role[];
  if not (v_role = any (v_allowed)) then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'order_id', p_order_id,
    'expected_version', p_expected_version,
    'command', p_command,
    'reason_code', p_reason_code
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_order.tenant_id, v_order.restaurant_id, p_idempotency_key, /* not a secret */ 'transition_order.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_order.restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'transition_order.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  if v_order.version <> p_expected_version then
    raise exception 'MP-ORDER-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  v_order := pedidos_private.mobipedidos_apply_order_transition(
    v_order.id, p_command, v_uid, v_role, p_reason_code, p_idempotency_key, /* not a secret */ 'transition'
  );

  v_receipt := jsonb_build_object(
    'order_id', v_order.id,
    'status', v_order.status,
    'version', v_order.version,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 200, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_order.restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. KDS: pedidos.mobipedidos_kds_advance_ticket.
--    start_preparing  new       -> preparing  (order confirmed -> preparing)
--    mark_ready       preparing -> ready      (order preparing -> ready)
--    recall           ready     -> preparing  (order ready -> preparing)
--    If the order is already at the target status (moved from the ops queue),
--    only the ticket moves.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_kds_advance_ticket(
  p_ticket_id uuid,
  p_expected_version integer,
  p_command text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order_id uuid;
  v_order pedidos.orders%rowtype;
  v_ticket pedidos.kitchen_tickets%rowtype;
  v_role pedidos.membership_role;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_from pedidos.ticket_stage;
  v_target pedidos.ticket_stage;
  v_order_command text;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_ticket_id is null or p_expected_version is null or p_command is null
    or not pedidos_private.mobipedidos_valid_idempotency_key(p_idempotency_key) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if p_command not in ('start_preparing', 'mark_ready', 'recall') then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  select t.order_id into v_order_id from pedidos.kitchen_tickets t where t.id = p_ticket_id;
  if not found then
    raise exception 'MP-ORDER-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  -- Lock order before ticket (same order as the transition path).
  select o.* into v_order from pedidos.orders o where o.id = v_order_id for update;
  select t.* into v_ticket from pedidos.kitchen_tickets t where t.id = p_ticket_id for update;

  select m.role into v_role
  from pedidos.memberships m
  where m.user_id = v_uid
    and m.restaurant_id = v_ticket.restaurant_id
    and m.tenant_id = v_ticket.tenant_id
    and m.status = 'active'
    and m.role in ('merchant_owner', 'merchant_admin', 'manager', 'operator', 'kitchen');
  if not found then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'ticket_id', p_ticket_id,
    'expected_version', p_expected_version,
    'command', p_command
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_ticket.tenant_id, v_ticket.restaurant_id, p_idempotency_key, /* not a secret */ 'kds_advance_ticket.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_ticket.restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'kds_advance_ticket.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  if v_ticket.version <> p_expected_version then
    raise exception 'MP-ORDER-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  v_from := v_ticket.stage;
  v_target := null;
  v_order_command := null;
  if p_command = 'start_preparing' and v_from = 'new' then
    v_target := 'preparing';
    if v_order.status = 'confirmed' then
      v_order_command := 'start_preparing';
    elsif v_order.status <> 'preparing' then
      v_target := null;
    end if;
  elsif p_command = 'mark_ready' and v_from = 'preparing' then
    v_target := 'ready';
    if v_order.status = 'preparing' then
      v_order_command := 'mark_ready';
    elsif v_order.status <> 'ready' then
      v_target := null;
    end if;
  elsif p_command = 'recall' and v_from = 'ready' then
    v_target := 'preparing';
    if v_order.status = 'ready' then
      v_order_command := 'recall';
    elsif v_order.status <> 'preparing' then
      v_target := null;
    end if;
  end if;
  if v_target is null then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  update pedidos.kitchen_tickets
  set stage = v_target, version = version + 1
  where id = v_ticket.id
  returning * into v_ticket;

  if v_order_command is not null then
    v_order := pedidos_private.mobipedidos_apply_order_transition(
      v_order.id, v_order_command, v_uid, v_role, null, p_idempotency_key, /* not a secret */ 'kds'
    );
    -- The transition path skips the ticket (already at the target stage).
    select t.* into v_ticket from pedidos.kitchen_tickets t where t.id = p_ticket_id;
  end if;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_ticket.tenant_id, v_ticket.restaurant_id, v_uid, 'kds.ticket.' || p_command, 'kitchen_ticket', v_ticket.id,
    jsonb_build_object('stage', v_from, 'version', p_expected_version),
    jsonb_build_object('stage', v_ticket.stage, 'version', v_ticket.version, 'role', v_role,
                       'order_status', v_order.status, 'order_version', v_order.version),
    p_idempotency_key
  );

  perform pedidos_private.mobipedidos_enqueue_entity(
    v_ticket.tenant_id, v_ticket.restaurant_id,
    'mobipedidos.kitchen_ticket.' || v_ticket.stage::text || '.v1', 'kitchen_ticket', v_ticket.id,
    jsonb_build_object(
      'tenant_id', v_ticket.tenant_id,
      'restaurant_id', v_ticket.restaurant_id,
      'ticket_id', v_ticket.id,
      'order_id', v_ticket.order_id,
      'command', p_command,
      'from_stage', v_from,
      'stage', v_ticket.stage,
      'version', v_ticket.version,
      'order_status', v_order.status,
      'test', v_order.is_test,
      'event_version', 1
    )
  );

  v_receipt := jsonb_build_object(
    'ticket_id', v_ticket.id,
    'order_id', v_ticket.order_id,
    'stage', v_ticket.stage,
    'version', v_ticket.version,
    'order_status', v_order.status,
    'order_version', v_order.version,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 200, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_ticket.restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Couriers: create / update (owner, admin, manager).
-- ---------------------------------------------------------------------------

-- Validates an optional membership link: same restaurant and tenant, role
-- courier, active, and not linked to another courier row.
create or replace function pedidos_private.mobipedidos_check_courier_membership(
  p_restaurant_id uuid,
  p_tenant_id uuid,
  p_membership_id uuid,
  p_courier_id uuid
) returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if p_membership_id is null then
    return;
  end if;
  if not exists (
    select 1 from pedidos.memberships m
    where m.id = p_membership_id
      and m.restaurant_id = p_restaurant_id
      and m.tenant_id = p_tenant_id
      and m.role = 'courier'
      and m.status = 'active'
  ) then
    raise exception 'MP-DISPATCH-422-MEMBERSHIP' using errcode = 'P0001';
  end if;
  if exists (
    select 1 from pedidos.couriers k
    where k.membership_id = p_membership_id
      and (p_courier_id is null or k.id <> p_courier_id)
  ) then
    raise exception 'MP-DISPATCH-409-COURIER_LINKED' using errcode = 'P0001';
  end if;
end;
$$;

create or replace function pedidos.mobipedidos_create_courier(
  p_restaurant_id uuid,
  p_display_name text,
  p_membership_id uuid,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_tenant_id uuid;
  v_role pedidos.membership_role;
  v_name text := btrim(p_display_name);
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_courier pedidos.couriers%rowtype;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_restaurant_id is null or v_name is null or length(v_name) not between 1 and 120
    or not pedidos_private.mobipedidos_valid_idempotency_key(p_idempotency_key) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  select m.role, m.tenant_id into v_role, v_tenant_id
  from pedidos.memberships m
  where m.user_id = v_uid and m.restaurant_id = p_restaurant_id and m.status = 'active'
    and m.role in ('merchant_owner', 'merchant_admin', 'manager');
  if not found then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'restaurant_id', p_restaurant_id, 'display_name', v_name, 'membership_id', p_membership_id
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_tenant_id, p_restaurant_id, p_idempotency_key, /* not a secret */ 'create_courier.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = p_restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'create_courier.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  perform pedidos_private.mobipedidos_check_courier_membership(p_restaurant_id, v_tenant_id, p_membership_id, null);

  insert into pedidos.couriers (tenant_id, restaurant_id, display_name, membership_id, active, version)
  values (v_tenant_id, p_restaurant_id, v_name, p_membership_id, true, 1)
  returning * into v_courier;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_tenant_id, p_restaurant_id, v_uid, 'courier.create', 'courier', v_courier.id,
    null,
    jsonb_build_object('display_name', v_courier.display_name, 'membership_id', v_courier.membership_id,
                       'active', v_courier.active, 'version', v_courier.version, 'role', v_role),
    p_idempotency_key
  );

  v_receipt := jsonb_build_object(
    'courier_id', v_courier.id,
    'display_name', v_courier.display_name,
    'membership_id', v_courier.membership_id,
    'active', v_courier.active,
    'version', v_courier.version,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 201, response_body = v_receipt, completed_at = now()
  where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- Full replace of the editable fields (display_name, membership link, active).
create or replace function pedidos.mobipedidos_update_courier(
  p_courier_id uuid,
  p_expected_version integer,
  p_display_name text,
  p_membership_id uuid,
  p_active boolean,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_role pedidos.membership_role;
  v_name text := btrim(p_display_name);
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_before pedidos.couriers%rowtype;
  v_courier pedidos.couriers%rowtype;
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_courier_id is null or p_expected_version is null or p_active is null
    or v_name is null or length(v_name) not between 1 and 120
    or not pedidos_private.mobipedidos_valid_idempotency_key(p_idempotency_key) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  select k.* into v_before from pedidos.couriers k where k.id = p_courier_id for update;
  if not found then
    raise exception 'MP-DISPATCH-404-COURIER' using errcode = 'P0001';
  end if;

  select m.role into v_role
  from pedidos.memberships m
  where m.user_id = v_uid and m.restaurant_id = v_before.restaurant_id and m.tenant_id = v_before.tenant_id
    and m.status = 'active' and m.role in ('merchant_owner', 'merchant_admin', 'manager');
  if not found then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'courier_id', p_courier_id, 'expected_version', p_expected_version, 'display_name', v_name,
    'membership_id', p_membership_id, 'active', p_active
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_before.tenant_id, v_before.restaurant_id, p_idempotency_key, /* not a secret */ 'update_courier.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_before.restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'update_courier.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  if v_before.version <> p_expected_version then
    raise exception 'MP-DISPATCH-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  perform pedidos_private.mobipedidos_check_courier_membership(
    v_before.restaurant_id, v_before.tenant_id, p_membership_id, v_before.id
  );

  if not p_active and v_before.active and exists (
    select 1 from pedidos.deliveries d
    where d.courier_id = v_before.id and d.status in ('assigned', 'in_transit')
  ) then
    raise exception 'MP-DISPATCH-409-COURIER_BUSY' using errcode = 'P0001';
  end if;

  update pedidos.couriers
  set display_name = v_name, membership_id = p_membership_id, active = p_active, version = version + 1
  where id = v_before.id
  returning * into v_courier;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_courier.tenant_id, v_courier.restaurant_id, v_uid, 'courier.update', 'courier', v_courier.id,
    jsonb_build_object('display_name', v_before.display_name, 'membership_id', v_before.membership_id,
                       'active', v_before.active, 'version', v_before.version),
    jsonb_build_object('display_name', v_courier.display_name, 'membership_id', v_courier.membership_id,
                       'active', v_courier.active, 'version', v_courier.version, 'role', v_role),
    p_idempotency_key
  );

  v_receipt := jsonb_build_object(
    'courier_id', v_courier.id,
    'display_name', v_courier.display_name,
    'membership_id', v_courier.membership_id,
    'active', v_courier.active,
    'version', v_courier.version,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 200, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_courier.restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Dispatch: pedidos.mobipedidos_dispatch_delivery.
--    One delivery row per order (deliveries.order_id is unique).
--    p_expected_version is the delivery version, 0 when none exists yet.
--
--    assign    (none|assigned|cancelled|failed) -> assigned   order confirmed|preparing|ready
--                                                             (or out_for_delivery after a failure)
--    unassign  assigned -> cancelled (courier cleared)
--    pick_up   assigned -> in_transit   order ready -> out_for_delivery
--    deliver   in_transit -> delivered  order out_for_delivery -> completed
--    fail      assigned|in_transit -> failed (reason required; order unchanged,
--              the delivery can be reassigned)
--
--    Dispatchers: owner, admin, manager, operator (every command).
--    The courier linked to the delivery: pick_up, deliver, fail.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_dispatch_delivery(
  p_order_id uuid,
  p_expected_version integer,
  p_command text,
  p_idempotency_key text,
  p_courier_id uuid default null,
  p_reason_code text default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order pedidos.orders%rowtype;
  v_membership pedidos.memberships%rowtype;
  v_delivery pedidos.deliveries%rowtype;
  v_has_delivery boolean;
  v_prev_courier_id uuid;
  v_is_dispatcher boolean;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_current_version integer;
  v_from pedidos.delivery_status;
  v_target pedidos.delivery_status;
  v_order_command text;
  v_reason text := nullif(btrim(p_reason_code), '');
  v_receipt jsonb;
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_order_id is null or p_expected_version is null or p_expected_version < 0 or p_command is null
    or not pedidos_private.mobipedidos_valid_idempotency_key(p_idempotency_key)
    or (p_reason_code is not null and length(p_reason_code) > 80) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if p_command not in ('assign', 'unassign', 'pick_up', 'deliver', 'fail') then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;
  if (p_command = 'assign' and p_courier_id is null) or (p_command = 'fail' and v_reason is null) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not found then
    raise exception 'MP-ORDER-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select m.* into v_membership
  from pedidos.memberships m
  where m.user_id = v_uid and m.restaurant_id = v_order.restaurant_id
    and m.tenant_id = v_order.tenant_id and m.status = 'active';
  if not found then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  v_is_dispatcher := v_membership.role in ('merchant_owner', 'merchant_admin', 'manager', 'operator');

  select d.* into v_delivery from pedidos.deliveries d where d.order_id = v_order.id for update;
  v_has_delivery := found;
  v_prev_courier_id := v_delivery.courier_id;

  if not v_is_dispatcher then
    if v_membership.role <> 'courier'
      or p_command not in ('pick_up', 'deliver', 'fail')
      or not v_has_delivery
      or v_delivery.courier_id is null
      or not exists (
        select 1 from pedidos.couriers k
        where k.id = v_delivery.courier_id and k.membership_id = v_membership.id and k.active
      ) then
      raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
    end if;
  end if;

  v_hash := pedidos_private.mobipedidos_sha256(jsonb_build_object(
    'order_id', p_order_id,
    'expected_version', p_expected_version,
    'command', p_command,
    'courier_id', p_courier_id,
    'reason_code', v_reason
  )::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_order.tenant_id, v_order.restaurant_id, p_idempotency_key, /* not a secret */ 'dispatch_delivery.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_order.restaurant_id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'dispatch_delivery.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  v_current_version := case when v_has_delivery then v_delivery.version else 0 end;
  if v_current_version <> p_expected_version then
    raise exception 'MP-ORDER-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  if v_order.order_type <> 'delivery' then
    raise exception 'MP-DISPATCH-422-ORDER_TYPE' using errcode = 'P0001';
  end if;

  v_from := case when v_has_delivery then v_delivery.status end;
  v_target := null;
  v_order_command := null;

  if p_command = 'assign' then
    if not exists (
      select 1 from pedidos.couriers k
      where k.id = p_courier_id and k.restaurant_id = v_order.restaurant_id
        and k.tenant_id = v_order.tenant_id and k.active
    ) then
      raise exception 'MP-DISPATCH-422-COURIER' using errcode = 'P0001';
    end if;
    if (v_from is null or v_from in ('assigned', 'cancelled', 'failed'))
      and (v_order.status in ('confirmed', 'preparing', 'ready')
           or (v_order.status = 'out_for_delivery' and v_from = 'failed')) then
      v_target := 'assigned';
    end if;
  elsif p_command = 'unassign' then
    if v_from = 'assigned' then
      v_target := 'cancelled';
    end if;
  elsif p_command = 'pick_up' then
    if v_from = 'assigned' and v_delivery.courier_id is not null then
      if v_order.status = 'ready' then
        v_target := 'in_transit';
        v_order_command := 'dispatch';
      elsif v_order.status = 'out_for_delivery' then
        v_target := 'in_transit';
      end if;
    end if;
  elsif p_command = 'deliver' then
    if v_from = 'in_transit' and v_order.status = 'out_for_delivery' then
      v_target := 'delivered';
      v_order_command := 'complete';
    end if;
  elsif p_command = 'fail' then
    if v_from in ('assigned', 'in_transit') then
      v_target := 'failed';
    end if;
  end if;

  if v_target is null then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  if not v_has_delivery then
    insert into pedidos.deliveries (tenant_id, restaurant_id, order_id, courier_id, status, assigned_at, version)
    values (v_order.tenant_id, v_order.restaurant_id, v_order.id, p_courier_id, 'assigned', now(), 1)
    returning * into v_delivery;
  else
    update pedidos.deliveries
    set status = v_target,
        courier_id = case p_command when 'assign' then p_courier_id when 'unassign' then null else courier_id end,
        assigned_at = case when p_command = 'assign' then now() else assigned_at end,
        picked_up_at = case when p_command = 'pick_up' then now() when p_command = 'assign' then null else picked_up_at end,
        delivered_at = case when p_command = 'deliver' then now() else delivered_at end,
        failed_at = case when p_command = 'fail' then now() when p_command = 'assign' then null else failed_at end,
        failure_reason = case when p_command = 'fail' then v_reason when p_command = 'assign' then null else failure_reason end,
        version = version + 1
    where id = v_delivery.id
    returning * into v_delivery;
  end if;

  if v_order_command is not null then
    v_order := pedidos_private.mobipedidos_apply_order_transition(
      v_order.id, v_order_command, v_uid, v_membership.role, v_reason, p_idempotency_key, /* not a secret */ 'dispatch'
    );
  end if;

  insert into pedidos.delivery_status_history (
    tenant_id, restaurant_id, delivery_id, order_id, courier_id, command,
    from_status, to_status, changed_by, reason_code
  ) values (
    v_delivery.tenant_id, v_delivery.restaurant_id, v_delivery.id, v_delivery.order_id,
    coalesce(v_delivery.courier_id, v_prev_courier_id), p_command,
    v_from, v_delivery.status, v_uid, v_reason
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_delivery.tenant_id, v_delivery.restaurant_id, v_uid, 'dispatch.delivery.' || p_command, 'delivery', v_delivery.id,
    jsonb_build_object('status', v_from, 'version', p_expected_version),
    jsonb_build_object('status', v_delivery.status, 'version', v_delivery.version, 'courier_id', v_delivery.courier_id,
                       'reason_code', v_reason, 'role', v_membership.role,
                       'order_status', v_order.status, 'order_version', v_order.version),
    p_idempotency_key
  );

  perform pedidos_private.mobipedidos_enqueue_entity(
    v_delivery.tenant_id, v_delivery.restaurant_id,
    'mobipedidos.delivery.' || v_delivery.status::text || '.v1', 'delivery', v_delivery.id,
    jsonb_build_object(
      'tenant_id', v_delivery.tenant_id,
      'restaurant_id', v_delivery.restaurant_id,
      'delivery_id', v_delivery.id,
      'order_id', v_delivery.order_id,
      'courier_id', v_delivery.courier_id,
      'command', p_command,
      'from_status', v_from,
      'status', v_delivery.status,
      'version', v_delivery.version,
      'order_status', v_order.status,
      'reason_code', v_reason,
      'test', v_order.is_test,
      'event_version', 1
    )
  );

  v_receipt := jsonb_build_object(
    'delivery_id', v_delivery.id,
    'order_id', v_delivery.order_id,
    'courier_id', v_delivery.courier_id,
    'status', v_delivery.status,
    'version', v_delivery.version,
    'order_status', v_order.status,
    'order_version', v_order.version,
    'idempotent_replay', false
  );

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 200, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_order.restaurant_id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. PII RPC: + courier of the active delivery (name + address, no phone).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_order_customer_details(p_order_ids uuid[])
returns table (
  order_id uuid,
  customer_display_name text,
  delivery_address jsonb,
  customer_phone_last4 text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_uid uuid := pedidos_private.current_user_id();
begin
  if v_uid is null then
    raise exception 'MP-ORDER-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_order_ids is null or cardinality(p_order_ids) = 0 then
    return;
  end if;
  if cardinality(p_order_ids) > 200 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  return query
  select o.id,
         o.customer_display_name,
         o.delivery_address,
         case when scope_check.full_access then c.phone_last4::text end
  from pedidos.orders o
  left join pedidos.customers c on c.id = o.customer_id
  cross join lateral (
    select
      exists (
        select 1 from pedidos.memberships m
        where m.user_id = v_uid
          and m.restaurant_id = o.restaurant_id
          and m.tenant_id = o.tenant_id
          and m.status = 'active'
          and m.role in ('merchant_owner', 'merchant_admin', 'manager', 'operator', 'cashier')
      )
      or (c.user_id is not null and c.user_id = v_uid) as full_access,
      exists (
        select 1
        from pedidos.deliveries d
        join pedidos.couriers k on k.id = d.courier_id
        join pedidos.memberships m on m.id = k.membership_id
        where d.order_id = o.id
          and d.status in ('assigned', 'in_transit')
          and k.active
          and k.restaurant_id = o.restaurant_id
          and m.user_id = v_uid
          and m.restaurant_id = o.restaurant_id
          and m.tenant_id = o.tenant_id
          and m.status = 'active'
          and m.role = 'courier'
      ) as courier_access
  ) as scope_check
  where o.id = any (p_order_ids)
    and (scope_check.full_access or scope_check.courier_access);
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Realtime: order events also reach the kds topic (a confirm in the ops
--    queue does not touch the ticket, and the kitchen cannot read the orders
--    topic); deliveries broadcast carries version. Payloads stay PII-free.
-- ---------------------------------------------------------------------------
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
  perform pedidos_private.realtime_broadcast(new.restaurant_id, 'kds', v_event, v_payload);
  if new.order_type = 'delivery' then
    perform pedidos_private.realtime_broadcast(new.restaurant_id, 'dispatch', v_event, v_payload);
  end if;
  return null;
end;
$$;
revoke all on function pedidos_private.realtime_orders_broadcast() from public, anon, authenticated;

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
      'version', new.version,
      'updated_at', new.updated_at
    )
  );
  return null;
end;
$$;
revoke all on function pedidos_private.realtime_deliveries_broadcast() from public, anon, authenticated;

drop trigger if exists deliveries_realtime_broadcast_update on pedidos.deliveries;
create trigger deliveries_realtime_broadcast_update
  after update on pedidos.deliveries
  for each row
  when (old.status is distinct from new.status
        or old.courier_id is distinct from new.courier_id
        or old.version is distinct from new.version)
  execute function pedidos_private.realtime_deliveries_broadcast();

-- ---------------------------------------------------------------------------
-- 9. Grants.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_enqueue_entity(uuid, uuid, text, text, uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_valid_idempotency_key(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_apply_order_transition(uuid, text, uuid, pedidos.membership_role, text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_check_courier_membership(uuid, uuid, uuid, uuid) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_transition_order(uuid, integer, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_transition_order(uuid, integer, text, text, text) to authenticated;

revoke all on function pedidos.mobipedidos_kds_advance_ticket(uuid, integer, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_kds_advance_ticket(uuid, integer, text, text) to authenticated;

revoke all on function pedidos.mobipedidos_create_courier(uuid, text, uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_create_courier(uuid, text, uuid, text) to authenticated;

revoke all on function pedidos.mobipedidos_update_courier(uuid, integer, text, uuid, boolean, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_update_courier(uuid, integer, text, uuid, boolean, text) to authenticated;

revoke all on function pedidos.mobipedidos_dispatch_delivery(uuid, integer, text, text, uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_dispatch_delivery(uuid, integer, text, text, uuid, text) to authenticated;

revoke all on function pedidos.mobipedidos_order_customer_details(uuid[]) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_order_customer_details(uuid[]) to authenticated;

commit;
