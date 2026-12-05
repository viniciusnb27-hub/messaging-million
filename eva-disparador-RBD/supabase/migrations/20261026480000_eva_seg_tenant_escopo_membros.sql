-- eva_seg_tenant_escopo_membros_20261026: revisão de segurança de 25/10 (Fable), itens 10, 11
-- e 24, mais a trava do item 7 (device-register). Só aditivo/compensatório; nenhum dado muda.
--
-- * Item 11: private.eva_actor_is_team_scoped decidia só por user_roles (global). Um papel
--   sales_manager dado em outra empresa tirava o supervisor do escopo de equipe nesta. Agora
--   decide pelo vínculo desta empresa (crm_empresa_members.role): supervisor ou
--   franchise_manager na empresa é ator de equipe. O legado de produção (supervisor e franquia
--   que entraram como membro 'operator') continua escopado pelo papel global supervisor ou
--   franchise_manager. Só o Super Admin (admin) e a Diretoria (c_level), papéis que apenas o
--   Super Admin atribui, saem do escopo pelo papel global; sales_manager só vale pelo vínculo.
-- * Item 10: as policies novas de leitura (conversation_outcomes, conversation_insight_*,
--   eva_ad_lead_*) usavam role in ('admin','operator') e vazavam para supervisor e franquia
--   membros 'operator'. Passam a usar private.crm_can_manage_empresa(empresa_id).
-- * Item 24: crm_empresa_members_admin_manage (for all) deixava o admin de uma empresa incluir
--   qualquer user_id nela. A inclusão sai do navegador: a Eva não tem convite, e quem inclui é
--   a Edge admin-create-user (service role). O admin continua mudando papel, permissões e
--   status de quem já é membro, e removendo membro, sem trocar user_id nem empresa_id.
-- * Item 7: public.eva_device_register_allowed diz à Edge device-register, como o chamador, se
--   ele pode conectar uma instância existente (admin da empresa ou org.manage) e se é o Super
--   Admin (o único que traz instância que a Eva não criou).
begin;

-- SECURITY DEFINER (justificativa): roda dentro das policies de várias tabelas e lê
-- crm_empresa_members e user_roles, que têm RLS própria (recursão). Só olha o próprio chamador
-- (auth.uid()) e devolve um booleano.
create or replace function private.eva_actor_is_team_scoped(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with membership as (
    select member.role
    from public.crm_empresa_members member
    where member.empresa_id = p_empresa_id
      and member.user_id = (select auth.uid())
      and member.active
  )
  select (select auth.uid()) is not null
    and (
      exists (select 1 from membership where membership.role in ('supervisor', 'franchise_manager'))
      or (
        exists (select 1 from membership where membership.role = 'operator')
        and exists (
          select 1 from public.user_roles role_assignment
          where role_assignment.user_id = (select auth.uid())
            and role_assignment.role in ('supervisor'::public.app_role,
                                         'franchise_manager'::public.app_role)
        )
      )
    )
    and not exists (
      select 1 from public.user_roles role_assignment
      where role_assignment.user_id = (select auth.uid())
        and role_assignment.role in ('admin'::public.app_role, 'c_level'::public.app_role)
    )
    and not private.crm_is_empresa_admin(p_empresa_id)
    and not private.eva_finance_is_c_level(p_empresa_id);
$$;
revoke all on function private.eva_actor_is_team_scoped(uuid) from public, anon;
grant execute on function private.eva_actor_is_team_scoped(uuid) to authenticated, service_role;

-- Item 10 ----------------------------------------------------------------------------------
drop policy if exists conversation_outcomes_member_select on public.conversation_outcomes;
create policy conversation_outcomes_member_select on public.conversation_outcomes
  for select to authenticated
  using (private.crm_can_manage_empresa(empresa_id));

drop policy if exists conversation_insight_runs_member_select on public.conversation_insight_runs;
create policy conversation_insight_runs_member_select on public.conversation_insight_runs
  for select to authenticated
  using (private.crm_can_manage_empresa(empresa_id));

drop policy if exists conversation_insights_member_select on public.conversation_insights;
create policy conversation_insights_member_select on public.conversation_insights
  for select to authenticated
  using (private.crm_can_manage_empresa(empresa_id));

drop policy if exists conversation_insight_suggestions_member_select
  on public.conversation_insight_suggestions;
create policy conversation_insight_suggestions_member_select
  on public.conversation_insight_suggestions
  for select to authenticated
  using (private.crm_can_manage_empresa(empresa_id));

drop policy if exists eva_ad_lead_campaigns_member_select on public.eva_ad_lead_campaigns;
create policy eva_ad_lead_campaigns_member_select on public.eva_ad_lead_campaigns
  for select to authenticated
  using (private.crm_can_manage_empresa(empresa_id));

drop policy if exists eva_ad_lead_openings_member_select on public.eva_ad_lead_openings;
create policy eva_ad_lead_openings_member_select on public.eva_ad_lead_openings
  for select to authenticated
  using (private.crm_can_manage_empresa(empresa_id));

-- Item 24 ----------------------------------------------------------------------------------
drop policy if exists crm_empresa_members_admin_manage on public.crm_empresa_members;
drop policy if exists crm_empresa_members_admin_update on public.crm_empresa_members;
create policy crm_empresa_members_admin_update on public.crm_empresa_members
  for update to authenticated
  using (private.crm_is_empresa_admin(empresa_id))
  with check (private.crm_is_empresa_admin(empresa_id));
drop policy if exists crm_empresa_members_admin_delete on public.crm_empresa_members;
create policy crm_empresa_members_admin_delete on public.crm_empresa_members
  for delete to authenticated
  using (private.crm_is_empresa_admin(empresa_id));

-- Sem insert no navegador, e o update não troca user_id nem empresa_id (seria uma inclusão).
revoke insert, update on public.crm_empresa_members from authenticated;
grant update (role, permissions, active, updated_at) on public.crm_empresa_members
  to authenticated;

-- Item 7 -----------------------------------------------------------------------------------
-- SECURITY DEFINER (justificativa): a Edge device-register chama como o próprio usuário e
-- precisa de private.crm_is_empresa_admin e private.eva_has_capability, que ficam fora do
-- PostgREST. Só responde sobre o chamador (auth.uid()); anon e service_role não executam.
create or replace function public.eva_device_register_allowed(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_super_admin boolean;
begin
  if v_user is null or p_empresa_id is null or not private.eva_profile_is_active(v_user) then
    return jsonb_build_object('allowed', false, 'super_admin', false);
  end if;
  v_super_admin := exists (
    select 1 from public.user_roles role_assignment
    where role_assignment.user_id = v_user and role_assignment.role = 'admin'::public.app_role
  );
  return jsonb_build_object(
    'allowed',
    v_super_admin
      or private.crm_is_empresa_admin(p_empresa_id)
      or private.eva_has_capability(p_empresa_id, 'org.manage', v_user),
    'super_admin', v_super_admin
  );
end;
$$;
revoke all on function public.eva_device_register_allowed(uuid) from public, anon, service_role;
grant execute on function public.eva_device_register_allowed(uuid) to authenticated;

commit;
