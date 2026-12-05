-- MobiPedidos: o rastreio público passa a devolver a logo da loja (restaurant.logo_url), a mesma
-- que a vitrine já mostra (store_settings.config ->> 'logo_url'). Só acrescenta um campo público;
-- nenhum dado do cliente. Mesma assinatura, mesmo SECURITY DEFINER e mesmos GRANTs da versão
-- anterior (20261110170200): o rastreio é anônimo por token e não tem acesso direto às tabelas.

-- SECURITY DEFINER (justificativa): o consumidor anônimo só tem o token do pedido e não tem
-- SELECT em pedidos.*; a função valida o formato do token, procura pelo hash e devolve só
-- campos públicos do pedido e da loja (nome, slug, WhatsApp, logo), nunca dados do cliente.
-- padrao-eva: nome-livre função existente do schema pedidos chamada pela edge pedidos-order-core; renomear quebraria o contrato.
-- padrao-eva: definer-anon rastreio público por token (link do pedido), sem PII; mesmo GRANT desde 20261023143030.

create or replace function pedidos.mobipedidos_track_order(p_tracking_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_order pedidos.orders%rowtype;
  v_restaurant pedidos.restaurants%rowtype;
  v_items jsonb;
  v_history jsonb;
  v_whatsapp text;
  v_logo text;
begin
  if p_tracking_token is null or p_tracking_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception 'MP-TRACK-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select o.* into v_order
  from pedidos.orders o
  where o.tracking_token_hash = pedidos_private.mobipedidos_sha256(p_tracking_token);
  if not found then
    raise exception 'MP-TRACK-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select r.* into v_restaurant from pedidos.restaurants r where r.id = v_order.restaurant_id;
  select s.config ->> 'whatsapp_phone', s.config ->> 'logo_url' into v_whatsapp, v_logo
  from pedidos.store_settings s where s.restaurant_id = v_order.restaurant_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'name', i.product_name,
    'quantity', i.quantity,
    'modifiers', (
      select coalesce(jsonb_agg(m.option_name order by m.modifier_name, m.option_name), '[]'::jsonb)
      from pedidos.order_item_modifiers m
      where m.order_item_id = i.id
    )
  ) order by i.created_at, i.id), '[]'::jsonb)
  into v_items
  from pedidos.order_items i
  where i.order_id = v_order.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'status', h.to_status,
    'at', h.occurred_at
  ) order by h.event_cursor), '[]'::jsonb)
  into v_history
  from pedidos.order_status_history h
  where h.order_id = v_order.id;

  return jsonb_build_object(
    'order_number', v_order.order_number,
    'status', v_order.status,
    'order_type', v_order.order_type,
    'created_at', v_order.created_at,
    'estimated_minutes', v_order.estimated_minutes,
    'restaurant', jsonb_build_object(
      'name', v_restaurant.name,
      'slug', v_restaurant.slug,
      'whatsapp_phone', v_whatsapp,
      'logo_url', v_logo
    ),
    'amounts', jsonb_build_object(
      'subtotal_cents', v_order.subtotal_cents,
      'delivery_fee_cents', v_order.delivery_fee_cents,
      'discount_cents', v_order.discount_cents,
      'total_cents', v_order.total_cents
    ),
    'items', v_items,
    'history', v_history
  );
end;
$function$;

revoke all on function pedidos.mobipedidos_track_order(text) from public;
grant execute on function pedidos.mobipedidos_track_order(text) to anon, authenticated, service_role;
