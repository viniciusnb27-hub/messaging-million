begin;

-- Vault secret references for private infrastructure nodes (names and Vault ids
-- only, never secret values).
--
-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these exact statements in
-- supabase_migrations.schema_migrations; the SQL below is that statement text and
-- the resulting tables match the production catalog. Production already has this
-- version, so this file is never re-applied there; it exists only so a replay
-- from zero (CI db-local) matches production.

create table if not exists private.eva_infrastructure_node_secret_refs (
  id bigint generated always as identity primary key,
  node_id bigint not null references private.eva_infrastructure_nodes(id) on delete restrict,
  secret_name text not null unique check (secret_name ~ '^[A-Z][A-Z0-9_]{2,126}$'),
  purpose text not null check (purpose in ('ssh_recovery_password', 'vnc_password', 'wireguard_private_key')),
  vault_secret_id uuid null,
  status text not null check (status in ('awaiting_value', 'registered', 'revoked')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (node_id, purpose),
  check (
    (status = 'registered' and vault_secret_id is not null)
    or (status in ('awaiting_value', 'revoked') and vault_secret_id is null)
  )
);

create table if not exists private.eva_infrastructure_secret_ref_audit (
  id bigint generated always as identity primary key,
  secret_ref_id bigint not null references private.eva_infrastructure_node_secret_refs(id) on delete restrict,
  action text not null check (action in ('prepared', 'registered', 'revoked')),
  actor_kind text not null check (actor_kind in ('system', 'operator')),
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table private.eva_infrastructure_node_secret_refs enable row level security;
alter table private.eva_infrastructure_secret_ref_audit enable row level security;
revoke all on table private.eva_infrastructure_node_secret_refs from anon, authenticated, public;
revoke all on table private.eva_infrastructure_secret_ref_audit from anon, authenticated, public;
revoke all on sequence private.eva_infrastructure_node_secret_refs_id_seq from anon, authenticated, public;
revoke all on sequence private.eva_infrastructure_secret_ref_audit_id_seq from anon, authenticated, public;

commit;
