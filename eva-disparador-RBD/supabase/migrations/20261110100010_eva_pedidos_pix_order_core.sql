-- MobiPedidos, Pix do consumidor (2/4): pontos de encaixe, tabelas e Order Core.
--
-- O que entra:
-- * pedidos_private.mobipedidos_resolve_delivery_fee e mobipedidos_after_order_created: pontos de
--   encaixe do contrato das frentes. Padrão: devolve a taxa da zona e não faz nada. Open Delivery
--   substitui com `create or replace`, mesma assinatura.
-- * flag eva.mobipedidos_consumer_pix, desligada.
-- * pedidos_private.store_payment_settings: gateway que a EVA escolheu para a loja. Nasce vazia.
-- * pedidos_private.store_payment_accounts: conta do gateway no CNPJ da loja. Guarda só o NOME do
--   segredo no Vault, o sha256 do token do webhook e os 4 últimos caracteres da chave.
-- * pedidos_private.payment_charges: a cobrança, com a rota decidida em charge-routing.ts gravada.
-- * pedidos_private.payment_webhook_events: um evento por (conta, id do provedor).
-- * pedidos_private.payment_refunds: um estorno por cobrança, feito pelo worker depois do commit.
-- * create_order aceita `online`: pedido nasce `awaiting_payment`, sem ticket e sem evento.
-- * apply_order_transition: payment_confirmed, payment_expired e cancelar pago online com estorno.
--   MP-ORDER-409-PAID continua valendo para o que foi pago por outro caminho.
--
-- Interpretação ainda não confirmada pelo dono: o dinheiro cai na conta do gateway no CNPJ da loja
-- e a Yatta não recebe nem repassa. Nenhuma tabela aqui guarda saldo ou repasse.
--
-- Nenhuma conta, regra ou cobrança criada; nenhum dado alterado; pedidos atuais não mudam.
-- SECURITY DEFINER (justificativa): tudo fica em pedidos_private, fora da API; search_path vazio,
-- nomes qualificados e sem GRANT nas funções internas.
-- Rollback: forward-fix (flag desligada: `online` recusa e o resto segue como antes).
-- dono: Diretoria (Ederson) liga e desliga eva.mobipedidos_consumer_pix.
-- padrao-eva: nome-livre schema pedidos segue o nome mobipedidos_* do porte e do contrato das frentes
-- Não aplicar em produção sem o dono.
begin;

-- O espelho do MobiPedidos (E1) move create_order para *_core e envolve com um wrapper. Se ele já
-- rodou, recriar a função pública aqui apagaria o wrapper: falha alto, para refazer em cima dele.
do $$
begin
  if to_regprocedure('pedidos_private.mobipedidos_create_order_core(text, text, jsonb)') is not null then
    raise exception 'pix_rebase_required: create_order ja foi movido para *_core pelo E1';
  end if;
end;
$$;

insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.mobipedidos_consumer_pix', false)
on conflict (flag_key) do nothing;

alter table pedidos.orders add column if not exists payment_expires_at timestamptz;
grant select (payment_expires_at) on pedidos.orders to authenticated;

create index if not exists orders_awaiting_payment_idx
  on pedidos.orders (payment_expires_at)
  where status = 'awaiting_payment';

-- ---------------------------------------------------------------------------
-- 1. Pontos de encaixe do contrato das frentes.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_resolve_delivery_fee(
  p_restaurant_id uuid,
  p_zone_fee_cents bigint,
  p_payload jsonb
) returns bigint
language sql stable security definer set search_path = ''
as $$
  select p_zone_fee_cents;
$$;

