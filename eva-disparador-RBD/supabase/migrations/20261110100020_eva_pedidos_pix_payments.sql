-- MobiPedidos, Pix do consumidor (3/4): cobrança, webhook, expiração, estorno e conciliação.
--
-- Caminho do pedido: create_order faz o commit; só depois a edge fala com o gateway.
--   pix_context      entrega à edge o valor do banco e o retrato para charge-routing.ts
--   pix_charge_open  confere a rota de novo no banco e grava a cobrança antes do despacho
--   pix_charge_secret chave da conta da rota; cobrança despachada lê mesmo com a conta suspensa
--   pix_charge_record grava o que o gateway devolveu e recusa valor diferente do pedido
-- Webhook: payment_webhook_account confere o token (sha256) e payment_event_apply aplica uma vez.
-- Worker: pix_expire_due, pix_worker_queue, pix_refund_record, pix_charge_gateway_cancelled.
--
-- Todas `pedidos.*` daqui são só service_role, exceto mobipedidos_order_payment_summary (membro
-- da loja). O consumidor se identifica pelo token de rastreio; nenhuma aceita id de loja vindo dele.
-- Ordem de trava em todas: pedido, depois cobrança.
-- O CPF do consumidor vai direto da edge ao gateway e não entra em nenhuma tabela.
--
-- SECURITY DEFINER (justificativa): tabelas em pedidos_private, fora da API; search_path vazio.
-- Rollback: forward-fix (flag desligada; cobrança aberta segue até o fim pelo worker).
-- padrao-eva: nome-livre schema pedidos segue o nome mobipedidos_* do porte e do contrato das frentes
-- Não aplicar em produção sem o dono.
begin;

-- 20261110100010 cria as tabelas; este arquivo depende dele.
-- Tolerância entre o prazo mostrado ao consumidor e o fim real: webhook atrasado não vira estorno.
create or replace function pedidos_private.mobipedidos_pix_grace()
returns interval
language sql immutable set search_path = ''
as $$
  select interval '2 minutes';
$$;
revoke all on function pedidos_private.mobipedidos_pix_grace() from public, anon, authenticated, service_role;

-- Fato do pagamento: uma linha paga por pedido, com a referência do gateway.
create or replace function pedidos_private.mobipedidos_record_online_payment(p_charge pedidos_private.payment_charges)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  insert into pedidos.order_payments (
    tenant_id, restaurant_id, order_id, method, status, amount_cents, provider_reference, source
  ) values (
    p_charge.tenant_id, p_charge.restaurant_id, p_charge.order_id, 'online', 'paid',
    p_charge.amount_cents, p_charge.provider_charge_id, 'storefront'
  );
end;
$$;
revoke all on function pedidos_private.mobipedidos_record_online_payment(pedidos_private.payment_charges) from public, anon, authenticated, service_role;

