-- Plano de chips: owner-governed WhatsApp chip provisioning pipeline.
--
-- Chains the steps that today are done by hand across four screens:
-- Salvy number (governed purchase) -> UAZAPI instance -> QR/pair code ->
-- connected -> warm-up ramp -> agent rotation. Nothing here buys a number or
-- sends a message. Every provider call still goes through the existing governed
-- paths (eva_salvy_provision_* with C-Level approval and the salvy external
-- effect; device-connect; save_agent_device_pool). This migration adds:
--
--   * private.eva_chip_provisioning_budgets: one row per company. Holds the
--     owner's explicit budget (max numbers per month, max monthly cost) and the
--     kill switch (`enabled`). The default is disabled; with no row nothing runs.
--   * private.eva_chip_pipeline_runs: one row per chip being provisioned, with
--     the current step and the ids of what each step produced.
--   * Owner RPCs (SECURITY DEFINER because the tables are private; restricted
--     to the active C-Level owner with integrations.salvy.manage).
--   * Service-role step RPCs used by the chip-pipeline Edge Function. Each step
--     re-checks the kill switch before doing anything.

begin;

create table if not exists private.eva_chip_provisioning_budgets (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  enabled boolean not null default false,
  max_numbers_per_month integer not null default 0 check (max_numbers_per_month between 0 and 200),
  max_monthly_cost_cents bigint not null default 0 check (max_monthly_cost_cents >= 0),
  unit_cost_cents bigint not null default 0 check (unit_cost_cents >= 0),
  default_daily_limit integer not null default 20 check (default_daily_limit between 1 and 120),
  reason text not null check (length(reason) between 1 and 500),
  set_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id)
);

create table if not exists private.eva_chip_pipeline_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  budget_id uuid not null references private.eva_chip_provisioning_budgets(id) on delete restrict,
  agent_id uuid references public.agents(id) on delete set null,
  area_code text not null check (area_code ~ '^[0-9]{2,3}$'),
  display_name text not null check (length(display_name) between 1 and 80),
  daily_limit integer not null check (daily_limit between 1 and 120),
  status text not null default 'queued'
    check (status in (
      'queued',            -- planned inside the budget; nothing requested yet
      'number_requested',  -- governed Salvy request opened (needs approval + dispatch)
      'number_ready',      -- Salvy number created and present in the inventory
      'instance_created',  -- UAZAPI instance exists; device row created and linked to the company
      'pairing',           -- QR / pair code issued; a person must scan it on a phone
      'connected',         -- provider reported connected; webhook configured
      'warming',           -- in the agent rotation with the warm-up daily limit
      'assigned',          -- warm-up ramp finished; chip is a regular pool member
      'failed',
      'cancelled'
    )),
  salvy_batch_id uuid references private.eva_salvy_provisioning_batches(id) on delete set null,
  salvy_request_id uuid references private.eva_salvy_provisioning_requests(id) on delete set null,
  inventory_item_id uuid references private.eva_salvy_inventory_items(id) on delete set null,
  device_id uuid references public.devices(id) on delete set null,
  phone_e164 text,
  step_error_code text,
  step_count integer not null default 0 check (step_count >= 0),
  last_step_at timestamptz,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists eva_chip_pipeline_runs_empresa_status_idx
  on private.eva_chip_pipeline_runs (empresa_id, status, created_at desc);
create index if not exists eva_chip_pipeline_runs_month_idx
  on private.eva_chip_pipeline_runs (empresa_id, created_at);

alter table private.eva_chip_provisioning_budgets enable row level security;
alter table private.eva_chip_pipeline_runs enable row level security;
revoke all on private.eva_chip_provisioning_budgets from public, anon, authenticated;
revoke all on private.eva_chip_pipeline_runs from public, anon, authenticated;
grant all on private.eva_chip_provisioning_budgets to service_role;
grant all on private.eva_chip_pipeline_runs to service_role;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('CHIP_PIPELINE', 'INTEGRATIONS', 'Plano de chips WhatsApp (orçamento e etapas)', 'HIGH')
on conflict (code) do nothing;

-- Numbers counted against the monthly budget: every run of the month that is
-- not cancelled.
create or replace function private.eva_chip_pipeline_month_usage(p_empresa_id uuid)
returns integer
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select count(*)::integer
    from private.eva_chip_pipeline_runs
   where empresa_id = p_empresa_id
     and created_at >= date_trunc('month', now())
     and status <> 'cancelled';
$$;
revoke all on function private.eva_chip_pipeline_month_usage(uuid) from public, anon, authenticated;

