-- EVA Financial Intelligence & Planning Engine
-- Planning/forecast/simulation layer over Finance V11.
-- It never becomes a second ledger and never moves real money.

begin;

-- ---------------------------------------------------------------------------
-- Access surface: additive, fail-closed, C-Level keeps wildcard authority.
-- ---------------------------------------------------------------------------

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values (
  'eva.finance_planning',
  false,
  jsonb_build_object(
    'external_money_effects', false,
    'simulation_mode', 'DRY_RUN_ONLY',
    'single_ledger', 'FINANCE_V11'
  )
)
on conflict (flag_key) do update
set config = private.eva_feature_flag_defaults.config || excluded.config;

update private.eva_capability_templates t
set capabilities = (
  select array_agg(distinct capability order by capability)
  from unnest(t.capabilities || array['finance.planning.read','finance.planning.manage']) capability
), updated_at = now()
where t.template_key = 'finance_manager';

-- ---------------------------------------------------------------------------
-- Model metadata. Product is a scope dimension only; Finance V11 remains actuals.
-- ---------------------------------------------------------------------------

create table if not exists public.eva_financial_models (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_key text,
  scope_type text not null default 'consolidated'
    check (scope_type in ('consolidated','product')),
  name text not null,
  currency text not null default 'BRL' check (currency = 'BRL'),
  status text not null default 'active' check (status in ('active','retired')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (
    (scope_type = 'consolidated' and product_key is null)
    or (scope_type = 'product' and nullif(trim(product_key),'') is not null)
  )
);

create unique index if not exists eva_financial_models_active_scope_uq
  on public.eva_financial_models (empresa_id, coalesce(product_key, '__CONSOLIDATED__'))
  where status = 'active';

create table if not exists public.eva_financial_model_versions (
  id uuid primary key default gen_random_uuid(),
  model_id uuid not null references public.eva_financial_models(id) on delete restrict,
  version integer not null check (version > 0),
  status text not null default 'draft'
    check (status in ('draft','approved','superseded','retired')),
  base_month date not null,
  horizon_months smallint not null default 36 check (horizon_months between 1 and 60),
  source_sha text,
  notes text,
  created_by uuid references auth.users(id) on delete set null,
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (model_id, version),
  check (date_trunc('month', base_month)::date = base_month)
);

create unique index if not exists eva_financial_model_versions_approved_uq
  on public.eva_financial_model_versions (model_id)
  where status = 'approved';

create table if not exists public.eva_financial_scenarios (
  id uuid primary key default gen_random_uuid(),
  model_version_id uuid not null references public.eva_financial_model_versions(id) on delete cascade,
  scenario_code text not null
    check (scenario_code in ('base','upside','downside','stress')),
  label text not null,
  description text,
  status text not null default 'draft' check (status in ('draft','approved','locked','retired')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (model_version_id, scenario_code)
);

create table if not exists public.eva_financial_assumptions (
  id uuid primary key default gen_random_uuid(),
  scenario_id uuid not null references public.eva_financial_scenarios(id) on delete cascade,
  driver_key text not null check (driver_key ~ '^[a-z][a-z0-9_]{1,63}$'),
  period_month date,
  value_numeric numeric not null,
  unit text not null check (unit in ('count','cents','bps','months','percent','ratio')),
  source_ref text,
  rationale text,
  confidence text not null default 'UNVERIFIED'
    check (confidence in ('UNVERIFIED','LOW','MEDIUM','HIGH','SOURCE_TIED')),
  status text not null default 'draft' check (status in ('draft','approved','superseded','retired')),
  created_by uuid references auth.users(id) on delete set null,
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (period_month is null or date_trunc('month', period_month)::date = period_month)
);

create unique index if not exists eva_financial_assumptions_current_uq
  on public.eva_financial_assumptions (
    scenario_id,
    driver_key,
    coalesce(period_month, date '1900-01-01')
  )
  where status in ('draft','approved');

create index if not exists eva_financial_assumptions_scenario_idx
  on public.eva_financial_assumptions (scenario_id, driver_key, period_month);

create table if not exists public.eva_financial_forecast_months (
  id uuid primary key default gen_random_uuid(),
  scenario_id uuid not null references public.eva_financial_scenarios(id) on delete cascade,
  period_month date not null,
  paying_units numeric not null default 0,
  new_units numeric not null default 0,
  churned_units numeric not null default 0,
  revenue_cents bigint not null default 0,
  direct_cost_cents bigint not null default 0,
  taxes_cents bigint not null default 0,
  delinquency_cents bigint not null default 0,
  gateway_cents bigint not null default 0,
  commission_cents bigint not null default 0,
  acquisition_cents bigint not null default 0,
  contribution_margin_cents bigint not null default 0,
  fixed_opex_cents bigint not null default 0,
  ebitda_cents bigint not null default 0,
  net_cash_flow_cents bigint not null default 0,
  ending_cash_cents bigint not null default 0,
  cac_cents bigint,
  ltv_cents bigint,
  payback_months numeric,
  break_even_units numeric,
  calculation_version text not null default 'eva-financial-intelligence-v1',
  generated_at timestamptz not null default now(),
  unique (scenario_id, period_month),
  check (date_trunc('month', period_month)::date = period_month)
);

create table if not exists public.eva_financial_decision_simulations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  model_version_id uuid not null references public.eva_financial_model_versions(id) on delete restrict,
  scenario_id uuid not null references public.eva_financial_scenarios(id) on delete restrict,
  question text not null,
  overrides jsonb not null default '{}'::jsonb,
  result jsonb not null,
  decision_state text not null
    check (decision_state in ('SAFE','WATCH','RISK','BLOCK_RECOMMENDED','HUMAN_APPROVAL_REQUIRED')),
  mode text not null default 'DRY_RUN' check (mode = 'DRY_RUN'),
  created_by uuid references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Direct browser writes remain denied. Reads are capability scoped.
-- ---------------------------------------------------------------------------

alter table public.eva_financial_models enable row level security;
alter table public.eva_financial_model_versions enable row level security;
alter table public.eva_financial_scenarios enable row level security;
alter table public.eva_financial_assumptions enable row level security;
alter table public.eva_financial_forecast_months enable row level security;
alter table public.eva_financial_decision_simulations enable row level security;

revoke insert, update, delete on public.eva_financial_models from authenticated;
revoke insert, update, delete on public.eva_financial_model_versions from authenticated;
revoke insert, update, delete on public.eva_financial_scenarios from authenticated;
revoke insert, update, delete on public.eva_financial_assumptions from authenticated;
revoke insert, update, delete on public.eva_financial_forecast_months from authenticated;
revoke insert, update, delete on public.eva_financial_decision_simulations from authenticated;

grant select on public.eva_financial_models to authenticated;
grant select on public.eva_financial_model_versions to authenticated;
grant select on public.eva_financial_scenarios to authenticated;
grant select on public.eva_financial_assumptions to authenticated;
grant select on public.eva_financial_forecast_months to authenticated;
grant select on public.eva_financial_decision_simulations to authenticated;

create or replace function private.eva_financial_can_read(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_finance_is_c_level(p_empresa_id)
      or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.planning.read')
      or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.management.read');
$$;

create or replace function private.eva_financial_can_manage(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_finance_is_c_level(p_empresa_id)
      or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.planning.manage');
$$;

revoke all on function private.eva_financial_can_read(uuid) from public, anon;
revoke all on function private.eva_financial_can_manage(uuid) from public, anon;

drop policy if exists eva_financial_models_read on public.eva_financial_models;
create policy eva_financial_models_read on public.eva_financial_models
for select to authenticated using (private.eva_financial_can_read(empresa_id));

drop policy if exists eva_financial_model_versions_read on public.eva_financial_model_versions;
create policy eva_financial_model_versions_read on public.eva_financial_model_versions
for select to authenticated using (
  exists (
    select 1 from public.eva_financial_models m
    where m.id = model_id and private.eva_financial_can_read(m.empresa_id)
  )
);

drop policy if exists eva_financial_scenarios_read on public.eva_financial_scenarios;
create policy eva_financial_scenarios_read on public.eva_financial_scenarios
for select to authenticated using (
  exists (
    select 1
    from public.eva_financial_model_versions v
    join public.eva_financial_models m on m.id = v.model_id
    where v.id = model_version_id and private.eva_financial_can_read(m.empresa_id)
  )
);

drop policy if exists eva_financial_assumptions_read on public.eva_financial_assumptions;
create policy eva_financial_assumptions_read on public.eva_financial_assumptions
for select to authenticated using (
  exists (
    select 1
    from public.eva_financial_scenarios s
    join public.eva_financial_model_versions v on v.id = s.model_version_id
    join public.eva_financial_models m on m.id = v.model_id
    where s.id = scenario_id and private.eva_financial_can_read(m.empresa_id)
  )
);

drop policy if exists eva_financial_forecast_months_read on public.eva_financial_forecast_months;
create policy eva_financial_forecast_months_read on public.eva_financial_forecast_months
for select to authenticated using (
  exists (
    select 1
    from public.eva_financial_scenarios s
    join public.eva_financial_model_versions v on v.id = s.model_version_id
    join public.eva_financial_models m on m.id = v.model_id
    where s.id = scenario_id and private.eva_financial_can_read(m.empresa_id)
  )
);

drop policy if exists eva_financial_decision_simulations_read on public.eva_financial_decision_simulations;
create policy eva_financial_decision_simulations_read on public.eva_financial_decision_simulations
for select to authenticated using (private.eva_financial_can_read(empresa_id));

-- ---------------------------------------------------------------------------
-- Driver lookup. Approved assumptions only; overrides exist only for DRY_RUN.
-- ---------------------------------------------------------------------------

create or replace function private.eva_financial_driver_value(
  p_scenario_id uuid,
  p_driver_key text,
  p_period_month date,
  p_overrides jsonb default '{}'::jsonb
) returns numeric
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_value numeric;
begin
  if p_overrides ? p_driver_key then
    begin
      return (p_overrides ->> p_driver_key)::numeric;
    exception when others then
      raise exception 'Invalid numeric override for %', p_driver_key using errcode='22023';
    end;
  end if;

  select a.value_numeric into v_value
  from public.eva_financial_assumptions a
  where a.scenario_id = p_scenario_id
    and a.driver_key = p_driver_key
    and a.status = 'approved'
    and (a.period_month = p_period_month or a.period_month is null)
  order by (a.period_month is not null) desc, a.updated_at desc
  limit 1;

  return coalesce(v_value, 0);
end;
$$;

revoke all on function private.eva_financial_driver_value(uuid,text,date,jsonb) from public, anon, authenticated;

create or replace function private.eva_financial_missing_core_drivers(p_scenario_id uuid)
returns text[]
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
with required(driver_key) as (
  select unnest(array[
    'starting_paying_units',
    'new_paying_units_per_month',
    'churn_bps',
    'arpu_cents',
    'starting_cash_cents',
    'tax_bps',
    'delinquency_bps',
    'gateway_bps',
    'direct_cost_bps',
    'commission_bps',
    'cac_cents',
    'marketing_budget_cents',
    'fixed_opex_cents',
    'shared_services_allocation_cents',
    'capex_cents',
    'debt_service_cents',
    'working_capital_change_cents'
  ]::text[])
)
select coalesce(array_agg(r.driver_key order by r.driver_key), '{}'::text[])
from required r
where not exists (
  select 1
  from public.eva_financial_assumptions a
  where a.scenario_id = p_scenario_id
    and a.driver_key = r.driver_key
    and a.period_month is null
    and a.status = 'approved'
);
$$;

revoke all on function private.eva_financial_missing_core_drivers(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Bootstrap and assumption governance commands.
-- ---------------------------------------------------------------------------

create or replace function public.eva_financial_bootstrap_model(
  p_empresa_id uuid,
  p_product_key text default null,
  p_name text default null,
  p_base_month date default date_trunc('month', current_date)::date,
  p_horizon_months smallint default 36
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_model public.eva_financial_models;
  v_version public.eva_financial_model_versions;
  v_next_version integer;
  v_scope_type text := case when nullif(trim(coalesce(p_product_key,'')),'') is null then 'consolidated' else 'product' end;
begin
  if v_actor is null or not private.eva_financial_can_manage(p_empresa_id) then
    raise exception 'Financial planning management capability required' using errcode='42501';
  end if;
  if p_horizon_months not between 1 and 60 then
    raise exception 'Horizon must be between 1 and 60 months' using errcode='22023';
  end if;
  if date_trunc('month', p_base_month)::date <> p_base_month then
    raise exception 'Base month must be the first day of a month' using errcode='22023';
  end if;

  select * into v_model
  from public.eva_financial_models m
  where m.empresa_id = p_empresa_id
    and coalesce(m.product_key,'') = coalesce(nullif(trim(coalesce(p_product_key,'')),''),'')
    and m.status = 'active'
  limit 1;

  if not found then
    insert into public.eva_financial_models(
      empresa_id, product_key, scope_type, name, created_by
    ) values (
      p_empresa_id,
      nullif(trim(coalesce(p_product_key,'')),''),
      v_scope_type,
      coalesce(nullif(trim(coalesce(p_name,'')),''), case when v_scope_type='consolidated' then 'Yatta Consolidado' else trim(p_product_key) end),
      v_actor
    ) returning * into v_model;
  end if;

  select coalesce(max(version),0)+1 into v_next_version
  from public.eva_financial_model_versions
  where model_id = v_model.id;

  insert into public.eva_financial_model_versions(
    model_id, version, status, base_month, horizon_months, created_by
  ) values (
    v_model.id, v_next_version, 'draft', p_base_month, p_horizon_months, v_actor
  ) returning * into v_version;

  insert into public.eva_financial_scenarios(
    model_version_id, scenario_code, label, description, created_by
  ) values
    (v_version.id, 'base', 'Base', 'Cenario operacional central', v_actor),
    (v_version.id, 'upside', 'Upside', 'Crescimento acima do plano', v_actor),
    (v_version.id, 'downside', 'Downside', 'Crescimento abaixo do plano', v_actor),
    (v_version.id, 'stress', 'Stress', 'Pressao severa em crescimento, custo e caixa', v_actor)
  on conflict (model_version_id, scenario_code) do nothing;

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    p_empresa_id, v_actor, 'financial_model.version.created', 'financial_model_version', v_version.id,
    'Financial planning model version created',
    jsonb_build_object(
      'modelId', v_model.id,
      'version', v_version.version,
      'productKey', v_model.product_key,
      'baseMonth', v_version.base_month,
      'horizonMonths', v_version.horizon_months,
      'externalMoneyEffects', false
    )
  );

  return jsonb_build_object(
    'modelId', v_model.id,
    'modelVersionId', v_version.id,
    'version', v_version.version,
    'status', v_version.status,
    'scopeType', v_model.scope_type,
    'productKey', v_model.product_key
  );
end;
$$;

create or replace function public.eva_financial_upsert_assumption(
  p_model_version_id uuid,
  p_scenario_code text,
  p_driver_key text,
  p_value_numeric numeric,
  p_unit text,
  p_source_ref text default null,
  p_rationale text default null,
  p_period_month date default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_scenario_id uuid;
  v_id uuid;
  v_status text;
begin
  select m.empresa_id, s.id into v_empresa_id, v_scenario_id
  from public.eva_financial_model_versions v
  join public.eva_financial_models m on m.id = v.model_id
  join public.eva_financial_scenarios s on s.model_version_id = v.id and s.scenario_code = p_scenario_code
  where v.id = p_model_version_id and v.status = 'draft';

  if not found or v_actor is null or not private.eva_financial_can_manage(v_empresa_id) then
    raise exception 'Draft model version with planning management capability required' using errcode='42501';
  end if;
  if p_driver_key !~ '^[a-z][a-z0-9_]{1,63}$' then
    raise exception 'Invalid driver key' using errcode='22023';
  end if;
  if p_unit not in ('count','cents','bps','months','percent','ratio') then
    raise exception 'Invalid driver unit' using errcode='22023';
  end if;
  if p_period_month is not null and date_trunc('month', p_period_month)::date <> p_period_month then
    raise exception 'Period month must be the first day of a month' using errcode='22023';
  end if;

  -- C-Level assumptions are immediately approved; finance managers submit draft.
  v_status := case when private.eva_finance_is_c_level(v_empresa_id) then 'approved' else 'draft' end;

  update public.eva_financial_assumptions
  set status = 'superseded', updated_at = now()
  where scenario_id = v_scenario_id
    and driver_key = p_driver_key
    and period_month is not distinct from p_period_month
    and status in ('draft','approved');

  insert into public.eva_financial_assumptions(
    scenario_id, driver_key, period_month, value_numeric, unit,
    source_ref, rationale, confidence, status, created_by, approved_by, approved_at
  ) values (
    v_scenario_id, p_driver_key, p_period_month, p_value_numeric, p_unit,
    nullif(trim(coalesce(p_source_ref,'')),''),
    nullif(trim(coalesce(p_rationale,'')),''),
    case when nullif(trim(coalesce(p_source_ref,'')),'') is null then 'UNVERIFIED' else 'SOURCE_TIED' end,
    v_status, v_actor,
    case when v_status='approved' then v_actor else null end,
    case when v_status='approved' then now() else null end
  ) returning id into v_id;

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    v_empresa_id, v_actor, 'financial_assumption.changed', 'financial_assumption', v_id,
    coalesce(nullif(trim(coalesce(p_rationale,'')),''),'Assumption updated'),
    jsonb_build_object(
      'scenarioCode', p_scenario_code,
      'driverKey', p_driver_key,
      'value', p_value_numeric,
      'unit', p_unit,
      'status', v_status,
      'periodMonth', p_period_month
    )
  );

  return jsonb_build_object('assumptionId',v_id,'status',v_status,'scenarioCode',p_scenario_code,'driverKey',p_driver_key);
end;
$$;

create or replace function public.eva_financial_approve_assumption(
  p_assumption_id uuid,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_assumption public.eva_financial_assumptions;
begin
  select a.* into v_assumption
  from public.eva_financial_assumptions a
  where a.id = p_assumption_id and a.status = 'draft'
  for update;

  if not found then
    raise exception 'Draft assumption not found' using errcode='22023';
  end if;

  select m.empresa_id into v_empresa_id
  from public.eva_financial_scenarios s
  join public.eva_financial_model_versions v on v.id = s.model_version_id
  join public.eva_financial_models m on m.id = v.model_id
  where s.id = v_assumption.scenario_id;

  if v_actor is null or not private.eva_finance_is_c_level(v_empresa_id) then
    raise exception 'C-Level approval required' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Approval reason is required' using errcode='22023';
  end if;

  update public.eva_financial_assumptions
  set status='approved', approved_by=v_actor, approved_at=now(), updated_at=now(),
      rationale=coalesce(rationale,'') || case when coalesce(rationale,'')='' then '' else E'\n' end || 'Approval: ' || trim(p_reason)
  where id=p_assumption_id;

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    v_empresa_id, v_actor, 'financial_assumption.approved', 'financial_assumption', p_assumption_id,
    trim(p_reason), jsonb_build_object('status','approved')
  );

  return jsonb_build_object('assumptionId',p_assumption_id,'status','approved');
end;
$$;

-- ---------------------------------------------------------------------------
-- Deterministic projection engine. No LLM is used for calculation.
-- ---------------------------------------------------------------------------

create or replace function private.eva_financial_project(
  p_scenario_id uuid,
  p_overrides jsonb default '{}'::jsonb,
  p_persist boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_version public.eva_financial_model_versions;
  v_model public.eva_financial_models;
  v_missing text[];
  v_month date;
  v_i integer;
  v_units numeric;
  v_prev_units numeric;
  v_new_units numeric;
  v_churned numeric;
  v_churn_bps numeric;
  v_arpu numeric;
  v_revenue numeric;
  v_tax numeric;
  v_delinquency numeric;
  v_gateway numeric;
  v_direct_cost numeric;
  v_commission numeric;
  v_acquisition numeric;
  v_contribution numeric;
  v_fixed_opex numeric;
  v_ebitda numeric;
  v_net_cash numeric;
  v_ending_cash numeric;
  v_cac numeric;
  v_unit_contribution numeric;
  v_ltv numeric;
  v_payback numeric;
  v_break_even numeric;
  v_rows jsonb := '[]'::jsonb;
  v_total_revenue numeric := 0;
  v_total_ebitda numeric := 0;
  v_min_cash numeric := null;
  v_state text;
begin
  select v.* into v_version
  from public.eva_financial_model_versions v
  join public.eva_financial_scenarios s on s.model_version_id=v.id
  where s.id=p_scenario_id;
  if not found then raise exception 'Scenario not found' using errcode='22023'; end if;

  select * into v_model from public.eva_financial_models where id=v_version.model_id;
  v_missing := private.eva_financial_missing_core_drivers(p_scenario_id);
  if coalesce(array_length(v_missing,1),0) > 0 and p_overrides = '{}'::jsonb then
    return jsonb_build_object(
      'status','MISSING_ASSUMPTIONS',
      'missingDrivers',v_missing,
      'externalMoneyEffects',false,
      'calculationEngine','DETERMINISTIC_V1'
    );
  end if;

  v_prev_units := private.eva_financial_driver_value(p_scenario_id,'starting_paying_units',v_version.base_month,p_overrides);
  v_ending_cash := private.eva_financial_driver_value(p_scenario_id,'starting_cash_cents',v_version.base_month,p_overrides);

  for v_i in 0..(v_version.horizon_months-1) loop
    v_month := (v_version.base_month + make_interval(months => v_i))::date;
    v_new_units := private.eva_financial_driver_value(p_scenario_id,'new_paying_units_per_month',v_month,p_overrides);
    v_churn_bps := private.eva_financial_driver_value(p_scenario_id,'churn_bps',v_month,p_overrides);
    v_churned := greatest(0, v_prev_units * v_churn_bps / 10000.0);
    v_units := greatest(0, v_prev_units + v_new_units - v_churned);
    v_arpu := private.eva_financial_driver_value(p_scenario_id,'arpu_cents',v_month,p_overrides);
    v_revenue := greatest(0, v_units * v_arpu);

    v_tax := v_revenue * private.eva_financial_driver_value(p_scenario_id,'tax_bps',v_month,p_overrides) / 10000.0;
    v_delinquency := v_revenue * private.eva_financial_driver_value(p_scenario_id,'delinquency_bps',v_month,p_overrides) / 10000.0;
    v_gateway := v_revenue * private.eva_financial_driver_value(p_scenario_id,'gateway_bps',v_month,p_overrides) / 10000.0;
    v_direct_cost :=
      v_revenue * private.eva_financial_driver_value(p_scenario_id,'direct_cost_bps',v_month,p_overrides) / 10000.0
      + v_units
        * private.eva_financial_driver_value(p_scenario_id,'consultation_utilization_bps',v_month,p_overrides) / 10000.0
        * private.eva_financial_driver_value(p_scenario_id,'consultation_cost_cents',v_month,p_overrides)
      + v_units * private.eva_financial_driver_value(p_scenario_id,'other_variable_cost_per_unit_cents',v_month,p_overrides);
    v_commission := v_revenue * private.eva_financial_driver_value(p_scenario_id,'commission_bps',v_month,p_overrides) / 10000.0;
    v_acquisition := greatest(0, v_new_units) * private.eva_financial_driver_value(p_scenario_id,'cac_cents',v_month,p_overrides);

    v_contribution := v_revenue - v_tax - v_delinquency - v_gateway - v_direct_cost - v_commission - v_acquisition;
    v_fixed_opex :=
      private.eva_financial_driver_value(p_scenario_id,'fixed_opex_cents',v_month,p_overrides)
      + private.eva_financial_driver_value(p_scenario_id,'shared_services_allocation_cents',v_month,p_overrides)
      + private.eva_financial_driver_value(p_scenario_id,'marketing_budget_cents',v_month,p_overrides)
      + private.eva_financial_driver_value(p_scenario_id,'sales_headcount',v_month,p_overrides)
        * private.eva_financial_driver_value(p_scenario_id,'seller_monthly_cost_cents',v_month,p_overrides);

    v_ebitda := v_contribution - v_fixed_opex;
    v_net_cash := v_ebitda
      - private.eva_financial_driver_value(p_scenario_id,'capex_cents',v_month,p_overrides)
      - private.eva_financial_driver_value(p_scenario_id,'debt_service_cents',v_month,p_overrides)
      - private.eva_financial_driver_value(p_scenario_id,'working_capital_change_cents',v_month,p_overrides);
    v_ending_cash := v_ending_cash + v_net_cash;

    v_cac := case when v_new_units > 0 then
      (v_acquisition + private.eva_financial_driver_value(p_scenario_id,'marketing_budget_cents',v_month,p_overrides)) / v_new_units
      else null end;
    v_unit_contribution := case when v_units > 0 then v_contribution / v_units else null end;
    v_ltv := case when v_unit_contribution is not null and v_churn_bps > 0
      then v_unit_contribution / (v_churn_bps / 10000.0) else null end;
    v_payback := case when v_cac is not null and v_unit_contribution is not null and v_unit_contribution > 0
      then v_cac / v_unit_contribution else null end;
    v_break_even := case when v_unit_contribution is not null and v_unit_contribution > 0
      then v_fixed_opex / v_unit_contribution else null end;

    if p_persist then
      insert into public.eva_financial_forecast_months(
        scenario_id, period_month, paying_units, new_units, churned_units,
        revenue_cents, direct_cost_cents, taxes_cents, delinquency_cents, gateway_cents,
        commission_cents, acquisition_cents, contribution_margin_cents, fixed_opex_cents,
        ebitda_cents, net_cash_flow_cents, ending_cash_cents, cac_cents, ltv_cents,
        payback_months, break_even_units, generated_at
      ) values (
        p_scenario_id, v_month, v_units, v_new_units, v_churned,
        round(v_revenue)::bigint, round(v_direct_cost)::bigint, round(v_tax)::bigint,
        round(v_delinquency)::bigint, round(v_gateway)::bigint, round(v_commission)::bigint,
        round(v_acquisition)::bigint, round(v_contribution)::bigint, round(v_fixed_opex)::bigint,
        round(v_ebitda)::bigint, round(v_net_cash)::bigint, round(v_ending_cash)::bigint,
        case when v_cac is null then null else round(v_cac)::bigint end,
        case when v_ltv is null then null else round(v_ltv)::bigint end,
        v_payback, v_break_even, now()
      )
      on conflict (scenario_id, period_month) do update set
        paying_units=excluded.paying_units,
        new_units=excluded.new_units,
        churned_units=excluded.churned_units,
        revenue_cents=excluded.revenue_cents,
        direct_cost_cents=excluded.direct_cost_cents,
        taxes_cents=excluded.taxes_cents,
        delinquency_cents=excluded.delinquency_cents,
        gateway_cents=excluded.gateway_cents,
        commission_cents=excluded.commission_cents,
        acquisition_cents=excluded.acquisition_cents,
        contribution_margin_cents=excluded.contribution_margin_cents,
        fixed_opex_cents=excluded.fixed_opex_cents,
        ebitda_cents=excluded.ebitda_cents,
        net_cash_flow_cents=excluded.net_cash_flow_cents,
        ending_cash_cents=excluded.ending_cash_cents,
        cac_cents=excluded.cac_cents,
        ltv_cents=excluded.ltv_cents,
        payback_months=excluded.payback_months,
        break_even_units=excluded.break_even_units,
        generated_at=now();
    end if;

    v_rows := v_rows || jsonb_build_array(jsonb_build_object(
      'periodMonth',v_month,
      'payingUnits',round(v_units,2),
      'newUnits',round(v_new_units,2),
      'churnedUnits',round(v_churned,2),
      'revenueCents',round(v_revenue)::bigint,
      'contributionMarginCents',round(v_contribution)::bigint,
      'ebitdaCents',round(v_ebitda)::bigint,
      'netCashFlowCents',round(v_net_cash)::bigint,
      'endingCashCents',round(v_ending_cash)::bigint,
      'cacCents',case when v_cac is null then null else round(v_cac)::bigint end,
      'ltvCents',case when v_ltv is null then null else round(v_ltv)::bigint end,
      'paybackMonths',case when v_payback is null then null else round(v_payback,2) end,
      'breakEvenUnits',case when v_break_even is null then null else round(v_break_even,2) end
    ));

    v_total_revenue := v_total_revenue + v_revenue;
    v_total_ebitda := v_total_ebitda + v_ebitda;
    v_min_cash := case when v_min_cash is null then v_ending_cash else least(v_min_cash,v_ending_cash) end;
    v_prev_units := v_units;
  end loop;

  v_state := case
    when v_min_cash < 0 then 'BLOCK_RECOMMENDED'
    when v_total_ebitda < 0 then 'RISK'
    when v_min_cash < private.eva_financial_driver_value(p_scenario_id,'minimum_cash_reserve_cents',v_version.base_month,p_overrides) then 'WATCH'
    else 'SAFE'
  end;

  return jsonb_build_object(
    'status','OK',
    'decisionState',v_state,
    'modelId',v_model.id,
    'modelVersionId',v_version.id,
    'scenarioId',p_scenario_id,
    'productKey',v_model.product_key,
    'horizonMonths',v_version.horizon_months,
    'totalRevenueCents',round(v_total_revenue)::bigint,
    'totalEbitdaCents',round(v_total_ebitda)::bigint,
    'endingCashCents',round(v_ending_cash)::bigint,
    'minimumCashCents',round(coalesce(v_min_cash,0))::bigint,
    'months',v_rows,
    'externalMoneyEffects',false,
    'calculationEngine','DETERMINISTIC_V1'
  );
end;
$$;

revoke all on function private.eva_financial_project(uuid,jsonb,boolean) from public, anon, authenticated;

create or replace function public.eva_financial_generate_forecast(
  p_model_version_id uuid,
  p_scenario_code text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_scenario_id uuid;
  v_result jsonb;
begin
  select m.empresa_id, s.id into v_empresa_id, v_scenario_id
  from public.eva_financial_model_versions v
  join public.eva_financial_models m on m.id=v.model_id
  join public.eva_financial_scenarios s on s.model_version_id=v.id and s.scenario_code=p_scenario_code
  where v.id=p_model_version_id and v.status in ('draft','approved');

  if not found or v_actor is null or not private.eva_financial_can_manage(v_empresa_id) then
    raise exception 'Financial planning management capability required' using errcode='42501';
  end if;

  v_result := private.eva_financial_project(v_scenario_id,'{}'::jsonb,true);

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    v_empresa_id, v_actor, 'financial_forecast.generated', 'financial_scenario', v_scenario_id,
    'Deterministic financial forecast generated',
    jsonb_build_object('scenarioCode',p_scenario_code,'status',v_result->>'status','externalMoneyEffects',false)
  );

  return v_result;
end;
$$;

create or replace function public.eva_financial_simulate(
  p_model_version_id uuid,
  p_scenario_code text,
  p_question text,
  p_overrides jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_scenario_id uuid;
  v_result jsonb;
  v_simulation_id uuid;
  v_state text;
begin
  select m.empresa_id, s.id into v_empresa_id, v_scenario_id
  from public.eva_financial_model_versions v
  join public.eva_financial_models m on m.id=v.model_id
  join public.eva_financial_scenarios s on s.model_version_id=v.id and s.scenario_code=p_scenario_code
  where v.id=p_model_version_id and v.status in ('draft','approved');

  if not found or v_actor is null or not private.eva_financial_can_read(v_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_question,'')),'') is null then
    raise exception 'Simulation question is required' using errcode='22023';
  end if;
  if jsonb_typeof(coalesce(p_overrides,'{}'::jsonb)) <> 'object' then
    raise exception 'Simulation overrides must be a JSON object' using errcode='22023';
  end if;

  v_result := private.eva_financial_project(v_scenario_id,coalesce(p_overrides,'{}'::jsonb),false);
  v_state := coalesce(v_result->>'decisionState','HUMAN_APPROVAL_REQUIRED');

  insert into public.eva_financial_decision_simulations(
    empresa_id, model_version_id, scenario_id, question, overrides, result,
    decision_state, created_by
  ) values (
    v_empresa_id, p_model_version_id, v_scenario_id, trim(p_question),
    coalesce(p_overrides,'{}'::jsonb), v_result,
    case when v_state in ('SAFE','WATCH','RISK','BLOCK_RECOMMENDED','HUMAN_APPROVAL_REQUIRED')
      then v_state else 'HUMAN_APPROVAL_REQUIRED' end,
    v_actor
  ) returning id into v_simulation_id;

  return v_result || jsonb_build_object(
    'simulationId',v_simulation_id,
    'mode','DRY_RUN',
    'humanApprovalRequiredForRealEffect',true
  );
end;
$$;

create or replace function public.eva_financial_approve_model_version(
  p_model_version_id uuid,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_model_id uuid;
  v_missing text[];
  v_scenario record;
begin
  select m.empresa_id, m.id into v_empresa_id, v_model_id
  from public.eva_financial_model_versions v
  join public.eva_financial_models m on m.id=v.model_id
  where v.id=p_model_version_id and v.status='draft'
  for update of v;

  if not found then raise exception 'Draft model version not found' using errcode='22023'; end if;
  if v_actor is null or not private.eva_finance_is_c_level(v_empresa_id) then
    raise exception 'C-Level model approval required' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Approval reason is required' using errcode='22023';
  end if;

  for v_scenario in
    select id, scenario_code from public.eva_financial_scenarios where model_version_id=p_model_version_id
  loop
    v_missing := private.eva_financial_missing_core_drivers(v_scenario.id);
    if coalesce(array_length(v_missing,1),0) > 0 then
      raise exception 'Scenario % is missing approved drivers: %', v_scenario.scenario_code, array_to_string(v_missing, ', ')
        using errcode='22023';
    end if;
  end loop;

  update public.eva_financial_model_versions
  set status='superseded', updated_at=now()
  where model_id=v_model_id and status='approved';

  update public.eva_financial_model_versions
  set status='approved', approved_by=v_actor, approved_at=now(), updated_at=now(),
      notes=coalesce(notes,'') || case when coalesce(notes,'')='' then '' else E'\n' end || 'Approval: ' || trim(p_reason)
  where id=p_model_version_id;

  update public.eva_financial_scenarios
  set status='approved', updated_at=now()
  where model_version_id=p_model_version_id and status='draft';

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    v_empresa_id, v_actor, 'financial_model.version.approved', 'financial_model_version', p_model_version_id,
    trim(p_reason), jsonb_build_object('status','approved','externalMoneyEffects',false)
  );

  return jsonb_build_object('modelVersionId',p_model_version_id,'status','approved');
end;
$$;

-- ---------------------------------------------------------------------------
-- Unified read model: actuals from Finance V11 + projections from planning.
-- ---------------------------------------------------------------------------

create or replace function public.eva_financial_intelligence_summary(
  p_empresa_id uuid,
  p_product_key text default null,
  p_scenario_code text default 'base',
  p_period_month date default date_trunc('month', current_date)::date
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_model public.eva_financial_models;
  v_version public.eva_financial_model_versions;
  v_scenario public.eva_financial_scenarios;
  v_actual_revenue bigint := 0;
  v_actual_net_receipts bigint := 0;
  v_actual_payables bigint := 0;
  v_assumptions jsonb := '[]'::jsonb;
  v_months jsonb := '[]'::jsonb;
  v_scenarios jsonb := '[]'::jsonb;
  v_missing text[] := '{}'::text[];
  v_current_month jsonb := '{}'::jsonb;
begin
  if auth.uid() is null or not private.eva_financial_can_read(p_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;
  if date_trunc('month', p_period_month)::date <> p_period_month then
    raise exception 'Period month must be the first day of a month' using errcode='22023';
  end if;

  select coalesce(sum(p.amount_cents),0)::bigint into v_actual_revenue
  from public.eva_finance_payments p
  join public.eva_finance_installments i on i.id=p.installment_id
  join public.eva_finance_contracts c on c.id=i.contract_id
  left join public.eva_finance_offers o on o.id=c.offer_id
  where p.empresa_id=p_empresa_id
    and p.status='confirmed'
    and p.paid_at >= p_period_month::timestamptz
    and p.paid_at < (p_period_month + interval '1 month')::timestamptz
    and (p_product_key is null or o.product_key=p_product_key);

  select coalesce(sum(r.net_amount_cents),0)::bigint into v_actual_net_receipts
  from public.eva_finance_receivables r
  join public.eva_finance_payments p on p.id=r.payment_id
  join public.eva_finance_installments i on i.id=p.installment_id
  join public.eva_finance_contracts c on c.id=i.contract_id
  left join public.eva_finance_offers o on o.id=c.offer_id
  where p.empresa_id=p_empresa_id
    and r.status in ('available','settled')
    and p.paid_at >= p_period_month::timestamptz
    and p.paid_at < (p_period_month + interval '1 month')::timestamptz
    and (p_product_key is null or o.product_key=p_product_key);

  -- Payables currently do not carry reliable product attribution in Finance V11;
  -- consolidated actual remains authoritative and product view is explicitly N/D.
  if p_product_key is null then
    select coalesce(sum(amount_cents),0)::bigint into v_actual_payables
    from public.eva_finance_payables
    where empresa_id=p_empresa_id
      and status in ('approved','paid')
      and due_date >= p_period_month
      and due_date < (p_period_month + interval '1 month')::date;
  end if;

  select * into v_model
  from public.eva_financial_models m
  where m.empresa_id=p_empresa_id
    and coalesce(m.product_key,'')=coalesce(nullif(trim(coalesce(p_product_key,'')),''),'')
    and m.status='active'
  limit 1;

  if not found then
    return jsonb_build_object(
      'readiness','MODEL_NOT_CONFIGURED',
      'empresaId',p_empresa_id,
      'productKey',p_product_key,
      'periodMonth',p_period_month,
      'actuals',jsonb_build_object(
        'revenueCents',v_actual_revenue,
        'netReceiptsCents',v_actual_net_receipts,
        'payablesCents',case when p_product_key is null then to_jsonb(v_actual_payables) else 'null'::jsonb end,
        'payablesProductAttribution','N/D'
      ),
      'scenarios','[]'::jsonb,
      'assumptions','[]'::jsonb,
      'forecastMonths','[]'::jsonb,
      'externalMoneyEffects',false
    );
  end if;

  select * into v_version
  from public.eva_financial_model_versions
  where model_id=v_model.id and status in ('approved','draft')
  order by case status when 'approved' then 0 else 1 end, version desc
  limit 1;

  if not found then
    return jsonb_build_object(
      'readiness','MODEL_VERSION_NOT_CONFIGURED',
      'modelId',v_model.id,
      'actuals',jsonb_build_object('revenueCents',v_actual_revenue,'netReceiptsCents',v_actual_net_receipts,'payablesCents',v_actual_payables),
      'externalMoneyEffects',false
    );
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',s.id,'code',s.scenario_code,'label',s.label,'status',s.status
  ) order by case s.scenario_code when 'base' then 0 when 'upside' then 1 when 'downside' then 2 else 3 end),'[]'::jsonb)
  into v_scenarios
  from public.eva_financial_scenarios s
  where s.model_version_id=v_version.id and s.status<>'retired';

  select * into v_scenario
  from public.eva_financial_scenarios
  where model_version_id=v_version.id and scenario_code=p_scenario_code and status<>'retired';

  if not found then
    select * into v_scenario
    from public.eva_financial_scenarios
    where model_version_id=v_version.id and scenario_code='base';
  end if;

  v_missing := private.eva_financial_missing_core_drivers(v_scenario.id);

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',a.id,
    'driverKey',a.driver_key,
    'periodMonth',a.period_month,
    'value',a.value_numeric,
    'unit',a.unit,
    'sourceRef',a.source_ref,
    'rationale',a.rationale,
    'confidence',a.confidence,
    'status',a.status
  ) order by a.driver_key,a.period_month nulls first),'[]'::jsonb)
  into v_assumptions
  from public.eva_financial_assumptions a
  where a.scenario_id=v_scenario.id and a.status in ('draft','approved');

  select coalesce(jsonb_agg(jsonb_build_object(
    'periodMonth',f.period_month,
    'payingUnits',f.paying_units,
    'newUnits',f.new_units,
    'churnedUnits',f.churned_units,
    'revenueCents',f.revenue_cents,
    'contributionMarginCents',f.contribution_margin_cents,
    'ebitdaCents',f.ebitda_cents,
    'netCashFlowCents',f.net_cash_flow_cents,
    'endingCashCents',f.ending_cash_cents,
    'cacCents',f.cac_cents,
    'ltvCents',f.ltv_cents,
    'paybackMonths',f.payback_months,
    'breakEvenUnits',f.break_even_units,
    'generatedAt',f.generated_at
  ) order by f.period_month),'[]'::jsonb)
  into v_months
  from public.eva_financial_forecast_months f
  where f.scenario_id=v_scenario.id;

  select coalesce(to_jsonb(x),'{}'::jsonb) into v_current_month
  from (
    select
      f.period_month as "periodMonth",
      f.paying_units as "payingUnits",
      f.revenue_cents as "revenueCents",
      f.contribution_margin_cents as "contributionMarginCents",
      f.ebitda_cents as "ebitdaCents",
      f.net_cash_flow_cents as "netCashFlowCents",
      f.ending_cash_cents as "endingCashCents",
      f.cac_cents as "cacCents",
      f.ltv_cents as "ltvCents",
      f.payback_months as "paybackMonths",
      f.break_even_units as "breakEvenUnits"
    from public.eva_financial_forecast_months f
    where f.scenario_id=v_scenario.id and f.period_month=p_period_month
    limit 1
  ) x;

  return jsonb_build_object(
    'readiness',case
      when coalesce(array_length(v_missing,1),0)>0 then 'MISSING_ASSUMPTIONS'
      when jsonb_array_length(v_months)=0 then 'FORECAST_NOT_GENERATED'
      else 'READY'
    end,
    'empresaId',p_empresa_id,
    'productKey',p_product_key,
    'periodMonth',p_period_month,
    'model',jsonb_build_object(
      'id',v_model.id,'name',v_model.name,'scopeType',v_model.scope_type,'productKey',v_model.product_key
    ),
    'modelVersion',jsonb_build_object(
      'id',v_version.id,'version',v_version.version,'status',v_version.status,
      'baseMonth',v_version.base_month,'horizonMonths',v_version.horizon_months,'sourceSha',v_version.source_sha
    ),
    'selectedScenario',jsonb_build_object('id',v_scenario.id,'code',v_scenario.scenario_code,'label',v_scenario.label,'status',v_scenario.status),
    'scenarios',v_scenarios,
    'missingDrivers',to_jsonb(v_missing),
    'assumptions',v_assumptions,
    'forecastMonths',v_months,
    'currentForecast',v_current_month,
    'actuals',jsonb_build_object(
      'revenueCents',v_actual_revenue,
      'netReceiptsCents',v_actual_net_receipts,
      'payablesCents',case when p_product_key is null then to_jsonb(v_actual_payables) else 'null'::jsonb end,
      'payablesProductAttribution',case when p_product_key is null then 'CONSOLIDATED' else 'N/D' end
    ),
    'authority',jsonb_build_object(
      'actuals','FINANCE_V11',
      'rules','EDEN',
      'planning','EVA_FINANCIAL_INTELLIGENCE',
      'realEffects','COMMAND_BUS_PLUS_FINANCE_V11_WITH_SEPARATE_GO'
    ),
    'externalMoneyEffects',false
  );
end;
$$;

revoke all on function public.eva_financial_bootstrap_model(uuid,text,text,date,smallint) from public, anon;
revoke all on function public.eva_financial_upsert_assumption(uuid,text,text,numeric,text,text,text,date) from public, anon;
revoke all on function public.eva_financial_approve_assumption(uuid,text) from public, anon;
revoke all on function public.eva_financial_generate_forecast(uuid,text) from public, anon;
revoke all on function public.eva_financial_simulate(uuid,text,text,jsonb) from public, anon;
revoke all on function public.eva_financial_approve_model_version(uuid,text) from public, anon;
revoke all on function public.eva_financial_intelligence_summary(uuid,text,text,date) from public, anon;

grant execute on function public.eva_financial_bootstrap_model(uuid,text,text,date,smallint) to authenticated;
grant execute on function public.eva_financial_upsert_assumption(uuid,text,text,numeric,text,text,text,date) to authenticated;
grant execute on function public.eva_financial_approve_assumption(uuid,text) to authenticated;
grant execute on function public.eva_financial_generate_forecast(uuid,text) to authenticated;
grant execute on function public.eva_financial_simulate(uuid,text,text,jsonb) to authenticated;
grant execute on function public.eva_financial_approve_model_version(uuid,text) to authenticated;
grant execute on function public.eva_financial_intelligence_summary(uuid,text,text,date) to authenticated;

commit;
