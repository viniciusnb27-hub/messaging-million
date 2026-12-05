-- MobiPedidos x Google Business Profile: funções. Depende de 20261110760000. Flag desligada.
--
-- Lojista (authenticated, papel merchant_owner/merchant_admin/manager na loja; loja alheia = mesmo erro):
--   mobipedidos_google_overview, mobipedidos_google_update_settings, mobipedidos_google_connect_begin,
--   mobipedidos_google_disconnect, mobipedidos_google_set_special_day, mobipedidos_google_delete_special_day,
--   mobipedidos_google_list_reviews, mobipedidos_google_queue_reply
-- Serviço (só service_role, chamado pela Edge pedidos-google-business, com a flag ligada):
--   mobipedidos_google_oauth_consume, mobipedidos_google_store_connection, mobipedidos_google_get_refresh_token,
--   mobipedidos_google_sync_targets, mobipedidos_google_record_sync, mobipedidos_google_upsert_reviews,
--   mobipedidos_google_claim_replies, mobipedidos_google_finish_reply
--
-- Nenhuma função devolve o token. Só mobipedidos_google_get_refresh_token (service_role) lê o Vault.
-- Nenhuma função agenda nada: a sincronização periódica é do scripts/eva-scheduler.mjs, desligada por env.
--
-- Rollback: drop das funções acima e de pedidos_private.mobipedidos_google_require_enabled.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): as tabelas do Google Business e o Vault são privados; o acesso é só por estas funções, com EXECUTE restrito.
begin;

create or replace function pedidos_private.mobipedidos_google_flag_enabled()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'mobipedidos.google_business'), false);
$$;

create or replace function pedidos_private.mobipedidos_google_require_enabled()
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not pedidos_private.mobipedidos_google_flag_enabled() then
    raise exception 'MP-GOOGLE-503-DISABLED' using errcode = 'P0001';
  end if;
end;
$$;

create or replace function pedidos_private.mobipedidos_google_require_service()
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-GOOGLE-403-FORBIDDEN' using errcode = 'P0001';
  end if;
end;
$$;

-- ESCRITA (conectar, ajustes, feriados, responder): só dono ou admin da LOJA, o mesmo gate de escrita do
-- MobiPedidos. A Diretoria (admin/c_level) não escreve por aqui. Devolve o tenant da loja (nunca vem do cliente).
create or replace function pedidos_private.mobipedidos_google_member(p_restaurant_id uuid)
returns uuid
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[], 'GOOGLE');
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_tenant is null then
    raise exception 'MP-GOOGLE-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  return v_tenant;
end;
$$;

-- LEITURA (visão geral, avaliações): dono, admin ou gerente da loja, ou a Diretoria (admin/c_level), só leitura.
create or replace function pedidos_private.mobipedidos_google_reader(p_restaurant_id uuid)
returns uuid
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  if not coalesce(pedidos_private.mobipedidos_backoffice_can_read(), false) then
    perform pedidos_private.mobipedidos_require_role(
      p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'GOOGLE');
  end if;
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_tenant is null then
    raise exception 'MP-GOOGLE-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  return v_tenant;
end;
$$;

create or replace function pedidos_private.mobipedidos_google_ensure_connection(p_restaurant_id uuid, p_tenant_id uuid)
returns void
language sql security definer set search_path = ''
as $$
  insert into pedidos.google_business_connections (restaurant_id, tenant_id)
  values (p_restaurant_id, p_tenant_id)
  on conflict (restaurant_id) do nothing;
$$;

