-- MobiPedidos: núcleo de canais externos, parte 2: comandos.
--
-- Serviço (só service_role, chamados pela edge pedidos-channels):
--   mobipedidos_channel_resolve_connection  merchant externo -> loja
--   mobipedidos_channel_list_connections   conexões em operação do canal
--   mobipedidos_channel_receive_event       persiste e deduplica; depois disso a edge dá ack
--   mobipedidos_channel_claim_events        lease da caixa de entrada
--   mobipedidos_channel_finish_event        fim do processamento, com retry e dead letter
--   mobipedidos_channel_ingest_order        cria o pedido externo (forma canônica)
--   mobipedidos_channel_apply_status        status vindo do canal
--   mobipedidos_channel_set_reasons         motivos de cancelamento vindos do canal
--   mobipedidos_channel_record_store_state  estado da loja no canal
--   mobipedidos_channel_claim_outbox        lease dos comandos de saída
--   mobipedidos_channel_finish_outbox       fim da entrega, com retry e dead letter
--   mobipedidos_channel_purge_contacts      retenção do contato
--
-- Lojista (authenticated, com papel na loja):
--   mobipedidos_channel_overview, mobipedidos_channel_order_state,
--   mobipedidos_channel_order_contact, mobipedidos_channel_request_cancellation,
--   mobipedidos_channel_connect
--
-- A forma canônica é do MobiPedidos. Nenhum campo do iFood entra aqui: o adaptador traduz.
-- Não redefine mobipedidos_create_order nem mobipedidos_transition_order (dono: Pix).
-- O cancelamento externo tem caminho próprio porque vale em qualquer estado não final
-- e não depende da trava MP-ORDER-409-PAID: quem estorna o "pago no canal" é o canal.
--
-- Não aplicar em produção sem o dono pedir.
--
-- Rollback: drop das funções listadas acima e de mobipedidos_channel_cancel_external,
-- mobipedidos_channel_member, mobipedidos_channel_require_enabled, mobipedidos_channel_backoff.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): as tabelas de canal e a fila são privadas; o acesso é só por estas funções, com EXECUTE restrito.
begin;

create or replace function pedidos_private.mobipedidos_channel_backoff(p_attempts integer)
returns integer
language sql immutable set search_path = ''
as $$
  select least(3600, (power(2, least(p_attempts, 12)) * 10)::integer);
$$;

create or replace function pedidos_private.mobipedidos_channel_require_enabled()
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not coalesce(
    (select f.enabled from pedidos_private.runtime_flags f where f.key = 'channels_ingest_enabled'), false
  ) then
    raise exception 'MP-CHANNEL-503-DISABLED' using errcode = 'P0001';
  end if;
end;
$$;

-- Autoriza o lojista e devolve o papel. Mesmo erro para loja alheia e loja inexistente.
create or replace function pedidos_private.mobipedidos_channel_member(
  p_restaurant_id uuid,
  p_roles pedidos.membership_role[]
) returns pedidos.membership_role
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_role pedidos.membership_role;
begin
  select m.role into v_role
  from pedidos.memberships m
  where m.user_id = pedidos_private.current_user_id()
    and m.restaurant_id = p_restaurant_id
    and m.status = 'active'
    and m.role = any (p_roles);
  if not found then
    raise exception 'MP-CHANNEL-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  return v_role;
end;
$$;

-- ---------------------------------------------------------------------------
-- Conexão.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_channel_resolve_connection(
  p_channel_code text,
  p_external_merchant_id text
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
begin
  select c.* into v_conn
  from pedidos.channel_connections c
  where c.channel_code = p_channel_code
    and c.external_merchant_id = p_external_merchant_id
    and c.status in ('sandbox', 'active');
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  return jsonb_build_object(
    'connection_id', v_conn.id,
    'restaurant_id', v_conn.restaurant_id,
    'channel_code', v_conn.channel_code,
    'external_merchant_id', v_conn.external_merchant_id,
    'status', v_conn.status
  );
end;
$$;

-- Conexões em operação de um canal, para o tick da edge.
create or replace function pedidos.mobipedidos_channel_list_connections(p_channel_code text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'connection_id', c.id,
      'restaurant_id', c.restaurant_id,
      'channel_code', c.channel_code,
      'external_merchant_id', c.external_merchant_id,
      'status', c.status
    ) order by c.id)
    from pedidos.channel_connections c
    where c.channel_code = p_channel_code
      and c.status in ('sandbox', 'active')
      and c.external_merchant_id is not null
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Caixa de entrada.
-- p_event: {external_event_id, external_order_id?, event_type, external_status?,
--           occurred_at?, payload?}. payload não leva dado pessoal.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_channel_receive_event(
  p_connection_id uuid,
  p_event jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
  v_id uuid;
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();
  select c.* into v_conn from pedidos.channel_connections c
  where c.id = p_connection_id and c.status in ('sandbox', 'active');
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  if jsonb_typeof(p_event) is distinct from 'object' or nullif(p_event ->> 'external_event_id', '') is null then
    raise exception 'MP-CHANNEL-400-EVENT' using errcode = 'P0001';
  end if;

  insert into pedidos_private.channel_event_inbox (
    tenant_id, restaurant_id, connection_id, channel_code, external_event_id, external_order_id,
    event_type, external_status, occurred_at, payload, status
  ) values (
    v_conn.tenant_id, v_conn.restaurant_id, v_conn.id, v_conn.channel_code,
    p_event ->> 'external_event_id', p_event ->> 'external_order_id',
    coalesce(p_event ->> 'event_type', 'other'), p_event ->> 'external_status',
    (p_event ->> 'occurred_at')::timestamptz, coalesce(p_event -> 'payload', '{}'::jsonb),
    case when coalesce(p_event ->> 'event_type', 'other') = 'other' then 'ignored' else 'received' end
  )
  on conflict (connection_id, external_event_id) do nothing
  returning id into v_id;

  if v_id is null then
    select i.id into v_id from pedidos_private.channel_event_inbox i
    where i.connection_id = v_conn.id and i.external_event_id = p_event ->> 'external_event_id';
    return jsonb_build_object('inbox_id', v_id, 'duplicate', true);
  end if;
  return jsonb_build_object('inbox_id', v_id, 'duplicate', false);
end;
$$;

create or replace function pedidos.mobipedidos_channel_claim_events(
  p_limit integer default 50,
  p_lease_seconds integer default 60
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();
  with picked as (
    select i.id
    from pedidos_private.channel_event_inbox i
    where i.status in ('received', 'processing') and i.available_at <= now()
    order by i.received_at, i.id
    limit least(greatest(coalesce(p_limit, 50), 1), 200)
    for update skip locked
  ), claimed as (
    update pedidos_private.channel_event_inbox i
    set status = 'processing', attempts = i.attempts + 1,
        available_at = now() + make_interval(secs => greatest(coalesce(p_lease_seconds, 60), 5))
    from picked
    where i.id = picked.id
    returning i.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'inbox_id', c.id,
    'connection_id', c.connection_id,
    'restaurant_id', c.restaurant_id,
    'channel_code', c.channel_code,
    'external_event_id', c.external_event_id,
    'external_order_id', c.external_order_id,
    'event_type', c.event_type,
    'external_status', c.external_status,
    'occurred_at', c.occurred_at,
    'payload', c.payload,
    'attempts', c.attempts
  ) order by c.received_at, c.id), '[]'::jsonb) into v_rows
  from claimed c;
  return v_rows;
