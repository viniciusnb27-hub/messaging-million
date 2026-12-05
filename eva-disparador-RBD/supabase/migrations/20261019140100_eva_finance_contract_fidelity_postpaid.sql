-- Commercial and contract rules (owner, 2026-10-16):
-- * every monthly plan contract records its start, a 12-month fidelity end,
--   the monthly value and the number of lives;
-- * early cancellation costs 30% of the monthly value per unused month, shown
--   to the customer before they confirm, recorded, and issued as a pending
--   installment to be paid by PIX in the portal;
-- * a cancelled plan keeps access until the end of the cycle already paid;
-- * post-paid companies give one in-app billing acceptance (aceite de
--   faturamento) that authorizes the monthly invoices, recorded with who, when,
--   which Terms version and the first invoice; invoices are due on the 5th
--   business day of the next month, the first one pro rata; none is
--   collectible before the acceptance;
-- * the plan activates only on payment (prepaid) or on billing acceptance
--   (post-paid); contracting needs the current Terms of Use (20261019140000).
--
-- Minimal extension of Finance V11: new columns on eva_finance_contracts that
-- only server functions write, two append-only private records, and guards.
-- Fidelity applies only to contracts made under accepted Terms
-- (terms_version_id): earlier contracts were sold without fidelity and stay so.
-- No provider call (Asaas cancel and PIX issuing are separate provider steps), no backfill.
begin;

alter table public.eva_finance_contracts
  add column billing_mode text not null default 'PREPAID',
  add column lives_count integer,
  add column monthly_amount_cents bigint,
  add column fidelity_months smallint,
  add column fidelity_starts_on date,
  add column fidelity_ends_on date,
  add column terms_version_id text references private.eva_patient_terms_versions(version_id) on delete restrict;
alter table public.eva_finance_contracts
  add constraint eva_finance_contracts_billing_mode_chk check (billing_mode in ('PREPAID','POSTPAID')),
  add constraint eva_finance_contracts_lives_count_chk check (lives_count is null or lives_count between 1 and 100000),
  add constraint eva_finance_contracts_monthly_amount_chk check (monthly_amount_cents is null or monthly_amount_cents>=0),
  add constraint eva_finance_contracts_fidelity_chk check (
    (fidelity_months is null and fidelity_starts_on is null and fidelity_ends_on is null)
    or (fidelity_months between 1 and 36 and fidelity_starts_on is not null
      and fidelity_ends_on=(fidelity_starts_on+make_interval(months=>fidelity_months))::date
      and monthly_amount_cents is not null and lives_count is not null and terms_version_id is not null));

