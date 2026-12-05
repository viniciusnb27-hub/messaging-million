begin;

create or replace function private.eva_eden_runtime_observe_internal(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = 'pg_catalog', 'public', 'private', 'pgmq'
as $$
declare
  v_agents jsonb := '{}'::jsonb;
  v_queues jsonb := '[]'::jsonb;
  v_effects jsonb := '[]'::jsonb;
  v_flags jsonb := '[]'::jsonb;
  v_knowledge jsonb := '{}'::jsonb;
  v_latest_sync jsonb := null;
begin
  select jsonb_build_object(
    'total', count(*),
    'active', count(*) filter (where status::text = 'active'),
    'inactive', count(*) filter (where status::text <> 'active')
  )
  into v_agents
  from public.agents
  where empresa_id = p_empresa_id;

  if exists (select 1 from pg_extension where extname = 'pgmq') then
    select coalesce(jsonb_agg(to_jsonb(metric) order by metric.queue_name), '[]'::jsonb)
    into v_queues
    from pgmq.metrics_all() metric
    where metric.queue_name like 'eva_%' or metric.queue_name = 'eden_embeddings';
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'effect', effect,
        'mode', mode,
        'global_allowed', global_allowed,
        'updated_at', updated_at
      ) order by effect
    ),
    '[]'::jsonb
  )
  into v_effects
  from private.eva_external_effect_controls;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'flag_key', flag_key,
        'enabled', enabled,
        'config', config
      ) order by flag_key
    ),
    '[]'::jsonb
  )
  into v_flags
  from private.eva_feature_flag_defaults;

  select jsonb_build_object(
    'sources', (select count(*) from public.fruto_knowledge_sources s where s.empresa_id = p_empresa_id and coalesce(s.metadata ->> 'knowledge_scope', '') = 'EDEN'),
    'documents', (select count(*) from public.fruto_knowledge_documents d where d.empresa_id = p_empresa_id and coalesce(d.metadata ->> 'knowledge_scope', '') = 'EDEN' and d.superseded_at is null),
    'chunks', (select count(*) from public.fruto_knowledge_chunks c where c.empresa_id = p_empresa_id and coalesce(c.metadata ->> 'knowledge_scope', '') = 'EDEN'),
    'embedded_chunks', (select count(*) from public.fruto_knowledge_chunks c where c.empresa_id = p_empresa_id and coalesce(c.metadata ->> 'knowledge_scope', '') = 'EDEN' and c.embedding is not null),
    'pending_embeddings', (select count(*) from public.fruto_knowledge_chunks c where c.empresa_id = p_empresa_id and coalesce(c.metadata ->> 'knowledge_scope', '') = 'EDEN' and c.embedding_status = 'PENDING')
  )
  into v_knowledge;

  select to_jsonb(sync_row)
  into v_latest_sync
  from (
    select id, branch, commit_sha, mode, status, files_seen, files_changed,
           documents_upserted, chunks_created, embeddings_queued,
           conflicts_detected, started_at, completed_at
    from public.eva_eden_sync_runs
    where empresa_id = p_empresa_id
    order by started_at desc
    limit 1
  ) sync_row;

  return jsonb_build_object(
    'observed_at', now(),
    'empresa_id', p_empresa_id,
    'agents', v_agents,
    'queues', v_queues,
    'effects', v_effects,
    'feature_flags', v_flags,
    'knowledge', v_knowledge,
    'latest_sync', v_latest_sync
  );
end;
$$;

revoke all on function private.eva_eden_runtime_observe_internal(uuid) from public, anon, authenticated;
grant execute on function private.eva_eden_runtime_observe_internal(uuid) to service_role;

create or replace function public.eva_eden_runtime_observe(p_empresa_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = 'pg_catalog', 'public', 'private'
as $$
  select private.eva_eden_runtime_observe_internal(p_empresa_id);
$$;

revoke all on function public.eva_eden_runtime_observe(uuid) from public, anon, authenticated;
grant execute on function public.eva_eden_runtime_observe(uuid) to service_role;

commit;
