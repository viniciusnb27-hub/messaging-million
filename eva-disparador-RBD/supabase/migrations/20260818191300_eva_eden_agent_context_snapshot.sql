-- Governed user-delegated context projection for Eden/Orchestrator agents.
-- Identity is always available to an authenticated EVA actor. Full financial
-- context is included only when the same actor has finance planning read
-- capability; otherwise it is explicitly redacted.

begin;

create or replace function public.eva_eden_agent_context_snapshot(
  p_empresa_id uuid,
  p_product_key text default null,
  p_scenario_code text default 'base',
  p_period_month date default date_trunc('month', current_date)::date
) returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_financial jsonb;
  v_financial_authorized boolean := false;
begin
  if v_actor is null then
    raise exception 'Authenticated EVA actor required' using errcode='42501';
  end if;

  begin
    v_financial := public.eva_financial_context_snapshot(
      p_empresa_id,
      p_product_key,
      p_scenario_code,
      p_period_month
    );
    v_financial_authorized := true;
  exception
    when insufficient_privilege then
      v_financial := jsonb_build_object(
        'snapshotClass','EVA_FINANCIAL_CONTEXT',
        'readiness','NOT_AUTHORIZED',
        'mode','REDACTED',
        'actuals','null'::jsonb,
        'forecast','null'::jsonb,
        'health','null'::jsonb,
        'financialLimits','null'::jsonb,
        'sourceVersions','[]'::jsonb,
        'externalEffects',false
      );
  end;

  return jsonb_build_object(
    'snapshotClass','EVA_AGENT_CONTEXT',
    'actorId',v_actor,
    'empresaId',p_empresa_id,
    'productKey',p_product_key,
    'systemIdentity',jsonb_build_object(
      'name','EVA',
      'company','Yatta Tecnologia',
      'clientPositioning','IA proprietária da Yatta Tecnologia',
      'internalCategory','Business Operating System + AI Operating Layer',
      'canonicalSource','docs/eden/EDEN-EVA-PRODUCT-IDENTITY-20260818.md',
      'proprietaryQualification','Proprietary refers to the EVA product, orchestration, memory, rules, agents, workflows, business intelligence and Yatta integrations; it does not claim ownership of third-party foundation models.'
    ),
    'controlBoundary',jsonb_build_object(
      'cLevel','DEFINE_AND_APPROVE',
      'eden','CANONICAL_TRUTH_AND_RULES',
      'eva','CONTEXT_DECISION_COORDINATION',
      'policy','AUTHORIZE_OR_DENY',
      'commandBus','SENSITIVE_MUTATION_GATE',
      'finance','FINANCE_V11_SINGLE_ACTUALS_AUTHORITY'
    ),
    'financialContextAuthorized',v_financial_authorized,
    'financialContext',v_financial,
    'instructions',jsonb_build_array(
      'Do not claim ownership of third-party foundation models.',
      'Do not treat forecast as actual.',
      'Do not treat simulation or recommendation as authorization.',
      'Do not expose redacted financial context.',
      'Sensitive effects require Context, Capability, Policy and Command Bus authority.'
    ),
    'externalEffects',false,
    'generatedAt',now()
  );
end;
$$;

revoke all on function public.eva_eden_agent_context_snapshot(uuid,text,text,date)
  from public, anon;
grant execute on function public.eva_eden_agent_context_snapshot(uuid,text,text,date)
  to authenticated;

commit;
