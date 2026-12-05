-- Eden knowledge foundation.
-- The PR156 brain originally assumed Fruto knowledge tables existed in every
-- environment. A clean main reset proves that is not a safe assumption.
-- Create the shared knowledge substrate only when absent, then the next
-- migration elevates it with Eden authority/lifecycle/vector fields.

begin;

create table if not exists public.fruto_knowledge_sources (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  agent_id uuid,
  name text not null,
  source_type text not null default 'manual',
  source_uri text,
  sync_status text not null default 'pending',
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  last_ingested_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists fruto_knowledge_sources_empresa_name_uq
  on public.fruto_knowledge_sources (empresa_id, name);
create index if not exists fruto_knowledge_sources_empresa_idx
  on public.fruto_knowledge_sources (empresa_id, updated_at desc);

create table if not exists public.fruto_knowledge_documents (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  source_id uuid references public.fruto_knowledge_sources(id) on delete set null,
  external_id text,
  title text not null,
  source_uri text,
  mime_type text,
  byte_size bigint,
  checksum text,
  ingestion_status text not null default 'pending',
  ingested_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists fruto_knowledge_documents_external_uq
  on public.fruto_knowledge_documents (empresa_id, external_id)
  where external_id is not null;
create index if not exists fruto_knowledge_documents_source_idx
  on public.fruto_knowledge_documents (source_id, updated_at desc);
create index if not exists fruto_knowledge_documents_empresa_idx
  on public.fruto_knowledge_documents (empresa_id, updated_at desc);

create table if not exists public.fruto_knowledge_chunks (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  document_id uuid not null references public.fruto_knowledge_documents(id) on delete cascade,
  chunk_index integer not null check (chunk_index >= 0),
  content text not null,
  content_hash text,
  token_count integer,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (document_id, chunk_index)
);

create index if not exists fruto_knowledge_chunks_empresa_idx
  on public.fruto_knowledge_chunks (empresa_id, created_at desc);
create index if not exists fruto_knowledge_chunks_document_idx
  on public.fruto_knowledge_chunks (document_id, chunk_index);

create table if not exists public.fruto_knowledge_ingestions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  source_id uuid references public.fruto_knowledge_sources(id) on delete set null,
  document_id uuid references public.fruto_knowledge_documents(id) on delete set null,
  status text not null default 'pending',
  error_code text,
  error_message text,
  metadata jsonb not null default '{}'::jsonb,
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists fruto_knowledge_ingestions_empresa_idx
  on public.fruto_knowledge_ingestions (empresa_id, started_at desc);

alter table public.fruto_knowledge_sources enable row level security;
alter table public.fruto_knowledge_documents enable row level security;
alter table public.fruto_knowledge_chunks enable row level security;
alter table public.fruto_knowledge_ingestions enable row level security;

-- No generic browser-write grants are introduced here. Eden runtime/sync uses
-- the server-side service role after its own user/internal authorization gate.
revoke insert, update, delete on public.fruto_knowledge_sources from authenticated;
revoke insert, update, delete on public.fruto_knowledge_documents from authenticated;
revoke insert, update, delete on public.fruto_knowledge_chunks from authenticated;
revoke insert, update, delete on public.fruto_knowledge_ingestions from authenticated;

commit;
