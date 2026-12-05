-- MobiPedidos x Google Business Profile (venda direta pelo Google/Maps): esquema.
-- Trem 5, faixa 20261110760000..789999. Nasce com a flag mobipedidos.google_business DESLIGADA.
-- Não aplicar em produção sem o dono pedir. Credenciais OAuth do Google ficam para o dono configurar.
--
-- * pedidos.google_business_connections  uma linha por loja: estado, local do Google, telefone, o que sincronizar.
-- * pedidos.google_business_special_days feriado e dia especial por loja (fechado ou horário próprio).
-- * pedidos.store_reviews                avaliações por origem ('google' hoje; 'ifood' usa o mesmo modelo depois).
-- * pedidos_private.google_business_oauth_states  state do OAuth (só hash), uso único, 10 minutos.
-- O refresh token do Google NUNCA fica em tabela: vai para o Vault por loja
-- (pedidos_private.channel_secret_put, canal 'google_business', chave 'refresh_token').
--
-- Rollback (SQL): drop das tabelas acima e das funções de 20261110770000; remover a flag.
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('mobipedidos.google_business', false, '{}'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 1. Conexão por loja. Sem segredo: o token fica no Vault.
-- ---------------------------------------------------------------------------
create table pedidos.google_business_connections (
  restaurant_id uuid primary key references pedidos.restaurants(id),
  tenant_id uuid not null references pedidos.tenants(id),
  status text not null default 'disconnected'
    check (status in ('disconnected', 'pending', 'connected', 'error')),
  enabled boolean not null default false,
  google_account_name text check (google_account_name is null or google_account_name ~ '^accounts/[0-9]{1,40}$'),
  google_location_name text check (google_location_name is null or google_location_name ~ '^locations/[0-9]{1,40}$'),
  phone text check (phone is null or phone ~ '^\+?[0-9]{8,15}$'),
  sync_hours boolean not null default true,
  sync_phone boolean not null default true,
  sync_menu_link boolean not null default true,
  sync_order_link boolean not null default true,
  last_sync_at timestamptz,
  last_sync_status text check (last_sync_status is null or last_sync_status in ('ok', 'error')),
  last_error_code text check (last_error_code is null or char_length(last_error_code) <= 80),
  last_reviews_pull_at timestamptz,
  connected_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index google_business_connections_tenant_idx on pedidos.google_business_connections (tenant_id);
create index google_business_connections_sync_idx
  on pedidos.google_business_connections (status) where enabled and status = 'connected';

-- ---------------------------------------------------------------------------
-- 2. Feriado e dia especial. closed => sem horário; aberto => horário próprio no dia.
-- ---------------------------------------------------------------------------
create table pedidos.google_business_special_days (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  day date not null,
  closed boolean not null default true,
  opens_at time,
  closes_at time,
  label text check (label is null or char_length(label) <= 80),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, day),
  check ((closed and opens_at is null and closes_at is null)
      or (not closed and opens_at is not null and closes_at is not null and opens_at < closes_at))
);
create index google_business_special_days_tenant_idx on pedidos.google_business_special_days (tenant_id);

-- ---------------------------------------------------------------------------
-- 3. Avaliações. Modelo genérico por origem; o painel junta Google e iFood aqui.
-- ---------------------------------------------------------------------------
create table pedidos.store_reviews (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  source text not null check (source in ('google', 'ifood')),
  external_review_id text not null check (char_length(external_review_id) between 1 and 300),
  rating smallint not null check (rating between 1 and 5),
  reviewer_name text check (reviewer_name is null or char_length(reviewer_name) <= 120),
  comment text check (comment is null or char_length(comment) <= 4000),
  reviewed_at timestamptz not null,
  reply_text text check (reply_text is null or char_length(reply_text) between 1 and 4000),
  reply_status text not null default 'none' check (reply_status in ('none', 'pending', 'sent', 'failed')),
  reply_requested_by uuid,
  reply_attempts integer not null default 0 check (reply_attempts >= 0),
  reply_error_code text check (reply_error_code is null or char_length(reply_error_code) <= 80),
  replied_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, source, external_review_id)
);
create index store_reviews_list_idx on pedidos.store_reviews (restaurant_id, reviewed_at desc);
create index store_reviews_pending_idx on pedidos.store_reviews (reply_status) where reply_status = 'pending';
create index store_reviews_tenant_idx on pedidos.store_reviews (tenant_id);

-- ---------------------------------------------------------------------------
-- 4. State do OAuth: só o hash, uso único, curto.
-- ---------------------------------------------------------------------------
create table pedidos_private.google_business_oauth_states (
  state_hash text primary key check (state_hash ~ '^[0-9a-f]{64}$'),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  user_id uuid not null,
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default now()
);
create index google_business_oauth_states_restaurant_idx on pedidos_private.google_business_oauth_states (restaurant_id);
create index google_business_oauth_states_tenant_idx on pedidos_private.google_business_oauth_states (tenant_id);

-- ---------------------------------------------------------------------------
-- 5. RLS ligada e forçada; ninguém lê nem grava direto. O acesso é só pelas funções
--    (lojista com papel na loja, ou service_role pela Edge). Isolamento por tenant/loja nas funções.
-- ---------------------------------------------------------------------------
alter table pedidos.google_business_connections enable row level security;
alter table pedidos.google_business_connections force row level security;
alter table pedidos.google_business_special_days enable row level security;
alter table pedidos.google_business_special_days force row level security;
alter table pedidos.store_reviews enable row level security;
alter table pedidos.store_reviews force row level security;
alter table pedidos_private.google_business_oauth_states enable row level security;
alter table pedidos_private.google_business_oauth_states force row level security;

revoke all on pedidos.google_business_connections, pedidos.google_business_special_days,
  pedidos.store_reviews, pedidos_private.google_business_oauth_states
  from public, anon, authenticated, service_role;

create policy google_business_connections_no_direct_access on pedidos.google_business_connections
  for all using (false) with check (false);
create policy google_business_special_days_no_direct_access on pedidos.google_business_special_days
  for all using (false) with check (false);
create policy store_reviews_no_direct_access on pedidos.store_reviews
  for all using (false) with check (false);
create policy google_business_oauth_states_no_direct_access on pedidos_private.google_business_oauth_states
  for all using (false) with check (false);

commit;
