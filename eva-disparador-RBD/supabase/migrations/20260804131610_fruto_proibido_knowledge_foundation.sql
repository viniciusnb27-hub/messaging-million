begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final: Fruto Proibido knowledge foundation.
-- This migration only persists tenant-scoped source material and ingestion state.
-- Retrieval, embeddings, external crawlers and paid AI providers are intentionally
-- outside this foundation and must be enabled through a separately reviewed flow.
create unique index if not exists agents_id_empresa_id_key
  on public.agents (id, empresa_id);

create table if not exists public.fruto_knowledge_sources (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  agent_id uuid,
  name text not null check (char_length(btrim(name)) between 1 and 180),
  source_type text not null default 'manual'
    check (source_type in ('manual', 'file', 'url', 'integration')),
  source_uri text,
  sync_status text not null default 'not_started'
    check (sync_status in ('not_started', 'queued', 'processing', 'ready', 'failed', 'paused')),
  last_ingested_at timestamptz,
  last_error text,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fruto_knowledge_sources_agent_tenant_fkey
    foreign key (agent_id, empresa_id)
    references public.agents(id, empresa_id)
    on delete set null (agent_id)
);

create unique index if not exists fruto_knowledge_sources_id_empresa_id_key
  on public.fruto_knowledge_sources (id, empresa_id);
create index if not exists fruto_knowledge_sources_empresa_updated_idx
  on public.fruto_knowledge_sources (empresa_id, updated_at desc);
create index if not exists fruto_knowledge_sources_empresa_agent_idx
  on public.fruto_knowledge_sources (empresa_id, agent_id)
  where agent_id is not null;

create table if not exists public.fruto_knowledge_documents (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  source_id uuid not null,
  external_id text,
  title text not null check (char_length(btrim(title)) between 1 and 300),
  source_uri text,
  mime_type text,
  byte_size bigint check (byte_size is null or byte_size >= 0),
  checksum text,
  ingestion_status text not null default 'pending'
    check (ingestion_status in ('pending', 'processing', 'ready', 'failed', 'skipped', 'archived')),
  ingested_at timestamptz,
  last_error text,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fruto_knowledge_documents_source_tenant_fkey
    foreign key (source_id, empresa_id)
    references public.fruto_knowledge_sources(id, empresa_id)
    on delete cascade
);

create unique index if not exists fruto_knowledge_documents_id_empresa_id_key
  on public.fruto_knowledge_documents (id, empresa_id);
create unique index if not exists fruto_knowledge_documents_source_external_id_key
  on public.fruto_knowledge_documents (source_id, external_id)
  where external_id is not null;
create index if not exists fruto_knowledge_documents_empresa_status_idx
  on public.fruto_knowledge_documents (empresa_id, ingestion_status, updated_at desc);
create index if not exists fruto_knowledge_documents_source_idx
  on public.fruto_knowledge_documents (source_id, created_at desc);

create table if not exists public.fruto_knowledge_chunks (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  document_id uuid not null,
  chunk_index integer not null check (chunk_index >= 0),
  content text not null check (char_length(content) > 0),
  content_hash text,
  token_count integer check (token_count is null or token_count >= 0),
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fruto_knowledge_chunks_document_tenant_fkey
    foreign key (document_id, empresa_id)
    references public.fruto_knowledge_documents(id, empresa_id)
    on delete cascade,
  constraint fruto_knowledge_chunks_document_index_key unique (document_id, chunk_index)
);

create index if not exists fruto_knowledge_chunks_empresa_document_idx
  on public.fruto_knowledge_chunks (empresa_id, document_id, chunk_index);
-- Deliberately no vector column or pgvector extension in this foundation.

create table if not exists public.fruto_knowledge_ingestions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  source_id uuid not null,
  document_id uuid,
  status text not null default 'queued'
    check (status in ('queued', 'running', 'completed', 'failed', 'cancelled')),
  requested_by uuid default auth.uid() references public.profiles(id) on delete set null,
  started_at timestamptz,
  completed_at timestamptz,
  documents_total integer not null default 0 check (documents_total >= 0),
  documents_processed integer not null default 0 check (documents_processed >= 0),
  chunks_created integer not null default 0 check (chunks_created >= 0),
  error_code text,
  error_message text,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fruto_knowledge_ingestions_source_tenant_fkey
    foreign key (source_id, empresa_id)
    references public.fruto_knowledge_sources(id, empresa_id)
    on delete cascade,
  constraint fruto_knowledge_ingestions_document_tenant_fkey
    foreign key (document_id, empresa_id)
    references public.fruto_knowledge_documents(id, empresa_id)
    on delete set null (document_id),
  constraint fruto_knowledge_ingestions_progress_check
    check (documents_processed <= documents_total)
);

