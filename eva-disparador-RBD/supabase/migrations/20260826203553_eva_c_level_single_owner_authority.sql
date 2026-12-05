-- Single-EVA C-Level authority.
--
-- This is additive and fail-closed. It does not activate external effects,
-- change dispatch, or grant browser access to owner administration.

begin;

create schema if not exists private;

create table if not exists private.eva_c_level_owner (
  singleton boolean primary key default true check (singleton),
  user_id uuid not null references auth.users(id) on delete restrict,
  active boolean not null default true check (active),
  appointed_at timestamptz not null default now(),
  appointed_by uuid references auth.users(id) on delete set null,
  appointment_reason text not null check (length(trim(appointment_reason)) > 0),
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  revocation_reason text,
  check (revoked_at is null and revoked_by is null and revocation_reason is null)
);

create table if not exists private.eva_c_level_owner_audit (
  id uuid primary key default gen_random_uuid(),
  owner_user_id uuid not null references auth.users(id) on delete restrict,
  active boolean not null,
  action text not null check (action in ('APPOINTED', 'REVOKED', 'REPLACED')),
  reason text not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  related_owner_user_id uuid references auth.users(id) on delete restrict,
  occurred_at timestamptz not null default now()
);

create or replace function private.eva_assert_c_level_owner_integrity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if not new.active
    or new.revoked_at is not null
    or new.revoked_by is not null
    or new.revocation_reason is not null then
    raise exception 'C-Level owner must be replaced atomically, never revoked in place'
      using errcode = '23514';
  end if;

  if not exists (
    select 1
    from public.user_roles role_assignment
    where role_assignment.user_id = new.user_id
      and role_assignment.role::text = 'c_level'
  ) then
    raise exception 'C-Level owner must retain the c_level role'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

drop trigger if exists eva_c_level_owner_integrity_trigger on private.eva_c_level_owner;
create trigger eva_c_level_owner_integrity_trigger
before insert or update on private.eva_c_level_owner
for each row execute function private.eva_assert_c_level_owner_integrity();

create or replace function private.eva_prevent_c_level_owner_role_removal()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if old.role::text = 'c_level'
    and exists (
      select 1
      from private.eva_c_level_owner owner
      where owner.singleton
        and owner.active
        and owner.user_id = old.user_id
    )
    and (tg_op = 'DELETE' or new.role::text <> 'c_level') then
    raise exception 'Replace the audited C-Level owner before removing its c_level role'
      using errcode = '23514';
  end if;
  return coalesce(new, old);
end;
$$;

drop trigger if exists eva_prevent_c_level_owner_role_removal_trigger on public.user_roles;
create trigger eva_prevent_c_level_owner_role_removal_trigger
before update or delete on public.user_roles
for each row execute function private.eva_prevent_c_level_owner_role_removal();

create or replace function private.eva_c_level_owner_audit_event()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if tg_op = 'INSERT' then
    insert into private.eva_c_level_owner_audit(owner_user_id, active, action, reason, actor_user_id)
    values (new.user_id, new.active, 'APPOINTED', new.appointment_reason, new.appointed_by);
  elsif old.user_id is distinct from new.user_id then
    insert into private.eva_c_level_owner_audit(
      owner_user_id, active, action, reason, actor_user_id, related_owner_user_id
    ) values (
      old.user_id, false, 'REVOKED', new.appointment_reason, new.appointed_by, new.user_id
    ), (
      new.user_id, true, 'REPLACED', new.appointment_reason, new.appointed_by, old.user_id
    );
  end if;
  return new;
end;
$$;

drop trigger if exists eva_c_level_owner_audit_trigger on private.eva_c_level_owner;
create trigger eva_c_level_owner_audit_trigger
after insert or update on private.eva_c_level_owner
for each row execute function private.eva_c_level_owner_audit_event();

do $$
declare
  v_owner_user_id uuid;
  v_owner_count integer;
begin
  select count(distinct position.user_id), min(position.user_id::text)::uuid
    into v_owner_count, v_owner_user_id
  from private.eva_org_positions position
  join public.user_roles role_assignment
    on role_assignment.user_id = position.user_id
   and role_assignment.role::text = 'c_level'
  join public.crm_empresa_members membership
    on membership.empresa_id = position.empresa_id
   and membership.user_id = position.user_id
   and membership.active
  where position.position_key = 'ceo'
    and position.capability_template_key = 'ceo_full'
    and position.active
    and position.active_from <= current_date
    and (position.active_until is null or position.active_until >= current_date);

  if not exists (select 1 from private.eva_c_level_owner) then
    if v_owner_count = 1 then
      insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
      values (true, v_owner_user_id, true, v_owner_user_id, 'Initial single-EVA owner reconciliation');
    end if;
  end if;
end;
$$;

