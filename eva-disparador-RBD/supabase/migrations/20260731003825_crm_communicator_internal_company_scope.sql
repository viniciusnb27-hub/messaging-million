begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create or replace function private.crm_communication_can_see_user(p_target_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  with me as (
    select
      (select auth.uid()) as user_id,
      private.crm_can_view_all_accounts() as is_management,
      exists (
        select 1 from public.commercial_teams team
        where team.active and team.franchise_user_id = (select auth.uid())
      ) as is_franchisee,
      (
        exists (
          select 1 from public.crm_empresa_members member
          where member.user_id = (select auth.uid())
            and member.active and member.role = 'operator'
        )
        or exists (
          select 1 from public.commercial_teams team
          where team.active and team.franchise_user_id is null
            and (team.supervisor_user_id = (select auth.uid())
              or team.manager_user_id = (select auth.uid()))
        )
      ) as is_internal,
      (
        exists (
          select 1 from public.commercial_team_members member
          where member.seller_user_id = (select auth.uid()) and member.active
        )
        or exists (
          select 1 from public.crm_empresa_members member
          where member.user_id = (select auth.uid())
            and member.active and member.role in ('admin','seller')
        )
      ) as has_partner_link
  ),
  target_scope as (
    select
      exists (
        select 1
        from public.profiles profile
        join private.crm_platform_viewers viewer
          on viewer.central_user_id = profile.central_user_id and viewer.active
        where profile.id = p_target_user_id and profile.active
      ) as is_management,
      exists (
        select 1
        from public.commercial_teams team
        where team.active and team.franchise_user_id = (select user_id from me)
          and (
            p_target_user_id = team.supervisor_user_id
            or p_target_user_id = team.franchise_user_id
            or exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = p_target_user_id and member.active
            )
          )
      ) as is_own_franchise_team,
      exists (
        select 1
        from public.commercial_teams team
        where team.active and team.franchise_user_id is null
          and (
            team.supervisor_user_id = (select user_id from me)
            or team.manager_user_id = (select user_id from me)
            or exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = (select user_id from me) and member.active
            )
            or exists (
              select 1
              from public.crm_empresa_members current_company
              join public.crm_empresa_members target_company
                on target_company.empresa_id = current_company.empresa_id
               and target_company.user_id = p_target_user_id
               and target_company.active
              where current_company.user_id = (select user_id from me)
                and current_company.active
            )
          )
          and (
            p_target_user_id = team.supervisor_user_id
            or p_target_user_id = team.manager_user_id
            or exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = p_target_user_id and member.active
            )
            or exists (
              select 1
              from public.crm_empresa_members current_company
              join public.crm_empresa_members target_company
                on target_company.empresa_id = current_company.empresa_id
               and target_company.user_id = p_target_user_id
               and target_company.active
              where current_company.user_id = (select user_id from me)
                and current_company.active
            )
          )
      ) as is_shared_internal_team,
      exists (
        select 1
        from public.commercial_teams team
        where team.active
          and (
            exists (
              select 1 from public.commercial_team_members member
              where member.team_id = team.id
                and member.seller_user_id = (select user_id from me) and member.active
            )
            or exists (
              select 1 from public.crm_empresa_members company_member
              where company_member.user_id = (select user_id from me)
                and company_member.empresa_id = team.empresa_id
                and company_member.active
                and company_member.role in ('admin','operator','seller')
            )
          )
          and team.supervisor_user_id = p_target_user_id
      ) as is_own_supervisor
  )
  select
    p_target_user_id = (select user_id from me)
    or (select is_management from me)
    or (
      (select is_franchisee from me)
      and ((select is_management from target_scope) or (select is_own_franchise_team from target_scope))
    )
    or (
      (select is_internal from me)
      and ((select is_management from target_scope) or (select is_shared_internal_team from target_scope))
    )
    or (
      (select has_partner_link from me)
      and not (select is_internal from me)
      and not (select is_franchisee from me)
      and (select is_own_supervisor from target_scope)
    );
$$;

commit;
