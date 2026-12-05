-- MobiPedidos: plano da loja e limite de pedidos do Free no banco.
--
-- O plano vendido pela EVA (public.eva_product_plans, produto MOBIPEDIDOS) é
-- copiado para pedidos.entitlement_cache da loja:
--   capabilities.plan_code = código do plano (FREE, COMPLETO, IA) + featureFlags do plano;
--   limits = metadata.limits do plano, sem chaves nulas (sem chave = sem limite).
--
-- * Loja nova nasce no Free: o gatilho em entitlement_cache preenche o plano
--   quando o provisionamento grava a linha sem plano. Reprovisionar não muda o
--   plano (o provisionamento só mexe em status/assinatura/validade).
-- * pedidos.mobipedidos_apply_plan (só service_role): a EVA troca o plano da
--   loja depois da venda/pagamento (ou volta para o Free quando cancela).
-- * Gatilho BEFORE INSERT em pedidos.orders: com limits.orders_per_month, conta
--   os pedidos do mês (fuso da loja, pedidos de teste fora) e recusa com
--   MP-ORDER-402-PLAN_LIMIT. Vale para loja online e PDV. A edge
--   pedidos-order-core devolve esse código como HTTP 402.
-- * pedidos.mobipedidos_plan_usage: o lojista (dono/admin/gerente) vê plano,
--   limite e uso do mês.
--
-- Só aditiva: tabela nenhuma, nenhuma linha existente muda além de lojas sem
-- plano (nenhuma em produção). Nada liga sozinho: a loja continua dependendo de
-- entitlement ativo e da edge ligada (EVA_PEDIDOS_ORDER_CORE_ENABLED).
-- Rollback: forward-fix (drop dos gatilhos e funções desta migration).

begin;