-- Fecha o estorno: cobrança, pedido e fato do pagamento passam a refunded.
create or replace function pedidos_private.mobipedidos_finish_refund(
  p_charge pedidos_private.payment_charges,
  p_provider_refund_id text
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update pedidos_private.payment_refunds
  set status = 'succeeded', updated_at = now(),
      provider_refund_id = coalesce(p_provider_refund_id, provider_refund_id),
      last_error_code = null
  where charge_id = p_charge.id;
  update pedidos_private.payment_charges
  set status = 'refunded', updated_at = now()
  where id = p_charge.id;
  update pedidos.orders set payment_status = 'refunded' where id = p_charge.order_id;
  update pedidos.order_payments
  set status = 'refunded', updated_at = now()
  where order_id = p_charge.order_id and method = 'online' and status = 'paid';
  perform pedidos_private.mobipedidos_enqueue(
    p_charge.tenant_id, p_charge.restaurant_id, 'mobipedidos.payment.refunded.v1', p_charge.order_id,
    jsonb_build_object(
      'tenant_id', p_charge.tenant_id,
      'restaurant_id', p_charge.restaurant_id,
      'order_id', p_charge.order_id,
      'amount_cents', p_charge.amount_cents,
      'event_version', 1
    )
  );
end;
$$;
revoke all on function pedidos_private.mobipedidos_finish_refund(pedidos_private.payment_charges, text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 1. Consumidor (pela edge).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_payment_options(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_ttl integer;
begin
  select r.* into v_restaurant
  from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.slug = p_slug and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  select s.pix_ttl_minutes into v_ttl
  from pedidos_private.store_payment_settings s where s.restaurant_id = v_restaurant.id;
  return jsonb_build_object(
    'online_pix', pedidos_private.mobipedidos_online_pix_ready(v_restaurant.id),
    'pix_ttl_minutes', v_ttl
  );
end;
$$;

create or replace function pedidos_private.mobipedidos_order_by_token(p_tracking_token text)
returns pedidos.orders
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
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
  return v_order;
end;
$$;
revoke all on function pedidos_private.mobipedidos_order_by_token(text) from public, anon, authenticated, service_role;

-- Valor sempre do pedido gravado. O retrato tem a forma de ChargeRouteSnapshot, com a loja no papel
-- de empresa, sem regra e sem conta padrão: sem conta ativa da loja a rota é recusada.
create or replace function pedidos.mobipedidos_pix_context(p_tracking_token text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype := pedidos_private.mobipedidos_order_by_token(p_tracking_token);
  v_settings pedidos_private.store_payment_settings%rowtype;
begin
  if v_order.payment_method <> 'online' then
    raise exception 'MP-PAY-409-NOT_ONLINE' using errcode = 'P0001';
  end if;
  select s.* into v_settings
  from pedidos_private.store_payment_settings s where s.restaurant_id = v_order.restaurant_id;
  return jsonb_build_object(
    'order_id', v_order.id,
    'restaurant_id', v_order.restaurant_id,
    'order_number', v_order.order_number,
    'customer_name', v_order.customer_display_name,
    'order_status', v_order.status,
    'amount_cents', v_order.total_cents,
    'expires_at', v_order.payment_expires_at,
    'environment', v_settings.environment,
    'route_inputs', jsonb_build_object(
      'flagEnabled', coalesce(private.eva_patient_plan_flag(null::uuid, 'eva.mobipedidos_consumer_pix'), false),
      'rule', null,
      'accounts', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', a.id, 'empresaId', a.restaurant_id, 'gateway', a.gateway,
          'environment', a.environment, 'status', a.status, 'accountRef', a.account_ref
        ) order by a.created_at, a.id)
        from pedidos_private.store_payment_accounts a
        where a.restaurant_id = v_order.restaurant_id
          and a.gateway = v_settings.gateway
          and a.environment = v_settings.environment
      ), '[]'::jsonb),
      'enabledProviders', coalesce((
        select jsonb_agg(p.code order by p.code) from private.eva_billing_providers p where p.enabled
      ), '[]'::jsonb),
      'defaultAccountOwnerEmpresaId', null
    )
  );
end;
$$;

-- Grava a cobrança antes do despacho. Repetir devolve a mesma, com a rota já gravada.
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
begin
  select o.* into v_order from pedidos.orders o where o.id = v_token_order.id for update;
  if v_order.payment_method <> 'online' then
    raise exception 'MP-PAY-409-NOT_ONLINE' using errcode = 'P0001';
  end if;

  select c.* into v_charge from pedidos_private.payment_charges c where c.order_id = v_order.id for update;
  if found then
    return jsonb_build_object(
      'charge_id', v_charge.id,
      'amount_cents', v_charge.amount_cents,
      'status', v_charge.status,
      'gateway', v_charge.gateway,
      'environment', v_charge.environment,
      'frozen', v_charge.provider_charge_id is not null,
      'external_reference', 'mobipedidos:' || v_charge.restaurant_id || ':' || v_charge.id
    );
  end if;

  if v_order.status <> 'awaiting_payment' or v_order.payment_expires_at <= now() then
    raise exception 'MP-PAY-409-EXPIRED' using errcode = 'P0001';
  end if;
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

  return jsonb_build_object(
    'charge_id', v_charge.id,
    'amount_cents', v_charge.amount_cents,
    'status', v_charge.status,
    'gateway', v_charge.gateway,
    'environment', v_charge.environment,
    'frozen', false,
    'external_reference', 'mobipedidos:' || v_charge.restaurant_id || ':' || v_charge.id
  );
end;
$$;

-- Lê um segredo do Vault pelo nome guardado na conta.
create or replace function pedidos_private.mobipedidos_vault_read(p_name text)
returns text
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_secret text;
begin
  if to_regclass('vault.decrypted_secrets') is null then
    return null;
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using p_name;
  return nullif(v_secret, '');
end;
$$;
revoke all on function pedidos_private.mobipedidos_vault_read(text) from public, anon, authenticated, service_role;

