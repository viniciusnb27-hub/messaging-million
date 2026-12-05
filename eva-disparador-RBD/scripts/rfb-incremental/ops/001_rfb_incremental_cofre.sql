-- PREPARED_NOT_AUTHORIZED: execute only after explicit owner authorization.
-- External Cofre PostgreSQL schema. No Supabase/EVA CRM tables are touched.
create schema if not exists rfb_ingest;
revoke all on schema rfb_ingest from public;

create table if not exists rfb_ingest.releases (
  release_id uuid primary key,
  source_name text not null default 'receita-federal-cnpj',
  published_at timestamptz,
  discovered_at timestamptz not null default now(),
  source_version text not null,
  status text not null default 'discovered' check (status in ('discovered','staged','validated','applied','failed','quarantined')),
  files_expected integer check (files_expected is null or files_expected >= 0),
  files_processed integer not null default 0 check (files_processed >= 0),
  rows_read bigint not null default 0 check (rows_read >= 0),
  rows_inserted bigint not null default 0 check (rows_inserted >= 0),
  rows_updated bigint not null default 0 check (rows_updated >= 0),
  rows_unchanged bigint not null default 0 check (rows_unchanged >= 0),
  error_code text,
  created_at timestamptz not null default now(),
  unique (source_name, source_version),
  check (files_expected is null or files_processed <= files_expected)
);

create table if not exists rfb_ingest.files (
  file_id uuid primary key,
  release_id uuid not null references rfb_ingest.releases(release_id),
  source_url text not null,
  file_name text not null,
  source_modified_at timestamptz,
  etag text,
  byte_size bigint check (byte_size is null or byte_size >= 0),
  sha256 text check (sha256 is null or sha256 ~ '^[a-f0-9]{64}$'),
  status text not null default 'discovered' check (status in ('discovered','downloaded','staged','validated','applied','failed','quarantined')),
  created_at timestamptz not null default now(),
  unique (release_id, file_name)
);

create table if not exists rfb_ingest.runs (
  run_id uuid primary key,
  release_id uuid references rfb_ingest.releases(release_id),
  mode text not null default 'dry-run' check (mode in ('dry-run','apply')),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  actor text not null default 'rfb-runner',
  status text not null default 'started' check (status in ('started','validated','applied','failed','blocked')),
  command_sha256 text,
  receipt_json jsonb not null default '{}'::jsonb,
  check (finished_at is null or finished_at >= started_at)
);

create table if not exists rfb_ingest.staging_rows (
  run_id uuid not null references rfb_ingest.runs(run_id),
  entity_key text not null,
  entity_type text not null check (entity_type in ('company','establishment')),
  payload jsonb not null,
  canonical_sha256 text not null check (canonical_sha256 ~ '^[a-f0-9]{64}$'),
  source_file_id uuid references rfb_ingest.files(file_id),
  primary key (run_id, entity_type, entity_key)
);

create table if not exists rfb_ingest.change_events (
  event_id uuid primary key,
  run_id uuid not null references rfb_ingest.runs(run_id),
  entity_type text not null,
  entity_key text not null,
  operation text not null check (operation in ('insert','update','unchanged','absent_in_snapshot','quarantined')),
  before_sha256 text check (before_sha256 is null or before_sha256 ~ '^[a-f0-9]{64}$'),
  after_sha256 text check (after_sha256 is null or after_sha256 ~ '^[a-f0-9]{64}$'),
  changed_fields text[] not null default '{}'::text[],
  source_receipt jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists idx_rfb_files_release on rfb_ingest.files(release_id);
create index if not exists idx_rfb_events_entity on rfb_ingest.change_events(entity_type, entity_key, created_at desc);
create index if not exists idx_rfb_runs_status_started on rfb_ingest.runs(status, started_at desc);

create or replace function rfb_ingest.reject_change_event_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'rfb_ingest.change_events is append-only';
end;
$$;

drop trigger if exists rfb_change_events_append_only on rfb_ingest.change_events;
create trigger rfb_change_events_append_only
before update or delete on rfb_ingest.change_events
for each row execute function rfb_ingest.reject_change_event_mutation();

revoke all on function rfb_ingest.reject_change_event_mutation() from public;

comment on schema rfb_ingest is 'External Cofre only; factual RFB mirror and audit. No CRM authority. PREPARED_NOT_AUTHORIZED.';

revoke all on all tables in schema rfb_ingest from public;
