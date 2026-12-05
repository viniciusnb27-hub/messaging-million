-- MobiPedidos, Pix do consumidor: correções da revisão do caminho do dinheiro (06/11/2026).
--
-- Forward-fix de 20261110100010, 20261110100020 e 20261110170400. O que muda:
-- * Estorno: reivindicação desiste depois de 8 tentativas (dead + review); `pending` e `failed` não
--   sobrescrevem `dead`.
-- * REFUND_DENIED sem estorno aberto não trava o pedido pago.
-- * REFUND_CONFIRMED sem estorno pedido por nós: registra o fato e vai para `review` (alerta
--   payment_review no backoffice). Não cancela o pedido sozinho.
-- * Cancelar em `ready` e `out_for_delivery`: só pedido com cobrança nossa; pago pede o estorno.
-- * PAYMENT_CONFIRMED em `review` é already_applied; índice único do pagamento online por pedido.
-- * Filas do worker em rodízio por last_checked_at; CHARGE_CANCELLED grava gateway_cancelled_at em
--   `expired`.
-- * Limite do Free: pedido à espera só conta com cobrança despachada ou em despacho, até o fim da
--   tolerância. A vaga é conferida ao abrir o despacho.
-- * Despacho por cobrança com concessão (dispatch_token, dispatch_locked_until): dois /pix simultâneos
--   não chamam o gateway juntos.
-- * Sandbox não libera pedido real: exige `production` para is_test = false, com a loja em test_mode
--   para usar sandbox. Se ainda assim chegar, vai para `review`.
--
-- O corpo de create_order não muda. Nenhum dado alterado, nenhuma flag ligada.
-- Pré-condição do índice único: no máximo um pagamento online por pedido. Os dados atuais são de teste.
-- SECURITY DEFINER (justificativa): tabelas em pedidos_private, fora da API; search_path vazio e sem
-- GRANT nas funções internas.
-- Rollback: forward-fix. Recriar as funções de 20261110100010, 20261110100020 e 20261110170400;
-- drop index order_payments_online_order_uidx e payment_charges_worker_rotation_idx;
-- drop function mobipedidos_pix_charge_dispatch_release e mobipedidos_pix_assert_plan_room. As colunas
-- novas podem ficar.
-- padrao-eva: nome-livre schema pedidos segue o nome mobipedidos_* do porte e do contrato das frentes
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Colunas e índices.
-- ---------------------------------------------------------------------------
alter table pedidos_private.payment_charges
  add column if not exists last_checked_at timestamptz,
  add column if not exists external_refund_at timestamptz,
  add column if not exists dispatch_token uuid,
  add column if not exists dispatch_locked_until timestamptz;

create index if not exists payment_charges_worker_rotation_idx
  on pedidos_private.payment_charges (last_checked_at asc nulls first)
  where provider_charge_id is not null and status in ('expired', 'pending', 'refund_pending');

create unique index if not exists order_payments_online_order_uidx
  on pedidos.order_payments (order_id)
  where method = 'online';

