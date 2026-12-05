-- Weekly Finance V11 close and versioned, unit-scoped commission projections.
-- Annual/upfront contracts use annual value / 12 for progressive calculation,
-- then project the full commission as one settlement in the following month.
-- This migration records snapshots and governance only: it creates no payable,
-- wallet release, payment, 30% franchise share, or external effect.
begin;

create table if not exists private.eva_finance_business_calendar_versions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid references private.eva_business_units(id) on delete restrict,
  calendar_year integer not null check (calendar_year between 2000 and 2200),
  version integer not null check (version > 0),
  jurisdiction_code text not null,
  timezone_name text not null,
  source_reference text not null,
  holidays jsonb not null default '[]'::jsonb check (jsonb_typeof(holidays) = 'array'),
  status text not null default 'published' check (status in ('published','superseded')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id,business_unit_id,calendar_year,version)
);
create unique index if not exists eva_finance_business_calendar_current_uq
  on private.eva_finance_business_calendar_versions
  (empresa_id,coalesce(business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid),calendar_year)
  where status='published';

-- A separate versioned projection schedule lets the existing Finance V11
-- payout engines keep their current plan contracts while weekly close previews
-- use explicit franchise-configured tiers. No rate is seeded or inferred.
create table if not exists private.eva_finance_weekly_compensation_versions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  employment_type text not null check (employment_type in ('CLT','PJ','MEI')),
  version integer not null check (version > 0),
  guaranteed_floor_cents bigint,
  guaranteed_floor_period text check (guaranteed_floor_period in ('week','month')),
  effective_from date not null,
  effective_until date,
  status text not null default 'active' check (status in ('active','superseded')),
  source_reference text not null,
  reason text not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (effective_until is null or effective_until >= effective_from),
  check ((employment_type='MEI' and guaranteed_floor_cents is not null and guaranteed_floor_period is not null)
      or (employment_type in ('CLT','PJ') and guaranteed_floor_cents is null and guaranteed_floor_period is null)),
  unique (empresa_id,business_unit_id,employment_type,version)
);
create unique index if not exists eva_finance_weekly_compensation_current_uq
  on private.eva_finance_weekly_compensation_versions(empresa_id,business_unit_id,employment_type)
  where status='active';

create table if not exists private.eva_finance_weekly_compensation_tiers (
  id uuid primary key default gen_random_uuid(),
  plan_version_id uuid not null references private.eva_finance_weekly_compensation_versions(id) on delete cascade,
  tier_number integer not null check (tier_number > 0),
  lower_bound_cents bigint not null check (lower_bound_cents >= 0),
  upper_bound_cents bigint,
  rate_bps integer not null check (rate_bps between 0 and 10000),
  created_at timestamptz not null default now(),
  check (upper_bound_cents is null or upper_bound_cents > lower_bound_cents),
  unique (plan_version_id,tier_number),
  unique (plan_version_id,lower_bound_cents)
);

create or replace function private.eva_finance_weekly_commission_amount(p_plan_version_id uuid,p_basis_cents bigint)
returns bigint language sql stable security definer set search_path=pg_catalog,public,private as $$
  select coalesce(sum(greatest(0,least(greatest(p_basis_cents,0),coalesce(t.upper_bound_cents,greatest(p_basis_cents,0)))-t.lower_bound_cents)::numeric*t.rate_bps/10000)::bigint,0)
  from private.eva_finance_weekly_compensation_tiers t
  where t.plan_version_id=p_plan_version_id and greatest(p_basis_cents,0)>t.lower_bound_cents
$$;
revoke all on function private.eva_finance_weekly_commission_amount(uuid,bigint) from public,anon,authenticated;

create table if not exists private.eva_finance_weekly_sales_closings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid references private.eva_business_units(id) on delete restrict,
  week_start date not null,
  week_end date not null,
  calendar_version_id uuid references private.eva_finance_business_calendar_versions(id) on delete restrict,
  status text not null default 'submitted' check (status in ('submitted','validated')),
  snapshot jsonb not null check (jsonb_typeof(snapshot)='object'),
  request_hash text not null,
  idempotency_key text not null,
  submitted_by uuid not null references auth.users(id) on delete restrict,
  submitted_at timestamptz not null default now(),
  validated_by uuid references auth.users(id) on delete restrict,
  validated_at timestamptz,
  validation_reason text,
  validation_key text,
  unique nulls not distinct (empresa_id,business_unit_id,week_start),
  unique (empresa_id,idempotency_key),
  check (week_end=week_start+6),
  check ((status='submitted' and validated_by is null and validated_at is null)
      or (status='validated' and validated_by is not null and validated_at is not null))
);

revoke all on private.eva_finance_business_calendar_versions,
  private.eva_finance_weekly_compensation_versions,
  private.eva_finance_weekly_compensation_tiers,
  private.eva_finance_weekly_sales_closings from public,anon,authenticated;

create or replace function private.eva_finance_weekday(p_day date,p_holidays jsonb)
returns boolean language sql immutable set search_path=pg_catalog,public,private as $$
  select extract(isodow from p_day) between 1 and 5
    and not exists (select 1 from jsonb_array_elements(coalesce(p_holidays,'[]'::jsonb)) h
                    where (h->>'date')::date=p_day)
$$;
revoke all on function private.eva_finance_weekday(date,jsonb) from public,anon,authenticated;

create or replace function private.eva_finance_fifth_business_day(p_month date,p_holidays jsonb)
returns date language plpgsql immutable set search_path=pg_catalog,public,private as $$
declare v_day date:=date_trunc('month',p_month)::date; v_count integer:=0;
begin
  while v_count<5 loop
    if private.eva_finance_weekday(v_day,p_holidays) then v_count:=v_count+1; end if;
    if v_count<5 then v_day:=v_day+1; end if;
  end loop;
  return v_day;
end $$;
revoke all on function private.eva_finance_fifth_business_day(date,jsonb) from public,anon,authenticated;

create or replace function private.eva_finance_weekly_schedule(
  p_week_start date,p_holidays jsonb,p_next_month_holidays jsonb,p_next_calendar_available boolean
)
returns jsonb language plpgsql immutable set search_path=pg_catalog,public,private as $$
declare
  v_month date:=date_trunc('month',p_week_start)::date;
  v_next_month date:=(date_trunc('month',p_week_start)::date+interval '1 month')::date;
  v_last_cycle boolean:=false;
  v_fifth date;
  v_submit date:=p_week_start+7;
  v_validate date:=p_week_start+9;
  v_submit_holidays jsonb;
  v_validate_holidays jsonb;
  v_block text;
