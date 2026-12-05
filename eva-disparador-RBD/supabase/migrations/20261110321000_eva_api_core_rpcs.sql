-- Base da Yatta API (trem 2, frente A): RPCs da Edge yatta-api-core.
-- Depende de: 20261110320000 (tabelas da base), 20261110311000 (tokens) e 20261110312000
-- (private.eva_api_idempotency_begin).
--
-- * Toda RPC pública aqui é DEFINER, com GRANT só para service_role: quem chama é a Edge, depois
--   de validar o Bearer com eva_api_token_introspect. O recorte vem do token (credencial e
--   empresa) e é resolvido para o parceiro e o ambiente da credencial. Nenhuma RPC aceita
--   partner_id vindo da requisição.
-- * Credencial sandbox nunca toca dado real: destino, evento, entrega e uso têm ambiente, e toda
--   leitura e escrita filtra pelo ambiente da credencial. Evento das outras frentes nasce
--   production por padrão (private.eva_api_event_emit), então só credencial de produção o vê.
-- * Escrita trava a credencial com for share (eva_api_core_client_lock) e o destino com for update
--   antes de conferir e gravar; o limite de destinos usa trava por parceiro e ambiente.
-- * Escrita com Idempotency-Key usa private.eva_api_idempotency_begin. A resposta guardada nunca
--   leva o segredo: no replay de criação ou troca, o segredo atual é lido de novo do Vault.
-- * Despacho de webhook (claim e finish) só serve à rota interna da Edge, que nasce desligada
--   e sem agendamento.
--
-- Só aditiva. Não aplicar sem o dono pedir. Rollback: forward-fix.

begin;

-- Credencial autorizada e dentro da validade, no tenant do token.
create function private.eva_api_core_client(p_api_client_id uuid, p_empresa_id uuid)
returns private.eva_api_clients
language sql
stable
set search_path = ''
as $$
  select c.* from private.eva_api_clients c
  where c.id = p_api_client_id
    and c.empresa_id = p_empresa_id
    and c.status = 'authorized'
    and (c.expires_at is null or c.expires_at > now());
$$;
revoke all on function private.eva_api_core_client(uuid, uuid)
  from public, anon, authenticated, service_role;

-- Mesma credencial, travada com for share para as escritas: uma rotação ou revogação em curso
-- termina antes, e a escrita reavalia a credencial já no estado novo.
create function private.eva_api_core_client_lock(p_api_client_id uuid, p_empresa_id uuid)
returns private.eva_api_clients
language sql
volatile
set search_path = ''
as $$
  select c.* from private.eva_api_clients c
  where c.id = p_api_client_id
    and c.empresa_id = p_empresa_id
    and c.status = 'authorized'
    and (c.expires_at is null or c.expires_at > now())
  for share;
$$;
revoke all on function private.eva_api_core_client_lock(uuid, uuid)
  from public, anon, authenticated, service_role;

