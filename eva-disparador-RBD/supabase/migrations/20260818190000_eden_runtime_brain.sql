begin;

create extension if not exists vector with schema extensions;

-- Existing knowledge foundation is elevated instead of duplicated.
alter table public.fruto_knowledge_sources
  add column if not exists authority_class text not null default 'DOMAIN_KNOWLEDGE',
  add column if not exists canonical_path text,
  add column if not exists canonical_branch text,
  add column if not exists canonical_commit_sha text,
  add column if not exists canonical_blob_sha text,
  add column if not exists lifecycle_status text not null default 'DRAFT',
  add column if not exists sensitivity text not null default 'INTERNAL';

alter table public.fruto_knowledge_documents
  add column if not exists authority_class text not null default 'DOMAIN_KNOWLEDGE',
  add column if not exists lifecycle_status text not null default 'DRAFT',
  add column if not exists domain text,
  add column if not exists source_branch text,
  add column if not exists source_commit_sha text,
  add column if not exists source_blob_sha text,
  add column if not exists effective_from timestamptz,
  add column if not exists superseded_at timestamptz,
  add column if not exists sensitivity text not null default 'INTERNAL';

alter table public.fruto_knowledge_chunks
  add column if not exists embedding extensions.vector(768),
  add column if not exists embedding_model text,
  add column if not exists embedding_dimensions integer,
  add column if not exists embedding_status text not null default 'PENDING',
  add column if not exists embedded_at timestamptz;

alter table public.fruto_knowledge_chunks
  add column if not exists fts tsvector
    generated always as (to_tsvector('portuguese'::regconfig, coalesce(content, ''))) stored;

create index if not exists fruto_knowledge_chunks_fts_idx
  on public.fruto_knowledge_chunks using gin (fts);

create index if not exists fruto_knowledge_chunks_embedding_hnsw_idx
  on public.fruto_knowledge_chunks using hnsw (embedding extensions.vector_cosine_ops)
  where embedding is not null;

create index if not exists fruto_knowledge_documents_authority_idx
  on public.fruto_knowledge_documents (empresa_id, authority_class, lifecycle_status, updated_at desc);

create index if not exists fruto_knowledge_sources_authority_idx
  on public.fruto_knowledge_sources (empresa_id, authority_class, lifecycle_status, updated_at desc);

create table if not exists public.eva_eden_rules (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  rule_key text not null,
  title text not null,
  domain text not null,
  rule_type text not null default 'BUSINESS',
  lifecycle_status text not null default 'DRAFT',
  precedence integer not null default 100,
  content jsonb not null default '{}'::jsonb,
  source_path text not null,
  source_commit_sha text not null,
  source_blob_sha text,
  source_document_id uuid references public.fruto_knowledge_documents(id) on delete set null,
  effective_from timestamptz,
  superseded_at timestamptz,
  sensitivity text not null default 'INTERNAL',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, rule_key, source_commit_sha)
);

create table if not exists public.eva_eden_decisions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  decision_key text not null,
  title text not null,
  domain text not null,
  lifecycle_status text not null default 'DRAFT',
  decision jsonb not null default '{}'::jsonb,
  rationale text,
  owner_label text,
  source_path text not null,
  source_commit_sha text not null,
  source_blob_sha text,
  source_document_id uuid references public.fruto_knowledge_documents(id) on delete set null,
  effective_from timestamptz,
  superseded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, decision_key, source_commit_sha)
);

create table if not exists public.eva_eden_runtime_facts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  fact_key text not null,
  domain text not null,
  memory_class text not null default 'OPERATIONAL',
  value jsonb not null default '{}'::jsonb,
  evidence_class text not null default 'OBSERVED',
  source_kind text not null default 'RUNTIME',
  source_ref text,
  source_commit_sha text,
  observed_at timestamptz not null default now(),
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  unique (empresa_id, fact_key, observed_at)
);

create table if not exists public.eva_eden_conflicts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  conflict_key text not null,
  domain text not null,
  severity text not null default 'MEDIUM',
  status text not null default 'OPEN',
  left_ref jsonb not null default '{}'::jsonb,
  right_ref jsonb not null default '{}'::jsonb,
  summary text not null,
  detected_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolution_ref text,
  unique (empresa_id, conflict_key, status)
);

create table if not exists public.eva_eden_snapshots (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  actor_user_id uuid,
  product_id uuid,
  snapshot_class text not null default 'QUERY',
  context jsonb not null default '{}'::jsonb,
  source_refs jsonb not null default '[]'::jsonb,
  source_hash text,
  expires_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.eva_eden_query_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  actor_user_id uuid,
  action text not null,
  query_hash text not null,
  snapshot_id uuid references public.eva_eden_snapshots(id) on delete set null,
  result_class text,
  confidence numeric(5,4),
  model text,
  input_tokens integer,
  output_tokens integer,
  estimated_cost_usd numeric(14,8),
  latency_ms integer,
  source_refs jsonb not null default '[]'::jsonb,
  reason_code text,
  created_at timestamptz not null default now()
);

