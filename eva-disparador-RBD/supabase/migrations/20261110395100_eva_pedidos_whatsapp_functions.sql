-- MobiPedidos: robô WhatsApp básico (Trem 1, frente banco). RPCs, mapeamento, checkout e vitrine.
--
-- * Checkout: consumer.whatsapp_opt_in = true grava o telefone E.164 em order_notify_contacts quando
--   a loja tem conexão 'connected', bot_enabled e a capability. O gancho é
--   pedidos_private.mobipedidos_after_order_created, que o create_order_core já chama uma vez por
--   pedido novo (replay não chama). O corpo atual do gancho vira *_base, sem mudança, e a parte do
--   WhatsApp roda num bloco com exception: o pedido nunca falha por causa do WhatsApp.
-- * Vitrine: mobipedidos_public_storefront vira wrapper fino sobre *_core (corpo atual, sem mudança)
--   e acrescenta store.whatsapp_notify_available.
-- * LGPD: mobipedidos_anonymize_orders também apaga o contato do aviso (wrapper sobre *_base).
-- * Telefone: +55 quando vierem 10 ou 11 dígitos; celular BR sem o nono dígito (JID antigo do
--   WhatsApp) ganha o 9, para o SAIR casar com o número do checkout.
-- * Mapeamento: confirmed -> received; out_for_delivery -> on_the_way; ready (pickup) -> ready_for_pickup;
--   completed -> done; cancelled -> cancelled. ready em delivery não gera aviso. A EVA não tem
--   confirmação automática: o pedido sempre passa por confirmed, então created não gera aviso.
--   Um aviso de cada tipo por pedido (recall de ready não repete o aviso).
-- * Adendo da coordenação: whatsapp_connection_get, whatsapp_menu_reply_claim (janela de 12 h,
--   registro apagado no purge ao fim da janela), settings só merchant_owner/merchant_admin e a linha
--   da conexão nasce 'disconnected' no settings_set.
-- * Claim: evento com mais de 6 h vira skipped 'stale' (conexão que volta não dispara aviso velho).
--   Retentativa até 5 tentativas, backoff 2, 4, 8, 16 min. Trava de envio de 10 min.
--
-- Depois daqui, `create or replace` em pedidos.mobipedidos_public_storefront,
-- pedidos_private.mobipedidos_after_order_created ou pedidos_private.mobipedidos_anonymize_orders
-- apaga o wrapper: mudança de corpo vai na função *_core / *_base.
-- Rollback: forward-fix. Voltar as três funções com alter function ... rename/set schema e drop dos wrappers.
-- padrao-eva: nome-livre nomes das RPCs fixados no contrato do Trem 1 (pedidos.whatsapp_*, public.mobipedidos_whatsapp_*).
-- padrao-eva: definer-anon a vitrine pública mantém os GRANTs de 20261110170200 (anon, authenticated, service_role).
-- SECURITY DEFINER (justificativa): tabelas de conexão, contato e fila são privadas (RLS sem policy para API); o acesso é só por estas funções, com search_path vazio, nomes qualificados e EXECUTE restrito.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Helpers.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_whatsapp_normalize_phone(p_raw text)
returns text
language plpgsql immutable security definer set search_path = ''
as $$
declare
  v_digits text;
  v_phone text;
begin
  if p_raw is null or length(p_raw) > 32 then
    return null;
  end if;
  v_digits := regexp_replace(p_raw, '[^0-9]', '', 'g');
  if btrim(p_raw) like '+%' then
    v_phone := '+' || v_digits;
  elsif length(v_digits) in (10, 11) then
    v_phone := '+55' || v_digits;
  elsif length(v_digits) between 12 and 15 then
    v_phone := '+' || v_digits;
  else
    return null;
  end if;
  -- Celular BR com 8 dígitos (sem o nono): forma canônica com o 9.
  if v_phone ~ '^\+55[1-9][1-9][6-9][0-9]{7}$' then
    v_phone := left(v_phone, 5) || '9' || substr(v_phone, 6);
  end if;
  if v_phone !~ '^\+[1-9][0-9]{7,14}$' then
    return null;
  end if;
  return v_phone;
end;
$$;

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
  end;
$$;