begin
  if not coalesce(p_next_calendar_available,false) then
    v_block:='NEXT_PERIOD_BUSINESS_CALENDAR_REQUIRED';
  else
    v_fifth:=private.eva_finance_fifth_business_day(v_next_month,p_next_month_holidays);
    v_last_cycle:=date_trunc('month',p_week_start+7)::date<>v_month
      or (v_validate<v_fifth and p_week_start+16>=v_fifth);
  end if;
  v_submit_holidays:=case when extract(year from v_submit)=extract(year from p_week_start)
    then p_holidays else p_next_month_holidays end;
  v_validate_holidays:=case when extract(year from v_validate)=extract(year from p_week_start)
    then p_holidays else p_next_month_holidays end;
  if v_block is null and (not private.eva_finance_weekday(v_submit,v_submit_holidays)
    or not private.eva_finance_weekday(v_validate,v_validate_holidays)) then
    v_block:='SCHEDULE_DATE_NOT_BUSINESS_DAY';
  elsif v_block is null and v_last_cycle and v_validate>=v_fifth then
    v_block:='FINAL_WEEK_VALIDATION_MUST_PRECEDE_FIFTH_BUSINESS_DAY';
  end if;
  return jsonb_build_object(
    'weekStart',p_week_start,'weekEnd',p_week_start+6,
    'submissionNominalDate',v_submit,'submissionEffectiveDate',v_submit,
    'validationNominalDate',v_validate,'validationEffectiveDate',v_validate,
    'lastWeeklyCycleOfMonth',v_last_cycle,'fifthBusinessDay',v_fifth,
    'finalCloseCutoffDate',v_fifth-1,'calendarStatus',case when v_block is null then 'ready' else 'blocked' end,
    'blockedReason',v_block,'externalEffects',false
  );
end $$;
revoke all on function private.eva_finance_weekly_schedule(date,jsonb,jsonb,boolean) from public,anon,authenticated;

-- The pure two-argument contract has no authority to look up a later year's
-- calendar, so it blocks the December-to-January boundary instead of reusing
-- the preceding year's holiday list.
create or replace function private.eva_finance_weekly_schedule(p_week_start date,p_holidays jsonb)
returns jsonb language sql immutable set search_path=pg_catalog,public,private as $$
  select private.eva_finance_weekly_schedule(
    p_week_start,p_holidays,p_holidays,
    extract(year from (date_trunc('month',p_week_start)::date+interval '1 month'))::integer
      =extract(year from p_week_start)::integer)
$$;
revoke all on function private.eva_finance_weekly_schedule(date,jsonb) from public,anon,authenticated;

create or replace function private.eva_finance_weekly_commission_snapshot(
  p_empresa_id uuid,p_business_unit_id uuid,p_week_start date,p_week_end date,
  p_next_month_holidays jsonb
) returns jsonb language plpgsql stable security definer set search_path=pg_catalog,public,private as $$
declare
  v_pending integer:=0; v_receipt_count integer:=0; v_revenue bigint:=0;
  v_commission bigint:=0; v_fixed bigint:=0; v_mei_floor bigint:=0; v_suspended bigint:=0;
  v_commission_rows jsonb:='[]'::jsonb; v_record record; v_plan private.eva_finance_weekly_compensation_versions;
  v_rate_result bigint; v_basis bigint; v_threshold bigint;
  v_salary bigint; v_last_cycle boolean; v_fifth date;
  v_month date:=date_trunc('month',p_week_start)::date;
  v_next_month date:=(date_trunc('month',p_week_start)::date+interval '1 month')::date;
  v_month_end date:=(date_trunc('month',p_week_start)::date+interval '1 month'-interval '1 day')::date;
