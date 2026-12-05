-- Trem 47 / F12: ferramentas do vendedor e da supervisão (itens 13, 16, 20 e 21 do escopo MVP).
--   13 respostas rápidas (modelos por empresa ou equipe/franquia, editáveis pelo supervisor)
--   16 agenda do vendedor (retornos marcados, lembrete só dentro do sistema)
--   20 ranking da equipe por meta (meta do vendedor ou meta padrão da franquia, R$ 5.000)
--   21 histórico "quem fez o quê" nos leads (vendedores e Eva), só leitura
-- Só aditiva. Tabelas novas ficam no schema private (RLS ligada, política negando acesso direto);
-- o acesso é só pelas funções abaixo. Nenhum envio externo: o lembrete da agenda é uma leitura.
--
-- Escopo (private.eva_seller_tools_scope): Diretoria (dono C-level) enxerga a empresa; supervisor
-- (equipes que supervisiona) e dona da franquia (unidade ativa) gerenciam a(s) própria(s) equipe(s);
-- vendedor enxerga só as equipes em que é membro ativo. Nunca outra franquia.
--
-- SECURITY DEFINER (justificativa): as tabelas e as leituras (contratos financeiros, auditoria do CRM)
-- ficam fora do alcance do papel authenticated. Cada função autoriza por dentro (membro ativo da
-- empresa + escopo acima), usa search_path vazio e só dá EXECUTE a authenticated.
begin;