create table if not exists public.eva_eden_sync_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  source_kind text not null default 'GITHUB',
  branch text not null,
  commit_sha text not null,
  mode text not null default 'CHANGED_ONLY',
  status text not null default 'RUNNING',
  files_seen integer not null default 0,
  files_changed integer not null default 0,
  documents_upserted integer not null default 0,
  chunks_created integer not null default 0,
  embeddings_queued integer not null default 0,
  conflicts_detected integer not null default 0,
  error_code text,
  error_message text,
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  metadata jsonb not null default '{}'::jsonb
);

create table if not exists public.eva_eden_recommendations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  recommendation_key text not null,
  domain text not null,
  status text not null default 'DRAFT',
  risk_class text not null default 'READ_ONLY',
  title text not null,
  recommendation jsonb not null default '{}'::jsonb,
  source_refs jsonb not null default '[]'::jsonb,
  estimated_cost jsonb not null default '{}'::jsonb,
  requires_human_approval boolean not null default true,
  created_by text not null default 'EDEN',
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid,
  unique (empresa_id, recommendation_key, status)
);

alter table public.eva_eden_rules enable row level security;
alter table public.eva_eden_decisions enable row level security;
alter table public.eva_eden_runtime_facts enable row level security;
alter table public.eva_eden_conflicts enable row level security;
alter table public.eva_eden_snapshots enable row level security;
alter table public.eva_eden_query_audit enable row level security;
alter table public.eva_eden_sync_runs enable row level security;
alter table public.eva_eden_recommendations enable row level security;

