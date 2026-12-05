-- Canonical internal-only Agent Factory profile for Miguel.
-- The profile is versioned by eva_agent_versions; it never activates a model,
-- grants customer exposure, posts a ledger entry, or enables a money effect.
begin;

create or replace function private.eva_validate_finance_miguel_agent_version(
  p_name text,
  p_model_key text,
  p_prompt_hash text,
  p_prompt_source_ref text,
  p_config jsonb,
  p_required_capabilities text[],
  p_allowed_tools text[],
  p_customer_facing boolean
) returns void
language plpgsql
immutable
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_modes jsonb := jsonb_build_array(
    'READ','ANALYZE','EXPLAIN','PLAN','FORECAST','SIMULATE','RECOMMEND','PREPARE_APPROVAL'
  );
  v_forbidden jsonb := jsonb_build_array(
    'FINANCIAL_POSTING','PAYMENT','PIX','TED','PAYOUT','SETTLEMENT','PROFIT_DISTRIBUTION',
    'SELF_APPROVAL','SIMULATION_TO_ACTUAL','FORECAST_TO_ACTUAL',
    'UNAPPROVED_RULE_OR_PRICE_CHANGE','CLINICAL_INDIVIDUAL_DATA_USE'
  );
begin
  if p_customer_facing then
    raise exception 'Miguel is internal only and cannot be customer-facing' using errcode='22023';
  end if;
  if p_name <> 'Miguel — Agente Financeiro da EVA'
     or p_model_key is not null
     or p_prompt_hash <> 'sha256:4b5922063a6e7194a45c44eb4087dd7fea26baac486ab6e6d0c9395dc1e3e883'
     or p_prompt_source_ref <> 'docs/eden/EDEN-EVA-FINANCE-MAXIMUM-COMPLETENESS-PR156-20260820.md#identidade-canônica-do-agente-financeiro'
     or p_required_capabilities <> array['finance.management.read','finance.planning.read']
     or p_allowed_tools <> array['eva_eden_agent_context_snapshot','eva_financial_context_snapshot'] then
    raise exception 'Invalid canonical Miguel Agent Factory profile' using errcode='22023';
  end if;
  if coalesce((p_config->>'templateVersion')::integer,0) <> 1
     or p_config #>> '{identity,displayName}' <> 'Miguel'
     or p_config #>> '{identity,officialTitle}' <> 'Miguel — Agente Financeiro da EVA'
     or p_config #>> '{identity,identityStatus}' <> 'APPROVED'
     or p_config #>> '{identity,classification}' <> 'EVA_INTERNAL_FINANCE_SPECIALIST'
     or p_config #>> '{runtime,bindingStatus}' <> 'PENDING_VERSIONED_AGENT_FACTORY_PUBLICATION'
     or p_config #> '{runtime,allowedModes}' <> v_modes
     or p_config #> '{runtime,forbiddenActions}' <> v_forbidden
     or coalesce((p_config #>> '{runtime,customerFacing}')::boolean,true) is not false
     or coalesce((p_config #>> '{runtime,externalMoneyEffects}')::boolean,true) is not false
     or p_config #>> '{runtime,authorities,actuals}' <> 'FINANCE_V11'
     or p_config #>> '{runtime,authorities,rules}' <> 'EDEN'
     or p_config #>> '{runtime,authorities,planning}' <> 'EVA_FINANCIAL_INTELLIGENCE'
     or p_config #>> '{runtime,authorities,calculation}' <> 'DETERMINISTIC_FINANCIAL_ENGINES'
     or p_config #>> '{runtime,authorities,sensitiveApproval}' <> 'HUMAN_AUTHORIZED_MAKER_CHECKER'
     or coalesce((p_config #>> '{runtime,dataBoundary,clinicalIndividualDataAllowed}')::boolean,true) is not false
     or coalesce((p_config #>> '{runtime,dataBoundary,simulationMayBecomeActual}')::boolean,true) is not false
     or coalesce((p_config #>> '{runtime,dataBoundary,recommendationMayAuthorizeMoney}')::boolean,true) is not false then
    raise exception 'Invalid Miguel internal-only runtime boundary' using errcode='22023';
  end if;
end;
$$;
revoke all on function private.eva_validate_finance_miguel_agent_version(text,text,text,text,jsonb,text[],text[],boolean)
  from public,anon,authenticated;

create or replace function public.eva_agent_version_create(
  p_empresa_id uuid,p_product_id uuid,p_agent_key text,p_name text,p_model_key text,p_prompt_hash text,
  p_prompt_source_ref text,p_config jsonb,p_required_capabilities text[],p_allowed_tools text[],p_customer_facing boolean
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_version integer; v_row public.eva_agent_versions;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'orchestration.read',v_user) then
    raise exception 'Agent Factory access denied' using errcode='42501';
  end if;
  if p_agent_key='eva_finance_miguel' then
    perform private.eva_validate_finance_miguel_agent_version(
      p_name,p_model_key,p_prompt_hash,p_prompt_source_ref,coalesce(p_config,'{}'::jsonb),
      coalesce(p_required_capabilities,'{}'),coalesce(p_allowed_tools,'{}'),p_customer_facing
    );
  end if;
  select coalesce(max(version),0)+1 into v_version from public.eva_agent_versions
    where empresa_id=p_empresa_id and agent_key=p_agent_key;
  insert into public.eva_agent_versions(
    empresa_id,product_id,agent_key,version,name,model_key,prompt_hash,prompt_source_ref,config,
    required_capabilities,allowed_tools,customer_facing,customer_effect_allowed,created_by
  ) values (
    p_empresa_id,p_product_id,p_agent_key,v_version,p_name,p_model_key,p_prompt_hash,p_prompt_source_ref,
    coalesce(p_config,'{}'::jsonb),coalesce(p_required_capabilities,'{}'),coalesce(p_allowed_tools,'{}'),
    p_customer_facing,false,v_user
  ) returning * into v_row;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa_id,p_product_id,'automation.agent_version',v_row.id,'automation.agent_version.created','CLEVEL_DECISION',
    jsonb_build_object('agentKey',p_agent_key,'version',v_version,'lifecycle','DRAFT','externalEffects',false),v_user);
  return jsonb_build_object('agentVersion',to_jsonb(v_row),'externalEffects',false);
end;
$$;

revoke all on function public.eva_agent_version_create(uuid,uuid,text,text,text,text,text,jsonb,text[],text[],boolean) from public,anon;
grant execute on function public.eva_agent_version_create(uuid,uuid,text,text,text,text,text,jsonb,text[],text[],boolean) to authenticated;

commit;
