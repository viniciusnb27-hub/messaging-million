-- MobiPedidos, frente E2: aba Assinaturas da Gestão MobiPedidos (MRR e inadimplência).
--
-- public.eva_mobipedidos_backoffice_subscriptions: só leitura, mesma trava da Gestão
-- (mobipedidos_backoffice_require). Receita da Yatta, nunca GMV da loja: lê só a assinatura e seus
-- períodos, nenhuma tabela de pedido. Sem CPF/CNPJ, telefone, e-mail nem ids do provedor.
--
-- Situação da assinatura:
-- * CANCEL_PENDING: cancelamento pedido e não confirmado no provedor.
-- * CANCELLED e FAILED: fora do MRR.
-- * ACTIVE: última cobrança com evidência foi recebida.
-- * GRACE: vencida dentro da carência, segue no plano e conta no MRR.
-- * OVERDUE: vencida fora da carência, estornada ou com chargeback. Fora do MRR.
-- * AWAITING_PAYMENT: criada, ainda sem pagamento.
--
-- SECURITY DEFINER (justificativa): as tabelas são privadas; a função checa a permissão da Gestão antes
-- de ler. GRANT só para authenticated. search_path vazio.
-- Só aditiva. Rollback: forward-fix (revogar o GRANT).
begin;

-- SECURITY DEFINER (justificativa): lê as tabelas privadas da assinatura; sem GRANT.
create function pedidos_private.eva_mobipedidos_backoffice_subscription_rows()
returns table (id uuid, restaurant_id uuid, sale_id uuid, plan_code text, pending_plan_code text, amount_cents bigint,
  situation text, next_due_date date, last_paid_due_date date, overdue_days integer, overdue_cents bigint)
language sql stable security definer set search_path = '' as $$
  with today as (select (now() at time zone 'America/Sao_Paulo')::date as d),
  base as (
    select s.*,
      (select p.status from private.eva_product_subscription_periods p
       where p.subscription_id = s.id and p.status <> 'PENDING' order by p.due_date desc limit 1) as latest_status,
      private.eva_product_subscription_grace_until(s.id) as grace_until,
      (select min(p.due_date) from private.eva_product_subscription_periods p
       where p.subscription_id = s.id and p.status in ('PENDING', 'OVERDUE')) as open_due,
      (select max(p.due_date) from private.eva_product_subscription_periods p
       where p.subscription_id = s.id and p.status = 'RECEIVED') as paid_due,
      (select min(p.due_date) from private.eva_product_subscription_periods p
       where p.subscription_id = s.id and p.status = 'OVERDUE') as overdue_due,
      coalesce((select sum(p.amount_cents) from private.eva_product_subscription_periods p
       where p.subscription_id = s.id and p.status = 'OVERDUE'), 0)::bigint as overdue_sum
    from private.eva_product_subscriptions s
    where s.product_code = 'MOBIPEDIDOS'
  )
  select b.id, b.restaurant_id, b.sale_id, b.plan_code, b.pending_plan_code, b.amount_cents,
    case
      when b.cancel_status in ('REQUESTED', 'PROVIDER_UNKNOWN') then 'CANCEL_PENDING'
      when b.status = 'CANCELLED' or b.cancel_status <> 'NONE' then 'CANCELLED'
      when b.status = 'FAILED' then 'FAILED'
      when b.latest_status = 'RECEIVED' then 'ACTIVE'
      when b.grace_until >= t.d then 'GRACE'
      when b.latest_status in ('OVERDUE', 'REFUNDED', 'CHARGEBACK') then 'OVERDUE'
      else 'AWAITING_PAYMENT' end,
    b.open_due, b.paid_due,
    case when b.overdue_due is not null then t.d - b.overdue_due end,
    b.overdue_sum
  from base b cross join today t;
$$;
revoke all on function pedidos_private.eva_mobipedidos_backoffice_subscription_rows() from public, anon, authenticated, service_role;

