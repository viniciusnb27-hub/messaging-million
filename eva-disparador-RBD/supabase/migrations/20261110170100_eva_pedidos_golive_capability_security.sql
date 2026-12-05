-- MobiPedidos: espelho de 20261103100000 (pedidosfreemobi) no schema pedidos.
--
-- 1. Token de rastreio: HMAC-SHA256(id do pedido, segredo). O recibo em command_idempotency deixa
--    de guardar o token (gatilho), e o replay deriva o mesmo token. O segredo fica no Vault
--    (mobipedidos_tracking_token_hmac), nunca em tabela: no MP ele era uma tabela.
-- 2. Capability: pedidos_private.has_capability lê entitlement_cache.capabilities. PDV, caixa, KDS
--    e despacho viram wrapper fino sobre pedidos_private.*_core (MP-PLAN-402-CAPABILITY). Linha sem
--    entitlement ou capabilities vazio libera; com qualquer chave, só `true` libera. O catálogo e o
--    backfill vêm antes, em 20261110170000. Membro é pedidos_private.current_user_id(), não
--    auth.uid(): na EVA o membership aponta para o perfil.
-- 3. persist_order é a versão do Pix (20261110100010) só com o token novo. create_order é movido
--    sem mudar o corpo. Depois daqui, redefinir pedidos.mobipedidos_create_order apaga o wrapper:
--    mudança de corpo vai em pedidos_private.mobipedidos_create_order_core.
--
-- Não entra plan_limit_reached: o limite é da EVA (gatilho mobipedidos_orders_plan_limit).
-- Rate limit: fica na edge pedidos-order-core (createMemoryRateLimiter, IP só de cf-connecting-ip).
--
-- Pedido anterior a esta migration tem token aleatório: o replay dele devolve tracking_token nulo
-- em vez de um token errado. O rastreio com o token original continua valendo.
-- Rollback: forward-fix. Voltar as funções com alter function ... set schema pedidos, recriar
-- persist_order de 20261110100010 e drop trigger command_idempotency_strip_secrets.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): o segredo do Vault e o entitlement ficam fora do alcance do chamador; search_path vazio e nomes qualificados.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Segredo e token.
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from vault.secrets s where s.name = 'mobipedidos_tracking_token_hmac') then
    perform vault.create_secret(
      encode(extensions.gen_random_bytes(32), 'hex'),
      'mobipedidos_tracking_token_hmac',
      'MobiPedidos: chave do HMAC do token de rastreio');
  end if;
end;
$$;

create or replace function pedidos_private.mobipedidos_tracking_token(p_order_id uuid)
returns text
language sql stable security definer set search_path = ''
as $$
  select rtrim(translate(encode(
    extensions.hmac(convert_to(p_order_id::text, 'UTF8'), decode(s.decrypted_secret, 'hex'), 'sha256'),
    'base64'), '+/', '-_'), '=')
  from vault.decrypted_secrets s
  where s.name = 'mobipedidos_tracking_token_hmac'
  limit 1;
$$;

-- Adds the derived tracking token to an idempotent replay. Rows created before
-- this migration have a random token whose hash does not match the derived
-- one: their replay returns tracking_token = null instead of a wrong token.
create or replace function pedidos_private.mobipedidos_with_tracking_token(p_receipt jsonb)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order_id uuid;
  v_token text;
begin
  if p_receipt is null or coalesce((p_receipt ->> 'idempotent_replay')::boolean, false) is not true
    or not pedidos_private.mobipedidos_is_uuid(p_receipt ->> 'order_id') then
    return p_receipt;
  end if;
  v_order_id := (p_receipt ->> 'order_id')::uuid;
  v_token := pedidos_private.mobipedidos_tracking_token(v_order_id);
  if not exists (
    select 1 from pedidos.orders o
    where o.id = v_order_id and o.tracking_token_hash = pedidos_private.mobipedidos_sha256(v_token)
  ) then
    v_token := null;
  end if;
  return p_receipt || jsonb_build_object('tracking_token', v_token);
end;
$$;

