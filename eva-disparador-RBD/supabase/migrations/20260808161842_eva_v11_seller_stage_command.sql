begin;

update private.eva_capability_templates
set capabilities = case
      when 'sales.pipeline.manage' = any(capabilities) then capabilities
      else array_append(capabilities, 'sales.pipeline.manage')
    end,
    updated_at = now()
where template_key = 'seller';

create or replace function private.eva_effective_capabilities(p_empresa_id uuid, p_user_id uuid)
returns text[]
language sql
security definer
set search_path = pg_catalog, public, private
as $$
with role_caps(capability) as (
  select 'sales.workspace.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller'))
  union all select 'sales.claim' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'sales.followup.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'sales.proposal.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='seller')
  union all select 'sales.pipeline.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='seller')
  union all select 'goals.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller','franchise_manager','c_level'))
  union all select 'franchise.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.finance.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.bi.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'executive.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'org.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'finance.management.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'finance.dre.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'bi.executive.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
), template_caps(capability) as (
  select unnest(t.capabilities)
  from private.eva_org_positions p
  join private.eva_capability_templates t on t.template_key=p.capability_template_key and t.active
  where p.empresa_id=p_empresa_id and p.user_id=p_user_id and p.active
    and p.active_from <= current_date and (p.active_until is null or p.active_until >= current_date)
), grants as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='grant'
), denies as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='deny'
), all_caps as (
  select capability from role_caps
  union select capability from template_caps
  union select capability from grants
)
select coalesce(
  array_agg(distinct capability order by capability)
    filter (where capability not in (select capability from denies)),
  '{}'::text[]
)
from all_caps;
$$;

create or replace function public.eva_seller_stage_options(
  p_empresa_id uuid,
  p_lead_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_pipeline_id uuid;
  v_current_stage_id uuid;
  v_stages jsonb := '[]'::jsonb;
begin
  if v_user is null then
    raise exception 'Sessao obrigatoria' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.crm_empresas empresa on empresa.id = member.empresa_id
    where member.empresa_id = p_empresa_id
      and member.user_id = v_user
      and member.active
      and empresa.active
  ) then
    raise exception 'Operacao nao autorizada' using errcode = '42501';
  end if;

  if not private.eva_has_capability(p_empresa_id, v_user, 'sales.workspace.read') then
    raise exception 'Sem acesso seller' using errcode = '42501';
  end if;

  select lead.pipeline_id, lead.stage_id
    into v_pipeline_id, v_current_stage_id
  from public.crm_leads lead
  where lead.id = p_lead_id
    and lead.empresa_id = p_empresa_id
    and lead.assigned_seller_id = v_user
    and lead.lifecycle_status = 'active';

  if not found then
    raise exception 'Lead nao encontrado ou fora da sua carteira ativa' using errcode = '42501';
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', stage.id,
        'name', stage.name,
        'color', stage.color,
        'position', stage.position
      ) order by stage.position, stage.id
    ),
    '[]'::jsonb
  )
  into v_stages
  from public.pipeline_stages stage
  where stage.empresa_id = p_empresa_id
    and stage.pipeline_id = v_pipeline_id;

  return jsonb_build_object(
    'pipelineId', v_pipeline_id,
    'currentStageId', v_current_stage_id,
    'stages', v_stages
  );
end;
$$;

revoke all on function public.eva_seller_stage_options(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_seller_stage_options(uuid, uuid)
  to authenticated;

create or replace function public.eva_seller_set_stage(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_stage_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_pipeline_id uuid;
  v_old_stage_id uuid;
  v_old_stage_name text;
  v_new_stage_name text;
  v_contact_name text;
  v_updated_at timestamptz;
begin
  if v_user is null then
    raise exception 'Sessao obrigatoria' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.crm_empresas empresa on empresa.id = member.empresa_id
    where member.empresa_id = p_empresa_id
      and member.user_id = v_user
      and member.active
      and empresa.active
  ) then
    raise exception 'Operacao nao autorizada' using errcode = '42501';
  end if;

  if not private.eva_has_capability(p_empresa_id, v_user, 'sales.pipeline.manage') then
    raise exception 'Sem permissao para mover oportunidade' using errcode = '42501';
  end if;

  select lead.pipeline_id, lead.stage_id, current_stage.name, lead.contact_name
    into v_pipeline_id, v_old_stage_id, v_old_stage_name, v_contact_name
  from public.crm_leads lead
  left join public.pipeline_stages current_stage
    on current_stage.id = lead.stage_id
   and current_stage.pipeline_id = lead.pipeline_id
   and current_stage.empresa_id = lead.empresa_id
  where lead.id = p_lead_id
    and lead.empresa_id = p_empresa_id
    and lead.assigned_seller_id = v_user
    and lead.lifecycle_status = 'active'
  for update of lead;

  if not found then
    raise exception 'Lead nao encontrado ou fora da sua carteira ativa' using errcode = '42501';
  end if;

  select stage.name
    into v_new_stage_name
  from public.pipeline_stages stage
  where stage.id = p_stage_id
    and stage.empresa_id = p_empresa_id
    and stage.pipeline_id = v_pipeline_id;

  if not found then
    raise exception 'Etapa nao pertence ao pipeline da oportunidade' using errcode = '22023';
  end if;

  if v_old_stage_id = p_stage_id then
    select lead.updated_at into v_updated_at
    from public.crm_leads lead
    where lead.id = p_lead_id;

    return jsonb_build_object(
      'leadId', p_lead_id,
      'contactName', v_contact_name,
      'previousStageId', v_old_stage_id,
      'previousStageName', v_old_stage_name,
      'stageId', v_old_stage_id,
      'stageName', v_old_stage_name,
      'changed', false,
      'updatedAt', v_updated_at
    );
  end if;

  update public.crm_leads
  set stage_id = p_stage_id,
      updated_at = now()
  where id = p_lead_id
  returning updated_at into v_updated_at;

  return jsonb_build_object(
    'leadId', p_lead_id,
    'contactName', v_contact_name,
    'previousStageId', v_old_stage_id,
    'previousStageName', v_old_stage_name,
    'stageId', p_stage_id,
    'stageName', v_new_stage_name,
    'changed', true,
    'updatedAt', v_updated_at
  );
end;
$$;

revoke all on function public.eva_seller_set_stage(uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_seller_set_stage(uuid, uuid, uuid)
  to authenticated;

commit;
