begin;

create or replace function public.eva_eden_canonical_empresa_id()
returns uuid
language sql
stable
security invoker
set search_path = 'pg_catalog', 'public'
as $$
  select id
  from public.crm_empresas
  where active and name = 'Yatta Tecnologia'
  order by id
  limit 1;
$$;

revoke all on function public.eva_eden_canonical_empresa_id() from public, anon, authenticated;
grant execute on function public.eva_eden_canonical_empresa_id() to service_role;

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
  with scope as (
    select distinct empresa_id
    from (
      values (p_empresa_id), (public.eva_eden_canonical_empresa_id())
    ) scopes(empresa_id)
    where empresa_id is not null
  ),
  ranked as (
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
      case when c.empresa_id = p_empresa_id then 0.05::double precision else 0::double precision end as local_scope_boost,
      c.metadata
    from public.fruto_knowledge_chunks c
    join scope allowed_scope on allowed_scope.empresa_id = c.empresa_id
    join public.fruto_knowledge_documents d on d.id = c.document_id and d.empresa_id = c.empresa_id
    join public.fruto_knowledge_sources s on s.id = d.source_id and s.empresa_id = c.empresa_id
    where coalesce(c.metadata ->> 'knowledge_scope', '') = 'EDEN'
      and d.lifecycle_status in ('APPROVED', 'EFFECTIVE')
      and d.superseded_at is null
      and d.sensitivity <> 'SECRET'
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
    least(
      1::double precision,
      (case when ranked.keyword_score > 0 then least(1::double precision, ranked.keyword_score * 4) else 0 end * 0.58)
      + ranked.semantic_score * 0.42
      + ranked.local_scope_boost
    ) as combined_score,
    ranked.metadata
  from ranked
  order by combined_score desc, keyword_score desc, semantic_score desc
  limit greatest(1, least(coalesce(p_limit, 8), 20));
$$;

revoke all on function public.eva_eden_hybrid_search(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function public.eva_eden_hybrid_search(uuid, text, text, integer) to service_role;

commit;
