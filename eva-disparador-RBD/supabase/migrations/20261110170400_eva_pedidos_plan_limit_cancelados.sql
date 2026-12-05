-- MobiPedidos: limite do Free. Conteúdo do #715, com número novo e a regra do Pix.
--
-- 20261023152200 contava todo pedido do mês, inclusive cancelado. O checkout é anônimo: pedidos
-- falsos bloqueavam uma loja Free até o mês virar. Com o Pix, bastava gerar cobrança sem pagar.
--
-- Regra nova (gatilho e mobipedidos_plan_usage usam a mesma contagem). Conta o pedido do mês que:
-- * não é de teste;
-- * não foi cancelado antes de confirmar. Cancelado depois de confirmar segue contando (tem linha em
--   order_billable_events), para não virar jeito de furar o limite;
-- * não é Pix vencido. awaiting_payment com payment_expires_at no passado já não conta, mesmo que o
--   worker ainda não tenha rodado. Pix dentro do prazo conta, para o pagamento não estourar o limite.
--
-- A guarda de canal de 20261110140000 fica: pedido já aceito no iFood não é recusado pelo limite e
-- continua contando no uso do mês.
--
-- Mesmas assinaturas e GRANTs. Rollback: forward-fix (recriar o gatilho de 20261110140000 e
-- mobipedidos_plan_usage de 20261023152200; drop function mobipedidos_month_orders_used).
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): a contagem lê order_billable_events, que é privada; sem GRANT ao cliente.
-- Não aplicar em produção sem o dono.
begin;

create or replace function pedidos_private.mobipedidos_month_orders_used(p_restaurant_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)
  from pedidos.orders o
  where o.restaurant_id = p_restaurant_id
    and not o.is_test
    and o.created_at >= pedidos_private.mobipedidos_month_start(p_restaurant_id)
    and not (o.status = 'awaiting_payment' and o.payment_expires_at is not null and o.payment_expires_at <= now())
    and (o.status <> 'cancelled'
      or exists (select 1 from pedidos_private.order_billable_events b where b.order_id = o.id));
$$;

revoke all on function pedidos_private.mobipedidos_month_orders_used(uuid) from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_orders_plan_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_limit_text text;
  v_limit bigint;
  v_used bigint;
begin
  if new.is_test or new.channel not in ('own_site', 'pdv') then
    return new;
  end if;

  select e.limits ->> 'orders_per_month' into v_limit_text
  from pedidos.entitlement_cache e
  where e.restaurant_id = new.restaurant_id and e.product_code = 'MOBIPEDIDOS';

  if v_limit_text is null then
    return new;
  end if;
  if v_limit_text !~ '^[0-9]{1,9}$' then
    raise exception 'MP-ORDER-402-PLAN_LIMIT' using errcode = 'P0001';
  end if;
  v_limit := v_limit_text::bigint;

  -- Um pedido por vez por loja limitada, para dois checkouts simultâneos não
  -- passarem do limite.
  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-plan-limit:' || new.restaurant_id::text, 0));

  v_used := pedidos_private.mobipedidos_month_orders_used(new.restaurant_id);
  if v_used >= v_limit then
    raise exception 'MP-ORDER-402-PLAN_LIMIT' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

revoke all on function pedidos_private.mobipedidos_orders_plan_limit() from public, anon, authenticated, service_role;

create or replace function pedidos.mobipedidos_plan_usage(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_entitlement pedidos.entitlement_cache%rowtype;
  v_used bigint;
  v_limit bigint;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'PLAN');

  select * into v_entitlement
  from pedidos.entitlement_cache e
  where e.restaurant_id = p_restaurant_id and e.product_code = 'MOBIPEDIDOS';

  v_used := pedidos_private.mobipedidos_month_orders_used(p_restaurant_id);
  v_limit := case when v_entitlement.limits ->> 'orders_per_month' ~ '^[0-9]{1,9}$'
                  then (v_entitlement.limits ->> 'orders_per_month')::bigint end;

  return jsonb_build_object(
    'plan_code', v_entitlement.capabilities ->> 'plan_code',
    'entitlement_status', v_entitlement.status,
    'period_start', pedidos_private.mobipedidos_month_start(p_restaurant_id),
    'orders_used', v_used,
    'orders_per_month', v_limit,
    'orders_remaining', case when v_limit is null then null else greatest(v_limit - v_used, 0) end);
end;
$$;

revoke all on function pedidos.mobipedidos_plan_usage(uuid) from public, anon;
grant execute on function pedidos.mobipedidos_plan_usage(uuid) to authenticated, service_role;

commit;