-- dono: a Diretoria liga por empresa depois de validar a tela com a Juliana.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.vendedor_respostas_rapidas', false, '{}'::jsonb),
  -- dono: liga quando o vendedor puder usar a agenda de retornos.
  ('eva.vendedor_agenda', false, '{}'::jsonb),
  -- dono: liga quando a meta padrão da franquia estiver conferida.
  ('eva.equipe_ranking_meta', false, '{}'::jsonb),
  -- dono: liga quando a Diretoria e os supervisores forem usar o histórico.
  ('eva.diretoria_historico_acoes', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create table private.eva_seller_quick_replies (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  team_id uuid references public.commercial_teams(id) on delete restrict,
  title text not null check (char_length(btrim(title)) between 1 and 80),
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  active boolean not null default true,
  created_by uuid not null references auth.users(id),
  updated_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index eva_seller_quick_replies_scope_idx on private.eva_seller_quick_replies (empresa_id, team_id, active);
alter table private.eva_seller_quick_replies enable row level security;
revoke all on table private.eva_seller_quick_replies from public, anon, authenticated;
create policy eva_seller_quick_replies_sem_acesso_direto on private.eva_seller_quick_replies
  for all to authenticated using (false) with check (false);

create table private.eva_seller_agenda (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  seller_user_id uuid not null references auth.users(id),
  due_at timestamptz not null,
  remind_before_minutes integer not null default 15 check (remind_before_minutes between 0 and 10080),
  note text check (note is null or char_length(note) <= 500),
  status text not null default 'open' check (status in ('open', 'done', 'cancelled')),
  created_at timestamptz not null default now(),
  closed_at timestamptz
);
create index eva_seller_agenda_seller_idx on private.eva_seller_agenda (empresa_id, seller_user_id, status, due_at);
alter table private.eva_seller_agenda enable row level security;
revoke all on table private.eva_seller_agenda from public, anon, authenticated;
create policy eva_seller_agenda_sem_acesso_direto on private.eva_seller_agenda
  for all to authenticated using (false) with check (false);

-- Escopo do usuário logado (nunca confia em parâmetro do cliente).
create function private.eva_seller_tools_scope(p_empresa_id uuid)
returns table(actor uuid, is_owner boolean, managed_teams uuid[], member_teams uuid[])
language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid; v_managed uuid[]; v_member uuid[];
begin
  v_actor := private.eva_resolve_profile_user_id(auth.uid());
  if auth.uid() is null or v_actor is null or p_empresa_id is null
     or not coalesce(private.eva_profile_is_active(v_actor), false)
     or not coalesce(private.eva_is_member(p_empresa_id, v_actor), false) then
    raise exception 'ferramentas_vendedor_sem_acesso' using errcode = '42501';
  end if;
  select coalesce(array_agg(distinct x.t), '{}'::uuid[]) into v_managed from (
    select unnest(private.eva_supervised_team_ids(p_empresa_id, v_actor)) as t
    union
    select u.source_commercial_team_id from private.eva_business_units u
     where u.empresa_id = p_empresa_id and u.active and u.franchise_owner_user_id = v_actor
       and u.source_commercial_team_id is not null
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
revoke all on function private.eva_seller_tools_scope(uuid) from public, anon, authenticated, service_role;

-- Meta padrão da franquia: a tabela de parâmetros da F8 quando existir, senão R$ 5.000.
create function private.eva_seller_tools_default_goal(p_business_unit_id uuid)
returns bigint language plpgsql stable security definer set search_path = '' as $$
declare v bigint;
begin
  if p_business_unit_id is not null and to_regclass('private.eva_franquia_parametros') is not null then
    execute 'select meta_padrao_cents from private.eva_franquia_parametros where business_unit_id = $1'
      into v using p_business_unit_id;
  end if;
  return coalesce(v, 500000);
end; $$;
revoke all on function private.eva_seller_tools_default_goal(uuid) from public, anon, authenticated, service_role;

-- 13. Respostas rápidas -----------------------------------------------------------------------
create function public.eva_seller_quick_reply_list(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s record; v_can_edit boolean; v_rows jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.vendedor_respostas_rapidas') then
    return jsonb_build_object('enabled', false, 'items', '[]'::jsonb, 'canEdit', false, 'externalEffects', false);
  end if;
  select * into s from private.eva_seller_tools_scope(p_empresa_id);
  v_can_edit := s.is_owner or cardinality(s.managed_teams) > 0;
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'teamId', q.team_id, 'title', q.title,
    'body', q.body, 'active', q.active) order by q.title, q.id), '[]'::jsonb) into v_rows
    from private.eva_seller_quick_replies q
   where q.empresa_id = p_empresa_id
     and (q.team_id is null or s.is_owner or q.team_id = any(s.member_teams))
     and (q.active or s.is_owner or q.team_id = any(s.managed_teams));
  return jsonb_build_object('enabled', true, 'items', v_rows, 'canEdit', v_can_edit, 'isOwner', s.is_owner,
    'managedTeamIds', to_jsonb(s.managed_teams), 'externalEffects', false);
end; $$;

-- Cria (p_id nulo) ou edita. Diretoria: qualquer modelo, inclusive o da empresa toda (team nulo).
-- Supervisor/dona da franquia: só modelos das equipes que gerencia.
create function public.eva_seller_quick_reply_save(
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
    if not (s.is_owner or v_old.team_id = any(s.managed_teams)) then
      raise exception 'resposta_rapida_sem_permissao' using errcode = '42501';
    end if;
  end if;
  if not (s.is_owner or p_team_id = any(s.managed_teams)) then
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

-- 16. Agenda do vendedor ----------------------------------------------------------------------
-- Lembrete só no sistema: reminderDue = true quando já chegou a hora do aviso e o retorno segue aberto.
create function public.eva_seller_agenda_list(p_empresa_id uuid, p_include_closed boolean default false)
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
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'leadId', a.lead_id, 'contactName', l.contact_name,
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

create function public.eva_seller_agenda_add(
  p_empresa_id uuid, p_lead_id uuid, p_due_at timestamptz, p_remind_before_minutes integer default 15, p_note text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s record; v_id uuid;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.vendedor_agenda') then
    raise exception 'agenda_desligada' using errcode = '42501';
  end if;
  select * into s from private.eva_seller_tools_scope(p_empresa_id);
  if not coalesce(private.eva_has_capability(p_empresa_id, 'sales.workspace.read', s.actor), false) then
    raise exception 'agenda_sem_acesso' using errcode = '42501';
  end if;
  if p_due_at is null or p_due_at < now() - interval '5 minutes'
     or coalesce(p_remind_before_minutes, 15) not between 0 and 10080
     or (p_note is not null and char_length(p_note) > 500) then
    raise exception 'agenda_dados_invalidos' using errcode = '22023';
  end if;
  -- só lead da própria carteira
  if not exists (select 1 from public.crm_leads l
      where l.id = p_lead_id and l.empresa_id = p_empresa_id and l.assigned_seller_id = s.actor) then
    raise exception 'agenda_lead_fora_da_carteira' using errcode = '42501';
  end if;
  insert into private.eva_seller_agenda(empresa_id, lead_id, seller_user_id, due_at, remind_before_minutes, note)
  values (p_empresa_id, p_lead_id, s.actor, p_due_at, coalesce(p_remind_before_minutes, 15), nullif(btrim(p_note), ''))
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'externalEffects', false);
end; $$;

create function public.eva_seller_agenda_close(p_empresa_id uuid, p_id uuid, p_status text default 'done')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s record; v_id uuid;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.vendedor_agenda') then
    raise exception 'agenda_desligada' using errcode = '42501';
  end if;
  select * into s from private.eva_seller_tools_scope(p_empresa_id);
  if p_status not in ('done', 'cancelled') then
    raise exception 'agenda_dados_invalidos' using errcode = '22023';
  end if;
  update private.eva_seller_agenda set status = p_status, closed_at = now()
   where id = p_id and empresa_id = p_empresa_id and seller_user_id = s.actor and status = 'open'
   returning id into v_id;
  if v_id is null then raise exception 'agenda_item_nao_encontrado' using errcode = '22023'; end if;
  return jsonb_build_object('id', v_id, 'status', p_status, 'externalEffects', false);
end; $$;

-- 20. Ranking da equipe por meta --------------------------------------------------------------
create function public.eva_team_ranking(p_empresa_id uuid, p_team_id uuid default null, p_period_month date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s record; v_team uuid; v_unit private.eva_business_units; v_month date; v_start timestamptz;
  v_end timestamptz; v_default bigint; v_rows jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.equipe_ranking_meta') then
    return jsonb_build_object('enabled', false, 'items', '[]'::jsonb, 'externalEffects', false);
  end if;
  select * into s from private.eva_seller_tools_scope(p_empresa_id);
  v_month := coalesce(p_period_month, date_trunc('month', now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month', v_month)::date <> v_month then
    raise exception 'ranking_periodo_invalido' using errcode = '22023';
  end if;
  v_team := coalesce(p_team_id, case when cardinality(s.member_teams) > 0 then s.member_teams[1] end);
  if v_team is null then
    raise exception 'ranking_equipe_obrigatoria' using errcode = '22023';
  end if;
  -- só a própria equipe/franquia; a Diretoria escolhe qualquer equipe da empresa
  if not (v_team = any(s.member_teams)
      or (s.is_owner and exists (select 1 from public.commercial_teams t
            where t.id = v_team and t.empresa_id = p_empresa_id))) then
    raise exception 'ranking_sem_acesso' using errcode = '42501';
  end if;
  select * into v_unit from private.eva_business_units u
   where u.empresa_id = p_empresa_id and u.source_commercial_team_id = v_team and u.active limit 1;
  v_default := private.eva_seller_tools_default_goal(v_unit.id);
  v_start := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';

  with received as (
    select c.seller_user_id, sum(r.gross_amount_cents)::bigint as cents
      from public.eva_finance_contracts c
      join public.eva_finance_receivables r on r.source_contract_id = c.id and r.empresa_id = p_empresa_id
      join public.eva_finance_payments p on p.id = r.payment_id
     where c.empresa_id = p_empresa_id and (v_unit.id is null or c.business_unit_id = v_unit.id)
       and r.status = 'available' and r.reversed_at is null and p.status = 'confirmed'
       and coalesce(p.paid_at, r.available_at) >= v_start and coalesce(p.paid_at, r.available_at) < v_end
     group by c.seller_user_id
  ), base as (
    select m.seller_user_id, coalesce(pr.name, 'Sem nome') as name, coalesce(rc.cents, 0) as received,
      coalesce(g.target_cents, v_default) as goal,
      case when g.target_cents is not null then 'vendedor' else 'padrao_franquia' end as goal_source
      from public.commercial_team_members m
      left join public.profiles pr on pr.id = m.seller_user_id
      left join received rc on rc.seller_user_id = m.seller_user_id
      left join private.eva_revenda_seller_goals g
        on g.business_unit_id = v_unit.id and g.seller_user_id = m.seller_user_id and g.period_month = v_month
     where m.team_id = v_team and m.active
  ), ranked as (
    select b.*, rank() over (order by b.received desc) as pos from base b
  )
  select coalesce(jsonb_agg(jsonb_build_object('position', k.pos, 'userId', k.seller_user_id, 'name', k.name,
    'receivedCents', k.received, 'goalCents', k.goal, 'goalSource', k.goal_source,
    'attainmentPercent', case when k.goal > 0 then round(k.received * 100.0 / k.goal, 1) end,
    'isMe', k.seller_user_id = s.actor) order by k.pos, k.name, k.seller_user_id), '[]'::jsonb)
    into v_rows from ranked k;
  return jsonb_build_object('enabled', true, 'teamId', v_team, 'businessUnitId', v_unit.id,
    'periodMonth', v_month, 'defaultGoalCents', v_default, 'items', v_rows, 'externalEffects', false);
end; $$;

-- 21. Histórico "quem fez o quê" --------------------------------------------------------------
-- Só leitura, sem metadados (podem ter dado pessoal): ação, origem, quem agiu e o lead.
-- actorKind = 'eva' quando não há usuário (automação/Eva), senão 'vendedor'.
create function public.eva_lead_action_history(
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
       and (s.is_owner or lead.assigned_seller_id in (
              select m.seller_user_id from public.commercial_team_members m where m.team_id = any(s.managed_teams)))
     order by ev.created_at desc, ev.id desc limit v_limit
  ) e
  join public.crm_leads l on l.id = e.lead_id
  left join public.profiles pr on pr.id = e.actor_user_id;
  return jsonb_build_object('enabled', true, 'items', v_rows, 'externalEffects', false);
end; $$;

revoke all on function public.eva_seller_quick_reply_list(uuid) from public, anon, service_role;
revoke all on function public.eva_seller_quick_reply_save(uuid, uuid, uuid, text, text, boolean) from public, anon, service_role;
revoke all on function public.eva_seller_agenda_list(uuid, boolean) from public, anon, service_role;
revoke all on function public.eva_seller_agenda_add(uuid, uuid, timestamptz, integer, text) from public, anon, service_role;
revoke all on function public.eva_seller_agenda_close(uuid, uuid, text) from public, anon, service_role;
revoke all on function public.eva_team_ranking(uuid, uuid, date) from public, anon, service_role;
revoke all on function public.eva_lead_action_history(uuid, uuid, integer, timestamptz) from public, anon, service_role;
grant execute on function public.eva_seller_quick_reply_list(uuid) to authenticated;
grant execute on function public.eva_seller_quick_reply_save(uuid, uuid, uuid, text, text, boolean) to authenticated;
grant execute on function public.eva_seller_agenda_list(uuid, boolean) to authenticated;
grant execute on function public.eva_seller_agenda_add(uuid, uuid, timestamptz, integer, text) to authenticated;
grant execute on function public.eva_seller_agenda_close(uuid, uuid, text) to authenticated;
grant execute on function public.eva_team_ranking(uuid, uuid, date) to authenticated;
grant execute on function public.eva_lead_action_history(uuid, uuid, integer, timestamptz) to authenticated;

notify pgrst, 'reload schema';
commit;
