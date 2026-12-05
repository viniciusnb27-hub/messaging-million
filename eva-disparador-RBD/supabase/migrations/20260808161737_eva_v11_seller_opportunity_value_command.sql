begin;

update private.eva_capability_templates
set capabilities = case
      when 'sales.proposal.manage' = any(capabilities) then capabilities
      else array_append(capabilities, 'sales.proposal.manage')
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
    and lead.lifecycle_status = 'active';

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
      and lead.lifecycle_status = 'active'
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
    and lead.lifecycle_status = 'active'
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

revoke all on function public.eva_seller_set_opportunity_value(uuid, uuid, numeric)
  from public, anon, authenticated;
grant execute on function public.eva_seller_set_opportunity_value(uuid, uuid, numeric)
  to authenticated;

commit;
