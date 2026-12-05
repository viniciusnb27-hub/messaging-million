-- MobiPedidos: núcleo de canais externos (iFood, 99Food), parte 1: esquema.
--
-- Fecha as lacunas L1, L4, L6, L7, L8, L9 e L18 do mapeamento de integrações.
--   * orders.channel, taxa adicional, taxa de canal, "pago no canal", localizador de tela.
--   * external_order_links com idempotência por loja, canal e id externo.
--   * channel_connections resolve a loja pelo merchant externo, nunca pelo corpo da requisição.
--   * channel_event_inbox: deduplicação por conexão e id do evento.
--   * channel_order_contacts: telefone e localizador com retenção curta, fora de pedidos.
--   * sku estável entre publicações de cardápio, herdado de origin_id.
--
-- Pedido externo não passa por mobipedidos_create_order: o comando próprio está
-- em 20261110140100. Segredo nunca fica aqui: a credencial do app é global e vive
-- em secret da edge ou no Vault; configuration recusa chaves de segredo.
--
-- Não aplicar em produção sem o dono pedir. Flags nascem false.
--
-- Rollback (nenhum pedido externo gravado):
--   drop trigger order_status_history_channel on pedidos.order_status_history;
--   drop trigger products_stable_sku on pedidos.products;
--   drop trigger modifier_options_stable_sku on pedidos.modifier_options;
--   drop table pedidos_private.channel_order_contacts, pedidos_private.channel_event_inbox;
--   alter table pedidos.products drop column sku;
--   alter table pedidos.modifier_options drop column sku;
--   alter table pedidos.external_order_links drop column display_code, ...;
--   alter table pedidos.channel_connections drop column external_merchant_id, ...;
--   alter table pedidos.orders drop column channel, ...; recriar orders_total_check sem
--   additional_fee_cents; alter column menu_version_id set not null;
--   e recriar mobipedidos_orders_plan_limit de 20261023152200.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): as tabelas de canal e a fila são privadas; o acesso é só por estas funções, com EXECUTE restrito.
begin;

-- ---------------------------------------------------------------------------
-- 1. Pedido.
-- ---------------------------------------------------------------------------
alter table pedidos.orders
  add column if not exists channel text not null default 'own_site',
  add column if not exists additional_fee_cents bigint not null default 0,
  add column if not exists channel_fee_cents bigint,
  add column if not exists paid_on_channel boolean not null default false,
  add column if not exists external_display_code text;

alter table pedidos.orders
  add constraint orders_channel_check
    check (channel in ('own_site', 'pdv', 'ifood', '99food')),
  add constraint orders_additional_fee_check check (additional_fee_cents >= 0),
  add constraint orders_channel_fee_check check (channel_fee_cents is null or channel_fee_cents >= 0),
  add constraint orders_paid_on_channel_check
    check (not paid_on_channel or (channel not in ('own_site', 'pdv') and payment_status in ('paid', 'refunded'))),
  add constraint orders_external_display_code_check
    check (external_display_code is null or length(external_display_code) between 1 and 40);

-- A taxa cobrada do cliente pelo canal entra no total; a comissão do canal não entra.
do $$
declare
  v_name text;
begin
  for v_name in
    select c.conname from pg_constraint c
    where c.conrelid = 'pedidos.orders'::regclass and c.contype = 'c'
      and pg_get_constraintdef(c.oid) like '%total_cents = %'
  loop
    execute format('alter table pedidos.orders drop constraint %I', v_name);
  end loop;
end;
$$;
alter table pedidos.orders add constraint orders_total_check
  check (total_cents = subtotal_cents + delivery_fee_cents + additional_fee_cents - discount_cents);

-- Pedido externo não pode se perder por falta de cardápio publicado aqui.
alter table pedidos.orders alter column menu_version_id drop not null;
alter table pedidos.orders add constraint orders_menu_version_required_check
  check (menu_version_id is not null or channel not in ('own_site', 'pdv'));

-- Pedidos de PDV já gravados. Os novos são marcados pelo trigger da seção 6.
alter table pedidos.orders disable trigger user;
update pedidos.orders o
set channel = 'pdv'
where exists (
  select 1 from pedidos.order_status_history h
  where h.order_id = o.id and h.from_status is null and h.metadata ->> 'source' = 'pdv'
);
alter table pedidos.orders enable trigger user;

