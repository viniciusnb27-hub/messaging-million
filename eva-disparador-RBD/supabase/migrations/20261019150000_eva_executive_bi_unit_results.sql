-- Executive BI: per-unit management result and contribution margin.
--
-- Until now public.eva_executive_bi_summary returned the consolidated corporate
-- DRE plus a bare list of active business units (id, code, name, unitType,
-- consolidationMode). The UI type (EvaExecutiveBiUnit) already expected
-- managementResultCents and contributionMarginCents per unit, and /gestao/bi
-- only renders the unit ranking when those numbers exist, so the ranking never
-- showed.
--
-- This redefinition keeps the same signature, the same capability gate
-- (bi.executive.read), the same top-level keys (dre, units, calculatedAt) and
-- the same per-unit keys. It ADDS, per unit, managementResultCents and
-- contributionMarginCents computed by public.eva_management_dre_scoped on the
-- CORPORATE ledger scope for the requested period and unit. That is exactly
-- the base of the consolidated DRE in the same payload: same aggregates table
-- (private.eva_finance_monthly_aggregates), same month bucketing and the same
-- franchise-share basis gate (unverified legacy share rows are already
-- excluded upstream). Summing the units therefore reconciles with the
-- consolidated DRE, except for entries that carry no business unit.
--
-- The 'unit_internal' scope is intentionally NOT used here: it is the
-- franchise owner's own ledger view and requires per-unit assignment that an
-- executive reader does not have. Using the corporate scope means the per-unit
-- authorization inside eva_management_dre_scoped is satisfied by the same
-- bi.executive.read capability already checked by this function, so no new
-- data becomes visible to anyone who could not read the consolidated DRE.
--
-- SECURITY DEFINER is kept: the function was already DEFINER (it reads
-- private.* tables) and execution stays limited to authenticated. search_path
-- is now empty with fully qualified names, matching the newer functions in
-- this area. Purely additive: no table, column or grant changes.
--
-- Deployment note: this migration redefines a read model only. It has NOT been
-- applied to production by the author and must be applied by the owner after
-- review (prod and repo migrations are reconciled manually; never `db push`).

create or replace function public.eva_executive_bi_summary(
  p_empresa_id uuid,
  p_period_start date,
  p_period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_dre jsonb;
  v_units jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id, v_user, 'bi.executive.read') then
    raise exception 'Sem acesso BI executivo' using errcode = '42501';
  end if;

  -- Consolidated corporate DRE (all business unit keys, same as before via
  -- eva_management_dre, which delegates to the scoped function with 'corporate').
  v_dre := public.eva_management_dre_scoped(p_empresa_id, p_period_start, p_period_end, null, 'corporate');

  -- One scoped DRE per active unit on the same corporate ledger, so each unit
  -- row carries the two numbers the executive ranking needs.
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', u.id,
        'code', u.code,
        'name', u.name,
        'unitType', u.unit_type,
        'consolidationMode', u.consolidation_mode,
        'managementResultCents', (unit_dre.payload ->> 'managementResultCents')::bigint,
        'contributionMarginCents', (unit_dre.payload ->> 'contributionMarginCents')::bigint
      )
      order by u.name
    ),
    '[]'::jsonb
  )
  into v_units
  from private.eva_business_units u
  cross join lateral (
    select public.eva_management_dre_scoped(p_empresa_id, p_period_start, p_period_end, u.id, 'corporate') as payload
  ) as unit_dre
  where u.empresa_id = p_empresa_id
    and u.active;

  return jsonb_build_object('dre', v_dre, 'units', v_units, 'calculatedAt', now());
end;
$$;

comment on function public.eva_executive_bi_summary(uuid, date, date) is
  'Executive BI read model: consolidated corporate DRE plus active business units, each with managementResultCents and contributionMarginCents from eva_management_dre_scoped on the corporate ledger for the same period. Gated by bi.executive.read.';

-- Re-assert the execution surface (unchanged): browser roles only via authenticated.
revoke all on function public.eva_executive_bi_summary(uuid, date, date) from public, anon, authenticated;
grant execute on function public.eva_executive_bi_summary(uuid, date, date) to authenticated;