begin
  v_fifth:=private.eva_finance_fifth_business_day(v_next_month,coalesce(p_next_month_holidays,'[]'::jsonb));
  v_last_cycle:=date_trunc('month',p_week_start+7)::date<>v_month
    or (p_week_start+9<v_fifth and p_week_start+16>=v_fifth);
  if v_last_cycle then
    select coalesce(sum(salary.salary_cents),0)::bigint into v_fixed
      from private.eva_sales_seller_profiles profile
      join lateral (select s.salary_cents from private.eva_hr_salary_versions s
        where s.empresa_id=profile.empresa_id and s.user_id=profile.seller_user_id
          and s.active_from<=v_month_end and (s.active_until is null or s.active_until>=v_month)
        order by s.active_from desc,s.created_at desc limit 1) salary on true
     where profile.empresa_id=p_empresa_id and profile.active
       and upper(profile.employment_type)='CLT'
       and (p_business_unit_id is null or profile.business_unit_id=p_business_unit_id);
  end if;
  -- Cancelled contracts contribute only to a suspended projection basis.
  select coalesce(sum(r.net_amount_cents),0)::bigint into v_suspended
    from public.eva_finance_receivables r
    join public.eva_finance_contracts c on c.id=r.source_contract_id and c.empresa_id=r.empresa_id
    join public.eva_finance_payments p on p.id=r.payment_id and p.status='confirmed'
    where r.empresa_id=p_empresa_id and r.status='available' and r.reversed_at is null
      and coalesce(r.available_at,p.paid_at,r.created_at)::date between p_week_start and p_week_end
      and (c.cancelled_at is not null or c.status='cancelled');
  for v_record in
    with received as (
      select c.id contract_id,c.billing_interval,c.payment_terms,
        coalesce(a.beneficiary_user_id,c.seller_user_id) seller_user_id,
        case upper(profile.employment_type) when 'PJ_HOME_OFFICE' then 'PJ' else upper(profile.employment_type) end employment_type,
        profile.business_unit_id,r.payment_id,r.net_amount_cents,
        case when c.billing_interval='annual' or c.payment_terms='upfront'
          then floor(r.net_amount_cents::numeric/12)::bigint else r.net_amount_cents end commission_basis_cents,
        coalesce(r.available_at,p.paid_at,r.created_at) received_at,
        (select count(*) from public.eva_finance_receivables prior_r
          join public.eva_finance_payments prior_p on prior_p.id=prior_r.payment_id
          where prior_r.source_contract_id=c.id and prior_r.status='available' and prior_r.reversed_at is null
            and prior_p.status='confirmed'
            and (coalesce(prior_r.available_at,prior_p.paid_at,prior_r.created_at),prior_r.id)
                < (coalesce(r.available_at,p.paid_at,r.created_at),r.id))::integer payment_sequence
      from public.eva_finance_receivables r
      join public.eva_finance_payments p on p.id=r.payment_id and p.empresa_id=r.empresa_id and p.status='confirmed'
      join public.eva_finance_contracts c on c.id=r.source_contract_id and c.empresa_id=r.empresa_id
      left join lateral (select a.beneficiary_user_id from public.eva_finance_sales_allocations a
        where a.contract_id=c.id and a.active and a.beneficiary_role='seller' order by a.created_at,a.id limit 1) a on true
      join private.eva_sales_seller_profiles profile
        on profile.empresa_id=c.empresa_id and profile.seller_user_id=coalesce(a.beneficiary_user_id,c.seller_user_id) and profile.active
      where r.empresa_id=p_empresa_id and r.status='available' and r.reversed_at is null and r.net_amount_cents>=0
        and c.cancelled_at is null and c.status<>'cancelled'
        and (p_business_unit_id is null or profile.business_unit_id=p_business_unit_id)
        and coalesce(r.available_at,p.paid_at,r.created_at)::date between
          case when upper(profile.employment_type)='CLT' or exists(
            select 1 from private.eva_finance_weekly_compensation_versions plan
            where plan.empresa_id=profile.empresa_id and plan.business_unit_id=profile.business_unit_id
              and plan.employment_type=case upper(profile.employment_type) when 'PJ_HOME_OFFICE' then 'PJ' else upper(profile.employment_type) end
              and plan.status in ('active','superseded') and plan.guaranteed_floor_period='month'
              and plan.effective_from<=coalesce(r.available_at,p.paid_at,r.created_at)::date
              and (plan.effective_until is null or plan.effective_until>=coalesce(r.available_at,p.paid_at,r.created_at)::date)
          ) then v_month else p_week_start end
          and case when upper(profile.employment_type)='CLT' or exists(
            select 1 from private.eva_finance_weekly_compensation_versions plan
            where plan.empresa_id=profile.empresa_id and plan.business_unit_id=profile.business_unit_id
              and plan.employment_type=case upper(profile.employment_type) when 'PJ_HOME_OFFICE' then 'PJ' else upper(profile.employment_type) end
              and plan.status in ('active','superseded') and plan.guaranteed_floor_period='month'
              and plan.effective_from<=coalesce(r.available_at,p.paid_at,r.created_at)::date
              and (plan.effective_until is null or plan.effective_until>=coalesce(r.available_at,p.paid_at,r.created_at)::date)
          ) then least(p_week_end,v_month_end) else p_week_end end
        and (upper(profile.employment_type)='CLT'
          or c.billing_interval='annual' or c.payment_terms='upfront'
          or (c.billing_interval='monthly' and c.payment_terms='recurring' and
            (select count(*) from public.eva_finance_receivables first_three
             join public.eva_finance_payments first_payment on first_payment.id=first_three.payment_id
               and first_payment.empresa_id=first_three.empresa_id and first_payment.status='confirmed'
             where first_three.source_contract_id=c.id and first_three.empresa_id=r.empresa_id
               and first_three.status='available' and first_three.reversed_at is null
               and (coalesce(first_three.available_at,first_three.created_at),first_three.id)
                   <=(coalesce(r.available_at,p.paid_at,r.created_at),r.id))<=3))
    ), planned as (
      select received.*,
        plan.id plan_id,plan.guaranteed_floor_cents,plan.guaranteed_floor_period
      from received
      left join lateral (select p.id,p.guaranteed_floor_cents,p.guaranteed_floor_period
        from private.eva_finance_weekly_compensation_versions p
        where p.empresa_id=p_empresa_id and p.business_unit_id=received.business_unit_id
          and p.employment_type=received.employment_type and p.status in ('active','superseded')
          and p.effective_from<=received.received_at::date
          and (p.effective_until is null or p.effective_until>=received.received_at::date)
        order by p.version desc limit 1) plan on true
    )
      select seller_user_id,employment_type,business_unit_id,plan_id,
      max(guaranteed_floor_cents) guaranteed_floor_cents,max(guaranteed_floor_period) guaranteed_floor_period,
      sum(net_amount_cents)::bigint revenue_cents,sum(commission_basis_cents)::bigint commission_basis_cents,count(*)::integer receipt_count,
      array_agg(payment_id) payment_ids,
      bool_or(billing_interval='annual' or payment_terms='upfront') has_upfront_cycle,
      bool_or(billing_interval<>'annual' and payment_terms<>'upfront') has_recurring_cycle
    from planned group by seller_user_id,employment_type,business_unit_id,plan_id
    order by seller_user_id,plan_id nulls first
  loop
    v_receipt_count:=v_receipt_count+v_record.receipt_count;
    v_revenue:=v_revenue+v_record.revenue_cents;
    if v_record.plan_id is null then v_pending:=v_pending+1; continue; end if;
    select * into v_plan from private.eva_finance_weekly_compensation_versions p where p.id=v_record.plan_id;
    if not found then v_pending:=v_pending+1; continue; end if;
    v_basis:=v_record.commission_basis_cents;
    -- CLT tiers encode the fixed 5k/10k/20k progressive bands. PJ/MEI
    -- commission is computed on the full received basis; only MEI has a
    -- guaranteed minimum, which offsets rather than stacks on commission.
    v_rate_result:=private.eva_finance_weekly_commission_amount(v_plan.id,v_basis);
    if not exists(select 1 from private.eva_finance_weekly_compensation_tiers t where t.plan_version_id=v_plan.id) then
      v_pending:=v_pending+1; continue;
    end if;
    if v_record.employment_type='MEI' then
      if v_plan.guaranteed_floor_period is null or v_plan.guaranteed_floor_cents is null then v_pending:=v_pending+1; continue; end if;
      v_mei_floor:=v_mei_floor+greatest(v_plan.guaranteed_floor_cents-v_rate_result,0);
      v_rate_result:=greatest(v_rate_result,v_plan.guaranteed_floor_cents);
    end if;
    v_commission:=v_commission+v_rate_result;
    v_commission_rows:=v_commission_rows||jsonb_build_array(jsonb_build_object(
      'sellerUserId',v_record.seller_user_id,'employmentType',v_record.employment_type,
      'revenueCents',v_record.revenue_cents,'commissionableCents',v_basis,
      'commissionCents',v_rate_result,'settlementWindow',case
        when v_record.has_upfront_cycle and v_record.has_recurring_cycle then 'mixed_settlement_windows'
        when v_record.has_upfront_cycle then 'next_month_single_installment'
        else 'first_three_monthly_receipts' end,
      'status','projection_only','externalEffects',false));
  end loop;
  return jsonb_build_object('receiptCount',v_receipt_count,'netReceivedCents',v_revenue,
    'commissionProjectionCents',v_commission,'cltFixedSalaryCents',v_fixed,
    'meiGuaranteedFloorOffsetCents',v_mei_floor,'suspendedCommissionBasisCents',v_suspended,
    'pendingBasisCount',v_pending,'items',v_commission_rows,
    'financePostingReal',false,'salesCommissionEffectReal',false,'externalEffects',false);
end $$;
revoke all on function private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb) from public,anon,authenticated;

-- Helpers shared by governed public RPCs.
create or replace function private.eva_finance_weekly_actor(p_empresa_id uuid,p_capability text)
returns boolean language sql stable security definer set search_path=pg_catalog,public,private as $$
  select auth.uid() is not null and private.eva_has_capability(p_empresa_id,p_capability,auth.uid())
