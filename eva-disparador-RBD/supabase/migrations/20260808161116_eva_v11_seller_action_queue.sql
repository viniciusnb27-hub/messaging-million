begin;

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

revoke all on function public.eva_seller_action_queue(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.eva_seller_action_queue(uuid, integer)
  to authenticated;

commit;