-- ---------------------------------------------------------------------------
-- 2. Prontidão: sandbox só em loja de teste, porque só ela gera pedido is_test.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_online_pix_ready(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(private.eva_patient_plan_flag(null::uuid, 'eva.mobipedidos_consumer_pix'), false)
    and exists (
      select 1
      from pedidos_private.store_payment_settings s
      join pedidos_private.store_payment_accounts a
        on a.restaurant_id = s.restaurant_id
       and a.gateway = s.gateway
       and a.environment = s.environment
      join private.eva_billing_providers p on p.code = a.gateway and p.enabled
      left join pedidos.store_settings ss on ss.restaurant_id = s.restaurant_id
      where s.restaurant_id = p_restaurant_id
        and s.pix_enabled
        and a.status = 'active'
        and a.api_key_set_at is not null
        and a.webhook_token_sha256 is not null
        and (s.environment = 'production'
          or pedidos_private.mobipedidos_config_flag(ss.config, 'test_mode', false))
    );
$$;

-- ---------------------------------------------------------------------------
-- 3. Limite do Free.
-- ---------------------------------------------------------------------------
-- Pedido à espera não conta só por existir: o checkout é anônimo e prenderia a loja. Conta com
-- cobrança despachada ou em despacho, até o mesmo instante em que o pagamento ainda libera.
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
    and (o.status <> 'awaiting_payment' or (
      now() <= o.payment_expires_at + pedidos_private.mobipedidos_pix_grace()
      and exists (
        select 1 from pedidos_private.payment_charges c
        where c.order_id = o.id
          and (c.provider_charge_id is not null or c.dispatch_locked_until > now())
      )
    ))
    and (o.status <> 'cancelled'
      or exists (select 1 from pedidos_private.order_billable_events b where b.order_id = o.id));
$$;

-- Como o pedido à espera ainda não reservou nada, a vaga é conferida aqui, com a trava do gatilho.
create or replace function pedidos_private.mobipedidos_pix_assert_plan_room(p_restaurant_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_limit_text text;
begin
  select e.limits ->> 'orders_per_month' into v_limit_text
  from pedidos.entitlement_cache e
  where e.restaurant_id = p_restaurant_id and e.product_code = 'MOBIPEDIDOS';
  if v_limit_text is null then
    return;
  end if;
  if v_limit_text !~ '^[0-9]{1,9}$' then
    raise exception 'MP-ORDER-402-PLAN_LIMIT' using errcode = 'P0001';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-plan-limit:' || p_restaurant_id::text, 0));
  if pedidos_private.mobipedidos_month_orders_used(p_restaurant_id) >= v_limit_text::bigint then
    raise exception 'MP-ORDER-402-PLAN_LIMIT' using errcode = 'P0001';
  end if;
end;
$$;
revoke all on function pedidos_private.mobipedidos_pix_assert_plan_room(uuid) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. Abertura da cobrança e concessão do despacho.
-- ---------------------------------------------------------------------------
-- A concessão vale mais que a soma dos timeouts do cliente do gateway (até 5 chamadas de 15 s).
create or replace function pedidos.mobipedidos_pix_charge_open(p_tracking_token text, p_route jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_token_order pedidos.orders%rowtype := pedidos_private.mobipedidos_order_by_token(p_tracking_token);
  v_order pedidos.orders%rowtype;
  v_charge pedidos_private.payment_charges%rowtype;
  v_account pedidos_private.store_payment_accounts%rowtype;
  v_settings pedidos_private.store_payment_settings%rowtype;
  v_answer jsonb;
begin
  select o.* into v_order from pedidos.orders o where o.id = v_token_order.id for update;
  if v_order.payment_method <> 'online' then
    raise exception 'MP-PAY-409-NOT_ONLINE' using errcode = 'P0001';
  end if;

  select c.* into v_charge from pedidos_private.payment_charges c where c.order_id = v_order.id for update;
  if found and v_charge.provider_charge_id is not null then
    return jsonb_build_object(
      'charge_id', v_charge.id,
      'amount_cents', v_charge.amount_cents,
      'status', v_charge.status,
      'gateway', v_charge.gateway,
      'environment', v_charge.environment,
      'frozen', true,
      'external_reference', 'mobipedidos:' || v_charge.restaurant_id || ':' || v_charge.id
    );
  end if;

  if v_order.status <> 'awaiting_payment' or v_order.payment_expires_at <= now() then
    raise exception 'MP-PAY-409-EXPIRED' using errcode = 'P0001';
  end if;

  if v_charge.id is null then
    if not pedidos_private.mobipedidos_online_pix_ready(v_order.restaurant_id) then
      raise exception 'MP-PAY-422-PIX_UNAVAILABLE' using errcode = 'P0001';
    end if;

    -- A edge decide; o banco confere. Conta de outra loja, de outro gateway ou parada não passa.
    select s.* into v_settings
    from pedidos_private.store_payment_settings s where s.restaurant_id = v_order.restaurant_id;
    if jsonb_typeof(p_route) is distinct from 'object'
      or p_route ->> 'kind' is distinct from 'billing_account'
      or not pedidos_private.mobipedidos_is_uuid(p_route ->> 'billingAccountId')
      or p_route ->> 'receiverEmpresaId' is distinct from v_order.restaurant_id::text then
      raise exception 'MP-PAY-409-ROUTE' using errcode = 'P0001';
    end if;
    select a.* into v_account
    from pedidos_private.store_payment_accounts a
    where a.id = (p_route ->> 'billingAccountId')::uuid
      and a.restaurant_id = v_order.restaurant_id
      and a.status = 'active'
      and a.gateway = v_settings.gateway
      and a.environment = v_settings.environment
      and a.gateway = p_route ->> 'gateway'
      and a.environment = p_route ->> 'environment'
      and a.account_ref = p_route ->> 'accountRef';
    if not found then
      raise exception 'MP-PAY-409-ROUTE' using errcode = 'P0001';
    end if;

    insert into pedidos_private.payment_charges (
      tenant_id, restaurant_id, order_id, account_id, gateway, environment, route, amount_cents
    ) values (
      v_order.tenant_id, v_order.restaurant_id, v_order.id, v_account.id, v_account.gateway,
      v_account.environment, p_route, v_order.total_cents
    )
    returning * into v_charge;
  end if;

  -- Pedido real nunca é cobrado em sandbox, mesmo que a loja tenha mudado depois do checkout.
  if v_charge.environment <> 'production' and not v_order.is_test then
    raise exception 'MP-PAY-422-PIX_UNAVAILABLE' using errcode = 'P0001';
  end if;

  v_answer := jsonb_build_object(
    'charge_id', v_charge.id,
    'amount_cents', v_charge.amount_cents,
    'status', v_charge.status,
    'gateway', v_charge.gateway,
    'environment', v_charge.environment,
    'frozen', false,
    'external_reference', 'mobipedidos:' || v_charge.restaurant_id || ':' || v_charge.id
  );

  -- Outra chamada está no gateway: esta só devolve o status.
  if v_charge.dispatch_locked_until > now() then
    return v_answer || jsonb_build_object('dispatching', true);
  end if;

  if not v_order.is_test then
    perform pedidos_private.mobipedidos_pix_assert_plan_room(v_order.restaurant_id);
  end if;

  update pedidos_private.payment_charges
  set dispatch_token = gen_random_uuid(), dispatch_locked_until = now() + interval '90 seconds',
      updated_at = now()
  where id = v_charge.id
  returning * into v_charge;

  return v_answer || jsonb_build_object('dispatching', false, 'dispatch_token', v_charge.dispatch_token);
end;
$$;

-- Falha no gateway devolve a concessão, para o consumidor poder tentar de novo sem esperar.
create or replace function pedidos.mobipedidos_pix_charge_dispatch_release(p_charge_id uuid, p_dispatch_token uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update pedidos_private.payment_charges
  set dispatch_token = null, dispatch_locked_until = null, updated_at = now()
  where id = p_charge_id and dispatch_token = p_dispatch_token and provider_charge_id is null;
end;
$$;
revoke all on function pedidos.mobipedidos_pix_charge_dispatch_release(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_pix_charge_dispatch_release(uuid, uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 5. Webhook.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_payment_event_apply(p_account_id uuid, p_event jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_event_id uuid;
  v_type text := p_event ->> 'event_type';
  v_provider_charge text := p_event ->> 'provider_charge_id';
  v_amount bigint;
  v_charge_id uuid;
  v_order_id uuid;
  v_charge pedidos_private.payment_charges%rowtype;
  v_order pedidos.orders%rowtype;
  v_outcome text;
begin
  if jsonb_typeof(p_event) is distinct from 'object'
    or v_type is null
    or v_type not in ('PAYMENT_CONFIRMED', 'REFUND_CONFIRMED', 'REFUND_DENIED', 'CHARGEBACK',
                      'CHARGEBACK_REVERSED', 'CHARGE_CANCELLED', 'OBSERVE')
    or coalesce(p_event ->> 'provider_event_id', '') = ''
    or (p_event ->> 'amount_cents' is not null and p_event ->> 'amount_cents' !~ '^[0-9]{1,15}$') then
    raise exception 'MP-PAY-400-EVENT' using errcode = 'P0001';
  end if;
  v_amount := (p_event ->> 'amount_cents')::bigint;

  insert into pedidos_private.payment_webhook_events (
    account_id, provider_event_id, event_type, provider_charge_id, payload_sha256
  ) values (
    p_account_id, p_event ->> 'provider_event_id', v_type, v_provider_charge, p_event ->> 'payload_sha256'
  )
  on conflict (account_id, provider_event_id) do nothing
  returning id into v_event_id;
  if v_event_id is null then
    return jsonb_build_object('duplicate', true);
  end if;

  -- Só cobrança desta conta: evento de uma loja nunca alcança a cobrança de outra.
  select c.id, c.order_id into v_charge_id, v_order_id
  from pedidos_private.payment_charges c
  where c.account_id = p_account_id and c.provider_charge_id = v_provider_charge;
  if v_charge_id is null then
    update pedidos_private.payment_webhook_events
    set outcome = 'unknown_charge', processed_at = now() where id = v_event_id;
    return jsonb_build_object('duplicate', false, 'outcome', 'unknown_charge');
  end if;

  select o.* into v_order from pedidos.orders o where o.id = v_order_id for update;
  select c.* into v_charge from pedidos_private.payment_charges c where c.id = v_charge_id for update;

  if v_type = 'PAYMENT_CONFIRMED' then
    -- `review` espera uma pessoa: novo evento não libera nem grava outro pagamento.
    if v_charge.status in ('paid', 'late_paid', 'refund_pending', 'refunded', 'review') then
      v_outcome := 'already_applied';
    elsif v_amount is distinct from v_charge.amount_cents then
      -- Valor diferente do pedido: não libera nada. Uma pessoa confere.
      update pedidos_private.payment_charges set status = 'review', updated_at = now() where id = v_charge.id;
      v_outcome := 'amount_mismatch';
    elsif v_charge.environment <> 'production' and not v_order.is_test then
      -- Dinheiro de mentira em pedido real: não libera e não estorna. Uma pessoa confere.
      update pedidos_private.payment_charges set status = 'review', updated_at = now() where id = v_charge.id;
      v_outcome := 'sandbox_on_real_order';
    elsif v_order.status = 'awaiting_payment'
      and now() <= v_order.payment_expires_at + pedidos_private.mobipedidos_pix_grace() then
      update pedidos_private.payment_charges
      set status = 'paid', paid_at = now(), updated_at = now()
      where id = v_charge.id
      returning * into v_charge;
      perform pedidos_private.mobipedidos_record_online_payment(v_charge);
      perform pedidos_private.mobipedidos_apply_order_transition(
        v_order.id, 'payment_confirmed', null, null, null, p_event ->> 'provider_event_id', 'payment_webhook'
      );
      v_outcome := 'released';
    else
      -- Pagou depois do prazo: o pedido não vai à fila e o dinheiro volta.
      if v_order.status = 'awaiting_payment' then
        perform pedidos_private.mobipedidos_apply_order_transition(
          v_order.id, 'payment_expired', null, null, 'payment_expired', p_event ->> 'provider_event_id', 'payment_webhook'
        );
      end if;
      update pedidos_private.payment_charges
      set status = 'late_paid', paid_at = now(), updated_at = now()
      where id = v_charge.id
      returning * into v_charge;
      perform pedidos_private.mobipedidos_record_online_payment(v_charge);
      update pedidos.orders set payment_status = 'paid' where id = v_order.id;
      perform pedidos_private.mobipedidos_request_refund(v_charge.id, 'late_payment');
      v_outcome := 'late_refund';
    end if;
  elsif v_type = 'REFUND_CONFIRMED' then
    if v_charge.status = 'refunded' or v_charge.external_refund_at is not null then
      v_outcome := 'already_applied';
    elsif v_charge.status in ('paid', 'late_paid', 'refund_pending', 'review') then
      perform pedidos_private.mobipedidos_finish_refund(v_charge, null);
      if exists (select 1 from pedidos_private.payment_refunds r where r.charge_id = v_charge.id) then
        v_outcome := 'refunded';
      else
        -- Devolvido fora daqui (painel do gateway): o dinheiro voltou, mas o pedido segue. Não cancela
        -- sozinho: `review` vira o alerta payment_review no backoffice e uma pessoa decide.
        update pedidos_private.payment_charges
        set status = 'review', external_refund_at = now(), updated_at = now()
        where id = v_charge.id;
        v_outcome := 'external_refund';
      end if;
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type = 'REFUND_DENIED' then
    update pedidos_private.payment_refunds
    set status = 'dead', last_error_code = 'refund_denied', updated_at = now()
    where charge_id = v_charge.id and status <> 'succeeded';
    if found then
      update pedidos_private.payment_charges set status = 'review', updated_at = now()
      where id = v_charge.id and status <> 'refunded';
      v_outcome := 'refund_denied';
    else
      -- Sem estorno aberto por nós não há o que travar: o pedido pago segue e pode ser cancelado.
      v_outcome := 'refund_denied_no_refund';
    end if;
  elsif v_type = 'CHARGEBACK' then
    -- A loja é avisada; o pedido não muda sozinho, porque a contestação ainda pode cair.
    update pedidos_private.payment_charges set dispute_status = 'open', updated_at = now() where id = v_charge.id;
    perform pedidos_private.mobipedidos_enqueue(
      v_charge.tenant_id, v_charge.restaurant_id, 'mobipedidos.payment.chargeback.v1', v_charge.order_id,
      jsonb_build_object(
        'tenant_id', v_charge.tenant_id,
        'restaurant_id', v_charge.restaurant_id,
        'order_id', v_charge.order_id,
        'amount_cents', v_charge.amount_cents,
        'event_version', 1
      )
    );
    v_outcome := 'chargeback_open';
  elsif v_type = 'CHARGEBACK_REVERSED' then
    update pedidos_private.payment_charges set dispute_status = 'won', updated_at = now() where id = v_charge.id;
    v_outcome := 'chargeback_won';
  elsif v_type = 'CHARGE_CANCELLED' then
    -- `expired` continua expirada, mas sai da fila de cancelar: o gateway já cancelou.
    update pedidos_private.payment_charges
    set status = case when status = 'expired' then status else 'cancelled' end,
        gateway_cancelled_at = coalesce(gateway_cancelled_at, now()), updated_at = now()
    where id = v_charge.id and status in ('creating', 'pending', 'expired');
    v_outcome := 'cancelled';
  else
    v_outcome := 'observed';
  end if;

  update pedidos_private.payment_webhook_events
  set charge_id = v_charge.id, outcome = v_outcome, processed_at = now()
  where id = v_event_id;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, action, entity_type, entity_id, after_data, request_id
  ) values (
    v_charge.tenant_id, v_charge.restaurant_id, 'payment.event.' || lower(v_type), 'order', v_charge.order_id,
    jsonb_build_object('outcome', v_outcome, 'gateway', v_charge.gateway),
    left(p_event ->> 'provider_event_id', 200)
  );

  return jsonb_build_object('duplicate', false, 'outcome', v_outcome);
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Worker.
-- ---------------------------------------------------------------------------
-- Trabalho do worker. Estorno sem tentativas sobrando vai para uma pessoa. Cancelar e conferir andam
-- em rodízio: item que falha ou segue igual volta para o fim da fila e não prende os outros.
create or replace function pedidos.mobipedidos_pix_worker_queue(p_limit integer default 50)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
  v_refunds jsonb;
  v_cancels jsonb;
  v_reconcile jsonb;
  v_cancel_ids uuid[];
  v_reconcile_ids uuid[];
  v_exhausted record;
begin
  -- Ordem de trava da casa: pedido, cobrança, estorno.
  for v_exhausted in
    select r.id, r.order_id, r.charge_id
    from pedidos_private.payment_refunds r
    where r.attempts >= 8
      and ((r.status in ('requested', 'failed') and r.next_attempt_at <= now())
        or (r.status = 'processing' and r.updated_at < now() - interval '15 minutes'))
    order by r.next_attempt_at
    limit v_limit
  loop
    perform 1 from pedidos.orders o where o.id = v_exhausted.order_id for update;
    perform 1 from pedidos_private.payment_charges c where c.id = v_exhausted.charge_id for update;
    update pedidos_private.payment_refunds r
    set status = 'dead', last_error_code = coalesce(r.last_error_code, 'attempts_exhausted'), updated_at = now()
    where r.id = v_exhausted.id
      and ((r.status in ('requested', 'failed'))
        or (r.status = 'processing' and r.updated_at < now() - interval '15 minutes'));
    if found then
      update pedidos_private.payment_charges
      set status = 'review', updated_at = now()
      where id = v_exhausted.charge_id and status <> 'refunded';
    end if;
  end loop;

  with due as (
    select r.id
    from pedidos_private.payment_refunds r
    where r.attempts < 8
      and ((r.status in ('requested', 'failed') and r.next_attempt_at <= now())
        or (r.status = 'processing' and r.updated_at < now() - interval '15 minutes'))
    order by r.next_attempt_at
    limit v_limit
    for update of r skip locked
  ), claimed as (
    update pedidos_private.payment_refunds r
    set status = 'processing', attempts = r.attempts + 1, updated_at = now()
    from due
    where r.id = due.id
    returning r.id, r.charge_id, r.amount_cents, r.attempts
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'refund_id', cl.id, 'charge_id', cl.charge_id, 'amount_cents', cl.amount_cents,
    'attempts', cl.attempts, 'provider_charge_id', c.provider_charge_id,
    'account_id', c.account_id
  )), '[]'::jsonb) into v_refunds
  from claimed cl
  join pedidos_private.payment_charges c on c.id = cl.charge_id;

  select
    coalesce(jsonb_agg(jsonb_build_object(
      'charge_id', c.id, 'provider_charge_id', c.provider_charge_id, 'account_id', c.account_id)), '[]'::jsonb),
    coalesce(array_agg(c.id), '{}'::uuid[])
  into v_cancels, v_cancel_ids
  from (
    select x.id, x.provider_charge_id, x.account_id
    from pedidos_private.payment_charges x
    where x.status = 'expired' and x.provider_charge_id is not null and x.gateway_cancelled_at is null
    order by x.last_checked_at asc nulls first, x.updated_at
    limit v_limit
    for update of x skip locked
  ) c;

  select
    coalesce(jsonb_agg(jsonb_build_object(
      'charge_id', c.id, 'provider_charge_id', c.provider_charge_id, 'account_id', c.account_id,
      'amount_cents', c.amount_cents)), '[]'::jsonb),
    coalesce(array_agg(c.id), '{}'::uuid[])
  into v_reconcile, v_reconcile_ids
  from (
    select x.id, x.provider_charge_id, x.account_id, x.amount_cents
    from pedidos_private.payment_charges x
    where x.provider_charge_id is not null
      and x.created_at < now() - interval '2 minutes'
      and x.created_at > now() - interval '7 days'
      and (x.status in ('pending', 'refund_pending')
        or (x.status = 'expired' and x.gateway_cancelled_at is null))
    order by x.last_checked_at asc nulls first, x.updated_at
    limit v_limit
    for update of x skip locked
  ) c;

  update pedidos_private.payment_charges
  set last_checked_at = now()
  where id = any (v_cancel_ids || v_reconcile_ids);

  return jsonb_build_object('refunds', v_refunds, 'cancels', v_cancels, 'reconcile', v_reconcile);
end;
$$;

-- p_outcome: completed (gateway devolveu), pending (aguarda webhook) ou failed.
create or replace function pedidos.mobipedidos_pix_refund_record(
  p_refund_id uuid,
  p_outcome text,
  p_provider_refund_id text default null,
  p_error_code text default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_refund pedidos_private.payment_refunds%rowtype;
  v_charge pedidos_private.payment_charges%rowtype;
begin
  if p_outcome not in ('completed', 'pending', 'failed') then
    raise exception 'MP-PAY-400-EVENT' using errcode = 'P0001';
  end if;
  select r.* into v_refund from pedidos_private.payment_refunds r where r.id = p_refund_id;
  if not found then
    raise exception 'MP-PAY-404-REFUND' using errcode = 'P0001';
  end if;
  perform 1 from pedidos.orders o where o.id = v_refund.order_id for update;
  select c.* into v_charge from pedidos_private.payment_charges c where c.id = v_refund.charge_id for update;
  select r.* into v_refund from pedidos_private.payment_refunds r where r.id = p_refund_id for update;

  if v_refund.status = 'succeeded' then
    return jsonb_build_object('status', 'succeeded');
  end if;

  -- Negado ou esgotado é com uma pessoa: resposta atrasada do worker não reabre o estorno.
  if v_refund.status = 'dead' and p_outcome <> 'completed' then
    return jsonb_build_object('status', 'dead');
  end if;

  if p_outcome = 'completed' then
    perform pedidos_private.mobipedidos_finish_refund(v_charge, p_provider_refund_id);
    return jsonb_build_object('status', 'succeeded');
  elsif p_outcome = 'pending' then
    update pedidos_private.payment_refunds
    set status = 'processing', provider_refund_id = coalesce(p_provider_refund_id, provider_refund_id),
        last_error_code = null, updated_at = now()
    where id = v_refund.id;
    return jsonb_build_object('status', 'processing');
  end if;

  -- Falhou: tenta de novo com espera crescente; depois de 8 vezes uma pessoa assume.
  if v_refund.attempts >= 8 then
    update pedidos_private.payment_refunds
    set status = 'dead', last_error_code = left(p_error_code, 80), updated_at = now()
    where id = v_refund.id;
    update pedidos_private.payment_charges set status = 'review', updated_at = now() where id = v_charge.id;
    return jsonb_build_object('status', 'dead');
  end if;
  update pedidos_private.payment_refunds
  set status = 'failed', last_error_code = left(p_error_code, 80),
      next_attempt_at = now() + make_interval(mins => power(2, least(v_refund.attempts, 8))::integer),
      updated_at = now()
  where id = v_refund.id;
  return jsonb_build_object('status', 'failed');
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Order Core: cancelar depois de pronto, só com cobrança nossa.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_apply_order_transition(
  p_order_id uuid,
  p_command text,
  p_actor uuid,
  p_role pedidos.membership_role,
  p_reason_code text,
  p_request_id text,
  p_source text
) returns pedidos.orders
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_from pedidos.order_status;
  v_from_version integer;
  v_target pedidos.order_status;
  v_stage pedidos.ticket_stage;
  v_positive_id uuid;
  v_reversal_reason text;
  v_paid_charge_id uuid;
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not found then
    raise exception 'MP-ORDER-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  v_from := v_order.status;
  v_from_version := v_order.version;
  v_target := case
    when p_command = 'payment_confirmed' and v_from = 'awaiting_payment' then 'new'
    when p_command = 'payment_expired' and v_from = 'awaiting_payment' then 'cancelled'
    when p_command = 'confirm' and v_from = 'new' then 'confirmed'
    when p_command = 'start_preparing' and v_from = 'confirmed' then 'preparing'
    when p_command = 'mark_ready' and v_from = 'preparing' then 'ready'
    when p_command = 'recall' and v_from = 'ready' then 'preparing'
    when p_command = 'dispatch' and v_from = 'ready' and v_order.order_type = 'delivery' then 'out_for_delivery'
    when p_command = 'complete' and v_from = 'ready' and v_order.order_type in ('pickup', 'dine_in') then 'completed'
    when p_command = 'complete' and v_from = 'out_for_delivery' and v_order.order_type = 'delivery' then 'completed'
    when p_command = 'cancel' and v_from in ('new', 'confirmed', 'preparing') then 'cancelled'
    -- Depois de pronto só o pedido com cobrança nossa cancela: é o que tem para onde devolver.
    when p_command = 'cancel' and v_from in ('ready', 'out_for_delivery')
      and v_order.payment_status in ('paid', 'refunded')
      and exists (select 1 from pedidos_private.payment_charges c where c.order_id = v_order.id) then 'cancelled'
  end::pedidos.order_status;

  -- Pago online: cancelar pede o estorno na mesma transação. Pago por outro caminho (PDV,
  -- maquininha) continua barrado: não há para onde devolver o dinheiro por aqui.
  if p_command = 'cancel' and v_target is not null and v_order.payment_status = 'paid' then
    select c.id into v_paid_charge_id
    from pedidos_private.payment_charges c
    where c.order_id = v_order.id and c.status = 'paid'
    for update;
    if v_paid_charge_id is null then
      raise exception 'MP-ORDER-409-PAID' using errcode = 'P0001';
    end if;
  end if;
  if v_target is null then
    raise exception 'MP-ORDER-409-INVALID_TRANSITION' using errcode = 'P0001';
  end if;

  update pedidos.orders
  set status = v_target,
      version = version + 1,
      payment_status = case p_command
        when 'payment_confirmed' then 'paid'::pedidos.payment_status
        when 'payment_expired' then 'failed'::pedidos.payment_status
        else payment_status
      end
  where id = v_order.id
  returning * into v_order;

  if p_command = 'payment_confirmed' then
    insert into pedidos.kitchen_tickets (tenant_id, restaurant_id, order_id, stage)
    values (v_order.tenant_id, v_order.restaurant_id, v_order.id, 'new');
  end if;
  if v_paid_charge_id is not null then
    perform pedidos_private.mobipedidos_request_refund(v_paid_charge_id, 'order_cancelled');
  end if;

  v_stage := case v_target
    when 'preparing' then 'preparing'
    when 'ready' then 'ready'
    when 'out_for_delivery' then 'completed'
    when 'completed' then 'completed'
    when 'cancelled' then 'cancelled'
  end::pedidos.ticket_stage;
  if v_stage is not null then
    update pedidos.kitchen_tickets
    set stage = v_stage, version = version + 1
    where order_id = v_order.id and stage is distinct from v_stage;
  end if;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, reason_code, metadata
  ) values (
    v_order.tenant_id, v_order.restaurant_id, v_order.id, v_from, v_target, p_actor, p_reason_code,
    jsonb_build_object('source', p_source, 'command', p_command, 'version', v_order.version, 'test', v_order.is_test)
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id,
    before_data, after_data, request_id
  ) values (
    v_order.tenant_id, v_order.restaurant_id, p_actor, 'order.transition.' || p_command, 'order', v_order.id,
    jsonb_build_object('status', v_from, 'version', v_from_version),
    jsonb_build_object('status', v_target, 'version', v_order.version, 'reason_code', p_reason_code,
                       'role', p_role, 'source', p_source),
    p_request_id
  );

  -- Para quem consome eventos o pedido online nasce aqui; o que expirou nunca existiu.
  if p_command = 'payment_confirmed' then
    perform pedidos_private.mobipedidos_enqueue(
      v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.created.v1', v_order.id,
      jsonb_build_object(
        'tenant_id', v_order.tenant_id,
        'restaurant_id', v_order.restaurant_id,
        'order_id', v_order.id,
        'order_number', v_order.order_number,
        'status', v_order.status,
        'version', v_order.version,
        'order_type', v_order.order_type,
        'total_cents', v_order.total_cents,
        'test', v_order.is_test,
        'event_version', 1
      )
    );
  elsif p_command <> 'payment_expired' then
  perform pedidos_private.mobipedidos_enqueue(
    v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.' || v_target::text || '.v1', v_order.id,
    jsonb_build_object(
      'tenant_id', v_order.tenant_id,
      'restaurant_id', v_order.restaurant_id,
      'order_id', v_order.id,
      'order_number', v_order.order_number,
      'from_status', v_from,
      'status', v_target,
      'version', v_order.version,
      'order_type', v_order.order_type,
      'reason_code', p_reason_code,
      'test', v_order.is_test,
      'event_version', 1
    )
  );
  end if;

  -- Billing meter: not_billable -> billable -> reversed. Test orders never bill.
  if v_target = 'confirmed' and not v_order.is_test
    and not exists (select 1 from pedidos_private.order_billable_events b where b.order_id = v_order.id) then
    v_positive_id := pedidos_private.mobipedidos_enqueue(
      v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.billable.v1', v_order.id,
      jsonb_build_object(
        'tenant_id', v_order.tenant_id,
        'restaurant_id', v_order.restaurant_id,
        'order_id', v_order.id,
        'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1',
        'quantity', 1,
        'channel', coalesce(to_jsonb(v_order) ->> 'channel', 'own_site'),
        'order_total_cents', v_order.total_cents,
        'confirmation_reason', 'merchant_confirmed',
        'test', false,
        'event_version', 1
      )
    );
    insert into pedidos_private.order_billable_events (order_id, state, positive_event_id)
    values (v_order.id, 'billable', v_positive_id);
  elsif v_target = 'cancelled' then
    select b.positive_event_id into v_positive_id
    from pedidos_private.order_billable_events b
    where b.order_id = v_order.id and b.state = 'billable'
    for update;
    if found then
      v_reversal_reason := case
        when p_reason_code in ('cancelled_within_window', 'merchant_unavailable', 'fraud_confirmed', 'governed_credit')
          then p_reason_code
        else 'merchant_unavailable'
      end;
      perform pedidos_private.mobipedidos_enqueue(
        v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.order.billable_reversed.v1', v_order.id,
        jsonb_build_object(
          'tenant_id', v_order.tenant_id,
          'restaurant_id', v_order.restaurant_id,
          'order_id', v_order.id,
          'positive_event_id', v_positive_id,
          'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1',
          'quantity', -1,
          'reason', v_reversal_reason,
          'event_version', 1
        )
      );
      update pedidos_private.order_billable_events
      set state = 'reversed', updated_at = now()
      where order_id = v_order.id;
    end if;
  end if;

  return v_order;
end;
$$;


-- Mesmos GRANTs de antes.
revoke all on function pedidos_private.mobipedidos_online_pix_ready(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_month_orders_used(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_apply_order_transition(uuid, text, uuid, pedidos.membership_role, text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_charge_open(text, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_payment_event_apply(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_worker_queue(integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_refund_record(uuid, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_pix_charge_open(text, jsonb) to service_role;
grant execute on function pedidos.mobipedidos_payment_event_apply(uuid, jsonb) to service_role;
grant execute on function pedidos.mobipedidos_pix_worker_queue(integer) to service_role;
grant execute on function pedidos.mobipedidos_pix_refund_record(uuid, text, text, text) to service_role;

commit;
