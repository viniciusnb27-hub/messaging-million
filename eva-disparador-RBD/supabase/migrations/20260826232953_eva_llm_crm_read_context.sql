begin;

-- Aggregate-only CRM context for the private EVA LLM. This RPC deliberately
-- returns no lead names, contacts, notes, identifiers, or tenant-controlled
-- free text. Pipeline/stage labels are intentionally excluded: they are
-- user-provided text and could contain PII or inject model instructions.
create or replace function public.eva_llm_crm_read_context(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_runtime_context jsonb;
  v_active_leads integer;
  v_total_leads integer;
  v_pipeline_count integer;
  v_stage_count integer;
begin
  if v_user is null or p_empresa_id is null then
    raise exception 'Sessao e empresa obrigatorias' using errcode = '42501';
  end if;

  v_runtime_context := public.eva_my_runtime_context(p_empresa_id);
  if coalesce((v_runtime_context ->> 'ownerCLevel')::boolean, false) is not true then
    raise exception 'Contexto CRM LLM restrito ao C-Level owner' using errcode = '42501';
  end if;

  select count(*) filter (where lead.lifecycle_status = 'active')::integer,
         count(*)::integer
    into v_active_leads, v_total_leads
  from public.crm_leads lead
  where lead.empresa_id = p_empresa_id;

  select count(*)::integer
    into v_pipeline_count
  from public.pipelines pipeline
  where pipeline.empresa_id = p_empresa_id;

  select count(*)::integer
    into v_stage_count
  from public.pipeline_stages stage
  where stage.empresa_id = p_empresa_id;

  return jsonb_build_object(
    'schemaVersion', 1,
    'source', 'crm.aggregate.read_only',
    'generatedAt', now(),
    'funnel', jsonb_build_object(
      'activeLeadCount', coalesce(v_active_leads, 0),
      'totalLeadCount', coalesce(v_total_leads, 0),
      'pipelineCount', coalesce(v_pipeline_count, 0),
      'stageCount', coalesce(v_stage_count, 0)
    )
  );
end;
$$;

revoke all on function public.eva_llm_crm_read_context(uuid) from public, anon;
grant execute on function public.eva_llm_crm_read_context(uuid) to authenticated;

comment on function public.eva_llm_crm_read_context(uuid) is
  'Aggregate-only CRM context for the private EVA LLM; owner C-Level and empresa scoped.';

commit;
