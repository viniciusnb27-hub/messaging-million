-- Yatta Aquecimento pelo AUTOMIND (maturador externo do Raul).
--
-- The owner decided that real warm-up is done by Automind, not by Eva chips
-- talking to each other (20261020000200). This migration keeps the structure
-- of 20261020000200 (pool, /warmup dashboard, readiness, kill switch = chip
-- budget, "warming" step of the chip pipeline) and changes the mechanism:
--
--   * private.eva_automind_enrollments: one row per chip with the Automind
--     state (enrolling / enrolled / removing / removed / error / unknown), who
--     did it, when, the sanitized error code and the attempt key. The chip
--     token is never stored here: the Edge Function reads it server-side.
--   * Two-phase RPCs (begin in the database, Automind call in the Edge
--     Function, finish in the database). begin is atomic and idempotent: an
--     enrolled / in-flight / unknown chip is never sent to Automind again.
--     A timeout or ambiguous answer finishes as `unknown` and nothing retries
--     it automatically (gates of YATTA-AQUECIMENTO-PRODUCTION-PREPARED-20260824);
--     only the owner resolves it.
--   * Automatic removal list (kill switch off, chip retired, warm-up days done).
--   * Readiness = days in Automind against the owner's required days (default
--     7, private.eva_chip_provisioning_budgets.automind_required_days) plus the
--     chip health Eva already records from UAZAPI. Manual release by the owner.
--   * Chip pipeline: "warming" no longer puts the chip in the sales rotation;
--     the chip joins agent_devices only in eva_chip_pipeline_assign_after_warmup,
--     after the days (or manual release) and after leaving Automind.
--   * The internal chip-to-chip engine of 20261020000200 is switched off for
--     good: its service-role RPCs (plan, script, claim, record) lose EXECUTE.
--     No table or row is dropped.
--
-- SECURITY DEFINER: the tables are private (no grants to authenticated), as in
-- 20261020000000 and 20261020000200. Owner RPCs check the active C-Level owner
-- with integrations.salvy.manage (private.eva_chip_pipeline_require_owner) and
-- are granted to authenticated only; service RPCs check auth.role().
--
-- Depends on 20261020000000 (budget, pipeline) and 20261020000200 (pool).

begin;

alter table private.eva_chip_provisioning_budgets
  add column if not exists automind_required_days integer not null default 7;
do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'eva_chip_budgets_automind_required_days_check'
  ) then
    alter table private.eva_chip_provisioning_budgets
      add constraint eva_chip_budgets_automind_required_days_check
      check (automind_required_days between 1 and 60);
  end if;
end;
$$;

alter table private.eva_warmup_pool_members
  add column if not exists sales_released_at timestamptz,
  add column if not exists sales_released_by uuid references auth.users(id) on delete restrict,
  add column if not exists sales_release_reason text;
do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'eva_warmup_pool_members_sales_release_reason_check'
  ) then
    alter table private.eva_warmup_pool_members
      add constraint eva_warmup_pool_members_sales_release_reason_check
      check (sales_release_reason is null or length(sales_release_reason) between 1 and 500);
  end if;
end;
$$;

create table if not exists private.eva_automind_enrollments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  provider text not null default 'automind' check (provider = 'automind'),
  runtime_provider text not null default 'uazapi' check (runtime_provider = 'uazapi'),
  instance_name text not null check (length(instance_name) between 1 and 200),
  status text not null
    check (status in ('enrolling', 'enrolled', 'removing', 'removed', 'error', 'unknown')),
  last_operation text not null check (last_operation in ('enroll', 'remove')),
  last_trigger text not null default 'manual'
    check (last_trigger in ('manual', 'kill_switch', 'retired', 'ready')),
  attempt_key uuid not null,
  enrolled_at timestamptz,
  removed_at timestamptz,
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_]{1,80}$'),
  actor_user_id uuid references auth.users(id) on delete set null,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (device_id)
);

create index if not exists eva_automind_enrollments_empresa_status_idx
  on private.eva_automind_enrollments (empresa_id, status);

alter table private.eva_automind_enrollments enable row level security;
revoke all on private.eva_automind_enrollments from public, anon, authenticated;
grant all on private.eva_automind_enrollments to service_role;
drop policy if exists eva_automind_enrollments_service_only on private.eva_automind_enrollments;
create policy eva_automind_enrollments_service_only on private.eva_automind_enrollments
  for all to service_role using (true) with check (true);

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('CHIP_WARMUP_AUTOMIND', 'INTEGRATIONS', 'Yatta Aquecimento: chip inscrito no Automind', 'HIGH')
on conflict (code) do nothing;

