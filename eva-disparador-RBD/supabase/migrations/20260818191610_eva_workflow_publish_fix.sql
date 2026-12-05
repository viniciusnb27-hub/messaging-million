-- Correct the Workflow Studio publish function without mutating historical migration content.
begin;

create or replace function public.eva_workflow_version_publish(
  p_version_id uuid,p_target_status text,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_row public.eva_workflow_versions;
  v_workflow public.eva_workflows;
begin
  select * into v_row from public.eva_workflow_versions where id=p_version_id for update;
  if not found then raise exception 'Workflow version not found' using errcode='22023'; end if;
  select * into v_workflow from public.eva_workflows where id=v_row.workflow_id;
  if not found then raise exception 'Workflow not found' using errcode='22023'; end if;

  if v_user is null or not private.eva_has_capability(v_workflow.empresa_id,'orchestration.read',v_user) then
    raise exception 'Workflow Studio access denied' using errcode='42501';
  end if;
  if p_target_status not in ('TESTED','APPROVED','SHADOW','CANARY','ACTIVE','RETIRED') then
    raise exception 'Invalid target status' using errcode='22023';
  end if;
  if p_target_status in ('APPROVED','CANARY','ACTIVE','RETIRED')
     and not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level approval required' using errcode='42501';
  end if;

  update public.eva_workflow_versions set
    lifecycle_status=p_target_status,
    immutable=case when p_target_status in ('APPROVED','SHADOW','CANARY','ACTIVE','RETIRED') then true else immutable end,
    approved_by=case when p_target_status in ('APPROVED','CANARY','ACTIVE') then v_user else approved_by end,
    approved_at=case when p_target_status in ('APPROVED','CANARY','ACTIVE') then now() else approved_at end
  where id=p_version_id returning * into v_row;

  if p_target_status='ACTIVE' then
    update public.eva_workflows set current_version_id=p_version_id,updated_at=now() where id=v_workflow.id;
  end if;

  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    v_workflow.empresa_id,v_workflow.product_id,'automation.workflow_version',v_row.id,
    'automation.workflow_version.transitioned','CLEVEL_DECISION',
    jsonb_build_object('to',p_target_status,'reason',left(coalesce(p_reason,''),500),'externalEffects',false),v_user
  );

  return jsonb_build_object('version',to_jsonb(v_row),'externalEffects',false);
end;
$$;

revoke all on function public.eva_workflow_version_publish(uuid,text,text) from public,anon;
grant execute on function public.eva_workflow_version_publish(uuid,text,text) to authenticated;

commit;
