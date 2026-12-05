-- Tela "Plano e assinatura" do MobiPedidos: leitura do estado da assinatura.
--
-- Reconstruído sobre o main de 28/10/2026 a partir do PR #716 (a versão
-- original era 20261023190000 e nunca foi aplicada). Conteúdo igual ao do #716.
--
-- O checkout (20261106153000, era 20261023160000) grava a assinatura em tabelas privadas e só
-- devolve o estado na hora de assinar ou cancelar. Sem esta leitura a tela da
-- loja perde a chave da assinatura ao recarregar e não consegue mostrar
-- "aguardando pagamento", reabrir o link da cobrança, cancelar nem repetir um
-- cancelamento que ficou pendente no Asaas.
--
-- public.eva_product_checkout_status(p_restaurant_id): dono, administrador ou
-- gerente da loja (mesmos papéis de pedidos.mobipedidos_plan_usage) leem:
-- * sellable: a venda paga está ligada (flag eva_paid_checkout + produto vendável);
-- * canManage: quem chama é dono (só o dono assina e cancela);
-- * plans: planos aprovados do catálogo (código, nome, preço, limite de pedidos);
-- * subscription: a assinatura aberta da loja ou, sem aberta, a mais recente;
-- * pendingProviderCancellations: canceladas cujo DELETE no Asaas não foi confirmado.
--
-- Nunca devolve CPF/CNPJ, telefone, ids do Asaas nem a conta (accountRef).
--
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para o navegador. A
-- função checa o papel na loja (mobipedidos_require_role) antes de ler e só
-- lê a loja pedida. GRANT só para authenticated.
-- Só aditiva. Rollback: forward-fix (revogar o GRANT).
begin;

create function public.eva_product_checkout_status(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  s private.eva_product_subscriptions;
  v_received private.eva_product_subscription_periods;
  v_open_period private.eva_product_subscription_periods;
  v_subscription jsonb;
  v_plans jsonb;
  v_pending jsonb;
begin
  perform pedidos_private.mobipedidos_require_role(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'BILLING');

  select coalesce(jsonb_agg(jsonb_build_object(
      'code', plan.code, 'name', plan.name, 'priceCents', plan.price_cents,
      'ordersPerMonth', case when plan.metadata #>> '{limits,orders_per_month}' ~ '^[0-9]{1,9}$'
        then (plan.metadata #>> '{limits,orders_per_month}')::bigint end)
      order by plan.sort_order, plan.code), '[]'::jsonb)
  into v_plans
  from public.eva_product_plans plan
  join public.eva_products product on product.id = plan.product_id
  where product.code = 'MOBIPEDIDOS' and plan.status = 'approved';

  -- A aberta primeiro; sem aberta, a mais recente (cancelada ou com falha).
  select * into s from private.eva_product_subscriptions sub
  where sub.restaurant_id = p_restaurant_id and sub.product_code = 'MOBIPEDIDOS'
  order by (sub.status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED') and sub.cancel_status = 'NONE') desc,
    sub.created_at desc, sub.id
  limit 1;

  if s.id is not null then
    select * into v_received from private.eva_product_subscription_periods p
    where p.subscription_id = s.id and p.status = 'RECEIVED' order by p.due_date desc limit 1;
    -- Cobrança em aberto: a mais antiga ainda não paga.
    select * into v_open_period from private.eva_product_subscription_open_period(s.id);

    v_subscription := jsonb_build_object(
      'subscriptionKey', s.id, 'planCode', s.plan_code, 'amountCents', s.amount_cents,
      'status', s.status, 'cancelStatus', s.cancel_status,
      'desiredPlanCode', s.desired_plan_code, 'appliedPlanCode', s.applied_plan_code,
      'createdAt', s.created_at, 'updatedAt', s.updated_at,
      'lastPaidDueDate', v_received.due_date,
      'openPayment', case when v_open_period.id is not null and s.cancel_status = 'NONE' then jsonb_build_object(
        'dueDate', v_open_period.due_date, 'status', v_open_period.status,
        -- O link é o deste período: o Asaas não avisa o lojista da renovação.
        'paymentUrl', v_open_period.payment_url) end);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('subscriptionKey', sub.id, 'planCode', sub.plan_code,
      'cancelStatus', sub.cancel_status) order by sub.updated_at desc), '[]'::jsonb)
  into v_pending
  from (select * from private.eva_product_subscriptions x
        where x.restaurant_id = p_restaurant_id and x.product_code = 'MOBIPEDIDOS'
          and x.cancel_status in ('REQUESTED', 'PROVIDER_UNKNOWN')
        order by x.updated_at desc limit 5) sub;

  return jsonb_build_object(
    'restaurantId', p_restaurant_id,
    'sellable', private.eva_product_checkout_gate('MOBIPEDIDOS') is not null,
    'canManage', pedidos_private.has_restaurant_role(p_restaurant_id, array['merchant_owner']::pedidos.membership_role[]),
    'plans', v_plans,
    'subscription', v_subscription,
    'pendingProviderCancellations', v_pending);
end; $$;

revoke all on function public.eva_product_checkout_status(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_checkout_status(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