create or replace function private.eva_automind_required_days(p_empresa_id uuid)
returns integer
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select coalesce((select automind_required_days from private.eva_chip_provisioning_budgets
                    where empresa_id = p_empresa_id), 7);
$$;
revoke all on function private.eva_automind_required_days(uuid) from public, anon, authenticated;

create or replace function private.eva_automind_error_code(p_code text)
returns text
language sql
immutable
as $$
  select nullif(left(btrim(regexp_replace(lower(coalesce(p_code, '')), '[^a-z0-9_]+', '_', 'g'), '_'), 80), '');
$$;
revoke all on function private.eva_automind_error_code(text) from public, anon, authenticated;

-- Automind state + readiness of one chip (mirrored by automindReadiness in
-- _shared/automindWarmup.ts). Days count while the chip is in Automind and
-- freeze when it leaves. ready = released by the owner, or days >= required.
create or replace function private.eva_automind_state(p_device_id uuid)
returns jsonb
language plpgsql
stable
set search_path = pg_catalog, public, private
as $$
declare
  v_e private.eva_automind_enrollments;
  v_m private.eva_warmup_pool_members;
  v_device public.devices;
  v_required integer;
  v_days integer := 0;
  v_connected boolean;
  v_health numeric;
  v_streak integer;
  v_score numeric;
  v_released boolean;
begin
  select * into v_device from public.devices where id = p_device_id;
  select * into v_e from private.eva_automind_enrollments where device_id = p_device_id;
  select * into v_m from private.eva_warmup_pool_members where device_id = p_device_id;
  v_required := private.eva_automind_required_days(coalesce(v_e.empresa_id, v_m.empresa_id));
  if v_e.enrolled_at is not null then
    v_days := greatest(0, floor(extract(epoch from (
      case when v_e.status = 'removed' then coalesce(v_e.removed_at, now()) else now() end
      - v_e.enrolled_at)) / 86400))::integer;
  end if;
  v_connected := coalesce(v_device.status = 'connected', false);
  v_health := greatest(0, least(1, coalesce(v_device.health_score, 1)));
  v_streak := greatest(0, coalesce(v_device.failure_streak, 0));
  v_score := 60 * least(1, v_days::numeric / v_required) + 25 * v_health
           + case when v_connected then 15 else 0 end - 10 * v_streak;
  if not v_connected then v_score := least(v_score, 40); end if;
  v_score := round(greatest(0, least(100, v_score)));
  v_released := v_m.sales_released_at is not null;
  return jsonb_build_object(
    'status', coalesce(v_e.status, 'none'),
    'lastOperation', v_e.last_operation,
    'lastTrigger', v_e.last_trigger,
    'errorCode', v_e.error_code,
    'enrolledAt', v_e.enrolled_at,
    'removedAt', v_e.removed_at,
    'updatedAt', v_e.updated_at,
    'stale', coalesce(v_e.status in ('enrolling', 'removing') and v_e.updated_at < now() - interval '10 minutes', false),
    'daysInWarmup', v_days,
    'requiredDays', v_required,
    'released', v_released,
    'releasedAt', v_m.sales_released_at,
    'score', v_score::integer,
    'ready', v_released or v_days >= v_required,
    'connected', v_connected,
    'healthScore', v_health,
    'failureStreak', v_streak
  );
end;
$$;
revoke all on function private.eva_automind_state(uuid) from public, anon, authenticated;