create or replace function pedidos_private.mobipedidos_public_base_url()
returns text
language sql stable security definer set search_path = ''
as $$
  select rtrim(f.value ->> 'base_url', '/')
  from pedidos_private.runtime_flags f
  where f.key = 'mobipedidos_public_links'
    and f.enabled
    and length(f.value ->> 'base_url') <= 200
    and f.value ->> 'base_url' ~ '^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$';
$$;

create or replace function pedidos_private.mobipedidos_store_menu_url(p_restaurant_id uuid)
returns text
language sql stable security definer set search_path = ''
as $$
  select pedidos_private.mobipedidos_public_base_url() || '/store/' || r.slug
  from pedidos.restaurants r
  where r.id = p_restaurant_id;
$$;

create or replace function pedidos_private.mobipedidos_whatsapp_empresa_id(p_restaurant_id uuid, p_device_id uuid)
returns uuid
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select i.eva_customer_id::uuid from pedidos.eva_installations i
      where i.restaurant_id = p_restaurant_id and i.status = 'active'
        and pedidos_private.mobipedidos_is_uuid(i.eva_customer_id)
      limit 1),
    (select s.empresa_id from private.eva_product_subscriptions s
      where s.restaurant_id = p_restaurant_id
      order by s.created_at desc
      limit 1),
    (select a.empresa_id from public.device_empresa_assignments a
      where p_device_id is not null and a.device_id = p_device_id and a.released_at is null
      limit 1)
  );
$$;

-- Loja pronta para avisar: conexão ativa, robô ligado e capability do plano.
create or replace function pedidos_private.mobipedidos_whatsapp_notify_available(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from pedidos.whatsapp_connections w
    where w.restaurant_id = p_restaurant_id
      and w.status = 'connected'
      and w.bot_enabled
      and w.device_id is not null
  ) and pedidos_private.has_capability(p_restaurant_id, 'mobipedidos.whatsapp_notify');
$$;

-- Dono ou admin (mesmo critério de pedidos.mobipedidos_od_authorize_credentials). Sem loja informada, a única loja em que o usuário tem esse papel.
create or replace function pedidos_private.mobipedidos_whatsapp_manager_store(p_restaurant_id uuid)
returns uuid
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_ids uuid[];
begin
  select array_agg(m.restaurant_id) into v_ids
  from pedidos.memberships m
  where m.user_id = (select pedidos_private.current_user_id())
    and m.status = 'active'
    and m.role in ('merchant_owner', 'merchant_admin')
    and (p_restaurant_id is null or m.restaurant_id = p_restaurant_id);
  if v_ids is null or cardinality(v_ids) = 0 then
    raise exception 'MP-WA-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if cardinality(v_ids) > 1 then
    raise exception 'MP-WA-409-STORE_REQUIRED' using errcode = 'P0001';
  end if;
  return v_ids[1];
end;
$$;

create or replace function pedidos_private.mobipedidos_whatsapp_settings_json(p_restaurant_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'status', w.status,
    'bot_enabled', coalesce(w.bot_enabled, true),
    'menu_reply_enabled', coalesce(w.menu_reply_enabled, true),
    'risk_terms_accepted_at', w.risk_terms_accepted_at,
    'last_status_at', w.last_status_at,
    'capability_enabled', pedidos_private.has_capability(p_restaurant_id, 'mobipedidos.whatsapp_notify')
  )
  from (select 1) one
  left join pedidos.whatsapp_connections w on w.restaurant_id = p_restaurant_id;
$$;

-- ---------------------------------------------------------------------------
-- 2. Checkout: opt-in no gancho do create_order.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_whatsapp_record_opt_in(p_order_id uuid, p_payload jsonb)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_phone text;
begin
  if p_payload #> '{consumer,whatsapp_opt_in}' is distinct from 'true'::jsonb then
    return;
  end if;
  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  if not found or not pedidos_private.mobipedidos_whatsapp_notify_available(v_order.restaurant_id) then
    return;
  end if;
  v_phone := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_payload #>> '{consumer,phone}');
  if v_phone is null then
    return;
  end if;
  insert into pedidos_private.order_notify_contacts (order_id, restaurant_id, phone_e164, opt_in_at, purge_after)
  values (v_order.id, v_order.restaurant_id, v_phone, now(), least(v_order.created_at, now()) + interval '72 hours')
  on conflict (order_id) do nothing;
