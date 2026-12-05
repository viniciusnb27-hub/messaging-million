begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final authoritative operation context. The browser may remember only an
-- operation id; this RPC validates active membership, role and capabilities
-- on every fresh session before the id can be used.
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
  select empresa.id as empresa_id, empresa.name, empresa.slug, member.role::text,
    array(
      select distinct capability
      from (
        select unnest(
          case member.role::text
            when 'admin' then array[
              'dashboard:view', 'crm:view', 'inbox:view', 'erp:view', 'finance:view',
              'devices:manage', 'agents:manage', 'disparos:manage', 'campaigns:manage',
              'reports:view', 'settings:view', 'users:manage', 'academy:launch',
              'clinic:launch', 'cofre:view', 'operations:select'
            ]
            when 'c_level' then array[
              'dashboard:view', 'crm:view', 'inbox:view', 'erp:view', 'finance:view',
              'reports:view', 'settings:view', 'academy:launch', 'clinic:launch',
              'cofre:view', 'operations:select'
            ]
            when 'sales_manager' then array[
              'dashboard:view', 'workspace:supervisor', 'crm:view', 'inbox:view', 'erp:view',
              'finance:view', 'campaigns:manage', 'reports:view', 'settings:view',
              'academy:launch', 'operations:select'
            ]
            when 'franchise_manager' then array[
              'dashboard:view', 'workspace:supervisor', 'crm:view', 'inbox:view', 'erp:view',
              'finance:view', 'reports:view', 'settings:view', 'academy:launch', 'operations:select'
            ]
            when 'supervisor' then array[
              'dashboard:view', 'workspace:supervisor', 'crm:view', 'inbox:view', 'erp:view',
              'finance:view', 'reports:view', 'settings:view', 'academy:launch', 'operations:select'
            ]
            when 'seller' then array[
              'workspace:seller', 'crm:view', 'inbox:view', 'erp:view', 'finance:view',
              'settings:view', 'academy:launch', 'operations:select'
            ]
            when 'client' then array['inbox:view', 'settings:view', 'academy:launch', 'operations:select']
            else array['dashboard:view', 'settings:view', 'operations:select']
          end
        ) as capability
        union
        select jsonb_array_elements_text(coalesce(member.permissions -> 'capabilities', '[]'::jsonb))
      ) granted
      where capability in (
        'dashboard:view', 'workspace:seller', 'workspace:supervisor', 'crm:view', 'inbox:view',
        'erp:view', 'finance:view', 'devices:manage', 'agents:manage', 'disparos:manage',
        'campaigns:manage', 'reports:view', 'settings:view', 'users:manage', 'academy:launch',
        'clinic:launch', 'cofre:view', 'operations:select'
      )
      order by capability
    ) as capabilities
  from public.crm_empresa_members member
  join public.crm_empresas empresa on empresa.id = member.empresa_id
  where (select auth.uid()) is not null
    and member.user_id = (select auth.uid())
    and member.active
    and empresa.active
  order by empresa.name asc, empresa.id asc;
$$;

revoke all on function public.eva_my_operations() from public, anon;
grant execute on function public.eva_my_operations() to authenticated;

comment on function public.eva_my_operations() is
  'EVA.Final operation selector. Returns only active memberships of auth.uid(), with server-derived role and capabilities.';

commit;