-- Owner: begin enrolling a pool chip in Automind. Atomic and idempotent: the
-- row moves to `enrolling` only from none / removed / error; anything else
-- answers allowed=false and the Edge Function does not call Automind.
create or replace function public.eva_automind_enroll_begin(
  p_empresa_id uuid,
  p_device_id uuid,
  p_attempt_key uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_device public.devices;
  v_e private.eva_automind_enrollments;
begin
  if p_attempt_key is null then
    raise exception 'Attempt key required' using errcode = '22023';
  end if;
  if not private.eva_warmup_enabled(p_empresa_id) then
    raise exception 'Warm-up disabled (kill switch)' using errcode = '23514';
  end if;
  select d.* into v_device
    from public.devices d
    join private.eva_warmup_pool_members m on m.device_id = d.id
   where d.id = p_device_id and m.empresa_id = p_empresa_id and m.active
     and exists (select 1 from public.device_empresa_assignments x
                  where x.device_id = d.id and x.empresa_id = p_empresa_id and x.released_at is null);
  if v_device.id is null then
    raise exception 'Device is not an active warm-up pool chip of the company' using errcode = '22023';
  end if;
  if lower(coalesce(v_device.provider, '')) <> 'uazapi' then
    raise exception 'Automind warm-up supports UAZAPI chips only' using errcode = '23514';
  end if;
  if nullif(btrim(coalesce(v_device.instance_name, '')), '') is null then
    raise exception 'Device has no UAZAPI instance' using errcode = '23514';
  end if;
  if exists (select 1 from public.agent_devices b
              where b.device_id = p_device_id and b.lifecycle in ('active', 'draining')) then
    raise exception 'Chip is in a sales rotation; take it out of the agent first' using errcode = '23514';
  end if;

  insert into private.eva_automind_enrollments(
    empresa_id, device_id, instance_name, status, last_operation, last_trigger,
    attempt_key, actor_user_id, created_by
  ) values (
    p_empresa_id, p_device_id, btrim(v_device.instance_name), 'enrolling', 'enroll', 'manual',
    p_attempt_key, v_user, v_user
  )
  on conflict (device_id) do update set
    empresa_id = excluded.empresa_id,
    instance_name = excluded.instance_name,
    status = 'enrolling',
    last_operation = 'enroll',
    last_trigger = 'manual',
    attempt_key = excluded.attempt_key,
    enrolled_at = null,
    removed_at = null,
    error_code = null,
    actor_user_id = excluded.actor_user_id,
    updated_at = now()
  where private.eva_automind_enrollments.status in ('removed', 'error')
  returning * into v_e;

  if v_e.id is null then
    return jsonb_build_object('allowed', false, 'externalEffects', false,
      'status', (select status from private.eva_automind_enrollments where device_id = p_device_id));
  end if;

  -- A new warm-up cycle starts: any earlier manual release no longer applies.
  update private.eva_warmup_pool_members
     set sales_released_at = null, sales_released_by = null, sales_release_reason = null, updated_at = now()
   where device_id = p_device_id and sales_released_at is not null;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'automind_enrollment', v_e.id, 'AUTOMIND_ENROLL_REQUESTED', 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', p_device_id, 'trigger', 'manual', 'externalEffects', false), v_user);
  return jsonb_build_object('allowed', true, 'attemptKey', v_e.attempt_key, 'deviceId', v_e.device_id,
    'instanceName', v_e.instance_name, 'runtimeProvider', v_e.runtime_provider, 'status', v_e.status,
    'externalEffects', false);
end;
$$;

-- Owner (trigger manual) or service role (kill_switch / retired / ready):
-- begin removing a chip from Automind. Automatic removal only touches a chip
-- that Automind confirmed (`enrolled`); unknown / error / stuck attempts need
-- the owner.
create or replace function public.eva_automind_remove_begin(
  p_empresa_id uuid,
  p_device_id uuid,
  p_attempt_key uuid,
  p_trigger text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_e private.eva_automind_enrollments;
begin
  if p_trigger is null or p_trigger not in ('manual', 'kill_switch', 'retired', 'ready') then
    raise exception 'Invalid removal trigger' using errcode = '22023';
  end if;
  if p_attempt_key is null then
    raise exception 'Attempt key required' using errcode = '22023';
  end if;
  if p_trigger = 'manual' then
    v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  elsif coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required for automatic removal' using errcode = '42501';
  end if;

  update private.eva_automind_enrollments e
     set status = 'removing',
         last_operation = 'remove',
         last_trigger = p_trigger,
         attempt_key = p_attempt_key,
         error_code = null,
         actor_user_id = v_user,
         updated_at = now()
   where e.device_id = p_device_id and e.empresa_id = p_empresa_id
     and (e.status = 'enrolled'
          or (p_trigger = 'manual' and (e.status in ('unknown', 'error')
              or (e.status in ('enrolling', 'removing') and e.updated_at < now() - interval '10 minutes'))))
  returning * into v_e;

  if v_e.id is null then
    return jsonb_build_object('allowed', false, 'externalEffects', false,
      'status', coalesce((select status from private.eva_automind_enrollments
                           where device_id = p_device_id and empresa_id = p_empresa_id), 'none'));
  end if;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'automind_enrollment', v_e.id, 'AUTOMIND_REMOVE_REQUESTED', 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', p_device_id, 'trigger', p_trigger, 'externalEffects', false), v_user);
  return jsonb_build_object('allowed', true, 'attemptKey', v_e.attempt_key, 'deviceId', v_e.device_id,
    'instanceName', v_e.instance_name, 'runtimeProvider', v_e.runtime_provider, 'status', v_e.status,
    'externalEffects', false);
end;
$$;

-- Service role: record what Automind answered for one attempt.
create or replace function public.eva_automind_finish(
  p_device_id uuid,
  p_attempt_key uuid,
  p_outcome text,
  p_error_code text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_e private.eva_automind_enrollments;
  v_code text := private.eva_automind_error_code(p_error_code);
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_e from private.eva_automind_enrollments
   where device_id = p_device_id and attempt_key = p_attempt_key
     and status in ('enrolling', 'removing')
   for update;
  if v_e.id is null then
    raise exception 'Automind attempt mismatch' using errcode = '23514';
  end if;
  if (v_e.status = 'enrolling' and coalesce(p_outcome, '') not in ('enrolled', 'error', 'unknown'))
     or (v_e.status = 'removing' and coalesce(p_outcome, '') not in ('removed', 'error', 'unknown')) then
    raise exception 'Invalid Automind outcome % for %', p_outcome, v_e.status using errcode = '22023';
  end if;
  update private.eva_automind_enrollments
     set status = p_outcome,
         enrolled_at = case when p_outcome = 'enrolled' then now() else enrolled_at end,
         removed_at = case when p_outcome = 'removed' then now() else removed_at end,
         error_code = case when p_outcome in ('enrolled', 'removed') then null
                           else coalesce(v_code, 'automind_failed') end,
         updated_at = now()
   where id = v_e.id returning * into v_e;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_e.empresa_id, 'automind_enrollment', v_e.id, 'AUTOMIND_' || upper(p_outcome), 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', v_e.device_id, 'operation', v_e.last_operation, 'trigger', v_e.last_trigger,
            'errorCode', v_e.error_code, 'externalEffects', case when p_outcome = 'unknown' then 'unknown' else 'true' end),
          v_e.actor_user_id);
  return private.eva_automind_state(v_e.device_id);
end;
$$;

-- Owner: after confirming with Automind, close an unknown or stuck attempt.
create or replace function public.eva_automind_resolve(
  p_empresa_id uuid,
  p_device_id uuid,
  p_status text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_e private.eva_automind_enrollments;
begin
  if p_status is null or p_status not in ('enrolled', 'removed') then
    raise exception 'Resolve to enrolled or removed' using errcode = '22023';
  end if;
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Reason required' using errcode = '22023';
  end if;
  update private.eva_automind_enrollments e
     set status = p_status,
         enrolled_at = case when p_status = 'enrolled' then coalesce(e.enrolled_at, now()) else e.enrolled_at end,
         removed_at = case when p_status = 'removed' then now() else e.removed_at end,
         error_code = null,
         actor_user_id = v_user,
         updated_at = now()
   where e.device_id = p_device_id and e.empresa_id = p_empresa_id
     and (e.status = 'unknown'
          or (e.status in ('enrolling', 'removing') and e.updated_at < now() - interval '10 minutes'))
  returning * into v_e;
  if v_e.id is null then
    raise exception 'Nothing to resolve for this chip' using errcode = '23514';
  end if;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'automind_enrollment', v_e.id, 'AUTOMIND_RESOLVED', 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', p_device_id, 'status', p_status, 'reason', left(btrim(p_reason), 500),
            'externalEffects', false), v_user);
  return private.eva_automind_state(p_device_id);
