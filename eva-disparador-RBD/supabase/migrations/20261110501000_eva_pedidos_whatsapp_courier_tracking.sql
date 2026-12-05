-- MobiPedidos: rastreio do entregador FreeMobi no aviso de WhatsApp (Trem 1, frente F8).
--
-- * on_the_way: quando o pedido tem despacho externo (delivery_dispatches, provider freemobi) com
--   tracking_url https válido, o claim devolve courier_tracking_url e eta_minutes (no fim do retorno)
--   e o worker acrescenta "Acompanhe o entregador em tempo real: ..." e a ETA ao texto.
-- * courier_tracking: se o tracking_url chega DEPOIS de o aviso on_the_way já ter sido enviado (ou estar
--   em envio), o gatilho em delivery_dispatches registra um evento 'mobipedidos.order.courier_tracking.v1'
--   (já 'delivered' no outbox: nenhum outro consumidor o processa) e o claim gera um aviso extra,
--   uma única vez por pedido (unique (order_id, kind)).
-- * URL válida = https, sem espaço/controle, sem credencial (user:senha@), host presente, até 500 caracteres.
--   Mesma regra de safeTrackingUrl do front (pedidosfreemobi).
-- * O gatilho nunca falha o despacho: bloco com exception.
-- * O claim muda de tipo de retorno (2 colunas novas no fim): drop + create e novos GRANTs (só service_role).
-- Rollback: forward-fix. Redefinir o claim sem as colunas, drop do gatilho/funções novas e do kind no check.
-- padrao-eva: nome-livre pedidos.whatsapp_notify_claim fixado no contrato do Trem 1.
-- SECURITY DEFINER (justificativa): lê tabelas privadas de contato/fila; search_path vazio, nomes qualificados, EXECUTE só service_role.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Kind novo.
-- ---------------------------------------------------------------------------
alter table pedidos.whatsapp_notifications drop constraint if exists whatsapp_notifications_kind_check;
alter table pedidos.whatsapp_notifications add constraint whatsapp_notifications_kind_check
  check (kind in ('received', 'on_the_way', 'ready_for_pickup', 'done', 'cancelled', 'courier_tracking'));

create or replace function pedidos_private.mobipedidos_whatsapp_kind(p_event_type text, p_order_type text)
returns text
language sql immutable security definer set search_path = ''
as $$
  select case p_event_type
    when 'mobipedidos.order.confirmed.v1' then 'received'
    when 'mobipedidos.order.out_for_delivery.v1' then 'on_the_way'
    when 'mobipedidos.order.ready.v1' then case when p_order_type = 'pickup' then 'ready_for_pickup' end
    when 'mobipedidos.order.completed.v1' then 'done'
    when 'mobipedidos.order.cancelled.v1' then 'cancelled'
    when 'mobipedidos.order.courier_tracking.v1' then case when p_order_type = 'delivery' then 'courier_tracking' end
  end;
$$;

-- ---------------------------------------------------------------------------
-- 2. URL de rastreio válida (só https).
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_safe_tracking_url(p_url text)
returns text
language sql immutable set search_path = ''
as $$
  select case
    when p_url is not null
     and length(p_url) <= 500
     and p_url ~ '^https://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]{1,5})?([/?#][^[:space:][:cntrl:]]*)?$'
    then p_url
  end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Gatilho: tracking_url que chega depois do aviso on_the_way.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_whatsapp_courier_tracking_event()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_payload jsonb;