end;
$$;

-- p_outcome: processed | ignored | retry. Retry vira dead_letter na oitava tentativa.
create or replace function pedidos.mobipedidos_channel_finish_event(
  p_inbox_id uuid,
  p_outcome text,
  p_error text default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_row pedidos_private.channel_event_inbox%rowtype;
  v_status text;
begin
  if p_outcome not in ('processed', 'ignored', 'retry') then
    raise exception 'MP-CHANNEL-400-OUTCOME' using errcode = 'P0001';
  end if;
  select i.* into v_row from pedidos_private.channel_event_inbox i where i.id = p_inbox_id for update;
  if not found then
    raise exception 'MP-CHANNEL-404-EVENT' using errcode = 'P0001';
  end if;

  v_status := case
    when p_outcome <> 'retry' then p_outcome
    when v_row.attempts >= 8 then 'dead_letter'
    else 'received'
  end;
  update pedidos_private.channel_event_inbox
  set status = v_status,
      last_error = left(p_error, 500),
      processed_at = case when v_status in ('processed', 'ignored') then now() end,
      available_at = case
        when v_status = 'received'
          then now() + make_interval(secs => pedidos_private.mobipedidos_channel_backoff(v_row.attempts))
        else available_at
      end
  where id = p_inbox_id;

  if v_status = 'dead_letter' then
    update pedidos.channel_connections
    set last_error = 'event_dead_letter', updated_at = now()
    where id = v_row.connection_id;
    update pedidos.external_order_links
    set needs_review = 'event_dead_letter', updated_at = now()
    where connection_id = v_row.connection_id and external_order_id = v_row.external_order_id;
  end if;
  return jsonb_build_object('status', v_status);
end;
$$;

-- ---------------------------------------------------------------------------
-- Ingestão. Idempotente por loja, canal e id externo.
-- p_order: {external_order_id, display_code?, order_type, placed_at?, confirm_deadline_at?,
--   scheduled_for?, delivered_by?, notes?,
--   customer: {name, phone_last4?, phone?, localizer?, localizer_expires_at?},
--   delivery_address?, items: [{sku?, name, quantity, unit_price_cents, notes?,
--     modifiers?: [{sku?, modifier_name, option_name, price_adjustment_cents}]}],
--   subtotal_cents, delivery_fee_cents?, additional_fee_cents?, discount_cents?, total_cents,
--   channel_fee_cents?, payment: {method, prepaid_cents, pending_cents}}
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_channel_ingest_order(
  p_connection_id uuid,
  p_order jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
  v_link pedidos.external_order_links%rowtype;
  v_external_id text := nullif(btrim(p_order ->> 'external_order_id'), '');
  v_hash text;
  v_order_id uuid := gen_random_uuid();
  v_item_id uuid;
  v_customer_id uuid;
  v_menu_version uuid;
  v_number bigint;
  v_order_number text;
  v_type pedidos.order_type;
  v_method pedidos.payment_method;
  v_payment_status pedidos.payment_status;
  v_subtotal bigint;
  v_delivery bigint;
  v_additional bigint;
  v_discount bigint;
  v_total bigint;
  v_prepaid bigint;
  v_pending bigint;
  v_paid_on_channel boolean;
  v_is_test boolean;
  v_name text;
  v_phone_last4 text;
  v_line jsonb;
  v_quantity integer;
  v_unit bigint;
  v_items_total bigint := 0;
  v_mod_total bigint;
  v_source text;
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();

  select c.* into v_conn from pedidos.channel_connections c
  where c.id = p_connection_id and c.status in ('sandbox', 'active');
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  if jsonb_typeof(p_order) is distinct from 'object' or v_external_id is null
    or length(v_external_id) > 200 then
    raise exception 'MP-CHANNEL-400-ORDER' using errcode = 'P0001';
  end if;

  -- Duas entregas do mesmo pedido em paralelo: uma espera e cai no vínculo já gravado.
  perform pg_advisory_xact_lock(hashtextextended(
    'mobipedidos-channel-order:' || v_conn.restaurant_id::text || ':' || v_conn.channel_code || ':' || v_external_id, 0));

  v_hash := pedidos_private.mobipedidos_sha256(p_order::text);
  select l.* into v_link from pedidos.external_order_links l
  where l.restaurant_id = v_conn.restaurant_id
    and l.channel_code = v_conn.channel_code
    and l.external_order_id = v_external_id;
  if found then
    return jsonb_build_object(
      'order_id', v_link.order_id,
      'duplicate', true,
      'payload_changed', v_link.payload_hash is distinct from v_hash
    );
  end if;

  begin
    v_type := (p_order ->> 'order_type')::pedidos.order_type;
    v_method := (p_order #>> '{payment,method}')::pedidos.payment_method;
    v_subtotal := (p_order ->> 'subtotal_cents')::bigint;
    v_delivery := coalesce((p_order ->> 'delivery_fee_cents')::bigint, 0);
    v_additional := coalesce((p_order ->> 'additional_fee_cents')::bigint, 0);
    v_discount := coalesce((p_order ->> 'discount_cents')::bigint, 0);
    v_total := (p_order ->> 'total_cents')::bigint;
    v_prepaid := coalesce((p_order #>> '{payment,prepaid_cents}')::bigint, 0);
    v_pending := coalesce((p_order #>> '{payment,pending_cents}')::bigint, 0);
  exception when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'MP-CHANNEL-400-ORDER' using errcode = 'P0001';
  end;

  v_name := nullif(btrim(p_order #>> '{customer,name}'), '');
  if v_type is null or v_method is null or v_subtotal is null or v_total is null or v_name is null
    or jsonb_typeof(p_order -> 'items') is distinct from 'array'
    or jsonb_array_length(p_order -> 'items') = 0
    or least(v_subtotal, v_delivery, v_additional, v_discount, v_total, v_prepaid, v_pending) < 0
    or (v_type = 'delivery' and jsonb_typeof(p_order -> 'delivery_address') is distinct from 'object') then
    raise exception 'MP-CHANNEL-400-ORDER' using errcode = 'P0001';
  end if;
  if v_total <> v_subtotal + v_delivery + v_additional - v_discount or v_prepaid + v_pending <> v_total then
    raise exception 'MP-CHANNEL-422-TOTALS' using errcode = 'P0001';
  end if;

  v_paid_on_channel := v_pending = 0 and v_prepaid > 0;
  v_payment_status := case when v_paid_on_channel then 'paid' else 'pending' end;
  if v_paid_on_channel then
    v_method := 'online';
  end if;

  v_is_test := v_conn.status = 'sandbox';
  v_source := 'channel:' || v_conn.channel_code;
  v_menu_version := pedidos_private.mobipedidos_current_menu_version(v_conn.restaurant_id);

  insert into pedidos_private.restaurant_order_counters as c (restaurant_id, last_number)
  values (v_conn.restaurant_id, 1)
  on conflict (restaurant_id) do update
    set last_number = c.last_number + 1, updated_at = now()
  returning c.last_number into v_number;
  v_order_number := case when v_number < 10000 then lpad(v_number::text, 4, '0') else v_number::text end;

  v_phone_last4 := nullif(p_order #>> '{customer,phone_last4}', '');
  if v_phone_last4 is not null and v_phone_last4 ~ '^[0-9]{4}$' then
    v_customer_id := gen_random_uuid();
    insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4)
    values (v_customer_id, v_conn.tenant_id, v_conn.restaurant_id, v_name, v_phone_last4);
  end if;

  insert into pedidos.orders (
    id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash,
    order_number, status, order_type, payment_method, payment_status, version,
    subtotal_cents, delivery_fee_cents, additional_fee_cents, discount_cents, total_cents,
    customer_display_name, delivery_address, notes, is_test,
    channel, channel_fee_cents, paid_on_channel, external_display_code
  ) values (
    v_order_id, v_conn.tenant_id, v_conn.restaurant_id, v_menu_version, v_customer_id,
    pedidos_private.mobipedidos_sha256(encode(extensions.gen_random_bytes(32), 'hex')),
    v_order_number, 'new', v_type, v_method, v_payment_status, 1,
    v_subtotal, v_delivery, v_additional, v_discount, v_total,
    v_name, p_order -> 'delivery_address', left(p_order ->> 'notes', 500), v_is_test,
    v_conn.channel_code, (p_order ->> 'channel_fee_cents')::bigint, v_paid_on_channel,
    left(p_order ->> 'display_code', 40)
  );

  -- Preço vem do canal: é o que o cliente pagou lá. O sku só liga ao produto local.
  for v_line in select l.value from jsonb_array_elements(p_order -> 'items') as l(value) loop
    v_quantity := (v_line ->> 'quantity')::integer;
    v_unit := (v_line ->> 'unit_price_cents')::bigint;
    if v_quantity is null or v_quantity not between 1 and 999 or v_unit is null or v_unit < 0
      or nullif(btrim(v_line ->> 'name'), '') is null then
      raise exception 'MP-CHANNEL-400-ORDER' using errcode = 'P0001';
    end if;

    v_item_id := gen_random_uuid();
    insert into pedidos.order_items (
      id, tenant_id, restaurant_id, order_id, product_id, product_name,
      quantity, unit_price_cents, total_price_cents, notes
    ) values (
      v_item_id, v_conn.tenant_id, v_conn.restaurant_id, v_order_id,
      (select p.id from pedidos.products p
       where p.menu_version_id = v_menu_version
         and p.sku::text = v_line ->> 'sku'),
      left(btrim(v_line ->> 'name'), 180), v_quantity, v_unit, v_quantity * v_unit,
      left(v_line ->> 'notes', 500)
    );

    insert into pedidos.order_item_modifiers (
      tenant_id, restaurant_id, order_item_id, modifier_name, option_name, price_adjustment_cents
    )
    select v_conn.tenant_id, v_conn.restaurant_id, v_item_id,
      coalesce(nullif(btrim(m.value ->> 'modifier_name'), ''), 'Adicional'),
      coalesce(nullif(btrim(m.value ->> 'option_name'), ''), 'Opção'),
      coalesce((m.value ->> 'price_adjustment_cents')::bigint, 0)
    from jsonb_array_elements(
      case when jsonb_typeof(v_line -> 'modifiers') = 'array' then v_line -> 'modifiers' else '[]'::jsonb end
    ) as m(value);

    select coalesce(sum((m.value ->> 'price_adjustment_cents')::bigint), 0) into v_mod_total
    from jsonb_array_elements(
      case when jsonb_typeof(v_line -> 'modifiers') = 'array' then v_line -> 'modifiers' else '[]'::jsonb end
    ) as m(value);
    v_items_total := v_items_total + v_quantity * (v_unit + v_mod_total);
  end loop;

  if v_items_total <> v_subtotal then
    raise exception 'MP-CHANNEL-422-TOTALS' using errcode = 'P0001';
  end if;

  insert into pedidos.external_order_links (
    tenant_id, restaurant_id, order_id, channel_code, external_order_id, connection_id,
    display_code, confirm_deadline_at, scheduled_for, delivered_by,
    prepaid_cents, pending_cents, payload_hash
  ) values (
    v_conn.tenant_id, v_conn.restaurant_id, v_order_id, v_conn.channel_code, v_external_id, v_conn.id,
    left(p_order ->> 'display_code', 40), (p_order ->> 'confirm_deadline_at')::timestamptz,
    (p_order ->> 'scheduled_for')::timestamptz, p_order ->> 'delivered_by',
    v_prepaid, v_pending, v_hash
  );

  if nullif(p_order #>> '{customer,phone}', '') is not null
    or nullif(p_order #>> '{customer,localizer}', '') is not null then
    insert into pedidos_private.channel_order_contacts (
      order_id, tenant_id, restaurant_id, channel_code, phone, localizer, localizer_expires_at, purge_after
    ) values (
      v_order_id, v_conn.tenant_id, v_conn.restaurant_id, v_conn.channel_code,
      nullif(p_order #>> '{customer,phone}', ''), nullif(p_order #>> '{customer,localizer}', ''),
      (p_order #>> '{customer,localizer_expires_at}')::timestamptz, now() + interval '7 days'
    );
  end if;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, metadata
  ) values (
    v_conn.tenant_id, v_conn.restaurant_id, v_order_id, null, 'new',
    jsonb_build_object('source', v_source, 'command', 'create', 'test', v_is_test)
  );

  insert into pedidos.kitchen_tickets (tenant_id, restaurant_id, order_id, stage)
  values (v_conn.tenant_id, v_conn.restaurant_id, v_order_id, 'new');

  perform pedidos_private.mobipedidos_enqueue(
    v_conn.tenant_id, v_conn.restaurant_id, 'mobipedidos.order.created.v1', v_order_id,
    jsonb_build_object(
      'tenant_id', v_conn.tenant_id,
      'restaurant_id', v_conn.restaurant_id,
      'order_id', v_order_id,
      'order_number', v_order_number,
      'status', 'new',
      'version', 1,
      'order_type', v_type,
      'total_cents', v_total,
      'channel', v_conn.channel_code,
      'test', v_is_test,
      'event_version', 1
    )
  );

  return jsonb_build_object('order_id', v_order_id, 'order_number', v_order_number, 'duplicate', false);
end;
$$;

-- ---------------------------------------------------------------------------
-- Cancelamento vindo de fora. Vale em qualquer estado não final. Sem estorno aqui:
-- "pago no canal" é devolvido pelo canal, e o caixa da loja nunca recebeu esse dinheiro.
-- Espelha ticket, histórico, auditoria, outbox e medição de apply_order_transition.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_channel_cancel_external(
  p_order pedidos.orders,
  p_reason_code text,
  p_source text
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_positive_id uuid;
begin
  update pedidos.orders
  set status = 'cancelled', version = version + 1
  where id = p_order.id
  returning * into v_order;

  update pedidos.kitchen_tickets
  set stage = 'cancelled', version = version + 1
  where order_id = v_order.id and stage is distinct from 'cancelled';

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, reason_code, metadata
  ) values (
    v_order.tenant_id, v_order.restaurant_id, v_order.id, p_order.status, 'cancelled', left(p_reason_code, 80),
    jsonb_build_object('source', p_source, 'command', 'cancel', 'version', v_order.version, 'test', v_order.is_test)
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_order.tenant_id, v_order.restaurant_id, 'order.transition.external_cancel', 'order', v_order.id,
    jsonb_build_object('status', p_order.status, 'version', p_order.version),
    jsonb_build_object('status', 'cancelled', 'version', v_order.version,
                       'reason_code', left(p_reason_code, 80), 'source', p_source,
                       'paid_on_channel', v_order.paid_on_channel)
  );

  perform pedidos_private.mobipedidos_enqueue(
    v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.cancelled.v1', v_order.id,
    jsonb_build_object(
      'tenant_id', v_order.tenant_id,
      'restaurant_id', v_order.restaurant_id,
      'order_id', v_order.id,
      'order_number', v_order.order_number,
      'from_status', p_order.status,
      'status', 'cancelled',
      'version', v_order.version,
      'order_type', v_order.order_type,
      'reason_code', left(p_reason_code, 80),
      'channel', v_order.channel,
      'test', v_order.is_test,
      'event_version', 1
    )
  );

  select b.positive_event_id into v_positive_id
  from pedidos_private.order_billable_events b
  where b.order_id = v_order.id and b.state = 'billable'
  for update;
  if found then
    perform pedidos_private.mobipedidos_enqueue(
      v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.billable_reversed.v1', v_order.id,
      jsonb_build_object(
        'tenant_id', v_order.tenant_id,
        'restaurant_id', v_order.restaurant_id,
        'order_id', v_order.id,
        'positive_event_id', v_positive_id,
        'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1',
        'quantity', -1,
        'reason', 'merchant_unavailable',
        'event_version', 1
      )
    );
    update pedidos_private.order_billable_events
    set state = 'reversed', updated_at = now()
    where order_id = v_order.id;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Status vindo do canal. Corrida com operador: a linha do pedido é travada, o status
-- nunca volta, repetição é neutra e o caminho até o alvo usa a mesma máquina de estado.
-- p_target: confirmed | preparing | ready | out_for_delivery | completed | cancelled |
--           cancellation_requested | cancellation_failed
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_channel_apply_status(
  p_connection_id uuid,
  p_external_order_id text,
  p_target text,
  p_external_status text default null,
  p_reason_code text default null,
  p_request_id text default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
  v_link pedidos.external_order_links%rowtype;
  v_order pedidos.orders%rowtype;
  v_source text;
  v_rank integer;
  v_target_rank integer;
  v_command text;
  v_outcome text := 'applied';
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();
  select c.* into v_conn from pedidos.channel_connections c where c.id = p_connection_id;
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  if p_target not in ('confirmed', 'preparing', 'ready', 'out_for_delivery', 'completed', 'cancelled',
                      'cancellation_requested', 'cancellation_failed') then
    raise exception 'MP-CHANNEL-400-STATUS' using errcode = 'P0001';
  end if;

  -- O escopo vem da conexão: outra loja nunca alcança este pedido.
  select l.* into v_link from pedidos.external_order_links l
  where l.restaurant_id = v_conn.restaurant_id
    and l.channel_code = v_conn.channel_code
    and l.external_order_id = p_external_order_id;
  if not found then
    raise exception 'MP-CHANNEL-404-ORDER' using errcode = 'P0001';
  end if;

  select o.* into v_order from pedidos.orders o where o.id = v_link.order_id for update;
  v_source := 'channel:' || v_conn.channel_code;

  update pedidos.external_order_links
  set external_status = coalesce(p_external_status, external_status),
      external_status_at = now(),
      updated_at = now()
  where id = v_link.id;

  if p_target = 'cancellation_requested' then
    return jsonb_build_object('order_id', v_order.id, 'outcome', 'noted', 'status', v_order.status);
  end if;

  if p_target = 'cancellation_failed' then
    update pedidos.external_order_links
    set cancellation_state = 'failed', needs_review = 'cancellation_failed', updated_at = now()
    where id = v_link.id;
    return jsonb_build_object('order_id', v_order.id, 'outcome', 'noted', 'status', v_order.status);
  end if;

  if p_target = 'cancelled' then
    if v_order.status = 'cancelled' then
      return jsonb_build_object('order_id', v_order.id, 'outcome', 'noop', 'status', v_order.status);
    end if;
    if v_order.status = 'completed' then
      update pedidos.external_order_links
      set needs_review = 'cancelled_after_completed', updated_at = now()
      where id = v_link.id;
      return jsonb_build_object('order_id', v_order.id, 'outcome', 'conflict', 'status', v_order.status);
    end if;
    perform pedidos_private.mobipedidos_channel_cancel_external(v_order, p_reason_code, v_source);
    update pedidos.external_order_links
    set cancellation_state = 'cancelled', cancellation_reason_code = left(p_reason_code, 80),
        confirm_deadline_at = null, updated_at = now()
    where id = v_link.id;
    return jsonb_build_object('order_id', v_order.id, 'outcome', 'applied', 'status', 'cancelled');
  end if;

  if v_order.status = 'cancelled' then
    return jsonb_build_object('order_id', v_order.id, 'outcome', 'noop', 'status', v_order.status);
  end if;

  v_target_rank := case p_target
    when 'confirmed' then 1 when 'preparing' then 2 when 'ready' then 3
    when 'out_for_delivery' then 4 when 'completed' then 5
  end;
  if p_target = 'out_for_delivery' and v_order.order_type <> 'delivery' then
    v_target_rank := 3;
  end if;

  loop
    v_rank := case v_order.status
      when 'new' then 0 when 'confirmed' then 1 when 'preparing' then 2
      when 'ready' then 3 when 'out_for_delivery' then 4 when 'completed' then 5
    end;
    if v_rank >= v_target_rank then
      if v_outcome = 'applied' and v_rank > v_target_rank then
        v_outcome := 'noop';
      end if;
      exit;
    end if;
    v_command := case v_order.status
      when 'new' then 'confirm'
      when 'confirmed' then 'start_preparing'
      when 'preparing' then 'mark_ready'
      when 'ready' then case
        when v_order.order_type = 'delivery' then 'dispatch' else 'complete' end
      when 'out_for_delivery' then 'complete'
    end;
    v_order := pedidos_private.mobipedidos_apply_order_transition(
      v_order.id, v_command, null, null, p_reason_code, p_request_id, v_source);
  end loop;

  if v_order.status <> 'new' then
    update pedidos.external_order_links
    set confirm_deadline_at = null, updated_at = now()
    where id = v_link.id and confirm_deadline_at is not null;
  end if;
  return jsonb_build_object('order_id', v_order.id, 'outcome', v_outcome, 'status', v_order.status);
end;
$$;

-- p_reasons: [{code, description}], sempre vindos do canal, nunca fixos no código.
create or replace function pedidos.mobipedidos_channel_set_reasons(
  p_connection_id uuid,
  p_external_order_id text,
  p_reasons jsonb
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
begin
  select c.* into v_conn from pedidos.channel_connections c where c.id = p_connection_id;
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  if jsonb_typeof(p_reasons) is distinct from 'array' or exists (
    select 1 from jsonb_array_elements(p_reasons) r(value)
    where nullif(r.value ->> 'code', '') is null or nullif(r.value ->> 'description', '') is null
  ) then
    raise exception 'MP-CHANNEL-400-REASONS' using errcode = 'P0001';
  end if;
  update pedidos.external_order_links
  set cancellation_reasons = p_reasons, updated_at = now()
  where restaurant_id = v_conn.restaurant_id
    and channel_code = v_conn.channel_code
    and external_order_id = p_external_order_id;
  if not found then
    raise exception 'MP-CHANNEL-404-ORDER' using errcode = 'P0001';
  end if;
end;
$$;

create or replace function pedidos.mobipedidos_channel_record_store_state(
  p_connection_id uuid,
  p_state text,
  p_polled boolean default false,
  p_error text default null
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update pedidos.channel_connections
  set store_state = coalesce(p_state, store_state),
      store_state_at = case when p_state is not null then now() else store_state_at end,
      last_polled_at = case when p_polled then now() else last_polled_at end,
      last_error = left(p_error, 500),
      updated_at = now()
  where id = p_connection_id;
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Consumidor de outbox: só os comandos de canal. Os demais eventos seguem intactos
-- para o consumidor da EVA. Fora do caminho crítico: roda depois do commit do pedido.
-- ---------------------------------------------------------------------------
create index if not exists outbox_channel_command_claim_idx
  on pedidos_private.outbox_events (available_at, created_at)
  where event_type = 'mobipedidos.channel.command.v1' and status in ('pending', 'retry', 'processing');

create or replace function pedidos.mobipedidos_channel_claim_outbox(
  p_limit integer default 50,
  p_lease_seconds integer default 60
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();

  -- Pedido cancelado pelo canal antes da entrega: não há mais o que avisar.
  update pedidos_private.outbox_events e
  set status = 'delivered', delivered_at = now(), last_error = 'skipped_order_cancelled'
  from pedidos.orders o
  where o.id = e.aggregate_id and o.status = 'cancelled'
    and e.event_type = 'mobipedidos.channel.command.v1'
    and e.status in ('pending', 'retry')
    and e.payload ->> 'command' <> 'cancel';

  with picked as (
    select e.id
    from pedidos_private.outbox_events e
    where e.event_type = 'mobipedidos.channel.command.v1'
      and e.status in ('pending', 'retry', 'processing')
      and e.available_at <= now()
    order by e.created_at, e.id
    limit least(greatest(coalesce(p_limit, 50), 1), 200)
    for update skip locked
  ), claimed as (
    update pedidos_private.outbox_events e
    set status = 'processing', attempts = e.attempts + 1,
        available_at = now() + make_interval(secs => greatest(coalesce(p_lease_seconds, 60), 5))
    from picked
    where e.id = picked.id
    returning e.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'outbox_id', c.id,
    'restaurant_id', c.restaurant_id,
    'attempts', c.attempts,
    'payload', c.payload
  ) order by c.created_at, c.id), '[]'::jsonb) into v_rows
  from claimed c;
  return v_rows;
end;
$$;

create or replace function pedidos.mobipedidos_channel_finish_outbox(
  p_outbox_id uuid,
  p_ok boolean,
  p_retryable boolean default true,
  p_error text default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_row pedidos_private.outbox_events%rowtype;
  v_status pedidos.outbox_status;
begin
  select e.* into v_row from pedidos_private.outbox_events e
  where e.id = p_outbox_id and e.event_type = 'mobipedidos.channel.command.v1'
  for update;
  if not found then
    raise exception 'MP-CHANNEL-404-OUTBOX' using errcode = 'P0001';
  end if;

  v_status := case
    when p_ok then 'delivered'
    when p_retryable and v_row.attempts < 8 then 'retry'
    else 'dead_letter'
  end;
  update pedidos_private.outbox_events
  set status = v_status,
      last_error = left(p_error, 500),
      delivered_at = case when p_ok then now() end,
      available_at = case
        when v_status = 'retry'
          then now() + make_interval(secs => pedidos_private.mobipedidos_channel_backoff(v_row.attempts))
        else available_at
      end
  where id = p_outbox_id;

  if v_status = 'dead_letter' then
    update pedidos.external_order_links
    set needs_review = 'outbound_' || (v_row.payload ->> 'command') || '_failed',
        cancellation_state = case
          when v_row.payload ->> 'command' = 'cancel' then 'failed' else cancellation_state end,
        updated_at = now()
    where order_id = v_row.aggregate_id;
  end if;
  return jsonb_build_object('status', v_status);
end;
$$;

create or replace function pedidos.mobipedidos_channel_purge_contacts()
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_count integer;
begin
  delete from pedidos_private.channel_order_contacts c where c.purge_after <= now();
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- ---------------------------------------------------------------------------
-- Lojista.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_channel_overview(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_channel_member(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  return jsonb_build_object(
    'ingest_enabled', coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'channels_ingest_enabled'), false),
    'connect_enabled', coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'channels_connect_enabled'), false),
    'connections', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id,
        'channel_code', c.channel_code,
        'status', c.status,
        'external_merchant_id', c.external_merchant_id,
        'store_state', c.store_state,
        'store_state_at', c.store_state_at,
        'last_polled_at', c.last_polled_at,
        'last_error', c.last_error,
        'needs_review', (
          select count(*) from pedidos.external_order_links l
          where l.connection_id = c.id and l.needs_review is not null
        )
      ) order by c.channel_code)
      from pedidos.channel_connections c
      where c.restaurant_id = p_restaurant_id
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function pedidos.mobipedidos_channel_order_state(p_restaurant_id uuid, p_order_ids uuid[])
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_channel_member(
    p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'kitchen', 'cashier']::pedidos.membership_role[]);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'order_id', l.order_id,
      'channel_code', l.channel_code,
      'display_code', l.display_code,
      'external_status', l.external_status,
      'confirm_deadline_at', l.confirm_deadline_at,
      'scheduled_for', l.scheduled_for,
      'delivered_by', l.delivered_by,
      'prepaid_cents', l.prepaid_cents,
      'pending_cents', l.pending_cents,
      'cancellation_state', l.cancellation_state,
      'cancellation_reasons', l.cancellation_reasons,
      'needs_review', l.needs_review
    ))
    from pedidos.external_order_links l
    where l.restaurant_id = p_restaurant_id and l.order_id = any (p_order_ids)
  ), '[]'::jsonb);
end;
$$;

-- Leitura de contato fica auditada: é dado pessoal com retenção curta.
create or replace function pedidos.mobipedidos_channel_order_contact(p_order_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_contact pedidos_private.channel_order_contacts%rowtype;
begin
  select c.* into v_contact from pedidos_private.channel_order_contacts c where c.order_id = p_order_id;
  if not found then
    -- Sem contato e pedido alheio respondem igual.
    raise exception 'MP-CHANNEL-404-CONTACT' using errcode = 'P0001';
  end if;
  perform pedidos_private.mobipedidos_channel_member(
    v_contact.restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'courier']::pedidos.membership_role[]);
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id
  ) values (
    v_contact.tenant_id, v_contact.restaurant_id, pedidos_private.current_user_id(),
    'order.channel_contact.read', 'order', v_contact.order_id
  );
  return jsonb_build_object(
    'phone', v_contact.phone,
    'localizer', v_contact.localizer,
    'localizer_expires_at', v_contact.localizer_expires_at
  );
end;
$$;

-- O pedido só muda quando o canal confirmar: o pedido de cancelamento é assíncrono.
create or replace function pedidos.mobipedidos_channel_request_cancellation(
  p_order_id uuid,
  p_expected_version integer,
  p_reason_code text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_link pedidos.external_order_links%rowtype;
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not found then
    raise exception 'MP-CHANNEL-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  perform pedidos_private.mobipedidos_channel_member(
    v_order.restaurant_id, array['merchant_owner', 'merchant_admin', 'manager', 'operator']::pedidos.membership_role[]);

  select l.* into v_link from pedidos.external_order_links l where l.order_id = v_order.id;
  if not found then
    raise exception 'MP-CHANNEL-409-NOT_EXTERNAL' using errcode = 'P0001';
  end if;
  if v_order.version <> p_expected_version then
    raise exception 'MP-ORDER-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;
  if v_order.status in ('completed', 'cancelled') then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;
  if v_link.cancellation_state = 'requested' then
    return jsonb_build_object('order_id', v_order.id, 'cancellation_state', 'requested', 'duplicate', true);
  end if;
  if jsonb_array_length(v_link.cancellation_reasons) = 0 then
    raise exception 'MP-CHANNEL-409-REASONS_UNAVAILABLE' using errcode = 'P0001';
  end if;
  if not exists (
    select 1 from jsonb_array_elements(v_link.cancellation_reasons) r(value)
    where r.value ->> 'code' = p_reason_code
  ) then
    raise exception 'MP-CHANNEL-400-REASON' using errcode = 'P0001';
  end if;

  update pedidos.external_order_links
  set cancellation_state = 'requested', cancellation_reason_code = p_reason_code,
      needs_review = null, updated_at = now()
  where id = v_link.id;

  perform pedidos_private.mobipedidos_enqueue(
    v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.channel.command.v1', v_order.id,
    jsonb_build_object(
      'channel', v_order.channel,
      'connection_id', v_link.connection_id,
      'order_id', v_order.id,
      'external_order_id', v_link.external_order_id,
      'command', 'cancel',
      'reason_code', p_reason_code,
      'order_version', v_order.version,
      'event_version', 1
    )
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_order.tenant_id, v_order.restaurant_id, pedidos_private.current_user_id(),
    'order.channel_cancellation.request', 'order', v_order.id,
    jsonb_build_object('reason_code', p_reason_code)
  );
  return jsonb_build_object('order_id', v_order.id, 'cancellation_state', 'requested', 'duplicate', false);
end;
$$;

-- Liga a loja ao merchant do canal. Conexão nasce sandbox: pedido dela é sempre de teste.
-- Ir para 'active' é passo manual da homologação, fora desta função.
create or replace function pedidos.mobipedidos_channel_connect(
  p_restaurant_id uuid,
  p_channel_code text,
  p_external_merchant_id text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant_id uuid;
  v_id uuid;
begin
  perform pedidos_private.mobipedidos_channel_member(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);
  if not coalesce(
    (select f.enabled from pedidos_private.runtime_flags f where f.key = 'channels_connect_enabled'), false
  ) then
    raise exception 'MP-CHANNEL-503-DISABLED' using errcode = 'P0001';
  end if;
  if p_channel_code not in ('ifood', '99food')
    or nullif(btrim(p_external_merchant_id), '') is null or length(p_external_merchant_id) > 120 then
    raise exception 'MP-CHANNEL-400-CONNECTION' using errcode = 'P0001';
  end if;
  if exists (
    select 1 from pedidos.channel_connections c
    where c.channel_code = p_channel_code and c.external_merchant_id = btrim(p_external_merchant_id)
      and c.restaurant_id <> p_restaurant_id
  ) then
    raise exception 'MP-CHANNEL-409-MERCHANT_TAKEN' using errcode = 'P0001';
  end if;

  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = p_restaurant_id;
  insert into pedidos.channel_connections (tenant_id, restaurant_id, channel_code, status, external_merchant_id)
  values (v_tenant_id, p_restaurant_id, p_channel_code, 'sandbox', btrim(p_external_merchant_id))
  on conflict (restaurant_id, channel_code) do update
    set external_merchant_id = excluded.external_merchant_id, updated_at = now()
  returning id into v_id;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_tenant_id, p_restaurant_id, pedidos_private.current_user_id(), 'channel.connect', 'channel_connection', v_id,
    jsonb_build_object('channel_code', p_channel_code)
  );
  return jsonb_build_object('id', v_id, 'status', 'sandbox');
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_channel_backoff(integer) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_channel_require_enabled() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_channel_member(uuid, pedidos.membership_role[]) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_channel_cancel_external(pedidos.orders, text, text) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_channel_resolve_connection(text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_resolve_connection(text, text) to service_role;
revoke all on function pedidos.mobipedidos_channel_list_connections(text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_list_connections(text) to service_role;
revoke all on function pedidos.mobipedidos_channel_receive_event(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_receive_event(uuid, jsonb) to service_role;
revoke all on function pedidos.mobipedidos_channel_claim_events(integer, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_claim_events(integer, integer) to service_role;
revoke all on function pedidos.mobipedidos_channel_finish_event(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_finish_event(uuid, text, text) to service_role;
revoke all on function pedidos.mobipedidos_channel_ingest_order(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_ingest_order(uuid, jsonb) to service_role;
revoke all on function pedidos.mobipedidos_channel_apply_status(uuid, text, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_apply_status(uuid, text, text, text, text, text) to service_role;
revoke all on function pedidos.mobipedidos_channel_set_reasons(uuid, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_set_reasons(uuid, text, jsonb) to service_role;
revoke all on function pedidos.mobipedidos_channel_record_store_state(uuid, text, boolean, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_record_store_state(uuid, text, boolean, text) to service_role;
revoke all on function pedidos.mobipedidos_channel_claim_outbox(integer, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_claim_outbox(integer, integer) to service_role;
revoke all on function pedidos.mobipedidos_channel_finish_outbox(uuid, boolean, boolean, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_finish_outbox(uuid, boolean, boolean, text) to service_role;
revoke all on function pedidos.mobipedidos_channel_purge_contacts() from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_purge_contacts() to service_role;
revoke all on function pedidos.mobipedidos_channel_overview(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_overview(uuid) to authenticated;
revoke all on function pedidos.mobipedidos_channel_order_state(uuid, uuid[]) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_order_state(uuid, uuid[]) to authenticated;
revoke all on function pedidos.mobipedidos_channel_order_contact(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_order_contact(uuid) to authenticated;
revoke all on function pedidos.mobipedidos_channel_request_cancellation(uuid, integer, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_request_cancellation(uuid, integer, text) to authenticated;
revoke all on function pedidos.mobipedidos_channel_connect(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_connect(uuid, text, text) to authenticated;

commit;