end;
$$;

-- Owner: release a pool chip for sales before the days are done (or undo it).
create or replace function public.eva_automind_release(
  p_empresa_id uuid,
  p_device_id uuid,
  p_released boolean,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_m private.eva_warmup_pool_members;
begin
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Reason required' using errcode = '22023';
  end if;
  update private.eva_warmup_pool_members
     set sales_released_at = case when coalesce(p_released, true) then now() else null end,
         sales_released_by = case when coalesce(p_released, true) then v_user else null end,
         sales_release_reason = case when coalesce(p_released, true) then left(btrim(p_reason), 500) else null end,
         updated_at = now()
   where device_id = p_device_id and empresa_id = p_empresa_id
  returning * into v_m;
  if v_m.id is null then
    raise exception 'Device is not a warm-up pool chip of the company' using errcode = '22023';
  end if;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'warmup_pool_member', v_m.id,
          case when v_m.sales_released_at is not null then 'AUTOMIND_SALES_RELEASED' else 'AUTOMIND_SALES_RELEASE_REVOKED' end,
          'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('deviceId', p_device_id, 'reason', left(btrim(p_reason), 500), 'externalEffects', false), v_user);
  return private.eva_automind_state(p_device_id);
end;
$$;

-- Owner: how many days in Automind before a chip may join the sales rotation.
create or replace function public.eva_automind_set_required_days(
  p_empresa_id uuid,
  p_days integer,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_budget private.eva_chip_provisioning_budgets;
begin
  if p_days is null or p_days < 1 or p_days > 60 then
    raise exception 'Days must be between 1 and 60' using errcode = '22023';
  end if;
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Reason required' using errcode = '22023';
  end if;
  update private.eva_chip_provisioning_budgets
     set automind_required_days = p_days, updated_at = now()
   where empresa_id = p_empresa_id
  returning * into v_budget;
  if v_budget.id is null then
    raise exception 'Chip budget not configured for the company' using errcode = '23514';
  end if;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'chip_budget', v_budget.id, 'AUTOMIND_REQUIRED_DAYS_SET', 'CHIP_WARMUP_AUTOMIND',
          jsonb_build_object('days', p_days, 'reason', left(btrim(p_reason), 500), 'externalEffects', false), v_user);
  return jsonb_build_object('requiredDays', v_budget.automind_required_days);
end;
$$;

-- Service role: chips Automind confirmed that must leave now. Order of
-- precedence: kill switch, retired (left the pool / the company), ready.
create or replace function public.eva_automind_due_removals(p_limit integer default 20)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('empresaId', s.empresa_id, 'deviceId', s.device_id,
      'trigger', s.trigger) order by s.updated_at), '[]'::jsonb)
    from (
      select t.* from (
        select e.empresa_id, e.device_id, e.updated_at,
          case
            when not private.eva_warmup_enabled(e.empresa_id) then 'kill_switch'
            when m.id is null or not m.active
              or not exists (select 1 from public.device_empresa_assignments x
                              where x.device_id = e.device_id and x.empresa_id = e.empresa_id and x.released_at is null)
              then 'retired'
            when (private.eva_automind_state(e.device_id)->>'ready')::boolean then 'ready'
          end as trigger
        from private.eva_automind_enrollments e
        left join private.eva_warmup_pool_members m on m.device_id = e.device_id and m.empresa_id = e.empresa_id
        where e.status = 'enrolled'
      ) t
      where t.trigger is not null
      order by t.updated_at
      limit greatest(1, least(coalesce(p_limit, 20), 100))
    ) s
  );