-- Plano do catálogo -> formato do entitlement. Nulo se o plano não existir ou
-- não estiver aprovado (o Free do catálogo precisa estar aprovado).
create or replace function pedidos_private.mobipedidos_plan_entitlement(p_plan_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_plan jsonb;
begin
  if to_regclass('public.eva_product_plans') is null then
    return null;
  end if;
  execute $sql$
    select jsonb_build_object(
      'plan_code', plan.code,
      'capabilities', jsonb_build_object('plan_code', plan.code)
        || case when jsonb_typeof(plan.metadata -> 'featureFlags') = 'object'
                then plan.metadata -> 'featureFlags' else '{}'::jsonb end,
      'limits', case when jsonb_typeof(plan.metadata -> 'limits') = 'object'
                     then jsonb_strip_nulls(plan.metadata -> 'limits') else '{}'::jsonb end)
    from public.eva_product_plans plan
    join public.eva_products product on product.id = plan.product_id
    where product.code = 'MOBIPEDIDOS'
      and plan.code = upper(btrim($1))
      and plan.status = 'approved'
  $sql$ into v_plan using p_plan_code;
  return v_plan;
end;
$$;

revoke all on function pedidos_private.mobipedidos_plan_entitlement(text) from public, anon, authenticated, service_role;

-- Loja sem plano nasce no Free. Se o Free não estiver aprovado no catálogo,
-- a loja fica com limite zero (nenhum pedido) em vez de ilimitada.
create or replace function pedidos_private.mobipedidos_entitlement_default_plan()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_plan jsonb;
begin
  if new.product_code = 'MOBIPEDIDOS' and not (new.capabilities ? 'plan_code') then
    v_plan := pedidos_private.mobipedidos_plan_entitlement('FREE');
    if v_plan is null then
      new.capabilities := new.capabilities || jsonb_build_object('plan_code', 'FREE');
      new.limits := new.limits || jsonb_build_object('orders_per_month', 0);
    else
      new.capabilities := new.capabilities || (v_plan -> 'capabilities');
      new.limits := v_plan -> 'limits';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function pedidos_private.mobipedidos_entitlement_default_plan() from public, anon, authenticated, service_role;

drop trigger if exists mobipedidos_entitlement_default_plan on pedidos.entitlement_cache;
create trigger mobipedidos_entitlement_default_plan
  before insert on pedidos.entitlement_cache
  for each row execute function pedidos_private.mobipedidos_entitlement_default_plan();

-- Limite de pedidos por mês.
create or replace function pedidos_private.mobipedidos_month_start(p_restaurant_id uuid)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select date_trunc('month', now() at time zone coalesce(r.timezone, 'America/Sao_Paulo'))
           at time zone coalesce(r.timezone, 'America/Sao_Paulo')
  from pedidos.restaurants r
  where r.id = p_restaurant_id;
$$;

revoke all on function pedidos_private.mobipedidos_month_start(uuid) from public, anon, authenticated, service_role;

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
  if new.is_test then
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

  select count(*) into v_used
  from pedidos.orders o
  where o.restaurant_id = new.restaurant_id
    and not o.is_test
    and o.created_at >= pedidos_private.mobipedidos_month_start(new.restaurant_id);

  if v_used >= v_limit then
    raise exception 'MP-ORDER-402-PLAN_LIMIT' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

revoke all on function pedidos_private.mobipedidos_orders_plan_limit() from public, anon, authenticated, service_role;

drop trigger if exists mobipedidos_orders_plan_limit on pedidos.orders;
create trigger mobipedidos_orders_plan_limit
  before insert on pedidos.orders
  for each row execute function pedidos_private.mobipedidos_orders_plan_limit();

-- Troca de plano pela EVA (venda paga, upgrade, downgrade, cancelamento -> FREE).
create or replace function pedidos.mobipedidos_apply_plan(p_restaurant_id uuid, p_plan_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_plan jsonb;
  v_entitlement pedidos.entitlement_cache%rowtype;
begin
  v_plan := pedidos_private.mobipedidos_plan_entitlement(p_plan_code);
  if v_plan is null then
    raise exception using errcode = 'P0001', message = 'MP-PLAN-422-NOT_APPROVED';
  end if;

  select * into v_entitlement
  from pedidos.entitlement_cache e
  where e.restaurant_id = p_restaurant_id and e.product_code = 'MOBIPEDIDOS'
  for update;
  if not found then
    raise exception using errcode = 'P0001', message = 'MP-PLAN-404-ENTITLEMENT';
  end if;

  update pedidos.entitlement_cache
  set capabilities = (capabilities - 'plan_code') || (v_plan -> 'capabilities'),
      limits = v_plan -> 'limits',
      source_version = source_version + 1,
      updated_at = now()
  where id = v_entitlement.id;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, action, entity_type, entity_id, before_data, after_data)
  values (v_entitlement.tenant_id, p_restaurant_id, 'eva.plan', 'restaurant', p_restaurant_id,
          jsonb_build_object('plan_code', v_entitlement.capabilities ->> 'plan_code', 'limits', v_entitlement.limits),
          jsonb_build_object('plan_code', v_plan ->> 'plan_code', 'limits', v_plan -> 'limits'));

  return jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'plan_code', v_plan ->> 'plan_code',
    'limits', v_plan -> 'limits');
end;
$$;

revoke all on function pedidos.mobipedidos_apply_plan(uuid, text) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_apply_plan(uuid, text) to service_role;

-- Uso do plano para a tela do lojista.
create or replace function pedidos.mobipedidos_plan_usage(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_entitlement pedidos.entitlement_cache%rowtype;
  v_start timestamptz;
  v_used bigint;
  v_limit bigint;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'PLAN');

  select * into v_entitlement
  from pedidos.entitlement_cache e
  where e.restaurant_id = p_restaurant_id and e.product_code = 'MOBIPEDIDOS';

  v_start := pedidos_private.mobipedidos_month_start(p_restaurant_id);
  select count(*) into v_used
  from pedidos.orders o
  where o.restaurant_id = p_restaurant_id and not o.is_test and o.created_at >= v_start;

  v_limit := case when v_entitlement.limits ->> 'orders_per_month' ~ '^[0-9]{1,9}$'
                  then (v_entitlement.limits ->> 'orders_per_month')::bigint end;

  return jsonb_build_object(
    'plan_code', v_entitlement.capabilities ->> 'plan_code',
    'entitlement_status', v_entitlement.status,
    'period_start', v_start,
    'orders_used', v_used,
    'orders_per_month', v_limit,
    'orders_remaining', case when v_limit is null then null else greatest(v_limit - v_used, 0) end);
end;
$$;

revoke all on function pedidos.mobipedidos_plan_usage(uuid) from public, anon;
grant execute on function pedidos.mobipedidos_plan_usage(uuid) to authenticated, service_role;

commit;