create or replace function private.eva_chip_pipeline_require_owner(p_empresa_id uuid)
returns uuid
language plpgsql
stable
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role' then
    raise exception 'Authenticated owner required' using errcode = '42501';
  end if;
  if not coalesce(private.eva_is_c_level_owner(v_user), false)
     or not private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user) then
    raise exception 'Chip pipeline is restricted to the active C-Level owner' using errcode = '42501';
  end if;
  return v_user;
end;
$$;
revoke all on function private.eva_chip_pipeline_require_owner(uuid) from public, anon, authenticated;

create or replace function private.eva_chip_pipeline_run_json(r private.eva_chip_pipeline_runs)
returns jsonb
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select jsonb_build_object(
    'id', r.id,
    'agentId', r.agent_id,
    'areaCode', r.area_code,
    'displayName', r.display_name,
    'dailyLimit', r.daily_limit,
    'status', r.status,
    'salvyBatchId', r.salvy_batch_id,
    'salvyRequestId', r.salvy_request_id,
    'inventoryItemId', r.inventory_item_id,
    'deviceId', r.device_id,
    'phoneSuffix', case when r.phone_e164 is null then null else right(r.phone_e164, 4) end,
    'stepErrorCode', r.step_error_code,
    'stepCount', r.step_count,
    'lastStepAt', r.last_step_at,
    'createdAt', r.created_at,
    'updatedAt', r.updated_at
  );
$$;
revoke all on function private.eva_chip_pipeline_run_json(private.eva_chip_pipeline_runs) from public, anon, authenticated;

create or replace function private.eva_chip_pipeline_budget_json(b private.eva_chip_provisioning_budgets)
returns jsonb
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select jsonb_build_object(
    'id', b.id,
    'productId', b.product_id,
    'enabled', b.enabled,
    'maxNumbersPerMonth', b.max_numbers_per_month,
    'maxMonthlyCostCents', b.max_monthly_cost_cents,
    'unitCostCents', b.unit_cost_cents,
    'defaultDailyLimit', b.default_daily_limit,
    'reason', b.reason,
    'usedThisMonth', private.eva_chip_pipeline_month_usage(b.empresa_id),
    'updatedAt', b.updated_at
  );
$$;
revoke all on function private.eva_chip_pipeline_budget_json(private.eva_chip_provisioning_budgets) from public, anon, authenticated;

-- Owner: set (or switch off) the budget. `p_enabled = false` is the kill
-- switch: planning refuses and every pending step refuses until re-enabled.
create or replace function public.eva_chip_budget_set(
  p_empresa_id uuid,
  p_product_id uuid,
  p_enabled boolean,
  p_max_numbers_per_month integer,
  p_max_monthly_cost_cents bigint,
  p_unit_cost_cents bigint,
  p_default_daily_limit integer,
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
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Reason required' using errcode = '22023';
  end if;
  if not exists (select 1 from public.crm_empresas where id = p_empresa_id and active)
     or not exists (select 1 from public.eva_products where id = p_product_id and status = 'active') then
    raise exception 'Active company and product required' using errcode = '22023';
  end if;
  if coalesce(p_enabled, false)
     and (coalesce(p_max_numbers_per_month, 0) < 1 or coalesce(p_max_monthly_cost_cents, 0) < 1) then
    raise exception 'An enabled budget needs a positive number and cost limit' using errcode = '22023';
  end if;
  insert into private.eva_chip_provisioning_budgets(
    empresa_id, product_id, enabled, max_numbers_per_month, max_monthly_cost_cents,
    unit_cost_cents, default_daily_limit, reason, set_by
  ) values (
    p_empresa_id, p_product_id, coalesce(p_enabled, false),
    coalesce(p_max_numbers_per_month, 0), coalesce(p_max_monthly_cost_cents, 0),
    coalesce(p_unit_cost_cents, 0), coalesce(p_default_daily_limit, 20),
    left(btrim(p_reason), 500), v_user
  )
  on conflict (empresa_id) do update set
    product_id = excluded.product_id,
    enabled = excluded.enabled,
    max_numbers_per_month = excluded.max_numbers_per_month,
    max_monthly_cost_cents = excluded.max_monthly_cost_cents,
    unit_cost_cents = excluded.unit_cost_cents,
    default_daily_limit = excluded.default_daily_limit,
    reason = excluded.reason,
    set_by = excluded.set_by,
    updated_at = now()
  returning * into v_budget;

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, p_product_id, 'chip_provisioning_budget', v_budget.id,
    case when v_budget.enabled then 'CHIP_BUDGET_SET' else 'CHIP_BUDGET_DISABLED' end,
    'CHIP_PIPELINE',
    jsonb_build_object('enabled', v_budget.enabled,
      'maxNumbersPerMonth', v_budget.max_numbers_per_month,
      'maxMonthlyCostCents', v_budget.max_monthly_cost_cents,
      'unitCostCents', v_budget.unit_cost_cents,
      'reason', v_budget.reason, 'externalEffects', false),
    v_user
  );
  return private.eva_chip_pipeline_budget_json(v_budget);