create or replace function private.eva_is_c_level_owner(p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and exists (
      select 1
      from private.eva_c_level_owner owner
      join public.user_roles role_assignment
        on role_assignment.user_id = owner.user_id
       and role_assignment.role::text = 'c_level'
      where owner.singleton
        and owner.active
        and owner.user_id = p_user_id
    );
$$;

revoke all on table private.eva_c_level_owner from public, anon, authenticated;
revoke all on table private.eva_c_level_owner_audit from public, anon, authenticated;
revoke all on function private.eva_is_c_level_owner(uuid) from public, anon, authenticated;
revoke all on function private.eva_assert_c_level_owner_integrity() from public, anon, authenticated;
revoke all on function private.eva_prevent_c_level_owner_role_removal() from public, anon, authenticated;

create or replace function private.eva_effective_capabilities(p_empresa_id uuid, p_user_id uuid)
returns text[]
language sql
security definer
set search_path = pg_catalog, public, private
as $$
with owner_caps(capability) as (
  select '*' where private.eva_is_c_level_owner(p_user_id)
), role_caps(capability) as (
  select 'sales.workspace.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller'))
  union all select 'sales.claim' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'sales.followup.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'sales.proposal.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='seller')
  union all select 'sales.pipeline.manage' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='seller')
  union all select 'goals.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller','franchise_manager'))
  union all select 'franchise.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.finance.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.bi.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'goals.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'executive.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'org.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'finance.management.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'finance.dre.read' where private.eva_is_c_level_owner(p_user_id)
  union all select 'bi.executive.read' where private.eva_is_c_level_owner(p_user_id)
), template_caps(capability) as (
  select capability
  from private.eva_org_positions position
  join private.eva_capability_templates template
    on template.template_key=position.capability_template_key and template.active
  cross join lateral unnest(template.capabilities) capability
  where position.empresa_id=p_empresa_id and position.user_id=p_user_id and position.active
    and position.active_from <= current_date and (position.active_until is null or position.active_until>=current_date)
    and capability <> '*'
), grants(capability) as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='grant' and capability <> '*'
), denies(capability) as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='deny' and capability <> '*'
), all_caps as (
  select capability from owner_caps
  union select capability from role_caps
  union select capability from template_caps
  union select capability from grants
)
select coalesce(
  array_agg(distinct capability order by capability)
    filter (where capability not in(select capability from denies)),
  '{}'::text[]
)
from all_caps;
$$;

comment on function private.eva_effective_capabilities(uuid,uuid) is
'EVA capability authority. Wildcard belongs only to the single audited C-Level owner; legacy templates and overrides cannot mint it.';

create or replace function private.eva_command_actor_is_clevel(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_is_c_level_owner(p_user_id);
$$;

revoke all on function private.eva_command_actor_is_clevel(uuid) from public, anon, authenticated;

create or replace function public.eva_my_runtime_context(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_roles text[]; v_positions text[]; v_caps text[]; v_units uuid[]; v_flags jsonb;
  v_owner_c_level boolean;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not exists(select 1 from public.crm_empresa_members m join public.crm_empresas e on e.id=m.empresa_id where m.empresa_id=p_empresa_id and m.user_id=v_user and m.active and e.active) then raise exception 'Operacao nao autorizada' using errcode='42501'; end if;
  select coalesce(array_agg(role::text order by role::text),'{}') into v_roles from public.user_roles where user_id=v_user;
  select coalesce(array_agg(distinct position_key order by position_key),'{}') into v_positions from private.eva_org_positions where empresa_id=p_empresa_id and user_id=v_user and active and active_from<=current_date and (active_until is null or active_until>=current_date);
  v_owner_c_level:=private.eva_is_c_level_owner(v_user);
  v_caps:=private.eva_effective_capabilities(p_empresa_id,v_user);
  select coalesce(array_agg(distinct u.id order by u.id),'{}'::uuid[]) into v_units
  from private.eva_business_units u
  where u.empresa_id=p_empresa_id and u.active and (
    '*'=any(v_caps) or 'franchise.read.all'=any(v_caps) or 'finance.units.read'=any(v_caps)
    or u.franchise_owner_user_id=v_user or u.supervisor_user_id=v_user
    or exists(select 1 from public.commercial_team_members tm where tm.team_id=u.source_commercial_team_id and tm.seller_user_id=v_user and tm.active)
  );
  select coalesce(jsonb_object_agg(d.flag_key,
    case
      when not coalesce(o.enabled,d.enabled) then false
      when o.empresa_id is null then d.enabled
      when jsonb_array_length(coalesce(o.config->'allowed_user_ids','[]'::jsonb))=0
       and jsonb_array_length(coalesce(o.config->'allowed_position_keys','[]'::jsonb))=0
       and jsonb_array_length(coalesce(o.config->'allowed_business_unit_ids','[]'::jsonb))=0 then true
      when (o.config->'allowed_user_ids') ? v_user::text then true
      when exists(select 1 from unnest(v_positions) p where (o.config->'allowed_position_keys') ? p) then true
      when exists(select 1 from unnest(v_units) u where (o.config->'allowed_business_unit_ids') ? u::text) then true
      else false
    end
  ),'{}'::jsonb) into v_flags
  from private.eva_feature_flag_defaults d left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id;

  return jsonb_build_object('userId',v_user,'empresaId',p_empresa_id,'roles',v_roles,'positionKeys',v_positions,'capabilities',v_caps,'businessUnitIds',v_units,'primaryBusinessUnitId',case when cardinality(v_units)>0 then v_units[1] else null end,'featureFlags',v_flags,'ownerCLevel',v_owner_c_level);
end;
$$;

revoke all on function public.eva_my_runtime_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_my_runtime_context(uuid) to authenticated;

create or replace function private.eva_eden_can_read(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_is_member(p_empresa_id, auth.uid())
    and private.eva_is_c_level_owner(auth.uid());
$$;

create or replace function private.eva_eden_can_manage(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_eden_can_read(p_empresa_id);
$$;

revoke all on function private.eva_eden_can_read(uuid) from public, anon;
revoke all on function private.eva_eden_can_manage(uuid) from public, anon;
grant execute on function private.eva_eden_can_read(uuid) to authenticated, service_role;
grant execute on function private.eva_eden_can_manage(uuid) to authenticated, service_role;

commit;
