begin;
select plan(19);

select has_function('private', 'eva_finance_weekday', array['date','jsonb']);
select has_function('private', 'eva_finance_fifth_business_day', array['date','jsonb']);
select has_function('private', 'eva_finance_weekly_schedule', array['date','jsonb']);
select has_function('private', 'eva_finance_weekly_schedule', array['date','jsonb','jsonb','boolean']);
select has_function('public', 'eva_finance_weekly_close_overview', array['uuid','uuid','date']);
select has_function('public', 'eva_finance_weekly_close_submit', array['uuid','uuid','date','text']);
select has_function('public', 'eva_finance_weekly_close_validate', array['uuid','uuid','date','text']);
select has_function('public', 'eva_finance_publish_business_calendar', array['uuid','uuid','integer','text','text','text','jsonb','text','text']);
select has_function('public', 'eva_finance_weekly_compensation_configure', array['uuid','uuid','text','date','text','jsonb','bigint','text','text','text']);

select ok(
  (private.eva_finance_weekly_schedule('2026-10-05','[]'::jsonb)->>'weekEnd')::date='2026-10-11'
  and (private.eva_finance_weekly_schedule('2026-10-05','[]'::jsonb)->>'submissionEffectiveDate')::date='2026-10-12'
  and (private.eva_finance_weekly_schedule('2026-10-05','[]'::jsonb)->>'validationEffectiveDate')::date='2026-10-14'
  and private.eva_finance_weekly_schedule('2026-10-05','[]'::jsonb)->>'calendarStatus'='ready',
  'normal sales cycle is Monday through Sunday, submitted Monday, validated Wednesday'
);

select ok(
  private.eva_finance_weekly_schedule('2026-08-24','[]'::jsonb)->>'lastWeeklyCycleOfMonth'='true'
  and private.eva_finance_weekly_schedule('2026-08-24','[]'::jsonb)->>'calendarStatus'='ready'
  and (private.eva_finance_weekly_schedule('2026-08-24','[]'::jsonb)->>'fifthBusinessDay')::date='2026-09-07'
  and (private.eva_finance_weekly_schedule('2026-08-24','[]'::jsonb)->>'finalCloseCutoffDate')::date='2026-09-06',
  'last eligible weekly close is visible before the next month fifth business day'
);

select ok(
  private.eva_finance_weekly_schedule('2026-08-31','[]'::jsonb)->>'calendarStatus'='blocked'
  and private.eva_finance_weekly_schedule('2026-08-31','[]'::jsonb)->>'blockedReason'='FINAL_WEEK_VALIDATION_MUST_PRECEDE_FIFTH_BUSINESS_DAY',
  'weekly validation on or after the fifth business day is blocked'
);

select ok(
  (private.eva_finance_weekly_schedule(
    '2026-12-28','[]'::jsonb,'[{"date":"2027-01-01","name":"Synthetic New Year holiday"}]'::jsonb,true
  )->>'fifthBusinessDay')::date='2027-01-08'
  and private.eva_finance_weekly_schedule(
    '2026-12-28','[]'::jsonb,'[{"date":"2027-01-01","name":"Synthetic New Year holiday"}]'::jsonb,true
  )->>'calendarStatus'='ready',
  'synthetic January 1 holiday shifts the next calendar year fifth business day to January 8'
);

select ok(
  private.eva_finance_weekly_schedule('2026-12-28','[]'::jsonb,'[]'::jsonb,false)->>'calendarStatus'='blocked'
  and private.eva_finance_weekly_schedule('2026-12-28','[]'::jsonb,'[]'::jsonb,false)->>'blockedReason'='NEXT_PERIOD_BUSINESS_CALENDAR_REQUIRED'
  and private.eva_finance_weekly_schedule('2026-12-28','[]'::jsonb,'[]'::jsonb,false)->'fifthBusinessDay'='null'::jsonb,
  'missing published next-year calendar blocks the schedule without calculating a fifth business day'
);

select ok(
  position('calendar_year=extract(year from v_next_month)::integer' in pg_get_functiondef(
    'public.eva_finance_weekly_close_overview(uuid,uuid,date)'::regprocedure
  ))>0
  and position('calendar_year=extract(year from v_next_month)::integer' in pg_get_functiondef(
    'public.eva_finance_weekly_close_submit(uuid,uuid,date,text)'::regprocedure
  ))>0
  and position('calendar_year=extract(year from v_next_month)::integer' in pg_get_functiondef(
    'public.eva_finance_weekly_close_validate(uuid,uuid,date,text)'::regprocedure
  ))>0
  and position('NEXT_PERIOD_BUSINESS_CALENDAR_REQUIRED' in pg_get_functiondef(
    'private.eva_finance_weekly_schedule(date,jsonb,jsonb,boolean)'::regprocedure
  ))>0,
  'overview, submission, and validation use the canonical published calendar for the next year'
);

select ok(
  position('floor(r.net_amount_cents::numeric/12)' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))>0
  and position('next_month_single_installment' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))>0
  and position('first_three_monthly_receipts' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))>0
  and position('next_weekly_close' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))=0
  and position('first_payment.status=''confirmed''' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))>0,
  'annual upfront basis is divided by twelve and uses one next-month settlement; recurring commission remains on three monthly receipts'
);

select ok(
  position('greatest(v_rate_result,v_plan.guaranteed_floor_cents)' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))>0
  and position('greatest(v_plan.guaranteed_floor_cents-v_rate_result,0)' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))>0
  and position('''financePostingReal'',false' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure
  ))>0,
  'PJ/MEI floor is a minimum offset against higher commission and remains projection-only'
);

select ok(
  position('CLT progressive commission tiers are fixed by the approved business rule' in pg_get_functiondef(
    'public.eva_finance_weekly_compensation_configure(uuid,uuid,text,date,text,jsonb,bigint,text,text,text)'::regprocedure
  ))>0,
  'CLT tiers cannot be reconfigured away from the approved 0/70/80/100 progressive schedule'
);

select ok(
  position('set status=''suspended''' in pg_get_functiondef(
    'private.eva_finance_suspend_cancelled_contract_commissions()'::regprocedure
  ))>0
  and position('Saldo de comissao suspenso por cancelamento contratual' in pg_get_functiondef(
    'public.eva_finance_release_wallet_entry(uuid,text)'::regprocedure
  ))>0,
  'contract cancellation suspends remaining commission and prevents release of unpaid balance'
);

select * from finish();
rollback;
