-- eva_escopo_supervisor_franquia_20261026: frente G6 (bateria de 23/10), GES-06, GES-07 e
-- VEN-11. Só aditivo/compensatório; nenhum dado muda.
--
-- Causa comum: em prod o supervisor e o gestor de franquia entram na empresa como membro
-- 'operator'. 'operator' passa em private.crm_can_manage_empresa (16 tabelas, entre elas
-- crm_lead_identities), em private.commercial_team_can_view (todas as equipes) e no papel de
-- relatório de private.user_has_empresa_capability. Por isso eles liam a empresa inteira.
--
-- * private.eva_actor_is_team_scoped(empresa): quem tem papel supervisor ou franchise_manager
--   e nenhum papel de empresa inteira (admin de plataforma, c_level, sales_manager, admin da
--   empresa ou C-Level do financeiro). Para esse ator o 'operator' deixa de valer como
--   "empresa inteira"; o operador comum e o admin não mudam.
-- * GES-06: crm_lead_identities (telefone, e-mail, CPF dos leads) ganha policy RESTRICTIVE de
--   SELECT: quem lê a empresa inteira vê tudo; os demais veem só a identidade de lead que já
--   enxergam em crm_leads (RLS do próprio ator) ou de lead atribuído a vendedor de equipe que
--   supervisionam, gerem ou de que são a franquia. Nenhuma tela lê a tabela pelo navegador;
--   as Edge Functions usam service_role.
-- * GES-07 (banco): crm_can_manage_empresa e o papel de relatório (reports:view/manage) de
--   user_has_empresa_capability recusam o ator de equipe. Fecha as 16 tabelas de gestão do
--   CRM e as RPCs/policies de relatório (eva_assert_empresa_capability). O front fecha a URL
--   no ProtectedRoute.
-- * VEN-11: commercial_team_can_view só libera ao ator de equipe as equipes em que ele é
--   supervisor, gestor ou franquia (commercial_teams, commercial_team_members e
--   commercial_commission_tiers).

create or replace function private.eva_actor_is_team_scoped(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select (select auth.uid()) is not null
    and exists (
      select 1 from public.user_roles role_assignment
      where role_assignment.user_id = (select auth.uid())
        and role_assignment.role in ('supervisor'::public.app_role, 'franchise_manager'::public.app_role)
    )
    and not exists (
      select 1 from public.user_roles role_assignment
      where role_assignment.user_id = (select auth.uid())
        and role_assignment.role in ('admin'::public.app_role, 'c_level'::public.app_role,
                                     'sales_manager'::public.app_role)
    )
    and not private.crm_is_empresa_admin(p_empresa_id)
    and not private.eva_finance_is_c_level(p_empresa_id);
$$;
revoke all on function private.eva_actor_is_team_scoped(uuid) from public, anon;
grant execute on function private.eva_actor_is_team_scoped(uuid) to authenticated, service_role;

create or replace function private.crm_can_manage_empresa(p_empresa_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_profile_is_active((select auth.uid())) and exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = (select auth.uid()) and membership.active
      and membership.role in ('admin', 'operator')
  )
  and not private.eva_actor_is_team_scoped(p_empresa_id);
$$;
revoke all on function private.crm_can_manage_empresa(uuid) from public, anon;
grant execute on function private.crm_can_manage_empresa(uuid) to authenticated, service_role;

create or replace function private.commercial_team_can_view(requested_team_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select exists (
    select 1
    from public.commercial_teams team
    where team.id = requested_team_id
      and (
        (
          team.supervisor_user_id = (select auth.uid())
          and private.eva_is_member(team.empresa_id, (select auth.uid()))
        )
        or (
          team.manager_user_id = (select auth.uid())
          and private.eva_is_member(team.empresa_id, (select auth.uid()))
        )
        or (
          team.franchise_user_id = (select auth.uid())
          and private.eva_is_member(team.empresa_id, (select auth.uid()))
        )
        or exists (
          select 1
          from public.crm_empresa_members member
          where member.empresa_id = team.empresa_id
            and member.user_id = (select auth.uid())
            and member.active
            and (
              member.role = 'admin'
              or (member.role = 'operator' and not private.eva_actor_is_team_scoped(team.empresa_id))
            )
        )
        or private.has_role((select auth.uid()), 'admin'::public.app_role)
      )
  );
$$;
revoke all on function private.commercial_team_can_view(uuid) from public, anon;
grant execute on function private.commercial_team_can_view(uuid) to authenticated;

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
        )
    );
$$;
revoke all on function private.user_has_empresa_capability(uuid, uuid, text)
  from public, anon;
grant execute on function private.user_has_empresa_capability(uuid, uuid, text)
  to authenticated, service_role;

-- Lead de equipe: atribuído a vendedor ativo de equipe ativa em que o ator é supervisor,
-- gestor ou franquia, na mesma empresa. A leitura de crm_leads do próprio ator entra pela
-- policy (subconsulta com a RLS dele), não aqui.
create or replace function private.eva_crm_lead_identity_visible(p_empresa_id uuid, p_lead_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt()->>'role', '') = 'service_role'
    or (
      (select auth.uid()) is not null
      and private.eva_profile_is_active((select auth.uid()))
      and (
        private.has_role((select auth.uid()), 'admin'::public.app_role)
        or public.crm_actor_has_company_crm_read(p_empresa_id)
        or private.crm_can_manage_empresa(p_empresa_id)
        or exists (
          select 1
          from public.crm_leads lead
          join public.commercial_team_members team_member
            on team_member.seller_user_id = lead.assigned_seller_id and team_member.active
          join public.commercial_teams team
            on team.id = team_member.team_id and team.active and team.empresa_id = lead.empresa_id
          where lead.id = p_lead_id
            and lead.empresa_id = p_empresa_id
            and (select auth.uid()) in (team.supervisor_user_id, team.manager_user_id, team.franchise_user_id)
            and private.eva_is_member(p_empresa_id, (select auth.uid()))
        )
      )
    );
$$;
revoke all on function private.eva_crm_lead_identity_visible(uuid, uuid) from public, anon;
grant execute on function private.eva_crm_lead_identity_visible(uuid, uuid) to authenticated, service_role;

drop policy if exists crm_lead_identities_lead_scope on public.crm_lead_identities;
create policy crm_lead_identities_lead_scope on public.crm_lead_identities
  as restrictive for select to authenticated
  using (
    private.eva_crm_lead_identity_visible(empresa_id, lead_id)
    or exists (select 1 from public.crm_leads lead where lead.id = crm_lead_identities.lead_id)
  );