-- Resposta guardada da chave (o begin devolve a resposta em "life", nome herdado do trem 1).
create function private.eva_api_core_replay(p_prior jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select case
    when p_prior ? 'error' then p_prior
    else jsonb_build_object('result', p_prior -> 'life', 'replayed', true)
  end;
$$;
revoke all on function private.eva_api_core_replay(jsonb)
  from public, anon, authenticated, service_role;

create function private.eva_api_core_remember(
  p_api_client_id uuid, p_key text, p_hash text, p_response jsonb)
returns void
language sql
volatile
set search_path = ''
as $$
  insert into private.eva_api_idempotency (api_client_id, idempotency_key, request_hash, response)
  values (p_api_client_id, p_key, p_hash, p_response);
$$;
revoke all on function private.eva_api_core_remember(uuid, text, text, jsonb)
  from public, anon, authenticated, service_role;

create function private.eva_api_core_events_clean(p_events text[])
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array_agg(distinct btrim(e) order by btrim(e))
  from unnest(p_events) as u(e)
  where btrim(e) <> '';
$$;
revoke all on function private.eva_api_core_events_clean(text[])
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê credencial e parceiro em private, sem GRANT. Só a Edge
-- chama, com service_role, depois de validar o token.
create function public.eva_api_core_me(p_api_client_id uuid, p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client(p_api_client_id, p_empresa_id);
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  return jsonb_build_object(
    'clientId', v_client.client_id,
    'partnerName', (select p.name from private.eva_api_partners p where p.id = v_client.partner_id),
    'environment', v_client.environment);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_core_me. Lista só destinos do parceiro e do
-- ambiente da credencial.
create function public.eva_api_webhook_endpoint_list(
  p_api_client_id uuid, p_empresa_id uuid, p_limit integer, p_cursor uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client(p_api_client_id, p_empresa_id);
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_rows jsonb;
  v_total integer;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  with mine as (
    select e.* from private.eva_api_webhook_endpoints e
    where e.partner_id = v_client.partner_id
      and e.environment = v_client.environment
      and e.deleted_at is null
  ), page as (
    select m.* from mine m
    where p_cursor is null or (m.created_at, m.id) > (
      select c.created_at, c.id from mine c where c.id = p_cursor)
    order by m.created_at, m.id
    limit v_limit + 1
  )
  select coalesce(jsonb_agg(private.eva_api_webhook_endpoint_json(e)
      order by e.created_at, e.id), '[]'::jsonb), count(*)
    into v_rows, v_total
  from private.eva_api_webhook_endpoints e
  where e.id in (select page.id from page);
  if v_total > v_limit then v_rows := v_rows - v_limit; end if;
  return jsonb_build_object('data', v_rows, 'page', jsonb_build_object(
    'hasMore', v_total > v_limit,
    'nextCursor', case when v_total > v_limit then v_rows -> (v_limit - 1) ->> 'id' end));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_core_me.
create function public.eva_api_webhook_endpoint_get(
  p_api_client_id uuid, p_empresa_id uuid, p_endpoint_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client(p_api_client_id, p_empresa_id);
  v_endpoint private.eva_api_webhook_endpoints;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  select * into v_endpoint from private.eva_api_webhook_endpoints e
  where e.id = p_endpoint_id and e.partner_id = v_client.partner_id
    and e.environment = v_client.environment and e.deleted_at is null;
  if v_endpoint.id is null then return jsonb_build_object('error', 'endpoint_not_found'); end if;
  return jsonb_build_object('result', private.eva_api_webhook_endpoint_json(v_endpoint));
end;
$$;

-- SECURITY DEFINER (justificativa): grava em private e no Vault. O segredo nasce no banco e sai
-- uma única vez na resposta. A URL já chega validada pela Edge (https, sem rede privada); a
-- tabela confere de novo o https.
create function public.eva_api_webhook_endpoint_create(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_idempotency_key text,
  p_request_hash text,
  p_url text,
  p_events text[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client_lock(p_api_client_id, p_empresa_id);
  v_prior jsonb;
  v_id uuid := gen_random_uuid();
  v_secret text;
  v_endpoint private.eva_api_webhook_endpoints;
  v_events text[] := private.eva_api_core_events_clean(p_events);
  v_json jsonb;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  v_prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if v_prior is not null then
    v_prior := private.eva_api_core_replay(v_prior);
    if v_prior ? 'error' then return v_prior; end if;
    select * into v_endpoint from private.eva_api_webhook_endpoints
    where id = (v_prior -> 'result' ->> 'id')::uuid and partner_id = v_client.partner_id
      and environment = v_client.environment and deleted_at is null;
    if v_endpoint.id is null then return jsonb_build_object('error', 'endpoint_not_found'); end if;
    return jsonb_set(v_prior, '{result,secret}',
      coalesce(to_jsonb(private.eva_api_webhook_secret_read(v_endpoint.secret_id)), 'null'::jsonb));
  end if;

  if v_events is null or cardinality(v_events) not between 1 and 50 then
    return jsonb_build_object('error', 'events_invalid');
  end if;
  if p_url is null or p_url !~ '^https://' or char_length(p_url) > 2048 then
    return jsonb_build_object('error', 'url_invalid');
  end if;

  -- Trava o parceiro no ambiente para o limite valer com chamadas simultâneas.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'api-webhooks:' || v_client.partner_id::text || ':' || v_client.environment, 0));
  if (select count(*) from private.eva_api_webhook_endpoints e
      where e.partner_id = v_client.partner_id and e.environment = v_client.environment
        and e.deleted_at is null) >= 20 then
    return jsonb_build_object('error', 'endpoint_limit');
  end if;

  v_secret := private.eva_api_webhook_secret_new();
  insert into private.eva_api_webhook_endpoints (
    id, partner_id, environment, url, events, secret_id, created_by_client_id)
  values (
    v_id, v_client.partner_id, v_client.environment, p_url, v_events,
    private.eva_api_webhook_secret_store(v_id, v_secret), v_client.id)
  returning * into v_endpoint;

  v_json := private.eva_api_webhook_endpoint_json(v_endpoint);
  perform private.eva_api_core_remember(p_api_client_id, p_idempotency_key, p_request_hash, v_json);
  return jsonb_build_object('result', v_json || jsonb_build_object('secret', v_secret));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_webhook_endpoint_create. Altera só destino
-- do parceiro e do ambiente da credencial.
create function public.eva_api_webhook_endpoint_update(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_endpoint_id uuid,
  p_idempotency_key text,
  p_request_hash text,
  p_url text,
  p_events text[],
  p_enabled boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client_lock(p_api_client_id, p_empresa_id);
  v_prior jsonb;
  v_endpoint private.eva_api_webhook_endpoints;
  v_events text[] := case when p_events is null then null
                          else private.eva_api_core_events_clean(p_events) end;
  v_json jsonb;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  v_prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if v_prior is not null then return private.eva_api_core_replay(v_prior); end if;

  select * into v_endpoint from private.eva_api_webhook_endpoints e
  where e.id = p_endpoint_id and e.partner_id = v_client.partner_id
    and e.environment = v_client.environment and e.deleted_at is null
  for update;
  if v_endpoint.id is null then return jsonb_build_object('error', 'endpoint_not_found'); end if;
  if p_events is not null and (v_events is null or cardinality(v_events) not between 1 and 50) then
    return jsonb_build_object('error', 'events_invalid');
  end if;
  if p_url is not null and (p_url !~ '^https://' or char_length(p_url) > 2048) then
    return jsonb_build_object('error', 'url_invalid');
  end if;

  update private.eva_api_webhook_endpoints
  set url = coalesce(p_url, url),
      events = coalesce(v_events, events),
      enabled = coalesce(p_enabled, enabled),
      updated_at = now()
  where id = v_endpoint.id
  returning * into v_endpoint;

  -- Destino desligado não recebe o que estava pendente.
  if not v_endpoint.enabled then
    update private.eva_api_webhook_deliveries set status = 'cancelled'
    where endpoint_id = v_endpoint.id and status in ('pending', 'delivering');
  end if;

  v_json := private.eva_api_webhook_endpoint_json(v_endpoint);
  perform private.eva_api_core_remember(p_api_client_id, p_idempotency_key, p_request_hash, v_json);
  return jsonb_build_object('result', v_json);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_webhook_endpoint_update. Remoção lógica: o
-- histórico de entregas fica, os segredos saem do Vault e o pendente é cancelado.
create function public.eva_api_webhook_endpoint_delete(
  p_api_client_id uuid, p_empresa_id uuid, p_endpoint_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client_lock(p_api_client_id, p_empresa_id);
  v_endpoint private.eva_api_webhook_endpoints;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  select * into v_endpoint from private.eva_api_webhook_endpoints e
  where e.id = p_endpoint_id and e.partner_id = v_client.partner_id
    and e.environment = v_client.environment and e.deleted_at is null
  for update;
  if v_endpoint.id is null then return jsonb_build_object('error', 'endpoint_not_found'); end if;

  update private.eva_api_webhook_endpoints
  set deleted_at = now(), enabled = false, updated_at = now(),
      previous_secret_id = null, previous_secret_expires_at = null
  where id = v_endpoint.id;
  update private.eva_api_webhook_deliveries set status = 'cancelled'
  where endpoint_id = v_endpoint.id and status in ('pending', 'delivering');
  perform private.eva_api_webhook_secret_drop(v_endpoint.previous_secret_id);
  -- O id do segredo atual fica na linha (coluna obrigatória), mas o segredo sai do cofre.
  perform private.eva_api_webhook_secret_drop(v_endpoint.secret_id);
  return jsonb_build_object('deleted', true);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_webhook_endpoint_create. O segredo anterior
-- vale por mais 24 horas; um anterior mais velho sai do Vault.
create function public.eva_api_webhook_endpoint_rotate_secret(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_endpoint_id uuid,
  p_idempotency_key text,
  p_request_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client_lock(p_api_client_id, p_empresa_id);
  v_prior jsonb;
  v_endpoint private.eva_api_webhook_endpoints;
  v_secret text;
  v_json jsonb;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  v_prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if v_prior is not null then
    v_prior := private.eva_api_core_replay(v_prior);
    if v_prior ? 'error' then return v_prior; end if;
    select * into v_endpoint from private.eva_api_webhook_endpoints
    where id = p_endpoint_id and partner_id = v_client.partner_id
      and environment = v_client.environment and deleted_at is null;
    if v_endpoint.id is null then return jsonb_build_object('error', 'endpoint_not_found'); end if;
    return jsonb_set(v_prior, '{result,secret}',
      coalesce(to_jsonb(private.eva_api_webhook_secret_read(v_endpoint.secret_id)), 'null'::jsonb));
  end if;

  select * into v_endpoint from private.eva_api_webhook_endpoints e
  where e.id = p_endpoint_id and e.partner_id = v_client.partner_id
    and e.environment = v_client.environment and e.deleted_at is null
  for update;
  if v_endpoint.id is null then return jsonb_build_object('error', 'endpoint_not_found'); end if;

  perform private.eva_api_webhook_secret_drop(v_endpoint.previous_secret_id);
  v_secret := private.eva_api_webhook_secret_new();
  update private.eva_api_webhook_endpoints
  set previous_secret_id = secret_id,
      previous_secret_expires_at = now() + interval '24 hours',
      secret_id = private.eva_api_webhook_secret_store(v_endpoint.id, v_secret),
      updated_at = now()
  where id = v_endpoint.id
  returning * into v_endpoint;

  v_json := private.eva_api_webhook_endpoint_json(v_endpoint);
  perform private.eva_api_core_remember(p_api_client_id, p_idempotency_key, p_request_hash, v_json);
  return jsonb_build_object('result', v_json || jsonb_build_object('secret', v_secret));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_webhook_endpoint_update. Grava o evento
-- webhook.test e uma entrega pendente só para este destino. Não envia: o despacho é desligado.
create function public.eva_api_webhook_endpoint_test(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_endpoint_id uuid,
  p_idempotency_key text,
  p_request_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client_lock(p_api_client_id, p_empresa_id);
  v_prior jsonb;
  v_endpoint private.eva_api_webhook_endpoints;
  v_event_id uuid;
  v_json jsonb;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  v_prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if v_prior is not null then return private.eva_api_core_replay(v_prior); end if;

  select * into v_endpoint from private.eva_api_webhook_endpoints e
  where e.id = p_endpoint_id and e.partner_id = v_client.partner_id
    and e.environment = v_client.environment and e.deleted_at is null
  for share;
  if v_endpoint.id is null then return jsonb_build_object('error', 'endpoint_not_found'); end if;

  insert into private.eva_api_events (partner_id, environment, type, payload)
  values (v_client.partner_id, v_client.environment, 'webhook.test',
    jsonb_build_object('endpointId', v_endpoint.id))
  returning id into v_event_id;
  insert into private.eva_api_webhook_deliveries (event_id, endpoint_id)
  values (v_event_id, v_endpoint.id);

  v_json := jsonb_build_object('eventId', v_event_id, 'queued', 1);
  perform private.eva_api_core_remember(p_api_client_id, p_idempotency_key, p_request_hash, v_json);
  return jsonb_build_object('result', v_json);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_core_me. Eventos dos últimos 30 dias, do
-- parceiro e do ambiente da credencial, em ordem de criação.
create function public.eva_api_event_list(
  p_api_client_id uuid, p_empresa_id uuid, p_limit integer, p_cursor uuid, p_type text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client(p_api_client_id, p_empresa_id);
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_rows jsonb;
  v_total integer;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  with mine as (
    select ev.* from private.eva_api_events ev
    where ev.partner_id = v_client.partner_id
      and ev.environment = v_client.environment
      and ev.created_at > now() - interval '30 days'
  ), page as (
    select m.* from mine m
    where (p_type is null or m.type = p_type)
      and (p_cursor is null or (m.created_at, m.id) > (
        select c.created_at, c.id from mine c where c.id = p_cursor))
    order by m.created_at, m.id
    limit v_limit + 1
  )
  select coalesce(jsonb_agg(private.eva_api_event_json(ev)
      order by ev.created_at, ev.id), '[]'::jsonb), count(*)
    into v_rows, v_total
  from private.eva_api_events ev
  where ev.id in (select page.id from page);
  if v_total > v_limit then v_rows := v_rows - v_limit; end if;
  return jsonb_build_object('data', v_rows, 'page', jsonb_build_object(
    'hasMore', v_total > v_limit,
    'nextCursor', case when v_total > v_limit then v_rows -> (v_limit - 1) ->> 'id' end));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_webhook_endpoint_test. Nova entrega para
-- cada destino ativo que escuta o tipo do evento.
create function public.eva_api_event_redeliver(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_event_id uuid,
  p_idempotency_key text,
  p_request_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client_lock(p_api_client_id, p_empresa_id);
  v_prior jsonb;
  v_event private.eva_api_events;
  v_queued integer;
  v_json jsonb;
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  v_prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if v_prior is not null then return private.eva_api_core_replay(v_prior); end if;

  select * into v_event from private.eva_api_events ev
  where ev.id = p_event_id and ev.partner_id = v_client.partner_id
    and ev.environment = v_client.environment
    and ev.created_at > now() - interval '30 days';
  if v_event.id is null then return jsonb_build_object('error', 'event_not_found'); end if;

  insert into private.eva_api_webhook_deliveries (event_id, endpoint_id)
  select v_event.id, e.id
  from private.eva_api_webhook_endpoints e
  where e.partner_id = v_event.partner_id
    and e.environment = v_event.environment
    and e.enabled
    and e.deleted_at is null
    and private.eva_api_webhook_endpoint_listens(e.events, v_event.type);
  get diagnostics v_queued = row_count;

  v_json := jsonb_build_object('eventId', v_event.id, 'queued', v_queued);
  perform private.eva_api_core_remember(p_api_client_id, p_idempotency_key, p_request_hash, v_json);
  return jsonb_build_object('result', v_json);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_core_me. Consumo do parceiro no ambiente da
-- credencial.
create function public.eva_api_usage_get(p_api_client_id uuid, p_empresa_id uuid, p_period text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_client private.eva_api_clients := private.eva_api_core_client(p_api_client_id, p_empresa_id);
begin
  if v_client.id is null then return jsonb_build_object('error', 'client_not_found'); end if;
  return jsonb_build_object('period', p_period, 'metrics', coalesce((
    select jsonb_agg(jsonb_build_object(
        'product', u.product, 'metric', u.metric, 'quantity', u.quantity)
      order by u.product, u.metric)
    from private.eva_api_usage_counters u
    where u.partner_id = v_client.partner_id
      and u.environment = v_client.environment
      and u.period = p_period
  ), '[]'::jsonb));
end;
$$;

-- SECURITY DEFINER (justificativa): o despacho lê o segredo no Vault para assinar. Só a rota
-- interna da Edge chama, com service_role, atrás de EVA_API_WEBHOOK_DELIVERY_ENABLED (desligada)
-- e de segredo próprio. Não há agendamento: ninguém chama sozinho.
create function public.eva_api_webhook_deliveries_claim(p_limit integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 20), 1), 100);
  v_rows jsonb;
begin
  update private.eva_api_webhook_deliveries
  set status = 'failed', locked_until = null,
      last_error = coalesce(last_error, 'expired')
  where status in ('pending', 'delivering') and expires_at <= now();

  update private.eva_api_webhook_deliveries d set status = 'cancelled', locked_until = null
  from private.eva_api_webhook_endpoints e
  where e.id = d.endpoint_id and d.status in ('pending', 'delivering')
    and (not e.enabled or e.deleted_at is not null);

  with due as (
    select d.id from private.eva_api_webhook_deliveries d
    where (d.status = 'pending' and d.next_attempt_at <= now())
       or (d.status = 'delivering' and d.locked_until < now())
    order by d.next_attempt_at, d.id
    limit v_limit
    for update skip locked
  ), claimed as (
    update private.eva_api_webhook_deliveries d
    set status = 'delivering', locked_until = now() + interval '2 minutes'
    from due where d.id = due.id
    returning d.id, d.event_id, d.endpoint_id, d.attempts
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'deliveryId', c.id,
      'attempt', c.attempts + 1,
      'url', e.url,
      'secret', private.eva_api_webhook_secret_read(e.secret_id),
      'previousSecret', case when e.previous_secret_expires_at > now()
        then private.eva_api_webhook_secret_read(e.previous_secret_id) end,
      'event', private.eva_api_event_json(ev))
    order by c.id), '[]'::jsonb)
  into v_rows
  from claimed c
  join private.eva_api_webhook_endpoints e on e.id = c.endpoint_id
  join private.eva_api_events ev on ev.id = c.event_id;

  return v_rows;
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_webhook_deliveries_claim. Sem 2xx, nova
-- tentativa com espera crescente (30 s dobrando, no máximo 6 horas) até vencer as 24 horas.
create function public.eva_api_webhook_delivery_finish(
  p_delivery_id bigint, p_ok boolean, p_status_code integer, p_error text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delivery private.eva_api_webhook_deliveries;
  v_next timestamptz;
begin
  select * into v_delivery from private.eva_api_webhook_deliveries
  where id = p_delivery_id and status = 'delivering'
  for update;
  if v_delivery.id is null then return jsonb_build_object('error', 'delivery_not_found'); end if;

  if coalesce(p_ok, false) then
    update private.eva_api_webhook_deliveries
    set status = 'delivered', attempts = attempts + 1, locked_until = null,
        last_status_code = p_status_code, last_error = null, delivered_at = now()
    where id = v_delivery.id;
    return jsonb_build_object('status', 'delivered');
  end if;

  v_next := now() + least(
    make_interval(secs => 30 * power(2, least(v_delivery.attempts, 20))),
    interval '6 hours');
  update private.eva_api_webhook_deliveries
  set status = case when v_next >= expires_at then 'failed' else 'pending' end,
      attempts = attempts + 1,
      locked_until = null,
      next_attempt_at = v_next,
      last_status_code = p_status_code,
      last_error = left(p_error, 200)
  where id = v_delivery.id
  returning * into v_delivery;
  return jsonb_build_object('status', v_delivery.status);
end;
$$;

revoke all on function public.eva_api_core_me(uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_webhook_endpoint_list(uuid, uuid, integer, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_api_webhook_endpoint_get(uuid, uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_api_webhook_endpoint_create(uuid, uuid, text, text, text, text[])
  from public, anon, authenticated;
revoke all on function public.eva_api_webhook_endpoint_update(
  uuid, uuid, uuid, text, text, text, text[], boolean) from public, anon, authenticated;
revoke all on function public.eva_api_webhook_endpoint_delete(uuid, uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_api_webhook_endpoint_rotate_secret(uuid, uuid, uuid, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_webhook_endpoint_test(uuid, uuid, uuid, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_event_list(uuid, uuid, integer, uuid, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_event_redeliver(uuid, uuid, uuid, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_usage_get(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_api_webhook_deliveries_claim(integer)
  from public, anon, authenticated;
revoke all on function public.eva_api_webhook_delivery_finish(bigint, boolean, integer, text)
  from public, anon, authenticated;

grant execute on function public.eva_api_core_me(uuid, uuid) to service_role;
grant execute on function public.eva_api_webhook_endpoint_list(uuid, uuid, integer, uuid)
  to service_role;
grant execute on function public.eva_api_webhook_endpoint_get(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_webhook_endpoint_create(uuid, uuid, text, text, text, text[])
  to service_role;
grant execute on function public.eva_api_webhook_endpoint_update(
  uuid, uuid, uuid, text, text, text, text[], boolean) to service_role;
grant execute on function public.eva_api_webhook_endpoint_delete(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_webhook_endpoint_rotate_secret(uuid, uuid, uuid, text, text)
  to service_role;
grant execute on function public.eva_api_webhook_endpoint_test(uuid, uuid, uuid, text, text)
  to service_role;
grant execute on function public.eva_api_event_list(uuid, uuid, integer, uuid, text) to service_role;
grant execute on function public.eva_api_event_redeliver(uuid, uuid, uuid, text, text)
  to service_role;
grant execute on function public.eva_api_usage_get(uuid, uuid, text) to service_role;
grant execute on function public.eva_api_webhook_deliveries_claim(integer) to service_role;
grant execute on function public.eva_api_webhook_delivery_finish(bigint, boolean, integer, text)
  to service_role;

commit;
