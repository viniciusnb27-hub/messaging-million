-- Agentes: ligar/desligar pela Diretoria com registro de quem e quando, e a flag do editor natural.
-- Aditiva. Não mexe na Fila de disparos: ligar um agente de venda só muda agents.status; o envio
-- continua dependendo da fila/campanha aprovada (que segue pausada até o dono liberar).
begin;

-- dono: Diretoria (o dono liga por empresa, depois de testar o editor e a Blacklist da EVA).
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.agentes_editor_natural', false, '{"externalEffects":false}'::jsonb),
       ('eva.blacklist_eva', false, '{"externalEffects":false}'::jsonb)
on conflict (flag_key) do nothing;

create table if not exists private.eva_agent_power_log (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  agent_id uuid not null references public.agents(id) on delete cascade,
  turned_on boolean not null,
  actor_user_id uuid,
  created_at timestamptz not null default now()
);
create index if not exists eva_agent_power_log_agent_idx
  on private.eva_agent_power_log (empresa_id, agent_id, created_at desc);
alter table private.eva_agent_power_log enable row level security;
revoke all on private.eva_agent_power_log from public, anon, authenticated, service_role;
drop policy if exists eva_agent_power_log_deny on private.eva_agent_power_log;
create policy eva_agent_power_log_deny on private.eva_agent_power_log using (false);

-- DEFINER justificada: agents/agent_message_jobs não dão UPDATE ao navegador e a regra é só da
-- Diretoria (c_level + org.manage) da própria empresa. GRANT só para authenticated.
create or replace function public.eva_agent_set_power(p_empresa uuid, p_agent uuid, p_on boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_agent public.agents;
begin
  if v_actor is null
     or not coalesce(private.eva_is_member(p_empresa, v_actor), false)
     or not coalesce(private.eva_has_capability(p_empresa, 'org.manage', v_actor), false)
     or not coalesce(private.eva_command_actor_is_clevel(v_actor), false) then
    raise exception 'agent_power_denied' using errcode = '42501';
  end if;
  -- A flag vale no servidor também: chamar a RPC direto com a flag desligada não liga nada.
  if not coalesce(private.eva_chips_flag(p_empresa, 'eva.agentes_editor_natural'), false) then
    raise exception 'agent_power_disabled' using errcode = '42501';
  end if;
  if p_on is null then
    raise exception 'agent_power_invalid' using errcode = '22023';
  end if;

  -- Só agente da própria empresa (agente sem empresa não entra).
  select a.* into v_agent from public.agents a
   where a.id = p_agent and a.empresa_id = p_empresa
   for update;
  if v_agent.id is null then
    raise exception 'agent_not_found' using errcode = 'P0002';
  end if;

  update public.agents
     set status = (case when p_on then 'active' else 'paused' end)::public.agent_status
   where id = v_agent.id;

  if not p_on then
    update public.agent_message_jobs
       set status = 'cancelled', claimed_at = null, claim_token = null,
           safe_error = 'Respostas automaticas pausadas.', error_category = 'agent_paused',
           updated_at = now()
     where agent_id = v_agent.id and status in ('pending', 'failed');
  end if;

  insert into private.eva_agent_power_log (empresa_id, agent_id, turned_on, actor_user_id)
  values (p_empresa, v_agent.id, p_on, v_actor);

  return jsonb_build_object('ok', true, 'status', case when p_on then 'active' else 'paused' end,
                            'externalEffects', false);
end $$;
revoke all on function public.eva_agent_set_power(uuid, uuid, boolean) from public, anon;
grant execute on function public.eva_agent_set_power(uuid, uuid, boolean) to authenticated;

-- Última troca de cada agente (quem e quando). SECURITY INVOKER não alcança o schema private,
-- por isso DEFINER: devolve só nome e data, só para a Diretoria da empresa.
create or replace function public.eva_agent_power_last(p_empresa uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_actor uuid := auth.uid();
begin
  if v_actor is null
     or not coalesce(private.eva_is_member(p_empresa, v_actor), false)
     or not coalesce(private.eva_command_actor_is_clevel(v_actor), false) then
    raise exception 'agent_power_denied' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'agent_id', l.agent_id, 'turned_on', l.turned_on, 'at', l.created_at,
      'by_name', coalesce(p.name, 'Diretoria')))
    from (select distinct on (agent_id) * from private.eva_agent_power_log
           where empresa_id = p_empresa order by agent_id, created_at desc) l
    left join public.profiles p on p.id = l.actor_user_id
  ), '[]'::jsonb);
end $$;
revoke all on function public.eva_agent_power_last(uuid) from public, anon;
grant execute on function public.eva_agent_power_last(uuid) to authenticated;

commit;