create index if not exists orders_external_channel_idx
  on pedidos.orders (restaurant_id, channel, created_at desc)
  where channel not in ('own_site', 'pdv');

-- Coluna nova em orders é invisível para authenticated sem este grant (20261023143070).
grant select (channel, additional_fee_cents, channel_fee_cents, paid_on_channel, external_display_code)
  on table pedidos.orders to authenticated;

-- Pedido já aceito pelo canal não pode ser recusado pelo limite do plano. Ele continua
-- contando no uso do mês, então o limite segue valendo para o site próprio e o PDV.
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

-- ---------------------------------------------------------------------------
-- 2. Conexão da loja com o canal.
-- ---------------------------------------------------------------------------
alter table pedidos.channel_connections
  add column if not exists external_merchant_id text,
  add column if not exists store_state text not null default 'unknown',
  add column if not exists store_state_at timestamptz,
  add column if not exists last_polled_at timestamptz,
  add column if not exists last_error text;

alter table pedidos.channel_connections
  add constraint channel_connections_code_check check (channel_code in ('ifood', '99food')),
  add constraint channel_connections_store_state_check
    check (store_state in ('unknown', 'open', 'paused', 'closed', 'error')),
  add constraint channel_connections_merchant_check
    check (external_merchant_id is null or length(external_merchant_id) between 1 and 120),
  add constraint channel_connections_no_secret_check
    check (not (configuration ?| array[
      'access_token', 'refresh_token', 'client_secret', 'client_id', 'secret', 'token', 'password', 'api_key'
    ]));

-- Duas lojas não podem responder pelo mesmo merchant do canal.
create unique index if not exists channel_connections_merchant_uniq
  on pedidos.channel_connections (channel_code, external_merchant_id)
  where external_merchant_id is not null;

-- ---------------------------------------------------------------------------
-- 3. Vínculo do pedido externo.
-- ---------------------------------------------------------------------------
alter table pedidos.external_order_links
  add column if not exists connection_id uuid references pedidos.channel_connections(id),
  add column if not exists display_code text,
  add column if not exists external_status text,
  add column if not exists external_status_at timestamptz,
  add column if not exists confirm_deadline_at timestamptz,
  add column if not exists scheduled_for timestamptz,
  add column if not exists delivered_by text,
  add column if not exists prepaid_cents bigint not null default 0,
  add column if not exists pending_cents bigint not null default 0,
  add column if not exists payload_hash text,
  add column if not exists cancellation_state text not null default 'none',
  add column if not exists cancellation_reason_code text,
  add column if not exists cancellation_reasons jsonb not null default '[]'::jsonb,
  add column if not exists needs_review text,
  add column if not exists updated_at timestamptz not null default now();

alter table pedidos.external_order_links
  drop constraint if exists external_order_links_channel_code_external_order_id_key;
alter table pedidos.external_order_links
  add constraint external_order_links_scope_uniq unique (restaurant_id, channel_code, external_order_id),
  add constraint external_order_links_order_uniq unique (order_id),
  add constraint external_order_links_delivered_by_check
    check (delivered_by is null or delivered_by in ('channel', 'merchant')),
  add constraint external_order_links_cents_check check (prepaid_cents >= 0 and pending_cents >= 0),
  add constraint external_order_links_cancellation_check
    check (cancellation_state in ('none', 'requested', 'failed', 'cancelled')),
  add constraint external_order_links_reasons_check check (jsonb_typeof(cancellation_reasons) = 'array');

create index if not exists external_order_links_connection_idx
  on pedidos.external_order_links (connection_id);
create index if not exists external_order_links_deadline_idx
  on pedidos.external_order_links (restaurant_id, confirm_deadline_at)
  where confirm_deadline_at is not null;

