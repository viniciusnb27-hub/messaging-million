begin;

create extension if not exists pgtap with schema extensions;
select plan(15);

-- Fixture: one tenant, an executive reader (bi.executive.read via override),
-- a plain member without the capability, two active units, one inactive unit.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('b1800000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'exec-bi-reader@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('b1800000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'exec-bi-member@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('b1800000-0000-0000-0000-000000000001', 'Exec BI Reader', 'exec-bi-reader@example.test', true),
  ('b1800000-0000-0000-0000-000000000002', 'Exec BI Member', 'exec-bi-member@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('b1800000-0000-0000-0000-000000000010', 'Executive BI Tenant', 'executive-bi-tenant', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000001', 'operator', '{}'::jsonb, true),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000002', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into private.eva_user_capability_overrides (empresa_id, user_id, capability, effect, scope, reason)
values ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000001', 'bi.executive.read', 'grant', '{}'::jsonb, 'pgTAP executive BI fixture')
on conflict (empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;

insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps, active
) values
  ('b1800000-0000-0000-0000-000000000101', 'b1800000-0000-0000-0000-000000000010', 'exec-bi-a', 'Exec BI Unit A', 'corporate_owned', 'full', 100, 0, true),
  ('b1800000-0000-0000-0000-000000000102', 'b1800000-0000-0000-0000-000000000010', 'exec-bi-b', 'Exec BI Unit B', 'franchise_external', 'management_only', 0, 3000, true),
  ('b1800000-0000-0000-0000-000000000103', 'b1800000-0000-0000-0000-000000000010', 'exec-bi-c', 'Exec BI Unit C (inactive)', 'franchise_like', 'none', 0, 0, false)
on conflict (id) do update set active = excluded.active, unit_type = excluded.unit_type, consolidation_mode = excluded.consolidation_mode;

-- Corporate ledger aggregates for 2026-09 (the same base the consolidated DRE reads).
-- Unit A: gross 100000, deductions 10000, direct 20000, opex 30000, financial +5000
--   => net 90000, contribution 70000, ebitda 40000, management result 45000.
-- Unit B: gross 50000, direct 60000 => contribution -10000, management result -10000.
-- Zero-uuid key: entries with no business unit, gross 1000 => only in the consolidated DRE.
-- Inactive unit C: gross 7000 => consolidated only, must not appear in units.
insert into private.eva_finance_monthly_aggregates (
  empresa_id, business_unit_key, ledger_scope, competence_month, dre_section, signed_cents, entry_count
) values
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000101', 'corporate', '2026-09-01', 'gross_revenue', 100000, 1),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000101', 'corporate', '2026-09-01', 'deductions', -10000, 1),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000101', 'corporate', '2026-09-01', 'direct_costs', -20000, 1),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000101', 'corporate', '2026-09-01', 'operating_expenses', -30000, 1),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000101', 'corporate', '2026-09-01', 'financial_result', 5000, 1),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000102', 'corporate', '2026-09-01', 'gross_revenue', 50000, 1),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000102', 'corporate', '2026-09-01', 'direct_costs', -60000, 1),
  ('b1800000-0000-0000-0000-000000000010', '00000000-0000-0000-0000-000000000000', 'corporate', '2026-09-01', 'gross_revenue', 1000, 1),
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000103', 'corporate', '2026-09-01', 'gross_revenue', 7000, 1),
  -- unit_internal rows must never leak into the executive (corporate) numbers.
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000101', 'unit_internal', '2026-09-01', 'gross_revenue', 777777, 1),
  -- another month must stay out of the September period.
  ('b1800000-0000-0000-0000-000000000010', 'b1800000-0000-0000-0000-000000000101', 'corporate', '2026-08-01', 'gross_revenue', 555555, 1)
on conflict (empresa_id, business_unit_key, ledger_scope, competence_month, dre_section)
  do update set signed_cents = excluded.signed_cents, entry_count = excluded.entry_count;

select has_function('public', 'eva_executive_bi_summary', array['uuid','date','date'], 'executive BI RPC keeps its signature');
select ok(
  not has_function_privilege('anon', 'public.eva_executive_bi_summary(uuid,date,date)', 'EXECUTE'),
  'anon cannot execute executive BI'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_executive_bi_summary(uuid,date,date)', 'EXECUTE'),
  'authenticated can reach the capability-gated executive BI'
);

-- Executive reader.
select set_config('request.jwt.claims', '{"sub":"b1800000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select lives_ok(
  $$select public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30')$$,
  'bi.executive.read caller can read the executive BI summary'
);
select ok(
  (select payload ? 'dre' and payload ? 'units' and payload ? 'calculatedAt'
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload),
  'top-level contract (dre, units, calculatedAt) is preserved'
);
select is(
  (select jsonb_array_length(payload -> 'units')
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload),
  2,
  'only active units are listed'
);
select ok(
  (select bool_and(unit ? 'id' and unit ? 'code' and unit ? 'name' and unit ? 'unitType' and unit ? 'consolidationMode'
                   and unit ? 'managementResultCents' and unit ? 'contributionMarginCents')
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload,
          jsonb_array_elements(payload -> 'units') as unit),
  'each unit keeps the legacy keys and gains managementResultCents and contributionMarginCents'
);
select is(
  (select (unit ->> 'managementResultCents')::bigint
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload,
          jsonb_array_elements(payload -> 'units') as unit
    where unit ->> 'id' = 'b1800000-0000-0000-0000-000000000101'),
  45000::bigint,
  'unit A management result comes from the corporate scoped DRE for the period'
);
select is(
  (select (unit ->> 'contributionMarginCents')::bigint
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload,
          jsonb_array_elements(payload -> 'units') as unit
    where unit ->> 'id' = 'b1800000-0000-0000-0000-000000000101'),
  70000::bigint,
  'unit A contribution margin comes from the corporate scoped DRE for the period'
);
select is(
  (select (unit ->> 'managementResultCents')::bigint
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload,
          jsonb_array_elements(payload -> 'units') as unit
    where unit ->> 'id' = 'b1800000-0000-0000-0000-000000000102'),
  (-10000)::bigint,
  'unit B management result can be negative and is not clamped'
);
select is(
  (select (unit ->> 'contributionMarginCents')::bigint
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload,
          jsonb_array_elements(payload -> 'units') as unit
    where unit ->> 'id' = 'b1800000-0000-0000-0000-000000000102'),
  (-10000)::bigint,
  'unit B contribution margin is net revenue minus direct costs'
);
select ok(
  not exists (
    select 1
      from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload,
           jsonb_array_elements(payload -> 'units') as unit
     where unit ->> 'id' = 'b1800000-0000-0000-0000-000000000103'
  ),
  'inactive unit is not ranked'
);
select is(
  (select (payload -> 'dre' ->> 'managementResultCents')::bigint
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload),
  (45000 - 10000 + 1000 + 7000)::bigint,
  'consolidated DRE stays on the same corporate base (units + unitless + inactive keys), unit_internal and other months excluded'
);
select is(
  (select payload -> 'dre' ->> 'ledgerScope'
     from public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30') as payload),
  'corporate',
  'consolidated DRE is the corporate ledger scope'
);
reset role;

-- Plain member without bi.executive.read.
select set_config('request.jwt.claims', '{"sub":"b1800000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_executive_bi_summary('b1800000-0000-0000-0000-000000000010', '2026-09-01', '2026-09-30')$$,
  '42501', 'Sem acesso BI executivo', 'member without bi.executive.read is refused'
);
reset role;

select * from finish();
rollback;