end;
$$;

-- Service role: Automind state of one chip plus the pipeline run warming it.
create or replace function public.eva_automind_device_state(p_device_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  return private.eva_automind_state(p_device_id) || jsonb_build_object(
    'empresaId', (select empresa_id from private.eva_warmup_pool_members where device_id = p_device_id),
    'warmingRunId', (select r.id from private.eva_chip_pipeline_runs r
                      where r.device_id = p_device_id and r.status = 'warming'
                      order by r.created_at desc limit 1));
end;
$$;

-- Chip pipeline: "warming" = in Automind, NOT in the sales rotation. Same
-- checks as 20261020000000, without the agent_devices insert.
create or replace function public.eva_chip_pipeline_attach_agent(p_run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_run private.eva_chip_pipeline_runs;
  v_budget private.eva_chip_provisioning_budgets;
  v_agent public.agents;
  v_device public.devices;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_run from private.eva_chip_pipeline_runs where id = p_run_id for update;
  if not found then raise exception 'Chip run not found' using errcode = 'P0002'; end if;
  select * into v_budget from private.eva_chip_provisioning_budgets where id = v_run.budget_id;
  if v_budget.id is null or not v_budget.enabled then
    raise exception 'Chip budget disabled (kill switch)' using errcode = '23514';
  end if;
  if v_run.status <> 'connected' or v_run.device_id is null then
    raise exception 'Chip run is not connected' using errcode = '23514';
  end if;
  if v_run.agent_id is null then
    raise exception 'Chip run has no target agent' using errcode = '23514';
  end if;
  select * into v_agent from public.agents where id = v_run.agent_id;
  select * into v_device from public.devices where id = v_run.device_id;
  if v_agent.id is null or v_device.id is null or v_agent.user_id <> v_device.user_id
     or v_agent.empresa_id is distinct from v_run.empresa_id then
    raise exception 'Agent and device must belong to the same owner and company' using errcode = '23514';
  end if;
  update private.eva_chip_pipeline_runs
     set status = 'warming', step_error_code = null, updated_at = now()
   where id = v_run.id returning * into v_run;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_run.empresa_id, v_run.product_id, 'chip_pipeline_run', v_run.id,
    'CHIP_PIPELINE_WARMING', 'CHIP_PIPELINE',
    jsonb_build_object('agentId', v_run.agent_id, 'deviceId', v_run.device_id,
      'dailyLimit', v_run.daily_limit, 'salesRotation', false, 'warmup', 'automind',
      'externalEffects', false),
    v_run.created_by
  );
  return private.eva_chip_pipeline_run_json(v_run);
end;
$$;

-- Chip pipeline: warming -> assigned. The chip joins the agent's sales
-- rotation only here: days in Automind done (or manual release) and the chip
-- already out of Automind.
create or replace function public.eva_chip_pipeline_assign_after_warmup(p_run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_run private.eva_chip_pipeline_runs;
  v_budget private.eva_chip_provisioning_budgets;
  v_agent public.agents;
  v_device public.devices;
  v_state jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_run from private.eva_chip_pipeline_runs where id = p_run_id for update;
  if not found then raise exception 'Chip run not found' using errcode = 'P0002'; end if;
  select * into v_budget from private.eva_chip_provisioning_budgets where id = v_run.budget_id;
  if v_budget.id is null or not v_budget.enabled then
    raise exception 'Chip budget disabled (kill switch)' using errcode = '23514';
  end if;
  if v_run.status <> 'warming' or v_run.device_id is null or v_run.agent_id is null then
    raise exception 'Chip run is not warming' using errcode = '23514';
  end if;
  v_state := private.eva_automind_state(v_run.device_id);
  if not coalesce((v_state->>'ready')::boolean, false) then
    raise exception 'Chip warm-up not finished' using errcode = '23514';
  end if;
  -- error after a removal = Automind refused to let the chip go: still inside.
  if v_state->>'status' in ('enrolling', 'enrolled', 'removing', 'unknown')
     or (v_state->>'status' = 'error' and v_state->>'lastOperation' = 'remove') then
    raise exception 'Chip is still in Automind warm-up' using errcode = '23514';
  end if;
  select * into v_agent from public.agents where id = v_run.agent_id;
  select * into v_device from public.devices where id = v_run.device_id;
  if v_agent.id is null or v_device.id is null or v_agent.user_id <> v_device.user_id
     or v_agent.empresa_id is distinct from v_run.empresa_id then
    raise exception 'Agent and device must belong to the same owner and company' using errcode = '23514';
  end if;
  insert into public.agent_devices(agent_id, device_id, weight, daily_limit, lifecycle)
  values (v_run.agent_id, v_run.device_id, 1, v_run.daily_limit, 'active')
  on conflict (agent_id, device_id) do update
    set weight = 1, daily_limit = excluded.daily_limit, lifecycle = 'active';
  update private.eva_chip_pipeline_runs
     set status = 'assigned', step_error_code = null, updated_at = now()
   where id = v_run.id returning * into v_run;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_run.empresa_id, v_run.product_id, 'chip_pipeline_run', v_run.id,
    'CHIP_PIPELINE_ASSIGNED', 'CHIP_PIPELINE',
    jsonb_build_object('agentId', v_run.agent_id, 'deviceId', v_run.device_id,
      'dailyLimit', v_run.daily_limit, 'salesRotation', true,
      'daysInWarmup', v_state->'daysInWarmup', 'released', v_state->'released',
      'externalEffects', false),
    v_run.created_by
  );
  return private.eva_chip_pipeline_run_json(v_run);
end;
$$;

-- Chip pipeline: same as 20261020000000, except that `warming` and `assigned`
-- are reachable only through attach_agent and assign_after_warmup.
create or replace function public.eva_chip_pipeline_record_step(
  p_run_id uuid,
  p_status text,
  p_patch jsonb default '{}'::jsonb,
  p_error_code text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_run private.eva_chip_pipeline_runs;
  v_order constant text[] := array['queued','number_requested','number_ready','instance_created','pairing','connected','warming','assigned'];
  v_from integer;
  v_to integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_status in ('warming', 'assigned') then
    raise exception 'Warm-up steps go through attach_agent and assign_after_warmup' using errcode = '23514';
  end if;
  select * into v_run from private.eva_chip_pipeline_runs where id = p_run_id for update;
  if not found then raise exception 'Chip run not found' using errcode = 'P0002'; end if;
  if v_run.status in ('assigned', 'failed', 'cancelled') then
    raise exception 'Chip run is terminal' using errcode = '23514';
  end if;
  if p_status = 'failed' then
    update private.eva_chip_pipeline_runs
       set status = 'failed', step_error_code = left(coalesce(p_error_code, 'unknown'), 100), updated_at = now()
     where id = v_run.id returning * into v_run;
  else
    v_from := array_position(v_order, v_run.status);
    v_to := array_position(v_order, p_status);
    if v_to is null or v_from is null or v_to < v_from then
      raise exception 'Invalid chip step transition % -> %', v_run.status, p_status using errcode = '23514';
    end if;
    update private.eva_chip_pipeline_runs
       set status = p_status,
           step_error_code = nullif(left(coalesce(p_error_code, ''), 100), ''),
           salvy_batch_id = coalesce((p_patch->>'salvyBatchId')::uuid, salvy_batch_id),
           salvy_request_id = coalesce((p_patch->>'salvyRequestId')::uuid, salvy_request_id),
           inventory_item_id = coalesce((p_patch->>'inventoryItemId')::uuid, inventory_item_id),
           device_id = coalesce((p_patch->>'deviceId')::uuid, device_id),
           phone_e164 = coalesce(nullif(left(p_patch->>'phoneE164', 20), ''), phone_e164),
           updated_at = now()
     where id = v_run.id returning * into v_run;
  end if;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_run.empresa_id, v_run.product_id, 'chip_pipeline_run', v_run.id,
    'CHIP_PIPELINE_' || upper(v_run.status), 'CHIP_PIPELINE',
    jsonb_build_object('errorCode', v_run.step_error_code, 'deviceId', v_run.device_id,
      'salvyRequestId', v_run.salvy_request_id, 'externalEffects', false),
    v_run.created_by
  );
  return private.eva_chip_pipeline_run_json(v_run);
end;
$$;

-- Dashboard: pool with the Automind state and readiness of each chip. The
-- internal engine's sessions are no longer part of the overview.
create or replace function public.eva_warmup_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Warm-up overview access denied' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'mechanism', 'automind',
    'enabled', private.eva_warmup_enabled(p_empresa_id),
    'requiredDays', private.eva_automind_required_days(p_empresa_id),
    'budgetConfigured', exists (select 1 from private.eva_chip_provisioning_budgets where empresa_id = p_empresa_id),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user),
    'pool', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'memberId', m.id, 'deviceId', m.device_id, 'deviceName', d.name, 'persona', m.persona_name,
        'active', m.active, 'status', d.status, 'phoneSuffix', right(coalesce(d.phone_number, ''), 4),
        'provider', d.provider,
        'inSalesRotation', exists (select 1 from public.agent_devices b
                                    where b.device_id = m.device_id and b.lifecycle in ('active', 'draining')),
        'automind', private.eva_automind_state(m.device_id)
      ) order by m.enrolled_at), '[]'::jsonb)
      from private.eva_warmup_pool_members m join public.devices d on d.id = m.device_id
      where m.empresa_id = p_empresa_id
    ),
    'candidates', (
      select coalesce(jsonb_agg(jsonb_build_object('deviceId', d.id, 'name', d.name, 'status', d.status,
        'phoneSuffix', right(coalesce(d.phone_number, ''), 4)) order by d.name), '[]'::jsonb)
      from public.devices d
      where exists (select 1 from public.device_empresa_assignments x
                     where x.device_id = d.id and x.empresa_id = p_empresa_id and x.released_at is null)
        and not exists (select 1 from private.eva_warmup_pool_members m where m.device_id = d.id)
    )
  );
