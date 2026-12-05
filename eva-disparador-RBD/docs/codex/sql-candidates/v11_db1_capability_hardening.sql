-- CANDIDATE COMPANION FOR DB1.
-- V11 authorization must not inherit the broad legacy `admin` role.
-- Existing legacy admin grants remain untouched; only V11 capability resolution is scoped.

create or replace function private.eva_effective_capabilities(p_empresa_id uuid,p_user_id uuid)
returns text[]
language sql
security definer
set search_path=pg_catalog,public,private
as $$
with role_caps(capability) as (
  -- Transitional narrow mappings for roles that already have a clear operational meaning.
  select 'sales.workspace.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller'))
  union all select 'sales.claim' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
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
    and p.active_from<=current_date and (p.active_until is null or p.active_until>=current_date)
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
    filter(where capability not in(select capability from denies)),
  '{}'::text[]
)
from all_caps;
$$;

comment on function private.eva_effective_capabilities(uuid,uuid) is
'V11 scoped authorization. Legacy admin does not imply V11 wildcard; full access comes from explicit ceo_full or capability override.';
