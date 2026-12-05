-- Trem 47 / F12: correções da revisão (aditiva, create or replace sobre 20261031237000).
--  1. Respostas rápidas: equipe vazia (empresa toda) e edição de modelo da Diretoria só pela Diretoria.
--  2. Histórico "quem fez o quê": só vendedores com vínculo ATIVO e só leads da fila da própria equipe.
--  3. Agenda: o nome do cliente some quando o lead foi passado para outro vendedor.
--  4. Escopo: supervisor promovido pela F8 (papel supervisor com vínculo ativo) gerencia a equipe da unidade
--     (só quando a tabela da F8 existe).
-- SECURITY DEFINER (justificativa): igual à 20261031237000; autoriza por dentro, search_path vazio,
-- EXECUTE só para authenticated.
begin;

create or replace function private.eva_seller_tools_scope(p_empresa_id uuid)
returns table(actor uuid, is_owner boolean, managed_teams uuid[], member_teams uuid[])
language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid; v_managed uuid[]; v_member uuid[]; v_f8 uuid[] := '{}'::uuid[];
begin
  v_actor := private.eva_resolve_profile_user_id(auth.uid());
  if auth.uid() is null or v_actor is null or p_empresa_id is null
     or not coalesce(private.eva_profile_is_active(v_actor), false)
     or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'ferramentas_vendedor_sem_acesso' using errcode = '42501';
  end if;
  if to_regclass('private.eva_franquia_membros') is not null then
    execute 'select coalesce(array_agg(u.source_commercial_team_id), ''{}''::uuid[])
      from private.eva_franquia_membros fm
      join private.eva_business_units u on u.id = fm.business_unit_id and u.active
        and u.source_commercial_team_id is not null
      join public.commercial_team_members m on m.team_id = u.source_commercial_team_id
        and m.seller_user_id = fm.user_id and m.active
     where fm.empresa_id = $1 and fm.user_id = $2 and fm.papel = ''supervisor'''
      into v_f8 using p_empresa_id, v_actor;
  end if;
  select coalesce(array_agg(distinct x.t), '{}'::uuid[]) into v_managed from (
    select unnest(private.eva_supervised_team_ids(p_empresa_id, v_actor)) as t
    union
    select u.source_commercial_team_id from private.eva_business_units u
     where u.empresa_id = p_empresa_id and u.active and u.franchise_owner_user_id = v_actor
       and u.source_commercial_team_id is not null
    union
    select unnest(v_f8)
  ) x;
  select coalesce(array_agg(distinct y.t), '{}'::uuid[]) into v_member from (
    select unnest(v_managed) as t
    union
    select m.team_id from public.commercial_team_members m
      join public.commercial_teams ct on ct.id = m.team_id and ct.empresa_id = p_empresa_id and ct.active
     where m.seller_user_id = v_actor and m.active
  ) y;
  return query select v_actor, coalesce(private.eva_is_c_level_owner(v_actor), false), v_managed, v_member;
end; $$;

create or replace function public.eva_seller_quick_reply_save(
  p_empresa_id uuid, p_id uuid, p_team_id uuid, p_title text, p_body text, p_active boolean default true
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s record; v_old private.eva_seller_quick_replies; v_id uuid;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.vendedor_respostas_rapidas') then
    raise exception 'respostas_rapidas_desligadas' using errcode = '42501';
  end if;
  select * into s from private.eva_seller_tools_scope(p_empresa_id);
  if p_title is null or btrim(p_title) = '' or char_length(btrim(p_title)) > 80
     or p_body is null or btrim(p_body) = '' or char_length(btrim(p_body)) > 2000 then
    raise exception 'resposta_rapida_invalida' using errcode = '22023';
  end if;
  if p_id is not null then
    select * into v_old from private.eva_seller_quick_replies where id = p_id and empresa_id = p_empresa_id;
    if not found then raise exception 'resposta_rapida_nao_encontrada' using errcode = '22023'; end if;
    -- modelo da empresa toda (equipe vazia) é só da Diretoria
    if not s.is_owner and (v_old.team_id is null or not (v_old.team_id = any(s.managed_teams))) then
      raise exception 'resposta_rapida_sem_permissao' using errcode = '42501';
    end if;
  end if;
  if not s.is_owner and (p_team_id is null or not (p_team_id = any(s.managed_teams))) then
    raise exception 'resposta_rapida_sem_permissao' using errcode = '42501';
  end if;
  if p_team_id is not null and not exists (select 1 from public.commercial_teams t
      where t.id = p_team_id and t.empresa_id = p_empresa_id) then
    raise exception 'resposta_rapida_equipe_invalida' using errcode = '22023';
  end if;
  if p_id is null then
    insert into private.eva_seller_quick_replies(empresa_id, team_id, title, body, active, created_by, updated_by)
    values (p_empresa_id, p_team_id, btrim(p_title), btrim(p_body), coalesce(p_active, true), s.actor, s.actor)
    returning id into v_id;
  else
    update private.eva_seller_quick_replies
       set team_id = p_team_id, title = btrim(p_title), body = btrim(p_body),
           active = coalesce(p_active, true), updated_by = s.actor, updated_at = now()
     where id = p_id returning id into v_id;
  end if;
  return jsonb_build_object('id', v_id, 'externalEffects', false);
end; $$;

create or replace function public.eva_seller_agenda_list(p_empresa_id uuid, p_include_closed boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s record; v_rows jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.vendedor_agenda') then
    return jsonb_build_object('enabled', false, 'items', '[]'::jsonb, 'reminderDueCount', 0, 'externalEffects', false);
  end if;
  select * into s from private.eva_seller_tools_scope(p_empresa_id);
  if not coalesce(private.eva_has_capability(p_empresa_id, 'sales.workspace.read', s.actor), false) then
    raise exception 'agenda_sem_acesso' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'leadId', a.lead_id,
    'contactName', case when l.assigned_seller_id = s.actor then l.contact_name end,
    'reassigned', l.assigned_seller_id is distinct from s.actor,
    'dueAt', a.due_at, 'remindBeforeMinutes', a.remind_before_minutes, 'note', a.note, 'status', a.status,
    'overdue', a.status = 'open' and a.due_at < now(),
    'reminderDue', a.status = 'open' and now() >= a.due_at - make_interval(mins => a.remind_before_minutes))
    order by a.due_at, a.id), '[]'::jsonb) into v_rows
    from private.eva_seller_agenda a
    join public.crm_leads l on l.id = a.lead_id and l.empresa_id = p_empresa_id
   where a.empresa_id = p_empresa_id and a.seller_user_id = s.actor
     and (a.status = 'open' or p_include_closed);
  return jsonb_build_object('enabled', true, 'items', v_rows,
    'reminderDueCount', (select count(*) from jsonb_array_elements(v_rows) i where (i->>'reminderDue')::boolean),
    'externalEffects', false);
end; $$;

create or replace function public.eva_lead_action_history(
  p_empresa_id uuid, p_seller_user_id uuid default null, p_limit integer default 50, p_before timestamptz default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s record; v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 100); v_rows jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.diretoria_historico_acoes') then
    return jsonb_build_object('enabled', false, 'items', '[]'::jsonb, 'externalEffects', false);
  end if;
  select * into s from private.eva_seller_tools_scope(p_empresa_id);
  if not (s.is_owner or cardinality(s.managed_teams) > 0) then
    raise exception 'historico_sem_acesso' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'createdAt', e.created_at, 'source', e.source,
    'action', e.action, 'actorUserId', e.actor_user_id, 'actorName', pr.name,
    'actorKind', case when e.actor_user_id is null then 'eva' else 'vendedor' end,
    'leadId', e.lead_id, 'contactName', l.contact_name, 'sellerUserId', l.assigned_seller_id)
    order by e.created_at desc, e.id desc), '[]'::jsonb) into v_rows
  from (
    select ev.* from public.crm_lead_audit_events ev
      join public.crm_leads lead on lead.id = ev.lead_id and lead.empresa_id = p_empresa_id
     where ev.empresa_id = p_empresa_id
       and (p_before is null or ev.created_at < p_before)
       and (p_seller_user_id is null or lead.assigned_seller_id = p_seller_user_id)
       and (s.is_owner or (
              -- vínculo ATIVO na equipe gerenciada e lead da fila dessa equipe
              lead.assigned_seller_id in (select m.seller_user_id from public.commercial_team_members m
                 where m.team_id = any(s.managed_teams) and m.active)
              and coalesce(lead.claimed_from_queue_id, lead.lead_queue_id) in (
                 select q.id from public.crm_lead_intake_queues q
                  where q.empresa_id = p_empresa_id and q.commercial_team_id = any(s.managed_teams))))
     order by ev.created_at desc, ev.id desc limit v_limit
  ) e
  join public.crm_leads l on l.id = e.lead_id
  left join public.profiles pr on pr.id = e.actor_user_id;
  return jsonb_build_object('enabled', true, 'items', v_rows, 'externalEffects', false);
end; $$;

revoke all on function private.eva_seller_tools_scope(uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_seller_quick_reply_save(uuid, uuid, uuid, text, text, boolean) from public, anon, service_role;
revoke all on function public.eva_seller_agenda_list(uuid, boolean) from public, anon, service_role;
revoke all on function public.eva_lead_action_history(uuid, uuid, integer, timestamptz) from public, anon, service_role;
grant execute on function public.eva_seller_quick_reply_save(uuid, uuid, uuid, text, text, boolean) to authenticated;
grant execute on function public.eva_seller_agenda_list(uuid, boolean) to authenticated;
grant execute on function public.eva_lead_action_history(uuid, uuid, integer, timestamptz) to authenticated;

notify pgrst, 'reload schema';
commit;