end;
$$;

-- Owner: plan N chips inside the budget. Creates queued runs only; the first
-- provider-facing step is the governed Salvy request, done by the Edge step.
create or replace function public.eva_chip_pipeline_plan(
  p_empresa_id uuid,
  p_count integer,
  p_area_code text,
  p_agent_id uuid,
  p_display_prefix text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_budget private.eva_chip_provisioning_budgets;
  v_used integer;
  v_ids uuid[] := '{}';
  v_run private.eva_chip_pipeline_runs;
  v_i integer;
  v_prefix text := coalesce(nullif(btrim(p_display_prefix), ''), 'Chip');
begin
  if coalesce(p_count, 0) not between 1 and 20
     or coalesce(p_area_code, '') !~ '^[0-9]{2,3}$'
     or nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Invalid chip plan' using errcode = '22023';
  end if;
  select * into v_budget from private.eva_chip_provisioning_budgets
   where empresa_id = p_empresa_id for update;
  if not found or not v_budget.enabled then
    raise exception 'Chip budget is not enabled' using errcode = '23514';
  end if;
  if p_agent_id is not null and not exists (
    select 1 from public.agents where id = p_agent_id and empresa_id = p_empresa_id
  ) then
    raise exception 'Agent does not belong to the company' using errcode = '22023';
  end if;
  v_used := private.eva_chip_pipeline_month_usage(p_empresa_id);
  if v_used + p_count > v_budget.max_numbers_per_month then
    raise exception 'Chip budget exceeded: % used, % requested, % allowed this month',
      v_used, p_count, v_budget.max_numbers_per_month using errcode = '23514';
  end if;
  if (v_used + p_count) * v_budget.unit_cost_cents > v_budget.max_monthly_cost_cents then
    raise exception 'Chip budget cost exceeded' using errcode = '23514';
  end if;
  for v_i in 1..p_count loop
    insert into private.eva_chip_pipeline_runs(
      empresa_id, product_id, budget_id, agent_id, area_code, display_name,
      daily_limit, created_by
    ) values (
      p_empresa_id, v_budget.product_id, v_budget.id, p_agent_id, p_area_code,
      left(v_prefix || ' ' || p_area_code || ' #' || (v_used + v_i)::text, 80),
      v_budget.default_daily_limit, v_user
    ) returning * into v_run;
    v_ids := v_ids || v_run.id;
  end loop;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, v_budget.product_id, 'chip_provisioning_budget', v_budget.id,
    'CHIP_PIPELINE_PLANNED', 'CHIP_PIPELINE',
    jsonb_build_object('count', p_count, 'areaCode', p_area_code, 'agentId', p_agent_id,
      'runIds', to_jsonb(v_ids), 'reason', left(btrim(p_reason), 500), 'externalEffects', false),
    v_user
  );
  return jsonb_build_object('runIds', to_jsonb(v_ids), 'usedThisMonth', v_used + p_count,
    'maxNumbersPerMonth', v_budget.max_numbers_per_month, 'externalEffects', false);
end;
$$;

create or replace function public.eva_chip_pipeline_cancel(
  p_empresa_id uuid,
  p_run_id uuid,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_run private.eva_chip_pipeline_runs;
begin
  select * into v_run from private.eva_chip_pipeline_runs
   where id = p_run_id and empresa_id = p_empresa_id for update;
  if not found then raise exception 'Chip run not found' using errcode = 'P0002'; end if;
  if v_run.status in ('assigned', 'cancelled') then
    return private.eva_chip_pipeline_run_json(v_run);
  end if;
  -- A number already requested at Salvy is not undone here (Salvy bills the
  -- whole month); the run stops and the device, if any, stays as it is.
  update private.eva_chip_pipeline_runs
     set status = 'cancelled', step_error_code = null, updated_at = now()
   where id = v_run.id returning * into v_run;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_run.empresa_id, v_run.product_id, 'chip_pipeline_run', v_run.id,
    'CHIP_PIPELINE_CANCELLED', 'CHIP_PIPELINE',
    jsonb_build_object('reason', left(btrim(coalesce(p_reason, '')), 500), 'externalEffects', false),
    v_user
  );
  return private.eva_chip_pipeline_run_json(v_run);
end;
$$;

