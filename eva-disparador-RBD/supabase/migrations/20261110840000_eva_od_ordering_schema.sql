-- MobiPedidos como Ordering Application do Open Delivery v1.7.1 (frente OD-F2, trem 4).
-- PDVs e integradores consomem os pedidos da loja pela nossa Order API (edge pedidos-od-ordering).
--
-- Esta parte cria o esquema:
-- * pedidos.od_ordering_partners          catálogo de parceiros (nome e notas, sem segredo)
-- * pedidos_private.od_ordering_credentials  client_id/secret por loja e por parceiro; o segredo
--                                          fica só como sha256 (e no Vault, para assinar o webhook)
-- * pedidos_private.od_ordering_tokens     access token OAuth2 (sha256), expira em 1 hora
-- * pedidos_private.od_ordering_rate       contador por credencial e minuto
-- * pedidos_private.od_ordering_event_acks eventos confirmados (polling, webhook ou filtro)
-- * pedidos_private.od_ordering_webhook_attempts  tentativas do webhook de saída
-- * pedidos_private.od_ordering_access_log log de acesso (sem corpo, sem dado pessoal)
-- * pedidos_private.od_ordering_stores    liga/desliga por loja (desligada por padrão)
-- * pedidos_private.od_ordering_health    sinais de canal caído por loja e parceiro (só service role lê)
--
-- Os eventos não têm tabela própria: são as linhas de pedidos.order_status_history da loja.
-- Flag: pedidos_private.runtime_flags 'od_ordering_enabled' nasce desligada. Não aplicar em
-- produção sem o dono pedir.
--
-- Rollback (SQL): drop das funções da migration 20261110841000 e das tabelas acima;
-- delete from pedidos_private.runtime_flags where key = 'od_ordering_enabled';
-- apagar os segredos do Vault com nome 'mp:%:od_ordering:%'.
begin;