-- Chave da conta da rota da cobrança, nunca de outra. Despachada: vale até com a conta suspensa ou
-- encerrada, porque a cobrança precisa terminar (ler, cancelar, estornar).
create or replace function pedidos.mobipedidos_pix_charge_secret(p_charge_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_charge pedidos_private.payment_charges%rowtype;
  v_account pedidos_private.store_payment_accounts%rowtype;
  v_secret text;
begin
  select c.* into v_charge from pedidos_private.payment_charges c where c.id = p_charge_id;
  if not found then
    raise exception 'MP-PAY-404-CHARGE' using errcode = 'P0001';
  end if;
  select a.* into v_account from pedidos_private.store_payment_accounts a where a.id = v_charge.account_id;
  if v_charge.provider_charge_id is null and v_account.status <> 'active' then
    raise exception 'MP-PAY-422-PIX_UNAVAILABLE' using errcode = 'P0001';
  end if;
  v_secret := pedidos_private.mobipedidos_vault_read(v_account.api_key_vault_name);
  if v_secret is null then
    raise exception 'MP-PAY-503-SECRET' using errcode = 'P0001';
  end if;
  return jsonb_build_object(
    'gateway', v_charge.gateway,
    'environment', v_charge.environment,
    'accountRef', v_account.account_ref,
    'apiKey', v_secret
  );
end;
$$;

-- Chave para o webhook conferir o pagamento na API, pela conta que recebeu o evento.
create or replace function pedidos.mobipedidos_payment_account_secret(p_account_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_account pedidos_private.store_payment_accounts%rowtype;
  v_secret text;
begin
  select a.* into v_account from pedidos_private.store_payment_accounts a where a.id = p_account_id;
  if not found then
    raise exception 'MP-PAY-404-ACCOUNT' using errcode = 'P0001';
  end if;
  v_secret := pedidos_private.mobipedidos_vault_read(v_account.api_key_vault_name);
  if v_secret is null then
    raise exception 'MP-PAY-503-SECRET' using errcode = 'P0001';
  end if;
  return jsonb_build_object(
    'gateway', v_account.gateway,
    'environment', v_account.environment,
    'accountRef', v_account.account_ref,
    'apiKey', v_secret
  );
end;
$$;

create or replace function pedidos.mobipedidos_pix_charge_record(
  p_charge_id uuid,
  p_provider_charge_id text,
  p_provider_customer_id text,
  p_amount_cents bigint,
  p_pix_payload text,
  p_pix_image text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_order_id uuid;
  v_charge pedidos_private.payment_charges%rowtype;
begin
  select c.order_id into v_order_id from pedidos_private.payment_charges c where c.id = p_charge_id;
  if not found then
    raise exception 'MP-PAY-404-CHARGE' using errcode = 'P0001';
  end if;
  perform 1 from pedidos.orders o where o.id = v_order_id for update;
  select c.* into v_charge from pedidos_private.payment_charges c where c.id = p_charge_id for update;

  if v_charge.provider_charge_id is not null then
    if v_charge.provider_charge_id is distinct from p_provider_charge_id then
      raise exception 'MP-PAY-409-CHARGE' using errcode = 'P0001';
    end if;
    update pedidos_private.payment_charges
    set pix_payload = coalesce(p_pix_payload, pix_payload),
        pix_image = coalesce(p_pix_image, pix_image),
        updated_at = now()
    where id = v_charge.id;
    return jsonb_build_object('charge_id', v_charge.id, 'status', v_charge.status);
  end if;

  if p_provider_charge_id is null or p_amount_cents is distinct from v_charge.amount_cents then
    raise exception 'MP-PAY-409-AMOUNT' using errcode = 'P0001';
  end if;

  update pedidos_private.payment_charges
  set provider_charge_id = p_provider_charge_id,
      provider_customer_id = p_provider_customer_id,
      pix_payload = p_pix_payload,
      pix_image = p_pix_image,
      -- Expirou durante a chamada ao gateway: nasce expirada, e o worker cancela no gateway.
      status = case when status = 'creating' then 'pending' else status end,
      updated_at = now()
  where id = v_charge.id
  returning * into v_charge;
  return jsonb_build_object('charge_id', v_charge.id, 'status', v_charge.status);
end;
$$;

-- O que a tela de espera precisa. Sem id de conta, de gateway ou de cliente.
create or replace function pedidos.mobipedidos_pix_status(p_tracking_token text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype := pedidos_private.mobipedidos_order_by_token(p_tracking_token);
  v_charge pedidos_private.payment_charges%rowtype;
begin
  if v_order.payment_method <> 'online' then
    raise exception 'MP-PAY-409-NOT_ONLINE' using errcode = 'P0001';
  end if;
  select c.* into v_charge from pedidos_private.payment_charges c where c.order_id = v_order.id;
  return jsonb_build_object(
    'order_status', v_order.status,
    'payment_status', v_order.payment_status,
    'charge_status', v_charge.status,
    'amount_cents', v_order.total_cents,
    'expires_at', v_order.payment_expires_at,
    'pix', case when v_charge.status = 'pending' and v_charge.pix_payload is not null then
      jsonb_build_object('copy_paste', v_charge.pix_payload, 'qr_image_base64', v_charge.pix_image)
    end
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Webhook.
-- ---------------------------------------------------------------------------
-- Conta encerrada não recebe. Suspensa recebe: cobrança já despachada precisa terminar.
create or replace function pedidos.mobipedidos_payment_webhook_account(
  p_account_id uuid,
  p_token_sha256 text
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_account pedidos_private.store_payment_accounts%rowtype;
begin
  select a.* into v_account from pedidos_private.store_payment_accounts a where a.id = p_account_id;
  if not found or v_account.status not in ('active', 'suspended')
    or v_account.webhook_token_sha256 is null then
    return jsonb_build_object('accepted', false, 'reason', 'not_found');
  end if;
  if p_token_sha256 is null or p_token_sha256 is distinct from v_account.webhook_token_sha256 then
    return jsonb_build_object('accepted', false, 'reason', 'unauthorized');
  end if;
  return jsonb_build_object('accepted', true, 'gateway', v_account.gateway, 'environment', v_account.environment);
end;
$$;

-- p_event: provider_event_id, event_type (PAYMENT_CONFIRMED, REFUND_CONFIRMED, REFUND_DENIED,
-- CHARGEBACK, CHARGEBACK_REVERSED, CHARGE_CANCELLED, OBSERVE), provider_charge_id, amount_cents,
-- payload_sha256. Status e valor já vêm da API do gateway, não do corpo do webhook.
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
    if v_charge.status in ('paid', 'late_paid', 'refund_pending', 'refunded') then
      v_outcome := 'already_applied';
    elsif v_amount is distinct from v_charge.amount_cents then
      -- Valor diferente do pedido: não libera nada. Uma pessoa confere.
      update pedidos_private.payment_charges set status = 'review', updated_at = now() where id = v_charge.id;
      v_outcome := 'amount_mismatch';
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
    if v_charge.status = 'refunded' then
      v_outcome := 'already_applied';
    elsif v_charge.status in ('paid', 'late_paid', 'refund_pending', 'review') then
      perform pedidos_private.mobipedidos_finish_refund(v_charge, null);
      v_outcome := 'refunded';
    else
      v_outcome := 'ignored';
    end if;
  elsif v_type = 'REFUND_DENIED' then
    update pedidos_private.payment_refunds
    set status = 'dead', last_error_code = 'refund_denied', updated_at = now()
    where charge_id = v_charge.id and status <> 'succeeded';
    update pedidos_private.payment_charges set status = 'review', updated_at = now()
    where id = v_charge.id and status <> 'refunded';
    v_outcome := 'refund_denied';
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
    update pedidos_private.payment_charges
    set status = 'cancelled', gateway_cancelled_at = coalesce(gateway_cancelled_at, now()), updated_at = now()
    where id = v_charge.id and status in ('creating', 'pending');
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
-- 3. Worker.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_pix_expire_due(p_limit integer default 100)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  for v_id in
    select o.id
    from pedidos.orders o
    where o.status = 'awaiting_payment'
      and o.payment_expires_at + pedidos_private.mobipedidos_pix_grace() < now()
    order by o.payment_expires_at
    limit greatest(1, least(coalesce(p_limit, 100), 500))
    for update of o skip locked
  loop
    perform pedidos_private.mobipedidos_apply_order_transition(
      v_id, 'payment_expired', null, null, 'payment_expired', null, 'pix_expiry'
    );
    update pedidos_private.payment_charges
    set status = 'expired', updated_at = now()
    where order_id = v_id and status in ('creating', 'pending');
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('expired', v_count);
end;
$$;

-- Trabalho do worker: cobranças para cancelar no gateway, a conferir e estornos reivindicados.
create or replace function pedidos.mobipedidos_pix_worker_queue(p_limit integer default 50)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 50), 200));
  v_refunds jsonb;
begin
  with due as (
    select r.id
    from pedidos_private.payment_refunds r
    where (r.status in ('requested', 'failed') and r.next_attempt_at <= now())
       or (r.status = 'processing' and r.updated_at < now() - interval '15 minutes')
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

  return jsonb_build_object(
    'refunds', v_refunds,
    'cancels', coalesce((
      select jsonb_agg(jsonb_build_object(
        'charge_id', c.id, 'provider_charge_id', c.provider_charge_id, 'account_id', c.account_id))
      from (
        select * from pedidos_private.payment_charges x
        where x.status = 'expired' and x.provider_charge_id is not null and x.gateway_cancelled_at is null
        order by x.updated_at limit v_limit
      ) c
    ), '[]'::jsonb),
    'reconcile', coalesce((
      select jsonb_agg(jsonb_build_object(
        'charge_id', c.id, 'provider_charge_id', c.provider_charge_id, 'account_id', c.account_id,
        'amount_cents', c.amount_cents))
      from (
        select * from pedidos_private.payment_charges x
        where x.provider_charge_id is not null
          and x.created_at < now() - interval '2 minutes'
          and x.created_at > now() - interval '7 days'
          and (x.status in ('pending', 'refund_pending')
            or (x.status = 'expired' and x.gateway_cancelled_at is null))
        order by x.updated_at limit v_limit
      ) c
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function pedidos.mobipedidos_pix_charge_gateway_cancelled(p_charge_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  update pedidos_private.payment_charges
  set gateway_cancelled_at = now(), updated_at = now()
  where id = p_charge_id and gateway_cancelled_at is null;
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
-- 4. Lojista: situação do pagamento no detalhe do pedido. Sem ids do gateway.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_order_payment_summary(p_order_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order pedidos.orders%rowtype;
  v_charge pedidos_private.payment_charges%rowtype;
  v_refund pedidos_private.payment_refunds%rowtype;
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  if not found or v_uid is null or not exists (
    select 1 from pedidos.memberships m
    where m.user_id = v_uid and m.restaurant_id = v_order.restaurant_id and m.status = 'active'
  ) then
    raise exception 'MP-ORDER-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  select c.* into v_charge from pedidos_private.payment_charges c where c.order_id = v_order.id;
  select r.* into v_refund from pedidos_private.payment_refunds r where r.order_id = v_order.id;
  return jsonb_build_object(
    'online', v_charge.id is not null,
    'charge_status', v_charge.status,
    'dispute_status', v_charge.dispute_status,
    'refund_status', v_refund.status,
    'refund_reason', v_refund.reason
  );
end;
$$;

revoke all on function pedidos.mobipedidos_payment_options(text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_context(text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_charge_open(text, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_charge_secret(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_payment_account_secret(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_charge_record(uuid, text, text, bigint, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_status(text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_payment_webhook_account(uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_payment_event_apply(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_expire_due(integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_worker_queue(integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_charge_gateway_cancelled(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_pix_refund_record(uuid, text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_order_payment_summary(uuid) from public, anon, authenticated, service_role;

grant execute on function pedidos.mobipedidos_payment_options(text) to service_role;
grant execute on function pedidos.mobipedidos_pix_context(text) to service_role;
grant execute on function pedidos.mobipedidos_pix_charge_open(text, jsonb) to service_role;
grant execute on function pedidos.mobipedidos_pix_charge_secret(uuid) to service_role;
grant execute on function pedidos.mobipedidos_payment_account_secret(uuid) to service_role;
grant execute on function pedidos.mobipedidos_pix_charge_record(uuid, text, text, bigint, text, text) to service_role;
grant execute on function pedidos.mobipedidos_pix_status(text) to service_role;
grant execute on function pedidos.mobipedidos_payment_webhook_account(uuid, text) to service_role;
grant execute on function pedidos.mobipedidos_payment_event_apply(uuid, jsonb) to service_role;
grant execute on function pedidos.mobipedidos_pix_expire_due(integer) to service_role;
grant execute on function pedidos.mobipedidos_pix_worker_queue(integer) to service_role;
grant execute on function pedidos.mobipedidos_pix_charge_gateway_cancelled(uuid) to service_role;
grant execute on function pedidos.mobipedidos_pix_refund_record(uuid, text, text, text) to service_role;
grant execute on function pedidos.mobipedidos_order_payment_summary(uuid) to authenticated;

commit;
