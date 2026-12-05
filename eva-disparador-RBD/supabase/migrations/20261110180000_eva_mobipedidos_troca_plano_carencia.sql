-- MobiPedidos, frente E2: carência no atraso e troca de plano com assinatura ativa.
--
-- O que entra (só aditivo, tudo desligado):
-- * Flag pedidos_private.runtime_flags 'eva_mobipedidos_commercial' nasce false. value guarda o que é
--   decisão comercial, nunca fixo no código: graceDays, termsVersion, termsUrl, selfServiceEnabled.
--   graceDays nasce 0: enquanto o dono não decidir, vale a regra de hoje (atraso volta ao FREE).
-- * private.eva_product_subscription_grace_until: até quando a loja segue no plano pago com a cobrança
--   vencida. Só para quem já pagou antes: primeira cobrança vencida nunca dá plano.
-- * private.eva_product_subscription_desired_plan: mesma regra de 20261106153000 mais a carência.
-- * public.eva_product_checkout_change_plan (logado, dono da loja): agenda a troca. Vale a partir da
--   próxima cobrança, sem pro-rata. Voltar ao Free continua sendo cancelar.
-- * public.eva_product_subscription_plan_change_target e _settle (só service_role): a edge lê o que
--   precisa, muda o valor no provedor e grava o resultado.
-- * private.eva_product_subscription_apply_event: mesmo corpo de 20261106153020. Aceita o valor novo
--   depois que o provedor confirmou a troca e promove o plano quando esse valor é recebido.
-- * public.eva_product_checkout_status: mesmo corpo de 20261106153010 mais pendingPlanCode, graceUntil,
--   inGrace e graceDays. Continua sem CPF/CNPJ, telefone, ids do provedor e conta.
--
-- dono: Diretoria (Ederson) liga 'eva_mobipedidos_commercial' e define graceDays; nenhum workflow mexe.
-- SECURITY DEFINER (justificativa): as tabelas da assinatura são privadas, sem GRANT para papel de API.
-- A troca checa merchant_owner da loja; as demais só executam como service_role. search_path vazio.
-- Rollback: forward-fix (revogar os GRANTs e manter graceDays 0; as colunas novas ficam como trilha).
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('eva_mobipedidos_commercial', false, jsonb_build_object(
  'graceDays', 0, 'termsVersion', null, 'termsUrl', null, 'selfServiceEnabled', false))
on conflict (key) do nothing;

alter table private.eva_product_subscriptions
  add column pending_plan_id uuid references public.eva_product_plans(id) on delete restrict,
  add column pending_plan_code text check (pending_plan_code is null or pending_plan_code in ('COMPLETO', 'IA')),
  add column pending_amount_cents bigint check (pending_amount_cents is null or pending_amount_cents > 0),
  add column plan_change_status text not null default 'NONE'
    check (plan_change_status in ('NONE', 'REQUESTED', 'PROVIDER_UPDATED', 'PROVIDER_UNKNOWN')),
  add constraint eva_product_subscriptions_plan_change_complete check (
    (plan_change_status = 'NONE' and pending_plan_id is null and pending_plan_code is null and pending_amount_cents is null)
    or (plan_change_status <> 'NONE' and pending_plan_id is not null and pending_plan_code is not null
      and pending_amount_cents is not null));
create index eva_product_subscriptions_pending_plan_idx
  on private.eva_product_subscriptions (pending_plan_id) where pending_plan_id is not null;

-- SECURITY DEFINER (justificativa): lê pedidos_private.runtime_flags, que nenhum papel de API alcança; sem GRANT.
create function private.eva_product_commercial_grace_days()
returns integer language sql stable security definer set search_path = '' as $$
  select coalesce((select case when f.enabled and coalesce(f.value ->> 'graceDays', '') ~ '^[0-9]{1,2}$'
      then least((f.value ->> 'graceDays')::integer, 30) else 0 end
    from pedidos_private.runtime_flags f where f.key = 'eva_mobipedidos_commercial'), 0);
$$;
revoke all on function private.eva_product_commercial_grace_days() from public, anon, authenticated, service_role;

