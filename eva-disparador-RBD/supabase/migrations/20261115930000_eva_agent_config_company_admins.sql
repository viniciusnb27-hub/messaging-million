-- Quem tem a capacidade agents:manage na empresa do agente (admin da empresa, c_level, ou membro
-- com a capacidade) lê e ATUALIZA public.agent_config dos agentes da empresa. Antes só o criador
-- do agente (agents.user_id) passava: outro admin salvava a mensagem de prospecção, o UPDATE
-- alterava 0 linhas e a tela fingia que salvou.
-- Aditiva: a policy do criador ("Users can manage own agent configs") continua como está.
-- Só SELECT e UPDATE (também em public.agents): quem não é o autor não cria nem apaga agente nem config.
-- c_level ganha agents:manage (banco e eva_my_operations); o retry de job passa a exigir devices:manage.
-- Área sensível (isolamento por empresa): revisão humana; pgTAP agent_config_company_admins.test.sql.

-- padrao-eva: nome-livre função existente que só ganha uma cláusula; renomear quebraria os chamadores
-- c_level passa a ter agents:manage (o dono é c_level). Mesmo corpo da versão de
-- 20261026195000_eva_escopo_supervisor_franquia.sql, com uma cláusula nova.
create or replace function private.user_has_empresa_capability(
  p_user_id uuid,
  p_empresa_id uuid,
  p_capability text
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and p_user_id = (select auth.uid())
    and private.eva_profile_is_active(p_user_id)
    and exists (
      select 1
      from public.crm_empresa_members member
      join public.crm_empresas empresa
        on empresa.id = member.empresa_id and empresa.active
      where member.empresa_id = p_empresa_id
        and member.user_id = p_user_id
        and member.active
        and (
          member.role::text = 'admin'
          or (
            p_capability in ('reports:view', 'reports:manage')
            and member.role::text in (
              'admin', 'operator', 'c_level', 'sales_manager',
              'franchise_manager', 'supervisor'
            )
            and not private.eva_actor_is_team_scoped(p_empresa_id)
          )
          or (
            p_capability <> 'reports:manage'
            and coalesce(member.permissions -> 'capabilities', '[]'::jsonb) ? p_capability
          )
          or (p_capability = 'campaigns:manage' and member.role::text = 'sales_manager')
          or (p_capability = 'agents:manage' and member.role::text = 'c_level')
        )
    );
$$;
revoke all on function private.user_has_empresa_capability(uuid, uuid, text)
  from public, anon;
grant execute on function private.user_has_empresa_capability(uuid, uuid, text)
  to authenticated, service_role;

-- SECURITY DEFINER (justificativa): a policy de agent_config precisa achar a empresa do agente,
-- mas a RLS de public.agents só mostra ao autor; sem o definer o admin de outro autor não enxergaria
-- a linha. A função só devolve boolean e a decisão é de user_has_empresa_capability (auth.uid()).
create or replace function private.eva_agent_config_can_manage(p_agent_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from public.agents agent
    where agent.id = p_agent_id
      and agent.empresa_id is not null
      and private.user_has_empresa_capability(
        (select auth.uid()), agent.empresa_id, 'agents:manage'
      )
  );
$$;
revoke all on function private.eva_agent_config_can_manage(uuid) from public, anon;
grant execute on function private.eva_agent_config_can_manage(uuid) to authenticated;

drop policy if exists "Company admins manage company agent configs" on public.agent_config;
drop policy if exists "Agents managers read company agent configs" on public.agent_config;
drop policy if exists "Agents managers update company agent configs" on public.agent_config;

create policy "Agents managers read company agent configs"
  on public.agent_config
  for select
  to authenticated
  using (private.eva_agent_config_can_manage(agent_id));

create policy "Agents managers update company agent configs"
  on public.agent_config
  for update
  to authenticated
  using (private.eva_agent_config_can_manage(agent_id))
  with check (private.eva_agent_config_can_manage(agent_id));

-- A tela e a Edge (eva_my_operations) passam a bater com o banco: c_level tem agents:manage.
-- Mesmo corpo da versão de 20260803052500_report_operation_scope.sql, só com a capacidade a mais.
create or replace function public.eva_my_operations()
returns table (
  empresa_id uuid,
  name text,
  slug text,
  role text,
  capabilities text[]
)
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select empresa.id, empresa.name, empresa.slug, member.role::text,
    array(
      select distinct capability
      from (
        select unnest(
          case member.role::text
            when 'admin' then array[
              'dashboard:view', 'crm:view', 'inbox:view', 'erp:view', 'finance:view',
              'devices:manage', 'agents:manage', 'disparos:manage', 'campaigns:manage',
              'reports:view', 'reports:manage', 'settings:view', 'users:manage',
              'academy:launch', 'clinic:launch', 'cofre:view', 'operations:select'
            ]
            when 'operator' then array[
              'dashboard:view', 'crm:view', 'inbox:view', 'erp:view', 'finance:view',
              'reports:view', 'reports:manage', 'settings:view', 'academy:launch',
              'operations:select'
            ]
            when 'c_level' then array[
              'dashboard:view', 'crm:view', 'inbox:view', 'erp:view', 'finance:view',
              'agents:manage', 'reports:view', 'reports:manage', 'settings:view',
              'academy:launch', 'clinic:launch', 'cofre:view', 'operations:select'
            ]
            when 'sales_manager' then array[
              'dashboard:view', 'workspace:supervisor', 'crm:view', 'inbox:view', 'erp:view',
              'finance:view', 'campaigns:manage', 'reports:view', 'reports:manage',
              'settings:view', 'academy:launch', 'operations:select'
            ]
            when 'franchise_manager' then array[
              'dashboard:view', 'workspace:supervisor', 'crm:view', 'inbox:view', 'erp:view',
              'finance:view', 'reports:view', 'reports:manage', 'settings:view',
              'academy:launch', 'operations:select'
            ]
            when 'supervisor' then array[
              'dashboard:view', 'workspace:supervisor', 'crm:view', 'inbox:view', 'erp:view',
              'finance:view', 'reports:view', 'reports:manage', 'settings:view',
              'academy:launch', 'operations:select'
            ]
            when 'seller' then array[
              'workspace:seller', 'crm:view', 'inbox:view', 'erp:view', 'finance:view',
              'settings:view', 'academy:launch', 'operations:select'
            ]
            when 'client' then array[
              'inbox:view', 'settings:view', 'academy:launch', 'operations:select'
            ]
            else array['dashboard:view', 'settings:view', 'operations:select']
          end
        ) as capability
        union
        select custom.value
        from jsonb_array_elements_text(
          coalesce(member.permissions -> 'capabilities', '[]'::jsonb)
        ) as custom(value)
        where custom.value <> 'reports:manage'
      ) granted
      where capability in (
        'dashboard:view', 'workspace:seller', 'workspace:supervisor', 'crm:view',
        'inbox:view', 'erp:view', 'finance:view', 'devices:manage', 'agents:manage',
        'disparos:manage', 'campaigns:manage', 'reports:view', 'reports:manage',
        'settings:view', 'users:manage', 'academy:launch', 'clinic:launch',
        'cofre:view', 'operations:select'
      )
      order by capability
    )
  from public.crm_empresa_members member
  join public.crm_empresas empresa on empresa.id = member.empresa_id
  where (select auth.uid()) is not null
    and private.eva_profile_is_active((select auth.uid()))
    and member.user_id = (select auth.uid())
    and member.active
    and empresa.active
  order by empresa.name, empresa.id;
$$;
revoke all on function public.eva_my_operations() from public, anon;
grant execute on function public.eva_my_operations() to authenticated;

-- Reenfileirar job reenvia mensagem: o retry exige devices:manage sempre (antes só quando o job tem
-- chip), para o c_level, que agora tem agents:manage, continuar só editando agente.
-- Mesmo corpo da versão de 20260803044806_eva_final_campaign_device_cofre_hardening.sql.
create or replace function public.retry_agent_message_job(p_job_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public, private as $f$
declare v_empresa_id uuid;
begin
  select agent.empresa_id into v_empresa_id
  from public.agent_message_jobs job join public.agents agent on agent.id = job.agent_id
  where job.id = p_job_id for update;
  if v_empresa_id is null then raise exception 'Job not found' using errcode='P0002'; end if;
  perform private.eva_assert_empresa_capability(v_empresa_id, 'agents:manage');
  perform private.eva_assert_empresa_capability(v_empresa_id, 'devices:manage');
  update public.agent_message_jobs set status='pending',attempt_count=0,next_attempt_at=now(),claimed_at=null,claim_token=null,safe_error=null,error_category=null,updated_at=now() where id=p_job_id and status='failed';
  if not found then raise exception 'Job is not retryable'; end if;
end $f$;
revoke all on function public.retry_agent_message_job(uuid) from public, anon;
grant execute on function public.retry_agent_message_job(uuid) to authenticated, service_role;

-- public.agents: quem tem agents:manage na empresa do agente lê e atualiza o agente (nome, prompt,
-- status etc.; os GRANTs de coluna continuam valendo, então user_id e empresa_id não mudam).
-- Sem INSERT nem DELETE. O SELECT é necessário para o UPDATE ... RETURNING do wizard enxergar a linha.
drop policy if exists "Agents managers read company agents" on public.agents;
drop policy if exists "Agents managers update company agents" on public.agents;
create policy "Agents managers read company agents"
  on public.agents
  for select
  to authenticated
  using (
    empresa_id is not null
    and private.user_has_empresa_capability((select auth.uid()), empresa_id, 'agents:manage')
  );
create policy "Agents managers update company agents"
  on public.agents
  for update
  to authenticated
  using (
    empresa_id is not null
    and private.user_has_empresa_capability((select auth.uid()), empresa_id, 'agents:manage')
  )
  with check (
    empresa_id is not null
    and private.user_has_empresa_capability((select auth.uid()), empresa_id, 'agents:manage')
  );
