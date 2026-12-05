-- Capital-allocation input guard.
-- Prevent decision-support callers from manufacturing a safer case by
-- overriding starting cash, accounting balances or other non-operating facts.

begin;

create or replace function private.eva_financial_capital_allocation_guard()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_case jsonb;
  v_key text;
  v_overrides jsonb;
  v_allowed text[] := array[
    'new_paying_units_per_month',
    'churn_bps',
    'arpu_cents',
    'tax_bps',
    'delinquency_bps',
    'gateway_bps',
    'direct_cost_bps',
    'commission_bps',
    'cac_cents',
    'marketing_budget_cents',
    'shared_services_allocation_cents',
    'capex_cents',
    'consultation_utilization_bps',
    'consultation_cost_cents',
    'other_variable_cost_per_unit_cents',
    'sales_headcount',
    'seller_monthly_cost_cents'
  ]::text[];
begin
  if jsonb_typeof(coalesce(new.cases,'null'::jsonb)) <> 'array' then
    raise exception 'Capital allocation cases must be a JSON array' using errcode='22023';
  end if;
  if jsonb_array_length(new.cases) < 1 or jsonb_array_length(new.cases) > 12 then
    raise exception 'Capital allocation supports 1 to 12 cases' using errcode='22023';
  end if;

  for v_case in select value from jsonb_array_elements(new.cases) loop
    if coalesce((v_case->>'investmentCents')::numeric,0) < 0 then
      raise exception 'Capital allocation investment cannot be negative' using errcode='22023';
    end if;

    v_overrides := coalesce(v_case->'overrides','{}'::jsonb);
    if jsonb_typeof(v_overrides) <> 'object' or v_overrides = '{}'::jsonb then
      raise exception 'Capital allocation requires an explicit operational-effect override'
        using errcode='22023';
    end if;

    for v_key in select jsonb_object_keys(v_overrides) loop
      if not (v_key = any(v_allowed)) then
        raise exception 'Capital allocation override not allowed: %', v_key
          using errcode='22023';
      end if;
    end loop;
  end loop;

  return new;
end;
$$;

revoke all on function private.eva_financial_capital_allocation_guard()
  from public, anon, authenticated;

drop trigger if exists trg_eva_financial_capital_allocation_guard
  on public.eva_financial_capital_allocation_runs;
create trigger trg_eva_financial_capital_allocation_guard
before insert or update on public.eva_financial_capital_allocation_runs
for each row execute function private.eva_financial_capital_allocation_guard();

commit;