-- O X-App-Id do webhook é um só para todos os Software Services (spec): nasce aqui e não muda.
insert into pedidos_private.runtime_flags (key, enabled, value)
values ('od_ordering_enabled', false, jsonb_build_object('app_id', gen_random_uuid()))
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 1. Catálogo de parceiros. Só nome e notas: base URL e segredo nunca ficam aqui.
-- ---------------------------------------------------------------------------
create table if not exists pedidos.od_ordering_partners (
  code text primary key check (code ~ '^[a-z0-9_]{2,40}$'),
  name text not null check (length(btrim(name)) between 1 and 80),
  kind text not null check (kind in ('pdv', 'integrator', 'crm')),
  maturity text not null check (maturity in ('listed', 'in_development')),
  notes text check (notes is null or length(notes) <= 500),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

insert into pedidos.od_ordering_partners (code, name, kind, maturity, notes) values
  ('pdv_legal', 'PDV Legal', 'pdv', 'listed', 'PDV. Consome pedidos por polling ou webhook.'),
  ('onpdv', 'OnPDV', 'pdv', 'listed', 'PDV. Consome pedidos por polling ou webhook.'),
  ('suitable', 'Suitable', 'pdv', 'listed', 'PDV/gestão. Também aparece como logística na vitrine (F4).'),
  ('lets_delivery', 'LETS Delivery', 'integrator', 'listed', 'Integrador de pedidos.'),
  ('cardapio_web', 'Cardápio Web', 'integrator', 'listed', 'Integrador de pedidos.'),
  ('connectplug', 'ConnectPlug', 'pdv', 'in_development', 'Em desenvolvimento na vitrine Open Delivery.'),
  ('base4', 'Base4', 'pdv', 'in_development', 'Em desenvolvimento na vitrine Open Delivery.'),
  ('retorne_app', 'Retorne app', 'crm', 'listed', 'CRM/fidelidade. Lê pedidos; não muda status.')
on conflict (code) do nothing;

-- ---------------------------------------------------------------------------
-- 2. Credencial por loja e por parceiro.
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.od_ordering_credentials (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  partner_code text not null references pedidos.od_ordering_partners(code),
  label text check (label is null or length(btrim(label)) between 1 and 80),
  environment text not null default 'sandbox' check (environment in ('sandbox', 'production')),
  client_id text not null unique check (client_id ~ '^mpod_[0-9a-f]{32}$'),
  secret_hash text not null check (secret_hash ~ '^[0-9a-f]{64}$'),
  webhook_url text check (webhook_url is null or (webhook_url ~ '^https://' and length(webhook_url) <= 500)),
  status text not null default 'active' check (status in ('active', 'revoked')),
  last_used_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  revoked_by uuid,
  revoked_at timestamptz,
  check ((status = 'revoked') = (revoked_at is not null))
);
create unique index if not exists od_ordering_credentials_active_uidx
  on pedidos_private.od_ordering_credentials (restaurant_id, partner_code, environment)
  where status = 'active';
create index if not exists od_ordering_credentials_restaurant_idx on pedidos_private.od_ordering_credentials (restaurant_id);
create index if not exists od_ordering_credentials_tenant_idx on pedidos_private.od_ordering_credentials (tenant_id);
create index if not exists od_ordering_credentials_partner_idx on pedidos_private.od_ordering_credentials (partner_code);
create index if not exists od_ordering_credentials_webhook_idx
  on pedidos_private.od_ordering_credentials (id) where status = 'active' and webhook_url is not null;

create table if not exists pedidos_private.od_ordering_tokens (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  credential_id uuid not null references pedidos_private.od_ordering_credentials(id),
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists od_ordering_tokens_credential_idx on pedidos_private.od_ordering_tokens (credential_id, expires_at);
create index if not exists od_ordering_tokens_expires_idx on pedidos_private.od_ordering_tokens (expires_at);

-- Erros de segredo por credencial E origem (hash do IP) por minuto. Quem erra é freado só na sua
-- origem: saber o client_id não derruba o PDV da loja, que continua entrando do IP dele.
create table if not exists pedidos_private.od_ordering_token_fails (
  credential_id uuid not null references pedidos_private.od_ordering_credentials(id),
  origin text not null check (length(origin) between 1 and 64),
  window_start timestamptz not null,
  fails integer not null default 0 check (fails >= 0),
  primary key (credential_id, origin, window_start)
);
create index if not exists od_ordering_token_fails_window_idx on pedidos_private.od_ordering_token_fails (window_start);

create table if not exists pedidos_private.od_ordering_rate (
  credential_id uuid not null references pedidos_private.od_ordering_credentials(id),
  window_start timestamptz not null,
  hits integer not null default 0,
  primary key (credential_id, window_start)
);
create index if not exists od_ordering_rate_window_idx on pedidos_private.od_ordering_rate (window_start);

-- ---------------------------------------------------------------------------
-- 3. Eventos: confirmação e webhook de saída. event_id = pedidos.order_status_history.id.
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.od_ordering_event_acks (
  credential_id uuid not null references pedidos_private.od_ordering_credentials(id),
  event_id uuid not null,
  source text not null check (source in ('polling', 'webhook', 'filter')),
  acked_at timestamptz not null default now(),
  primary key (credential_id, event_id)
);
create index if not exists od_ordering_event_acks_acked_idx on pedidos_private.od_ordering_event_acks (acked_at);

create table if not exists pedidos_private.od_ordering_webhook_attempts (
  credential_id uuid not null references pedidos_private.od_ordering_credentials(id),
  event_id uuid not null,
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  last_status integer,
  updated_at timestamptz not null default now(),
  primary key (credential_id, event_id)
);
create index if not exists od_ordering_webhook_attempts_next_idx on pedidos_private.od_ordering_webhook_attempts (next_attempt_at);

-- ---------------------------------------------------------------------------
-- 4. Log de acesso. Só rota, status, loja, credencial e hash do IP.
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.od_ordering_access_log (
  id bigint generated always as identity primary key,
  credential_id uuid references pedidos_private.od_ordering_credentials(id),
  tenant_id uuid references pedidos.tenants(id),
  restaurant_id uuid references pedidos.restaurants(id),
  route text not null check (length(route) between 1 and 60),
  http_status integer not null check (http_status between 100 and 599),
  order_id uuid,
  ip_hash text check (ip_hash is null or ip_hash ~ '^[0-9a-f]{16,64}$'),
  occurred_at timestamptz not null default now()
);
create index if not exists od_ordering_access_log_restaurant_idx
  on pedidos_private.od_ordering_access_log (restaurant_id, occurred_at desc);
create index if not exists od_ordering_access_log_credential_idx on pedidos_private.od_ordering_access_log (credential_id);
create index if not exists od_ordering_access_log_tenant_idx on pedidos_private.od_ordering_access_log (tenant_id);
create index if not exists od_ordering_access_log_time_idx on pedidos_private.od_ordering_access_log (occurred_at);

-- ---------------------------------------------------------------------------
-- 4b. Liga/desliga por loja (feito pela Diretoria no painel) e sinais de saúde por credencial.
-- od_ordering_health é lida só pelo service role (alerta de canal caído): último acesso com
-- sucesso, último erro e falhas seguidas, por loja e por app parceiro.
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.od_ordering_stores (
  restaurant_id uuid primary key references pedidos.restaurants(id),
  tenant_id uuid not null references pedidos.tenants(id),
  enabled boolean not null default false,
  updated_by uuid,
  updated_at timestamptz not null default now()
);
create index if not exists od_ordering_stores_tenant_idx on pedidos_private.od_ordering_stores (tenant_id);

create table if not exists pedidos_private.od_ordering_health (
  credential_id uuid primary key references pedidos_private.od_ordering_credentials(id),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  partner_code text not null references pedidos.od_ordering_partners(code),
  last_success_at timestamptz,
  last_error_at timestamptz,
  last_error_status integer check (last_error_status is null or last_error_status between 100 and 599),
  consecutive_failures integer not null default 0 check (consecutive_failures >= 0),
  updated_at timestamptz not null default now()
);
create index if not exists od_ordering_health_restaurant_idx on pedidos_private.od_ordering_health (restaurant_id);
create index if not exists od_ordering_health_tenant_idx on pedidos_private.od_ordering_health (tenant_id);
create index if not exists od_ordering_health_partner_idx on pedidos_private.od_ordering_health (partner_code);

-- ---------------------------------------------------------------------------
-- 5. RLS deny-by-default. O catálogo de parceiros é leitura do lojista; o resto só por função.
-- ---------------------------------------------------------------------------
alter table pedidos.od_ordering_partners enable row level security;
alter table pedidos.od_ordering_partners force row level security;
revoke all on pedidos.od_ordering_partners from public, anon, authenticated;
grant select on pedidos.od_ordering_partners to authenticated;
drop policy if exists od_ordering_partners_select on pedidos.od_ordering_partners;
create policy od_ordering_partners_select on pedidos.od_ordering_partners for select to authenticated
  using (active);

alter table pedidos_private.od_ordering_credentials enable row level security;
alter table pedidos_private.od_ordering_credentials force row level security;
revoke all on pedidos_private.od_ordering_credentials from public, anon, authenticated;
alter table pedidos_private.od_ordering_tokens enable row level security;
alter table pedidos_private.od_ordering_tokens force row level security;
revoke all on pedidos_private.od_ordering_tokens from public, anon, authenticated;
alter table pedidos_private.od_ordering_token_fails enable row level security;
alter table pedidos_private.od_ordering_token_fails force row level security;
revoke all on pedidos_private.od_ordering_token_fails from public, anon, authenticated;
alter table pedidos_private.od_ordering_rate enable row level security;
alter table pedidos_private.od_ordering_rate force row level security;
revoke all on pedidos_private.od_ordering_rate from public, anon, authenticated;
alter table pedidos_private.od_ordering_event_acks enable row level security;
alter table pedidos_private.od_ordering_event_acks force row level security;
revoke all on pedidos_private.od_ordering_event_acks from public, anon, authenticated;
alter table pedidos_private.od_ordering_webhook_attempts enable row level security;
alter table pedidos_private.od_ordering_webhook_attempts force row level security;
revoke all on pedidos_private.od_ordering_webhook_attempts from public, anon, authenticated;
alter table pedidos_private.od_ordering_stores enable row level security;
alter table pedidos_private.od_ordering_stores force row level security;
revoke all on pedidos_private.od_ordering_stores from public, anon, authenticated;
alter table pedidos_private.od_ordering_health enable row level security;
alter table pedidos_private.od_ordering_health force row level security;
revoke all on pedidos_private.od_ordering_health from public, anon, authenticated;
grant select on pedidos_private.od_ordering_health to service_role;
alter table pedidos_private.od_ordering_access_log enable row level security;
alter table pedidos_private.od_ordering_access_log force row level security;
revoke all on pedidos_private.od_ordering_access_log from public, anon, authenticated;

-- Policy só para o service_role (o teste de catálogo exige ao menos uma por tabela); navegador segue sem acesso.
drop policy if exists od_ordering_credentials_service_role_only on pedidos_private.od_ordering_credentials;
create policy od_ordering_credentials_service_role_only on pedidos_private.od_ordering_credentials
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_tokens_service_role_only on pedidos_private.od_ordering_tokens;
create policy od_ordering_tokens_service_role_only on pedidos_private.od_ordering_tokens
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_stores_service_role_only on pedidos_private.od_ordering_stores;
create policy od_ordering_stores_service_role_only on pedidos_private.od_ordering_stores
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_health_service_role_only on pedidos_private.od_ordering_health;
create policy od_ordering_health_service_role_only on pedidos_private.od_ordering_health
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_token_fails_service_role_only on pedidos_private.od_ordering_token_fails;
create policy od_ordering_token_fails_service_role_only on pedidos_private.od_ordering_token_fails
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_rate_service_role_only on pedidos_private.od_ordering_rate;
create policy od_ordering_rate_service_role_only on pedidos_private.od_ordering_rate
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_event_acks_service_role_only on pedidos_private.od_ordering_event_acks;
create policy od_ordering_event_acks_service_role_only on pedidos_private.od_ordering_event_acks
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_webhook_attempts_service_role_only on pedidos_private.od_ordering_webhook_attempts;
create policy od_ordering_webhook_attempts_service_role_only on pedidos_private.od_ordering_webhook_attempts
  for all to service_role using (true) with check (true);
drop policy if exists od_ordering_access_log_service_role_only on pedidos_private.od_ordering_access_log;
create policy od_ordering_access_log_service_role_only on pedidos_private.od_ordering_access_log
  for all to service_role using (true) with check (true);

commit;