$$;
revoke all on function private.eva_finance_weekly_actor(uuid,text) from public,anon,authenticated;
grant execute on function private.eva_finance_weekly_actor(uuid,text) to authenticated;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values
 ('finance.weekly-close.submit','FINANCE','WEEKLY_SALES_CLOSE','CUSTOM','finance.management.manage','HIGH',false,false),
 ('finance.weekly-close.validate','FINANCE','WEEKLY_SALES_CLOSE','CUSTOM','finance.management.manage','CRITICAL',true,false),
 ('finance.business-calendar.publish','FINANCE','BUSINESS_CALENDAR','CUSTOM','finance.management.manage','HIGH',true,false),
 ('finance.weekly-compensation.configure','FINANCE','WEEKLY_COMPENSATION','CUSTOM','finance.management.manage','HIGH',true,false)
on conflict(command_type) do update set domain=excluded.domain,record_type=excluded.record_type,
 mutation_mode=excluded.mutation_mode,required_capability=excluded.required_capability,
 risk_class=excluded.risk_class,requires_human_approval=excluded.requires_human_approval,
 external_effect=false,active=true;

create or replace function public.eva_finance_weekly_close_overview(
  p_empresa_id uuid,p_business_unit_id uuid default null,p_week_start date default null
) returns jsonb language plpgsql stable security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=auth.uid(); v_calendar private.eva_finance_business_calendar_versions;
  v_next_calendar private.eva_finance_business_calendar_versions; v_next_month date;
  v_schedule jsonb; v_close private.eva_finance_weekly_sales_closings; v_projection jsonb;
begin
  if v_user is null or not private.eva_finance_weekly_actor(p_empresa_id,'finance.management.read') then
    raise exception 'Finance weekly close access denied' using errcode='42501'; end if;
  if p_week_start is null or extract(isodow from p_week_start)<>1 then
    raise exception 'Week start must be a Monday' using errcode='22023'; end if;
  if p_business_unit_id is not null and not exists(select 1 from private.eva_business_units u where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active) then
    raise exception 'Business unit is outside company scope' using errcode='42501'; end if;
  select * into v_calendar from private.eva_finance_business_calendar_versions c
   where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from p_week_start)::integer and c.status='published'
     and c.business_unit_id is not distinct from p_business_unit_id order by c.version desc limit 1;
  if not found and p_business_unit_id is not null then
    select * into v_calendar from private.eva_finance_business_calendar_versions c
     where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from p_week_start)::integer and c.status='published'
       and c.business_unit_id is null order by c.version desc limit 1;
  end if;
  v_next_month:=(date_trunc('month',p_week_start)::date+interval '1 month')::date;
  if extract(year from v_next_month)::integer=extract(year from p_week_start)::integer then
    v_next_calendar:=v_calendar;
  else
    select * into v_next_calendar from private.eva_finance_business_calendar_versions c
     where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from v_next_month)::integer
       and c.status='published' and c.business_unit_id is not distinct from p_business_unit_id
     order by c.version desc limit 1;
    if not found and p_business_unit_id is not null then
      select * into v_next_calendar from private.eva_finance_business_calendar_versions c
       where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from v_next_month)::integer
        and c.status='published' and c.business_unit_id is null order by c.version desc limit 1;
    end if;
  end if;
  v_schedule:=private.eva_finance_weekly_schedule(p_week_start,
    coalesce(v_calendar.holidays,'[]'::jsonb),coalesce(v_next_calendar.holidays,'[]'::jsonb),v_next_calendar.id is not null);
  v_schedule:=v_schedule||jsonb_build_object('calendarStatus',case when v_calendar.id is null then 'missing' else v_schedule->>'calendarStatus' end,
    'blockedReason',case when v_calendar.id is null then 'OFFICIAL_BUSINESS_CALENDAR_REQUIRED' else v_schedule->>'blockedReason' end,
    'calendarVersions',case when v_calendar.id is null then '[]'::jsonb else
      jsonb_build_array(jsonb_build_object('year',v_calendar.calendar_year,'version',v_calendar.version,
        'jurisdictionCode',v_calendar.jurisdiction_code,'timezone',v_calendar.timezone_name,
        'sourceReference',v_calendar.source_reference)) ||
      case when v_next_calendar.id is null or v_next_calendar.id=v_calendar.id then '[]'::jsonb
       else jsonb_build_array(jsonb_build_object('year',v_next_calendar.calendar_year,
        'version',v_next_calendar.version,'jurisdictionCode',v_next_calendar.jurisdiction_code,
        'timezone',v_next_calendar.timezone_name,'sourceReference',v_next_calendar.source_reference)) end end);
  select * into v_close from private.eva_finance_weekly_sales_closings c
   where c.empresa_id=p_empresa_id and c.business_unit_id is not distinct from p_business_unit_id and c.week_start=p_week_start;
  if found then v_projection:=v_close.snapshot; else
    v_projection:=private.eva_finance_weekly_commission_snapshot(
      p_empresa_id,p_business_unit_id,p_week_start,p_week_start+6,
      coalesce(v_next_calendar.holidays,'[]'::jsonb));
  end if;
  return jsonb_build_object('schedule',v_schedule,'submission',case when v_close.id is null then null else to_jsonb(v_close) end,
    'receiptCount',coalesce((v_projection->>'receiptCount')::integer,0),'pendingBasisCount',coalesce((v_projection->>'pendingBasisCount')::integer,0),
    'pendingBasis',coalesce(v_projection->'items','[]'::jsonb),'commissionProjectionCents',coalesce(v_projection->>'commissionProjectionCents','0'),
    'fixedSalaryCents',coalesce(v_projection->>'cltFixedSalaryCents','0'),
    'suspendedCommissionBasisCents',coalesce(v_projection->>'suspendedCommissionBasisCents','0'),
    'financePostingReal',false,'salesCommissionEffectReal',false,'externalEffects',false);
end $$;
revoke all on function public.eva_finance_weekly_close_overview(uuid,uuid,date) from public,anon;
grant execute on function public.eva_finance_weekly_close_overview(uuid,uuid,date) to authenticated;