create or replace function public.eva_chip_pipeline_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_budget private.eva_chip_provisioning_budgets;
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Chip pipeline overview access denied' using errcode = '42501';
  end if;
  select * into v_budget from private.eva_chip_provisioning_budgets where empresa_id = p_empresa_id;
  return jsonb_build_object(
    'budget', case when v_budget.id is null then null else private.eva_chip_pipeline_budget_json(v_budget) end,
    'runs', (
      select coalesce(jsonb_agg(private.eva_chip_pipeline_run_json(r) order by r.created_at desc), '[]'::jsonb)
        from (select * from private.eva_chip_pipeline_runs
               where empresa_id = p_empresa_id order by created_at desc limit 200) r
    ),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user)
  );
end;
$$;

-- Service role: lock one run for a step. Refuses when the kill switch is off
-- or the run is terminal. Returns what the Edge step needs, never credentials.
create or replace function public.eva_chip_pipeline_claim_step(p_run_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_run private.eva_chip_pipeline_runs;
  v_budget private.eva_chip_provisioning_budgets;
  v_salvy_status text;
  v_provider_resource_id text;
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
  if v_run.status in ('assigned', 'failed', 'cancelled') then
    raise exception 'Chip run is terminal' using errcode = '23514';
  end if;
  if v_run.salvy_request_id is not null then
    select status, provider_resource_id into v_salvy_status, v_provider_resource_id
      from private.eva_salvy_provisioning_requests where id = v_run.salvy_request_id;
  end if;
  update private.eva_chip_pipeline_runs
     set step_count = step_count + 1, last_step_at = now(), updated_at = now()
   where id = v_run.id returning * into v_run;
  return private.eva_chip_pipeline_run_json(v_run) || jsonb_build_object(
    'empresaId', v_run.empresa_id,
    'productId', v_run.product_id,
    'createdBy', v_run.created_by,
    'salvyRequestStatus', v_salvy_status,
    'salvyProviderResourceId', v_provider_resource_id,
    'inventoryItemIdByResource', (
      select i.id from private.eva_salvy_inventory_items i
       where v_provider_resource_id is not null and i.provider_resource_id = v_provider_resource_id
       limit 1
    )
  );
end;
$$;

-- Service role: record the outcome of a step. Only forward transitions (or
-- failed) are accepted; the Edge step never writes the table directly.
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

-- Service role: put the connected chip into the agent's rotation with the
-- warm-up daily limit (weight 1). Other bindings of the agent are untouched:
-- save_agent_device_pool replaces the whole pool, which is not what a new
-- chip joining should do.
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
  insert into public.agent_devices(agent_id, device_id, weight, daily_limit, lifecycle)
  values (v_run.agent_id, v_run.device_id, 1, v_run.daily_limit, 'active')
  on conflict (agent_id, device_id) do update
    set weight = 1, daily_limit = excluded.daily_limit, lifecycle = 'active';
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
      'dailyLimit', v_run.daily_limit, 'externalEffects', false),
    v_run.created_by
  );
  return private.eva_chip_pipeline_run_json(v_run);
end;
$$;

revoke all on function public.eva_chip_budget_set(uuid,uuid,boolean,integer,bigint,bigint,integer,text) from public, anon, service_role;
revoke all on function public.eva_chip_pipeline_attach_agent(uuid) from public, anon, authenticated;
grant execute on function public.eva_chip_pipeline_attach_agent(uuid) to service_role;
revoke all on function public.eva_chip_pipeline_plan(uuid,integer,text,uuid,text,text) from public, anon, service_role;
revoke all on function public.eva_chip_pipeline_cancel(uuid,uuid,text) from public, anon, service_role;
revoke all on function public.eva_chip_pipeline_overview(uuid) from public, anon, service_role;
revoke all on function public.eva_chip_pipeline_claim_step(uuid) from public, anon, authenticated;
revoke all on function public.eva_chip_pipeline_record_step(uuid,text,jsonb,text) from public, anon, authenticated;
grant execute on function public.eva_chip_budget_set(uuid,uuid,boolean,integer,bigint,bigint,integer,text) to authenticated;
grant execute on function public.eva_chip_pipeline_plan(uuid,integer,text,uuid,text,text) to authenticated;
grant execute on function public.eva_chip_pipeline_cancel(uuid,uuid,text) to authenticated;
grant execute on function public.eva_chip_pipeline_overview(uuid) to authenticated;
grant execute on function public.eva_chip_pipeline_claim_step(uuid) to service_role;
grant execute on function public.eva_chip_pipeline_record_step(uuid,text,jsonb,text) to service_role;

comment on table private.eva_chip_provisioning_budgets is
  'Owner budget and kill switch for the WhatsApp chip pipeline. Disabled by default; nothing is bought, created or assigned without an enabled budget.';
comment on table private.eva_chip_pipeline_runs is
  'One row per chip going through Salvy number -> UAZAPI instance -> pairing -> connected -> warm-up -> agent rotation. Provider calls stay in their governed functions; this is the orchestration state.';

commit;
