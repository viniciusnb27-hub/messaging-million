-- Governed JSON read models keep browser clients decoupled from raw schema evolution.
begin;

create or replace function public.eva_product_by_code(p_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_product public.eva_products;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_product from public.eva_products where code=upper(trim(p_code)) and status<>'retired';
  if not found then return null; end if;
  return to_jsonb(v_product);
end;
$$;

create or replace function public.eva_agent_factory_snapshot(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_versions jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'orchestration.read',v_user) then
    raise exception 'Agent Factory access denied' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(v) order by v.agent_key,v.version desc),'[]'::jsonb) into v_versions
  from public.eva_agent_versions v where v.empresa_id=p_empresa_id;
  return jsonb_build_object('agentVersions',v_versions,'externalEffects',false,'generatedAt',now());
end;
$$;

create or replace function public.eva_workflow_studio_snapshot(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_workflows jsonb; v_versions jsonb; v_runs jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'orchestration.read',v_user) then
    raise exception 'Workflow Studio access denied' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(w) order by w.updated_at desc),'[]'::jsonb) into v_workflows
    from public.eva_workflows w where w.empresa_id=p_empresa_id;
  select coalesce(jsonb_agg(to_jsonb(v) order by v.created_at desc),'[]'::jsonb) into v_versions
    from public.eva_workflow_versions v join public.eva_workflows w on w.id=v.workflow_id
    where w.empresa_id=p_empresa_id;
  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc),'[]'::jsonb) into v_runs
    from (select * from public.eva_workflow_runs where empresa_id=p_empresa_id order by created_at desc limit 100) r;
  return jsonb_build_object('workflows',v_workflows,'versions',v_versions,'runs',v_runs,'externalEffects',false,'generatedAt',now());
end;
$$;

create or replace function public.eva_mcp_control_snapshot(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_policies jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'integrations.read',v_user) then
    raise exception 'MCP Control Plane access denied' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(p) order by p.server_key,p.tool_name),'[]'::jsonb) into v_policies
    from public.eva_mcp_tool_policies p where p.empresa_id=p_empresa_id;
  return jsonb_build_object('policies',v_policies,'externalEffects',false,'generatedAt',now());
end;
$$;

create or replace function public.eva_clinic_admin_snapshot(p_empresa_id uuid,p_product_code text default 'MOBIMEDICAL')
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_product public.eva_products;
  v_config jsonb;
  v_requests jsonb;
  v_relationships jsonb;
  v_entitlements jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'org.manage',v_user) then
    raise exception 'Clinic admin access denied' using errcode='42501';
  end if;
  select * into v_product from public.eva_products where code=upper(trim(p_product_code)) and status<>'retired';
  if not found then raise exception 'Clinic product not found' using errcode='22023'; end if;
  select to_jsonb(c) into v_config from public.eva_clinic_product_config c
    where c.empresa_id=p_empresa_id and c.product_id=v_product.id and c.provider_key='MOBIMEDICAL';
  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc),'[]'::jsonb) into v_requests
    from (select * from public.eva_clinic_appointment_requests where empresa_id=p_empresa_id and product_id=v_product.id order by created_at desc limit 100) r;
  select coalesce(jsonb_agg(to_jsonb(r) order by r.updated_at desc),'[]'::jsonb) into v_relationships
    from (select * from public.eva_client_relationships where empresa_id=p_empresa_id and product_id=v_product.id order by updated_at desc limit 100) r;
  select coalesce(jsonb_agg(to_jsonb(e) order by e.updated_at desc),'[]'::jsonb) into v_entitlements
    from (select * from public.eva_clinic_entitlements where empresa_id=p_empresa_id and product_id=v_product.id order by updated_at desc limit 100) e;
  return jsonb_build_object(
    'product',to_jsonb(v_product),'productId',v_product.id,'config',v_config,
    'requests',v_requests,'relationships',v_relationships,'entitlements',v_entitlements,
    'externalEffects',false,'generatedAt',now()
  );
end;
$$;

revoke all on function public.eva_product_by_code(text) from public,anon;
grant execute on function public.eva_product_by_code(text) to authenticated;
revoke all on function public.eva_agent_factory_snapshot(uuid) from public,anon;
grant execute on function public.eva_agent_factory_snapshot(uuid) to authenticated;
revoke all on function public.eva_workflow_studio_snapshot(uuid) from public,anon;
grant execute on function public.eva_workflow_studio_snapshot(uuid) to authenticated;
revoke all on function public.eva_mcp_control_snapshot(uuid) from public,anon;
grant execute on function public.eva_mcp_control_snapshot(uuid) to authenticated;
revoke all on function public.eva_clinic_admin_snapshot(uuid,text) from public,anon;
grant execute on function public.eva_clinic_admin_snapshot(uuid,text) to authenticated;

commit;
