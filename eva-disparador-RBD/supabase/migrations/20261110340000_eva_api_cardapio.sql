-- API Cardápio para parceiros (trem 2 da API Yatta, frente C). Só aditiva.
-- Depende de: 20261110310000/20261110311000/20261110312000 (Gestor de API, tokens, idempotência)
-- e do MobiPedidos (schema pedidos, pedidos-logistics 20261110120000/20261110121000).
--
-- Recorte: eva_api_clients.empresa_id é o tenant da EVA, não a loja. O recorte real é o vínculo
-- parceiro -> loja (private.eva_api_cd_stores), criado só pela Diretoria (C-Level) e auditado,
-- como eva_api_mm_company_link faz para a MobiMedical. Uma loja pertence a um só parceiro.
--
-- Nada de regra duplicada: criar pedido chama pedidos.mobipedidos_create_order (preço, frete,
-- horário, zona e totais são recalculados lá); movimentar chama
-- pedidos_private.mobipedidos_apply_order_transition; o cardápio vem de
-- pedidos.mobipedidos_public_storefront; a logística reaproveita od_create_attempt, od_service_*
-- e a Edge pedidos-logistics. Aqui só entram o recorte por parceiro, a idempotência da API e o
-- vínculo externalOrderId + canal. Nenhuma chamada externa: a Freemobi continua atrás de
-- EVA_PEDIDOS_LOGISTICS_ENABLED e do flag od_logistics_enabled.
--
-- Erro do MobiPedidos (MP-...) sobe como {error:'mp', mp:'MP-...'} e a Edge mapeia o status.

begin;

create table private.eva_api_cd_stores (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references private.eva_api_partners(id),
  restaurant_id uuid not null unique references pedidos.restaurants(id),
  enabled boolean not null default true,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index eva_api_cd_stores_partner_idx on private.eva_api_cd_stores (partner_id, restaurant_id);

create table private.eva_api_cd_store_audit (
  id bigint generated always as identity primary key,
  partner_id uuid not null references private.eva_api_partners(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  enabled boolean not null,
  reason text not null check (char_length(btrim(reason)) between 5 and 300),
  actor_id uuid not null,
  created_at timestamptz not null default now()
);

-- Pedido que veio pela API: o par (loja, canal, externalOrderId) é único.
create table private.eva_api_cd_orders (
  order_id uuid primary key references pedidos.orders(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  partner_id uuid not null references private.eva_api_partners(id),
  channel text not null check (char_length(btrim(channel)) between 1 and 60),
  external_order_id text not null check (char_length(btrim(external_order_id)) between 1 and 120),
  created_at timestamptz not null default now(),
  unique (restaurant_id, channel, external_order_id)
);

alter table private.eva_api_cd_stores enable row level security;
alter table private.eva_api_cd_store_audit enable row level security;
alter table private.eva_api_cd_orders enable row level security;
revoke all on private.eva_api_cd_stores, private.eva_api_cd_store_audit, private.eva_api_cd_orders
  from public, anon, authenticated, service_role;
create policy eva_api_cd_stores_no_direct_access on private.eva_api_cd_stores
  for all using (false) with check (false);
create policy eva_api_cd_store_audit_no_direct_access on private.eva_api_cd_store_audit
  for all using (false) with check (false);
create policy eva_api_cd_orders_no_direct_access on private.eva_api_cd_orders
  for all using (false) with check (false);

-- A loja só vale para credencial do parceiro dono, no tenant dela, com vínculo e loja ativos.
create function private.eva_api_cd_store(p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid)
returns pedidos.restaurants language sql stable security definer set search_path = '' as $$
  select r.*
  from private.eva_api_clients cl
  join private.eva_api_cd_stores s on s.partner_id = cl.partner_id and s.enabled
  join pedidos.restaurants r on r.id = s.restaurant_id and r.is_active and r.status = 'active'
  where cl.id = p_api_client_id and cl.empresa_id = p_empresa_id
    and cl.environment = 'production' and s.restaurant_id = p_store_id;
$$;

-- Pedido só aparece se a loja dele é do parceiro.
create function private.eva_api_cd_order(p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid)
returns pedidos.orders language sql stable security definer set search_path = '' as $$
  select o.*
  from pedidos.orders o
  where o.id = p_order_id
    and (private.eva_api_cd_store(p_api_client_id, p_empresa_id, o.restaurant_id)).id is not null;
$$;

create function private.eva_api_cd_store_json(r pedidos.restaurants)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('id', r.id, 'slug', r.slug, 'name', r.name,
    'active', r.is_active and r.status = 'active', 'timezone', r.timezone);
$$;

create function private.eva_api_cd_order_json(p_order_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', o.id,
    'storeId', o.restaurant_id,
    'orderNumber', o.order_number,
    'externalOrderId', coalesce(x.external_order_id, ''),
    'channel', coalesce(x.channel, 'internal'),
    'status', o.status,
    'version', o.version,
    'orderType', o.order_type,
    'paymentMethod', case when o.payment_method::text = 'online' then 'pix' else o.payment_method::text end,
    'amounts', jsonb_build_object('subtotal', o.subtotal_cents, 'deliveryFee', o.delivery_fee_cents,
      'discount', o.discount_cents, 'total', o.total_cents),
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object('productId', i.product_id, 'name', i.product_name,
        'quantity', i.quantity, 'total', i.total_price_cents) order by i.created_at, i.id), '[]'::jsonb)
      from pedidos.order_items i where i.order_id = o.id),
    'cancelReasonCode', (
      select h.reason_code from pedidos.order_status_history h
      where h.order_id = o.id and h.to_status = 'cancelled' order by h.event_cursor desc limit 1),
    'createdAt', o.created_at,
    'updatedAt', o.updated_at)
  from pedidos.orders o
  left join private.eva_api_cd_orders x on x.order_id = o.id
  where o.id = p_order_id;
