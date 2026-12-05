begin;

-- Private infrastructure node inventory (LLM compute node).
--
-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these exact statements in
-- supabase_migrations.schema_migrations; the SQL below is that statement text and
-- the resulting tables match the production catalog. Production already has this
-- version, so this file is never re-applied there; it exists only so a replay
-- from zero (CI db-local) matches production.

create table if not exists private.eva_infrastructure_nodes (
  id bigint generated always as identity primary key,
  node_alias text not null unique check (node_alias ~ '^[a-z0-9][a-z0-9-]{2,62}$'),
  provider text not null check (provider in ('contabo')),
  node_role text not null check (node_role in ('llm_compute')),
  public_endpoint inet not null,
  ssh_login_user text not null check (ssh_login_user ~ '^[a-z_][a-z0-9_-]{0,31}$'),
  ssh_public_key_fingerprint text not null check (ssh_public_key_fingerprint like 'SHA256:%'),
  wireguard_public_key text not null,
  secret_locator text not null check (secret_locator in ('termius_local_vault')),
  access_status text not null check (access_status in ('provisioned','hardened','active','revoked')),
  external_effects_enabled boolean not null default false check (external_effects_enabled = false),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_infrastructure_node_audit (
  id bigint generated always as identity primary key,
  node_id bigint not null references private.eva_infrastructure_nodes(id) on delete restrict,
  action text not null check (action in ('registered','updated','revoked')),
  actor_kind text not null check (actor_kind in ('system','operator')),
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table private.eva_infrastructure_nodes enable row level security;
alter table private.eva_infrastructure_node_audit enable row level security;

revoke all on table private.eva_infrastructure_nodes from anon, authenticated, public;
revoke all on table private.eva_infrastructure_node_audit from anon, authenticated, public;
revoke all on sequence private.eva_infrastructure_nodes_id_seq from anon, authenticated, public;
revoke all on sequence private.eva_infrastructure_node_audit_id_seq from anon, authenticated, public;

commit;
