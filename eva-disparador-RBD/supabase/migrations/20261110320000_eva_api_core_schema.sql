-- Base da Yatta API (trem 2, frente A): destinos de webhook, eventos, entregas e uso medido.
-- Depende de: 20261110310000 (parceiros e credenciais) e 20261110312000 (idempotência).
--
-- Decisões:
-- * O recorte é sempre o parceiro (private.eva_api_partners) e o ambiente da credencial
--   (sandbox ou production). Nunca só a empresa: a empresa é o tenant da Diretoria.
-- * Segredo do webhook: a Yatta assina cada entrega com HMAC SHA-256, então precisa do segredo
--   em claro na hora de assinar. Hash não serve. O segredo fica cifrado no Supabase Vault
--   (vault.create_secret), e a tabela guarda só o id do segredo no cofre. Nenhuma RPC devolve o
--   segredo, menos a criação e a troca (uma vez, para o parceiro) e o despacho interno.
-- * Troca de segredo: o anterior continua valendo por 24 horas. Nesse período a entrega leva
--   duas assinaturas (X-Yatta-Signature com o novo e X-Yatta-Signature-Previous com o antigo).
-- * Evento fica 30 dias disponível para consulta. A entrega tenta por até 24 horas.
-- * private.eva_api_event_emit é a porta para as outras frentes publicarem eventos. Ela só grava
--   o evento e as entregas pendentes: nada sai da Yatta sem o despacho, que nasce desligado
--   (EVA_API_WEBHOOK_DELIVERY_ENABLED) e não tem agendamento.
-- * Uso medido: um contador por parceiro, ambiente, mês, produto e métrica. Quem mede chama
--   private.eva_api_usage_record ('add' soma, 'set' grava o valor do mês, como vidas ativas).
--
-- Só aditiva. Sem chamada externa, sem cobrança, sem agendamento. Não aplicar sem o dono pedir.
-- Rollback: forward-fix.

begin;