$$;

-- Guarda a resposta de uma escrita bem-sucedida (recusa não consome a chave).
create function private.eva_api_cd_idem_save(p_api_client_id uuid, p_key text, p_hash text, p_response jsonb)
returns void language sql security definer set search_path = '' as $$
  insert into private.eva_api_idempotency (api_client_id, idempotency_key, request_hash, response)
  values (p_api_client_id, p_key, p_hash, p_response)
  on conflict do nothing;
$$;

-- Replay ou conflito de uma chave já vista; null quando a chave é nova.
create function private.eva_api_cd_idem_prior(p_api_client_id uuid, p_key text, p_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  prior jsonb := private.eva_api_idempotency_begin(p_api_client_id, p_key, p_hash);
begin
  if prior is null then return null; end if;
  if prior ? 'error' then return prior; end if;
  return jsonb_build_object('ok', true, 'data', prior -> 'life', 'replayed', true);
end;
$$;

revoke all on function private.eva_api_cd_store(uuid, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_api_cd_order(uuid, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_api_cd_store_json(pedidos.restaurants) from public, anon, authenticated, service_role;
revoke all on function private.eva_api_cd_order_json(uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_api_cd_idem_save(uuid, text, text, jsonb) from public, anon, authenticated, service_role;
revoke all on function private.eva_api_cd_idem_prior(uuid, text, text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Lojas e cardápio (leitura)
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): tabelas em private e pedidos sem GRANT. Só a Edge chama, com
-- service_role, e o recorte vem do token validado por eva_api_token_introspect.
create function public.eva_api_cd_stores_list(
  p_api_client_id uuid, p_empresa_id uuid, p_limit integer, p_cursor uuid
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  rows jsonb;
  total integer;
begin
  with page as (
    select r.* from private.eva_api_clients cl
    join private.eva_api_cd_stores s on s.partner_id = cl.partner_id and s.enabled
    join pedidos.restaurants r on r.id = s.restaurant_id and r.is_active and r.status = 'active'
    where cl.id = p_api_client_id and cl.empresa_id = p_empresa_id
    and cl.environment = 'production'
      and (p_cursor is null or r.id > p_cursor)
    order by r.id
    limit v_limit + 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', page.id, 'slug', page.slug, 'name', page.name,
      'active', true, 'timezone', page.timezone) order by page.id), '[]'::jsonb), count(*)
    into rows, total from page;
  if total > v_limit then rows := rows - v_limit; end if;
  return jsonb_build_object('data', rows, 'page', jsonb_build_object(
    'hasMore', total > v_limit,
    'nextCursor', case when total > v_limit then rows -> (v_limit - 1) ->> 'id' end));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list.
create function public.eva_api_cd_store_get(p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
begin
  if r.id is null then return jsonb_build_object('error', 'store_not_found'); end if;
  return jsonb_build_object('ok', true, 'data', private.eva_api_cd_store_json(r));
end;
$$;

-- Cardápio publicado e estado da loja: o que o checkout público já mostra, mais os itens
-- indisponíveis agora. Nenhuma regra nova.
-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list.
create function public.eva_api_cd_store_storefront(p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
  v_front jsonb;
begin
  if r.id is null then return jsonb_build_object('error', 'store_not_found'); end if;
  v_front := pedidos.mobipedidos_public_storefront(r.slug);
  return jsonb_build_object('ok', true, 'data', v_front || jsonb_build_object(
    'published_at', (select mv.published_at from pedidos.menu_versions mv
      where mv.id = (v_front #>> '{menu,menu_version_id}')::uuid),
    'unavailable_item_ids', (
      select coalesce(jsonb_agg(p.id order by p.id), '[]'::jsonb)
      from pedidos.products p
      where p.menu_version_id = (v_front #>> '{menu,menu_version_id}')::uuid and not p.available)));
exception when others then
  if sqlerrm like 'MP-%' then
    return jsonb_build_object('error', 'mp', 'mp', split_part(sqlerrm, ' ', 1));
  end if;
  raise;
end;
$$;

-- SECURITY DEFINER (justificativa): grava em pedidos.products, que o parceiro não alcança.
create function public.eva_api_cd_item_availability(
  p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid, p_item_id uuid,
  p_idempotency_key text, p_request_hash text, p_available boolean
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
  prior jsonb;
  v_updated timestamptz := now();
  v_data jsonb;
begin
  if r.id is null then return jsonb_build_object('error', 'store_not_found'); end if;
  prior := private.eva_api_cd_idem_prior(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash);
  if prior is not null then return prior; end if;
  update pedidos.products set available = p_available where id = p_item_id and restaurant_id = r.id;
  if not found then return jsonb_build_object('error', 'item_not_found'); end if;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (r.tenant_id, r.id, null, 'api.item.availability', 'product', p_item_id,
    '{}'::jsonb, jsonb_build_object('available', p_available), 'api:' || p_idempotency_key);
  v_data := jsonb_build_object('itemId', p_item_id, 'available', p_available, 'updatedAt', v_updated);
  perform private.eva_api_cd_idem_save(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash, v_data);
  return jsonb_build_object('ok', true, 'data', v_data);
end;
$$;

-- ---------------------------------------------------------------------------
-- Pedidos
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_item_availability. O pedido nasce em
-- pedidos.mobipedidos_create_order, que recalcula tudo; o payload já chega com lista fechada.
create function public.eva_api_cd_order_create(
  p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid,
  p_idempotency_key text, p_request_hash text,
  p_channel text, p_external_order_id text, p_payload jsonb
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
  prior jsonb;
  existing private.eva_api_cd_orders;
  o pedidos.orders;
  receipt jsonb;
  v_partner uuid;
  v_data jsonb;
begin
  if r.id is null then return jsonb_build_object('error', 'store_not_found'); end if;
  prior := private.eva_api_cd_idem_prior(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash);
  if prior is not null then return prior; end if;

  perform pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'api-cd-order:' || r.id::text || ':' || p_channel || ':' || p_external_order_id, 0));
  select * into existing from private.eva_api_cd_orders
    where restaurant_id = r.id and channel = p_channel and external_order_id = p_external_order_id;
  if existing.order_id is not null then
    select * into o from pedidos.orders where id = existing.order_id;
    return jsonb_build_object('ok', true, 'data', jsonb_build_object(
      'orderId', o.id, 'orderNumber', o.order_number, 'externalOrderId', p_external_order_id,
      'channel', p_channel, 'status', o.status, 'version', o.version, 'orderType', o.order_type,
      'estimatedMinutes', coalesce(o.estimated_minutes, 1),
      'amounts', jsonb_build_object('subtotal', o.subtotal_cents, 'deliveryFee', o.delivery_fee_cents,
        'discount', o.discount_cents, 'total', o.total_cents),
      'idempotentReplay', true));
  end if;

  select partner_id into v_partner from private.eva_api_clients where id = p_api_client_id;
  begin
    receipt := pedidos.mobipedidos_create_order(
      r.slug, 'api-cd:' || pg_catalog.md5(p_channel || '|' || p_external_order_id), p_payload);
    insert into private.eva_api_cd_orders (order_id, restaurant_id, partner_id, channel, external_order_id)
    values ((receipt ->> 'order_id')::uuid, r.id, v_partner, p_channel, p_external_order_id);
  exception when others then
    if sqlerrm like 'MP-%' then
      return jsonb_build_object('error', 'mp', 'mp', split_part(sqlerrm, ' ', 1));
    end if;
    raise;
  end;

  v_data := jsonb_build_object(
    'orderId', receipt ->> 'order_id', 'orderNumber', receipt ->> 'order_number',
    'externalOrderId', p_external_order_id, 'channel', p_channel,
    'status', receipt ->> 'status', 'version', (receipt ->> 'version')::integer,
    'orderType', receipt ->> 'order_type',
    'estimatedMinutes', (receipt ->> 'estimated_minutes')::integer,
    'amounts', jsonb_build_object(
      'subtotal', (receipt #>> '{amounts,subtotal_cents}')::bigint,
      'deliveryFee', (receipt #>> '{amounts,delivery_fee_cents}')::bigint,
      'discount', (receipt #>> '{amounts,discount_cents}')::bigint,
      'total', (receipt #>> '{amounts,total_cents}')::bigint),
    'idempotentReplay', false);
  -- O token de acompanhamento aparece só aqui; a resposta guardada para replay não o leva.
  perform private.eva_api_cd_idem_save(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash,
    v_data || jsonb_build_object('idempotentReplay', true));
  return jsonb_build_object('ok', true,
    'data', v_data || jsonb_build_object('trackingToken', receipt ->> 'tracking_token'));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list.
create function public.eva_api_cd_order_get(p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  o pedidos.orders := private.eva_api_cd_order(p_api_client_id, p_empresa_id, p_order_id);
begin
  if o.id is null then return jsonb_build_object('error', 'order_not_found'); end if;
  return jsonb_build_object('ok', true, 'data', private.eva_api_cd_order_json(o.id));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list. Cursor = event_cursor.
create function public.eva_api_cd_order_events(
  p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid, p_limit integer, p_cursor bigint
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  rows jsonb;
  total integer;
begin
  if r.id is null then return jsonb_build_object('error', 'store_not_found'); end if;
  with page as (
    select h.* from pedidos.order_status_history h
    where h.restaurant_id = r.id and (p_cursor is null or h.event_cursor > p_cursor)
    order by h.event_cursor
    limit v_limit + 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'cursor', page.event_cursor::text, 'id', page.id,
      'type', case when page.from_status is null then 'order.created' else 'order.status_changed' end,
      'orderId', page.order_id, 'status', page.to_status, 'createdAt', page.occurred_at
    ) order by page.event_cursor), '[]'::jsonb), count(*)
    into rows, total from page;
  if total > v_limit then rows := rows - v_limit; end if;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('data', rows, 'page', jsonb_build_object(
    'hasMore', total > v_limit,
    'nextCursor', case when total > v_limit then rows -> (v_limit - 1) ->> 'cursor' end)));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_item_availability. A regra da transição
-- (status de origem, pagamento, estorno) é toda de mobipedidos_apply_order_transition.
create function public.eva_api_cd_order_transition(
  p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid,
  p_idempotency_key text, p_request_hash text,
  p_command text, p_expected_status text, p_expected_version integer, p_reason_code text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  o pedidos.orders := private.eva_api_cd_order(p_api_client_id, p_empresa_id, p_order_id);
  prior jsonb;
  v_data jsonb;
begin
  if o.id is null then return jsonb_build_object('error', 'order_not_found'); end if;
  prior := private.eva_api_cd_idem_prior(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash);
  if prior is not null then return prior; end if;
  select * into o from pedidos.orders where id = o.id for update;
  if o.status::text <> p_expected_status or o.version <> p_expected_version then
    return jsonb_build_object('error', 'version_conflict');
  end if;
  begin
    perform pedidos_private.mobipedidos_apply_order_transition(
      o.id, p_command, null, 'operator'::pedidos.membership_role, p_reason_code,
      'api:' || p_idempotency_key, 'partner_api');
  exception when others then
    if sqlerrm like 'MP-%' then
      return jsonb_build_object('error', 'mp', 'mp', split_part(sqlerrm, ' ', 1));
    end if;
    raise;
  end;
  v_data := private.eva_api_cd_order_json(o.id);
  perform private.eva_api_cd_idem_save(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash, v_data);
  return jsonb_build_object('ok', true, 'data', v_data);
end;
$$;

-- ---------------------------------------------------------------------------
-- Logística. A Edge reaproveita o handler de pedidos-logistics; estas funções trocam só a
-- autorização por usuário (auth.uid) pelo recorte por parceiro, com as mesmas respostas.
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list. Substitui
-- mobipedidos_od_authorize_credentials: a API não tem usuário, tem vínculo parceiro-loja.
create function public.eva_api_cd_logistics_authorize(p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
begin
  if r.id is null then raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001'; end if;
  return jsonb_build_object('restaurant_id', r.id, 'authorized', true);
end;
$$;

-- Substitui mobipedidos_od_request_dispatch. Só cria a tentativa; o envio é pós-commit na Edge.
create function public.eva_api_cd_delivery_request(
  p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid, p_idempotency_key text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  o pedidos.orders := private.eva_api_cd_order(p_api_client_id, p_empresa_id, p_order_id);
  v_row pedidos.delivery_dispatches;
begin
  if o.id is null or not pedidos_private.mobipedidos_valid_idempotency_key(p_idempotency_key) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  v_row := pedidos_private.od_create_attempt(o.id, 'manual', p_idempotency_key, null);
  return jsonb_build_object('dispatch_id', v_row.id, 'attempt_no', v_row.attempt_no, 'state', v_row.state,
    'restaurant_id', v_row.restaurant_id, 'order_id', v_row.order_id);
end;
$$;

-- Substitui mobipedidos_od_request_cancel: mesma regra de estado e de motivo.
create function public.eva_api_cd_delivery_cancel_request(
  p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid, p_reason text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  o pedidos.orders := private.eva_api_cd_order(p_api_client_id, p_empresa_id, p_order_id);
  v_row pedidos.delivery_dispatches;
begin
  if o.id is null then raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001'; end if;
  if p_reason is null or p_reason not in ('CONSUMER_CANCELLATION_REQUESTED', 'PROBLEM_AT_MERCHANT',
      'HIGH_ACCEPTANCE_TIME', 'PROBLEM_RESOLUTION', 'OTHER') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  select d.* into v_row from pedidos.delivery_dispatches d
  where d.order_id = o.id and d.state in ('pending', 'accepted', 'in_progress', 'requested') for update;
  if not found then raise exception 'MP-DELIVERY-409-NO_ACTIVE_ATTEMPT' using errcode = 'P0001'; end if;
  if v_row.state = 'requested' then
    update pedidos.delivery_dispatches set state = 'cancelled', version = version + 1
      where id = v_row.id returning * into v_row;
  else
    update pedidos.delivery_dispatches set state = 'cancel_requested', version = version + 1
      where id = v_row.id returning * into v_row;
  end if;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (v_row.tenant_id, v_row.restaurant_id, null, 'delivery.dispatch.cancel_requested',
    'delivery_dispatch', v_row.id, '{}'::jsonb, jsonb_build_object('reason', p_reason, 'source', 'partner_api'),
    'cancel:' || v_row.id::text || ':' || v_row.version::text);
  return jsonb_build_object('dispatch_id', v_row.id, 'state', v_row.state, 'restaurant_id', v_row.restaurant_id,
    'order_id', v_row.order_id, 'external_delivery_id', v_row.external_delivery_id);
end;
$$;

-- Substitui mobipedidos_od_authorize_action (pronto, problema, status).
create function public.eva_api_cd_delivery_authorize(
  p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid, p_action text
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  o pedidos.orders := private.eva_api_cd_order(p_api_client_id, p_empresa_id, p_order_id);
  v_row pedidos.delivery_dispatches;
begin
  if o.id is null then raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001'; end if;
  if p_action not in ('ready_for_pickup', 'handle_problem', 'status') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  select d.* into v_row from pedidos.delivery_dispatches d
  where d.order_id = o.id order by d.attempt_no desc limit 1;
  if not found then raise exception 'MP-DELIVERY-409-NO_ACTIVE_ATTEMPT' using errcode = 'P0001'; end if;
  return jsonb_build_object('dispatch_id', v_row.id, 'state', v_row.state, 'restaurant_id', v_row.restaurant_id,
    'order_id', v_row.order_id, 'external_delivery_id', v_row.external_delivery_id);
end;
$$;

-- Estado da entrega no formato DeliveryStatus. Sem evento do operador ainda, deriva do estado.
-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list.
create function public.eva_api_cd_delivery_status(p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  o pedidos.orders := private.eva_api_cd_order(p_api_client_id, p_empresa_id, p_order_id);
  d pedidos.delivery_dispatches;
begin
  if o.id is null then return jsonb_build_object('error', 'order_not_found'); end if;
  select * into d from pedidos.delivery_dispatches x where x.order_id = o.id order by x.attempt_no desc limit 1;
  if d.id is null then return jsonb_build_object('error', 'delivery_not_found'); end if;
  return jsonb_build_object('ok', true, 'data', jsonb_strip_nulls(jsonb_build_object(
    'orderId', o.id,
    'deliveryId', d.external_delivery_id,
    'event', coalesce(d.last_event, case d.state
      when 'accepted' then 'ACCEPTED' when 'rejected' then 'REJECTED' when 'request_failed' then 'REJECTED'
      when 'cancelled' then 'CANCELLED' when 'returned' then 'RETURNED_TO_MERCHANT'
      when 'finished' then 'DELIVERY_FINISHED' when 'in_progress' then 'DELIVERY_ONGOING'
      else 'PENDING' end),
    'courierFirstName', nullif(split_part(coalesce(d.courier_name, ''), ' ', 1), ''),
    'updatedAt', coalesce(d.last_event_at, d.updated_at))));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list. Só evento e hora.
create function public.eva_api_cd_delivery_tracking(p_api_client_id uuid, p_empresa_id uuid, p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  o pedidos.orders := private.eva_api_cd_order(p_api_client_id, p_empresa_id, p_order_id);
  d pedidos.delivery_dispatches;
begin
  if o.id is null then return jsonb_build_object('error', 'order_not_found'); end if;
  select * into d from pedidos.delivery_dispatches x
    where x.order_id = o.id and x.state not in ('requested', 'request_failed')
    order by x.attempt_no desc limit 1;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('orderId', o.id, 'steps', (
    select coalesce(jsonb_agg(jsonb_build_object('event', e.event_type, 'at', e.event_at)
      order by e.event_cursor), '[]'::jsonb)
    from pedidos.delivery_external_events e
    where d.id is not null and e.dispatch_id = d.id and e.event_type <> 'PENDING')));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_cd_stores_list. Nunca devolve credencial.
create function public.eva_api_cd_logistics_get(p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
  p pedidos.delivery_profiles;
begin
  if r.id is null then return jsonb_build_object('error', 'store_not_found'); end if;
  select * into p from pedidos.delivery_profiles where restaurant_id = r.id;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'operatorId', coalesce(p.provider, 'freemobi'),
    'enabled', coalesce(p.enabled, false),
    'autoDispatchStatus', case when p.dispatch_mode = 'auto' then p.auto_dispatch_on else null end,
    'credentialsStored', pedidos_private.channel_secret_has(r.id, 'freemobi', 'client_secret')));
end;
$$;

-- Liga ou desliga a logística da loja. O perfil de coleta (endereço, veículos) segue sendo da
-- tela do lojista: sem endereço de coleta não liga. Credenciais vão por pedidos-logistics.
-- SECURITY DEFINER (justificativa): igual a eva_api_cd_item_availability.
create function public.eva_api_cd_logistics_set(
  p_api_client_id uuid, p_empresa_id uuid, p_store_id uuid,
  p_idempotency_key text, p_request_hash text,
  p_operator_id text, p_enabled boolean, p_auto_status text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  r pedidos.restaurants := private.eva_api_cd_store(p_api_client_id, p_empresa_id, p_store_id);
  prior jsonb;
  p pedidos.delivery_profiles;
begin
  if r.id is null then return jsonb_build_object('error', 'store_not_found'); end if;
  if p_operator_id is distinct from 'freemobi' then return jsonb_build_object('error', 'operator_unknown'); end if;
  if p_auto_status is not null and p_auto_status not in ('confirmed', 'preparing', 'ready') then
    return jsonb_build_object('error', 'auto_status_invalid');
  end if;
  prior := private.eva_api_cd_idem_prior(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash);
  if prior is not null then return prior; end if;
  select * into p from pedidos.delivery_profiles where restaurant_id = r.id for update;
  if p.restaurant_id is null then
    if p_enabled then return jsonb_build_object('error', 'profile_incomplete'); end if;
    return jsonb_build_object('ok', true, 'data', jsonb_build_object(
      'operatorId', 'freemobi', 'enabled', false, 'autoDispatchStatus', null,
      'credentialsStored', pedidos_private.channel_secret_has(r.id, 'freemobi', 'client_secret')));
  end if;
  if p_enabled and p.pickup_address = '{}'::jsonb then
    return jsonb_build_object('error', 'profile_incomplete');
  end if;
  update pedidos.delivery_profiles set
    enabled = p_enabled,
    dispatch_mode = case when p_auto_status is null then 'manual' else 'auto' end,
    auto_dispatch_on = coalesce(p_auto_status, auto_dispatch_on),
    version = version + 1
  where restaurant_id = r.id returning * into p;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (r.tenant_id, r.id, null, 'api.logistics.set', 'delivery_profile', r.id,
    '{}'::jsonb, jsonb_build_object('enabled', p_enabled, 'auto', p_auto_status), 'api:' || p_idempotency_key);
  perform private.eva_api_cd_idem_save(p_api_client_id, 'cd:' || p_idempotency_key, p_request_hash,
    jsonb_build_object('operatorId', 'freemobi', 'enabled', p.enabled,
      'autoDispatchStatus', case when p.dispatch_mode = 'auto' then p.auto_dispatch_on else null end,
      'credentialsStored', pedidos_private.channel_secret_has(r.id, 'freemobi', 'client_secret')));
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'operatorId', 'freemobi', 'enabled', p.enabled,
    'autoDispatchStatus', case when p.dispatch_mode = 'auto' then p.auto_dispatch_on else null end,
    'credentialsStored', pedidos_private.channel_secret_has(r.id, 'freemobi', 'client_secret')));
end;
$$;

-- ---------------------------------------------------------------------------
-- Vínculo parceiro -> loja: só a Diretoria, sempre com motivo, sempre auditado.
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): grava em private. O gate C-Level vem antes de qualquer leitura,
-- e a loja não pode estar com outro parceiro. Mesmo desenho de eva_api_mm_company_link.
create function public.eva_api_cd_store_link(
  p_api_client_id uuid, p_restaurant_id uuid, p_enabled boolean, p_reason text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_client private.eva_api_clients;
  v_link private.eva_api_cd_stores;
begin
  if auth.uid() is null or not private.eva_is_c_level_owner(auth.uid()) then
    raise exception 'api_cd_admin_required' using errcode = '42501';
  end if;
  if p_reason is null or char_length(btrim(p_reason)) < 5 then
    raise exception 'api_cd_reason_required' using errcode = '22023';
  end if;
  select * into v_client from private.eva_api_clients where id = p_api_client_id;
  -- Trava a loja antes de olhar o vínculo: duas ligações simultâneas não passam juntas.
  perform 1 from pedidos.restaurants where id = p_restaurant_id for update;
  if v_client.id is null or not found then
    raise exception 'api_cd_store_not_found' using errcode = '23503';
  end if;
  -- A loja precisa ser de uma instância MobiPedidos operada pela mesma empresa da credencial
  -- (registro central: pedidos.tenants -> eva_product_tenants), como no vínculo da MobiMedical.
  if not exists (
    select 1
    from pedidos.restaurants r
    join private.eva_product_tenants pt
      on pt.external_kind = 'pedidos_tenant' and pt.external_ref = r.tenant_id::text
    join public.eva_products p on p.id = pt.product_id and p.code = 'MOBIPEDIDOS'
    where r.id = p_restaurant_id and pt.operator_empresa_id = v_client.empresa_id
  ) then
    raise exception 'api_cd_store_tenant_mismatch' using errcode = '23503';
  end if;
  select * into v_link from private.eva_api_cd_stores where restaurant_id = p_restaurant_id for update;
  if v_link.id is not null and v_link.partner_id <> v_client.partner_id then
    raise exception 'api_cd_store_taken' using errcode = '23505';
  end if;
  if v_link.id is null then
    insert into private.eva_api_cd_stores (partner_id, restaurant_id, enabled, created_by)
    values (v_client.partner_id, p_restaurant_id, coalesce(p_enabled, true), auth.uid())
    returning * into v_link;
  else
    update private.eva_api_cd_stores set enabled = coalesce(p_enabled, true), updated_at = now()
      where id = v_link.id returning * into v_link;
  end if;
  insert into private.eva_api_cd_store_audit (partner_id, restaurant_id, enabled, reason, actor_id)
  values (v_client.partner_id, p_restaurant_id, v_link.enabled, btrim(p_reason), auth.uid());
  return v_link.id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants. A API é só service_role; o vínculo é authenticated, barrado pelo gate C-Level.
-- ---------------------------------------------------------------------------
revoke all on function public.eva_api_cd_stores_list(uuid, uuid, integer, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_store_get(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_store_storefront(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_item_availability(uuid, uuid, uuid, uuid, text, text, boolean)
  from public, anon, authenticated;
revoke all on function public.eva_api_cd_order_create(uuid, uuid, uuid, text, text, text, text, jsonb)
  from public, anon, authenticated;
revoke all on function public.eva_api_cd_order_get(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_order_events(uuid, uuid, uuid, integer, bigint) from public, anon, authenticated;
revoke all on function public.eva_api_cd_order_transition(uuid, uuid, uuid, text, text, text, text, integer, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_cd_logistics_authorize(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_delivery_request(uuid, uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_api_cd_delivery_cancel_request(uuid, uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_api_cd_delivery_authorize(uuid, uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_api_cd_delivery_status(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_delivery_tracking(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_logistics_get(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_cd_logistics_set(uuid, uuid, uuid, text, text, text, boolean, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_cd_store_link(uuid, uuid, boolean, text) from public, anon;

grant execute on function public.eva_api_cd_stores_list(uuid, uuid, integer, uuid) to service_role;
grant execute on function public.eva_api_cd_store_get(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_cd_store_storefront(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_cd_item_availability(uuid, uuid, uuid, uuid, text, text, boolean)
  to service_role;
grant execute on function public.eva_api_cd_order_create(uuid, uuid, uuid, text, text, text, text, jsonb)
  to service_role;
grant execute on function public.eva_api_cd_order_get(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_cd_order_events(uuid, uuid, uuid, integer, bigint) to service_role;
grant execute on function public.eva_api_cd_order_transition(uuid, uuid, uuid, text, text, text, text, integer, text)
  to service_role;
grant execute on function public.eva_api_cd_logistics_authorize(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_cd_delivery_request(uuid, uuid, uuid, text) to service_role;
grant execute on function public.eva_api_cd_delivery_cancel_request(uuid, uuid, uuid, text) to service_role;
grant execute on function public.eva_api_cd_delivery_authorize(uuid, uuid, uuid, text) to service_role;
grant execute on function public.eva_api_cd_delivery_status(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_cd_delivery_tracking(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_cd_logistics_get(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_cd_logistics_set(uuid, uuid, uuid, text, text, text, boolean, text)
  to service_role;
grant execute on function public.eva_api_cd_store_link(uuid, uuid, boolean, text) to authenticated;

notify pgrst, 'reload schema';
commit;
