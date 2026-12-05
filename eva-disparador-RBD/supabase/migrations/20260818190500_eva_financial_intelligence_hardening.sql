-- EVA Financial Intelligence hardening.
-- Simulations may override approved assumptions, but any remaining critical
-- driver gap must fail closed rather than silently becoming zero.

begin;

create or replace function public.eva_financial_simulate(
  p_model_version_id uuid,
  p_scenario_code text,
  p_question text,
  p_overrides jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_scenario_id uuid;
  v_result jsonb;
  v_simulation_id uuid;
  v_state text;
  v_missing text[] := '{}'::text[];
begin
  select m.empresa_id, s.id into v_empresa_id, v_scenario_id
  from public.eva_financial_model_versions v
  join public.eva_financial_models m on m.id=v.model_id
  join public.eva_financial_scenarios s on s.model_version_id=v.id and s.scenario_code=p_scenario_code
  where v.id=p_model_version_id and v.status in ('draft','approved');

  if not found or v_actor is null or not private.eva_financial_can_read(v_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_question,'')),'') is null then
    raise exception 'Simulation question is required' using errcode='22023';
  end if;
  if jsonb_typeof(coalesce(p_overrides,'{}'::jsonb)) <> 'object' then
    raise exception 'Simulation overrides must be a JSON object' using errcode='22023';
  end if;

  select coalesce(array_agg(driver_key order by driver_key), '{}'::text[])
    into v_missing
  from unnest(private.eva_financial_missing_core_drivers(v_scenario_id)) as missing(driver_key)
  where not (coalesce(p_overrides,'{}'::jsonb) ? driver_key);

  if coalesce(array_length(v_missing,1),0) > 0 then
    raise exception 'Simulation missing approved/overridden critical drivers: %', array_to_string(v_missing, ', ')
      using errcode='22023';
  end if;

  v_result := private.eva_financial_project(v_scenario_id,coalesce(p_overrides,'{}'::jsonb),false);
  v_state := coalesce(v_result->>'decisionState','HUMAN_APPROVAL_REQUIRED');

  insert into public.eva_financial_decision_simulations(
    empresa_id, model_version_id, scenario_id, question, overrides, result,
    decision_state, created_by
  ) values (
    v_empresa_id, p_model_version_id, v_scenario_id, trim(p_question),
    coalesce(p_overrides,'{}'::jsonb), v_result,
    case when v_state in ('SAFE','WATCH','RISK','BLOCK_RECOMMENDED','HUMAN_APPROVAL_REQUIRED')
      then v_state else 'HUMAN_APPROVAL_REQUIRED' end,
    v_actor
  ) returning id into v_simulation_id;

  return v_result || jsonb_build_object(
    'simulationId',v_simulation_id,
    'mode','DRY_RUN',
    'humanApprovalRequiredForRealEffect',true
  );
end;
$$;

revoke all on function public.eva_financial_simulate(uuid,text,text,jsonb) from public, anon;
grant execute on function public.eva_financial_simulate(uuid,text,text,jsonb) to authenticated;

commit;