create or replace function pedidos_private.mobipedidos_after_order_created(
  p_order_id uuid,
  p_payload jsonb
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  return;
end;
$$;

revoke all on function pedidos_private.mobipedidos_resolve_delivery_fee(uuid, bigint, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_after_order_created(uuid, jsonb) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Tabelas. Todas privadas: RLS ligada, sem policy, sem grant.
-- ---------------------------------------------------------------------------
create table pedidos_private.store_payment_settings (
  restaurant_id uuid primary key references pedidos.restaurants(id),
  tenant_id uuid not null references pedidos.tenants(id),
  gateway text check (gateway in ('asaas', 'paglog')),
  environment text not null default 'sandbox' check (environment in ('sandbox', 'production')),
  pix_enabled boolean not null default false,
  pix_ttl_minutes integer not null default 15 check (pix_ttl_minutes between 5 and 60),
  version integer not null default 1 check (version > 0),
  updated_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table pedidos_private.store_payment_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  gateway text not null check (gateway in ('asaas', 'paglog')),
  environment text not null check (environment in ('sandbox', 'production')),
  status text not null default 'draft' check (status in ('draft', 'active', 'suspended', 'closed')),
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  legal_document text not null check (legal_document ~ '^[0-9]{14}$'),
  legal_name text not null check (char_length(btrim(legal_name)) between 2 and 200),
  -- Só nomes no Vault; o valor nunca passa por esta tabela.
  api_key_vault_name text not null unique,
  webhook_token_vault_name text not null unique,
  api_key_last4 text check (char_length(api_key_last4) <= 4),
  api_key_set_at timestamptz,
  webhook_token_sha256 text check (webhook_token_sha256 ~ '^[0-9a-f]{64}$'),
  webhook_token_set_at timestamptz,
  secret_set_by uuid,
  version integer not null default 1 check (version > 0),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (gateway, environment, account_ref),
  unique (restaurant_id, gateway, environment)
);

create table pedidos_private.payment_charges (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  -- Uma cobrança por pedido: repetir o pedido de Pix devolve a mesma.
  order_id uuid not null unique references pedidos.orders(id),
  account_id uuid not null references pedidos_private.store_payment_accounts(id),
  gateway text not null check (gateway in ('asaas', 'paglog')),
  environment text not null check (environment in ('sandbox', 'production')),
  -- Decisão de charge-routing.ts. Nunca chave nem nome de segredo.
  route jsonb not null check (jsonb_typeof(route) = 'object'),
  amount_cents bigint not null check (amount_cents > 0),
  status text not null default 'creating' check (status in (
    'creating', 'pending', 'paid', 'late_paid', 'expired', 'cancelled',
    'review', 'refund_pending', 'refunded'
  )),
  dispute_status text check (dispute_status in ('open', 'won')),
  provider_charge_id text check (char_length(provider_charge_id) between 1 and 255),
  provider_customer_id text check (char_length(provider_customer_id) between 1 and 255),
  pix_payload text check (char_length(pix_payload) <= 2000),
  pix_image text check (char_length(pix_image) <= 300000),
  gateway_cancelled_at timestamptz,
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (account_id, provider_charge_id),
  foreign key (order_id, tenant_id, restaurant_id) references pedidos.orders (id, tenant_id, restaurant_id)
);
create index payment_charges_worker_idx on pedidos_private.payment_charges (status, created_at);
create index payment_charges_restaurant_idx on pedidos_private.payment_charges (restaurant_id, created_at);

create table pedidos_private.payment_webhook_events (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references pedidos_private.store_payment_accounts(id),
  provider_event_id text not null check (char_length(provider_event_id) between 1 and 255),
  event_type text not null check (char_length(event_type) between 1 and 80),
  provider_charge_id text,
  charge_id uuid references pedidos_private.payment_charges(id),
  payload_sha256 text check (payload_sha256 ~ '^[0-9a-f]{64}$'),
  outcome text not null default 'received',
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  unique (account_id, provider_event_id)
);

create table pedidos_private.payment_refunds (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  order_id uuid not null references pedidos.orders(id),
  charge_id uuid not null unique references pedidos_private.payment_charges(id),
  amount_cents bigint not null check (amount_cents > 0),
  reason text not null check (reason in ('order_cancelled', 'late_payment')),
  status text not null default 'requested' check (status in (
    'requested', 'processing', 'succeeded', 'failed', 'dead'
  )),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  provider_refund_id text check (char_length(provider_refund_id) between 1 and 255),
  last_error_code text check (char_length(last_error_code) <= 80),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index payment_refunds_worker_idx on pedidos_private.payment_refunds (status, next_attempt_at);

create index store_payment_settings_tenant_idx on pedidos_private.store_payment_settings (tenant_id);
create index store_payment_accounts_tenant_idx on pedidos_private.store_payment_accounts (tenant_id);
create index payment_charges_tenant_idx on pedidos_private.payment_charges (tenant_id);
create index payment_charges_order_scope_idx on pedidos_private.payment_charges (order_id, tenant_id, restaurant_id);
create index payment_webhook_events_charge_idx on pedidos_private.payment_webhook_events (charge_id);
create index payment_refunds_tenant_idx on pedidos_private.payment_refunds (tenant_id);
create index payment_refunds_restaurant_idx on pedidos_private.payment_refunds (restaurant_id);
create index payment_refunds_order_idx on pedidos_private.payment_refunds (order_id);

alter table pedidos_private.store_payment_settings enable row level security;
alter table pedidos_private.store_payment_accounts enable row level security;
alter table pedidos_private.payment_charges enable row level security;
alter table pedidos_private.payment_webhook_events enable row level security;
alter table pedidos_private.payment_refunds enable row level security;
revoke all on pedidos_private.store_payment_settings from public, anon, authenticated, service_role;
revoke all on pedidos_private.store_payment_accounts from public, anon, authenticated, service_role;
revoke all on pedidos_private.payment_charges from public, anon, authenticated, service_role;
revoke all on pedidos_private.payment_webhook_events from public, anon, authenticated, service_role;
revoke all on pedidos_private.payment_refunds from public, anon, authenticated, service_role;

create policy store_payment_settings_service_role_only on pedidos_private.store_payment_settings
  for all to service_role using (true) with check (true);
create policy store_payment_accounts_service_role_only on pedidos_private.store_payment_accounts
  for all to service_role using (true) with check (true);
create policy payment_charges_service_role_only on pedidos_private.payment_charges
  for all to service_role using (true) with check (true);
create policy payment_webhook_events_service_role_only on pedidos_private.payment_webhook_events
  for all to service_role using (true) with check (true);
create policy payment_refunds_service_role_only on pedidos_private.payment_refunds
  for all to service_role using (true) with check (true);

-- Evento é fato: depois de processado não muda, e nunca é apagado.
create or replace function pedidos_private.mobipedidos_guard_payment_event()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'DELETE' or old.outcome <> 'received'
    or row(new.id, new.account_id, new.provider_event_id, new.event_type, new.provider_charge_id,
           new.payload_sha256, new.received_at)
       is distinct from
       row(old.id, old.account_id, old.provider_event_id, old.event_type, old.provider_charge_id,
           old.payload_sha256, old.received_at) then
    raise exception 'MP-DATA-409-APPEND_ONLY'
      using errcode = 'P0001', detail = 'payment events are immutable';
  end if;
  return new;
end;
$$;
revoke all on function pedidos_private.mobipedidos_guard_payment_event() from public, anon, authenticated, service_role;

create trigger payment_webhook_events_guard
  before update or delete on pedidos_private.payment_webhook_events
  for each row execute function pedidos_private.mobipedidos_guard_payment_event();
create trigger payment_webhook_events_no_truncate
  before truncate on pedidos_private.payment_webhook_events
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

-- ---------------------------------------------------------------------------
-- 3. Prontidão e estorno.
-- ---------------------------------------------------------------------------
-- Pix só aparece com tudo no lugar: flag, escolha da EVA, conta ativa com chave e token, provedor ligado.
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
      where s.restaurant_id = p_restaurant_id
        and s.pix_enabled
        and a.status = 'active'
        and a.api_key_set_at is not null
        and a.webhook_token_sha256 is not null
    );
$$;
revoke all on function pedidos_private.mobipedidos_online_pix_ready(uuid) from public, anon, authenticated, service_role;

-- Abre o estorno da cobrança. Quem chama já travou o pedido; o gateway só é chamado pelo worker.
create or replace function pedidos_private.mobipedidos_request_refund(p_charge_id uuid, p_reason text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_charge pedidos_private.payment_charges%rowtype;
  v_id uuid;
begin
  select c.* into v_charge from pedidos_private.payment_charges c where c.id = p_charge_id for update;
  if not found then
    raise exception 'MP-PAY-404-CHARGE' using errcode = 'P0001';
  end if;
  insert into pedidos_private.payment_refunds (
    tenant_id, restaurant_id, order_id, charge_id, amount_cents, reason
  ) values (
    v_charge.tenant_id, v_charge.restaurant_id, v_charge.order_id, v_charge.id,
    v_charge.amount_cents, p_reason
  )
  on conflict (charge_id) do nothing
  returning id into v_id;
  update pedidos_private.payment_charges
  set status = 'refund_pending', updated_at = now()
  where id = v_charge.id;
  return v_id;
end;
$$;
revoke all on function pedidos_private.mobipedidos_request_refund(uuid, text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. Order Core. Corpos de 20261023143110 e 20261023143120 com as mudanças do Pix.
-- ---------------------------------------------------------------------------
drop function pedidos_private.mobipedidos_persist_order(
  uuid, uuid, uuid, pedidos.order_type, pedidos.payment_method, pedidos.payment_status,
  text, text, jsonb, bigint, bigint, uuid, jsonb, text, boolean, integer, text, uuid
);

create function pedidos_private.mobipedidos_persist_order(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_menu_version_id uuid,
  p_order_type pedidos.order_type,
  p_payment_method pedidos.payment_method,
  p_payment_status pedidos.payment_status,
  p_customer_name text,
  p_customer_phone_last4 text,
  p_lines jsonb,
  p_subtotal_cents bigint,
  p_delivery_fee_cents bigint,
  p_delivery_zone_id uuid,
  p_delivery_address jsonb,
  p_notes text,
  p_is_test boolean,
  p_estimated_minutes integer,
  p_source text,
  p_changed_by uuid,
  p_initial_status pedidos.order_status default 'new',
  p_payment_expires_at timestamptz default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_order_id uuid := gen_random_uuid();
  v_customer_id uuid;
  v_item_id uuid;
  v_line jsonb;
  v_number bigint;
  v_order_number text;
  v_token text;
  v_total bigint := p_subtotal_cents + p_delivery_fee_cents;
  v_event jsonb;
begin
  -- Per-restaurant order number (row lock on the counter).
  insert into pedidos_private.restaurant_order_counters as c (restaurant_id, last_number)
  values (p_restaurant_id, 1)
  on conflict (restaurant_id) do update
    set last_number = c.last_number + 1, updated_at = now()
  returning c.last_number into v_number;
  v_order_number := case when v_number < 10000 then lpad(v_number::text, 4, '0') else v_number::text end;

  -- Tracking token: 32 random bytes, base64url (43 chars), returned once.
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/', '-_'), '=');

  if p_customer_phone_last4 is not null then
    v_customer_id := gen_random_uuid();
    insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4)
    values (v_customer_id, p_tenant_id, p_restaurant_id, p_customer_name, p_customer_phone_last4);
  end if;

  insert into pedidos.orders (
    id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash,
    order_number, status, order_type, payment_method, payment_status, version,
    subtotal_cents, delivery_fee_cents, discount_cents, total_cents,
    customer_display_name, delivery_zone_id, delivery_address, notes,
    is_test, estimated_minutes, payment_expires_at
  ) values (
    v_order_id, p_tenant_id, p_restaurant_id, p_menu_version_id, v_customer_id,
    pedidos_private.mobipedidos_sha256(v_token),
    v_order_number, p_initial_status, p_order_type, p_payment_method,
    p_payment_status, 1,
    p_subtotal_cents, p_delivery_fee_cents, 0, v_total,
    p_customer_name, p_delivery_zone_id, p_delivery_address, p_notes,
    p_is_test, p_estimated_minutes, p_payment_expires_at
  );

  for v_line in select l.value from jsonb_array_elements(p_lines) as l(value) loop
    v_item_id := gen_random_uuid();
    insert into pedidos.order_items (
      id, tenant_id, restaurant_id, order_id, product_id, product_name,
      quantity, unit_price_cents, total_price_cents, notes
    ) values (
      v_item_id, p_tenant_id, p_restaurant_id, v_order_id,
      (v_line ->> 'product_id')::uuid, v_line ->> 'product_name',
      (v_line ->> 'quantity')::integer, (v_line ->> 'unit_price_cents')::bigint,
      (v_line ->> 'quantity')::integer * (v_line ->> 'unit_price_cents')::bigint,
      v_line ->> 'notes'
    );
    insert into pedidos.order_item_modifiers (
      tenant_id, restaurant_id, order_item_id, modifier_option_id,
      modifier_name, option_name, price_adjustment_cents
    )
    select
      p_tenant_id, p_restaurant_id, v_item_id,
      (m.value ->> 'modifier_option_id')::uuid,
      m.value ->> 'modifier_name', m.value ->> 'option_name',
      (m.value ->> 'price_adjustment_cents')::bigint
    from jsonb_array_elements(v_line -> 'modifiers') as m(value);
  end loop;

  insert into pedidos.order_status_history (
    tenant_id, restaurant_id, order_id, from_status, to_status, changed_by, metadata
  ) values (
    p_tenant_id, p_restaurant_id, v_order_id, null, p_initial_status, p_changed_by,
    jsonb_build_object('source', p_source, 'command', 'create', 'test', p_is_test)
  );

  -- Pedido à espera do pagamento não existe para a cozinha nem para a operação: o ticket e o
  -- evento de criação saem na confirmação (mobipedidos_apply_order_transition, payment_confirmed).
  if p_initial_status = 'awaiting_payment' then
    return jsonb_build_object(
      'order_id', v_order_id,
      'order_number', v_order_number,
      'tracking_token', v_token,
      'total_cents', v_total
    );
  end if;

  insert into pedidos.kitchen_tickets (tenant_id, restaurant_id, order_id, stage)
  values (p_tenant_id, p_restaurant_id, v_order_id, 'new');

  v_event := jsonb_build_object(
    'tenant_id', p_tenant_id,
    'restaurant_id', p_restaurant_id,
    'order_id', v_order_id,
    'order_number', v_order_number,
    'status', 'new',
    'version', 1,
    'order_type', p_order_type,
    'total_cents', v_total,
    'test', p_is_test,
    'event_version', 1
  );
  -- The public checkout payload stays byte-for-byte the round-1 one.
  if p_source <> 'checkout' then
    v_event := v_event || jsonb_build_object('channel', p_source);
  end if;
  perform pedidos_private.mobipedidos_enqueue(
    p_tenant_id, p_restaurant_id, 'mobipedidos.order.created.v1', v_order_id, v_event
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'order_number', v_order_number,
    'tracking_token', v_token,
    'total_cents', v_total
  );
end;
$$;

create or replace function pedidos.mobipedidos_create_order(
  p_slug text,
  p_idempotency_key text,
  p_payload jsonb
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_settings pedidos.store_settings%rowtype;
  v_config jsonb := '{}'::jsonb;
  v_accepting boolean;
  v_min_order bigint;
  v_prep integer;
  v_hash text;
  v_command pedidos_private.command_idempotency%rowtype;
  v_order_type text;
  v_payment_method text;
  v_name text;
  v_phone text;
  v_notes text;
  v_menu_version_id uuid;
  v_priced jsonb;
  v_subtotal bigint;
  v_fee bigint := 0;
  v_total bigint;
  v_zone_id uuid;
  v_zone pedidos.delivery_zones%rowtype;
  v_address jsonb;
  v_raw_address jsonb;
  v_postal text;
  v_field text;
  v_is_test boolean;
  v_estimated integer;
  v_written jsonb;
  v_receipt jsonb;
  v_online boolean;
  v_initial_status pedidos.order_status := 'new';
  v_payment_expires_at timestamptz;
begin
  -- Envelope.
  if p_slug is null or p_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' or length(p_slug) > 120 then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if p_idempotency_key is null or length(p_idempotency_key) not between 16 and 200
    or p_idempotency_key !~ '^[A-Za-z0-9._:-]+$'
    or p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  select r.* into v_restaurant
  from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.slug = p_slug and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  -- Idempotency first, so a replay returns the original receipt even if the
  -- store has since closed or the menu changed.
  v_hash := pedidos_private.mobipedidos_sha256(p_payload::text);
  insert into pedidos_private.command_idempotency (
    tenant_id, restaurant_id, idempotency_key, command_name, request_hash
  ) values (
    v_restaurant.tenant_id, v_restaurant.id, p_idempotency_key, /* not a secret */ 'create_order.v1', v_hash
  )
  on conflict (restaurant_id, idempotency_key) do nothing;
  if not found then
    select c.* into v_command
    from pedidos_private.command_idempotency c
    where c.restaurant_id = v_restaurant.id and c.idempotency_key = p_idempotency_key
    for update;
    if v_command.command_name is distinct from 'create_order.v1'
      or v_command.request_hash is distinct from v_hash
      or v_command.status is distinct from 'succeeded'
      or v_command.response_body is null then
      raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
    end if;
    return v_command.response_body || jsonb_build_object('idempotent_replay', true);
  end if;

  -- Payload shape.
  v_order_type := p_payload ->> 'order_type';
  v_payment_method := p_payload ->> 'payment_method';
  if jsonb_typeof(p_payload -> 'order_type') is distinct from 'string'
    or v_order_type not in ('pickup', 'delivery')
    or jsonb_typeof(p_payload -> 'payment_method') is distinct from 'string'
    or v_payment_method not in ('cash', 'pix', 'credit_card', 'debit_card', 'online')
    or not pedidos_private.mobipedidos_is_uuid(p_payload ->> 'menu_version_id')
    or jsonb_typeof(p_payload -> 'menu_version_id') is distinct from 'string'
    or jsonb_typeof(p_payload -> 'consumer') is distinct from 'object'
    or jsonb_typeof(p_payload #> '{consumer,name}') is distinct from 'string'
    or jsonb_typeof(p_payload #> '{consumer,phone}') is distinct from 'string'
    or jsonb_typeof(p_payload -> 'items') is distinct from 'array' then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_menu_version_id := (p_payload ->> 'menu_version_id')::uuid;

  v_name := btrim(p_payload #>> '{consumer,name}');
  v_phone := regexp_replace(p_payload #>> '{consumer,phone}', '[^0-9]', '', 'g');
  if length(v_name) not between 1 and 160
    or length(p_payload #>> '{consumer,phone}') > 32
    or p_payload #>> '{consumer,phone}' !~ '^[0-9 ()+.-]+$'
    or length(v_phone) not between 8 and 20 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  if p_payload ? 'notes' and jsonb_typeof(p_payload -> 'notes') not in ('null', 'string') then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_notes := nullif(btrim(p_payload ->> 'notes'), '');
  if length(v_notes) > 500 then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;

  perform pedidos_private.mobipedidos_check_order_items(p_payload -> 'items');

  if v_order_type = 'delivery' then
    v_raw_address := p_payload #> '{delivery,address}';
    if jsonb_typeof(p_payload -> 'delivery') is distinct from 'object'
      or jsonb_typeof(p_payload #> '{delivery,zone_id}') is distinct from 'string'
      or not pedidos_private.mobipedidos_is_uuid(p_payload #>> '{delivery,zone_id}')
      or jsonb_typeof(v_raw_address) is distinct from 'object' then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
    foreach v_field in array array['street', 'number', 'neighborhood', 'city'] loop
      if jsonb_typeof(v_raw_address -> v_field) is distinct from 'string'
        or length(btrim(v_raw_address ->> v_field)) not between 1 and 160 then
        raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
      end if;
    end loop;
    if jsonb_typeof(v_raw_address -> 'postal_code') is distinct from 'string'
      or v_raw_address ->> 'postal_code' !~ '^[0-9]{5}-?[0-9]{3}$'
      or jsonb_typeof(v_raw_address -> 'state') is distinct from 'string'
      or v_raw_address ->> 'state' !~ '^[A-Za-z]{2}$'
      or (v_raw_address ? 'complement' and jsonb_typeof(v_raw_address -> 'complement') not in ('null', 'string'))
      or length(v_raw_address ->> 'complement') > 160 then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
    v_zone_id := (p_payload #>> '{delivery,zone_id}')::uuid;
    v_postal := replace(v_raw_address ->> 'postal_code', '-', '');
    v_address := jsonb_build_object(
      'postal_code', v_postal,
      'street', btrim(v_raw_address ->> 'street'),
      'number', btrim(v_raw_address ->> 'number'),
      'complement', nullif(btrim(v_raw_address ->> 'complement'), ''),
      'neighborhood', btrim(v_raw_address ->> 'neighborhood'),
      'city', btrim(v_raw_address ->> 'city'),
      'state', upper(v_raw_address ->> 'state')
    );
  end if;

  -- Store configuration (server-side only; never from the payload).
  select s.* into v_settings from pedidos.store_settings s where s.restaurant_id = v_restaurant.id;
  v_config := coalesce(v_settings.config, '{}'::jsonb);
  v_accepting := coalesce(v_settings.accepting_orders, true);
  v_min_order := coalesce(v_settings.min_order_cents, 0);
  v_prep := coalesce(v_settings.avg_preparation_minutes, 30);
  v_is_test := pedidos_private.mobipedidos_config_flag(v_config, 'test_mode', false);

  -- `online` é o Pix do consumidor: não vem da lista da loja, e sim do gateway que a EVA definiu.
  v_online := v_payment_method = 'online';
  if v_online then
    if not pedidos_private.mobipedidos_online_pix_ready(v_restaurant.id) then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
  elsif not (pedidos_private.mobipedidos_payment_methods(v_config) ? v_payment_method) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if v_order_type = 'pickup' and not pedidos_private.mobipedidos_config_flag(v_config, 'pickup_enabled', true) then
    raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if v_order_type = 'delivery' and not pedidos_private.mobipedidos_config_flag(v_config, 'delivery_enabled', true) then
    raise exception 'MP-ORDER-422-DELIVERY_ZONE' using errcode = 'P0001';
  end if;

  if not pedidos_private.mobipedidos_entitlement_active(v_restaurant.id) then
    raise exception 'MP-ORDER-402-ENTITLEMENT' using errcode = 'P0001';
  end if;

  if not v_accepting or not pedidos_private.mobipedidos_store_is_open(v_restaurant.id, now()) then
    raise exception 'MP-ORDER-422-STORE_CLOSED' using errcode = 'P0001';
  end if;

  if v_menu_version_id is distinct from pedidos_private.mobipedidos_current_menu_version(v_restaurant.id) then
    raise exception 'MP-ORDER-409-MENU_VERSION' using errcode = 'P0001';
  end if;

  -- Price every line from the database.
  v_priced := pedidos_private.mobipedidos_price_order_lines(v_restaurant.id, v_menu_version_id, p_payload -> 'items');
  v_subtotal := (v_priced ->> 'subtotal_cents')::bigint;

  if v_subtotal < v_min_order then
    raise exception 'MP-ORDER-422-MIN_ORDER' using errcode = 'P0001';
  end if;

  v_estimated := v_prep;
  if v_order_type = 'delivery' then
    select z.* into v_zone
    from pedidos.delivery_zones z
    where z.id = v_zone_id and z.restaurant_id = v_restaurant.id and z.is_active;
    if not found
      or jsonb_typeof(v_zone.boundary -> 'postal_code_prefixes') is distinct from 'array'
      or not exists (
        select 1
        from jsonb_array_elements_text(v_zone.boundary -> 'postal_code_prefixes') as p(prefix)
        where length(regexp_replace(p.prefix, '[^0-9]', '', 'g')) between 1 and 8
          and v_postal like regexp_replace(p.prefix, '[^0-9]', '', 'g') || '%'
      ) then
      raise exception 'MP-ORDER-422-DELIVERY_ZONE' using errcode = 'P0001';
    end if;
    v_fee := pedidos_private.mobipedidos_resolve_delivery_fee(v_restaurant.id, v_zone.fee_cents, p_payload);
    if v_fee is null or v_fee < 0 then
      raise exception 'MP-ORDER-422-DELIVERY_ZONE' using errcode = 'P0001';
    end if;
    v_estimated := least(v_prep + v_zone.max_minutes, 2880);
  end if;
  v_total := v_subtotal + v_fee;

  if v_online then
    if v_total <= 0 then
      raise exception 'MP-ORDER-400-PAYLOAD' using errcode = 'P0001';
    end if;
    v_initial_status := 'awaiting_payment';
    select now() + make_interval(mins => s.pix_ttl_minutes) into v_payment_expires_at
    from pedidos_private.store_payment_settings s
    where s.restaurant_id = v_restaurant.id;
  end if;

  v_written := pedidos_private.mobipedidos_persist_order(
    v_restaurant.tenant_id, v_restaurant.id, v_menu_version_id,
    v_order_type::pedidos.order_type, v_payment_method::pedidos.payment_method, 'pending',
    v_name, right(v_phone, 4),
    v_priced -> 'lines', v_subtotal, v_fee,
    case when v_order_type = 'delivery' then v_zone.id end, v_address, v_notes,
    v_is_test, v_estimated, 'checkout', null,
    v_initial_status, v_payment_expires_at
  );

  v_receipt := jsonb_build_object(
    'order_id', v_written ->> 'order_id',
    'order_number', v_written ->> 'order_number',
    'tracking_token', v_written ->> 'tracking_token',
    'status', v_initial_status,
    'version', 1,
    'order_type', v_order_type,
    'estimated_minutes', v_estimated,
    'amounts', jsonb_build_object(
      'subtotal_cents', v_subtotal,
      'delivery_fee_cents', v_fee,
      'discount_cents', 0,
      'total_cents', v_total
    ),
    'idempotent_replay', false
  );
  if v_online then
    v_receipt := v_receipt || jsonb_build_object('payment', jsonb_build_object(
      'method', 'pix', 'status', 'pending', 'expires_at', v_payment_expires_at
    ));
  end if;

  perform pedidos_private.mobipedidos_after_order_created((v_written ->> 'order_id')::uuid, p_payload);

  update pedidos_private.command_idempotency
  set status = 'succeeded', response_code = 201, response_body = v_receipt, completed_at = now()
  where restaurant_id = v_restaurant.id and idempotency_key = p_idempotency_key;

  return v_receipt;
end;
$$;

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

create or replace function pedidos_private.realtime_orders_broadcast()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_event text := case when tg_op = 'INSERT' then 'order.created' else 'order.updated' end;
  v_payload jsonb;
begin
  -- A operação só vê o pedido depois do pagamento; o que expirou nunca chegou a aparecer.
  if new.status = 'awaiting_payment'
    or (tg_op = 'UPDATE' and old.status = 'awaiting_payment' and new.status = 'cancelled') then
    return null;
  end if;

  v_payload := jsonb_build_object(
    'entity', 'order',
    'id', new.id,
    'order_id', new.id,
    'order_number', new.order_number,
    'status', new.status,
    'version', new.version,
    'updated_at', new.updated_at
  );
  perform pedidos_private.realtime_broadcast(new.restaurant_id, 'orders', v_event, v_payload);
  perform pedidos_private.realtime_broadcast(new.restaurant_id, 'kds', v_event, v_payload);
  if new.order_type = 'delivery' then
    perform pedidos_private.realtime_broadcast(new.restaurant_id, 'dispatch', v_event, v_payload);
  end if;
  return null;
end;
$$;

revoke all on function pedidos_private.mobipedidos_persist_order(
  uuid, uuid, uuid, pedidos.order_type, pedidos.payment_method, pedidos.payment_status,
  text, text, jsonb, bigint, bigint, uuid, jsonb, text, boolean, integer, text, uuid,
  pedidos.order_status, timestamptz
) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_apply_order_transition(uuid, text, uuid, pedidos.membership_role, text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.realtime_orders_broadcast() from public, anon, authenticated;
revoke all on function pedidos.mobipedidos_create_order(text, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_create_order(text, text, jsonb) to service_role;

commit;