-- Receipts are stored without the token, whatever command writes them.
create or replace function pedidos_private.mobipedidos_strip_receipt_secrets()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.response_body is not null and jsonb_typeof(new.response_body) = 'object'
    and new.response_body ? 'tracking_token' then
    new.response_body := new.response_body - 'tracking_token';
  end if;
  return new;
end;
$$;

drop trigger if exists command_idempotency_strip_secrets on pedidos_private.command_idempotency;
create trigger command_idempotency_strip_secrets
  before insert or update of response_body on pedidos_private.command_idempotency
  for each row execute function pedidos_private.mobipedidos_strip_receipt_secrets();

-- Tokens already stored in clear (test data) are removed.
update pedidos_private.command_idempotency
set response_body = response_body - 'tracking_token'
where response_body ? 'tracking_token';

-- ---------------------------------------------------------------------------
-- 2. persist_order do Pix com o token derivado.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_persist_order(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_menu_version_id uuid,
  p_order_type pedidos.order_type,
  p_payment_method pedidos.payment_method,
  p_payment_status pedidos.payment_status,
  p_customer_name text,
  p_customer_phone_last4 text,
  p_lines jsonb,
  p_subtotal_cents bigint,
  p_delivery_fee_cents bigint,
  p_delivery_zone_id uuid,
  p_delivery_address jsonb,
  p_notes text,
  p_is_test boolean,
  p_estimated_minutes integer,
  p_source text,
  p_changed_by uuid,
  p_initial_status pedidos.order_status default 'new',
  p_payment_expires_at timestamptz default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_order_id uuid := gen_random_uuid();
  v_customer_id uuid;
  v_item_id uuid;
  v_line jsonb;
  v_number bigint;
  v_order_number text;
  v_token text;
  v_total bigint := p_subtotal_cents + p_delivery_fee_cents;
  v_event jsonb;
begin
  -- Per-restaurant order number (row lock on the counter).
  insert into pedidos_private.restaurant_order_counters as c (restaurant_id, last_number)
  values (p_restaurant_id, 1)
  on conflict (restaurant_id) do update
    set last_number = c.last_number + 1, updated_at = now()
  returning c.last_number into v_number;
  v_order_number := case when v_number < 10000 then lpad(v_number::text, 4, '0') else v_number::text end;

  -- Tracking token: HMAC-SHA256(order id, segredo do Vault), base64url (43 chars). Só o sha256 é
  -- guardado; o replay deriva de novo.
  v_token := pedidos_private.mobipedidos_tracking_token(v_order_id);
  if v_token is null then
    raise exception 'MP-ORDER-503-UNAVAILABLE' using errcode = 'P0001';
  end if;

  if p_customer_phone_last4 is not null then
    v_customer_id := gen_random_uuid();
    insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4)
    values (v_customer_id, p_tenant_id, p_restaurant_id, p_customer_name, p_customer_phone_last4);
  end if;

  insert into pedidos.orders (
    id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash,
    order_number, status, order_type, payment_method, payment_status, version,
    subtotal_cents, delivery_fee_cents, discount_cents, total_cents,
    customer_display_name, delivery_zone_id, delivery_address, notes,
    is_test, estimated_minutes, payment_expires_at
  ) values (
    v_order_id, p_tenant_id, p_restaurant_id, p_menu_version_id, v_customer_id,
    pedidos_private.mobipedidos_sha256(v_token),
    v_order_number, p_initial_status, p_order_type, p_payment_method,
    p_payment_status, 1,
    p_subtotal_cents, p_delivery_fee_cents, 0, v_total,
    p_customer_name, p_delivery_zone_id, p_delivery_address, p_notes,
    p_is_test, p_estimated_minutes, p_payment_expires_at
  );

  for v_line in select l.value from jsonb_array_elements(p_lines) as l(value) loop
    v_item_id := gen_random_uuid();
    insert into pedidos.order_items (
      id, tenant_id, restaurant_id, order_id, product_id, product_name,
      quantity, unit_price_cents, total_price_cents, notes
    ) values (
      v_item_id, p_tenant_id, p_restaurant_id, v_order_id,
      (v_line ->> 'product_id')::uuid, v_line ->> 'product_name',
      (v_line ->> 'quantity')::integer, (v_line ->> 'unit_price_cents')::bigint,
      (v_line ->> 'quantity')::integer * (v_line ->> 'unit_price_cents')::bigint,
      v_line ->> 'notes'
    );
    insert into pedidos.order_item_modifiers (
      tenant_id, restaurant_id, order_item_id, modifier_option_id,
      modifier_name, option_name, price_adjustment_cents
    )
    select
      p_tenant_id, p_restaurant_id, v_item_id,
      (m.value ->> 'modifier_option_id')::uuid,
      m.value ->> 'modifier_name', m.value ->> 'option_name',
      (m.value ->> 'price_adjustment_cents')::bigint
    from jsonb_array_elements(v_line -> 'modifiers') as m(value);
  end loop;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, metadata
  ) values (
    p_tenant_id, p_restaurant_id, v_order_id, null, p_initial_status, p_changed_by,
    jsonb_build_object('source', p_source, 'command', 'create', 'test', p_is_test)
  );

  -- Pedido à espera do pagamento não existe para a cozinha nem para a operação: o ticket e o
  -- evento de criação saem na confirmação (mobipedidos_apply_order_transition, payment_confirmed).
  if p_initial_status = 'awaiting_payment' then
    return jsonb_build_object(
      'order_id', v_order_id,
      'order_number', v_order_number,
      'tracking_token', v_token,
      'total_cents', v_total
    );
  end if;

  insert into pedidos.kitchen_tickets (tenant_id, restaurant_id, order_id, stage)
  values (p_tenant_id, p_restaurant_id, v_order_id, 'new');

  v_event := jsonb_build_object(
    'tenant_id', p_tenant_id,
    'restaurant_id', p_restaurant_id,
    'order_id', v_order_id,
    'order_number', v_order_number,
    'status', 'new',
    'version', 1,
    'order_type', p_order_type,
    'total_cents', v_total,
    'test', p_is_test,
    'event_version', 1
  );
  -- The public checkout payload stays byte-for-byte the round-1 one.
  if p_source <> 'checkout' then
    v_event := v_event || jsonb_build_object('channel', p_source);
  end if;
  perform pedidos_private.mobipedidos_enqueue(
    p_tenant_id, p_restaurant_id, 'mobipedidos.order.created.v1', v_order_id, v_event
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'order_number', v_order_number,
    'tracking_token', v_token,
    'total_cents', v_total
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Capabilities.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.has_capability(p_restaurant_id uuid, p_capability text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select not exists (
    select 1
    from pedidos.entitlement_cache e
    where e.restaurant_id = p_restaurant_id
      and e.product_code = 'MOBIPEDIDOS'
      and e.capabilities <> '{}'::jsonb
      and (e.capabilities -> p_capability) is distinct from 'true'::jsonb
  );
$$;

-- SPA view of the gate: only members of the restaurant get an answer.
create or replace function pedidos.mobipedidos_has_capability(p_restaurant_id uuid, p_capability text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from pedidos.memberships m
    where m.restaurant_id = p_restaurant_id
      and m.user_id = (select pedidos_private.current_user_id())
      and m.status = 'active'
  ) and pedidos_private.has_capability(p_restaurant_id, p_capability);
$$;

-- Raises MP-PLAN-402-CAPABILITY for members of a restaurant whose plan lacks
-- the capability. Non-members fall through so the wrapped RPC keeps its own
-- 403/404 answer (no plan information leaks to outsiders).
create or replace function pedidos_private.mobipedidos_require_capability(p_restaurant_id uuid, p_capability text)
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if p_restaurant_id is not null
    and exists (
      select 1 from pedidos.memberships m
      where m.restaurant_id = p_restaurant_id
        and m.user_id = (select pedidos_private.current_user_id())
        and m.status = 'active'
    )
    and not pedidos_private.has_capability(p_restaurant_id, p_capability) then
    raise exception 'MP-PLAN-402-CAPABILITY' using errcode = 'P0001';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Move the gated/receipt RPC bodies to pedidos_private.*_core (unchanged).
-- ---------------------------------------------------------------------------
alter function pedidos.mobipedidos_create_order(text, text, jsonb) set schema pedidos_private;
alter function pedidos_private.mobipedidos_create_order(text, text, jsonb) rename to mobipedidos_create_order_core;
alter function pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb) set schema pedidos_private;
alter function pedidos_private.mobipedidos_pdv_create_order(uuid, text, jsonb) rename to mobipedidos_pdv_create_order_core;
alter function pedidos.mobipedidos_cashier_open_session(uuid, text, bigint, text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_cashier_open_session(uuid, text, bigint, text) rename to mobipedidos_cashier_open_session_core;
alter function pedidos.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text) rename to mobipedidos_cashier_register_movement_core;
alter function pedidos.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text) rename to mobipedidos_cashier_close_session_core;
alter function pedidos.mobipedidos_cashier_session_summary(uuid) set schema pedidos_private;
alter function pedidos_private.mobipedidos_cashier_session_summary(uuid) rename to mobipedidos_cashier_session_summary_core;
alter function pedidos.mobipedidos_kds_advance_ticket(uuid, integer, text, text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_kds_advance_ticket(uuid, integer, text, text) rename to mobipedidos_kds_advance_ticket_core;
alter function pedidos.mobipedidos_create_courier(uuid, text, uuid, text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_create_courier(uuid, text, uuid, text) rename to mobipedidos_create_courier_core;
alter function pedidos.mobipedidos_update_courier(uuid, integer, text, uuid, boolean, text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_update_courier(uuid, integer, text, uuid, boolean, text) rename to mobipedidos_update_courier_core;
alter function pedidos.mobipedidos_dispatch_delivery(uuid, integer, text, text, uuid, text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_dispatch_delivery(uuid, integer, text, text, uuid, text) rename to mobipedidos_dispatch_delivery_core;

-- ---------------------------------------------------------------------------
-- 5. Public wrappers (same signatures, defaults and grants as before).
-- ---------------------------------------------------------------------------
create function pedidos.mobipedidos_create_order(
  p_slug text,
  p_idempotency_key text,
  p_payload jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  return pedidos_private.mobipedidos_with_tracking_token(
    pedidos_private.mobipedidos_create_order_core(p_slug, p_idempotency_key, p_payload));
end;
$$;

create function pedidos.mobipedidos_pdv_create_order(
  p_restaurant_id uuid,
  p_idempotency_key text,
  p_payload jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(p_restaurant_id, 'mobipedidos.pdv');
  return pedidos_private.mobipedidos_with_tracking_token(
    pedidos_private.mobipedidos_pdv_create_order_core(p_restaurant_id, p_idempotency_key, p_payload));
end;
$$;

create function pedidos.mobipedidos_cashier_open_session(
  p_restaurant_id uuid,
  p_register_code text,
  p_opening_amount_cents bigint,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(p_restaurant_id, 'mobipedidos.cashier');
  return pedidos_private.mobipedidos_cashier_open_session_core(
    p_restaurant_id, p_register_code, p_opening_amount_cents, p_idempotency_key);
end;
$$;

create function pedidos.mobipedidos_cashier_register_movement(
  p_session_id uuid,
  p_expected_version integer,
  p_movement_type text,
  p_amount_cents bigint,
  p_reason text,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(
    (select s.restaurant_id from pedidos.cashier_sessions s where s.id = p_session_id), 'mobipedidos.cashier');
  return pedidos_private.mobipedidos_cashier_register_movement_core(
    p_session_id, p_expected_version, p_movement_type, p_amount_cents, p_reason, p_idempotency_key);
end;
$$;

create function pedidos.mobipedidos_cashier_close_session(
  p_session_id uuid,
  p_expected_version integer,
  p_counted_amount_cents bigint,
  p_notes text,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(
    (select s.restaurant_id from pedidos.cashier_sessions s where s.id = p_session_id), 'mobipedidos.cashier');
  return pedidos_private.mobipedidos_cashier_close_session_core(
    p_session_id, p_expected_version, p_counted_amount_cents, p_notes, p_idempotency_key);
end;
$$;

create function pedidos.mobipedidos_cashier_session_summary(p_session_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(
    (select s.restaurant_id from pedidos.cashier_sessions s where s.id = p_session_id), 'mobipedidos.cashier');
  return pedidos_private.mobipedidos_cashier_session_summary_core(p_session_id);
end;
$$;

create function pedidos.mobipedidos_kds_advance_ticket(
  p_ticket_id uuid,
  p_expected_version integer,
  p_command text,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(
    (select t.restaurant_id from pedidos.kitchen_tickets t where t.id = p_ticket_id), 'mobipedidos.kds');
  return pedidos_private.mobipedidos_kds_advance_ticket_core(p_ticket_id, p_expected_version, p_command, p_idempotency_key);
end;
$$;

create function pedidos.mobipedidos_create_courier(
  p_restaurant_id uuid,
  p_display_name text,
  p_membership_id uuid,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(p_restaurant_id, 'mobipedidos.dispatch');
  return pedidos_private.mobipedidos_create_courier_core(p_restaurant_id, p_display_name, p_membership_id, p_idempotency_key);
end;
$$;

create function pedidos.mobipedidos_update_courier(
  p_courier_id uuid,
  p_expected_version integer,
  p_display_name text,
  p_membership_id uuid,
  p_active boolean,
  p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(
    (select c.restaurant_id from pedidos.couriers c where c.id = p_courier_id), 'mobipedidos.dispatch');
  return pedidos_private.mobipedidos_update_courier_core(
    p_courier_id, p_expected_version, p_display_name, p_membership_id, p_active, p_idempotency_key);
end;
$$;

create function pedidos.mobipedidos_dispatch_delivery(
  p_order_id uuid,
  p_expected_version integer,
  p_command text,
  p_idempotency_key text,
  p_courier_id uuid default null,
  p_reason_code text default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_require_capability(
    (select o.restaurant_id from pedidos.orders o where o.id = p_order_id), 'mobipedidos.dispatch');
  return pedidos_private.mobipedidos_dispatch_delivery_core(
    p_order_id, p_expected_version, p_command, p_idempotency_key, p_courier_id, p_reason_code);
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Grants.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_tracking_token(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_with_tracking_token(jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_strip_receipt_secrets() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_persist_order(
  uuid, uuid, uuid, pedidos.order_type, pedidos.payment_method, pedidos.payment_status, text, text,
  jsonb, bigint, bigint, uuid, jsonb, text, boolean, integer, text, uuid, pedidos.order_status, timestamptz
) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.has_capability(uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_require_capability(uuid, text) from public, anon, authenticated, service_role;

revoke all on function pedidos_private.mobipedidos_create_order_core(text, text, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_pdv_create_order_core(uuid, text, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_cashier_open_session_core(uuid, text, bigint, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_cashier_register_movement_core(uuid, integer, text, bigint, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_cashier_close_session_core(uuid, integer, bigint, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_cashier_session_summary_core(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_kds_advance_ticket_core(uuid, integer, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_create_courier_core(uuid, text, uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_update_courier_core(uuid, integer, text, uuid, boolean, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_dispatch_delivery_core(uuid, integer, text, text, uuid, text) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_has_capability(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_has_capability(uuid, text) to authenticated;

revoke all on function pedidos.mobipedidos_create_order(text, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_create_order(text, text, jsonb) to service_role;

revoke all on function pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_cashier_open_session(uuid, text, bigint, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_cashier_session_summary(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_kds_advance_ticket(uuid, integer, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_create_courier(uuid, text, uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_update_courier(uuid, integer, text, uuid, boolean, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_dispatch_delivery(uuid, integer, text, text, uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb) to authenticated;
grant execute on function pedidos.mobipedidos_cashier_open_session(uuid, text, bigint, text) to authenticated;
grant execute on function pedidos.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text) to authenticated;
grant execute on function pedidos.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text) to authenticated;
grant execute on function pedidos.mobipedidos_cashier_session_summary(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_kds_advance_ticket(uuid, integer, text, text) to authenticated;
grant execute on function pedidos.mobipedidos_create_courier(uuid, text, uuid, text) to authenticated;
grant execute on function pedidos.mobipedidos_update_courier(uuid, integer, text, uuid, boolean, text) to authenticated;
grant execute on function pedidos.mobipedidos_dispatch_delivery(uuid, integer, text, text, uuid, text) to authenticated;

commit;
