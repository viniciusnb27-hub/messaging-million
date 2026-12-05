-- Forward-only Seller/Supervisor release after production history reached
-- 20260901214810_salvy_foundation_fail_closed.
--
-- It deliberately supersedes earlier, dated candidates without changing remote
-- migration history. No provider, queue, finance authority, or external effect
-- is enabled by this migration.
begin;

do $$
begin
  if to_regclass('public.commercial_teams') is null
     or to_regclass('public.commercial_team_members') is null
     or to_regclass('public.crm_leads') is null
     or to_regclass('public.conversations') is null
     or to_regclass('public.eva_reason_codes') is null
     or to_regclass('public.eva_event_ledger') is null then
    raise exception 'seller/supervisor forward release prerequisites are unavailable'
      using errcode = '55000';
  end if;
end;
$$;

-- Governed human/AI conversation control. Browser writes must not decide this state.

create table if not exists public.eva_conversation_control_receipts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  human_owner_id uuid not null references auth.users(id) on delete restrict,
  control_mode text not null check (control_mode in ('HUMAN', 'AI')),
  reason_code text not null references public.eva_reason_codes(code),
  summary text,
  outcome_code text,
  next_action text,
  customer_expectation text,
  idempotency_key text not null,
  created_at timestamptz not null default now(),
  unique (empresa_id, conversation_id, idempotency_key)
);

alter table public.eva_conversation_control_receipts enable row level security;
revoke all on public.eva_conversation_control_receipts from public, anon, authenticated;
grant select on public.eva_conversation_control_receipts to authenticated;

drop policy if exists eva_conversation_control_receipts_read on public.eva_conversation_control_receipts;
create policy eva_conversation_control_receipts_read on public.eva_conversation_control_receipts
  for select to authenticated
  using (
    human_owner_id = (select auth.uid())
    or exists (
      select 1
      from public.conversations c
      where c.id = conversation_id
        and c.device_id is not null
        and private.user_can_access_device((select auth.uid()), c.device_id)
    )
  );

insert into public.eva_reason_codes(code, domain, title, risk_class)
values
  ('CONVERSATION_TAKEOVER', 'CONVERSATION', 'Tomada de controle humano', 'HIGH'),
  ('CONVERSATION_RETURN_TO_AI', 'CONVERSATION', 'Retorno de conversa para EVA', 'HIGH')
on conflict (code) do update set active = true;

create or replace function private.eva_guard_conversation_control_write()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if (new.agent_paused is distinct from old.agent_paused or new.paused_by is distinct from old.paused_by)
    and auth.role() <> 'service_role'
    and current_setting('app.eva_conversation_control_write', true) <> 'on' then
    raise exception 'Conversation control must use governed command' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists eva_guard_conversation_control_write on public.conversations;
create trigger eva_guard_conversation_control_write
  before update of agent_paused, paused_by on public.conversations
  for each row execute function private.eva_guard_conversation_control_write();