begin
  begin
    if new.provider is distinct from 'freemobi'
       or pedidos_private.mobipedidos_safe_tracking_url(new.tracking_url) is null
       or new.state in ('rejected', 'cancelled', 'request_failed', 'returned', 'finished') then
      return new;
    end if;
    if tg_op = 'UPDATE' and pedidos_private.mobipedidos_safe_tracking_url(old.tracking_url) is not null then
      return new;
    end if;
    -- Outra tentativa já tinha link válido: o aviso on_the_way já o levou.
    if exists (select 1 from pedidos.delivery_dispatches d
               where d.order_id = new.order_id and d.id <> new.id
                 and pedidos_private.mobipedidos_safe_tracking_url(d.tracking_url) is not null) then
      return new;
    end if;
    -- Só quando o on_the_way já saiu (ou está saindo) sem o link. Se ainda não foi pedido ao claim,
    -- o próprio claim leva o link.
    if not exists (select 1 from pedidos.whatsapp_notifications n
                   where n.order_id = new.order_id and n.kind = 'on_the_way' and n.state in ('sending', 'sent'))
       or exists (select 1 from pedidos.whatsapp_notifications n
                  where n.order_id = new.order_id and n.kind = 'courier_tracking')
       or not exists (select 1 from pedidos_private.order_notify_contacts c where c.order_id = new.order_id) then
      return new;
    end if;
    v_payload := jsonb_build_object('order_id', new.order_id, 'dispatch_id', new.id, 'event_version', 1);
    insert into pedidos_private.outbox_events (
      tenant_id, restaurant_id, event_type, aggregate_type, aggregate_id, payload, payload_hash, status, delivered_at
    ) values (
      new.tenant_id, new.restaurant_id, 'mobipedidos.order.courier_tracking.v1', 'order', new.order_id,
      v_payload, pedidos_private.mobipedidos_sha256(v_payload::text), 'delivered', now()
    );
  exception when others then
    -- O despacho nunca falha por causa do aviso.
    null;
  end;
  return new;
end;
$$;