-- Último dia em que a loja ainda fica no plano pago com a cobrança vencida. Nulo sem carência.
-- SECURITY DEFINER (justificativa): lê as tabelas privadas da assinatura; sem GRANT.
create function private.eva_product_subscription_grace_until(p_subscription_id uuid)
returns date language plpgsql stable security definer set search_path = '' as $$
declare v_days integer := private.eva_product_commercial_grace_days(); v_status text; v_due date;
begin
  if v_days = 0 then return null; end if;
  select p.status, p.due_date into v_status, v_due from private.eva_product_subscription_periods p
  where p.subscription_id = p_subscription_id and p.status <> 'PENDING'
  order by p.due_date desc limit 1;
  if v_status is distinct from 'OVERDUE' or not exists (select 1 from private.eva_product_subscription_periods r
    where r.subscription_id = p_subscription_id and r.status = 'RECEIVED' and r.due_date < v_due) then
    return null;
  end if;
  return v_due + v_days;
end; $$;
revoke all on function private.eva_product_subscription_grace_until(uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê as tabelas privadas da assinatura; sem GRANT.
create or replace function private.eva_product_subscription_desired_plan(p_subscription_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when s.status = 'CANCELLED' or s.cancel_status <> 'NONE' then 'FREE'
    when (select p.status from private.eva_product_subscription_periods p
          where p.subscription_id = s.id and p.status <> 'PENDING'
          order by p.due_date desc limit 1) = 'RECEIVED' then s.plan_code
    when private.eva_product_subscription_grace_until(s.id) >= (now() at time zone 'America/Sao_Paulo')::date then s.plan_code
    else 'FREE' end
  from private.eva_product_subscriptions s where s.id = p_subscription_id;
$$;
revoke all on function private.eva_product_subscription_desired_plan(uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava em tabela privada; só authenticated e só o merchant_owner da loja.
create function public.eva_product_checkout_change_plan(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_actor uuid := auth.uid(); v_gate jsonb; v_plan public.eva_product_plans;
  v_code text := p_input ->> 'plan_code';
begin
  if v_actor is null or jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'product_checkout_access_denied' using errcode = '42501'; end if;
  if coalesce(p_input ->> 'subscription_key', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(v_code, '') not in ('COMPLETO', 'IA') then
    raise exception 'product_checkout_invalid_input' using errcode = '22023'; end if;
  select * into s from private.eva_product_subscriptions where id = (p_input ->> 'subscription_key')::uuid for update;
  if s.id is null or s.restaurant_id is null then
    raise exception 'product_checkout_access_denied' using errcode = '42501'; end if;
  perform pedidos_private.mobipedidos_require_role(s.restaurant_id, array['merchant_owner']::pedidos.membership_role[], 'BILLING');
  v_gate := private.eva_product_checkout_gate('MOBIPEDIDOS');
  if v_gate is null then raise exception 'product_checkout_not_sellable' using errcode = '42501'; end if;
  -- Só com a mensalidade em dia: a cobrança aberta de um atraso não muda de valor.
  if s.status <> 'CREATED' or s.cancel_status <> 'NONE'
    or (select p.status from private.eva_product_subscription_periods p
        where p.subscription_id = s.id and p.status <> 'PENDING' order by p.due_date desc limit 1) is distinct from 'RECEIVED' then
    raise exception 'product_checkout_plan_change_unavailable' using errcode = '42501'; end if;
  if s.plan_change_status in ('PROVIDER_UPDATED', 'PROVIDER_UNKNOWN') then
    -- O provedor já pode cobrar o valor novo: repetir o mesmo pedido é seguro, mudar não.
    if s.pending_plan_code is distinct from v_code then
      raise exception 'product_checkout_plan_change_pending' using errcode = '42501'; end if;
    return private.eva_product_subscription_context(s)
      || jsonb_build_object('pendingPlanCode', s.pending_plan_code, 'planChangeStatus', s.plan_change_status);
  end if;
  if v_code = s.plan_code then
    if s.plan_change_status = 'REQUESTED' then
      update private.eva_product_subscriptions set pending_plan_id = null, pending_plan_code = null,
        pending_amount_cents = null, plan_change_status = 'NONE', version = version + 1, updated_at = now()
      where id = s.id returning * into s;
      perform private.eva_product_subscription_record(s.id, 'plan-change-withdrawn', '{}'::jsonb, v_actor);
    end if;
    return private.eva_product_subscription_context(s)
      || jsonb_build_object('pendingPlanCode', null, 'planChangeStatus', s.plan_change_status);
  end if;
  select * into v_plan from public.eva_product_plans
  where product_id = (v_gate ->> 'productId')::uuid and code = v_code
    and status = 'approved' and billing_interval = 'monthly' and price_cents > 0
    and coalesce(setup_fee_cents, 0) = 0;
  if v_plan.id is null then raise exception 'product_checkout_plan_not_approved' using errcode = '42501'; end if;
  update private.eva_product_subscriptions set pending_plan_id = v_plan.id, pending_plan_code = v_plan.code,
    pending_amount_cents = v_plan.price_cents, plan_change_status = 'REQUESTED', version = version + 1, updated_at = now()
  where id = s.id returning * into s;
  perform private.eva_product_subscription_record(s.id, 'plan-change-requested',
    jsonb_build_object('from', s.plan_code, 'to', v_plan.code, 'amountCents', v_plan.price_cents), v_actor);
  return private.eva_product_subscription_context(s)
    || jsonb_build_object('pendingPlanCode', s.pending_plan_code, 'planChangeStatus', s.plan_change_status);
end; $$;
revoke all on function public.eva_product_checkout_change_plan(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_checkout_change_plan(jsonb) to authenticated;

-- Mesma autorização do comando de serviço: o ator da assinatura ou outro dono ativo da loja.
-- SECURITY DEFINER (justificativa): lê tabela privada; sem GRANT.
create function private.eva_product_subscription_owner_allowed(s private.eva_product_subscriptions, p_actor uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select s.actor_user_id is not distinct from p_actor or exists (
    select 1 from pedidos.memberships m where m.restaurant_id = s.restaurant_id and m.status = 'active'
      and m.role = 'merchant_owner' and m.user_id = coalesce(private.eva_resolve_profile_user_id(p_actor), p_actor));
$$;
revoke all on function private.eva_product_subscription_owner_allowed(private.eva_product_subscriptions, uuid) from public, anon, authenticated, service_role;

-- O que a edge precisa para mudar o valor no provedor. Só service_role; nunca vai para o navegador.
-- SECURITY DEFINER (justificativa): lê tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_product_subscription_plan_change_target(p_actor_user_id uuid, p_subscription_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_product_subscriptions;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  select * into s from private.eva_product_subscriptions where id = p_subscription_id;
  if s.id is null or not private.eva_product_subscription_owner_allowed(s, p_actor_user_id) then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  if s.plan_change_status not in ('REQUESTED', 'PROVIDER_UNKNOWN') then
    raise exception 'product_subscription_plan_change_invalid' using errcode = '22023'; end if;
  return jsonb_build_object('subscriptionKey', s.id, 'empresaId', s.empresa_id, 'subscriptionId', s.provider_subscription_id,
    'customerId', s.provider_customer_id, 'externalReference', s.external_reference, 'accountRef', s.account_ref,
    'pendingPlanCode', s.pending_plan_code, 'pendingAmountCents', s.pending_amount_cents);
end; $$;
revoke all on function public.eva_product_subscription_plan_change_target(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_plan_change_target(uuid, uuid) to service_role;

-- UPDATED: o provedor passa a cobrar o valor novo, inclusive a cobrança futura já gerada.
-- UNKNOWN: pode ter mudado; aceita os dois valores até o recebimento decidir.
-- SECURITY DEFINER (justificativa): grava em tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_product_subscription_plan_change_settle(p_actor_user_id uuid, p_subscription_id uuid, p_outcome text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  select * into s from private.eva_product_subscriptions where id = p_subscription_id for update;
  if s.id is null or not private.eva_product_subscription_owner_allowed(s, p_actor_user_id) then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  if s.plan_change_status not in ('REQUESTED', 'PROVIDER_UNKNOWN') or coalesce(p_outcome, '') not in ('UPDATED', 'UNKNOWN') then
    raise exception 'product_subscription_plan_change_invalid' using errcode = '22023'; end if;
  update private.eva_product_subscriptions
  set plan_change_status = case p_outcome when 'UPDATED' then 'PROVIDER_UPDATED' else 'PROVIDER_UNKNOWN' end,
      version = version + 1, updated_at = now()
  where id = s.id returning * into s;
  if p_outcome = 'UPDATED' then
    update private.eva_product_subscription_periods set amount_cents = s.pending_amount_cents, updated_at = now()
    where subscription_id = s.id and status = 'PENDING';
  end if;
  perform private.eva_product_subscription_record(s.id, 'plan-change-provider', jsonb_build_object('outcome', p_outcome), p_actor_user_id);
  return private.eva_product_subscription_context(s)
    || jsonb_build_object('pendingPlanCode', s.pending_plan_code, 'planChangeStatus', s.plan_change_status);
end; $$;
revoke all on function public.eva_product_subscription_plan_change_settle(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_plan_change_settle(uuid, uuid, text) to service_role;

-- Mesmo corpo de 20261106153020, com o valor novo da troca de plano.
-- SECURITY DEFINER (justificativa): lê a inbox privada do Asaas e grava o período; sem GRANT.
create or replace function private.eva_product_subscription_apply_event(p_inbox_id uuid, p_subscription_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare i private.eva_finance_asaas_event_inbox; s private.eva_product_subscriptions;
  p private.eva_product_subscription_periods; e jsonb; v_status text; v_due date; v_url text;
  v_gross text; v_new_amount boolean;
begin
  select * into strict i from private.eva_finance_asaas_event_inbox where id = p_inbox_id for update;
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  e := i.normalized_event;
  v_gross := e ->> 'grossAmountCents';
  -- O valor novo só vale depois de o provedor receber a troca.
  v_new_amount := s.plan_change_status in ('PROVIDER_UPDATED', 'PROVIDER_UNKNOWN')
    and v_gross is not distinct from s.pending_amount_cents::text;
  if coalesce(s.route_receiver_empresa_id, s.empresa_id) is distinct from i.empresa_id or s.account_ref is distinct from i.account_ref
    or (e ? 'subscriptionId' and e ->> 'subscriptionId' is distinct from s.provider_subscription_id)
    or (not (e ? 'subscriptionId') and e ->> 'paymentId' is distinct from s.first_payment_id)
    or (e ? 'customerId' and e ->> 'customerId' is distinct from s.provider_customer_id)
    or (e ->> 'externalReference' is not null and e ->> 'externalReference' is distinct from s.external_reference)
    or (v_gross is distinct from s.amount_cents::text and not v_new_amount)
    or coalesce(e ->> 'paymentId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    return 'product_subscription_mismatch';
  end if;
  v_due := case when coalesce(e ->> 'dueDate', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e ->> 'dueDate')::date end;
  v_url := case when coalesce(e ->> 'paymentUrl', '') ~ '^https://(www\.|sandbox\.)?asaas\.com/[^[:space:][:cntrl:]#]*$' then e ->> 'paymentUrl' end;
  select * into p from private.eva_product_subscription_periods
  where account_ref = s.account_ref and provider_payment_id = e ->> 'paymentId' for update;
  if p.id is null then
    if v_due is null then return 'product_subscription_due_date_missing'; end if;
    if exists (select 1 from private.eva_product_subscription_periods where subscription_id = s.id and due_date = v_due) then
      return 'product_subscription_period_conflict'; end if;
    insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, payment_url)
    values (s.id, s.account_ref, e ->> 'paymentId', v_due, v_gross::bigint, v_url) returning * into p;
  elsif p.subscription_id is distinct from s.id or (v_due is not null and v_due is distinct from p.due_date) then
    return 'product_subscription_period_conflict';
  end if;
  -- O cliente nasce sem aviso do Asaas: a renovação só se paga pelo link deste período.
  if v_url is not null and p.payment_url is distinct from v_url then
    update private.eva_product_subscription_periods set payment_url = v_url, updated_at = now() where id = p.id;
  end if;
  v_status := case
    when e ->> 'eventType' like '%CHARGEBACK%' then 'CHARGEBACK'
    when e ->> 'eventType' in ('PAYMENT_REFUNDED', 'PAYMENT_RECEIVED_IN_CASH_UNDONE') then 'REFUNDED'
    when e ->> 'eventType' in ('PAYMENT_DELETED', 'PAYMENT_CANCELLED') then 'CANCELLED'
    when e ->> 'category' = 'RECEIVED' and e ->> 'eventType' = 'PAYMENT_RECEIVED' then 'RECEIVED'
    when e ->> 'paymentStatus' = 'OVERDUE' then 'OVERDUE'
    else null end;
  if v_status is null then return 'product_subscription_observed'; end if;
  -- Estados finais não voltam; atraso atrasado não desfaz pagamento recebido.
  if p.status in ('CANCELLED', 'REFUNDED', 'CHARGEBACK') then
    return case when v_status = p.status then 'product_subscription_duplicate' else 'product_subscription_period_terminal' end;
  end if;
  if v_status = 'OVERDUE' and p.status = 'RECEIVED' then return 'product_subscription_observed'; end if;
  if v_status = p.status then return 'product_subscription_duplicate'; end if;
  if v_status in ('CANCELLED') and p.status = 'RECEIVED' then return 'product_subscription_period_terminal'; end if;
  update private.eva_product_subscription_periods set status = v_status, last_inbox_id = i.id,
    amount_cents = case when v_status = 'RECEIVED' then v_gross::bigint else amount_cents end, updated_at = now()
  where id = p.id;
  perform private.eva_product_subscription_record(s.id, 'period-' || lower(v_status),
    jsonb_build_object('periodId', p.id, 'inboxId', i.id, 'dueDate', p.due_date), null);
  -- O valor novo foi pago: o plano novo vale agora. O sync do worker aplica na loja.
  if v_status = 'RECEIVED' and v_new_amount then
    update private.eva_product_subscriptions set plan_id = pending_plan_id, plan_code = pending_plan_code,
      amount_cents = pending_amount_cents, pending_plan_id = null, pending_plan_code = null,
      pending_amount_cents = null, plan_change_status = 'NONE', version = version + 1, updated_at = now()
    where id = s.id;
    perform private.eva_product_subscription_record(s.id, 'plan-changed',
      jsonb_build_object('from', s.plan_code, 'to', s.pending_plan_code, 'periodId', p.id), null);
  end if;
  return 'product_subscription_recorded';
end; $$;
revoke all on function private.eva_product_subscription_apply_event(uuid, uuid) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261106153010, com a troca de plano agendada e a carência.
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para o navegador. A função checa o
-- papel na loja antes de ler e só lê a loja pedida. GRANT só para authenticated.
create or replace function public.eva_product_checkout_status(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  s private.eva_product_subscriptions;
  v_received private.eva_product_subscription_periods;
  v_open_period private.eva_product_subscription_periods;
  v_subscription jsonb;
  v_plans jsonb;
  v_pending jsonb;
  v_grace date;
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
    v_grace := private.eva_product_subscription_grace_until(s.id);

    v_subscription := jsonb_build_object(
      'subscriptionKey', s.id, 'planCode', s.plan_code, 'amountCents', s.amount_cents,
      'status', s.status, 'cancelStatus', s.cancel_status,
      'desiredPlanCode', s.desired_plan_code, 'appliedPlanCode', s.applied_plan_code,
      'createdAt', s.created_at, 'updatedAt', s.updated_at,
      'lastPaidDueDate', v_received.due_date,
      'pendingPlanCode', s.pending_plan_code,
      'graceUntil', v_grace,
      'inGrace', coalesce(v_grace >= (now() at time zone 'America/Sao_Paulo')::date, false),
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
    'graceDays', private.eva_product_commercial_grace_days(),
    'plans', v_plans,
    'subscription', v_subscription,
    'pendingProviderCancellations', v_pending);
end; $$;
revoke all on function public.eva_product_checkout_status(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_checkout_status(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