create or replace function public.eva_conversation_takeover(
  p_conversation_id uuid,
  p_reason_code text,
  p_note text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null then
    raise exception 'Authenticated actor and idempotency key are required' using errcode = '42501';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.user_can_access_device(v_actor, v_conversation.device_id) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'HUMAN',
    coalesce(nullif(trim(p_reason_code), ''), 'CONVERSATION_TAKEOVER'), nullif(trim(p_note), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  update public.conversations set agent_paused = true, paused_by = 'human' where id = p_conversation_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.human_takeover', v_receipt.reason_code,
    jsonb_build_object('receipt_id', v_receipt.id, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'HUMAN', 'externalEffects', false);
end;
$$;

create or replace function public.eva_conversation_return_to_ai(
  p_conversation_id uuid,
  p_summary text,
  p_outcome_code text,
  p_next_action text,
  p_customer_expectation text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
  v_human_owner_id uuid;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null
    or nullif(trim(p_summary), '') is null or nullif(trim(p_outcome_code), '') is null
    or nullif(trim(p_next_action), '') is null then
    raise exception 'Return-to-AI evidence and idempotency key are required' using errcode = '22023';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.user_can_access_device(v_actor, v_conversation.device_id) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  if v_conversation.agent_paused is not true then raise exception 'Conversation is not under human control' using errcode = '409'; end if;
  select human_owner_id into v_human_owner_id
    from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id
      and conversation_id = p_conversation_id
      and control_mode = 'HUMAN'
    order by created_at desc
    limit 1;
  if v_human_owner_id is distinct from v_actor then
    raise exception 'Only the current human owner can return this conversation to EVA' using errcode = '42501';
  end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, outcome_code, next_action, customer_expectation, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'AI', 'CONVERSATION_RETURN_TO_AI', trim(p_summary), trim(p_outcome_code), trim(p_next_action), nullif(trim(p_customer_expectation), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  update public.conversations set agent_paused = false, paused_by = 'none' where id = p_conversation_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.returned_to_ai', 'CONVERSATION_RETURN_TO_AI',
    jsonb_build_object('receipt_id', v_receipt.id, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'AI', 'externalEffects', false);
end;
$$;

create or replace function public.eva_conversation_human_send_allowed(p_conversation_id uuid)
returns boolean
language sql
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1 from public.conversations c
    where c.id = p_conversation_id
      and c.agent_paused is true
      and c.device_id is not null
      and private.user_can_access_device((select auth.uid()), c.device_id)
  );
$$;

revoke all on function public.eva_conversation_takeover(uuid, text, text, text) from public, anon;
revoke all on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) from public, anon;
revoke all on function public.eva_conversation_human_send_allowed(uuid) from public, anon;
grant execute on function public.eva_conversation_takeover(uuid, text, text, text) to authenticated;
grant execute on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) to authenticated;
grant execute on function public.eva_conversation_human_send_allowed(uuid) to authenticated;

-- Pre-launch supervisor scope.
--
-- The commercial-team graph is the only source of supervisor scope. This
-- migration deliberately creates no new table, queue, command, or override:
-- it exposes read-only capabilities only while an active supervisor role has
-- an active company membership and at least one active assigned team.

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

comment on function public.eva_supervisor_commercial_summary(uuid, date) is
  'Read-only commercial summary limited to the caller active supervised teams. No finance, command, queue, provider, or external effects.';
comment on function public.eva_supervisor_customer_list(uuid, integer, timestamptz) is
  'Read-only, bounded customer list limited to sellers in the caller active supervised teams.';

-- Customer360 scope hardening for the supervisor first-access release.
--
-- This is deliberately additive: it preserves the existing commercial-team
-- source of truth and existing read-model names while closing scope bypasses
-- across the three Customer360 reads. It creates no command, queue, provider
-- dispatch, finance authority, or external side effect.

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
    and exists (
      select 1
      from public.user_roles role_assignment
      where role_assignment.user_id = p_user_id
        and role_assignment.role = 'supervisor'::public.app_role
    )
    and team.empresa_id = p_empresa_id
    and team.supervisor_user_id = p_user_id
    and team.active;
$$;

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
            and member.role in ('admin', 'operator')
        )
        or private.has_role((select auth.uid()), 'admin'::public.app_role)
      )
  );
$$;

revoke all on function private.commercial_team_can_view(uuid)
  from public, anon, authenticated;
grant execute on function private.commercial_team_can_view(uuid) to authenticated;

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
    and capability <> 'supervision'
    and capability not like 'supervision.%'
), grants(capability) as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='grant' and capability <> '*'
    and capability <> 'supervision'
    and capability not like 'supervision.%'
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
  'EVA capability authority. Only the active supervisor role with an active company membership and assigned active commercial team derives supervision reads; templates and overrides may deny but never grant supervision scope.';