revoke all on function pedidos_private.mobipedidos_whatsapp_courier_tracking_event() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_safe_tracking_url(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_whatsapp_kind(text, text) from public, anon, authenticated, service_role;

drop trigger if exists delivery_dispatches_whatsapp_courier_tracking on pedidos.delivery_dispatches;
create trigger delivery_dispatches_whatsapp_courier_tracking
  after insert or update of tracking_url on pedidos.delivery_dispatches
  for each row execute function pedidos_private.mobipedidos_whatsapp_courier_tracking_event();

-- ---------------------------------------------------------------------------
-- 4. Claim com courier_tracking_url e eta_minutes (colunas novas no fim).
-- ---------------------------------------------------------------------------
drop function if exists pedidos.whatsapp_notify_claim(integer);
create function pedidos.whatsapp_notify_claim(p_limit integer default 20)
returns table (
  event_id uuid,
  order_id uuid,
  restaurant_id uuid,
  empresa_id uuid,
  device_id uuid,
  kind text,
  phone_e164 text,
  order_number text,
  store_name text,
  tracking_url text,
  store_menu_url text,
  customer_first_name text,
  is_first_notice boolean,
  attempts integer,
  courier_tracking_url text,
  eta_minutes integer
)
language plpgsql security definer set search_path = ''
as $$
#variable_conflict use_column
declare
  v_limit integer := least(greatest(coalesce(p_limit, 20), 1), 100);
  v_n pedidos.whatsapp_notifications%rowtype;
  v_contact pedidos_private.order_notify_contacts%rowtype;
  v_conn pedidos.whatsapp_connections%rowtype;
  v_order pedidos.orders%rowtype;
  v_event_at timestamptz;
  v_reason text;
  v_base text := pedidos_private.mobipedidos_public_base_url();
  v_slug text;
  v_store text;
  v_first text;
  v_courier_url text;
  v_eta integer;
begin
  -- Eventos novos dos pedidos com contato viram linha 'queued' (dedupe pelo event_id e por tipo).
  insert into pedidos.whatsapp_notifications (event_id, order_id, restaurant_id, kind, state)
  select e.id, c.order_id, c.restaurant_id, k.kind, 'queued'
  from pedidos_private.order_notify_contacts c
  join pedidos.orders o on o.id = c.order_id
  join pedidos_private.outbox_events e on e.aggregate_id = c.order_id and e.restaurant_id = c.restaurant_id
  cross join lateral (select pedidos_private.mobipedidos_whatsapp_kind(e.event_type, o.order_type::text) as kind) k
  where k.kind is not null
    and not exists (select 1 from pedidos.whatsapp_notifications x where x.event_id = e.id)
  order by e.created_at
  limit 500
  on conflict do nothing;

  for v_n in
    select n.* from pedidos.whatsapp_notifications n
    where (n.state = 'queued' or (n.state in ('sending', 'failed') and n.attempts < 5) or n.state = 'sending')
      and (n.locked_until is null or n.locked_until <= now())
    order by n.created_at, n.event_id
    limit v_limit
    for update skip locked
  loop
    if v_n.attempts >= 5 then
      update pedidos.whatsapp_notifications n
      set state = 'failed', locked_until = null, last_error = coalesce(n.last_error, 'max_attempts')
      where n.event_id = v_n.event_id;
      continue;
    end if;

    v_reason := null;
    v_courier_url := null;
    v_eta := null;
    select c.* into v_contact from pedidos_private.order_notify_contacts c where c.order_id = v_n.order_id;
    select w.* into v_conn from pedidos.whatsapp_connections w where w.restaurant_id = v_n.restaurant_id;
    select e.created_at into v_event_at from pedidos_private.outbox_events e where e.id = v_n.event_id;
    select o.* into v_order from pedidos.orders o where o.id = v_n.order_id;

    if v_n.kind in ('on_the_way', 'courier_tracking') then
      select pedidos_private.mobipedidos_safe_tracking_url(d.tracking_url),
             case when d.eta_minutes between 1 and 600 then d.eta_minutes end
        into v_courier_url, v_eta
      from pedidos.delivery_dispatches d
      where d.order_id = v_n.order_id and d.provider = 'freemobi'
        and d.state not in ('rejected', 'cancelled', 'request_failed', 'returned', 'finished')
        and pedidos_private.mobipedidos_safe_tracking_url(d.tracking_url) is not null
      order by d.attempt_no desc
      limit 1;
    end if;

    if v_contact.order_id is null then
      v_reason := 'no_contact';
    elsif exists (select 1 from pedidos_private.whatsapp_opt_outs x
                  where x.restaurant_id = v_n.restaurant_id and x.phone_e164 = v_contact.phone_e164) then
      v_reason := 'opted_out';
    elsif v_conn.restaurant_id is null or v_conn.status is distinct from 'connected' or v_conn.device_id is null then
      v_reason := 'not_connected';
    elsif not v_conn.bot_enabled then
      v_reason := 'bot_disabled';
    elsif not pedidos_private.has_capability(v_n.restaurant_id, 'mobipedidos.whatsapp_notify') then
      v_reason := 'capability_disabled';
    elsif v_event_at < now() - interval '6 hours' then
      v_reason := 'stale';
    elsif v_n.kind = 'courier_tracking' and v_courier_url is null then
      v_reason := 'no_tracking';
    elsif v_n.kind = 'courier_tracking' and v_order.status in ('completed', 'cancelled') then
      v_reason := 'order_closed';
    end if;

    if v_reason is not null then
      update pedidos.whatsapp_notifications n
      set state = 'skipped', locked_until = null, last_error = v_reason
      where n.event_id = v_n.event_id;
      continue;
    end if;

    update pedidos.whatsapp_notifications n
    set state = 'sending', attempts = n.attempts + 1, locked_until = now() + interval '10 minutes'
    where n.event_id = v_n.event_id;

    select r.slug, r.name into v_slug, v_store from pedidos.restaurants r where r.id = v_n.restaurant_id;
    v_first := nullif(split_part(btrim(coalesce(v_order.customer_display_name, '')), ' ', 1), '');
    if v_order.customer_display_name = 'Cliente removido' then
      v_first := null;
    end if;

    event_id := v_n.event_id;
    order_id := v_n.order_id;
    restaurant_id := v_n.restaurant_id;
    empresa_id := v_conn.empresa_id;
    device_id := v_conn.device_id;
    kind := v_n.kind;
    phone_e164 := v_contact.phone_e164;
    order_number := v_order.order_number;
    store_name := v_store;
    tracking_url := v_base || '/pedido/' || pedidos_private.mobipedidos_tracking_token(v_n.order_id);
    store_menu_url := v_base || '/store/' || v_slug;
    customer_first_name := left(v_first, 60);
    is_first_notice := not exists (
      select 1 from pedidos.whatsapp_notifications s
      where s.order_id = v_n.order_id and s.state = 'sent');
    attempts := v_n.attempts + 1;
    courier_tracking_url := v_courier_url;
    eta_minutes := v_eta;
    return next;
  end loop;
end;
$$;

revoke all on function pedidos.whatsapp_notify_claim(integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_notify_claim(integer) to service_role;

commit;
