-- MobiPedidos: espelho de 20261103180000 (pedidosfreemobi). Relatórios do lojista, só leitura.
--
-- "Faturamento bruto" é o GMV do restaurante: não é receita da Yatta. Pedido de teste fica fora.
-- Canal: 'pdv' quando o pedido tem pagamento com source = 'pdv', senão 'store'.
-- Papéis: resumo, produtos e série = dono, admin, gerente. Histórico = também operador e caixa.
-- Janela: [p_from, p_to), no máximo 366 dias.
--
-- Diferença para o MP, por causa do Pix: pedido em awaiting_payment e pedido cancelado com
-- payment_status = failed (Pix expirado) nunca aconteceram para a loja. Ficam fora de todos os
-- números, inclusive de cancelados, e do histórico.
--
-- Rollback (só leitura):
--   drop function pedidos.mobipedidos_report_summary(uuid, timestamptz, timestamptz),
--     pedidos.mobipedidos_report_top_products(uuid, timestamptz, timestamptz, integer),
--     pedidos.mobipedidos_report_timeseries(uuid, timestamptz, timestamptz, text, text),
--     pedidos.mobipedidos_report_order_history(uuid, timestamptz, timestamptz, text, text, timestamptz, uuid, integer),
--     pedidos_private.mobipedidos_report_guard(uuid, timestamptz, timestamptz, boolean);
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): leitura agregada com papel conferido em mobipedidos_report_guard; search_path vazio.
-- Não aplicar em produção sem o dono.
begin;