create index if not exists fruto_knowledge_ingestions_empresa_created_idx
  on public.fruto_knowledge_ingestions (empresa_id, created_at desc);
create index if not exists fruto_knowledge_ingestions_source_created_idx
  on public.fruto_knowledge_ingestions (source_id, created_at desc);
create index if not exists fruto_knowledge_ingestions_active_idx
  on public.fruto_knowledge_ingestions (empresa_id, status, created_at desc)
  where status in ('queued', 'running');

alter table public.fruto_knowledge_sources enable row level security;
alter table public.fruto_knowledge_documents enable row level security;
alter table public.fruto_knowledge_chunks enable row level security;
alter table public.fruto_knowledge_ingestions enable row level security;

grant select, insert, update, delete on public.fruto_knowledge_sources to authenticated;
grant select, insert, update, delete on public.fruto_knowledge_documents to authenticated;
grant select, insert, update, delete on public.fruto_knowledge_chunks to authenticated;
grant select, insert, update, delete on public.fruto_knowledge_ingestions to authenticated;

create policy "Knowledge sources are readable inside the active operation"
  on public.fruto_knowledge_sources for select to authenticated
  using ((select private.crm_has_empresa_access(empresa_id)));
create policy "Knowledge sources are manageable by operation managers"
  on public.fruto_knowledge_sources for insert to authenticated
  with check (
    (select private.crm_can_manage_empresa(empresa_id))
    and (created_by is null or created_by = (select auth.uid()))
  );
create policy "Knowledge sources updates require operation management"
  on public.fruto_knowledge_sources for update to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)))
  with check (
    (select private.crm_can_manage_empresa(empresa_id))
    and (created_by is null or created_by = (select auth.uid()))
  );
create policy "Knowledge sources deletes require operation management"
  on public.fruto_knowledge_sources for delete to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)));

create policy "Knowledge documents are readable inside the active operation"
  on public.fruto_knowledge_documents for select to authenticated
  using ((select private.crm_has_empresa_access(empresa_id)));
create policy "Knowledge documents are manageable by operation managers"
  on public.fruto_knowledge_documents for insert to authenticated
  with check (
    (select private.crm_can_manage_empresa(empresa_id))
    and (created_by is null or created_by = (select auth.uid()))
  );
create policy "Knowledge documents updates require operation management"
  on public.fruto_knowledge_documents for update to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)))
  with check (
    (select private.crm_can_manage_empresa(empresa_id))
    and (created_by is null or created_by = (select auth.uid()))
  );
create policy "Knowledge documents deletes require operation management"
  on public.fruto_knowledge_documents for delete to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)));

create policy "Knowledge chunks are readable inside the active operation"
  on public.fruto_knowledge_chunks for select to authenticated
  using ((select private.crm_has_empresa_access(empresa_id)));
create policy "Knowledge chunks are manageable by operation managers"
  on public.fruto_knowledge_chunks for insert to authenticated
  with check ((select private.crm_can_manage_empresa(empresa_id)));
create policy "Knowledge chunks updates require operation management"
  on public.fruto_knowledge_chunks for update to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)))
  with check ((select private.crm_can_manage_empresa(empresa_id)));
create policy "Knowledge chunks deletes require operation management"
  on public.fruto_knowledge_chunks for delete to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)));

create policy "Knowledge ingestions are readable inside the active operation"
  on public.fruto_knowledge_ingestions for select to authenticated
  using ((select private.crm_has_empresa_access(empresa_id)));
create policy "Knowledge ingestions are manageable by operation managers"
  on public.fruto_knowledge_ingestions for insert to authenticated
  with check (
    (select private.crm_can_manage_empresa(empresa_id))
    and (requested_by is null or requested_by = (select auth.uid()))
  );
create policy "Knowledge ingestions updates require operation management"
  on public.fruto_knowledge_ingestions for update to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)))
  with check (
    (select private.crm_can_manage_empresa(empresa_id))
    and (requested_by is null or requested_by = (select auth.uid()))
  );
create policy "Knowledge ingestions deletes require operation management"
  on public.fruto_knowledge_ingestions for delete to authenticated
  using ((select private.crm_can_manage_empresa(empresa_id)));

commit;