create or replace function public.eva_finance_weekly_close_submit(
  p_empresa_id uuid,p_business_unit_id uuid,p_week_start date,p_reason text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=auth.uid(); v_calendar private.eva_finance_business_calendar_versions;
  v_next_calendar private.eva_finance_business_calendar_versions; v_next_month date;
  v_schedule jsonb; v_projection jsonb; v_hash text; v_key text; v_close private.eva_finance_weekly_sales_closings;
  v_command public.eva_commands; v_result jsonb; v_local_date date; v_action_timezone text;
begin
  if v_user is null or not private.eva_finance_weekly_actor(p_empresa_id,'finance.management.manage') then
    raise exception 'Finance weekly close submit denied' using errcode='42501'; end if;
  if nullif(btrim(p_reason),'') is null then raise exception 'Reason is required' using errcode='22023'; end if;
  if p_week_start is null or extract(isodow from p_week_start)<>1 then raise exception 'Week start must be a Monday' using errcode='22023'; end if;
  if p_business_unit_id is not null and not exists(select 1 from private.eva_business_units u where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active) then raise exception 'Business unit is outside company scope' using errcode='42501'; end if;
  select * into v_calendar from private.eva_finance_business_calendar_versions c where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from p_week_start)::integer and c.status='published' and c.business_unit_id is not distinct from p_business_unit_id order by c.version desc limit 1;
  if not found and p_business_unit_id is not null then select * into v_calendar from private.eva_finance_business_calendar_versions c where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from p_week_start)::integer and c.status='published' and c.business_unit_id is null order by c.version desc limit 1; end if;
  if v_calendar.id is null then raise exception 'Official business calendar is required' using errcode='42501'; end if;
  v_next_month:=(date_trunc('month',p_week_start)::date+interval '1 month')::date;
  if extract(year from v_next_month)::integer=extract(year from p_week_start)::integer then
    v_next_calendar:=v_calendar;
  else
    select * into v_next_calendar from private.eva_finance_business_calendar_versions c
     where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from v_next_month)::integer
       and c.status='published' and c.business_unit_id is not distinct from p_business_unit_id
     order by c.version desc limit 1;
    if not found and p_business_unit_id is not null then
      select * into v_next_calendar from private.eva_finance_business_calendar_versions c
       where c.empresa_id=p_empresa_id and c.calendar_year=extract(year from v_next_month)::integer
        and c.status='published' and c.business_unit_id is null order by c.version desc limit 1;
    end if;
  end if;
  v_action_timezone:=case when extract(year from p_week_start+7)::integer=v_calendar.calendar_year
    then v_calendar.timezone_name else coalesce(v_next_calendar.timezone_name,v_calendar.timezone_name) end;
  v_local_date:=(statement_timestamp() at time zone v_action_timezone)::date;
  v_schedule:=private.eva_finance_weekly_schedule(p_week_start,v_calendar.holidays,
    coalesce(v_next_calendar.holidays,'[]'::jsonb),v_next_calendar.id is not null);
  if v_schedule->>'calendarStatus'<>'ready' then raise exception 'Weekly close calendar blocked: %',v_schedule->>'blockedReason' using errcode='42501'; end if;
  if v_local_date<>(p_week_start+7) then raise exception 'Sales week submission is only allowed on the following Monday in the published calendar timezone' using errcode='22023'; end if;
  v_projection:=private.eva_finance_weekly_commission_snapshot(
    p_empresa_id,p_business_unit_id,p_week_start,p_week_start+6,
    coalesce(v_next_calendar.holidays,'[]'::jsonb));
  v_projection:=v_projection||jsonb_build_object('reason',btrim(p_reason),'schedule',v_schedule,'calendarVersionId',v_calendar.id,
    'financePostingReal',false,'salesCommissionEffectReal',false,'externalEffects',false);
  v_key:=concat_ws(':','weekly-close',p_empresa_id,p_business_unit_id,p_week_start);
  v_hash:=md5(jsonb_build_object('empresaId',p_empresa_id,'businessUnitId',p_business_unit_id,
    'weekStart',p_week_start,'reason',btrim(p_reason))::text);
  select * into v_close from private.eva_finance_weekly_sales_closings c where c.empresa_id=p_empresa_id and c.business_unit_id is not distinct from p_business_unit_id and c.week_start=p_week_start for update;
  if found then
    if v_close.request_hash<>v_hash then raise exception 'Idempotency key replay payload mismatch' using errcode='22023'; end if;
    return jsonb_build_object('submission',to_jsonb(v_close),'alreadySubmitted',true,'externalEffects',false);
  end if;
  insert into public.eva_commands(empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,actor_user_id)
  values(p_empresa_id,'finance.weekly-close.submit','weekly_sales_close',null,v_key,v_projection,'EXECUTING','finance.management.manage','HIGH',false,v_user)
  returning * into v_command;
  insert into private.eva_finance_weekly_sales_closings(empresa_id,business_unit_id,week_start,week_end,calendar_version_id,snapshot,request_hash,idempotency_key,submitted_by)
  values(p_empresa_id,p_business_unit_id,p_week_start,p_week_start+6,v_calendar.id,v_projection,v_hash,v_key,v_user)
  returning * into v_close;
  v_result:=jsonb_build_object('submissionId',v_close.id,'status',v_close.status,'receiptCount',v_projection->>'receiptCount','externalEffects',false);
  update public.eva_commands set status='EXECUTED',aggregate_id=v_close.id,result=v_result,updated_at=now() where id=v_command.id;
  perform private.eva_emit_event_for_command(v_command.id,v_result);
  perform private.eva_finance_audit(p_empresa_id,'weekly.sales.close.submitted','weekly_sales_close',v_close.id,btrim(p_reason),null,v_projection);
  return jsonb_build_object('submission',to_jsonb(v_close),'alreadySubmitted',false,'externalEffects',false);
end $$;
revoke all on function public.eva_finance_weekly_close_submit(uuid,uuid,date,text) from public,anon;
grant execute on function public.eva_finance_weekly_close_submit(uuid,uuid,date,text) to authenticated;