create table private.eva_api_webhook_endpoints (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references private.eva_api_partners(id),
  environment text not null check (environment in ('sandbox', 'production')),
  url text not null check (url ~ '^https://[^/?#@[:space:]]+' and char_length(url) <= 2048),
  events text[] not null check (cardinality(events) between 1 and 50),
  enabled boolean not null default true,
  secret_id uuid not null,
  previous_secret_id uuid,
  previous_secret_expires_at timestamptz,
  created_by_client_id uuid not null references private.eva_api_clients(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz
);

create index eva_api_webhook_endpoints_partner_idx
  on private.eva_api_webhook_endpoints (partner_id, environment, created_at, id)
  where deleted_at is null;

create table private.eva_api_events (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references private.eva_api_partners(id),
  environment text not null check (environment in ('sandbox', 'production')),
  type text not null check (type ~ '^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$' and char_length(type) <= 80),
  account_id uuid,
  api_version text not null default '1',
  payload jsonb not null check (jsonb_typeof(payload) = 'object'),
  created_at timestamptz not null default now()
);

create index eva_api_events_partner_idx
  on private.eva_api_events (partner_id, environment, created_at, id);

create table private.eva_api_webhook_deliveries (
  id bigint generated always as identity primary key,
  event_id uuid not null references private.eva_api_events(id),
  endpoint_id uuid not null references private.eva_api_webhook_endpoints(id),
  status text not null default 'pending'
    check (status in ('pending', 'delivering', 'delivered', 'failed', 'cancelled')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  locked_until timestamptz,
  last_status_code integer,
  last_error text check (char_length(last_error) <= 200),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  delivered_at timestamptz
);

create index eva_api_webhook_deliveries_due_idx
  on private.eva_api_webhook_deliveries (next_attempt_at)
  where status in ('pending', 'delivering');
create index eva_api_webhook_deliveries_event_idx
  on private.eva_api_webhook_deliveries (event_id);
create index eva_api_webhook_deliveries_endpoint_idx
  on private.eva_api_webhook_deliveries (endpoint_id, status);

create table private.eva_api_usage_counters (
  partner_id uuid not null references private.eva_api_partners(id),
  environment text not null check (environment in ('sandbox', 'production')),
  period text not null check (period ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  product text not null check (product ~ '^[a-z][a-z0-9_]{1,39}$'),
  metric text not null check (metric ~ '^[a-z][a-z0-9_.]{1,59}$'),
  quantity bigint not null default 0 check (quantity >= 0),
  updated_at timestamptz not null default now(),
  primary key (partner_id, environment, period, product, metric)
);

alter table private.eva_api_webhook_endpoints enable row level security;
alter table private.eva_api_events enable row level security;
alter table private.eva_api_webhook_deliveries enable row level security;
alter table private.eva_api_usage_counters enable row level security;
revoke all on private.eva_api_webhook_endpoints, private.eva_api_events,
  private.eva_api_webhook_deliveries, private.eva_api_usage_counters
  from public, anon, authenticated, service_role;
create policy eva_api_webhook_endpoints_no_direct_access on private.eva_api_webhook_endpoints
  for all using (false) with check (false);
create policy eva_api_events_no_direct_access on private.eva_api_events
  for all using (false) with check (false);
create policy eva_api_webhook_deliveries_no_direct_access on private.eva_api_webhook_deliveries
  for all using (false) with check (false);
create policy eva_api_usage_counters_no_direct_access on private.eva_api_usage_counters
  for all using (false) with check (false);

-- Segredo de 256 bits. O prefixo ajuda o parceiro a reconhecer o que é segredo de webhook.
create function private.eva_api_webhook_secret_new()
returns text
language sql
volatile
set search_path = ''
as $$
  select 'whsec_' || encode(extensions.gen_random_bytes(32), 'hex');
$$;
revoke all on function private.eva_api_webhook_secret_new()
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava no Vault, que só o dono do banco usa. O nome não leva
-- dado do parceiro, e a descrição nunca leva o segredo.
create function private.eva_api_webhook_secret_store(p_endpoint_id uuid, p_secret text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
begin
  return vault.create_secret(
    p_secret,
    'yatta-api:webhook:' || p_endpoint_id::text || ':' || encode(extensions.gen_random_bytes(6), 'hex'),
    'Yatta API: segredo de webhook');
end;
$$;
revoke all on function private.eva_api_webhook_secret_store(uuid, text)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê o Vault, só para assinar a entrega ou devolver o segredo
-- ao parceiro dono no momento em que ele é criado.
create function private.eva_api_webhook_secret_read(p_secret_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select ds.decrypted_secret from vault.decrypted_secrets ds where ds.id = p_secret_id;
$$;
revoke all on function private.eva_api_webhook_secret_read(uuid)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): apaga do Vault o segredo que deixou de valer, para o cofre
-- não guardar chave morta.
create function private.eva_api_webhook_secret_drop(p_secret_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_secret_id is not null then
    delete from vault.secrets where id = p_secret_id;
  end if;
end;
$$;
revoke all on function private.eva_api_webhook_secret_drop(uuid)
  from public, anon, authenticated, service_role;

-- Formato público do destino. Nunca leva segredo nem id do cofre.
create function private.eva_api_webhook_endpoint_json(p_endpoint private.eva_api_webhook_endpoints)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_endpoint.id,
    'url', p_endpoint.url,
    'events', to_jsonb(p_endpoint.events),
    'enabled', p_endpoint.enabled,
    'createdAt', p_endpoint.created_at);
$$;
revoke all on function private.eva_api_webhook_endpoint_json(private.eva_api_webhook_endpoints)
  from public, anon, authenticated, service_role;

-- Envelope público do evento (EventEnvelope do common.yaml).
create function private.eva_api_event_json(p_event private.eva_api_events)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'id', p_event.id,
    'type', p_event.type,
    'createdAt', p_event.created_at,
    'apiVersion', p_event.api_version,
    'accountId', p_event.account_id))
    || jsonb_build_object('data', p_event.payload);
$$;
revoke all on function private.eva_api_event_json(private.eva_api_events)
  from public, anon, authenticated, service_role;

-- Destino escuta o evento quando o tipo está na lista ou a lista tem '*'.
create function private.eva_api_webhook_endpoint_listens(p_events text[], p_type text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_type = any(p_events) or '*' = any(p_events);
$$;
revoke all on function private.eva_api_webhook_endpoint_listens(text[], text)
  from public, anon, authenticated, service_role;

-- Porta das outras frentes para publicar evento do parceiro. Chamada de dentro das RPCs delas
-- (já DEFINER), por isso é INVOKER e sem GRANT. Grava o evento e uma entrega pendente por destino
-- ativo que escuta o tipo. Não envia nada: o despacho nasce desligado.
create function private.eva_api_event_emit(
  p_partner_id uuid,
  p_type text,
  p_payload jsonb,
  p_environment text default 'production',
  p_account_id uuid default null
)
returns uuid
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_event_id uuid;
begin
  if p_partner_id is null or p_type is null or p_payload is null
     or p_environment not in ('sandbox', 'production') then
    raise exception 'API-EVENT-400-INVALID' using errcode = '22023';
  end if;

  insert into private.eva_api_events (partner_id, environment, type, account_id, payload)
  values (p_partner_id, p_environment, p_type, p_account_id, p_payload)
  returning id into v_event_id;

  insert into private.eva_api_webhook_deliveries (event_id, endpoint_id)
  select v_event_id, e.id
  from private.eva_api_webhook_endpoints e
  where e.partner_id = p_partner_id
    and e.environment = p_environment
    and e.enabled
    and e.deleted_at is null
    and private.eva_api_webhook_endpoint_listens(e.events, p_type);

  return v_event_id;
end;
$$;
revoke all on function private.eva_api_event_emit(uuid, text, jsonb, text, uuid)
  from public, anon, authenticated, service_role;

-- Porta das outras frentes para medir uso. 'add' soma; 'set' grava o valor do mês.
create function private.eva_api_usage_record(
  p_partner_id uuid,
  p_product text,
  p_metric text,
  p_quantity bigint,
  p_environment text default 'production',
  p_mode text default 'add',
  p_period text default null
)
returns bigint
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_period text := coalesce(p_period, to_char(now() at time zone 'UTC', 'YYYY-MM'));
  v_quantity bigint;
begin
  if p_partner_id is null or p_quantity is null or p_quantity < 0
     or p_mode not in ('add', 'set') then
    raise exception 'API-USAGE-400-INVALID' using errcode = '22023';
  end if;

  insert into private.eva_api_usage_counters as c
    (partner_id, environment, period, product, metric, quantity)
  values (p_partner_id, p_environment, v_period, p_product, p_metric, p_quantity)
  on conflict (partner_id, environment, period, product, metric) do update
    set quantity = case when p_mode = 'set' then excluded.quantity
                        else c.quantity + excluded.quantity end,
        updated_at = now()
  returning quantity into v_quantity;

  return v_quantity;
end;
$$;
revoke all on function private.eva_api_usage_record(uuid, text, text, bigint, text, text, text)
  from public, anon, authenticated, service_role;

commit;
