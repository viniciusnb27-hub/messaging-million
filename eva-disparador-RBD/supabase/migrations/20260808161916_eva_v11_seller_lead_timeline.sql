begin;

create or replace function public.eva_seller_lead_timeline(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_limit integer default 30
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_limit integer := least(greatest(coalesce(p_limit, 30), 1), 100);
  v_contact_name text;
  v_items jsonb := '[]'::jsonb;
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

  select lead.contact_name
    into v_contact_name
  from public.crm_leads lead
  where lead.id = p_lead_id
    and lead.empresa_id = p_empresa_id
    and lead.assigned_seller_id = v_user;

  if not found then
    raise exception 'Lead nao encontrado ou fora da sua carteira' using errcode = '42501';
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', event.id,
        'source', event.source,
        'action', event.action,
        'metadata', event.metadata,
        'actorUserId', event.actor_user_id,
        'createdAt', event.created_at
      )
      order by event.created_at desc, event.id desc
    ),
    '[]'::jsonb
  )
  into v_items
  from (
    select audit.*
    from public.crm_lead_audit_events audit
    where audit.empresa_id = p_empresa_id
      and audit.lead_id = p_lead_id
    order by audit.created_at desc, audit.id desc
    limit v_limit
  ) event;

  return jsonb_build_object(
    'leadId', p_lead_id,
    'contactName', v_contact_name,
    'items', v_items,
    'generatedAt', now()
  );
end;
$$;

revoke all on function public.eva_seller_lead_timeline(uuid, uuid, integer)
  from public, anon, authenticated;
grant execute on function public.eva_seller_lead_timeline(uuid, uuid, integer)
  to authenticated;

commit;
