-- G4 / VEN-04 e GES-11: lead qualificado (lifecycle_status 'qualified', por
-- exemplo na etapa "Proposta enviada") sumia do Meu Dia do vendedor e das
-- "Oportunidades abertas". Os read models e comandos do vendedor de 08/08
-- tratavam "aberto" como só 'active'; o restante do CRM (20260820081000,
-- 20261019130200, 20261023100300) já usa ('active','qualified').
--
-- Recria, com o mesmo corpo, owner, ACL, SECURITY DEFINER e search_path:
--   * eva_seller_workspace_summary (contagem e valor do funil do Meu Dia);
--   * eva_seller_action_queue (a fila do Meu Dia);
--   * eva_seller_set_opportunity_value, eva_seller_stage_options e
--     eva_seller_set_stage (o vendedor continua trabalhando o lead qualificado).
-- Só troca lifecycle_status = 'active' por lifecycle_status in ('active','qualified').
-- Nenhuma policy, GRANT, flag ou efeito externo muda.
begin;

create or replace function public.eva_seller_workspace_summary(p_empresa_id uuid)
returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare
  v_user uuid := auth.uid(); v_open integer; v_overdue integer; v_pipeline numeric; v_target bigint; v_actual bigint; v_earned bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_has_capability(p_empresa_id,v_user,'sales.workspace.read') then raise exception 'Sem acesso seller' using errcode='42501'; end if;
  select count(*)::int,
         count(*) filter(where next_action_at is not null and next_action_at < now())::int,
         coalesce(sum(value),0)
    into v_open,v_overdue,v_pipeline
  from public.crm_leads where empresa_id=p_empresa_id and assigned_seller_id=v_user and lifecycle_status in ('active','qualified');
  select coalesce(sum(target_cents * ramp_percent / 100.0)::bigint,0) into v_target
  from private.eva_sales_quotas
  where empresa_id=p_empresa_id and owner_type='seller' and owner_id=v_user and period_month=date_trunc('month',current_date)::date;
  select coalesce(sum(production_cents),0),coalesce(sum(entitlement_cents),0) into v_actual,v_earned
  from private.eva_sales_commission_entitlements
  where empresa_id=p_empresa_id and seller_user_id=v_user and period_month=date_trunc('month',current_date)::date;
  return jsonb_build_object(
    'quota',jsonb_build_object('targetCents',v_target,'actualCents',v_actual,'attainmentPercent',case when v_target>0 then round(v_actual*100.0/v_target,2) else 0 end),
    'queue',jsonb_build_object('assignedOpen',v_open,'overdue',v_overdue),
    'pipeline',jsonb_build_object('openValue',v_pipeline),
    'earnings',jsonb_build_object('entitlementCents',v_earned)
  );
end;
$$;

create or replace function public.eva_seller_action_queue(
  p_empresa_id uuid,
  p_limit integer default 20
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_limit integer := least(greatest(coalesce(p_limit, 20), 1), 50);
  v_items jsonb := '[]'::jsonb;
  v_assigned_open integer := 0;
  v_overdue integer := 0;
  v_scheduled integer := 0;
  v_unscheduled integer := 0;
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

  select
    count(*)::integer,
    count(*) filter (where lead.next_action_at is not null and lead.next_action_at < now())::integer,
    count(*) filter (where lead.next_action_at is not null)::integer,
    count(*) filter (where lead.next_action_at is null)::integer
  into v_assigned_open, v_overdue, v_scheduled, v_unscheduled
  from public.crm_leads lead
  where lead.empresa_id = p_empresa_id
    and lead.assigned_seller_id = v_user
    and lead.lifecycle_status in ('active','qualified');

  select coalesce(jsonb_agg(item.payload order by item.priority, item.action_at, item.updated_at desc), '[]'::jsonb)
  into v_items
  from (
    select
      case
        when lead.next_action_at is not null and lead.next_action_at < now() then 0
        when lead.next_action_at is not null then 1
        else 2
      end as priority,
      coalesce(lead.next_action_at, 'infinity'::timestamptz) as action_at,
      lead.updated_at,
      jsonb_build_object(
        'leadId', lead.id,
        'contactName', lead.contact_name,
        'contactNumber', lead.contact_number,
        'primaryEmail', lead.primary_email,
        'conversationId', lead.conversation_id,
        'lifecycleStatus', lead.lifecycle_status,
        'value', lead.value,
        'stage', jsonb_build_object(
          'id', stage.id,
          'name', stage.name,
          'color', stage.color
        ),
        'nextActionAt', lead.next_action_at,
        'overdue', lead.next_action_at is not null and lead.next_action_at < now(),
        'updatedAt', lead.updated_at
      ) as payload
    from public.crm_leads lead
    left join public.pipeline_stages stage
      on stage.id = lead.stage_id
     and stage.empresa_id = lead.empresa_id
    where lead.empresa_id = p_empresa_id
      and lead.assigned_seller_id = v_user
      and lead.lifecycle_status in ('active','qualified')
    order by priority, action_at, lead.updated_at desc, lead.id
    limit v_limit
  ) item;

  return jsonb_build_object(
    'counts', jsonb_build_object(
      'assignedOpen', v_assigned_open,
      'overdue', v_overdue,
      'scheduled', v_scheduled,
      'unscheduled', v_unscheduled
    ),
    'items', v_items,
    'generatedAt', now()
  );
end;
$$;

create or replace function public.eva_seller_set_opportunity_value(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_value numeric
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_old_value numeric;
  v_new_value numeric;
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

  if not private.eva_has_capability(p_empresa_id, v_user, 'sales.proposal.manage') then
    raise exception 'Sem permissao para valor comercial' using errcode = '42501';
  end if;

  if p_value is not null and p_value::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'Valor comercial invalido' using errcode = '22023';
  end if;

  if p_value is not null and p_value < 0 then
    raise exception 'Valor comercial nao pode ser negativo' using errcode = '22023';
  end if;

  v_new_value := case when p_value is null then null else round(p_value, 2) end;

  select lead.value, lead.contact_name
    into v_old_value, v_contact_name
  from public.crm_leads lead
  where lead.id = p_lead_id
    and lead.empresa_id = p_empresa_id
    and lead.assigned_seller_id = v_user
    and lead.lifecycle_status in ('active','qualified')
  for update;

  if not found then
    raise exception 'Lead nao encontrado ou fora da sua carteira ativa' using errcode = '42501';
  end if;

  if v_old_value is not distinct from v_new_value then
    select lead.updated_at into v_updated_at
    from public.crm_leads lead
    where lead.id = p_lead_id;

    return jsonb_build_object(
      'leadId', p_lead_id,
      'contactName', v_contact_name,
      'previousValue', v_old_value,
      'value', v_old_value,
      'changed', false,
      'updatedAt', v_updated_at
    );
  end if;

  update public.crm_leads
  set value = v_new_value,
      updated_at = now()
  where id = p_lead_id
  returning value, updated_at into v_new_value, v_updated_at;

  return jsonb_build_object(
    'leadId', p_lead_id,
    'contactName', v_contact_name,
    'previousValue', v_old_value,
    'value', v_new_value,
    'changed', true,
    'updatedAt', v_updated_at
  );
end;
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
    and lead.lifecycle_status in ('active','qualified');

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
    and lead.lifecycle_status in ('active','qualified')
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
commit;