create or replace function private.eva_can_read_customer360(
  p_empresa_id uuid,
  p_customer_id uuid,
  p_user_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select p_user_id is not null
    and private.eva_is_member(p_empresa_id, p_user_id)
    and exists (
      select 1
      from public.crm_leads lead
      where lead.empresa_id = p_empresa_id
        and lead.id = p_customer_id
        and (
          private.eva_is_c_level_owner(p_user_id)
          or (
            lead.assigned_seller_id = p_user_id
            and private.eva_has_capability(p_empresa_id, 'sales.workspace.read', p_user_id)
          )
          or (
            private.eva_has_capability(p_empresa_id, 'supervision.team.read', p_user_id)
            and exists (
              select 1
              from public.commercial_team_members member
              where member.team_id = any(private.eva_supervised_team_ids(p_empresa_id, p_user_id))
                and member.seller_user_id = lead.assigned_seller_id
                and member.active
            )
          )
        )
    );
$$;

revoke all on function private.eva_can_read_customer360(uuid, uuid, uuid)
  from public, anon, authenticated;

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
    'name', coalesce(profile.name, 'Vendedora da equipe'),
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
  ) order by coalesce(profile.name, 'Vendedora da equipe'), seller.seller_user_id), '[]'::jsonb)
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
      'name', coalesce(page.contact_name, 'Cliente'),
      'sellerUserId', page.assigned_seller_id,
      'sellerName', coalesce(page.seller_name, 'Vendedora da equipe'),
      'lifecycleStatus', page.lifecycle_status,
      'opportunityValueCents', case
        when page.value is null then null
        else round(page.value * 100)::bigint
      end,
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
  v_events jsonb;
  v_records jsonb;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id, v_user) then
    raise exception 'Customer360 access denied' using errcode = '42501';
  end if;

  if not private.eva_can_read_customer360(p_empresa_id, p_customer_id, v_user) then
    raise exception 'Customer360 access denied' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'id', lead.id,
    'name', coalesce(lead.contact_name, 'Cliente'),
    'sellerUserId', lead.assigned_seller_id,
    'lifecycleStatus', lead.lifecycle_status,
    'opportunityValueCents', case
      when lead.value is null then null
      else round(lead.value * 100)::bigint
    end,
    'nextActionAt', lead.next_action_at,
    'updatedAt', lead.updated_at
  )
    into v_customer
  from public.crm_leads lead
  where lead.id = p_customer_id
    and lead.empresa_id = p_empresa_id;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', event.id,
      'event_type', event.event_type,
      'reason_code', event.reason_code,
      'occurred_at', event.occurred_at
    ) order by event.occurred_at desc, event.id desc), '[]'::jsonb)
    into v_events
  from (
    select ledger.id, ledger.event_type, ledger.reason_code, ledger.occurred_at
    from public.eva_event_ledger ledger
    where ledger.empresa_id = p_empresa_id
      and ledger.aggregate_id = p_customer_id
    order by ledger.occurred_at desc, ledger.id desc
    limit 100
  ) event;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', record.id,
      'title', 'Registro operacional',
      'record_type', record.record_type,
      'status', record.status,
      'due_at', record.due_at,
      'updated_at', record.updated_at
    ) order by record.updated_at desc, record.id desc), '[]'::jsonb)
    into v_records
  from (
    select operational.id, operational.record_type, operational.status, operational.due_at, operational.updated_at
    from public.eva_operational_records operational
    where operational.empresa_id = p_empresa_id
      and operational.customer_id = p_customer_id
    order by operational.updated_at desc, operational.id desc
    limit 100
  ) record;

  return jsonb_build_object(
    'customer', v_customer,
    'timeline', v_events,
    'relatedRecords', v_records,
    'externalEffects', false
  );
end;
$$;