create or replace function public.eva_finance_weekly_close_validate(
  p_empresa_id uuid,p_business_unit_id uuid,p_week_start date,p_reason text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=auth.uid(); v_close private.eva_finance_weekly_sales_closings;
  v_calendar private.eva_finance_business_calendar_versions; v_next_calendar private.eva_finance_business_calendar_versions;
  v_next_month date; v_schedule jsonb; v_local_date date; v_fifth date; v_action_timezone text;
  v_key text; v_hash text; v_command public.eva_commands; v_result jsonb;
begin
  if v_user is null or not private.eva_finance_weekly_actor(p_empresa_id,'finance.management.manage') or not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'C-Level authorization required to validate weekly close' using errcode='42501'; end if;
  if nullif(btrim(p_reason),'') is null then raise exception 'Validation reason is required' using errcode='22023'; end if;
  select * into v_close from private.eva_finance_weekly_sales_closings c where c.empresa_id=p_empresa_id and c.business_unit_id is not distinct from p_business_unit_id and c.week_start=p_week_start for update;
  if not found then raise exception 'Weekly sales close has not been submitted' using errcode='22023'; end if;
  if v_close.status='validated' then
    if v_close.validated_by=v_user and v_close.validation_reason<>btrim(p_reason) then raise exception 'Idempotency key replay payload mismatch' using errcode='22023'; end if;
    return jsonb_build_object('submission',to_jsonb(v_close),'alreadyValidated',true,'externalEffects',false);
  end if;
  if v_close.submitted_by=v_user then raise exception 'A different C-Level reviewer must validate the close' using errcode='42501'; end if;
  select * into v_calendar from private.eva_finance_business_calendar_versions c
   where c.id=v_close.calendar_version_id and c.empresa_id=v_close.empresa_id;
  if not found then raise exception 'Published business calendar for this close is unavailable' using errcode='42501'; end if;
  v_next_month:=(date_trunc('month',p_week_start)::date+interval '1 month')::date;
  if extract(year from v_next_month)::integer=v_calendar.calendar_year then
    v_next_calendar:=v_calendar;
  else
    select * into v_next_calendar from private.eva_finance_business_calendar_versions c
     where c.empresa_id=v_close.empresa_id and c.calendar_year=extract(year from v_next_month)::integer
       and c.status='published' and c.business_unit_id is not distinct from v_close.business_unit_id
     order by c.version desc limit 1;
    if not found and v_close.business_unit_id is not null then
      select * into v_next_calendar from private.eva_finance_business_calendar_versions c
       where c.empresa_id=v_close.empresa_id and c.calendar_year=extract(year from v_next_month)::integer
        and c.status='published' and c.business_unit_id is null order by c.version desc limit 1;
    end if;
  end if;
  v_action_timezone:=case when extract(year from p_week_start+7)::integer=v_calendar.calendar_year
    then v_calendar.timezone_name else coalesce(v_next_calendar.timezone_name,v_calendar.timezone_name) end;
  v_local_date:=(statement_timestamp() at time zone v_action_timezone)::date;
  v_schedule:=private.eva_finance_weekly_schedule(p_week_start,v_calendar.holidays,
    coalesce(v_next_calendar.holidays,'[]'::jsonb),v_next_calendar.id is not null);
  v_fifth:=(v_schedule->>'fifthBusinessDay')::date;
  if v_schedule->>'calendarStatus'<>'ready'
     or v_local_date>p_week_start+9
     or (coalesce((v_schedule->>'lastWeeklyCycleOfMonth')::boolean,false) and v_local_date>=v_fifth) then
    raise exception 'Weekly sales close validation deadline has passed in the published calendar timezone or reached the fifth-business-day cutoff' using errcode='22023';
  end if;
  v_key:=concat_ws(':','weekly-close-validate',v_close.id,v_user);
  v_hash:=md5(jsonb_build_object('submissionId',v_close.id,'reason',btrim(p_reason))::text);
  insert into public.eva_commands(empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,actor_user_id,approved_by,approved_at)
  values(p_empresa_id,'finance.weekly-close.validate','weekly_sales_close',v_close.id,v_key,jsonb_build_object('requestHash',v_hash,'reason',btrim(p_reason)),'EXECUTING','finance.management.manage','CRITICAL',false,v_user,v_user,now())
  returning * into v_command;
  update private.eva_finance_weekly_sales_closings set status='validated',validated_by=v_user,validated_at=now(),validation_reason=btrim(p_reason),validation_key=v_key
   where id=v_close.id returning * into v_close;
  v_result:=jsonb_build_object('submissionId',v_close.id,'status',v_close.status,'financePostingReal',false,'salesCommissionEffectReal',false,'externalEffects',false);
  update public.eva_commands set status='EXECUTED',result=v_result,updated_at=now() where id=v_command.id;
  perform private.eva_emit_event_for_command(v_command.id,v_result);
  perform private.eva_finance_audit(p_empresa_id,'weekly.sales.close.validated','weekly_sales_close',v_close.id,btrim(p_reason),null,v_result);
  return jsonb_build_object('submission',to_jsonb(v_close),'alreadyValidated',false,'externalEffects',false);
end $$;
revoke all on function public.eva_finance_weekly_close_validate(uuid,uuid,date,text) from public,anon;
grant execute on function public.eva_finance_weekly_close_validate(uuid,uuid,date,text) to authenticated;

create or replace function public.eva_finance_publish_business_calendar(
  p_empresa_id uuid,p_business_unit_id uuid,p_calendar_year integer,p_jurisdiction_code text,
  p_timezone_name text,p_source_reference text,p_holidays jsonb,p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=auth.uid(); v_version integer; v_calendar private.eva_finance_business_calendar_versions;
  v_hash text; v_key text; v_command public.eva_commands; v_result jsonb;
begin
  if v_user is null or not private.eva_finance_is_c_level(p_empresa_id) or not private.eva_finance_weekly_actor(p_empresa_id,'finance.management.manage') then
    raise exception 'C-Level authorization required to publish business calendar' using errcode='42501'; end if;
  if p_calendar_year not between 2000 and 2200 or nullif(btrim(p_jurisdiction_code),'') is null or nullif(btrim(p_timezone_name),'') is null or nullif(btrim(p_source_reference),'') is null or nullif(btrim(p_reason),'') is null or nullif(btrim(p_idempotency_key),'') is null or jsonb_typeof(p_holidays)<>'array' then
    raise exception 'Calendar year, jurisdiction, timezone, source, holidays, reason and idempotency key are required' using errcode='22023'; end if;
  if not exists(select 1 from pg_catalog.pg_timezone_names where name=btrim(p_timezone_name)) then raise exception 'Unknown timezone' using errcode='22023'; end if;
  if p_business_unit_id is not null and not exists(select 1 from private.eva_business_units u where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active) then raise exception 'Business unit is outside company scope' using errcode='42501'; end if;
  if exists(select 1 from jsonb_array_elements(p_holidays) h where coalesce(h->>'date','') !~ '^\d{4}-\d{2}-\d{2}$' or nullif(btrim(h->>'name'),'') is null or extract(year from (h->>'date')::date)::integer<>p_calendar_year) then raise exception 'Holiday dates must be valid and belong to calendar year' using errcode='22023'; end if;
  v_key:=concat_ws(':','business-calendar',p_idempotency_key);
  v_hash:=md5(jsonb_build_object('empresaId',p_empresa_id,'unitId',p_business_unit_id,'year',p_calendar_year,'jurisdiction',btrim(p_jurisdiction_code),'timezone',btrim(p_timezone_name),'source',btrim(p_source_reference),'holidays',p_holidays,'reason',btrim(p_reason))::text);
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.business-calendar.publish' and idempotency_key=v_key;
  if found then
    if v_command.payload->>'requestHash'<>v_hash then raise exception 'Idempotency key replay payload mismatch' using errcode='22023'; end if;
    select * into v_calendar from private.eva_finance_business_calendar_versions where id=(v_command.result->>'calendarVersionId')::uuid;
    return jsonb_build_object('calendarVersionId',v_calendar.id,'version',v_calendar.version,'commandId',v_command.id,'status',v_calendar.status,'alreadyPublished',true,'externalEffects',false);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(concat_ws(':',p_empresa_id,p_business_unit_id,p_calendar_year),0));
  select coalesce(max(c.version),0)+1 into v_version from private.eva_finance_business_calendar_versions c where c.empresa_id=p_empresa_id and c.business_unit_id is not distinct from p_business_unit_id and c.calendar_year=p_calendar_year;
  update private.eva_finance_business_calendar_versions set status='superseded' where empresa_id=p_empresa_id and business_unit_id is not distinct from p_business_unit_id and calendar_year=p_calendar_year and status='published';
  insert into public.eva_commands(empresa_id,command_type,aggregate_type,idempotency_key,payload,status,required_capability,risk_class,external_effect,actor_user_id,approved_by,approved_at)
  values(p_empresa_id,'finance.business-calendar.publish','business_calendar',v_key,jsonb_build_object('requestHash',v_hash,'reason',btrim(p_reason)),'EXECUTING','finance.management.manage','HIGH',false,v_user,v_user,now()) returning * into v_command;
  insert into private.eva_finance_business_calendar_versions(empresa_id,business_unit_id,calendar_year,version,jurisdiction_code,timezone_name,source_reference,holidays,created_by)
  values(p_empresa_id,p_business_unit_id,p_calendar_year,v_version,btrim(p_jurisdiction_code),btrim(p_timezone_name),btrim(p_source_reference),p_holidays,v_user) returning * into v_calendar;
  v_result:=jsonb_build_object('calendarVersionId',v_calendar.id,'version',v_version,'status','published','externalEffects',false);
  update public.eva_commands set status='EXECUTED',aggregate_id=v_calendar.id,result=v_result,updated_at=now() where id=v_command.id;
  perform private.eva_emit_event_for_command(v_command.id,v_result);
  perform private.eva_finance_audit(p_empresa_id,'business.calendar.published','business_calendar',v_calendar.id,btrim(p_reason),null,to_jsonb(v_calendar));
  return jsonb_build_object('calendarVersionId',v_calendar.id,'version',v_version,'commandId',v_command.id,'status','published','alreadyPublished',false,'externalEffects',false);
end $$;
revoke all on function public.eva_finance_publish_business_calendar(uuid,uuid,integer,text,text,text,jsonb,text,text) from public,anon;
grant execute on function public.eva_finance_publish_business_calendar(uuid,uuid,integer,text,text,text,jsonb,text,text) to authenticated;

create or replace function public.eva_finance_weekly_compensation_configure(
  p_empresa_id uuid,p_business_unit_id uuid,p_employment_type text,p_effective_from date,
  p_source_reference text,p_tiers jsonb,p_guaranteed_floor_cents bigint default null,
  p_guaranteed_floor_period text default null,p_reason text default null,p_idempotency_key text default null
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=auth.uid(); v_version integer; v_plan private.eva_finance_weekly_compensation_versions;
  v_tier jsonb; v_expected integer:=1; v_lower bigint:=0; v_upper bigint; v_hash text; v_key text;
  v_command public.eva_commands; v_result jsonb;
begin
  if v_user is null or not private.eva_finance_is_c_level(p_empresa_id) or not private.eva_finance_weekly_actor(p_empresa_id,'finance.management.manage') then
    raise exception 'C-Level authorization required to configure compensation rules' using errcode='42501'; end if;
  if p_business_unit_id is null or not exists(select 1 from private.eva_business_units u where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active) then raise exception 'An active franchise/business unit in this company is required' using errcode='42501'; end if;
  if p_employment_type not in ('CLT','PJ','MEI') or p_effective_from is null or nullif(btrim(p_source_reference),'') is null or nullif(btrim(p_reason),'') is null or nullif(btrim(p_idempotency_key),'') is null or jsonb_typeof(p_tiers)<>'array' or jsonb_array_length(p_tiers)=0 then raise exception 'Employment type, effective date, source, reason and at least one rate tier are required' using errcode='22023'; end if;
  if p_employment_type='CLT' and p_tiers<>jsonb_build_array(
    jsonb_build_object('tierNumber',1,'lowerBoundCents',0,'upperBoundCents',500000,'rateBps',0),
    jsonb_build_object('tierNumber',2,'lowerBoundCents',500000,'upperBoundCents',1000000,'rateBps',7000),
    jsonb_build_object('tierNumber',3,'lowerBoundCents',1000000,'upperBoundCents',2000000,'rateBps',8000),
    jsonb_build_object('tierNumber',4,'lowerBoundCents',2000000,'upperBoundCents',null,'rateBps',10000)
  ) then raise exception 'CLT progressive commission tiers are fixed by the approved business rule' using errcode='22023'; end if;
  if (p_employment_type='MEI' and (p_guaranteed_floor_cents is null or p_guaranteed_floor_cents<0 or p_guaranteed_floor_period not in ('week','month')))
     or (p_employment_type in ('CLT','PJ') and (p_guaranteed_floor_cents is not null or p_guaranteed_floor_period is not null)) then raise exception 'MEI floor and period must be explicit; CLT/PJ cannot carry this floor' using errcode='22023'; end if;
  if exists(select 1 from private.eva_finance_weekly_compensation_versions p where p.empresa_id=p_empresa_id and p.business_unit_id=p_business_unit_id and p.employment_type=p_employment_type and p.status='active' and p.effective_from>=p_effective_from) then
    raise exception 'New compensation versions must have a later effective date' using errcode='22023'; end if;
  for v_tier in select value from jsonb_array_elements(p_tiers) loop
    if (v_tier->>'tierNumber')::integer<>v_expected or (v_tier->>'lowerBoundCents')::bigint<>v_lower or (v_tier->>'rateBps')::integer not between 0 and 10000 then raise exception 'Commission tiers must be ordered, contiguous from zero, and have valid rates' using errcode='22023'; end if;
    v_upper:=nullif(v_tier->>'upperBoundCents','')::bigint;
    if v_upper is not null and v_upper<=v_lower then raise exception 'Tier upper bound must exceed its lower bound' using errcode='22023'; end if;
    if v_expected<jsonb_array_length(p_tiers) and v_upper is null then raise exception 'Only the last commission tier may be unbounded' using errcode='22023'; end if;
    if v_expected=jsonb_array_length(p_tiers) and v_upper is not null then raise exception 'The last commission tier must be unbounded' using errcode='22023'; end if;
    v_lower:=coalesce(v_upper,v_lower); v_expected:=v_expected+1;
  end loop;
  v_key:=concat_ws(':','weekly-compensation',p_idempotency_key);
  v_hash:=md5(jsonb_build_object('empresaId',p_empresa_id,'businessUnitId',p_business_unit_id,'employmentType',p_employment_type,'effectiveFrom',p_effective_from,'source',btrim(p_source_reference),'tiers',p_tiers,'floorCents',p_guaranteed_floor_cents,'floorPeriod',p_guaranteed_floor_period,'reason',btrim(p_reason))::text);
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.weekly-compensation.configure' and idempotency_key=v_key;
  if found then
    if v_command.payload->>'requestHash'<>v_hash then raise exception 'Idempotency key replay payload mismatch' using errcode='22023'; end if;
    return coalesce(v_command.result,'{}'::jsonb)||jsonb_build_object('alreadyConfigured',true,'externalEffects',false);
  end if;
  perform pg_advisory_xact_lock(hashtextextended(concat_ws(':',p_empresa_id,p_business_unit_id,p_employment_type),0));
  select coalesce(max(p.version),0)+1 into v_version from private.eva_finance_weekly_compensation_versions p where p.empresa_id=p_empresa_id and p.business_unit_id=p_business_unit_id and p.employment_type=p_employment_type;
  update private.eva_finance_weekly_compensation_versions set status='superseded',effective_until=p_effective_from-1 where empresa_id=p_empresa_id and business_unit_id=p_business_unit_id and employment_type=p_employment_type and status='active' and effective_from<p_effective_from;
  insert into public.eva_commands(empresa_id,command_type,aggregate_type,idempotency_key,payload,status,required_capability,risk_class,external_effect,actor_user_id,approved_by,approved_at)
  values(p_empresa_id,'finance.weekly-compensation.configure','weekly_compensation',v_key,jsonb_build_object('requestHash',v_hash,'reason',btrim(p_reason)),'EXECUTING','finance.management.manage','HIGH',false,v_user,v_user,now()) returning * into v_command;
  insert into private.eva_finance_weekly_compensation_versions(empresa_id,business_unit_id,employment_type,version,guaranteed_floor_cents,guaranteed_floor_period,effective_from,source_reference,reason,created_by)
  values(p_empresa_id,p_business_unit_id,p_employment_type,v_version,p_guaranteed_floor_cents,p_guaranteed_floor_period,p_effective_from,btrim(p_source_reference),btrim(p_reason),v_user) returning * into v_plan;
  for v_tier in select value from jsonb_array_elements(p_tiers) loop
    insert into private.eva_finance_weekly_compensation_tiers(plan_version_id,tier_number,lower_bound_cents,upper_bound_cents,rate_bps)
    values(v_plan.id,(v_tier->>'tierNumber')::integer,(v_tier->>'lowerBoundCents')::bigint,nullif(v_tier->>'upperBoundCents','')::bigint,(v_tier->>'rateBps')::integer);
  end loop;
  v_result:=jsonb_build_object('planVersionId',v_plan.id,'version',v_version,'employmentType',p_employment_type,'externalEffects',false);
  update public.eva_commands set status='EXECUTED',aggregate_id=v_plan.id,result=v_result,updated_at=now() where id=v_command.id;
  perform private.eva_emit_event_for_command(v_command.id,v_result);
  perform private.eva_finance_audit(p_empresa_id,'weekly.compensation.configured','weekly_compensation',v_plan.id,btrim(p_reason),null,v_result);
  return v_result||jsonb_build_object('alreadyConfigured',false,'externalEffects',false);
end $$;
revoke all on function public.eva_finance_weekly_compensation_configure(uuid,uuid,text,date,text,jsonb,bigint,text,text,text) from public,anon;
grant execute on function public.eva_finance_weekly_compensation_configure(uuid,uuid,text,date,text,jsonb,bigint,text,text,text) to authenticated;

-- Cancellation stops future commission snapshots and blocks internal release of
-- any remaining seller balance. It never creates a compensating payment.
alter table private.eva_sales_commission_entitlements
  add column if not exists suspended_at timestamptz,
  add column if not exists suspension_reason text;
alter table public.eva_finance_wallet_entries
  add column if not exists suspended_at timestamptz,
  add column if not exists suspension_reason text;

create or replace function private.eva_finance_suspend_cancelled_contract_commissions()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private as $$
begin
    if (new.cancelled_at is not null or new.status='cancelled')
       and (old.cancelled_at is null and old.status<>'cancelled' or old.cancelled_at is distinct from new.cancelled_at or old.status is distinct from new.status) then
    update private.eva_sales_commission_entitlements set status='suspended',suspended_at=now(),
      suspension_reason=coalesce(nullif(new.cancellation_reason,''),'Contract cancelled'),
      snapshot=coalesce(snapshot,'{}'::jsonb)||jsonb_build_object('suspendedAt',now(),'reason',coalesce(nullif(new.cancellation_reason,''),'Contract cancelled'))
     where contract_id=new.id and status in ('vesting','earned');
    update public.eva_finance_wallet_entries wallet set suspended_at=now(),
      suspension_reason=coalesce(nullif(new.cancellation_reason,''),'Contract cancelled')
     from public.eva_finance_commissions commission
     join public.eva_finance_payments payment on payment.id=commission.payment_id
     join public.eva_finance_installments installment on installment.id=payment.installment_id
     where wallet.commission_id=commission.id and installment.contract_id=new.id
       and wallet.status in ('pending_approval','available') and wallet.suspended_at is null;
  end if;
  return new;
end $$;
revoke all on function private.eva_finance_suspend_cancelled_contract_commissions() from public,anon,authenticated,service_role;
drop trigger if exists eva_finance_suspend_cancelled_contract_commissions on public.eva_finance_contracts;
create trigger eva_finance_suspend_cancelled_contract_commissions
after update of cancelled_at,status on public.eva_finance_contracts
for each row when (new.cancelled_at is not null or new.status='cancelled')
execute function private.eva_finance_suspend_cancelled_contract_commissions();

-- A cancelled contract's remaining internal balance cannot be released.
create or replace function public.eva_finance_release_wallet_entry(p_entry_id uuid,p_reason text)
returns public.eva_finance_wallet_entries language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_entry public.eva_finance_wallet_entries; v_cancelled boolean;
begin
  select * into v_entry from public.eva_finance_wallet_entries where id=p_entry_id for update;
  if not found then raise exception 'Lancamento financeiro nao encontrado'; end if;
  if not private.eva_finance_is_c_level(v_entry.empresa_id) then raise exception 'Apenas Master ou C-Level pode liberar saldo'; end if;
  if v_entry.suspended_at is not null then raise exception 'Saldo de comissao suspenso por cancelamento contratual' using errcode='42501'; end if;
  select exists(select 1 from public.eva_finance_commissions commission
    join public.eva_finance_payments payment on payment.id=commission.payment_id
    join public.eva_finance_installments installment on installment.id=payment.installment_id
    join public.eva_finance_contracts contract on contract.id=installment.contract_id
    where commission.id=v_entry.commission_id and (contract.cancelled_at is not null or contract.status='cancelled')) into v_cancelled;
  if v_cancelled then raise exception 'Saldo de comissao suspenso por cancelamento contratual' using errcode='42501'; end if;
  if v_entry.status<>'pending_approval' then raise exception 'Somente lancamentos pendentes podem ser liberados'; end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Informe a justificativa da liberacao'; end if;
  update public.eva_finance_wallet_entries set status='available',approval_reason=trim(p_reason),approved_by=auth.uid(),approved_at=now(),available_at=now(),updated_at=now() where id=v_entry.id returning * into v_entry;
  perform private.eva_finance_audit(v_entry.empresa_id,'wallet.entry.released','wallet_entry',v_entry.id,trim(p_reason),null,jsonb_build_object('amount_cents',v_entry.amount_cents,'beneficiary_user_id',v_entry.beneficiary_user_id));
  return v_entry;
end $$;
revoke all on function public.eva_finance_release_wallet_entry(uuid,text) from public,anon;
grant execute on function public.eva_finance_release_wallet_entry(uuid,text) to authenticated;

commit;
