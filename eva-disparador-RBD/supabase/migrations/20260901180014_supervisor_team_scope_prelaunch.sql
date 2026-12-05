-- Pre-launch supervisor scope.
--
-- The commercial-team graph is the only source of supervisor scope. This
-- migration deliberately creates no new table, queue, command, or override:
-- it exposes read-only capabilities only while an active supervisor role has
-- an active company membership and at least one active assigned team.

begin;

create or replace function private.eva_supervised_team_ids(
  p_empresa_id uuid,
  p_user_id uuid
)
returns uuid[]
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select coalesce(array_agg(team.id order by team.id), '{}'::uuid[])
  from public.commercial_teams team
  where p_user_id is not null
    and private.eva_is_member(p_empresa_id, p_user_id)
    and team.empresa_id = p_empresa_id
    and team.supervisor_user_id = p_user_id
    and team.active;
$$;

create or replace function private.eva_has_supervised_team(
  p_empresa_id uuid,
  p_user_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select cardinality(private.eva_supervised_team_ids(p_empresa_id, p_user_id)) > 0;
$$;

revoke all on function private.eva_supervised_team_ids(uuid, uuid)
  from public, anon, authenticated;
revoke all on function private.eva_has_supervised_team(uuid, uuid)
  from public, anon, authenticated;

-- Preserve the existing team policy, but do not let a stale team assignment
-- outlive the supervisor's active company membership.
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
        or team.manager_user_id = (select auth.uid())
        or team.franchise_user_id = (select auth.uid())
        or exists (
          select 1
          from public.crm_empresa_members member
          where member.empresa_id = team.empresa_id
            and member.user_id = (select auth.uid())
            and member.active
            and member.role in ('admin', 'operator')
        )
        or private.has_role((select auth.uid()), 'admin'::public.app_role)
      )
  );
$$;

create or replace function private.eva_effective_capabilities(p_empresa_id uuid, p_user_id uuid)
returns text[]
language sql
security definer
set search_path = pg_catalog, private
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
  union all select 'supervision.workspace.read'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='supervisor')
      and private.eva_has_supervised_team(p_empresa_id, p_user_id)
  union all select 'supervision.team.read'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='supervisor')
      and private.eva_has_supervised_team(p_empresa_id, p_user_id)
  union all select 'supervision.results.read'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='supervisor')
      and private.eva_has_supervised_team(p_empresa_id, p_user_id)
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
  'EVA capability authority. Supervisor read capabilities require an active supervisor role, company membership, and assigned active commercial team; overrides never grant team scope.';

create or replace function public.eva_supervisor_commercial_summary(
  p_empresa_id uuid,
  p_period_month date default date_trunc('month', current_date)::date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_user uuid := auth.uid();
  v_team_ids uuid[];
  v_teams jsonb;
  v_sellers jsonb;
  v_actual bigint;
begin
  if v_user is null
     or not private.eva_has_capability(p_empresa_id, 'supervision.results.read', v_user) then
    raise exception 'Sem acesso supervisor' using errcode = '42501';
  end if;

  v_team_ids := private.eva_supervised_team_ids(p_empresa_id, v_user);
  if cardinality(v_team_ids) = 0 then
    raise exception 'Supervisor sem equipe ativa' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', team.id, 'name', team.name) order by team.name, team.id), '[]'::jsonb)
    into v_teams
  from public.commercial_teams team
  where team.id = any(v_team_ids);

  with scoped_sellers as (
    select distinct member.seller_user_id
    from public.commercial_team_members member
    where member.team_id = any(v_team_ids)
      and member.active
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'userId', seller.seller_user_id,
    'name', coalesce(profile.name, profile.email, seller.seller_user_id::text),
    'openLeads', (
      select count(*)
      from public.crm_leads lead
      where lead.empresa_id = p_empresa_id
        and lead.assigned_seller_id = seller.seller_user_id
        and lead.lifecycle_status = 'active'
    ),
    'productionCents', (
      select coalesce(sum(round(coalesce(lead.value, 0) * 100))::bigint, 0)
      from public.crm_leads lead
      where lead.empresa_id = p_empresa_id
        and lead.assigned_seller_id = seller.seller_user_id
        and lead.lifecycle_status = 'converted'
        and lead.updated_at >= p_period_month
        and lead.updated_at < (p_period_month + interval '1 month')
    )
  ) order by coalesce(profile.name, profile.email, seller.seller_user_id::text)), '[]'::jsonb)
    into v_sellers
  from scoped_sellers seller
  left join public.profiles profile on profile.id = seller.seller_user_id;

  with scoped_sellers as (
    select distinct member.seller_user_id
    from public.commercial_team_members member
    where member.team_id = any(v_team_ids)
      and member.active
  )
  select coalesce(sum(round(coalesce(lead.value, 0) * 100))::bigint, 0)
    into v_actual
  from public.crm_leads lead
  join scoped_sellers seller on seller.seller_user_id = lead.assigned_seller_id
  where lead.empresa_id = p_empresa_id
    and lead.lifecycle_status = 'converted'
    and lead.updated_at >= p_period_month
    and lead.updated_at < (p_period_month + interval '1 month');

  return jsonb_build_object(
    'teams', v_teams,
    'teamCount', cardinality(v_team_ids),
    'periodMonth', p_period_month,
    'targetCents', 0,
    'actualCents', v_actual,
    'attainmentPercent', 0,
    'sellers', v_sellers,
    'externalEffects', false
  );
end;
$$;

