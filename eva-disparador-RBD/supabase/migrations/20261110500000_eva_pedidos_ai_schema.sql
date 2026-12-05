-- MobiPedidos: IA de cardápio no WhatsApp (Trem 2, frente banco). Tabelas e canal 'whatsapp'.
--
-- * pedidos.ai_agent_settings: liga/desliga da IA, tom, saudação e mensagem de humano por loja.
--   Leitura e escrita só por RPC (20261110500100). Nasce desligada (enabled = false).
-- * pedidos_private.ai_conversations: estado da conversa por (device, telefone): modo ai/human,
--   carrinho em rascunho e a última cotação. PII curta: purge 7 dias depois da última atividade.
-- * pedidos.ai_usage_monthly: uso do mês (calendário no fuso da loja) para o uso justo de 1.000
--   pedidos IA. Sem PII. O aviso é da tela; o banco não bloqueia.
-- * Canal: orders.channel aceita 'whatsapp'. O pedido da IA passa pelo create_order do site
--   (cardápio publicado, preço do servidor, limite do plano), então 'whatsapp' entra nas regras
--   do canal próprio: exige menu_version_id e não pode ser "pago no canal".
-- * Gatilho de canal (mobipedidos_channel_on_history, 20261110140000): 'whatsapp' é canal próprio.
--   Sem isso, o cancelamento pelo lojista de pedido do WhatsApp cairia em
--   MP-CHANNEL-409-CANCEL_VIA_CHANNEL (regra de iFood/99Food). É a única mudança no corpo: a lista
--   ('own_site', 'pdv') ganha 'whatsapp'. Função de gatilho não tem como virar wrapper.
--
-- Fail closed: nenhuma loja tem a capability mobipedidos.ai_orders até a F6 (cobrança) gravar no
-- entitlement_cache; sem ela e sem enabled, nenhuma RPC da IA cria pedido.
-- dono: Diretoria (Ederson) liga EVA_PEDIDOS_AI_ENABLED e as capabilities pela cobrança.
-- Rollback: forward-fix. As tabelas são novas e podem ficar vazias; voltar os três checks de
-- orders.channel sem 'whatsapp' só depois de não haver pedido com esse canal.
-- Não aplicar em produção sem o dono.
-- padrao-eva: nome-livre gatilho de canal mantém o nome de 20261110140000 (mobipedidos_*).
-- SECURITY DEFINER (justificativa): gatilho de canal lê pedidos.orders e grava o outbox com search_path vazio, como em 20261110140000.
begin;

-- ---------------------------------------------------------------------------
-- 1. Configuração da IA por loja.
-- ---------------------------------------------------------------------------
create table if not exists pedidos.ai_agent_settings (
  restaurant_id uuid primary key references pedidos.restaurants(id) on delete cascade,
  enabled boolean not null default false,
  tone text not null default 'amigavel' check (tone in ('amigavel', 'direto', 'formal')),
  greeting text check (greeting is null or length(greeting) <= 300),
  handoff_message text check (handoff_message is null or length(handoff_message) <= 300),
  upsell_enabled boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table pedidos.ai_agent_settings enable row level security;
alter table pedidos.ai_agent_settings force row level security;
revoke all on table pedidos.ai_agent_settings from public, anon, authenticated;
drop policy if exists ai_agent_settings_service_only on pedidos.ai_agent_settings;
create policy ai_agent_settings_service_only on pedidos.ai_agent_settings
  for all to service_role using (true) with check (true);

drop trigger if exists ai_agent_settings_updated_at on pedidos.ai_agent_settings;
create trigger ai_agent_settings_updated_at
  before update on pedidos.ai_agent_settings
  for each row execute function pedidos.set_updated_at();

-- ---------------------------------------------------------------------------
-- 2. Conversa (PII curta).
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.ai_conversations (
  device_id uuid not null,
  phone_e164 text not null check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  mode text not null default 'ai' check (mode in ('ai', 'human')),
  human_until timestamptz,
  cart jsonb check (cart is null or (jsonb_typeof(cart) = 'object' and octet_length(cart::text) <= 32768)),
  cart_menu_version_id uuid,
  last_quote jsonb check (last_quote is null or (jsonb_typeof(last_quote) = 'object' and octet_length(last_quote::text) <= 16384)),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  purge_after timestamptz not null default (now() + interval '7 days'),
  primary key (device_id, phone_e164)
);

create index if not exists ai_conversations_purge_idx on pedidos_private.ai_conversations (purge_after);
create index if not exists ai_conversations_restaurant_idx on pedidos_private.ai_conversations (restaurant_id, phone_e164);

alter table pedidos_private.ai_conversations enable row level security;
revoke all on table pedidos_private.ai_conversations from public, anon, authenticated;
drop policy if exists ai_conversations_service_only on pedidos_private.ai_conversations;
create policy ai_conversations_service_only on pedidos_private.ai_conversations
  for all to service_role using (true) with check (true);

-- ---------------------------------------------------------------------------
-- 3. Uso do mês (sem PII).
-- ---------------------------------------------------------------------------
create table if not exists pedidos.ai_usage_monthly (
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  month date not null check (extract(day from month) = 1),
  ai_orders integer not null default 0 check (ai_orders >= 0),
  ai_conversations integer not null default 0 check (ai_conversations >= 0),
  audio_seconds integer not null default 0 check (audio_seconds >= 0),
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, month)
);

alter table pedidos.ai_usage_monthly enable row level security;
alter table pedidos.ai_usage_monthly force row level security;
revoke all on table pedidos.ai_usage_monthly from public, anon, authenticated;
drop policy if exists ai_usage_monthly_service_only on pedidos.ai_usage_monthly;
create policy ai_usage_monthly_service_only on pedidos.ai_usage_monthly
  for all to service_role using (true) with check (true);

-- ---------------------------------------------------------------------------
-- 4. Canal 'whatsapp' no pedido (regras do canal próprio).
-- ---------------------------------------------------------------------------
alter table pedidos.orders drop constraint if exists orders_channel_check;
alter table pedidos.orders add constraint orders_channel_check
  check (channel in ('own_site', 'pdv', 'ifood', '99food', 'whatsapp'));

alter table pedidos.orders drop constraint if exists orders_paid_on_channel_check;
alter table pedidos.orders add constraint orders_paid_on_channel_check
  check (not paid_on_channel or (channel not in ('own_site', 'pdv', 'whatsapp') and payment_status in ('paid', 'refunded')));

alter table pedidos.orders drop constraint if exists orders_menu_version_required_check;
alter table pedidos.orders add constraint orders_menu_version_required_check
  check (menu_version_id is not null or channel not in ('own_site', 'pdv', 'whatsapp'));

-- ---------------------------------------------------------------------------
-- 5. Gatilho de canal: 'whatsapp' é canal próprio (corpo de 20261110140000, só a lista muda).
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
  if v_order.channel in ('own_site', 'pdv', 'whatsapp') then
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

commit;