end;
$$;

alter function pedidos_private.mobipedidos_after_order_created(uuid, jsonb) rename to mobipedidos_after_order_created_base;

create function pedidos_private.mobipedidos_after_order_created(p_order_id uuid, p_payload jsonb)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_after_order_created_base(p_order_id, p_payload);
  begin
    perform pedidos_private.mobipedidos_whatsapp_record_opt_in(p_order_id, p_payload);
  exception when others then
    -- O pedido nunca falha por causa do WhatsApp: sem contato, sem aviso.
    null;
  end;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. LGPD: anonimizar pedido também apaga o contato do aviso.
-- ---------------------------------------------------------------------------
alter function pedidos_private.mobipedidos_anonymize_orders(uuid, uuid, uuid[]) rename to mobipedidos_anonymize_orders_base;

create function pedidos_private.mobipedidos_anonymize_orders(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_order_ids uuid[]
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_done jsonb;
  v_wa integer;
begin
  v_done := pedidos_private.mobipedidos_anonymize_orders_base(p_tenant_id, p_restaurant_id, p_order_ids);
  delete from pedidos_private.order_notify_contacts k
  where k.order_id = any (p_order_ids)
    and k.restaurant_id = p_restaurant_id
    and exists (select 1 from pedidos.orders o where o.id = k.order_id and o.tenant_id = p_tenant_id);
  get diagnostics v_wa = row_count;
  return v_done || jsonb_build_object(
    'contacts', coalesce((v_done ->> 'contacts')::integer, 0) + v_wa);
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Vitrine: store.whatsapp_notify_available.
-- ---------------------------------------------------------------------------
alter function pedidos.mobipedidos_public_storefront(text) set schema pedidos_private;
alter function pedidos_private.mobipedidos_public_storefront(text) rename to mobipedidos_public_storefront_core;

create function pedidos.mobipedidos_public_storefront(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_result jsonb;
  v_restaurant_id uuid;
begin
  v_result := pedidos_private.mobipedidos_public_storefront_core(p_slug);
  if jsonb_typeof(v_result -> 'store') = 'object' then
    select r.id into v_restaurant_id from pedidos.restaurants r where r.slug = p_slug;
    v_result := jsonb_set(v_result, '{store,whatsapp_notify_available}',
      to_jsonb(coalesce(pedidos_private.mobipedidos_whatsapp_notify_available(v_restaurant_id), false)), true);
  end if;
  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. RPCs do worker e da edge (só service_role).
-- ---------------------------------------------------------------------------
create or replace function pedidos.whatsapp_connection_upsert(
  p_restaurant_id uuid,
  p_device_id uuid,
  p_status text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_before pedidos.whatsapp_connections%rowtype;
  v_after pedidos.whatsapp_connections%rowtype;
begin
  if p_status is null or p_status not in ('pending_qr', 'connected', 'disconnected', 'paused') then
    raise exception 'MP-WA-400-STATUS' using errcode = 'P0001';
  end if;
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  if not found then
    raise exception 'MP-WA-404-STORE' using errcode = 'P0001';
  end if;
  if p_device_id is not null and exists (
    select 1 from pedidos.whatsapp_connections w
    where w.device_id = p_device_id and w.restaurant_id <> p_restaurant_id
  ) then
    raise exception 'MP-WA-409-DEVICE' using errcode = 'P0001';
  end if;

  select w.* into v_before from pedidos.whatsapp_connections w where w.restaurant_id = p_restaurant_id for update;
  if p_status in ('pending_qr', 'connected') and v_before.risk_terms_accepted_at is null then
    raise exception 'MP-WA-409-TERMS' using errcode = 'P0001';
  end if;

  insert into pedidos.whatsapp_connections (restaurant_id, status)
  values (p_restaurant_id, null)
  on conflict (restaurant_id) do nothing;

  update pedidos.whatsapp_connections w
  set device_id = coalesce(p_device_id, w.device_id),
      empresa_id = coalesce(w.empresa_id,
        pedidos_private.mobipedidos_whatsapp_empresa_id(p_restaurant_id, coalesce(p_device_id, w.device_id))),
      status = p_status,
      last_status_at = case when w.status is distinct from p_status then now() else w.last_status_at end
  where w.restaurant_id = p_restaurant_id
  returning w.* into v_after;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, action, entity_type, entity_id, before_data, after_data)
  values (v_restaurant.tenant_id, p_restaurant_id, 'whatsapp.connection', 'restaurant', p_restaurant_id,
    jsonb_build_object('status', v_before.status, 'device_id', v_before.device_id),
    jsonb_build_object('status', v_after.status, 'device_id', v_after.device_id));

  return jsonb_build_object(
    'restaurant_id', v_after.restaurant_id,
    'empresa_id', v_after.empresa_id,
    'device_id', v_after.device_id,
    'status', v_after.status,
    'bot_enabled', v_after.bot_enabled,
    'menu_reply_enabled', v_after.menu_reply_enabled,
    'risk_terms_accepted_at', v_after.risk_terms_accepted_at,
    'last_status_at', v_after.last_status_at
  );
end;
$$;

create or replace function pedidos.whatsapp_connection_for_device(p_device_id uuid)
returns table (
  restaurant_id uuid,
  empresa_id uuid,
  status text,
  bot_enabled boolean,
  menu_reply_enabled boolean,
  store_menu_url text,
  capability_enabled boolean
)
language sql stable security definer set search_path = ''
as $$
  select w.restaurant_id, w.empresa_id, w.status, w.bot_enabled, w.menu_reply_enabled,
    pedidos_private.mobipedidos_store_menu_url(w.restaurant_id),
    pedidos_private.has_capability(w.restaurant_id, 'mobipedidos.whatsapp_notify')
  from pedidos.whatsapp_connections w
  where p_device_id is not null and w.device_id = p_device_id;
$$;

create or replace function pedidos.whatsapp_opt_out(p_device_id uuid, p_phone_e164 text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
begin
  if v_phone is null then
    raise exception 'MP-WA-400-PHONE' using errcode = 'P0001';
  end if;
  select w.restaurant_id into v_restaurant_id
  from pedidos.whatsapp_connections w
  where p_device_id is not null and w.device_id = p_device_id;
  if v_restaurant_id is null then
    return jsonb_build_object('ok', false);
  end if;
  insert into pedidos_private.whatsapp_opt_outs (restaurant_id, phone_e164)
  values (v_restaurant_id, v_phone)
  on conflict (restaurant_id, phone_e164) do nothing;
  return jsonb_build_object('ok', true, 'restaurant_id', v_restaurant_id);
end;
$$;

create or replace function pedidos.whatsapp_notify_claim(p_limit integer default 20)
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
  attempts integer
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
    select c.* into v_contact from pedidos_private.order_notify_contacts c where c.order_id = v_n.order_id;
    select w.* into v_conn from pedidos.whatsapp_connections w where w.restaurant_id = v_n.restaurant_id;
    select e.created_at into v_event_at from pedidos_private.outbox_events e where e.id = v_n.event_id;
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

    select o.* into v_order from pedidos.orders o where o.id = v_n.order_id;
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
    return next;
  end loop;
end;
$$;

create or replace function pedidos.whatsapp_notify_finish(p_event_id uuid, p_ok boolean, p_error text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_n pedidos.whatsapp_notifications%rowtype;
  v_error text;
begin
  select n.* into v_n from pedidos.whatsapp_notifications n where n.event_id = p_event_id for update;
  if not found then
    raise exception 'MP-WA-404-EVENT' using errcode = 'P0001';
  end if;
  -- Repetir o finish não muda nada.
  if v_n.state <> 'sending' then
    return jsonb_build_object('event_id', v_n.event_id, 'state', v_n.state, 'attempts', v_n.attempts);
  end if;

  if coalesce(p_ok, false) then
    update pedidos.whatsapp_notifications n
    set state = 'sent', sent_at = now(), locked_until = null, last_error = null
    where n.event_id = p_event_id
    returning n.* into v_n;
  else
    -- Sem PII: só código curto, sem sequência longa de dígitos (telefone).
    v_error := left(regexp_replace(regexp_replace(coalesce(nullif(btrim(p_error), ''), 'send_failed'),
      '[0-9]{6,}', '#', 'g'), '[^A-Za-z0-9_.:#-]+', '_', 'g'), 120);
    update pedidos.whatsapp_notifications n
    set state = 'failed',
        last_error = v_error,
        locked_until = case when n.attempts >= 5 then null
                            else now() + make_interval(mins => power(2, n.attempts)::integer) end
    where n.event_id = p_event_id
    returning n.* into v_n;
  end if;

  return jsonb_build_object(
    'event_id', v_n.event_id,
    'state', v_n.state,
    'attempts', v_n.attempts,
    'retry_at', case when v_n.state = 'failed' then v_n.locked_until end
  );
end;
$$;

create or replace function pedidos.whatsapp_purge_expired()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_contacts integer;
  v_notifications integer;
  v_menu_replies integer;
begin
  delete from pedidos_private.order_notify_contacts c
  where c.purge_after <= now()
     or exists (
       select 1
       from pedidos.orders o
       join pedidos.order_status_history h on h.order_id = o.id and h.to_status = o.status
       where o.id = c.order_id
         and o.status in ('completed', 'cancelled')
         and h.occurred_at <= now() - interval '24 hours'
     );
  get diagnostics v_contacts = row_count;

  delete from pedidos.whatsapp_notifications n
  -- Qualquer aviso com mais de 30 dias sai, em qualquer estado (falha com retentativa, fila parada
  -- ou envio travado): o claim marca como skipped todo evento com mais de 6 h, então nada tão velho
  -- ainda está em envio de verdade.
  where n.created_at < now() - interval '30 days';
  get diagnostics v_notifications = row_count;

  delete from pedidos_private.whatsapp_menu_replies m where m.purge_after <= now();
  get diagnostics v_menu_replies = row_count;

  return jsonb_build_object('contacts', v_contacts, 'notifications', v_notifications, 'menu_replies', v_menu_replies);
end;
$$;

-- Adendo: leitura da conexão pela edge (connect/status). Sem device token.
create or replace function pedidos.whatsapp_connection_get(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_w pedidos.whatsapp_connections%rowtype;
begin
  if not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    raise exception 'MP-WA-404-STORE' using errcode = 'P0001';
  end if;
  select w.* into v_w from pedidos.whatsapp_connections w where w.restaurant_id = p_restaurant_id;
  return jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'empresa_id', coalesce(v_w.empresa_id, pedidos_private.mobipedidos_whatsapp_empresa_id(p_restaurant_id, v_w.device_id)),
    'device_id', v_w.device_id,
    'status', v_w.status,
    'bot_enabled', coalesce(v_w.bot_enabled, true),
    'menu_reply_enabled', coalesce(v_w.menu_reply_enabled, true),
    'risk_terms_accepted_at', v_w.risk_terms_accepted_at,
    'capability_enabled', coalesce(pedidos_private.has_capability(p_restaurant_id, 'mobipedidos.whatsapp_notify'), false)
  );
end;
$$;

-- Adendo: resposta com o link do cardápio no máximo 1 vez por janela (12 h) por contato.
-- true = pode responder (e fica registrado); false = já respondeu na janela ou device sem loja.
create or replace function pedidos.whatsapp_menu_reply_claim(
  p_device_id uuid,
  p_phone_e164 text,
  p_window_seconds integer default 43200
) returns boolean
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
  v_window interval := make_interval(secs => least(greatest(coalesce(p_window_seconds, 43200), 60), 604800));
  v_rows integer;
begin
  if v_phone is null then
    return false;
  end if;
  select w.restaurant_id into v_restaurant_id
  from pedidos.whatsapp_connections w
  where p_device_id is not null and w.device_id = p_device_id;
  if v_restaurant_id is null then
    return false;
  end if;

  insert into pedidos_private.whatsapp_menu_replies as m (restaurant_id, phone_e164, replied_at, purge_after)
  values (v_restaurant_id, v_phone, now(), now() + v_window)
  on conflict (restaurant_id, phone_e164) do update
    set replied_at = excluded.replied_at, purge_after = excluded.purge_after
    where m.replied_at <= now() - v_window;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Tela /admin/whatsapp (merchant_owner ou merchant_admin).
-- ---------------------------------------------------------------------------
create or replace function public.mobipedidos_whatsapp_settings_get(p_restaurant_id uuid default null)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  return pedidos_private.mobipedidos_whatsapp_settings_json(
    pedidos_private.mobipedidos_whatsapp_manager_store(p_restaurant_id));
end;
$$;

create or replace function public.mobipedidos_whatsapp_settings_set(
  p_bot_enabled boolean default null,
  p_menu_reply_enabled boolean default null,
  p_accept_risk_terms boolean default null,
  p_restaurant_id uuid default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant_id uuid := pedidos_private.mobipedidos_whatsapp_manager_store(p_restaurant_id);
  v_tenant_id uuid;
  v_before jsonb;
begin
  if not pedidos_private.has_capability(v_restaurant_id, 'mobipedidos.whatsapp_notify') then
    raise exception 'MP-PLAN-402-CAPABILITY' using errcode = 'P0001';
  end if;
  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = v_restaurant_id;
  v_before := pedidos_private.mobipedidos_whatsapp_settings_json(v_restaurant_id);

  -- Adendo da coordenação: a linha nasce 'disconnected' (o aceite do termo vem antes do QR).
  insert into pedidos.whatsapp_connections (restaurant_id, empresa_id, status, last_status_at)
  values (v_restaurant_id, pedidos_private.mobipedidos_whatsapp_empresa_id(v_restaurant_id, null), 'disconnected', now())
  on conflict (restaurant_id) do nothing;

  update pedidos.whatsapp_connections w
  set bot_enabled = coalesce(p_bot_enabled, w.bot_enabled),
      menu_reply_enabled = coalesce(p_menu_reply_enabled, w.menu_reply_enabled),
      risk_terms_accepted_at = case when p_accept_risk_terms is true then now() else w.risk_terms_accepted_at end
  where w.restaurant_id = v_restaurant_id;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data)
  values (v_tenant_id, v_restaurant_id, (select pedidos_private.current_user_id()), 'whatsapp.settings', 'restaurant', v_restaurant_id,
    v_before, pedidos_private.mobipedidos_whatsapp_settings_json(v_restaurant_id));

  return pedidos_private.mobipedidos_whatsapp_settings_json(v_restaurant_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Grants.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_whatsapp_normalize_phone(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_whatsapp_kind(text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_public_base_url() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_store_menu_url(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_whatsapp_empresa_id(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_whatsapp_notify_available(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_whatsapp_manager_store(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_whatsapp_settings_json(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_whatsapp_record_opt_in(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_after_order_created_base(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_after_order_created(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_anonymize_orders_base(uuid, uuid, uuid[]) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_anonymize_orders(uuid, uuid, uuid[]) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_public_storefront_core(text) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_public_storefront(text) from public;
grant execute on function pedidos.mobipedidos_public_storefront(text) to anon, authenticated, service_role;

revoke all on function pedidos.whatsapp_connection_upsert(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_connection_upsert(uuid, uuid, text) to service_role;
revoke all on function pedidos.whatsapp_connection_for_device(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_connection_for_device(uuid) to service_role;
revoke all on function pedidos.whatsapp_opt_out(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_opt_out(uuid, text) to service_role;
revoke all on function pedidos.whatsapp_notify_claim(integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_notify_claim(integer) to service_role;
revoke all on function pedidos.whatsapp_notify_finish(uuid, boolean, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_notify_finish(uuid, boolean, text) to service_role;
revoke all on function pedidos.whatsapp_connection_get(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_connection_get(uuid) to service_role;
revoke all on function pedidos.whatsapp_menu_reply_claim(uuid, text, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_menu_reply_claim(uuid, text, integer) to service_role;
revoke all on function pedidos.whatsapp_purge_expired() from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_purge_expired() to service_role;

revoke all on function public.mobipedidos_whatsapp_settings_get(uuid) from public, anon, authenticated, service_role;
grant execute on function public.mobipedidos_whatsapp_settings_get(uuid) to authenticated;
revoke all on function public.mobipedidos_whatsapp_settings_set(boolean, boolean, boolean, uuid) from public, anon, authenticated, service_role;
grant execute on function public.mobipedidos_whatsapp_settings_set(boolean, boolean, boolean, uuid) to authenticated;

commit;