create or replace function public.eva_supervisor_customer_list(
  p_empresa_id uuid,
  p_limit integer default 100,
  p_cursor timestamptz default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_user uuid := auth.uid();
  v_team_ids uuid[];
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 100);
  v_rows jsonb;
  v_next_cursor timestamptz;
begin
  if v_user is null
     or not private.eva_has_capability(p_empresa_id, 'supervision.team.read', v_user) then
    raise exception 'Sem acesso clientes da equipe' using errcode = '42501';
  end if;

  v_team_ids := private.eva_supervised_team_ids(p_empresa_id, v_user);
  if cardinality(v_team_ids) = 0 then
    raise exception 'Supervisor sem equipe ativa' using errcode = '42501';
  end if;

  with scoped_sellers as (
    select distinct member.seller_user_id
    from public.commercial_team_members member
    where member.team_id = any(v_team_ids)
      and member.active
  ), page as (
    select lead.id,
      lead.contact_name,
      lead.contact_number,
      lead.primary_email,
      lead.assigned_seller_id,
      lead.lifecycle_status,
      lead.value,
      lead.next_action_at,
      lead.updated_at,
      profile.name as seller_name
    from public.crm_leads lead
    join scoped_sellers seller on seller.seller_user_id = lead.assigned_seller_id
    left join public.profiles profile on profile.id = lead.assigned_seller_id
    where lead.empresa_id = p_empresa_id
      and (p_cursor is null or lead.updated_at < p_cursor)
    order by lead.updated_at desc, lead.id desc
    limit v_limit
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', page.id,
      'contactName', page.contact_name,
      'contactNumber', page.contact_number,
      'primaryEmail', page.primary_email,
      'assignedSellerId', page.assigned_seller_id,
      'assignedSellerName', page.seller_name,
      'lifecycleStatus', page.lifecycle_status,
      'value', page.value,
      'nextActionAt', page.next_action_at,
      'updatedAt', page.updated_at
    ) order by page.updated_at desc, page.id desc), '[]'::jsonb),
    min(page.updated_at)
  into v_rows, v_next_cursor
  from page;

  return jsonb_build_object(
    'customers', v_rows,
    'nextCursor', v_next_cursor,
    'externalEffects', false
  );
end;
$$;

create or replace function public.eva_customer_360(p_empresa_id uuid, p_customer_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_user uuid := auth.uid();
  v_customer jsonb;
  v_aliases jsonb;
  v_events jsonb;
  v_records jsonb;
  v_assigned_seller_id uuid;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id, v_user) then
    raise exception 'Customer360 access denied' using errcode = '42501';
  end if;

  select lead.assigned_seller_id, to_jsonb(lead)
    into v_assigned_seller_id, v_customer
  from public.crm_leads lead
  where lead.id = p_customer_id
    and lead.empresa_id = p_empresa_id;

  if v_customer is null then
    raise exception 'Customer not found' using errcode = '22023';
  end if;

  if not (
    private.eva_is_c_level_owner(v_user)
    or (
      v_assigned_seller_id = v_user
      and private.eva_has_capability(p_empresa_id, 'sales.workspace.read', v_user)
    )
    or (
      private.eva_has_capability(p_empresa_id, 'supervision.team.read', v_user)
      and exists (
        select 1
        from public.commercial_team_members member
        where member.team_id = any(private.eva_supervised_team_ids(p_empresa_id, v_user))
          and member.seller_user_id = v_assigned_seller_id
          and member.active
      )
    )
  ) then
    raise exception 'Customer360 access denied' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(to_jsonb(alias) order by alias.created_at desc), '[]'::jsonb)
    into v_aliases
  from public.eva_customer_identity_aliases alias
  where alias.empresa_id = p_empresa_id
    and alias.customer_id = p_customer_id
    and alias.active;

  select coalesce(jsonb_agg(to_jsonb(event) order by event.occurred_at desc), '[]'::jsonb)
    into v_events
  from (
    select *
    from public.eva_event_ledger
    where empresa_id = p_empresa_id
      and aggregate_id = p_customer_id
    order by occurred_at desc
    limit 100
  ) event;

  select coalesce(jsonb_agg(to_jsonb(record) order by record.updated_at desc), '[]'::jsonb)
    into v_records
  from (
    select *
    from public.eva_operational_records
    where empresa_id = p_empresa_id
      and customer_id = p_customer_id
    order by updated_at desc
    limit 100
  ) record;

  return jsonb_build_object(
    'customer', v_customer,
    'aliases', v_aliases,
    'timeline', v_events,
    'relatedRecords', v_records,
    'externalEffects', false
  );
end;
$$;

revoke all on function public.eva_supervisor_commercial_summary(uuid, date)
  from public, anon, authenticated;
revoke all on function public.eva_supervisor_customer_list(uuid, integer, timestamptz)
  from public, anon, authenticated;
revoke all on function public.eva_customer_360(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_supervisor_commercial_summary(uuid, date) to authenticated;
grant execute on function public.eva_supervisor_customer_list(uuid, integer, timestamptz) to authenticated;
grant execute on function public.eva_customer_360(uuid, uuid) to authenticated;

comment on function public.eva_supervisor_commercial_summary(uuid, date) is
  'Read-only commercial summary limited to the caller active supervised teams. No finance, command, queue, provider, or external effects.';
comment on function public.eva_supervisor_customer_list(uuid, integer, timestamptz) is
  'Read-only, bounded customer list limited to sellers in the caller active supervised teams.';

commit;
