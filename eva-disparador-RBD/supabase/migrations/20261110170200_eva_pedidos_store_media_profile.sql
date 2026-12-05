-- MobiPedidos: espelho de 20261103140000 (pedidosfreemobi). Perfil, fotos e bucket store-media.
--
-- * logo_url, banner_url, description e whatsapp_phone ficam em store_settings.config e entram no
--   snapshot público. mobipedidos_track_order devolve o whatsapp_phone da loja, sem PII do cliente.
-- * mobipedidos_update_store_profile e mobipedidos_get_store_profile: dono, admin e gerente.
-- * Bucket público store-media: escrita só por dono, admin e gerente, na pasta {restaurant_id}/.
--
-- Diferença para o MP: storefront e rastreio mantêm os GRANTs da EVA, inclusive service_role, que
-- a edge pedidos-order-core usa (20261023143300).
-- pedidos_private segue sem USAGE para authenticated: a policy só precisa de EXECUTE no helper.
--
-- Rollback: recriar as duas funções públicas de 20261023143030; drop function
-- pedidos.mobipedidos_update_store_profile(uuid, jsonb), pedidos.mobipedidos_get_store_profile(uuid);
-- drop das 3 policies store_media_* em storage.objects; drop function
-- pedidos_private.mobipedidos_can_write_store_media(text); esvaziar e remover o bucket.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- padrao-eva: definer-anon vitrine e rastreio são as RPCs públicas da loja, com os GRANTs de 20261023143030.
-- SECURITY DEFINER (justificativa): configuração da loja e membership são lidos com escopo por papel; search_path vazio e nomes qualificados.
-- Não aplicar em produção sem o dono.
begin;

create or replace function pedidos.mobipedidos_public_storefront(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_settings pedidos.store_settings%rowtype;
  v_config jsonb;
  v_version pedidos.menu_versions%rowtype;
  v_categories jsonb;
  v_etag text;
  v_hours jsonb;
  v_zones jsonb;
begin
  if p_slug is null or length(p_slug) > 120 or p_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select r.* into v_restaurant
  from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.slug = p_slug and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select mv.* into v_version
  from pedidos.menu_versions mv
  where mv.id = pedidos_private.mobipedidos_current_menu_version(v_restaurant.id);
  if not found then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  select s.* into v_settings from pedidos.store_settings s where s.restaurant_id = v_restaurant.id;
  v_config := coalesce(v_settings.config, '{}'::jsonb);

  if jsonb_typeof(v_version.snapshot -> 'categories') = 'array' then
    v_categories := v_version.snapshot -> 'categories';
  else
    v_categories := pedidos_private.mobipedidos_menu_categories(v_version.id);
  end if;
  v_etag := coalesce(v_version.snapshot_etag, pedidos_private.mobipedidos_sha256(v_categories::text));

  select coalesce(jsonb_agg(jsonb_build_object(
    'day_of_week', h.day_of_week,
    'opens_at', left(h.opens_at::text, 5),
    'closes_at', left(h.closes_at::text, 5),
    'is_closed', h.is_closed
  ) order by h.day_of_week), '[]'::jsonb)
  into v_hours
  from pedidos.business_hours h
  where h.restaurant_id = v_restaurant.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', z.id,
    'name', z.name,
    'fee_cents', z.fee_cents,
    'min_minutes', z.min_minutes,
    'max_minutes', z.max_minutes,
    'postal_code_prefixes', case
      when jsonb_typeof(z.boundary -> 'postal_code_prefixes') = 'array' then z.boundary -> 'postal_code_prefixes'
      else '[]'::jsonb
    end
  ) order by z.name, z.id), '[]'::jsonb)
  into v_zones
  from pedidos.delivery_zones z
  where z.restaurant_id = v_restaurant.id and z.is_active;

  return jsonb_build_object(
    'restaurant', jsonb_build_object(
      'id', v_restaurant.id,
      'slug', v_restaurant.slug,
      'name', v_restaurant.name,
      'timezone', v_restaurant.timezone,
      'logo_url', v_config ->> 'logo_url',
      'banner_url', v_config ->> 'banner_url',
      'description', v_config ->> 'description',
      'whatsapp_phone', v_config ->> 'whatsapp_phone'
    ),
    'store', jsonb_build_object(
      -- accepting_orders also reflects the entitlement, because checkout
      -- would reject the order anyway (MP-ORDER-402-ENTITLEMENT).
      'accepting_orders', coalesce(v_settings.accepting_orders, true)
        and pedidos_private.mobipedidos_entitlement_active(v_restaurant.id),
      'open_now', pedidos_private.mobipedidos_store_is_open(v_restaurant.id, now()),
      'min_order_cents', coalesce(v_settings.min_order_cents, 0),
      'avg_preparation_minutes', coalesce(v_settings.avg_preparation_minutes, 30),
      'delivery_enabled', pedidos_private.mobipedidos_config_flag(v_config, 'delivery_enabled', true),
      'pickup_enabled', pedidos_private.mobipedidos_config_flag(v_config, 'pickup_enabled', true),
      'payment_methods', pedidos_private.mobipedidos_payment_methods(v_config),
      'hours', v_hours
    ),
    'menu', jsonb_build_object(
      'menu_version_id', v_version.id,
      'etag', v_etag,
      'categories', v_categories
    ),
    'delivery_zones', v_zones
  );
end;
$$;

