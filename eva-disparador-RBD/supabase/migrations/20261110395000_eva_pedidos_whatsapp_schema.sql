-- MobiPedidos: robô WhatsApp básico (Trem 1, frente banco). Tabelas, config dos links e capability.
--
-- * pedidos.whatsapp_connections: a conexão por QR (UAZAPI) da loja. Leitura e escrita só por RPC
--   (20261110395100). A linha nasce 'disconnected' quando o dono aceita o termo (settings_set).
-- * pedidos_private.whatsapp_menu_replies: última resposta com o cardápio (janela de 12 h, depois purge).
-- * pedidos_private.order_notify_contacts: telefone E.164 de quem aceitou avisos no checkout.
--   Retenção: 72 h da criação ou 24 h depois do status terminal, o que vier primeiro (purge).
-- * pedidos_private.whatsapp_opt_outs: quem respondeu SAIR, por loja.
-- * pedidos.whatsapp_notifications: um aviso por evento do outbox (event_id = pedidos_private.outbox_events.id,
--   que é o internal.outbox_events do MP). Um aviso de cada tipo por pedido. last_error sem PII.
-- * Config dos links: pedidos_private.runtime_flags key 'mobipedidos_public_links', value.base_url.
--   Não existia config de URL pública no banco; o domínio é o mesmo de src/lib/eva/mobipedidos-backoffice.ts.
-- * Capability mobipedidos.whatsapp_notify nos planos FREE, COMPLETO e IA e no entitlement_cache.
--   Linha com capabilities vazio não recebe a chave: o gate trata vazio como "tudo liberado" e uma
--   chave sozinha passaria a negar PDV, caixa, KDS e despacho.
--
-- Fail closed: nada é enviado sem a edge pedidos-whatsapp (env EVA_PEDIDOS_WHATSAPP_ENABLED) gravar
-- uma conexão 'connected'. Sem conexão, o checkout não grava telefone e o claim não devolve nada.
-- dono: Diretoria (Ederson) liga e desliga EVA_PEDIDOS_WHATSAPP_ENABLED e define base_url.
-- Rollback: forward-fix. Tirar a chave mobipedidos.whatsapp_notify das duas fontes desliga o recurso;
-- as tabelas são novas e podem ficar vazias.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Conexão da loja.
-- ---------------------------------------------------------------------------
create table if not exists pedidos.whatsapp_connections (
  restaurant_id uuid primary key references pedidos.restaurants(id) on delete cascade,
  empresa_id uuid,
  device_id uuid,
  status text check (status in ('pending_qr', 'connected', 'disconnected', 'paused')),
  bot_enabled boolean not null default true,
  menu_reply_enabled boolean not null default true,
  risk_terms_accepted_at timestamptz,
  last_status_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists whatsapp_connections_device_uidx
  on pedidos.whatsapp_connections (device_id) where device_id is not null;

alter table pedidos.whatsapp_connections enable row level security;
alter table pedidos.whatsapp_connections force row level security;
revoke all on table pedidos.whatsapp_connections from public, anon, authenticated;
drop policy if exists whatsapp_connections_service_only on pedidos.whatsapp_connections;
create policy whatsapp_connections_service_only on pedidos.whatsapp_connections
  for all to service_role using (true) with check (true);

drop trigger if exists whatsapp_connections_updated_at on pedidos.whatsapp_connections;
create trigger whatsapp_connections_updated_at
  before update on pedidos.whatsapp_connections
  for each row execute function pedidos.set_updated_at();

-- ---------------------------------------------------------------------------
-- 2. Contato do aviso (PII, retenção curta).
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.order_notify_contacts (
  order_id uuid primary key references pedidos.orders(id) on delete cascade,
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  phone_e164 text not null check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  opt_in_at timestamptz not null default now(),
  purge_after timestamptz not null
);

create index if not exists order_notify_contacts_purge_idx on pedidos_private.order_notify_contacts (purge_after);
create index if not exists order_notify_contacts_phone_idx on pedidos_private.order_notify_contacts (restaurant_id, phone_e164);

alter table pedidos_private.order_notify_contacts enable row level security;
revoke all on table pedidos_private.order_notify_contacts from public, anon, authenticated;
drop policy if exists order_notify_contacts_service_only on pedidos_private.order_notify_contacts;
create policy order_notify_contacts_service_only on pedidos_private.order_notify_contacts
  for all to service_role using (true) with check (true);

-- ---------------------------------------------------------------------------
-- 3. Opt-out (SAIR).
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.whatsapp_opt_outs (
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  phone_e164 text not null check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  created_at timestamptz not null default now(),
  primary key (restaurant_id, phone_e164)
);

alter table pedidos_private.whatsapp_opt_outs enable row level security;
revoke all on table pedidos_private.whatsapp_opt_outs from public, anon, authenticated;
drop policy if exists whatsapp_opt_outs_service_only on pedidos_private.whatsapp_opt_outs;
create policy whatsapp_opt_outs_service_only on pedidos_private.whatsapp_opt_outs
  for all to service_role using (true) with check (true);

-- 3b. Resposta com o link do cardápio: 1 vez por janela por contato. Apagado ao fim da janela.
create table if not exists pedidos_private.whatsapp_menu_replies (
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  phone_e164 text not null check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  replied_at timestamptz not null default now(),
  purge_after timestamptz not null,
  primary key (restaurant_id, phone_e164)
);

create index if not exists whatsapp_menu_replies_purge_idx on pedidos_private.whatsapp_menu_replies (purge_after);

alter table pedidos_private.whatsapp_menu_replies enable row level security;
revoke all on table pedidos_private.whatsapp_menu_replies from public, anon, authenticated;
drop policy if exists whatsapp_menu_replies_service_only on pedidos_private.whatsapp_menu_replies;
create policy whatsapp_menu_replies_service_only on pedidos_private.whatsapp_menu_replies
  for all to service_role using (true) with check (true);

-- ---------------------------------------------------------------------------
-- 4. Avisos (fila do worker). Sem PII.
-- ---------------------------------------------------------------------------
create table if not exists pedidos.whatsapp_notifications (
  event_id uuid primary key references pedidos_private.outbox_events(id),
  order_id uuid not null references pedidos.orders(id) on delete cascade,
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  kind text not null check (kind in ('received', 'on_the_way', 'ready_for_pickup', 'done', 'cancelled')),
  state text not null default 'queued' check (state in ('queued', 'sending', 'sent', 'failed', 'skipped')),
  attempts integer not null default 0 check (attempts between 0 and 5),
  last_error text check (last_error is null or length(last_error) <= 120),
  locked_until timestamptz,
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  unique (order_id, kind)
);

create index if not exists whatsapp_notifications_pending_idx
  on pedidos.whatsapp_notifications (locked_until, created_at)
  where state in ('queued', 'sending', 'failed');
create index if not exists whatsapp_notifications_restaurant_idx
  on pedidos.whatsapp_notifications (restaurant_id, created_at);

alter table pedidos.whatsapp_notifications enable row level security;
alter table pedidos.whatsapp_notifications force row level security;
revoke all on table pedidos.whatsapp_notifications from public, anon, authenticated;
drop policy if exists whatsapp_notifications_service_only on pedidos.whatsapp_notifications;
create policy whatsapp_notifications_service_only on pedidos.whatsapp_notifications
  for all to service_role using (true) with check (true);

-- ---------------------------------------------------------------------------
-- 5. Base dos links públicos (rastreio e cardápio).
-- ---------------------------------------------------------------------------
insert into pedidos_private.runtime_flags (key, enabled, value)
values ('mobipedidos_public_links', true, '{"base_url": "https://pedidos.yattatecnologia.com"}'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 6. Capability no catálogo e nas lojas que já existem.
-- ---------------------------------------------------------------------------
update public.eva_product_plans plan
set metadata = jsonb_set(
      plan.metadata, '{featureFlags}',
      coalesce(plan.metadata -> 'featureFlags', '{}'::jsonb) || jsonb_build_object('mobipedidos.whatsapp_notify', true),
      true)
from public.eva_products product
where product.id = plan.product_id
  and product.code = 'MOBIPEDIDOS'
  and plan.code in ('FREE', 'COMPLETO', 'IA');

with changed as (
  update pedidos.entitlement_cache e
  set capabilities = e.capabilities || jsonb_build_object('mobipedidos.whatsapp_notify', true),
      source_version = e.source_version + 1,
      updated_at = now()
  where e.product_code = 'MOBIPEDIDOS'
    and e.capabilities <> '{}'::jsonb
    and (e.capabilities -> 'mobipedidos.whatsapp_notify') is distinct from 'true'::jsonb
  returning e.tenant_id, e.restaurant_id, e.capabilities ->> 'plan_code' as plan_code
)
insert into pedidos_private.audit_log (tenant_id, restaurant_id, action, entity_type, entity_id, before_data, after_data)
select c.tenant_id, c.restaurant_id, 'eva.plan', 'restaurant', c.restaurant_id,
  jsonb_build_object('plan_code', c.plan_code),
  jsonb_build_object('plan_code', c.plan_code, 'capabilities_backfill', '20261110395000')
from changed c;

commit;