create function public.eva_mobipedidos_backoffice_subscriptions(
  p_status text default null, p_limit integer default 100, p_after_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_limit integer := greatest(1, least(coalesce(p_limit, 100), 200)); v_mrr jsonb; v_month jsonb; v_delinquency jsonb;
  v_items jsonb; v_next uuid; v_first date := date_trunc('month', (now() at time zone 'America/Sao_Paulo'))::date;
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  if p_status is not null and p_status not in ('ACTIVE', 'AWAITING_PAYMENT', 'GRACE', 'OVERDUE', 'CANCEL_PENDING', 'CANCELLED', 'FAILED') then
    raise exception 'MP-BACKOFFICE-400' using errcode = '22023'; end if;

  select jsonb_build_object(
      'contracted_cents', coalesce(sum(r.amount_cents), 0),
      'active_subscriptions', count(*),
      'by_plan', coalesce((select jsonb_agg(jsonb_build_object('plan_code', x.plan_code, 'subscriptions', x.n, 'mrr_cents', x.c) order by x.plan_code)
        from (select y.plan_code, count(*) as n, sum(y.amount_cents) as c
              from pedidos_private.eva_mobipedidos_backoffice_subscription_rows() y
              where y.situation in ('ACTIVE', 'GRACE') group by y.plan_code) x), '[]'::jsonb))
  into v_mrr
  from pedidos_private.eva_mobipedidos_backoffice_subscription_rows() r where r.situation in ('ACTIVE', 'GRACE');

  select jsonb_build_object(
      'expected_cents', coalesce(sum(p.amount_cents) filter (where p.status <> 'CANCELLED'), 0),
      'received_cents', coalesce(sum(p.amount_cents) filter (where p.status = 'RECEIVED'), 0),
      'overdue_cents', coalesce(sum(p.amount_cents) filter (where p.status = 'OVERDUE'), 0),
      'refunded_cents', coalesce(sum(p.amount_cents) filter (where p.status in ('REFUNDED', 'CHARGEBACK')), 0))
  into v_month
  from private.eva_product_subscription_periods p
  join private.eva_product_subscriptions s on s.id = p.subscription_id and s.product_code = 'MOBIPEDIDOS'
  where p.due_date >= v_first and p.due_date < (v_first + interval '1 month')::date;

  select jsonb_build_object(
      'overdue_subscriptions', count(*) filter (where r.situation = 'OVERDUE'),
      'overdue_cents', coalesce(sum(r.overdue_cents) filter (where r.situation in ('OVERDUE', 'GRACE')), 0),
      'in_grace', count(*) filter (where r.situation = 'GRACE'),
      'rate_bps', case when count(*) filter (where r.situation in ('ACTIVE', 'GRACE', 'OVERDUE')) = 0 then 0
        else round(10000.0 * count(*) filter (where r.situation in ('GRACE', 'OVERDUE'))
          / count(*) filter (where r.situation in ('ACTIVE', 'GRACE', 'OVERDUE')))::integer end)
  into v_delinquency
  from pedidos_private.eva_mobipedidos_backoffice_subscription_rows() r;

  with page as (
    select r.* from pedidos_private.eva_mobipedidos_backoffice_subscription_rows() r
    where (p_status is null or r.situation = p_status) and (p_after_id is null or r.id > p_after_id)
    order by r.id limit v_limit + 1
  ), shown as (select * from page order by id limit v_limit)
  select coalesce(jsonb_agg(jsonb_build_object(
      'subscription_key', x.id, 'restaurant_id', x.restaurant_id,
      'store_name', coalesce((select rest.name from pedidos.restaurants rest where rest.id = x.restaurant_id),
        (select sale.store_name from private.eva_product_sales sale where sale.id = x.sale_id)),
      'plan_code', x.plan_code, 'pending_plan_code', x.pending_plan_code, 'amount_cents', x.amount_cents,
      'status', x.situation, 'next_due_date', x.next_due_date, 'last_paid_due_date', x.last_paid_due_date,
      'overdue_days', x.overdue_days) order by x.id), '[]'::jsonb),
    case when (select count(*) from page) > v_limit then (select max(y.id::text)::uuid from shown y) end
  into v_items, v_next
  from shown x;

  return jsonb_build_object('generated_at', now(), 'mrr', v_mrr, 'month', v_month, 'delinquency', v_delinquency,
    'items', v_items, 'next_cursor', v_next);
end; $$;
revoke all on function public.eva_mobipedidos_backoffice_subscriptions(text, integer, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_backoffice_subscriptions(text, integer, uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