create or replace function pedidos.mobipedidos_track_order(p_tracking_token text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_restaurant pedidos.restaurants%rowtype;
  v_items jsonb;
  v_history jsonb;
  v_whatsapp text;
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

  select r.* into v_restaurant from pedidos.restaurants r where r.id = v_order.restaurant_id;
  select s.config ->> 'whatsapp_phone' into v_whatsapp
  from pedidos.store_settings s where s.restaurant_id = v_order.restaurant_id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'name', i.product_name,
    'quantity', i.quantity,
    'modifiers', (
      select coalesce(jsonb_agg(m.option_name order by m.modifier_name, m.option_name), '[]'::jsonb)
      from pedidos.order_item_modifiers m
      where m.order_item_id = i.id
    )
  ) order by i.created_at, i.id), '[]'::jsonb)
  into v_items
  from pedidos.order_items i
  where i.order_id = v_order.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'status', h.to_status,
    'at', h.occurred_at
  ) order by h.event_cursor), '[]'::jsonb)
  into v_history
  from pedidos.order_status_history h
  where h.order_id = v_order.id;

  return jsonb_build_object(
    'order_number', v_order.order_number,
    'status', v_order.status,
    'order_type', v_order.order_type,
    'created_at', v_order.created_at,
    'estimated_minutes', v_order.estimated_minutes,
    'restaurant', jsonb_build_object('name', v_restaurant.name, 'slug', v_restaurant.slug, 'whatsapp_phone', v_whatsapp),
    'amounts', jsonb_build_object(
      'subtotal_cents', v_order.subtotal_cents,
      'delivery_fee_cents', v_order.delivery_fee_cents,
      'discount_cents', v_order.discount_cents,
      'total_cents', v_order.total_cents
    ),
    'items', v_items,
    'history', v_history
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- Perfil da loja: patch parcial, chaves fechadas, null/'' remove o campo.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_update_store_profile(
  p_restaurant_id uuid,
  p_patch jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  c_allowed constant text[] := array['logo_url', 'banner_url', 'description', 'whatsapp_phone'];
  v_key text;
  v_val text;
  v_config jsonb;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'SETTINGS');

  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
  end if;

  perform pedidos_private.mobipedidos_ensure_store_settings(p_restaurant_id);
  select s.config into v_config from pedidos.store_settings s
  where s.restaurant_id = p_restaurant_id for update;
  v_config := coalesce(v_config, '{}'::jsonb);

  for v_key in select k from jsonb_object_keys(p_patch) as k loop
    if not (v_key = any (c_allowed)) or jsonb_typeof(p_patch -> v_key) not in ('string', 'null') then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
    v_val := nullif(btrim(p_patch ->> v_key), '');
    if v_val is null then
      v_config := v_config - v_key;
      continue;
    end if;
    if v_key in ('logo_url', 'banner_url')
      and (length(v_val) > 2048 or v_val !~ '^https://[^[:space:]]+$') then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
    if v_key = 'description' and length(v_val) > 500 then
      raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
    end if;
    if v_key = 'whatsapp_phone' then
      v_val := regexp_replace(v_val, '[^0-9]', '', 'g');
      if length(v_val) not between 10 and 15 then
        raise exception using errcode = 'P0001', message = 'MP-SETTINGS-400-PAYLOAD';
      end if;
    end if;
    v_config := v_config || jsonb_build_object(v_key, v_val);
  end loop;

  update pedidos.store_settings set config = v_config where restaurant_id = p_restaurant_id;
  return jsonb_build_object(
    'logo_url', v_config ->> 'logo_url', 'banner_url', v_config ->> 'banner_url',
    'description', v_config ->> 'description', 'whatsapp_phone', v_config ->> 'whatsapp_phone');
end;
$$;

create or replace function pedidos.mobipedidos_get_store_profile(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_config jsonb;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'SETTINGS');
  select s.config into v_config from pedidos.store_settings s where s.restaurant_id = p_restaurant_id;
  v_config := coalesce(v_config, '{}'::jsonb);
  return jsonb_build_object(
    'logo_url', v_config ->> 'logo_url', 'banner_url', v_config ->> 'banner_url',
    'description', v_config ->> 'description', 'whatsapp_phone', v_config ->> 'whatsapp_phone');
end;
$$;

-- ---------------------------------------------------------------------------
-- Storage: leitura pública, escrita por restaurante.
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('store-media', 'store-media', true, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = true, file_size_limit = 2097152,
      allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];

create or replace function pedidos_private.mobipedidos_can_write_store_media(p_name text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select p_name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9._-]+$'
    and pedidos_private.has_restaurant_role(
      split_part(p_name, '/', 1)::uuid,
      array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
$$;
revoke all on function pedidos_private.mobipedidos_can_write_store_media(text) from public, anon, authenticated, service_role;
grant execute on function pedidos_private.mobipedidos_can_write_store_media(text) to authenticated;

drop policy if exists store_media_insert on storage.objects;
create policy store_media_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'store-media' and pedidos_private.mobipedidos_can_write_store_media(name));
drop policy if exists store_media_update on storage.objects;
create policy store_media_update on storage.objects for update to authenticated
  using (bucket_id = 'store-media' and pedidos_private.mobipedidos_can_write_store_media(name))
  with check (bucket_id = 'store-media' and pedidos_private.mobipedidos_can_write_store_media(name));
drop policy if exists store_media_delete on storage.objects;
create policy store_media_delete on storage.objects for delete to authenticated
  using (bucket_id = 'store-media' and pedidos_private.mobipedidos_can_write_store_media(name));

revoke all on function pedidos.mobipedidos_public_storefront(text) from public;
grant execute on function pedidos.mobipedidos_public_storefront(text) to anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_track_order(text) from public;
grant execute on function pedidos.mobipedidos_track_order(text) to anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_get_store_profile(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_get_store_profile(uuid) to authenticated;
revoke all on function pedidos.mobipedidos_update_store_profile(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_update_store_profile(uuid, jsonb) to authenticated;

commit;