-- Server functions below set this transaction-local flag around their own
-- writes; nobody else (C-Level policies included) may set fidelity fields.
create function private.eva_finance_contract_terms_fidelity()
returns trigger language plpgsql security definer set search_path='' as $$
declare writer boolean:=coalesce(current_setting('eva.contract_fidelity_writer',true),'')='on'; v_terms text;
begin
  if tg_op='INSERT' then
    if not writer and (new.fidelity_months is not null or new.fidelity_starts_on is not null
      or new.fidelity_ends_on is not null or new.terms_version_id is not null) then
      raise exception 'contract_fidelity_server_managed' using errcode='42501';
    end if;
    new.lives_count:=coalesce(new.lives_count,
      case when new.commercial_snapshot#>>'{patientPlan,totalLives}' ~ '^[1-9][0-9]{0,4}$'
        then (new.commercial_snapshot#>>'{patientPlan,totalLives}')::integer end,
      case when new.commercial_snapshot->>'lives' ~ '^[1-9][0-9]{0,4}$'
        then (new.commercial_snapshot->>'lives')::integer end, 1);
    if new.billing_interval='monthly' then
      new.monthly_amount_cents:=coalesce(new.monthly_amount_cents,new.gross_amount_cents);
    end if;
    -- The patient self-checkout contract is created by the buyer's own call:
    -- it needs the current Terms and freezes which version was accepted.
    if new.legacy_source='eva_patient_plan' then
      v_terms:=private.eva_patient_terms_accepted_version(auth.uid());
      if v_terms is null then raise exception 'patient_terms_acceptance_required' using errcode='42501'; end if;
      new.terms_version_id:=v_terms;
    end if;
    return new;
  end if;
  if writer then return new; end if;
  if new.billing_mode is distinct from old.billing_mode and (old.status<>'draft' or old.fidelity_starts_on is not null) then
    raise exception 'contract_billing_mode_immutable' using errcode='42501';
  end if;
  if (new.fidelity_months,new.fidelity_starts_on,new.fidelity_ends_on,new.terms_version_id)
    is distinct from (old.fidelity_months,old.fidelity_starts_on,old.fidelity_ends_on,old.terms_version_id) then
    raise exception 'contract_fidelity_server_managed' using errcode='42501';
  end if;
  if old.fidelity_starts_on is not null
    and (new.lives_count,new.monthly_amount_cents) is distinct from (old.lives_count,old.monthly_amount_cents) then
    raise exception 'contract_fidelity_terms_frozen' using errcode='42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_finance_contract_terms_fidelity() from public,anon,authenticated,service_role;
-- Named to fire after the snapshot-capture and revenda-origin BEFORE triggers.
create trigger trg_eva_terms_fidelity_contract
  before insert or update on public.eva_finance_contracts
  for each row execute function private.eva_finance_contract_terms_fidelity();

-- Starts the 12-month fidelity at activation. A no-op for contracts without
-- accepted Terms, non-monthly, cancelled, or already started.
create function private.eva_finance_contract_fidelity_start(p_contract_id uuid,p_at timestamptz)
returns boolean language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; d date:=(coalesce(p_at,now()) at time zone 'America/Sao_Paulo')::date;
begin
  select * into c from public.eva_finance_contracts where id=p_contract_id for update;
  if c.id is null or c.fidelity_starts_on is not null or c.terms_version_id is null
    or c.billing_interval is distinct from 'monthly' or c.cancelled_at is not null then
    return false;
  end if;
  perform pg_catalog.set_config('eva.contract_fidelity_writer','on',true);
  update public.eva_finance_contracts set fidelity_months=12, fidelity_starts_on=d,
    fidelity_ends_on=(d+interval '12 months')::date,
    monthly_amount_cents=coalesce(monthly_amount_cents,gross_amount_cents), lives_count=coalesce(lives_count,1),
    activated_at=coalesce(activated_at,coalesce(p_at,now())), updated_at=now()
  where id=c.id;
  perform pg_catalog.set_config('eva.contract_fidelity_writer','off',true);
  return true;
end; $$;
revoke all on function private.eva_finance_contract_fidelity_start(uuid,timestamptz) from public,anon,authenticated,service_role;

-- Prepaid: the first confirmed payment activates the plan and starts fidelity.
-- Written by the canonical Asaas inbox worker; this hook never raises for
-- contracts it does not manage.
create function private.eva_finance_payment_fidelity_start()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_contract uuid;
begin
  if tg_op='UPDATE' and old.status='confirmed' then return null; end if;
  select n.contract_id into v_contract from public.eva_finance_installments n where n.id=new.installment_id;
  if v_contract is not null then
    perform private.eva_finance_contract_fidelity_start(v_contract,coalesce(new.paid_at,now()));
  end if;
  return null;
end; $$;
revoke all on function private.eva_finance_payment_fidelity_start() from public,anon,authenticated,service_role;
create trigger trg_eva_finance_payment_fidelity_start
  after insert or update of status on public.eva_finance_payments
  for each row when (new.status='confirmed') execute function private.eva_finance_payment_fidelity_start();

-- Shown before confirming and recomputed on confirm. Months used are the
-- monthly cycles already started (the current one included); the fine is 30%
-- of the monthly value for each remaining month, rounded half-up to the cent.
-- A person (CDC art. 49) may withdraw within 7 days of activation without fine.
create function private.eva_finance_contract_fidelity_quote(p_contract_id uuid,p_as_of timestamptz)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.eva_finance_contracts; as_of date:=(p_as_of at time zone 'America/Sao_Paulo')::date;
  elapsed integer; used integer:=0; remaining integer:=0; fine bigint:=0; reason text; person boolean;
begin
  select * into strict c from public.eva_finance_contracts where id=p_contract_id;
  if c.fidelity_starts_on is null then reason:='NO_FIDELITY';
  elsif as_of>=c.fidelity_ends_on then reason:='FIDELITY_COMPLETED'; used:=c.fidelity_months;
  else
    elapsed:=(extract(year from as_of)::integer-extract(year from c.fidelity_starts_on)::integer)*12
      +extract(month from as_of)::integer-extract(month from c.fidelity_starts_on)::integer;
    if (c.fidelity_starts_on+make_interval(months=>elapsed))::date>as_of then elapsed:=elapsed-1; end if;
    used:=least(greatest(elapsed+1,1),c.fidelity_months::integer);
    remaining:=c.fidelity_months-used;
    select cu.person_kind='person' into person from public.eva_finance_customers cu where cu.id=c.customer_id;
    if coalesce(person,false) and as_of<=c.fidelity_starts_on+7 then reason:='WITHDRAWAL_PERIOD';
    elsif remaining=0 then reason:='LAST_CYCLE';
    else
      reason:='EARLY_CANCELLATION';
      fine:=(c.monthly_amount_cents*remaining*3000+5000)/10000;
    end if;
  end if;
  return jsonb_build_object('contractId',c.id,'asOf',as_of,'fidelityMonths',c.fidelity_months,
    'fidelityStartsOn',c.fidelity_starts_on,'fidelityEndsOn',c.fidelity_ends_on,'monthsUsed',used,
    'remainingMonths',remaining,'monthlyAmountCents',c.monthly_amount_cents,'fineBps',3000,
    'fineCents',fine,'fineReason',reason,
    'quoteSha256',encode(extensions.digest(jsonb_build_object('c',c.id,'d',as_of,'e',c.fidelity_ends_on,
      'm',c.monthly_amount_cents,'r',remaining,'f',fine,'w',reason)::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_finance_contract_fidelity_quote(uuid,timestamptz) from public,anon,authenticated,service_role;

create function private.eva_finance_contract_records_append_only()
returns trigger language plpgsql set search_path='' as $$
begin
  raise exception 'contract_records_append_only' using errcode='42501';
end; $$;
revoke all on function private.eva_finance_contract_records_append_only() from public,anon,authenticated,service_role;

-- Brazilian bank holidays (national holidays plus Carnaval Monday/Tuesday and
-- Corpus Christi, when banks do not settle). Easter by the Meeus algorithm.
create function private.eva_br_bank_holiday(p_day date)
returns boolean language plpgsql immutable set search_path='' as $$
declare y integer:=extract(year from p_day)::integer; a integer; b integer; c integer; d integer; e integer; f integer;
  g integer; h integer; i integer; k integer; l integer; m integer; easter date;
begin
  if to_char(p_day,'MM-DD') in ('01-01','04-21','05-01','09-07','10-12','11-02','11-15','11-20','12-25') then return true; end if;
  a:=y%19; b:=y/100; c:=y%100; d:=b/4; e:=b%4; f:=(b+8)/25; g:=(b-f+1)/3; h:=(19*a+b-d-g+15)%30;
  i:=c/4; k:=c%4; l:=(32+2*e+2*i-h-k)%7; m:=(a+11*h+22*l)/451;
  easter:=make_date(y,(h+l-7*m+114)/31,((h+l-7*m+114)%31)+1);
  return p_day in (easter-48, easter-47, easter-2, easter+60);
end; $$;
revoke all on function private.eva_br_bank_holiday(date) from public,anon,authenticated,service_role;

-- The n-th business day (Monday-Friday, not a bank holiday) of a month.
create function private.eva_br_business_day(p_month date, p_n integer)
returns date language plpgsql immutable set search_path='' as $$
declare d date:=date_trunc('month',p_month)::date; seen integer:=0;
begin
  loop
    if extract(isodow from d)<6 and not private.eva_br_bank_holiday(d) then
      seen:=seen+1;
      if seen=p_n then return d; end if;
    end if;
    d:=d+1;
  end loop;
end; $$;
revoke all on function private.eva_br_business_day(date,integer) from public,anon,authenticated,service_role;

-- n business days after a day (the day itself does not count).
create function private.eva_br_add_business_days(p_day date, p_n integer)
returns date language plpgsql immutable set search_path='' as $$
declare d date:=p_day; seen integer:=0;
begin
  while seen<p_n loop
    d:=d+1;
    if extract(isodow from d)<6 and not private.eva_br_bank_holiday(d) then seen:=seen+1; end if;
  end loop;
  return d;
end; $$;
revoke all on function private.eva_br_add_business_days(date,integer) from public,anon,authenticated,service_role;

create table private.eva_finance_contract_cancellations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null unique references public.eva_finance_contracts(id) on delete restrict,
  requested_by_user_id uuid not null,
  channel text not null default 'PATIENT_PORTAL' check (channel='PATIENT_PORTAL'),
  cancelled_at timestamptz not null default now(),
  -- Access continues until the end of the cycle already paid (prepaid) or
  -- the end of the current month (post-paid, billed after use).
  access_until timestamptz not null,
  as_of_date date not null,
  billing_mode text not null check (billing_mode in ('PREPAID','POSTPAID')),
  fidelity_starts_on date,
  fidelity_ends_on date,
  months_used integer not null check (months_used>=0),
  remaining_months integer not null check (remaining_months>=0),
  monthly_amount_cents bigint check (monthly_amount_cents is null or monthly_amount_cents>=0),
  fine_bps integer not null check (fine_bps=3000),
  fine_cents bigint not null check (fine_cents>=0),
  fine_reason text not null check (fine_reason in ('NO_FIDELITY','FIDELITY_COMPLETED','WITHDRAWAL_PERIOD','LAST_CYCLE','EARLY_CANCELLATION')),
  -- A fine becomes its own pending installment (PIX shown in the portal).
  fine_installment_id uuid unique references public.eva_finance_installments(id) on delete restrict,
  quote_sha256 text not null check (quote_sha256 ~ '^[0-9a-f]{64}$'),
  terms_version_id text references private.eva_patient_terms_versions(version_id),
  provider_cancellation_pending boolean not null,
  native_session_id uuid,
  user_agent text check (user_agent is null or char_length(user_agent) between 1 and 512),
  ip_hash text check (ip_hash is null or ip_hash ~ '^[0-9a-f]{64}$'),
  check ((fine_cents>0)=(fine_installment_id is not null)),
  check (access_until>=cancelled_at)
);

-- One billing acceptance per post-paid contract: it authorizes the monthly
-- invoices (aceite de faturamento para cobrança mensal) and names the first one.
create table private.eva_finance_postpaid_billing_acceptances (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null unique references public.eva_finance_contracts(id) on delete restrict,
  first_installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
  accepted_by_user_id uuid not null,
  accepted_at timestamptz not null default now(),
  terms_version_id text not null references private.eva_patient_terms_versions(version_id),
  terms_content_sha256 text not null check (terms_content_sha256 ~ '^[0-9a-f]{64}$'),
  lives_count integer not null,
  monthly_amount_cents bigint not null check (monthly_amount_cents>=0),
  channel text not null default 'PATIENT_PORTAL' check (channel='PATIENT_PORTAL'),
  native_session_id uuid,
  user_agent text check (user_agent is null or char_length(user_agent) between 1 and 512),
  ip_hash text check (ip_hash is null or ip_hash ~ '^[0-9a-f]{64}$')
);

alter table private.eva_finance_contract_cancellations enable row level security;
alter table private.eva_finance_postpaid_billing_acceptances enable row level security;
revoke all on private.eva_finance_contract_cancellations, private.eva_finance_postpaid_billing_acceptances
  from public,anon,authenticated,service_role;
create trigger eva_finance_contract_cancellations_append_only
  before update or delete on private.eva_finance_contract_cancellations
  for each row execute function private.eva_finance_contract_records_append_only();
create trigger eva_finance_contract_cancellations_no_truncate
  before truncate on private.eva_finance_contract_cancellations
  for each statement execute function private.eva_finance_contract_records_append_only();
create trigger eva_finance_postpaid_billing_acceptances_append_only
  before update or delete on private.eva_finance_postpaid_billing_acceptances
  for each row execute function private.eva_finance_contract_records_append_only();
create trigger eva_finance_postpaid_billing_acceptances_no_truncate
  before truncate on private.eva_finance_postpaid_billing_acceptances
  for each statement execute function private.eva_finance_contract_records_append_only();

-- A post-paid invoice is collectible only after the contract's billing acceptance.
create function private.eva_finance_installment_collectible(p_installment_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_finance_installments n
    join public.eva_finance_contracts c on c.id=n.contract_id and c.empresa_id=n.empresa_id
    where n.id=p_installment_id and (c.billing_mode='PREPAID'
      or exists(select 1 from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id)));
$$;
revoke all on function private.eva_finance_installment_collectible(uuid) from public,anon,authenticated,service_role;

-- Fail closed at the database: no external charge and no Asaas correlation
-- for a post-paid invoice before the customer's billing acceptance.
create function private.eva_finance_postpaid_collectible_guard()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='eva_finance_installments' then
    if new.external_charge_id is null
      or (tg_op='UPDATE' and old.external_charge_id is not distinct from new.external_charge_id) then
      return new;
    end if;
    if exists(select 1 from public.eva_finance_contracts c where c.id=new.contract_id and c.billing_mode='POSTPAID')
      and not exists(select 1 from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=new.contract_id) then
      raise exception 'postpaid_billing_acceptance_required' using errcode='42501';
    end if;
    return new;
  end if;
  if not private.eva_finance_installment_collectible(new.installment_id) then
    raise exception 'postpaid_billing_acceptance_required' using errcode='42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_finance_postpaid_collectible_guard() from public,anon,authenticated,service_role;
create trigger trg_eva_finance_postpaid_installment_guard
  before insert or update of external_charge_id on public.eva_finance_installments
  for each row execute function private.eva_finance_postpaid_collectible_guard();
create trigger trg_eva_finance_postpaid_correlation_guard
  before insert on private.eva_finance_asaas_payment_correlations
  for each row execute function private.eva_finance_postpaid_collectible_guard();

-- Post-paid invoices: usage month M is billed on the 5th business day of
-- M+1. The activation month is billed pro rata (activation day to month end).
-- Keyed by contract and usage month, so issuing is idempotent.
create function private.eva_finance_postpaid_issue_invoice(p_contract_id uuid, p_usage_month date)
returns uuid language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; n public.eva_finance_installments; m date:=date_trunc('month',p_usage_month)::date;
  start_day date; days_in integer; days_used integer; amount bigint; key text;
begin
  select * into strict c from public.eva_finance_contracts where id=p_contract_id;
  key:=c.id::text||':'||to_char(m,'YYYY-MM');
  select * into n from public.eva_finance_installments
    where empresa_id=c.empresa_id and legacy_source='eva_postpaid_invoice' and legacy_id=key;
  if n.id is not null then return n.id; end if;
  start_day:=greatest(m,c.fidelity_starts_on);
  days_in:=((m+interval '1 month')::date-m);
  days_used:=((m+interval '1 month')::date-start_day);
  amount:=(c.monthly_amount_cents*days_used*2+days_in)/(2*days_in);
  insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
  values(c.empresa_id,c.id,coalesce((select max(installment_number) from public.eva_finance_installments where contract_id=c.id),0)+1,
    private.eva_br_business_day((m+interval '1 month')::date,5),amount,'pending','eva_postpaid_invoice',key)
  returning * into n;
  return n.id;
end; $$;
revoke all on function private.eva_finance_postpaid_issue_invoice(uuid,date) from public,anon,authenticated,service_role;

-- Run daily by the finance worker: issues every finished usage month of each
-- accepted post-paid contract (a cancelled one up to its last month of access).
create function public.eva_finance_postpaid_invoices_issue(p_as_of date default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare as_of date:=coalesce(p_as_of,(now() at time zone 'America/Sao_Paulo')::date); item record; m date; issued integer:=0;
  last_month date;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  for item in select c.id, c.fidelity_starts_on, x.access_until from public.eva_finance_contracts c
    join private.eva_finance_postpaid_billing_acceptances a on a.contract_id=c.id
    left join private.eva_finance_contract_cancellations x on x.contract_id=c.id
    where c.billing_mode='POSTPAID' and c.fidelity_starts_on is not null
  loop
    m:=date_trunc('month',item.fidelity_starts_on)::date;
    last_month:=date_trunc('month',coalesce((item.access_until at time zone 'America/Sao_Paulo')::date-1,as_of))::date;
    while m<date_trunc('month',as_of)::date and m<=last_month loop
      if not exists(select 1 from public.eva_finance_installments where legacy_source='eva_postpaid_invoice'
        and legacy_id=item.id::text||':'||to_char(m,'YYYY-MM')) then
        perform private.eva_finance_postpaid_issue_invoice(item.id,m);
        issued:=issued+1;
      end if;
      m:=(m+interval '1 month')::date;
    end loop;
  end loop;
  return jsonb_build_object('issued',issued,'asOf',as_of,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_postpaid_invoices_issue(date) from public,anon,authenticated;
grant execute on function public.eva_finance_postpaid_invoices_issue(date) to service_role;

-- A cancelled plan keeps its access until the end of the cycle already paid:
-- the finance state stays PAGANTE (and LSX keeps the patient active) while a
-- paid entitlement of this contract is valid and access_until has not passed.
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_base;
revoke all on function private.eva_patient_plan_financial_state_base(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_base(p_empresa_id,p_product_id,p_client_id);
  x private.eva_finance_contract_cancellations; coverage timestamptz;
begin
  if state->>'financialStatus' is distinct from 'CANCELADO' or state->>'contractId' is null then return state; end if;
  select * into x from private.eva_finance_contract_cancellations
    where contract_id=(state->>'contractId')::uuid and access_until>now();
  if x.id is null then return state; end if;
  select max(ent.valid_until) into coverage from public.eva_clinic_entitlements ent
    join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id=ent.id
    join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
    join public.eva_finance_installments n on n.id=pay.installment_id and n.contract_id=x.contract_id
    where ent.empresa_id=p_empresa_id and ent.product_id=p_product_id and ent.client_id=p_client_id
      and ent.status='ACTIVE' and ent.entitlement_type='PA' and ent.valid_from<=now() and ent.valid_until>now();
  if coverage is null then return state; end if;
  coverage:=least(coverage,x.access_until);
  return state||jsonb_build_object('financialStatus','PAGANTE','canConsultPaid',true,'coverageUntil',coverage,
    'cancellationScheduled',true,'accessUntil',x.access_until,
    'version',encode(extensions.digest((state->>'version')||':grace:'||x.id||':'||coverage,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- The patient-side caller: the enrolled buyer of the contract, through the BFF
-- proof (same guard as eva_patient_plan_financial_context). Dependents and
-- company lives are never the contract's source lead, so they are refused.
create function private.eva_patient_contract_holder(p_contract_id uuid)
returns public.eva_finance_contracts language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; c public.eva_finance_contracts;
begin
  if not coalesce(private.eva_patient_auth_session_allowed(),false)
    or not coalesce(private.eva_patient_plan_native_actor(uid,jsonb_build_object('nativeSessionId',auth.jwt()->>'session_id',
      'nativeProof',coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof',''))),false) then
    raise exception 'patient_contract_access_denied' using errcode='42501';
  end if;
  scope:=private.eva_patient_plan_scope(uid,false);
  select * into c from public.eva_finance_contracts where id=p_contract_id;
  if c.id is null or c.empresa_id is distinct from (scope->>'empresaId')::uuid
    or c.source_lead_id is distinct from (scope->>'clientId')::uuid
    or not (c.commercial_snapshot ? 'patientPlan' or c.billing_mode='POSTPAID')
    or coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
      (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id)) is distinct from scope->>'productId' then
    raise exception 'patient_contract_access_denied' using errcode='42501';
  end if;
  return c;
end; $$;
revoke all on function private.eva_patient_contract_holder(uuid) from public,anon,authenticated,service_role;

create function public.eva_patient_plan_contract_terms()
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; contracts jsonb;
begin
  if not coalesce(private.eva_patient_auth_session_allowed(),false)
    or not coalesce(private.eva_patient_plan_native_actor(uid,jsonb_build_object('nativeSessionId',auth.jwt()->>'session_id',
      'nativeProof',coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof',''))),false) then
    raise exception 'patient_contract_access_denied' using errcode='42501';
  end if;
  scope:=private.eva_patient_plan_scope(uid,false);
  select coalesce(jsonb_agg(jsonb_build_object('contractId',c.id,
    'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}','status',c.status,'billingMode',c.billing_mode,
    'livesCount',c.lives_count,'monthlyAmountCents',c.monthly_amount_cents,'fidelityMonths',c.fidelity_months,
    'fidelityStartsOn',c.fidelity_starts_on,'fidelityEndsOn',c.fidelity_ends_on,'termsVersionId',c.terms_version_id,
    'cancellation',(select jsonb_build_object('cancelledAt',x.cancelled_at,'accessUntil',x.access_until,'fineCents',x.fine_cents,
      'remainingMonths',x.remaining_months,'fineReason',x.fine_reason,
      'fineInstallment',(select jsonb_build_object('installmentId',n.id,'amountCents',n.amount_cents,'dueDate',n.due_date,'status',n.status)
        from public.eva_finance_installments n where n.id=x.fine_installment_id))
      from private.eva_finance_contract_cancellations x where x.contract_id=c.id),
    'billingAcceptanceRequired',c.billing_mode='POSTPAID' and c.cancelled_at is null
      and not exists(select 1 from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id),
    'billingAcceptedAt',(select a.accepted_at from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id),
    'invoices',case when c.billing_mode='POSTPAID' then coalesce((select jsonb_agg(jsonb_build_object('installmentId',n.id,
      'usageMonth',split_part(n.legacy_id,':',2),'dueDate',n.due_date,'amountCents',n.amount_cents,'status',n.status)
      order by n.due_date) from public.eva_finance_installments n
      where n.contract_id=c.id and n.empresa_id=c.empresa_id and n.legacy_source='eva_postpaid_invoice'),'[]'::jsonb) else '[]'::jsonb end)
    order by c.created_at desc,c.id),'[]'::jsonb) into contracts
  from public.eva_finance_contracts c
  where c.empresa_id=(scope->>'empresaId')::uuid and c.source_lead_id=(scope->>'clientId')::uuid
    and (c.commercial_snapshot ? 'patientPlan' or c.billing_mode='POSTPAID')
    and coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
      (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))=scope->>'productId';
  return jsonb_build_object('contracts',contracts,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_contract_terms() from public,anon,service_role;
grant execute on function public.eva_patient_plan_contract_terms() to authenticated;

create function public.eva_patient_plan_cancellation_quote(p_contract_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
begin
  if c.cancelled_at is not null or c.status not in ('draft','active','suspended') then
    raise exception 'patient_plan_not_cancellable' using errcode='42501';
  end if;
  return private.eva_finance_contract_fidelity_quote(c.id,now())||jsonb_build_object('externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_cancellation_quote(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_cancellation_quote(uuid) to authenticated;

-- Confirms the cancellation the customer saw: the quote hash must still match
-- (a cycle may have turned since). The contract is cancelled now (no new
-- cycle), but access, dependents included, lasts until the end of the cycle
-- already paid; entitlements are not suspended and simply expire. A fine
-- becomes a pending installment due in 5 business days, to be paid by PIX in
-- the portal. The Asaas subscription cancel and the PIX are provider steps
-- recorded as pending here.
create function public.eva_patient_plan_cancel(
  p_contract_id uuid, p_quote_sha256 text, p_user_agent text default null, p_ip_hash text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
  s private.eva_patient_plan_subscriptions; x private.eva_finance_contract_cancellations; q jsonb;
  v_session text:=auth.jwt()->>'session_id'; v_agent text; v_product uuid; v_access timestamptz; v_now timestamptz:=now();
  v_fine bigint; v_fine_installment uuid; v_id uuid:=gen_random_uuid(); today date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
  if coalesce(p_quote_sha256,'') !~ '^[0-9a-f]{64}$' or (p_ip_hash is not null and p_ip_hash !~ '^[0-9a-f]{64}$') then
    raise exception 'patient_plan_cancel_invalid_request' using errcode='22023';
  end if;
  select * into c from public.eva_finance_contracts where id=c.id for update;
  select * into x from private.eva_finance_contract_cancellations where contract_id=c.id;
  if x.id is not null then
    if x.requested_by_user_id is distinct from uid then raise exception 'patient_contract_access_denied' using errcode='42501'; end if;
    return jsonb_build_object('status','CANCELLED','contractId',c.id,'cancelledAt',x.cancelled_at,'accessUntil',x.access_until,
      'fineCents',x.fine_cents,'remainingMonths',x.remaining_months,'fineReason',x.fine_reason,
      'fineInstallmentId',x.fine_installment_id,'providerCancellationPending',x.provider_cancellation_pending,
      'replayed',true,'externalEffects',false);
  end if;
  if c.cancelled_at is not null or c.status not in ('draft','active','suspended') then
    raise exception 'patient_plan_not_cancellable' using errcode='42501';
  end if;
  q:=private.eva_finance_contract_fidelity_quote(c.id,v_now);
  if q->>'quoteSha256' is distinct from p_quote_sha256 then
    raise exception 'patient_plan_cancel_quote_changed' using errcode='22023';
  end if;
  select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;
  -- End of the paid cycle: the latest paid coverage of this contract.
  if c.billing_mode='POSTPAID' then
    v_access:=case when c.fidelity_starts_on is null then v_now
      else ((date_trunc('month',today)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo') end;
  else
    select max(t) into v_access from (
      select p.coverage_until t from private.eva_patient_plan_subscription_periods p where p.subscription_id=s.id and p.status='RECEIVED'
      union all
      select ent.valid_until from public.eva_clinic_entitlements ent
        join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id=ent.id
        join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
        join public.eva_finance_installments n on n.id=pay.installment_id and n.contract_id=c.id
        where ent.status='ACTIVE' and ent.entitlement_type='PA') paid;
  end if;
  v_access:=greatest(coalesce(v_access,v_now),v_now);
  v_fine:=(q->>'fineCents')::bigint;
  if v_fine>0 then
    insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
    values(c.empresa_id,c.id,coalesce((select max(installment_number) from public.eva_finance_installments where contract_id=c.id),0)+1,
      private.eva_br_add_business_days(today,5),v_fine,'pending','eva_contract_fine',v_id::text)
    returning id into v_fine_installment;
  end if;
  v_agent:=nullif(left(btrim(regexp_replace(coalesce(p_user_agent,''),'[[:cntrl:]]','','g')),512),'');
  insert into private.eva_finance_contract_cancellations(id,empresa_id,contract_id,requested_by_user_id,cancelled_at,access_until,
    as_of_date,billing_mode,fidelity_starts_on,fidelity_ends_on,months_used,remaining_months,monthly_amount_cents,fine_bps,
    fine_cents,fine_reason,fine_installment_id,quote_sha256,terms_version_id,provider_cancellation_pending,native_session_id,
    user_agent,ip_hash)
  values(v_id,c.empresa_id,c.id,uid,v_now,v_access,(q->>'asOf')::date,c.billing_mode,c.fidelity_starts_on,c.fidelity_ends_on,
    (q->>'monthsUsed')::integer,(q->>'remainingMonths')::integer,c.monthly_amount_cents,3000,v_fine,q->>'fineReason',
    v_fine_installment,q->>'quoteSha256',c.terms_version_id,coalesce(s.provider_subscription_id is not null and s.status<>'CANCELLED',false),
    case when coalesce(v_session,'') ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then v_session::uuid end,
    v_agent,p_ip_hash)
  returning * into x;
  v_product:=coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
    (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))::uuid;
  if s.id is not null and s.status<>'CANCELLED' then
    update private.eva_patient_plan_subscriptions set status='CANCELLED',version=version+1,updated_at=now() where id=s.id;
  end if;
  update public.eva_finance_contracts set status='cancelled',cancelled_at=coalesce(cancelled_at,x.cancelled_at),
    cancellation_reason=coalesce(cancellation_reason,'CUSTOMER_REQUEST'),updated_at=now() where id=c.id;
  -- Dependents keep the plan until the same cutoff.
  update public.eva_client_relationships set status='ENDED',valid_until=x.access_until
    where empresa_id=c.empresa_id and product_id=v_product and responsible_client_id=c.source_lead_id
      and relationship_type='DEPENDENT' and status='ACTIVE' and metadata->>'patientPlanContractId'=c.id::text;
  if s.id is not null then
    perform private.eva_patient_plan_subscription_record(s.id,'cancelled',jsonb_build_object(
      'providerCancellationPending',x.provider_cancellation_pending,'cancellationId',x.id,'fineCents',x.fine_cents,
      'accessUntil',x.access_until));
  end if;
  return jsonb_build_object('status','CANCELLED','contractId',c.id,'cancelledAt',x.cancelled_at,'accessUntil',x.access_until,
    'fineCents',x.fine_cents,'remainingMonths',x.remaining_months,'fineReason',x.fine_reason,
    'fineInstallmentId',x.fine_installment_id,'providerCancellationPending',x.provider_cancellation_pending,
    'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_cancel(uuid,text,text,text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_cancel(uuid,text,text,text) to authenticated;

-- Post-paid: one in-app billing acceptance authorizes the monthly invoices.
-- It activates the contract, starts the fidelity and issues the first,
-- pro-rata invoice (due on the 5th business day of the next month).
-- Clinical provisioning of post-paid lives is not part of this step.
create function public.eva_patient_postpaid_billing_accept(
  p_contract_id uuid, p_terms_version_id text, p_user_agent text default null, p_ip_hash text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
  a private.eva_finance_postpaid_billing_acceptances; v_terms private.eva_patient_terms_versions; n public.eva_finance_installments;
  v_accepted text; v_session text:=auth.jwt()->>'session_id'; v_agent text; activated boolean:=false; v_first uuid;
begin
  if p_ip_hash is not null and p_ip_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'patient_postpaid_invalid_request' using errcode='22023';
  end if;
  v_accepted:=private.eva_patient_terms_accepted_version(uid);
  if v_accepted is null then raise exception 'patient_terms_acceptance_required' using errcode='42501'; end if;
  if p_terms_version_id is distinct from v_accepted then raise exception 'patient_terms_version_mismatch' using errcode='22023'; end if;
  v_terms:=private.eva_patient_terms_current();
  select * into c from public.eva_finance_contracts where id=c.id for update;
  select * into a from private.eva_finance_postpaid_billing_acceptances where contract_id=c.id;
  if a.id is null then
    if c.billing_mode<>'POSTPAID' or c.cancelled_at is not null or c.status not in ('draft','active','suspended')
      or c.billing_interval is distinct from 'monthly' then
      raise exception 'patient_postpaid_billing_not_acceptable' using errcode='42501';
    end if;
    activated:=c.status='draft';
    perform pg_catalog.set_config('eva.contract_fidelity_writer','on',true);
    update public.eva_finance_contracts set status=case when status='draft' then 'active' else status end,
      starts_at=coalesce(starts_at,(now() at time zone 'America/Sao_Paulo')::date),
      terms_version_id=coalesce(terms_version_id,v_accepted),updated_at=now()
    where id=c.id;
    perform pg_catalog.set_config('eva.contract_fidelity_writer','off',true);
    perform private.eva_finance_contract_fidelity_start(c.id,now());
    select * into c from public.eva_finance_contracts where id=c.id;
    -- The acceptance row must exist before the first invoice can be collectible;
    -- the invoice itself is issued first so the record names it.
    v_first:=private.eva_finance_postpaid_issue_invoice(c.id,c.fidelity_starts_on);
    v_agent:=nullif(left(btrim(regexp_replace(coalesce(p_user_agent,''),'[[:cntrl:]]','','g')),512),'');
    insert into private.eva_finance_postpaid_billing_acceptances(empresa_id,contract_id,first_installment_id,accepted_by_user_id,
      terms_version_id,terms_content_sha256,lives_count,monthly_amount_cents,native_session_id,user_agent,ip_hash)
    values(c.empresa_id,c.id,v_first,uid,v_terms.version_id,v_terms.content_sha256,c.lives_count,c.monthly_amount_cents,
      case when coalesce(v_session,'') ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then v_session::uuid end,
      v_agent,p_ip_hash)
    returning * into a;
  elsif a.accepted_by_user_id is distinct from uid then
    raise exception 'patient_contract_access_denied' using errcode='42501';
  end if;
  select * into n from public.eva_finance_installments where id=a.first_installment_id;
  return jsonb_build_object('accepted',true,'acceptanceId',a.id,'acceptedAt',a.accepted_at,'contractId',c.id,
    'termsVersionId',a.terms_version_id,'contractActivated',activated,'contractStatus',c.status,
    'fidelityStartsOn',c.fidelity_starts_on,'fidelityEndsOn',c.fidelity_ends_on,
    'firstInvoice',jsonb_build_object('installmentId',n.id,'dueDate',n.due_date,'amountCents',n.amount_cents),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_postpaid_billing_accept(uuid,text,text,text) from public,anon,service_role;
grant execute on function public.eva_patient_postpaid_billing_accept(uuid,text,text,text) to authenticated;

notify pgrst, 'reload schema';
commit;