-- ---------------------------------------------------------------------------
-- Lojista
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_google_overview(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_tenant uuid := pedidos_private.mobipedidos_google_reader(p_restaurant_id);
  v_conn pedidos.google_business_connections%rowtype;
  v_slug text;
begin
  select * into v_conn from pedidos.google_business_connections where restaurant_id = p_restaurant_id;
  select r.slug into v_slug from pedidos.restaurants r where r.id = p_restaurant_id;
  return jsonb_build_object(
    'flag_enabled', pedidos_private.mobipedidos_google_flag_enabled(),
    'tenant_id', v_tenant,
    'store_slug', v_slug,
    'connection', case when v_conn.restaurant_id is null then null else jsonb_build_object(
      'status', v_conn.status,
      'enabled', v_conn.enabled,
      'google_account_name', v_conn.google_account_name,
      'google_location_name', v_conn.google_location_name,
      'phone', v_conn.phone,
      'sync_hours', v_conn.sync_hours,
      'sync_phone', v_conn.sync_phone,
      'sync_menu_link', v_conn.sync_menu_link,
      'sync_order_link', v_conn.sync_order_link,
      'last_sync_at', v_conn.last_sync_at,
      'last_sync_status', v_conn.last_sync_status,
      'last_error_code', v_conn.last_error_code,
      'connected_at', v_conn.connected_at
    ) end,
    'reviews', (
      select jsonb_build_object(
        'total', count(*),
        'unanswered', count(*) filter (where rv.reply_status in ('none', 'failed')),
        'pending_reply', count(*) filter (where rv.reply_status = 'pending'),
        'average_rating', coalesce(round(avg(rv.rating)::numeric, 2), 0))
      from pedidos.store_reviews rv
      where rv.restaurant_id = p_restaurant_id and rv.source = 'google'),
    'special_days', coalesce((
      select jsonb_agg(jsonb_build_object(
        'day', d.day, 'closed', d.closed, 'opens_at', d.opens_at, 'closes_at', d.closes_at, 'label', d.label)
        order by d.day)
      from pedidos.google_business_special_days d
      where d.restaurant_id = p_restaurant_id and d.day >= current_date - 1), '[]'::jsonb)
  );
end;
$$;

-- p_settings aceita: enabled, phone, google_account_name, google_location_name,
-- sync_hours, sync_phone, sync_menu_link, sync_order_link. Chave desconhecida é recusada.
create or replace function pedidos.mobipedidos_google_update_settings(p_restaurant_id uuid, p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant uuid := pedidos_private.mobipedidos_google_member(p_restaurant_id);
  v_key text;
begin
  if p_settings is null or jsonb_typeof(p_settings) <> 'object' then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end if;
  for v_key in select jsonb_object_keys(p_settings) loop
    if v_key <> all (array['enabled', 'phone', 'google_account_name', 'google_location_name',
      'sync_hours', 'sync_phone', 'sync_menu_link', 'sync_order_link']) then
      raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
    end if;
  end loop;
  if p_settings ? 'enabled' then
    perform pedidos_private.mobipedidos_google_require_enabled();
  end if;
  perform pedidos_private.mobipedidos_google_ensure_connection(p_restaurant_id, v_tenant);
  begin
    update pedidos.google_business_connections c set
      enabled = coalesce((p_settings ->> 'enabled')::boolean, c.enabled),
      phone = case when p_settings ? 'phone' then nullif(btrim(p_settings ->> 'phone'), '') else c.phone end,
      google_account_name = case when p_settings ? 'google_account_name'
        then nullif(btrim(p_settings ->> 'google_account_name'), '') else c.google_account_name end,
      google_location_name = case when p_settings ? 'google_location_name'
        then nullif(btrim(p_settings ->> 'google_location_name'), '') else c.google_location_name end,
      sync_hours = coalesce((p_settings ->> 'sync_hours')::boolean, c.sync_hours),
      sync_phone = coalesce((p_settings ->> 'sync_phone')::boolean, c.sync_phone),
      sync_menu_link = coalesce((p_settings ->> 'sync_menu_link')::boolean, c.sync_menu_link),
      sync_order_link = coalesce((p_settings ->> 'sync_order_link')::boolean, c.sync_order_link),
      updated_at = now()
    where c.restaurant_id = p_restaurant_id;
  exception when check_violation or invalid_text_representation then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end;
  return pedidos.mobipedidos_google_overview(p_restaurant_id);
end;
$$;

-- Inicia o OAuth: guarda só o hash do state (a Edge gera o valor aleatório). Uso único, 10 minutos.
create or replace function pedidos.mobipedidos_google_connect_begin(p_restaurant_id uuid, p_state_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant uuid := pedidos_private.mobipedidos_google_member(p_restaurant_id);
begin
  perform pedidos_private.mobipedidos_google_require_enabled();
  if p_state_hash is null or p_state_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end if;
  perform pedidos_private.mobipedidos_google_ensure_connection(p_restaurant_id, v_tenant);
  delete from pedidos_private.google_business_oauth_states
  where restaurant_id = p_restaurant_id and (used_at is not null or expires_at < now());
  insert into pedidos_private.google_business_oauth_states (state_hash, tenant_id, restaurant_id, user_id, expires_at)
  values (p_state_hash, v_tenant, p_restaurant_id, pedidos_private.current_user_id(), now() + interval '10 minutes');
  update pedidos.google_business_connections set status = 'pending', updated_at = now()
  where restaurant_id = p_restaurant_id and status in ('disconnected', 'error');
  return jsonb_build_object('expires_in_seconds', 600);
end;
$$;

-- Desconecta: apaga o token do Vault e desliga. Não chama o Google (revogar lá é do lojista/dono).
create or replace function pedidos.mobipedidos_google_disconnect(p_restaurant_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant uuid := pedidos_private.mobipedidos_google_member(p_restaurant_id);
begin
  delete from vault.secrets
  where name = pedidos_private.channel_secret_name(p_restaurant_id, 'google_business', 'refresh_token');
  update pedidos.google_business_connections set
    status = 'disconnected', enabled = false, google_account_name = null, google_location_name = null,
    connected_at = null, last_error_code = null, updated_at = now()
  where restaurant_id = p_restaurant_id and tenant_id = v_tenant;
  delete from pedidos_private.google_business_oauth_states where restaurant_id = p_restaurant_id;
  return pedidos.mobipedidos_google_overview(p_restaurant_id);
end;
$$;

create or replace function pedidos.mobipedidos_google_set_special_day(
  p_restaurant_id uuid, p_day date, p_closed boolean, p_opens time, p_closes time, p_label text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant uuid := pedidos_private.mobipedidos_google_member(p_restaurant_id);
begin
  if p_day is null or p_closed is null or p_day < current_date - 1 or p_day > current_date + 730 then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end if;
  begin
    insert into pedidos.google_business_special_days (tenant_id, restaurant_id, day, closed, opens_at, closes_at, label)
    values (v_tenant, p_restaurant_id, p_day, p_closed,
      case when p_closed then null else p_opens end,
      case when p_closed then null else p_closes end,
      nullif(btrim(p_label), ''))
    on conflict (restaurant_id, day) do update set
      closed = excluded.closed, opens_at = excluded.opens_at, closes_at = excluded.closes_at,
      label = excluded.label, updated_at = now();
  exception when check_violation then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end;
  return pedidos.mobipedidos_google_overview(p_restaurant_id);
end;
$$;

create or replace function pedidos.mobipedidos_google_delete_special_day(p_restaurant_id uuid, p_day date)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_google_member(p_restaurant_id);
  delete from pedidos.google_business_special_days where restaurant_id = p_restaurant_id and day = p_day;
  return pedidos.mobipedidos_google_overview(p_restaurant_id);
end;
$$;

-- p_filter: 'all' ou 'unanswered' (sem resposta ou com falha). p_source: 'google', 'ifood' ou null (todas).
create or replace function pedidos.mobipedidos_google_list_reviews(
  p_restaurant_id uuid, p_filter text default 'all', p_limit integer default 50, p_source text default null
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_google_reader(p_restaurant_id);
  if p_filter not in ('all', 'unanswered') or (p_source is not null and p_source not in ('google', 'ifood')) then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end if;
  return coalesce((
    select jsonb_agg(row_to_json(t)::jsonb order by t.reviewed_at desc)
    from (
      select rv.id, rv.source, rv.rating, rv.reviewer_name, rv.comment, rv.reviewed_at,
             rv.reply_text, rv.reply_status, rv.replied_at, rv.reply_error_code
      from pedidos.store_reviews rv
      where rv.restaurant_id = p_restaurant_id
        and (p_source is null or rv.source = p_source)
        and (p_filter = 'all' or rv.reply_status in ('none', 'failed'))
      order by rv.reviewed_at desc
      limit greatest(1, least(coalesce(p_limit, 50), 200))
    ) t), '[]'::jsonb);
end;
$$;

-- Registra a resposta do lojista. Quem envia ao Google é a Edge (próximo tick); só avaliação do Google.
create or replace function pedidos.mobipedidos_google_queue_reply(p_review_id uuid, p_text text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant uuid;
  v_source text;
  v_status text;
begin
  select rv.restaurant_id, rv.source, rv.reply_status into v_restaurant, v_source, v_status
  from pedidos.store_reviews rv where rv.id = p_review_id;
  if v_restaurant is null then
    raise exception 'MP-GOOGLE-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  perform pedidos_private.mobipedidos_google_member(v_restaurant);
  perform pedidos_private.mobipedidos_google_require_enabled();
  if v_source <> 'google' then
    raise exception 'MP-GOOGLE-422-SOURCE' using errcode = 'P0001';
  end if;
  if p_text is null or char_length(btrim(p_text)) not between 1 and 4000 then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if v_status = 'sent' then
    raise exception 'MP-GOOGLE-409-ALREADY_REPLIED' using errcode = 'P0001';
  end if;
  update pedidos.store_reviews set
    reply_text = btrim(p_text), reply_status = 'pending', reply_requested_by = pedidos_private.current_user_id(),
    reply_attempts = 0, reply_error_code = null, updated_at = now()
  where id = p_review_id;
  return jsonb_build_object('review_id', p_review_id, 'reply_status', 'pending');
end;
$$;

-- ---------------------------------------------------------------------------
-- Serviço (Edge)
-- ---------------------------------------------------------------------------
-- Consome o state do callback; devolve a loja. Uso único e preso ao usuário que iniciou o fluxo:
-- p_user_id é o usuário autenticado no callback (a Edge confere o JWT). Outro usuário não consome nem queima o state.
create or replace function pedidos.mobipedidos_google_oauth_consume(p_state_hash text, p_user_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_row pedidos_private.google_business_oauth_states%rowtype;
begin
  perform pedidos_private.mobipedidos_google_require_service();
  perform pedidos_private.mobipedidos_google_require_enabled();
  update pedidos_private.google_business_oauth_states set used_at = now()
  where state_hash = p_state_hash and user_id = p_user_id and p_user_id is not null
    and used_at is null and expires_at > now()
  returning * into v_row;
  if v_row.state_hash is null then
    raise exception 'MP-GOOGLE-400-STATE' using errcode = 'P0001';
  end if;
  return jsonb_build_object('restaurant_id', v_row.restaurant_id, 'tenant_id', v_row.tenant_id);
end;
$$;

-- Guarda o refresh token no Vault e marca conectada. p_account/p_location nulos => 'pending' (escolha manual).
create or replace function pedidos.mobipedidos_google_store_connection(
  p_restaurant_id uuid, p_refresh_token text, p_account text, p_location text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  perform pedidos_private.mobipedidos_google_require_service();
  perform pedidos_private.mobipedidos_google_require_enabled();
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_tenant is null or p_refresh_token is null or char_length(p_refresh_token) not between 10 and 512 then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end if;
  perform pedidos_private.channel_secret_put(p_restaurant_id, 'google_business', 'refresh_token', p_refresh_token);
  perform pedidos_private.mobipedidos_google_ensure_connection(p_restaurant_id, v_tenant);
  begin
    update pedidos.google_business_connections c set
      status = case when p_account is not null and p_location is not null then 'connected' else 'pending' end,
      google_account_name = coalesce(p_account, c.google_account_name),
      google_location_name = coalesce(p_location, c.google_location_name),
      connected_at = now(), last_error_code = null, updated_at = now()
    where c.restaurant_id = p_restaurant_id;
  exception when check_violation then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end;
  return jsonb_build_object('restaurant_id', p_restaurant_id);
end;
$$;

create or replace function pedidos.mobipedidos_google_get_refresh_token(p_restaurant_id uuid)
returns text
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_google_require_service();
  perform pedidos_private.mobipedidos_google_require_enabled();
  return pedidos_private.channel_secret_get(p_restaurant_id, 'google_business', 'refresh_token');
end;
$$;

-- Lojas prontas para sincronizar: conectada, ligada, com local do Google. Horário semanal + dias especiais (60 dias).
create or replace function pedidos.mobipedidos_google_sync_targets()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_google_require_service();
  perform pedidos_private.mobipedidos_google_require_enabled();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'restaurant_id', c.restaurant_id,
      'tenant_id', c.tenant_id,
      'slug', r.slug,
      'name', r.name,
      'timezone', r.timezone,
      'google_account_name', c.google_account_name,
      'google_location_name', c.google_location_name,
      'phone', c.phone,
      'sync_hours', c.sync_hours,
      'sync_phone', c.sync_phone,
      'sync_menu_link', c.sync_menu_link,
      'sync_order_link', c.sync_order_link,
      'hours', coalesce((
        select jsonb_agg(jsonb_build_object(
          'day_of_week', h.day_of_week, 'is_closed', h.is_closed,
          'opens_at', to_char(h.opens_at, 'HH24:MI'), 'closes_at', to_char(h.closes_at, 'HH24:MI'))
          order by h.day_of_week)
        from pedidos.business_hours h where h.restaurant_id = c.restaurant_id), '[]'::jsonb),
      'special_days', coalesce((
        select jsonb_agg(jsonb_build_object(
          'day', d.day, 'closed', d.closed,
          'opens_at', to_char(d.opens_at, 'HH24:MI'), 'closes_at', to_char(d.closes_at, 'HH24:MI'))
          order by d.day)
        from pedidos.google_business_special_days d
        where d.restaurant_id = c.restaurant_id
          and d.day between current_date - 1 and current_date + 60), '[]'::jsonb)
    ) order by c.restaurant_id)
    from pedidos.google_business_connections c
    join pedidos.restaurants r on r.id = c.restaurant_id and r.is_active and r.status = 'active'
    where c.enabled and c.status = 'connected' and c.google_location_name is not null
  ), '[]'::jsonb);
end;
$$;

create or replace function pedidos.mobipedidos_google_record_sync(
  p_restaurant_id uuid, p_ok boolean, p_code text, p_reviews_pulled boolean default false
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_google_require_service();
  update pedidos.google_business_connections c set
    last_sync_at = now(),
    last_sync_status = case when p_ok then 'ok' else 'error' end,
    last_error_code = case when p_ok then null else left(coalesce(p_code, 'unexpected_error'), 80) end,
    last_reviews_pull_at = case when p_reviews_pulled then now() else c.last_reviews_pull_at end,
    status = case
      when not p_ok and p_code in ('invalid_grant', 'token_revoked') then 'error'
      else c.status end,
    updated_at = now()
  where c.restaurant_id = p_restaurant_id;
end;
$$;

-- p_reviews: [{external_review_id, rating 1-5, reviewer_name?, comment?, reviewed_at, reply_text?, replied_at?}]
-- Idempotente. Resposta já existente no Google marca 'sent'. Não sobrescreve resposta pendente do painel.
create or replace function pedidos.mobipedidos_google_upsert_reviews(p_restaurant_id uuid, p_reviews jsonb)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant uuid;
  v_item jsonb;
  v_count integer := 0;
begin
  perform pedidos_private.mobipedidos_google_require_service();
  perform pedidos_private.mobipedidos_google_require_enabled();
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_tenant is null or p_reviews is null or jsonb_typeof(p_reviews) <> 'array' or jsonb_array_length(p_reviews) > 200 then
    raise exception 'MP-GOOGLE-400-PAYLOAD' using errcode = 'P0001';
  end if;
  for v_item in select * from jsonb_array_elements(p_reviews) loop
    insert into pedidos.store_reviews (
      tenant_id, restaurant_id, source, external_review_id, rating, reviewer_name, comment, reviewed_at,
      reply_text, reply_status, replied_at)
    values (
      v_tenant, p_restaurant_id, 'google', v_item ->> 'external_review_id', (v_item ->> 'rating')::smallint,
      left(nullif(v_item ->> 'reviewer_name', ''), 120), left(nullif(v_item ->> 'comment', ''), 4000),
      (v_item ->> 'reviewed_at')::timestamptz,
      left(nullif(v_item ->> 'reply_text', ''), 4000),
      case when nullif(v_item ->> 'reply_text', '') is null then 'none' else 'sent' end,
      nullif(v_item ->> 'replied_at', '')::timestamptz)
    on conflict (restaurant_id, source, external_review_id) do update set
      rating = excluded.rating,
      comment = excluded.comment,
      reviewer_name = excluded.reviewer_name,
      reply_text = case when pedidos.store_reviews.reply_status = 'pending' then pedidos.store_reviews.reply_text
        else coalesce(excluded.reply_text, pedidos.store_reviews.reply_text) end,
      reply_status = case when pedidos.store_reviews.reply_status = 'pending' then 'pending'
        when excluded.reply_status = 'sent' then 'sent' else pedidos.store_reviews.reply_status end,
      replied_at = coalesce(excluded.replied_at, pedidos.store_reviews.replied_at),
      updated_at = now();
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

-- Respostas pendentes (até p_limit). Cada claim conta uma tentativa; a 5ª falha vira 'failed'.
create or replace function pedidos.mobipedidos_google_claim_replies(p_limit integer default 20)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform pedidos_private.mobipedidos_google_require_service();
  perform pedidos_private.mobipedidos_google_require_enabled();
  -- CTE com UPDATE só vale no nível do comando: por isso grava em variável e devolve depois.
  with picked as (
    select rv.id from pedidos.store_reviews rv
    join pedidos.google_business_connections c on c.restaurant_id = rv.restaurant_id
      and c.enabled and c.status = 'connected' and c.google_location_name is not null
    where rv.reply_status = 'pending' and rv.source = 'google'
    order by rv.updated_at
    limit greatest(1, least(coalesce(p_limit, 20), 100))
    for update of rv skip locked
  ), upd as (
    update pedidos.store_reviews rv set reply_attempts = rv.reply_attempts + 1, updated_at = now()
    from picked where rv.id = picked.id
    returning rv.id, rv.restaurant_id, rv.external_review_id, rv.reply_text, rv.reply_attempts
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'review_id', u.id, 'restaurant_id', u.restaurant_id, 'external_review_id', u.external_review_id,
    'reply_text', u.reply_text, 'attempts', u.reply_attempts)), '[]'::jsonb)
  into v_result
  from upd u;
  return v_result;
end;
$$;

create or replace function pedidos.mobipedidos_google_finish_reply(p_review_id uuid, p_ok boolean, p_code text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_google_require_service();
  update pedidos.store_reviews rv set
    reply_status = case when p_ok then 'sent' when rv.reply_attempts >= 5 then 'failed' else 'pending' end,
    replied_at = case when p_ok then now() else rv.replied_at end,
    reply_error_code = case when p_ok then null else left(coalesce(p_code, 'unexpected_error'), 80) end,
    updated_at = now()
  where rv.id = p_review_id and rv.reply_status = 'pending';
end;
$$;

-- ---------------------------------------------------------------------------
-- Permissões.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_google_flag_enabled() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_google_require_enabled() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_google_require_service() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_google_member(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_google_reader(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_google_ensure_connection(uuid, uuid) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_google_overview(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_update_settings(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_connect_begin(uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_disconnect(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_set_special_day(uuid, date, boolean, time, time, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_delete_special_day(uuid, date) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_list_reviews(uuid, text, integer, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_queue_reply(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_google_overview(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_google_update_settings(uuid, jsonb) to authenticated;
grant execute on function pedidos.mobipedidos_google_connect_begin(uuid, text) to authenticated;
grant execute on function pedidos.mobipedidos_google_disconnect(uuid) to authenticated;
grant execute on function pedidos.mobipedidos_google_set_special_day(uuid, date, boolean, time, time, text) to authenticated;
grant execute on function pedidos.mobipedidos_google_delete_special_day(uuid, date) to authenticated;
grant execute on function pedidos.mobipedidos_google_list_reviews(uuid, text, integer, text) to authenticated;
grant execute on function pedidos.mobipedidos_google_queue_reply(uuid, text) to authenticated;

revoke all on function pedidos.mobipedidos_google_oauth_consume(text, uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_store_connection(uuid, text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_get_refresh_token(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_sync_targets() from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_record_sync(uuid, boolean, text, boolean) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_upsert_reviews(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_claim_replies(integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_google_finish_reply(uuid, boolean, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_google_oauth_consume(text, uuid) to service_role;
grant execute on function pedidos.mobipedidos_google_store_connection(uuid, text, text, text) to service_role;
grant execute on function pedidos.mobipedidos_google_get_refresh_token(uuid) to service_role;
grant execute on function pedidos.mobipedidos_google_sync_targets() to service_role;
grant execute on function pedidos.mobipedidos_google_record_sync(uuid, boolean, text, boolean) to service_role;
grant execute on function pedidos.mobipedidos_google_upsert_reviews(uuid, jsonb) to service_role;
grant execute on function pedidos.mobipedidos_google_claim_replies(integer) to service_role;
grant execute on function pedidos.mobipedidos_google_finish_reply(uuid, boolean, text) to service_role;

commit;