-- ---------------------------------------------------------------------------
-- 4. Caixa de entrada de eventos do canal. Persistir aqui libera o ack.
-- ---------------------------------------------------------------------------
create table pedidos_private.channel_event_inbox (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  connection_id uuid not null references pedidos.channel_connections(id),
  channel_code text not null,
  external_event_id text not null check (length(external_event_id) between 1 and 200),
  external_order_id text check (external_order_id is null or length(external_order_id) between 1 and 200),
  event_type text not null check (event_type in (
    'order.placed', 'order.confirmed', 'order.preparing', 'order.ready', 'order.dispatched',
    'order.concluded', 'order.cancelled', 'order.cancellation_requested',
    'order.cancellation_failed', 'other'
  )),
  external_status text,
  occurred_at timestamptz,
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'received'
    check (status in ('received', 'processing', 'processed', 'ignored', 'dead_letter')),
  attempts integer not null default 0 check (attempts >= 0),
  available_at timestamptz not null default now(),
  last_error text,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  unique (connection_id, external_event_id)
);
create index channel_event_inbox_claim_idx
  on pedidos_private.channel_event_inbox (available_at, received_at)
  where status in ('received', 'processing');
create index channel_event_inbox_restaurant_idx on pedidos_private.channel_event_inbox (restaurant_id, received_at desc);
create index channel_event_inbox_tenant_idx on pedidos_private.channel_event_inbox (tenant_id);
alter table pedidos_private.channel_event_inbox enable row level security;
alter table pedidos_private.channel_event_inbox force row level security;
revoke all on pedidos_private.channel_event_inbox from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Contato do pedido externo. Só por RPC auditada; apagado em purge_after.
-- ---------------------------------------------------------------------------
create table pedidos_private.channel_order_contacts (
  order_id uuid primary key references pedidos.orders(id),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  channel_code text not null,
  phone text check (phone is null or length(phone) between 4 and 40),
  localizer text check (localizer is null or length(localizer) between 1 and 40),
  localizer_expires_at timestamptz,
  purge_after timestamptz not null,
  created_at timestamptz not null default now()
);
create index channel_order_contacts_purge_idx on pedidos_private.channel_order_contacts (purge_after);
create index channel_order_contacts_restaurant_idx on pedidos_private.channel_order_contacts (restaurant_id);
create index channel_order_contacts_tenant_idx on pedidos_private.channel_order_contacts (tenant_id);
alter table pedidos_private.channel_order_contacts enable row level security;
alter table pedidos_private.channel_order_contacts force row level security;
revoke all on pedidos_private.channel_order_contacts from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Trigger de histórico: uma regra para as três consequências.
--    * pedido criado no PDV ganha channel = 'pdv' (mobipedidos_persist_order não muda);
--    * operador não cancela pedido externo direto: o cancelamento é do canal;
--    * transição local de pedido externo vira comando de saída no outbox, na mesma
--      transação. Transição vinda do canal tem source 'channel:*' e não ecoa.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_channel_on_history()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source text := coalesce(new.metadata ->> 'source', '');
  v_order pedidos.orders%rowtype;
  v_link pedidos.external_order_links%rowtype;
  v_command text;
begin
  if new.from_status is null then
    if v_source = 'pdv' then
      update pedidos.orders set channel = 'pdv' where id = new.order_id;
    end if;
    return null;
  end if;

  if v_source like 'channel:%' then
    return null;
  end if;

  select o.* into v_order from pedidos.orders o where o.id = new.order_id;
  if v_order.channel in ('own_site', 'pdv') then
    return null;
  end if;

  if new.to_status = 'cancelled' then
    raise exception 'MP-CHANNEL-409-CANCEL_VIA_CHANNEL' using errcode = 'P0001';
  end if;

  v_command := case new.to_status
    when 'confirmed' then 'confirm'
    when 'preparing' then 'start_preparation'
    when 'ready' then 'ready'
    when 'out_for_delivery' then 'dispatch'
  end;
  if v_command is null then
    return null;
  end if;

  select l.* into v_link from pedidos.external_order_links l where l.order_id = new.order_id;
  if not found then
    return null;
  end if;

  perform pedidos_private.mobipedidos_enqueue(
    v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.channel.command.v1', v_order.id,
    jsonb_build_object(
      'channel', v_order.channel,
      'connection_id', v_link.connection_id,
      'order_id', v_order.id,
      'external_order_id', v_link.external_order_id,
      'command', v_command,
      'order_version', v_order.version,
      'event_version', 1
    )
  );
  return null;
