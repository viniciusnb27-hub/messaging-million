-- Action Center + Universal Search for the EVA Business Operating System.
-- Search is company-scoped and limited to governed EVA OS authorities.
begin;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('work.action-item.upsert','WORK','ACTION_ITEM','CUSTOM','org.read','MEDIUM',false,false),
  ('work.action-item.transition','WORK','ACTION_ITEM','CUSTOM','org.read','MEDIUM',false,false)
on conflict(command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=false,active=true;

create or replace function public.eva_action_item_upsert(
  p_empresa_id uuid,
  p_title text,
  p_priority text default 'NORMAL',
  p_status text default 'OPEN',
  p_due_at timestamptz default null,
  p_owner_user_id uuid default null,
  p_source_domain text default 'WORK',
  p_source_type text default 'MANUAL',
  p_source_id uuid default null,
  p_metadata jsonb default '{}'::jsonb,
  p_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_id uuid:=coalesce(p_id,gen_random_uuid());
  v_row public.eva_action_items;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'org.read',v_user) then
    raise exception 'Action Center access denied' using errcode='42501';
  end if;
  if p_priority not in ('LOW','NORMAL','HIGH','CRITICAL') then raise exception 'Invalid action priority' using errcode='22023'; end if;
  if p_status not in ('OPEN','IN_PROGRESS','BLOCKED','DONE','DISMISSED') then raise exception 'Invalid action status' using errcode='22023'; end if;
  if nullif(trim(coalesce(p_title,'')),'') is null then raise exception 'Action title required' using errcode='22023'; end if;
  if p_owner_user_id is not null and p_owner_user_id<>v_user and not private.eva_has_capability(p_empresa_id,'org.manage',v_user) then
    raise exception 'Assigning another owner requires org.manage' using errcode='42501';
  end if;

  insert into public.eva_action_items(
    id,empresa_id,title,priority,status,due_at,owner_user_id,source_domain,source_type,source_id,metadata,created_by
  ) values(
    v_id,p_empresa_id,trim(p_title),p_priority,p_status,p_due_at,p_owner_user_id,p_source_domain,p_source_type,p_source_id,
    coalesce(p_metadata,'{}'::jsonb),v_user
  )
  on conflict(id) do update set
    title=excluded.title,priority=excluded.priority,status=excluded.status,due_at=excluded.due_at,
    owner_user_id=excluded.owner_user_id,metadata=excluded.metadata,updated_at=now()
  where public.eva_action_items.empresa_id=p_empresa_id
  returning * into v_row;
  if v_row.id is null then raise exception 'Cross-company action mutation denied' using errcode='42501'; end if;

  insert into public.eva_event_ledger(
    empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values(
    p_empresa_id,'work.action_item',v_row.id,'work.action_item.updated','USER_REQUEST',
    jsonb_build_object('priority',v_row.priority,'status',v_row.status,'ownerUserId',v_row.owner_user_id,'externalEffects',false),v_user
  );
  return jsonb_build_object('action',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_action_item_transition(
  p_action_id uuid,p_status text,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_row public.eva_action_items;
begin
  if p_status not in ('OPEN','IN_PROGRESS','BLOCKED','DONE','DISMISSED') then raise exception 'Invalid action status' using errcode='22023'; end if;
  select * into v_row from public.eva_action_items where id=p_action_id for update;
  if not found then raise exception 'Action not found' using errcode='22023'; end if;
  if v_user is null or not private.eva_has_capability(v_row.empresa_id,'org.read',v_user) then raise exception 'Action transition denied' using errcode='42501'; end if;
  if v_row.owner_user_id is not null and v_row.owner_user_id<>v_user and not private.eva_has_capability(v_row.empresa_id,'org.manage',v_user) then
    raise exception 'Only owner or org manager can transition action' using errcode='42501';
  end if;
  update public.eva_action_items set status=p_status,updated_at=now() where id=p_action_id returning * into v_row;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(v_row.empresa_id,'work.action_item',v_row.id,'work.action_item.transitioned','USER_REQUEST',
    jsonb_build_object('status',p_status,'reason',left(coalesce(p_reason,''),500),'externalEffects',false),v_user);
  return jsonb_build_object('action',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_universal_search(
  p_empresa_id uuid,p_query text,p_limit integer default 20
) returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_q text:=lower(trim(coalesce(p_query,'')));
  v_results jsonb;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id,v_user) then
    raise exception 'Search company access denied' using errcode='42501';
  end if;
  if length(v_q)<2 then return jsonb_build_object('query',v_q,'results','[]'::jsonb,'externalEffects',false); end if;

  with candidates as (
    select
      'OPERATING_RECORD'::text kind,
      r.id,
      r.title label,
      concat(r.domain,' · ',r.record_type,' · ',r.status) hint,
      case
        when r.domain='FINANCE' then '/financeiro'
        when r.domain='CRM' then '/crm'
        when r.domain='STRATEGY' then '/gestao/estrategia'
        when r.domain in ('PEOPLE','HR') then '/pessoas'
        when r.domain='OPERATIONS' then '/operacao'
        when r.domain='GOVERNANCE' or r.domain='SECURITY' then '/governanca'
        when r.domain='INTEGRATIONS' then '/integracoes'
        when r.domain='AUTOMATION' then '/agentes/workflows'
        else '/trabalho'
      end href,
      r.updated_at observed_at,
      1 rank_weight
    from public.eva_operational_records r
    where r.empresa_id=p_empresa_id
      and (lower(r.title) like '%'||v_q||'%' or lower(r.record_type) like '%'||v_q||'%' or lower(r.status) like '%'||v_q||'%')
    union all
    select 'ACTION_ITEM',a.id,a.title,concat(a.priority,' · ',a.status),'/trabalho',a.updated_at,2
    from public.eva_action_items a
    where a.empresa_id=p_empresa_id and lower(a.title) like '%'||v_q||'%'
    union all
    select 'AGENT_VERSION',v.id,v.name,concat(v.agent_key,' · v',v.version,' · ',v.lifecycle_status),'/agentes/factory',v.updated_at,2
    from public.eva_agent_versions v
    where v.empresa_id=p_empresa_id and (lower(v.name) like '%'||v_q||'%' or lower(v.agent_key) like '%'||v_q||'%')
    union all
    select 'WORKFLOW',w.id,w.name,concat(w.workflow_key,' · ',w.status),'/agentes/workflows',w.updated_at,2
    from public.eva_workflows w
    where w.empresa_id=p_empresa_id and (lower(w.name) like '%'||v_q||'%' or lower(w.workflow_key) like '%'||v_q||'%')
  ), limited as (
    select * from candidates
    order by rank_weight desc,observed_at desc
    limit least(greatest(p_limit,1),50)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'kind',kind,'id',id,'label',label,'hint',hint,'href',href,'observedAt',observed_at
  )),'[]'::jsonb) into v_results from limited;

  return jsonb_build_object('query',v_q,'results',v_results,'externalEffects',false,'generatedAt',now());
end;
$$;

revoke all on function public.eva_action_item_upsert(uuid,text,text,text,timestamptz,uuid,text,text,uuid,jsonb,uuid) from public,anon;
grant execute on function public.eva_action_item_upsert(uuid,text,text,text,timestamptz,uuid,text,text,uuid,jsonb,uuid) to authenticated;
revoke all on function public.eva_action_item_transition(uuid,text,text) from public,anon;
grant execute on function public.eva_action_item_transition(uuid,text,text) to authenticated;
revoke all on function public.eva_universal_search(uuid,text,integer) from public,anon;
grant execute on function public.eva_universal_search(uuid,text,integer) to authenticated;

commit;