create or replace function public.eva_customer_360_current_moment(
  p_empresa_id uuid,
  p_customer_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_user uuid := auth.uid();
  v_lead record;
  v_message jsonb;
  v_message_at timestamptz;
  v_delivery jsonb;
  v_delivery_at timestamptz;
  v_handoff jsonb;
  v_handoff_at timestamptz;
  v_handoff_authority_available boolean := to_regclass('public.agent_handoff_jobs') is not null;
  v_payment jsonb;
  v_payment_at timestamptz;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id, v_user) then
    raise exception 'Customer360 Current Moment access denied' using errcode = '42501';
  end if;

  if not private.eva_can_read_customer360(p_empresa_id, p_customer_id, v_user) then
    raise exception 'Customer360 Current Moment access denied' using errcode = '42501';
  end if;

  select
    lead.id,
    lead.conversation_id,
    lead.updated_at,
    lead.lifecycle_status,
    lead.pipeline_id,
    lead.stage_id,
    lead.assigned_seller_id,
    lead.next_action_at
  into v_lead
  from public.crm_leads lead
  where lead.id = p_customer_id
    and lead.empresa_id = p_empresa_id;

  -- The moment deliberately contains state/provenance, never message content,
  -- media URLs, phone numbers, aliases, clinical data, or provider payloads.
  if v_lead.conversation_id is not null then
    select
      jsonb_build_object('messageId', message.id, 'role', message.role, 'createdAt', message.created_at),
      message.created_at
    into v_message, v_message_at
    from public.messages message
    join public.conversations conversation on conversation.id = message.conversation_id
    where message.conversation_id = v_lead.conversation_id
      and conversation.empresa_id = p_empresa_id
    order by message.created_at desc, message.id desc
    limit 1;

    if v_handoff_authority_available then
      execute $handoff$
        select
          jsonb_build_object(
            'handoffId', handoff.id,
            'status', handoff.status,
            'triggerSource', handoff.trigger_source,
            'createdAt', handoff.created_at,
            'completedAt', handoff.completed_at
          ),
          greatest(handoff.updated_at, handoff.created_at)
        from public.agent_handoff_jobs handoff
        where handoff.empresa_id = $1
          and handoff.conversation_id = $2
        order by greatest(handoff.updated_at, handoff.created_at) desc, handoff.id desc
        limit 1
      $handoff$
      into v_handoff, v_handoff_at
      using p_empresa_id, v_lead.conversation_id;
    end if;
  end if;

  select
    jsonb_build_object(
      'eventType', event.event_type,
      'channel', event.channel,
      'occurredAt', event.occurred_at
    ),
    event.occurred_at
  into v_delivery, v_delivery_at
  from public.crm_campaign_delivery_events event
  where event.empresa_id = p_empresa_id
    and event.lead_id = v_lead.id
  order by event.occurred_at desc, event.id desc
  limit 1;

  select
    jsonb_build_object(
      'paymentStatus', payment.status,
      'paidAt', payment.paid_at,
      'contractStatus', contract.status,
      'contractActivatedAt', contract.activated_at
    ),
    greatest(
      coalesce(payment.updated_at, payment.created_at),
      coalesce(contract.updated_at, contract.created_at)
    )
  into v_payment, v_payment_at
  from public.eva_finance_contracts contract
  left join public.eva_finance_installments installment
    on installment.contract_id = contract.id
   and installment.empresa_id = p_empresa_id
  left join public.eva_finance_payments payment
    on payment.installment_id = installment.id
   and payment.empresa_id = p_empresa_id
  where contract.empresa_id = p_empresa_id
    and contract.source_lead_id = v_lead.id
  order by coalesce(payment.updated_at, payment.created_at, contract.updated_at, contract.created_at) desc,
           contract.id desc
  limit 1;

  return jsonb_build_object(
    'snapshotClass', 'EVA_CUSTOMER360_CURRENT_MOMENT',
    'mode', 'SHADOW_READ_ONLY',
    'empresaId', p_empresa_id,
    'customerId', v_lead.id,
    'generatedAt', now(),
    'currentMoment', jsonb_build_object(
      'crm', private.eva_crm_shadow_observation(
        'crm_leads',
        v_lead.updated_at,
        jsonb_build_object(
          'lifecycleStatus', v_lead.lifecycle_status,
          'pipelineId', v_lead.pipeline_id,
          'stageId', v_lead.stage_id,
          'assignedSellerId', v_lead.assigned_seller_id,
          'nextActionAt', v_lead.next_action_at
        )
      ),
      'conversation', private.eva_crm_shadow_observation(
        'messages',
        v_message_at,
        v_message,
        case when v_lead.conversation_id is null then 'NO_CONVERSATION_LINKED' end
      ),
      'delivery', private.eva_crm_shadow_observation(
        'crm_campaign_delivery_events',
        v_delivery_at,
        v_delivery,
        case when v_delivery is null then 'NO_DELIVERY_OBSERVATION' end
      ),
      'handoff', private.eva_crm_shadow_observation(
        'agent_handoff_jobs',
        v_handoff_at,
        v_handoff,
        case
          when v_lead.conversation_id is null then 'NO_CONVERSATION_LINKED'
          when not v_handoff_authority_available then 'HANDOFF_AUTHORITY_UNAVAILABLE'
          when v_handoff is null then 'NO_HANDOFF_OBSERVATION'
        end
      ),
      'paymentActivation', private.eva_crm_shadow_observation(
        'eva_finance_contracts/eva_finance_payments',
        v_payment_at,
        v_payment,
        case when v_payment is null then 'NO_PAYMENT_OR_ACTIVATION_OBSERVATION' end
      )
    ),
    'externalEffects', false
  );
end;
$$;