create or replace function private.eva_eden_can_read(p_empresa_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = 'pg_catalog', 'public', 'private'
as $$
declare
  v_user uuid := private.eva_resolve_profile_user_id((select auth.uid()));
begin
  return v_user is not null
    and private.eva_profile_is_active(v_user)
    and (
      private.has_role(v_user, 'admin'::public.app_role)
      or exists (
        select 1
        from public.crm_empresa_members membership
        where membership.empresa_id = p_empresa_id
          and membership.user_id = v_user
          and membership.active
          and membership.role::text in ('admin', 'c_level', 'operator')
      )
    );
end;
$$;

create or replace function private.eva_eden_can_manage(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = 'pg_catalog', 'public', 'private'
as $$
  select private.eva_eden_can_read(p_empresa_id);
$$;

revoke all on function private.eva_eden_can_read(uuid) from public;
revoke all on function private.eva_eden_can_manage(uuid) from public;
grant execute on function private.eva_eden_can_read(uuid) to authenticated, service_role;
grant execute on function private.eva_eden_can_manage(uuid) to authenticated, service_role;

-- Existing knowledge tables serve other products too. Restrictive policies only tighten EDEN rows.
drop policy if exists "Eden knowledge sources require elevated access" on public.fruto_knowledge_sources;
create policy "Eden knowledge sources require elevated access"
on public.fruto_knowledge_sources
as restrictive
for select
to authenticated
using (
  coalesce(metadata ->> 'knowledge_scope', '') <> 'EDEN'
  or private.eva_eden_can_read(empresa_id)
);

drop policy if exists "Eden knowledge documents require elevated access" on public.fruto_knowledge_documents;
create policy "Eden knowledge documents require elevated access"
on public.fruto_knowledge_documents
as restrictive
for select
to authenticated
using (
  coalesce(metadata ->> 'knowledge_scope', '') <> 'EDEN'
  or private.eva_eden_can_read(empresa_id)
);

drop policy if exists "Eden knowledge chunks require elevated access" on public.fruto_knowledge_chunks;
create policy "Eden knowledge chunks require elevated access"
on public.fruto_knowledge_chunks
as restrictive
for select
to authenticated
using (
  coalesce(metadata ->> 'knowledge_scope', '') <> 'EDEN'
  or private.eva_eden_can_read(empresa_id)
);

drop policy if exists "Eden knowledge ingestions require elevated access" on public.fruto_knowledge_ingestions;
create policy "Eden knowledge ingestions require elevated access"
on public.fruto_knowledge_ingestions
as restrictive
for select
to authenticated
using (
  coalesce(metadata ->> 'knowledge_scope', '') <> 'EDEN'
  or private.eva_eden_can_read(empresa_id)
);

create policy "Eden rules elevated read"
on public.eva_eden_rules for select to authenticated
using (private.eva_eden_can_read(empresa_id));

create policy "Eden decisions elevated read"
on public.eva_eden_decisions for select to authenticated
using (private.eva_eden_can_read(empresa_id));

create policy "Eden runtime facts elevated read"
on public.eva_eden_runtime_facts for select to authenticated
using (private.eva_eden_can_read(empresa_id));

create policy "Eden conflicts elevated read"
on public.eva_eden_conflicts for select to authenticated
using (private.eva_eden_can_read(empresa_id));

create policy "Eden snapshots own elevated read"
on public.eva_eden_snapshots for select to authenticated
using (private.eva_eden_can_read(empresa_id) and (actor_user_id is null or actor_user_id = (select auth.uid())));

create policy "Eden query audit own elevated read"
on public.eva_eden_query_audit for select to authenticated
using (private.eva_eden_can_read(empresa_id) and (actor_user_id is null or actor_user_id = (select auth.uid())));

create policy "Eden sync elevated read"
on public.eva_eden_sync_runs for select to authenticated
using (private.eva_eden_can_read(empresa_id));

create policy "Eden recommendations elevated read"
on public.eva_eden_recommendations for select to authenticated
using (private.eva_eden_can_read(empresa_id));

create index if not exists eva_eden_rules_current_idx
  on public.eva_eden_rules (empresa_id, domain, lifecycle_status, precedence, updated_at desc);
create index if not exists eva_eden_decisions_current_idx
  on public.eva_eden_decisions (empresa_id, domain, lifecycle_status, updated_at desc);
create index if not exists eva_eden_runtime_facts_current_idx
  on public.eva_eden_runtime_facts (empresa_id, domain, observed_at desc);
create index if not exists eva_eden_conflicts_open_idx
  on public.eva_eden_conflicts (empresa_id, severity, detected_at desc) where status = 'OPEN';
create index if not exists eva_eden_snapshots_actor_idx
  on public.eva_eden_snapshots (empresa_id, actor_user_id, created_at desc);
create index if not exists eva_eden_query_audit_actor_idx
  on public.eva_eden_query_audit (empresa_id, actor_user_id, created_at desc);
create index if not exists eva_eden_sync_runs_latest_idx
  on public.eva_eden_sync_runs (empresa_id, started_at desc);

create or replace function public.eva_eden_hybrid_search(
  p_empresa_id uuid,
  p_query text,
  p_embedding text default null,
  p_limit integer default 8
)
returns table (
  chunk_id uuid,
  document_id uuid,
  title text,
  content text,
  source_uri text,
  source_path text,
  source_commit_sha text,
  lifecycle_status text,
  authority_class text,
  keyword_score double precision,
  semantic_score double precision,
  combined_score double precision,
  metadata jsonb
)
language sql
stable
security invoker
set search_path = 'pg_catalog', 'public', 'extensions'
as $$
  with ranked as (
    select
      c.id as chunk_id,
      d.id as document_id,
      d.title,
      c.content,
      d.source_uri,
      coalesce(d.metadata ->> 'source_path', s.canonical_path, d.source_uri) as source_path,
      d.source_commit_sha,
      d.lifecycle_status,
      d.authority_class,
      ts_rank_cd(c.fts, websearch_to_tsquery('portuguese'::regconfig, coalesce(p_query, '')))::double precision as keyword_score,
      case
        when p_embedding is null or c.embedding is null then 0::double precision
        else greatest(0::double precision, 1::double precision - (c.embedding <=> p_embedding::extensions.vector(768)))
      end as semantic_score,
      c.metadata
    from public.fruto_knowledge_chunks c
    join public.fruto_knowledge_documents d on d.id = c.document_id
    join public.fruto_knowledge_sources s on s.id = d.source_id
    where c.empresa_id = p_empresa_id
      and d.empresa_id = p_empresa_id
      and s.empresa_id = p_empresa_id
      and coalesce(c.metadata ->> 'knowledge_scope', '') = 'EDEN'
      and d.lifecycle_status in ('APPROVED', 'EFFECTIVE')
      and d.superseded_at is null
      and (
        c.fts @@ websearch_to_tsquery('portuguese'::regconfig, coalesce(p_query, ''))
        or (p_embedding is not null and c.embedding is not null)
      )
  )
  select
    ranked.chunk_id,
    ranked.document_id,
    ranked.title,
    ranked.content,
    ranked.source_uri,
    ranked.source_path,
    ranked.source_commit_sha,
    ranked.lifecycle_status,
    ranked.authority_class,
    ranked.keyword_score,
    ranked.semantic_score,
    (
      case when ranked.keyword_score > 0 then least(1::double precision, ranked.keyword_score * 4) else 0 end * 0.58
      + ranked.semantic_score * 0.42
    ) as combined_score,
    ranked.metadata
  from ranked
  order by combined_score desc, keyword_score desc, semantic_score desc
  limit greatest(1, least(coalesce(p_limit, 8), 20));
$$;

revoke all on function public.eva_eden_hybrid_search(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function public.eva_eden_hybrid_search(uuid, text, text, integer) to service_role;

-- Separate queue prevents generic AI backlog from delaying knowledge freshness.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pgmq')
     and not exists (select 1 from pgmq.meta where queue_name = 'eden_embeddings') then
    perform pgmq.create('eden_embeddings');
  end if;
end;
$$;

commit;
