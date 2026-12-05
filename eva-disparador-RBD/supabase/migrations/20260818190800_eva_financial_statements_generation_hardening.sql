-- Ensure projected statements always consume the same persisted deterministic
-- forecast detail used by the Finance Intelligence read model.

begin;

create or replace function public.eva_financial_generate_projected_statements(
  p_model_version_id uuid,
  p_scenario_code text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_scenario_id uuid;
  v_forecast jsonb;
  v_result jsonb;
begin
  select m.empresa_id, s.id into v_empresa_id, v_scenario_id
  from public.eva_financial_model_versions v
  join public.eva_financial_models m on m.id=v.model_id
  join public.eva_financial_scenarios s on s.model_version_id=v.id and s.scenario_code=p_scenario_code
  where v.id=p_model_version_id and v.status in ('draft','approved');

  if not found or v_actor is null or not private.eva_financial_can_read(v_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;

  -- The private deterministic engine owns the calculation and materializes the
  -- exact monthly detail consumed by the three-statement projection below.
  v_forecast := private.eva_financial_project(v_scenario_id,'{}'::jsonb,true);
  if coalesce(v_forecast->>'status','') <> 'OK' then
    return jsonb_build_object(
      'status','MODEL_NOT_READY',
      'forecast',v_forecast,
      'externalMoneyEffects',false
    );
  end if;

  v_result := private.eva_financial_projected_statements(v_scenario_id,true,v_actor);

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    v_empresa_id,
    v_actor,
    'financial_statements.projected',
    'financial_scenario',
    v_scenario_id,
    'Projected management statements generated from persisted deterministic forecast without posting',
    jsonb_build_object('status',v_result->>'status','externalMoneyEffects',false)
  );

  return v_result;
end;
$$;

revoke all on function public.eva_financial_generate_projected_statements(uuid,text) from public, anon;
grant execute on function public.eva_financial_generate_projected_statements(uuid,text) to authenticated;

commit;