create or replace function public.eva_next_best_action_proposals(
  p_empresa_id uuid,
  p_customer_id uuid default null,
  p_limit integer default 50
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_user uuid := auth.uid();
  v_proposals jsonb;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id, v_user) then
    raise exception 'Next Best Action access denied' using errcode = '42501';
  end if;

  if p_customer_id is not null
     and not private.eva_can_read_customer360(p_empresa_id, p_customer_id, v_user) then
    raise exception 'Next Best Action access denied' using errcode = '42501';
  end if;

  -- This is intentionally a proposal-only composer. It reads existing Action
  -- Center rows and canonical next-action fields but never inserts, updates,
  -- submits or approves a Command Bus record.
  select coalesce(jsonb_agg(proposal order by (proposal->>'priorityRank')::integer desc, proposal->>'deadline' nulls last), '[]'::jsonb)
  into v_proposals
  from (
    select proposal
    from (
      select jsonb_build_object(
        'proposalId', 'action-item:' || item.id::text,
        'proposalType', 'EXISTING_ACTION_ITEM',
        'customerId', item.source_id,
        'reason', 'Existing action item requires review.',
        'reasonCode', 'EXISTING_ACTION_REQUIRES_REVIEW',
        'priority', item.priority,
        'priorityRank', case item.priority when 'CRITICAL' then 4 when 'HIGH' then 3 when 'NORMAL' then 2 else 1 end,
        'deadline', item.due_at,
        'ownerUserId', item.owner_user_id,
        'confidence', 'VERIFIED',
        'source', jsonb_build_object('authority', 'eva_action_items', 'sourceId', item.id),
        'policyState', 'EXISTING_ACTION_REQUIRES_COMMAND_BUS_FOR_MUTATION',
        'mode', 'SHADOW_READ_ONLY',
        'externalEffects', false
      ) as proposal
      from public.eva_action_items item
      where item.empresa_id = p_empresa_id
        and item.status in ('OPEN', 'IN_PROGRESS', 'BLOCKED')
        and (p_customer_id is null or item.source_id = p_customer_id)
        and exists (
          select 1
          from public.crm_leads lead
          where lead.empresa_id = p_empresa_id
            and lead.id = item.source_id
            and private.eva_can_read_customer360(p_empresa_id, lead.id, v_user)
        )

      union all

      select jsonb_build_object(
        'proposalId', 'crm-next-action:' || lead.id::text,
        'proposalType', 'CRM_NEXT_ACTION_REVIEW',
        'customerId', lead.id,
        'reason', 'Canonical CRM next action is due or scheduled for review.',
        'priority', case when lead.next_action_at <= now() then 'HIGH' else 'NORMAL' end,
        'priorityRank', case when lead.next_action_at <= now() then 3 else 2 end,
        'deadline', lead.next_action_at,
        'ownerUserId', lead.assigned_seller_id,
        'confidence', 'VERIFIED',
        'source', jsonb_build_object('authority', 'crm_leads', 'sourceId', lead.id),
        'policyState', 'PROPOSAL_ONLY_COMMAND_BUS_REQUIRED',
        'mode', 'SHADOW_READ_ONLY',
        'externalEffects', false
      )
      from public.crm_leads lead
      where lead.empresa_id = p_empresa_id
        and lead.lifecycle_status = 'active'
        and lead.next_action_at is not null
        and (p_customer_id is null or lead.id = p_customer_id)
        and private.eva_can_read_customer360(p_empresa_id, lead.id, v_user)
    ) candidate
    order by (proposal->>'priorityRank')::integer desc, proposal->>'deadline' nulls last
    limit least(greatest(coalesce(p_limit, 50), 1), 250)
  ) limited;

  return jsonb_build_object(
    'snapshotClass', 'EVA_NEXT_BEST_ACTION_PROPOSALS',
    'mode', 'SHADOW_READ_ONLY',
    'empresaId', p_empresa_id,
    'customerId', p_customer_id,
    'generatedAt', now(),
    'proposals', v_proposals,
    'mutationPolicy', 'COMMAND_BUS_AND_HUMAN_POLICY_REQUIRED',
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
revoke all on function public.eva_customer_360_current_moment(uuid, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_next_best_action_proposals(uuid, uuid, integer)
  from public, anon, authenticated;

grant execute on function public.eva_supervisor_commercial_summary(uuid, date) to authenticated;
grant execute on function public.eva_supervisor_customer_list(uuid, integer, timestamptz) to authenticated;
grant execute on function public.eva_customer_360(uuid, uuid) to authenticated;
grant execute on function public.eva_customer_360_current_moment(uuid, uuid) to authenticated;
grant execute on function public.eva_next_best_action_proposals(uuid, uuid, integer) to authenticated;

comment on function private.eva_can_read_customer360(uuid, uuid, uuid) is
  'Customer360 scope authority: active C-Level owner, assigned seller, or active supervisor of the assigned seller team. It is private and does not grant browser execution.';
comment on function public.eva_customer_360(uuid, uuid) is
  'Read-only Customer360 DTO limited to an authorized portfolio or supervised team, with no raw lead, alias, event, or record serialization.';
comment on function public.eva_customer_360_current_moment(uuid, uuid) is
  'Customer360 Current Moment is read-only and applies the same authorized entity scope as Customer360.';
comment on function public.eva_next_best_action_proposals(uuid, uuid, integer) is
  'Read-only, proposal-only Next Best Action view restricted to authorized Customer360 entities or teams. No external effects.';

commit;
