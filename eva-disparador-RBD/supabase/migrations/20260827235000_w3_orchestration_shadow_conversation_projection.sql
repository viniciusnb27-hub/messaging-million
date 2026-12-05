-- W3: one governed, tenant-scoped observability projection for orchestration.
--
-- This does not own a journey, enqueue a handoff, or operate an agent. It only
-- composes existing conversation, CRM, handoff and SHADOW-trace authorities.
-- In particular, a human takeover remains the runtime authority: this view
-- reports the policy boundary but cannot make an AI or human transition.

create or replace function public.eva_orchestration_shadow_conversation_snapshot(
  p_empresa_id uuid,
  p_conversation_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_conversation public.conversations;
  v_lead public.crm_leads;
  v_handoff jsonb;
  v_handoff_at timestamptz;
  -- This authority is optional in the narrow CI schema. Keep the full
  -- production projection when it exists, but never make deployment depend
  -- on resolving the optional relation.
  v_handoff_authority_available boolean := to_regclass('public.agent_handoff_jobs') is not null;
  v_trace jsonb;
  v_trace_at timestamptz;
begin
  if v_user is null
    or not private.eva_has_capability(p_empresa_id, 'orchestration.read', v_user) then
    raise exception 'Orchestration SHADOW projection access denied' using errcode = '42501';
  end if;

  select * into v_conversation
  from public.conversations conversation
  where conversation.id = p_conversation_id
    and conversation.empresa_id = p_empresa_id;
  if not found then
    raise exception 'Conversation not found' using errcode = '22023';
  end if;

  select * into v_lead
  from public.crm_leads lead
  where lead.conversation_id = p_conversation_id
    and lead.empresa_id = p_empresa_id
  order by lead.updated_at desc, lead.id desc
  limit 1;

  if v_handoff_authority_available then
    execute $handoff$
      select
        jsonb_build_object(
          'handoffId', handoff.id,
          'status', handoff.status,
          'fromAgentId', handoff.from_agent_id,
          'toAgentId', handoff.to_agent_id,
          'triggerSource', handoff.trigger_source,
          'createdAt', handoff.created_at,
          'completedAt', handoff.completed_at
        ),
        greatest(handoff.updated_at, handoff.created_at)
      from public.agent_handoff_jobs handoff
      where handoff.empresa_id = $1
        and handoff.conversation_id = $2
      order by greatest(handoff.updated_at, handoff.created_at) desc, handoff.id desc
      limit 1
    $handoff$
    into v_handoff, v_handoff_at
    using p_empresa_id, p_conversation_id;
  end if;

  -- Only the structured, non-content decision crosses this boundary.
  select
    jsonb_build_object(
      'traceId', trace.trace_id,
      'mode', trace.mode,
      'selectedAgent', trace.selected_agent,
      'intent', trace.intent,
      'salesState', trace.sales_state,
      'reasonCodes', trace.reason_codes,
      'riskCodes', trace.risk_codes,
      'legacyFlowAffected', trace.should_affect_legacy_flow,
      'auditorCustomerEffect', trace.auditor_customer_effect,
      'createdAt', trace.created_at
    ),
    trace.created_at
  into v_trace, v_trace_at
  from public.eva_orchestrator_shadow_traces trace
  where trace.tenant_id = p_empresa_id
    and trace.conversation_id = p_conversation_id
  order by trace.created_at desc, trace.id desc
  limit 1;

  return jsonb_build_object(
    'snapshotClass', 'EVA_ORCHESTRATION_SHADOW_CONVERSATION',
    'mode', 'SHADOW_READ_ONLY',
    'empresaId', p_empresa_id,
    'conversationId', p_conversation_id,
    'generatedAt', now(),
    'sources', jsonb_build_object(
      'conversation', private.eva_crm_shadow_observation(
        'conversations',
        coalesce(v_conversation.last_message_at, v_conversation.created_at),
        jsonb_build_object('agentId', v_conversation.agent_id)
      ),
      'crm', private.eva_crm_shadow_observation(
        'crm_leads',
        v_lead.updated_at,
        case when v_lead.id is null then null else jsonb_build_object(
          'leadId', v_lead.id,
          'lifecycleStatus', v_lead.lifecycle_status,
          'stageId', v_lead.stage_id,
          'assignedSellerId', v_lead.assigned_seller_id
        ) end,
        case when v_lead.id is null then 'NO_CRM_LEAD_OBSERVATION' end
      ),
      'handoff', private.eva_crm_shadow_observation(
        'agent_handoff_jobs',
        v_handoff_at,
        v_handoff,
        case
          when not v_handoff_authority_available then 'HANDOFF_AUTHORITY_UNAVAILABLE'
          when v_handoff is null then 'NO_HANDOFF_OBSERVATION'
        end
      ),
      'shadowTrace', private.eva_crm_shadow_observation(
        'eva_orchestrator_shadow_traces',
        v_trace_at,
        v_trace,
        case when v_trace is null then 'NO_SHADOW_TRACE_OBSERVATION' end
      )
    ),
    'humanControlPolicy', jsonb_build_object(
      'state', 'HUMAN_TAKEOVER_SUPERSEDES_AI',
      'aiBehaviorWhileHumanControls', 'OBSERVE_SUMMARIZE_SUGGEST_ONLY',
      'mutationAuthority', 'COMMAND_BUS_AND_HUMAN_POLICY_REQUIRED'
    ),
    'externalEffects', false
  );
end;
$$;

revoke all on function public.eva_orchestration_shadow_conversation_snapshot(uuid, uuid)
  from public, anon;
grant execute on function public.eva_orchestration_shadow_conversation_snapshot(uuid, uuid)
  to authenticated;

comment on function public.eva_orchestration_shadow_conversation_snapshot(uuid, uuid) is
  'Tenant-scoped orchestration SHADOW read model. Contains no message content, contact identity, provider payload or mutation path.';