end;
$$;

-- Inbound: Automind's own chips write to a chip while it warms. Those
-- messages are warm-up traffic, never a lead, a conversation or an AI reply.
-- A chip in Automind is never in a sales rotation (enroll_begin refuses it),
-- so no customer is dropped. The pool-to-pool branch of 20261020000200 stays.
create or replace function public.eva_warmup_observe_inbound(p_device_id uuid, p_phone text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_from uuid;
  v_message_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if exists (select 1 from private.eva_automind_enrollments e
              where e.device_id = p_device_id
                and (e.status in ('enrolling', 'enrolled', 'removing', 'unknown')
                     or (e.status = 'error' and e.last_operation = 'remove'))) then
    return jsonb_build_object('warmup', true, 'source', 'automind');
  end if;
  if v_digits = '' or not exists (
    select 1 from private.eva_warmup_pool_members m where m.device_id = p_device_id and m.active
  ) then
    return jsonb_build_object('warmup', false);
  end if;
  select d.id into v_from
    from public.devices d join private.eva_warmup_pool_members m on m.device_id = d.id
   where m.active and d.id <> p_device_id
     and regexp_replace(coalesce(d.phone_number, ''), '\D', '', 'g') in (v_digits,
           case when v_digits like '55%' and length(v_digits) = 12
                then left(v_digits, 4) || '9' || substr(v_digits, 5) else v_digits end)
   limit 1;
  if v_from is null then return jsonb_build_object('warmup', false); end if;
  update private.eva_warmup_messages w
     set status = 'replied', replied_at = now()
   where w.id = (select id from private.eva_warmup_messages
                  where to_device_id = p_device_id and from_device_id = v_from and status = 'sent'
                  order by sent_at desc limit 1)
  returning w.id into v_message_id;
  return jsonb_build_object('warmup', true, 'fromDeviceId', v_from, 'messageId', v_message_id);
end;
$$;

-- The internal chip-to-chip engine is off for good: nobody can plan, script,
-- claim or record a line any more, even with an old warmup-engine deployed.
revoke all on function public.eva_warmup_plan_day(uuid,date) from public, anon, authenticated, service_role;
revoke all on function public.eva_warmup_session_set_script(uuid,jsonb) from public, anon, authenticated, service_role;
revoke all on function public.eva_warmup_claim_next(integer) from public, anon, authenticated, service_role;
revoke all on function public.eva_warmup_record_sent(uuid,integer,text,text,text,integer) from public, anon, authenticated, service_role;

revoke all on function public.eva_automind_enroll_begin(uuid,uuid,uuid) from public, anon, service_role;
revoke all on function public.eva_automind_remove_begin(uuid,uuid,uuid,text) from public, anon;
revoke all on function public.eva_automind_finish(uuid,uuid,text,text) from public, anon, authenticated;
revoke all on function public.eva_automind_resolve(uuid,uuid,text,text) from public, anon, service_role;
revoke all on function public.eva_automind_release(uuid,uuid,boolean,text) from public, anon, service_role;
revoke all on function public.eva_automind_set_required_days(uuid,integer,text) from public, anon, service_role;
revoke all on function public.eva_automind_due_removals(integer) from public, anon, authenticated;
revoke all on function public.eva_automind_device_state(uuid) from public, anon, authenticated;
revoke all on function public.eva_chip_pipeline_assign_after_warmup(uuid) from public, anon, authenticated;
revoke all on function public.eva_chip_pipeline_attach_agent(uuid) from public, anon, authenticated;
revoke all on function public.eva_chip_pipeline_record_step(uuid,text,jsonb,text) from public, anon, authenticated;
revoke all on function public.eva_warmup_overview(uuid) from public, anon, service_role;
revoke all on function public.eva_warmup_observe_inbound(uuid,text) from public, anon, authenticated;

grant execute on function public.eva_automind_enroll_begin(uuid,uuid,uuid) to authenticated;
grant execute on function public.eva_automind_remove_begin(uuid,uuid,uuid,text) to authenticated, service_role;
grant execute on function public.eva_automind_finish(uuid,uuid,text,text) to service_role;
grant execute on function public.eva_automind_resolve(uuid,uuid,text,text) to authenticated;
grant execute on function public.eva_automind_release(uuid,uuid,boolean,text) to authenticated;
grant execute on function public.eva_automind_set_required_days(uuid,integer,text) to authenticated;
grant execute on function public.eva_automind_due_removals(integer) to service_role;
grant execute on function public.eva_automind_device_state(uuid) to service_role;
grant execute on function public.eva_chip_pipeline_assign_after_warmup(uuid) to service_role;
grant execute on function public.eva_chip_pipeline_attach_agent(uuid) to service_role;
grant execute on function public.eva_chip_pipeline_record_step(uuid,text,jsonb,text) to service_role;
grant execute on function public.eva_warmup_overview(uuid) to authenticated;
grant execute on function public.eva_warmup_observe_inbound(uuid,text) to service_role;

comment on table private.eva_automind_enrollments is
  'Yatta Aquecimento via Automind: one row per chip with its Automind state, attempt key, sanitized error and who acted. No token is stored here. unknown = ambiguous answer; never retried automatically.';
comment on column private.eva_chip_provisioning_budgets.automind_required_days is
  'Days a chip stays in Automind before it may join the sales rotation (default 7).';

commit;