create or replace function pedidos_private.mobipedidos_report_guard(
  p_restaurant_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_include_floor boolean default false
) returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_roles pedidos.membership_role[] := array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[];
begin
  if pedidos_private.current_user_id() is null then
    raise exception 'MP-REPORT-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_include_floor then
    v_roles := v_roles || array['operator', 'cashier']::pedidos.membership_role[];
  end if;
  if p_restaurant_id is null or not pedidos_private.has_restaurant_role(p_restaurant_id, v_roles) then
    raise exception 'MP-REPORT-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_from is null or p_to is null or p_to <= p_from or p_to - p_from > interval '366 days' then
    raise exception 'MP-REPORT-400-PARAM' using errcode = 'P0001';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Resumo do período.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_report_summary(
  p_restaurant_id uuid,
  p_from timestamptz,
  p_to timestamptz
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform pedidos_private.mobipedidos_report_guard(p_restaurant_id, p_from, p_to);

  with base as (
    select o.status, o.order_type, o.total_cents,
      exists (
        select 1 from pedidos.order_payments p
        where p.order_id = o.id and p.restaurant_id = o.restaurant_id and p.source = 'pdv'
      ) as is_pdv
    from pedidos.orders o
    where o.restaurant_id = p_restaurant_id
      and not o.is_test
      and o.status <> 'awaiting_payment'
      and not (o.status = 'cancelled' and o.payment_status = 'failed')
      and o.created_at >= p_from and o.created_at < p_to
  ),
  valid as (select * from base where status <> 'cancelled')
  select jsonb_build_object(
    'orders', (select count(*) from valid),
    'gross_cents', (select coalesce(sum(total_cents), 0) from valid),
    'avg_ticket_cents', (select coalesce(round(avg(total_cents))::bigint, 0) from valid),
    'cancelled_orders', (select count(*) from base where status = 'cancelled'),
    'cancelled_cents', (select coalesce(sum(total_cents), 0) from base where status = 'cancelled'),
    'by_channel', jsonb_build_object(
      'store', jsonb_build_object(
        'orders', (select count(*) from valid where not is_pdv),
        'gross_cents', (select coalesce(sum(total_cents), 0) from valid where not is_pdv)),
      'pdv', jsonb_build_object(
        'orders', (select count(*) from valid where is_pdv),
        'gross_cents', (select coalesce(sum(total_cents), 0) from valid where is_pdv))
    ),
    'by_type', jsonb_build_object(
      'delivery', jsonb_build_object(
        'orders', (select count(*) from valid where order_type = 'delivery'),
        'gross_cents', (select coalesce(sum(total_cents), 0) from valid where order_type = 'delivery')),
      'pickup', jsonb_build_object(
        'orders', (select count(*) from valid where order_type = 'pickup'),
        'gross_cents', (select coalesce(sum(total_cents), 0) from valid where order_type = 'pickup')),
      'dine_in', jsonb_build_object(
        'orders', (select count(*) from valid where order_type = 'dine_in'),
        'gross_cents', (select coalesce(sum(total_cents), 0) from valid where order_type = 'dine_in'))
    )
  ) into v_result;
  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- Produtos mais vendidos (itens de pedidos não cancelados; sem adicionais).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_report_top_products(
  p_restaurant_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_limit integer default 10
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_report_guard(p_restaurant_id, p_from, p_to);
  if p_limit is null or p_limit < 1 or p_limit > 50 then
    raise exception 'MP-REPORT-400-PARAM' using errcode = 'P0001';
  end if;

  return coalesce((
    select jsonb_agg(t order by t.quantity desc, t.gross_cents desc, t.product_name)
    from (
      select
        (array_agg(i.product_id order by i.created_at desc))[1] as product_id,
        i.product_name,
        sum(i.quantity)::bigint as quantity,
        sum(i.total_price_cents)::bigint as gross_cents
      from pedidos.order_items i
      join pedidos.orders o on o.id = i.order_id and o.restaurant_id = i.restaurant_id
      where i.restaurant_id = p_restaurant_id
        and o.restaurant_id = p_restaurant_id
        and not o.is_test
        and o.status not in ('cancelled', 'awaiting_payment')
        and o.created_at >= p_from and o.created_at < p_to
      group by coalesce(i.product_id::text, i.product_name), i.product_name
      order by sum(i.quantity) desc, sum(i.total_price_cents) desc, i.product_name
      limit p_limit
    ) t
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Série: p_bucket 'hour' = hora do dia (00..23, somada no período);
--        p_bucket 'day'  = dia (YYYY-MM-DD). Só devolve baldes com pedidos.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_report_timeseries(
  p_restaurant_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_bucket text default 'day',
  p_tz text default 'America/Sao_Paulo'
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_report_guard(p_restaurant_id, p_from, p_to);
  if p_bucket not in ('hour', 'day')
    or p_tz is null
    or not exists (select 1 from pg_catalog.pg_timezone_names n where n.name = p_tz) then
    raise exception 'MP-REPORT-400-PARAM' using errcode = 'P0001';
  end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object('bucket', b.bucket, 'orders', b.orders, 'gross_cents', b.gross_cents)
      order by b.bucket)
    from (
      select
        case when p_bucket = 'hour'
          then to_char(o.created_at at time zone p_tz, 'HH24')
          else to_char(o.created_at at time zone p_tz, 'YYYY-MM-DD') end as bucket,
        count(*)::bigint as orders,
        sum(o.total_cents)::bigint as gross_cents
      from pedidos.orders o
      where o.restaurant_id = p_restaurant_id
        and not o.is_test
        and o.status not in ('cancelled', 'awaiting_payment')
        and o.created_at >= p_from and o.created_at < p_to
      group by 1
    ) b
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Histórico paginado por cursor (created_at desc, id desc). Sem PII: o
-- detalhe do cliente continua em mobipedidos_order_customer_details.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_report_order_history(
  p_restaurant_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_status text default null,
  p_order_type text default null,
  p_cursor_created_at timestamptz default null,
  p_cursor_id uuid default null,
  p_limit integer default 50
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_status pedidos.order_status;
  v_type pedidos.order_type;
  v_rows jsonb;
  v_count integer;
  v_last jsonb;
begin
  perform pedidos_private.mobipedidos_report_guard(p_restaurant_id, p_from, p_to, true);
  if p_limit is null or p_limit < 1 or p_limit > 200
    or (p_cursor_created_at is null) <> (p_cursor_id is null) then
    raise exception 'MP-REPORT-400-PARAM' using errcode = 'P0001';
  end if;
  begin
    v_status := p_status::pedidos.order_status;
    v_type := p_order_type::pedidos.order_type;
  exception when invalid_text_representation then
    raise exception 'MP-REPORT-400-PARAM' using errcode = 'P0001';
  end;

  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc, r.id desc), '[]'::jsonb), count(*)
  into v_rows, v_count
  from (
    select o.id, o.order_number, o.status, o.order_type, o.payment_method, o.payment_status,
      o.total_cents, o.created_at,
      case when exists (
        select 1 from pedidos.order_payments p
        where p.order_id = o.id and p.restaurant_id = o.restaurant_id and p.source = 'pdv'
      ) then 'pdv' else 'store' end as channel
    from pedidos.orders o
    where o.restaurant_id = p_restaurant_id
      and not o.is_test
      and o.status <> 'awaiting_payment'
      and not (o.status = 'cancelled' and o.payment_status = 'failed')
      and o.created_at >= p_from and o.created_at < p_to
      and (v_status is null or o.status = v_status)
      and (v_type is null or o.order_type = v_type)
      and (p_cursor_id is null or (o.created_at, o.id) < (p_cursor_created_at, p_cursor_id))
    order by o.created_at desc, o.id desc
    limit p_limit + 1
  ) r;

  if v_count > p_limit then
    v_rows := v_rows - p_limit;
    v_last := v_rows -> (p_limit - 1);
    return jsonb_build_object('rows', v_rows, 'next_cursor',
      jsonb_build_object('created_at', v_last ->> 'created_at', 'id', v_last ->> 'id'));
  end if;
  return jsonb_build_object('rows', v_rows, 'next_cursor', null);
end;
$$;

revoke all on function pedidos_private.mobipedidos_report_guard(uuid, timestamptz, timestamptz, boolean) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_report_summary(uuid, timestamptz, timestamptz) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_report_top_products(uuid, timestamptz, timestamptz, integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_report_timeseries(uuid, timestamptz, timestamptz, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_report_order_history(uuid, timestamptz, timestamptz, text, text, timestamptz, uuid, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_report_summary(uuid, timestamptz, timestamptz) to authenticated;
grant execute on function pedidos.mobipedidos_report_top_products(uuid, timestamptz, timestamptz, integer) to authenticated;
grant execute on function pedidos.mobipedidos_report_timeseries(uuid, timestamptz, timestamptz, text, text) to authenticated;
grant execute on function pedidos.mobipedidos_report_order_history(uuid, timestamptz, timestamptz, text, text, timestamptz, uuid, integer) to authenticated;

commit;
