begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Production preflight proved all three report tables empty. Refuse to infer an
-- operation from user_id if that precondition ever changes.
alter table public.report_presets add column empresa_id uuid;
alter table public.report_shares add column empresa_id uuid;
alter table public.report_delivery_schedules add column empresa_id uuid;

do $$
begin
  if exists (select 1 from public.report_presets where empresa_id is null)
     or exists (select 1 from public.report_shares where empresa_id is null)
     or exists (select 1 from public.report_delivery_schedules where empresa_id is null) then
    raise exception 'report_operation_scope_requires_empty_legacy_tables';
  end if;
end;
$$;

alter table public.report_presets
  alter column empresa_id set not null,
  add constraint report_presets_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete cascade;
alter table public.report_shares
  alter column empresa_id set not null,
  add constraint report_shares_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete cascade;
alter table public.report_delivery_schedules
  alter column empresa_id set not null,
  add constraint report_delivery_schedules_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete cascade;

alter table public.report_presets
  drop constraint report_presets_user_id_name_key,
  add constraint report_presets_user_empresa_name_key unique (user_id, empresa_id, name),
  add constraint report_presets_id_empresa_key unique (id, empresa_id);
alter table public.report_shares
  add constraint report_shares_preset_empresa_fkey
    foreign key (preset_id, empresa_id)
    references public.report_presets(id, empresa_id) on delete cascade;
alter table public.report_delivery_schedules
  add constraint report_delivery_schedules_preset_empresa_fkey
    foreign key (preset_id, empresa_id)
    references public.report_presets(id, empresa_id) on delete cascade;

create index report_presets_empresa_updated_idx
  on public.report_presets(empresa_id, updated_at desc);
create index report_shares_empresa_created_idx
  on public.report_shares(empresa_id, created_at desc);
create index report_delivery_schedules_empresa_claim_idx
  on public.report_delivery_schedules(empresa_id, status, next_run_at)
  where status = 'active';

create or replace function private.assert_active_report_empresa()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if not exists (
    select 1 from public.crm_empresas empresa
    where empresa.id = new.empresa_id and empresa.active
  ) then
    raise exception 'active_report_empresa_required' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke all on function private.assert_active_report_empresa() from public, anon, authenticated;
grant execute on function private.assert_active_report_empresa() to service_role;

create trigger assert_report_preset_empresa
  before insert or update of empresa_id on public.report_presets
  for each row execute function private.assert_active_report_empresa();
create trigger assert_report_share_empresa
  before insert or update of empresa_id on public.report_shares
  for each row execute function private.assert_active_report_empresa();
create trigger assert_report_schedule_empresa
  before insert or update of empresa_id on public.report_delivery_schedules
  for each row execute function private.assert_active_report_empresa();

-- reports:manage is deliberately role-closed. A custom JSON capability cannot
-- grant report mutation to seller, client or campaign_approver.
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
              'reports:view', 'reports:manage', 'settings:view', 'academy:launch',
              'clinic:launch', 'cofre:view', 'operations:select'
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

drop policy if exists eva_report_presets_empresa_view on public.report_presets;
create policy eva_report_presets_empresa_view on public.report_presets
  as restrictive for select to authenticated
  using (private.user_has_empresa_capability((select auth.uid()), empresa_id, 'reports:view'));
drop policy if exists eva_report_shares_empresa_view on public.report_shares;
create policy eva_report_shares_empresa_view on public.report_shares
  as restrictive for select to authenticated
  using (private.user_has_empresa_capability((select auth.uid()), empresa_id, 'reports:view'));
drop policy if exists eva_report_schedules_empresa_view on public.report_delivery_schedules;
create policy eva_report_schedules_empresa_view on public.report_delivery_schedules
  as restrictive for select to authenticated
  using (private.user_has_empresa_capability((select auth.uid()), empresa_id, 'reports:view'));

commit;
