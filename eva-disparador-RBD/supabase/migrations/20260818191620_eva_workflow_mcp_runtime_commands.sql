-- Specialized commands for Workflow Studio and MCP Control Plane.
begin;

create or replace function public.eva_workflow_run_start(
  p_workflow_version_id uuid,
  p_mode text default 'SHADOW',
  p_input jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_version public.eva_workflow_versions;
  v_workflow public.eva_workflows;
  v_switch public.eva_effect_switchboard;
  v_run public.eva_workflow_runs;
begin
  select * into v_version from public.eva_workflow_versions where id=p_workflow_version_id;
  if not found then raise exception 'Workflow version not found' using errcode='22023'; end if;
  select * into v_workflow from public.eva_workflows where id=v_version.workflow_id;
  if not found then raise exception 'Workflow not found' using errcode='22023'; end if;
  if v_user is null or not private.eva_has_capability(v_workflow.empresa_id,'orchestration.read',v_user) then
    raise exception 'Workflow execution denied' using errcode='42501';
  end if;
  if p_mode not in ('SHADOW','FAKE','CANARY','ACTIVE') then raise exception 'Invalid workflow mode' using errcode='22023'; end if;
  if p_mode in ('CANARY','ACTIVE') then
    select * into v_switch from public.eva_effect_switchboard
    where empresa_id=v_workflow.empresa_id
      and product_id is not distinct from v_workflow.product_id
      and effect_key='workflow:'||v_workflow.workflow_key;
    if not found or v_switch.mode<>p_mode then
      raise exception 'Workflow real-effect mode is not explicitly authorized' using errcode='42501';
    end if;
    -- The run is still only a governed execution request. Tool/provider effects
    -- must independently pass their own switch + runtime GO boundary.
  end if;

  insert into public.eva_workflow_runs(
    empresa_id,product_id,workflow_version_id,mode,status,input,external_effects,started_by
  ) values(
    v_workflow.empresa_id,v_workflow.product_id,v_version.id,p_mode,'QUEUED',coalesce(p_input,'{}'::jsonb),false,v_user
  ) returning * into v_run;

  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values(
    v_workflow.empresa_id,v_workflow.product_id,'automation.workflow_run',v_run.id,
    'automation.workflow_run.queued','WORKFLOW_AUTOMATION',
    jsonb_build_object('workflowKey',v_workflow.workflow_key,'version',v_version.version,'mode',p_mode,'externalEffects',false),v_user
  );

  return jsonb_build_object('run',to_jsonb(v_run),'externalEffects',false);
end;
$$;

create or replace function public.eva_mcp_tool_policy_upsert(
  p_empresa_id uuid,
  p_product_id uuid,
  p_server_key text,
  p_tool_name text,
  p_state_mode text,
  p_required_capabilities text[],
  p_allowed_agent_keys text[],
  p_pii_mode text,
  p_timeout_ms integer,
  p_max_retries integer,
  p_enabled boolean,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_row public.eva_mcp_tool_policies;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id,v_user)
     or not private.eva_has_capability(p_empresa_id,'integrations.read',v_user)
     or not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level MCP policy authority required' using errcode='42501';
  end if;
  if p_state_mode not in ('READ','COMMAND_ONLY','DENY') then raise exception 'Invalid MCP state mode' using errcode='22023'; end if;
  if p_pii_mode not in ('DENY','MINIMIZE') then raise exception 'Invalid PII mode' using errcode='22023'; end if;
  if p_timeout_ms<1000 or p_timeout_ms>120000 or p_max_retries<0 or p_max_retries>3 then
    raise exception 'Invalid MCP budget' using errcode='22023';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'MCP policy reason required' using errcode='22023'; end if;
  if p_enabled and p_state_mode<>'DENY' and (
    lower(p_server_key) like '%generic%sql%' or lower(p_tool_name) in ('sql','query','execute_sql','run_sql','raw_query')
  ) then raise exception 'Generic SQL MCP tools are forbidden' using errcode='42501'; end if;

  insert into public.eva_mcp_tool_policies(
    empresa_id,product_id,server_key,tool_name,state_mode,required_capabilities,allowed_agent_keys,
    pii_mode,timeout_ms,max_retries,enabled,metadata,created_by,updated_by
  ) values(
    p_empresa_id,p_product_id,p_server_key,p_tool_name,p_state_mode,coalesce(p_required_capabilities,'{}'),
    coalesce(p_allowed_agent_keys,'{}'),p_pii_mode,p_timeout_ms,p_max_retries,p_enabled,
    jsonb_build_object('reason',left(p_reason,500)),v_user,v_user
  )
  on conflict(empresa_id,product_id,server_key,tool_name) do update set
    state_mode=excluded.state_mode,required_capabilities=excluded.required_capabilities,
    allowed_agent_keys=excluded.allowed_agent_keys,pii_mode=excluded.pii_mode,
    timeout_ms=excluded.timeout_ms,max_retries=excluded.max_retries,enabled=excluded.enabled,
    metadata=excluded.metadata,updated_by=v_user,updated_at=now()
  returning * into v_row;

  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values(
    p_empresa_id,p_product_id,'integrations.mcp_policy',v_row.id,'integrations.mcp_policy.updated','CLEVEL_DECISION',
    jsonb_build_object('serverKey',p_server_key,'toolName',p_tool_name,'mode',p_state_mode,'enabled',p_enabled,'externalEffects',false),v_user
  );
  return jsonb_build_object('policy',to_jsonb(v_row),'externalEffects',false);
end;
$$;

revoke all on function public.eva_workflow_run_start(uuid,text,jsonb) from public,anon;
grant execute on function public.eva_workflow_run_start(uuid,text,jsonb) to authenticated;
revoke all on function public.eva_mcp_tool_policy_upsert(uuid,uuid,text,text,text,text[],text[],text,integer,integer,boolean,text) from public,anon;
grant execute on function public.eva_mcp_tool_policy_upsert(uuid,uuid,text,text,text,text[],text[],text,integer,integer,boolean,text) to authenticated;

commit;