end;
$$;
revoke all on function pedidos_private.mobipedidos_channel_on_history() from public, anon, authenticated, service_role;

create trigger order_status_history_channel
  after insert on pedidos.order_status_history
  for each row execute function pedidos_private.mobipedidos_channel_on_history();

-- ---------------------------------------------------------------------------
-- 7. SKU estável. O id de produto muda a cada publicação; o sku não muda.
--    Rascunho herda por origin_id. Importação JSON (sem origin_id) herda do produto
--    publicado de mesmo nome, se houver um só. Opção de importação ganha sku novo.
-- ---------------------------------------------------------------------------
alter table pedidos.products add column if not exists sku uuid;
alter table pedidos.modifier_options add column if not exists sku uuid;

-- Linhas publicadas são imutáveis pelos guards; a carga inicial os desliga só aqui.
alter table pedidos.products disable trigger user;
with recursive lineage as (
  select p.id, gen_random_uuid() as sku
  from pedidos.products p
  where p.origin_id is null or not exists (select 1 from pedidos.products q where q.id = p.origin_id)
  union all
  select p.id, l.sku
  from pedidos.products p
  join lineage l on p.origin_id = l.id
)
update pedidos.products p set sku = l.sku from lineage l where p.id = l.id;
alter table pedidos.products enable trigger user;

alter table pedidos.modifier_options disable trigger user;
with recursive lineage as (
  select o.id, gen_random_uuid() as sku
  from pedidos.modifier_options o
  where o.origin_id is null or not exists (select 1 from pedidos.modifier_options q where q.id = o.origin_id)
  union all
  select o.id, l.sku
  from pedidos.modifier_options o
  join lineage l on o.origin_id = l.id
)
update pedidos.modifier_options o set sku = l.sku from lineage l where o.id = l.id;
alter table pedidos.modifier_options enable trigger user;

create or replace function pedidos_private.mobipedidos_product_stable_sku()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_current uuid;
begin
  if new.sku is not null then
    return new;
  end if;
  if new.origin_id is not null then
    select p.sku into new.sku from pedidos.products p where p.id = new.origin_id;
  else
    v_current := pedidos_private.mobipedidos_current_menu_version(new.restaurant_id);
    select min(p.sku::text)::uuid into new.sku
    from pedidos.products p
    where p.menu_version_id = v_current
      and lower(p.name) = lower(new.name)
      and not exists (
        select 1 from pedidos.products q
        where q.menu_version_id = new.menu_version_id and q.sku = p.sku
      )
    having count(*) = 1;
  end if;
  new.sku := coalesce(new.sku, gen_random_uuid());
  return new;
end;
$$;
revoke all on function pedidos_private.mobipedidos_product_stable_sku() from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_option_stable_sku()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.sku is null and new.origin_id is not null then
    select o.sku into new.sku from pedidos.modifier_options o where o.id = new.origin_id;
  end if;
  new.sku := coalesce(new.sku, gen_random_uuid());
  return new;
end;
$$;
revoke all on function pedidos_private.mobipedidos_option_stable_sku() from public, anon, authenticated, service_role;

create trigger products_stable_sku
  before insert on pedidos.products
  for each row execute function pedidos_private.mobipedidos_product_stable_sku();
create trigger modifier_options_stable_sku
  before insert on pedidos.modifier_options
  for each row execute function pedidos_private.mobipedidos_option_stable_sku();

alter table pedidos.products alter column sku set not null;
alter table pedidos.modifier_options alter column sku set not null;
create unique index if not exists products_version_sku_uniq on pedidos.products (menu_version_id, sku);
create index if not exists products_restaurant_sku_idx on pedidos.products (restaurant_id, sku);

-- ---------------------------------------------------------------------------
-- 8. Flags. Nascem desligadas.
-- ---------------------------------------------------------------------------
insert into pedidos_private.runtime_flags (key, enabled) values
  ('channels_ingest_enabled', false),
  ('channels_connect_enabled', false)
on conflict (key) do nothing;

commit;
