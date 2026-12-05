-- EVA Finance V11 unified core.
-- Forward-only: consolidates internal financial commands, approvals and remuneration
-- without enabling any external financial provider or queue.

-- A partial receipt is an internal accounting state, never a provider event.
alter table public.eva_finance_installments
  drop constraint if exists eva_finance_installments_status_check;
alter table public.eva_finance_installments
  add constraint eva_finance_installments_status_check
  check (status in ('pending','overdue','partial','paid','cancelled','refunded'));

create table if not exists public.eva_finance_approval_requests (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  unidade_id uuid references private.eva_business_units(id) on delete restrict,
  kind text not null check (kind in ('receipt','expense','franchise_close')),
  subject_id uuid not null,
  status text not null default 'pending'
    check (status in ('pending','approved','rejected','reversed')),
  idempotency_key text not null,
  requested_by uuid not null references auth.users(id) on delete restrict,
  reviewed_by uuid references auth.users(id) on delete restrict,
  reason text,
  review_reason text,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  unique (empresa_id, kind, idempotency_key)
);

create unique index if not exists eva_finance_approval_one_pending_subject_uq
  on public.eva_finance_approval_requests (empresa_id, kind, subject_id)
  where status = 'pending';
create index if not exists eva_finance_approval_queue_idx
  on public.eva_finance_approval_requests (empresa_id, status, created_at desc);

alter table public.eva_finance_approval_requests enable row level security;
drop policy if exists eva_finance_approval_requests_read on public.eva_finance_approval_requests;
create policy eva_finance_approval_requests_read
  on public.eva_finance_approval_requests for select to authenticated
  using (
    requested_by = auth.uid()
    or private.eva_finance_is_c_level(empresa_id)
    or private.eva_has_capability(empresa_id, auth.uid(), 'finance.management.read')
  );

-- The rule snapshot is immutable after contract conversion. New rules affect new leads.
create table if not exists private.eva_hr_remuneration_rules (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  employment_type text not null check (employment_type in ('PJ','CLT')),
  calculation_basis text not null
    check (calculation_basis in ('gross_receivable','net_receivable','plan')),
  rate_bps integer not null check (rate_bps between 0 and 10000),
  payout_competencies smallint not null default 3 check (payout_competencies between 1 and 24),
  version integer not null,
  active_from date not null default current_date,
  active_until date,
  status text not null default 'active' check (status in ('draft','active','superseded','retired')),
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (active_until is null or active_until >= active_from),
  unique (empresa_id, employment_type, version)
);

create unique index if not exists eva_hr_remuneration_active_rule_uq
  on private.eva_hr_remuneration_rules (empresa_id, employment_type)
  where status = 'active';

create table if not exists private.eva_lead_commercial_assignments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  seller_user_id uuid not null references auth.users(id) on delete restrict,
  franchise_business_unit_id uuid references private.eva_business_units(id) on delete restrict,
  remuneration_rule_id uuid references private.eva_hr_remuneration_rules(id) on delete restrict,
  rule_snapshot jsonb not null,
  assigned_by uuid not null references auth.users(id) on delete restrict,
  reason text not null,
  active boolean not null default true,
  assigned_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (lead_id)
);

alter table public.eva_finance_contracts
  add column if not exists commercial_snapshot jsonb not null default '{}'::jsonb;
alter table public.eva_finance_wallet_entries
  add column if not exists source_franchise_closing_id uuid
    references private.eva_franchise_monthly_closings(id) on delete restrict;
create unique index if not exists eva_finance_wallet_franchise_closing_uq
  on public.eva_finance_wallet_entries (source_franchise_closing_id)
  where source_franchise_closing_id is not null;

alter table private.eva_franchise_monthly_closings
  add column if not exists approval_request_id uuid
    references public.eva_finance_approval_requests(id) on delete restrict;

create or replace function public.eva_hr_publish_remuneration_rule(
  p_empresa_id uuid,
  p_employment_type text,
  p_calculation_basis text,
  p_rate_bps integer,
  p_payout_competencies smallint,
  p_active_from date,
  p_metadata jsonb default '{}'::jsonb
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid := auth.uid();
  v_version integer;
  v_id uuid;
begin
  if v_actor is null or not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'C-Level financial governance required' using errcode='42501';
  end if;
  if p_employment_type not in ('PJ','CLT')
     or p_calculation_basis not in ('gross_receivable','net_receivable','plan')
     or p_rate_bps not between 0 and 10000
     or p_payout_competencies not between 1 and 24
     or p_active_from is null then
    raise exception 'Invalid remuneration rule' using errcode='22023';
  end if;

  update private.eva_hr_remuneration_rules
     set status='superseded',
         active_until=case when active_from < p_active_from then p_active_from - 1 else active_until end,
         updated_at=now()
   where empresa_id=p_empresa_id and employment_type=p_employment_type and status='active';

  select coalesce(max(version),0)+1 into v_version
    from private.eva_hr_remuneration_rules
   where empresa_id=p_empresa_id and employment_type=p_employment_type;

  insert into private.eva_hr_remuneration_rules(
    empresa_id, employment_type, calculation_basis, rate_bps, payout_competencies,
    version, active_from, status, metadata, created_by
  ) values (
    p_empresa_id, p_employment_type, p_calculation_basis, p_rate_bps, p_payout_competencies,
    v_version, p_active_from, 'active', coalesce(p_metadata,'{}'::jsonb), v_actor
  ) returning id into v_id;

  perform private.eva_finance_audit(
    p_empresa_id, 'remuneration_rule.published', 'remuneration_rule', v_id,
    'Versioned rule published', null,
    jsonb_build_object(
      'employmentType',p_employment_type,'calculationBasis',p_calculation_basis,
      'rateBps',p_rate_bps,'payoutCompetencies',p_payout_competencies,'version',v_version
    )
  );
  return v_id;
end;
$$;

create or replace function public.eva_assign_lead_commercial_context(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_seller_user_id uuid,
  p_franchise_business_unit_id uuid default null,
  p_remuneration_rule_id uuid default null,
  p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid := auth.uid();
  v_rule private.eva_hr_remuneration_rules;
  v_snapshot jsonb;
  v_before jsonb;
begin
  if v_actor is null or (
    not private.eva_finance_is_c_level(p_empresa_id)
    and not private.eva_has_capability(p_empresa_id,v_actor,'finance.management.manage')
  ) then
    raise exception 'Commercial assignment requires financial management capability' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Assignment reason is required' using errcode='22023';
  end if;
  if not exists (
    select 1 from public.crm_leads
     where id=p_lead_id and empresa_id=p_empresa_id and lifecycle_status='active'
  ) then
    raise exception 'Active lead not found in empresa' using errcode='22023';
  end if;
  if p_franchise_business_unit_id is not null and not exists (
    select 1 from private.eva_business_units
     where id=p_franchise_business_unit_id and empresa_id=p_empresa_id and active
  ) then
    raise exception 'Invalid franchise business unit' using errcode='22023';
  end if;

  if p_remuneration_rule_id is not null then
    select * into v_rule from private.eva_hr_remuneration_rules
     where id=p_remuneration_rule_id and empresa_id=p_empresa_id and status='active';
  else
    select * into v_rule from private.eva_hr_remuneration_rules
     where empresa_id=p_empresa_id and status='active' and active_from<=current_date
       and (active_until is null or active_until>=current_date)
     order by case employment_type when 'PJ' then 0 else 1 end, version desc
     limit 1;
  end if;
  if not found then
    raise exception 'Active remuneration rule is required before assigning a lead' using errcode='22023';
  end if;

  select to_jsonb(a) into v_before
    from private.eva_lead_commercial_assignments a where a.lead_id=p_lead_id;

  v_snapshot := jsonb_build_object(
    'sellerUserId',p_seller_user_id,
    'franchiseBusinessUnitId',p_franchise_business_unit_id,
    'remunerationRuleId',v_rule.id,
    'remunerationVersion',v_rule.version,
    'employmentType',v_rule.employment_type,
    'calculationBasis',v_rule.calculation_basis,
    'rateBps',v_rule.rate_bps,
    'payoutCompetencies',v_rule.payout_competencies,
    'remunerationKind',case
      when v_rule.employment_type='PJ' and v_rule.calculation_basis='gross_receivable'
        then 'pj_gross_revenue'
      else 'versioned_plan'
    end,
    'assignedAt',now()
  );

  insert into private.eva_lead_commercial_assignments(
    empresa_id,lead_id,seller_user_id,franchise_business_unit_id,remuneration_rule_id,
    rule_snapshot,assigned_by,reason,active
  ) values (
    p_empresa_id,p_lead_id,p_seller_user_id,p_franchise_business_unit_id,v_rule.id,
    v_snapshot,v_actor,trim(p_reason),true
  ) on conflict (lead_id) do update set
    seller_user_id=excluded.seller_user_id,
    franchise_business_unit_id=excluded.franchise_business_unit_id,
    remuneration_rule_id=excluded.remuneration_rule_id,
    rule_snapshot=excluded.rule_snapshot,
    assigned_by=excluded.assigned_by,
    reason=excluded.reason,
    active=true,
    updated_at=now();

  update public.crm_leads
     set assigned_seller_id=p_seller_user_id, seller_assigned_at=now(), updated_at=now()
   where id=p_lead_id and empresa_id=p_empresa_id;

  insert into public.crm_lead_audit_events(
    empresa_id,lead_id,actor_user_id,source,action,metadata
  ) values (
    p_empresa_id,p_lead_id,v_actor,'eva','commercial_assignment.updated',
    jsonb_build_object('reason',trim(p_reason),'before',v_before,'after',v_snapshot)
  );
  return v_snapshot;
end;
$$;

create or replace function private.eva_capture_contract_commercial_snapshot()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_assignment private.eva_lead_commercial_assignments;
begin
  if new.source_lead_id is null then return new; end if;
  if tg_op='INSERT' or new.source_lead_id is distinct from old.source_lead_id then
    select * into v_assignment
      from private.eva_lead_commercial_assignments
     where lead_id=new.source_lead_id and empresa_id=new.empresa_id and active;
    if found then
      new.seller_user_id := v_assignment.seller_user_id;
      new.commercial_snapshot := v_assignment.rule_snapshot;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_eva_capture_contract_commercial_snapshot on public.eva_finance_contracts;
create trigger trg_eva_capture_contract_commercial_snapshot
before insert or update of source_lead_id on public.eva_finance_contracts
for each row execute function private.eva_capture_contract_commercial_snapshot();

-- New PJ snapshots use the existing V11 settlement tables and trigger. They do not
-- create rows in the deprecated eva_finance_commissions writer.
create or replace function private.eva_sales_period_contracts(
  p_empresa_id uuid,p_seller_user_id uuid,p_period_month date
) returns table(
  contract_id uuid,first_payment_id uuid,first_payment_at timestamptz,
  production_cents bigint,production_sequence integer,
  cumulative_before_cents bigint,cumulative_after_cents bigint
)
language sql
security definer
set search_path=pg_catalog,public,private
as $$
with candidates as (
  select c.id contract_id,f.payment_id first_payment_id,f.first_payment_at,
         c.gross_amount_cents::bigint production_cents
  from public.eva_finance_contracts c
  cross join lateral private.eva_sales_first_available_receivable(c.id) f
  where c.empresa_id=p_empresa_id
    and private.eva_sales_seller_of_record(c.id)=p_seller_user_id
    and c.billing_interval='monthly'
    and c.payment_terms='recurring'
    and c.cancelled_at is null
    and coalesce(c.commercial_snapshot->>'remunerationKind','') <> 'pj_gross_revenue'
    and date_trunc('month',f.first_payment_at)::date=p_period_month
), ranked as (
  select *,row_number() over(order by first_payment_at,contract_id)::integer production_sequence,
         coalesce(sum(production_cents) over(order by first_payment_at,contract_id rows between unbounded preceding and 1 preceding),0)::bigint cumulative_before_cents,
         sum(production_cents) over(order by first_payment_at,contract_id rows between unbounded preceding and current row)::bigint cumulative_after_cents
  from candidates
)
select contract_id,first_payment_id,first_payment_at,production_cents,production_sequence,cumulative_before_cents,cumulative_after_cents
from ranked order by production_sequence;
$$;

create or replace function private.eva_sales_ensure_pj_entitlement_for_payment(p_payment_id uuid)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_receivable public.eva_finance_receivables;
  v_contract public.eva_finance_contracts;
  v_seller uuid;
  v_existing private.eva_sales_commission_entitlements;
  v_id uuid;
  v_first record;
  v_rate integer;
  v_competencies smallint;
begin
  select * into v_receivable from public.eva_finance_receivables
   where payment_id=p_payment_id and status='available' and reversed_at is null;
  if not found or v_receivable.source_contract_id is null then return null; end if;
  select * into v_contract from public.eva_finance_contracts where id=v_receivable.source_contract_id;
  if not found or coalesce(v_contract.commercial_snapshot->>'remunerationKind','') <> 'pj_gross_revenue'
     or v_contract.cancelled_at is not null then return null; end if;

  v_seller:=private.eva_sales_seller_of_record(v_contract.id);
  if v_seller is null then return null; end if;
  select * into v_existing from private.eva_sales_commission_entitlements
   where empresa_id=v_contract.empresa_id and seller_user_id=v_seller
     and contract_id=v_contract.id and status in ('vesting','earned')
   order by created_at desc limit 1;
  if found then return v_existing.id; end if;

  select * into v_first from private.eva_sales_first_available_receivable(v_contract.id);
  v_rate:=coalesce((v_contract.commercial_snapshot->>'rateBps')::integer,0);
  v_competencies:=coalesce((v_contract.commercial_snapshot->>'payoutCompetencies')::smallint,3);
  if v_rate<>10000 or v_competencies<>3 then
    raise exception 'PJ snapshot must use 100 percent gross revenue across three competencies' using errcode='22023';
  end if;

  insert into private.eva_sales_commission_entitlements(
    empresa_id,seller_user_id,period_month,plan_id,plan_version,production_cents,excess_cents,
    multiplier_bps,entitlement_cents,settlement_receivable_count,status,snapshot,
    contract_id,source_first_payment_id,first_payment_at,contract_production_cents,
    contract_excess_cents,production_sequence
  ) values (
    v_contract.empresa_id,v_seller,date_trunc('month',v_first.first_payment_at)::date,
    null,coalesce((v_contract.commercial_snapshot->>'remunerationVersion')::integer,1),
    v_contract.gross_amount_cents,v_contract.gross_amount_cents,10000,
    v_contract.gross_amount_cents,3,'vesting',v_contract.commercial_snapshot,
    v_contract.id,v_first.payment_id,v_first.first_payment_at,v_contract.gross_amount_cents,
    v_contract.gross_amount_cents,1
  ) returning id into v_id;
  return v_id;
end;
$$;

create or replace function private.eva_sales_accrue_settlement_for_payment(p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_r public.eva_finance_receivables; v_e private.eva_sales_commission_entitlements;
  v_seq integer; v_amount bigint; v_id uuid; v_existing private.eva_sales_commission_settlements; v_unit uuid;
begin
  select * into v_r from public.eva_finance_receivables where payment_id=p_payment_id;
  if not found or v_r.status<>'available' or v_r.reversed_at is not null or v_r.source_contract_id is null then
    return jsonb_build_object('accrued',false,'reason','payment_not_eligible');
  end if;
  perform private.eva_sales_ensure_pj_entitlement_for_payment(p_payment_id);
  select * into v_e
    from private.eva_sales_commission_entitlements
   where contract_id=v_r.source_contract_id and status in('vesting','earned')
   order by created_at desc limit 1;
  if not found then return jsonb_build_object('accrued',false,'reason','entitlement_not_found'); end if;
  v_seq:=private.eva_sales_payment_sequence(v_e.contract_id,p_payment_id);
  if v_seq is null or v_seq>3 then return jsonb_build_object('accrued',false,'reason','outside_first_three_receivables','sequence',v_seq); end if;
  select * into v_existing from private.eva_sales_commission_settlements
   where entitlement_id=v_e.id and sequence_number=v_seq;
  if found then return jsonb_build_object('accrued',false,'reason','already_accrued','settlementId',v_existing.id,'sequence',v_seq); end if;
  v_amount:=case when v_seq<3 then floor(v_e.entitlement_cents/3.0)::bigint
                 else v_e.entitlement_cents-2*floor(v_e.entitlement_cents/3.0)::bigint end;
  insert into private.eva_sales_commission_settlements(entitlement_id,payment_id,sequence_number,amount_cents,status)
  values(v_e.id,p_payment_id,v_seq,v_amount,'earned') returning id into v_id;
  if v_seq=3 then update private.eva_sales_commission_entitlements set status='earned' where id=v_e.id; end if;
  v_unit:=private.eva_management_business_unit_for_contract(v_e.contract_id);
  insert into private.eva_finance_management_entries(
    empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
    business_unit_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level
  ) values(
    v_e.empresa_id,'seller_commission:'||v_id::text,'earned',coalesce(v_r.available_at::date,v_r.created_at::date),
    date_trunc('month',coalesce(v_r.available_at::date,v_r.created_at::date))::date,'3.03','debit',v_amount,'corporate',
    v_unit,v_e.contract_id,v_e.seller_user_id,'eva_sales_commission_settlement',v_id,'verified_by_eva'
  ) on conflict(empresa_id,event_key,line_key) do nothing;
  return jsonb_build_object('accrued',true,'settlementId',v_id,'sequence',v_seq,'amountCents',v_amount);
end;
$$;

-- Do not calculate franchise value for cancelled contracts. Existing V11 storage and
-- monthly close stay authoritative; this only closes the active-customer gap.
create or replace function private.eva_franchise_accrue_share_for_payment(p_payment_id uuid)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_receivable public.eva_finance_receivables;
  v_contract public.eva_finance_contracts;
  v_assignment private.eva_franchise_customer_assignments;
  v_unit private.eva_business_units;
  v_id uuid;
  v_share bigint;
begin
  select * into v_receivable from public.eva_finance_receivables
   where payment_id=p_payment_id and status='available' and reversed_at is null;
  if not found or v_receivable.source_contract_id is null then return null; end if;
  select * into v_contract from public.eva_finance_contracts where id=v_receivable.source_contract_id;
  if not found or v_contract.status not in ('active','completed') or v_contract.cancelled_at is not null then return null; end if;
  select * into v_assignment from private.eva_franchise_customer_assignments
   where empresa_id=v_contract.empresa_id and customer_id=v_contract.customer_id and active
     and (contract_id is null or contract_id=v_contract.id)
   order by (contract_id=v_contract.id) desc,assigned_at desc limit 1;
  if not found then return null; end if;
  select * into v_unit from private.eva_business_units where id=v_assignment.business_unit_id and active;
  if not found or v_unit.unit_type<>'franchise_external' or v_unit.external_share_bps<>3000 then return null; end if;

  v_share:=round(greatest(v_receivable.net_amount_cents,0)*3000/10000.0)::bigint;
  insert into private.eva_franchise_share_entries(
    empresa_id,business_unit_id,payment_id,gross_received_cents,tax_cents,eligible_base_cents,share_bps,share_cents,status
  ) values(
    v_contract.empresa_id,v_unit.id,p_payment_id,v_receivable.gross_amount_cents,v_receivable.tax_amount_cents,
    v_receivable.net_amount_cents,3000,v_share,'accrued'
  ) on conflict(business_unit_id,payment_id) do update
     set gross_received_cents=excluded.gross_received_cents,tax_cents=excluded.tax_cents,
         eligible_base_cents=excluded.eligible_base_cents,share_bps=excluded.share_bps,
         share_cents=excluded.share_cents
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function private.eva_finance_apply_internal_receipt(
  p_empresa_id uuid,p_installment_id uuid,p_confirmation_key text,
  p_amount_cents bigint,p_paid_at timestamptz,p_reason text
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_installment public.eva_finance_installments;
  v_contract public.eva_finance_contracts;
  v_payment public.eva_finance_payments;
  v_prior bigint:=0;
  v_total bigint:=0;
  v_tax bigint:=0;
begin
  if not private.eva_v11_runtime_gate_enabled(p_empresa_id,'finance_posting') then
    raise exception 'Finance posting gate disabled' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_confirmation_key,'')),'') is null or p_amount_cents<=0 then
    raise exception 'Invalid internal receipt' using errcode='22023';
  end if;
  select * into v_installment from public.eva_finance_installments
   where id=p_installment_id and empresa_id=p_empresa_id for update;
  if not found or v_installment.status in ('cancelled','refunded') then
    raise exception 'Installment is not receivable' using errcode='22023';
  end if;
  select * into v_contract from public.eva_finance_contracts where id=v_installment.contract_id;
  if not found or v_contract.status not in ('active','completed') or v_contract.cancelled_at is not null then
    raise exception 'Contract is not receivable' using errcode='22023';
  end if;

  select * into v_payment from public.eva_finance_payments
   where empresa_id=p_empresa_id and provider='internal_eva'
     and provider_payment_id=trim(p_confirmation_key);
  if found then
    if v_payment.installment_id<>p_installment_id or v_payment.amount_cents<>p_amount_cents then
      raise exception 'Idempotency key belongs to a different receipt' using errcode='23505';
    end if;
    return v_payment.id;
  end if;

  select coalesce(sum(amount_cents),0) into v_prior
    from public.eva_finance_payments
   where installment_id=p_installment_id and status='confirmed';
  if p_amount_cents > v_installment.amount_cents-v_prior then
    raise exception 'Confirmed amount exceeds installment balance' using errcode='22023';
  end if;

  insert into public.eva_finance_payments(
    empresa_id,installment_id,provider,provider_payment_id,confirmation_key,
    status,amount_cents,paid_at,confirmed_by
  ) values(
    p_empresa_id,p_installment_id,'internal_eva',trim(p_confirmation_key),trim(p_confirmation_key),
    'confirmed',p_amount_cents,coalesce(p_paid_at,now()),auth.uid()
  ) returning * into v_payment;

  v_total:=v_prior+p_amount_cents;
  update public.eva_finance_installments
     set status=case when v_total=v_installment.amount_cents then 'paid' else 'partial' end,
         updated_at=now()
   where id=v_installment.id;

  select round(p_amount_cents*tax_rate_bps/10000.0)::bigint into v_tax
    from public.eva_finance_settings where empresa_id=p_empresa_id;
  v_tax:=coalesce(v_tax,0);
  insert into public.eva_finance_receivables(
    empresa_id,payment_id,source_contract_id,gross_amount_cents,tax_amount_cents,
    net_amount_cents,status,available_at
  ) values(
    p_empresa_id,v_payment.id,v_contract.id,p_amount_cents,v_tax,
    p_amount_cents-v_tax,'available',coalesce(p_paid_at,now())
  );

  perform private.eva_finance_audit(
    p_empresa_id,'payment.confirmed.internal','payment',v_payment.id,p_reason,null,
    jsonb_build_object('installmentId',p_installment_id,'amountCents',p_amount_cents,
      'remainingCents',v_installment.amount_cents-v_total,'confirmationKey',trim(p_confirmation_key))
  );
  return v_payment.id;
end;
$$;

create or replace function public.eva_finance_submit_internal_receipt(
  p_empresa_id uuid,p_installment_id uuid,p_amount_cents bigint,p_paid_at timestamptz,
  p_confirmation_key text,p_reason text,p_evidence_ref text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_request public.eva_finance_approval_requests;
begin
  if v_actor is null or (
    not private.eva_finance_is_c_level(p_empresa_id)
    and not private.eva_has_capability(p_empresa_id,v_actor,'finance.management.manage')
  ) then raise exception 'Financial management capability required' using errcode='42501'; end if;
  if p_amount_cents<=0 or nullif(trim(coalesce(p_confirmation_key,'')),'') is null then
    raise exception 'Invalid receipt submission' using errcode='22023';
  end if;
  select * into v_request from public.eva_finance_approval_requests
   where empresa_id=p_empresa_id and kind='receipt' and idempotency_key=trim(p_confirmation_key);
  if found then
    if v_request.subject_id<>p_installment_id or coalesce((v_request.payload->>'amountCents')::bigint,0)<>p_amount_cents then
      raise exception 'Idempotency key belongs to a different receipt request' using errcode='23505';
    end if;
    return jsonb_build_object('id',v_request.id,'status',v_request.status,'idempotent',true);
  end if;

  insert into public.eva_finance_approval_requests(
    empresa_id,kind,subject_id,idempotency_key,requested_by,reason,payload
  ) values(
    p_empresa_id,'receipt',p_installment_id,trim(p_confirmation_key),v_actor,nullif(trim(coalesce(p_reason,'')), ''),
    jsonb_build_object('amountCents',p_amount_cents,'paidAt',coalesce(p_paid_at,now()),'evidenceRef',nullif(trim(coalesce(p_evidence_ref,'')), ''))
  ) returning * into v_request;
  perform private.eva_finance_audit(p_empresa_id,'approval.requested','approval',v_request.id,p_reason,null,to_jsonb(v_request));
  return jsonb_build_object('id',v_request.id,'status',v_request.status,'idempotent',false);
end;
$$;

create or replace function public.eva_finance_submit_expense(
  p_empresa_id uuid,p_business_unit_id uuid,p_description text,p_supplier_name text,
  p_competence_date date,p_due_date date,p_amount_cents bigint,p_account_code text,
  p_cost_center_id uuid,p_profit_center_id uuid,p_reason text,p_idempotency_key text,
  p_evidence_ref text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_request public.eva_finance_approval_requests;
begin
  if v_actor is null or (
    not private.eva_finance_is_c_level(p_empresa_id)
    and not private.eva_has_capability(p_empresa_id,v_actor,'finance.management.manage')
  ) then raise exception 'Financial management capability required' using errcode='42501'; end if;
  if p_amount_cents<=0 or p_competence_date is null or p_due_date is null
     or nullif(trim(coalesce(p_description,'')),'') is null
     or nullif(trim(coalesce(p_idempotency_key,'')),'') is null then
    raise exception 'Invalid expense submission' using errcode='22023';
  end if;
  select * into v_request from public.eva_finance_approval_requests
   where empresa_id=p_empresa_id and kind='expense' and idempotency_key=trim(p_idempotency_key);
  if found then
    return jsonb_build_object('id',v_request.id,'status',v_request.status,'idempotent',true);
  end if;

  insert into public.eva_finance_approval_requests(
    empresa_id,unidade_id,kind,subject_id,idempotency_key,requested_by,reason,payload
  ) values(
    p_empresa_id,p_business_unit_id,'expense',gen_random_uuid(),trim(p_idempotency_key),v_actor,
    nullif(trim(coalesce(p_reason,'')), ''),
    jsonb_build_object(
      'description',trim(p_description),'supplierName',nullif(trim(coalesce(p_supplier_name,'')), ''),
      'competenceDate',p_competence_date,'dueDate',p_due_date,'amountCents',p_amount_cents,
      'accountCode',nullif(trim(coalesce(p_account_code,'')), ''),'costCenterId',p_cost_center_id,
      'profitCenterId',p_profit_center_id,'evidenceRef',nullif(trim(coalesce(p_evidence_ref,'')), '')
    )
  ) returning * into v_request;
  perform private.eva_finance_audit(p_empresa_id,'approval.requested','approval',v_request.id,p_reason,null,to_jsonb(v_request));
  return jsonb_build_object('id',v_request.id,'status',v_request.status,'idempotent',false);
end;
$$;

create or replace function public.eva_finance_create_expense(
  p_empresa_id uuid,p_business_unit_id uuid,p_description text,p_supplier_name text,
  p_competence_date date,p_due_date date,p_amount_cents bigint,p_account_code text,
  p_cost_center_id uuid default null,p_profit_center_id uuid default null,p_reason text default null
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_result jsonb;
begin
  v_result:=public.eva_finance_submit_expense(
    p_empresa_id,p_business_unit_id,p_description,p_supplier_name,p_competence_date,p_due_date,
    p_amount_cents,p_account_code,p_cost_center_id,p_profit_center_id,p_reason,
    'legacy-expense:'||gen_random_uuid()::text,null
  );
  return (v_result->>'id')::uuid;
end;
$$;

create or replace function private.eva_finance_apply_expense_approval(
  p_request public.eva_finance_approval_requests
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_payable_id uuid;
  v_scope text:='corporate';
  v_unit private.eva_business_units;
begin
  if p_request.unidade_id is not null then
    select * into v_unit from private.eva_business_units where id=p_request.unidade_id and empresa_id=p_request.empresa_id and active;
    if not found then raise exception 'Invalid business unit' using errcode='22023'; end if;
    if v_unit.unit_type='franchise_external' and v_unit.consolidation_mode<>'full' then v_scope:='unit_internal'; end if;
  end if;
  insert into public.eva_finance_payables(
    empresa_id,description,supplier_name,due_date,amount_cents,status,competence_date,
    business_unit_id,cost_center_id,profit_center_id,account_code,approval_status
  ) values(
    p_request.empresa_id,p_request.payload->>'description',nullif(p_request.payload->>'supplierName',''),
    (p_request.payload->>'dueDate')::date,(p_request.payload->>'amountCents')::bigint,'pending',
    (p_request.payload->>'competenceDate')::date,p_request.unidade_id,
    nullif(p_request.payload->>'costCenterId','')::uuid,nullif(p_request.payload->>'profitCenterId','')::uuid,
    nullif(p_request.payload->>'accountCode',''),'approved'
  ) returning id into v_payable_id;
  insert into private.eva_finance_management_entries(
    empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
    business_unit_id,cost_center_id,profit_center_id,source_entity_type,source_entity_id,trust_level,metadata
  ) values(
    p_request.empresa_id,'payable:'||v_payable_id::text,'expense',
    (p_request.payload->>'competenceDate')::date,date_trunc('month',(p_request.payload->>'competenceDate')::date)::date,
    nullif(p_request.payload->>'accountCode',''),'debit',(p_request.payload->>'amountCents')::bigint,v_scope,
    p_request.unidade_id,nullif(p_request.payload->>'costCenterId','')::uuid,
    nullif(p_request.payload->>'profitCenterId','')::uuid,'eva_finance_payable',v_payable_id,
    'verified_by_eva',jsonb_build_object('approvalRequestId',p_request.id,'reason',p_request.reason)
  ) on conflict(empresa_id,event_key,line_key) do nothing;
  return v_payable_id;
end;
$$;

create or replace function public.eva_franchise_submit_month_close(
  p_empresa_id uuid,p_business_unit_id uuid,p_period_month date,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_result jsonb;
  v_close private.eva_franchise_monthly_closings;
  v_request public.eva_finance_approval_requests;
  v_key text;
begin
  v_result:=public.eva_franchise_calculate_month_close(p_empresa_id,p_business_unit_id,p_period_month,p_reason);
  select * into v_close from private.eva_franchise_monthly_closings
   where empresa_id=p_empresa_id and business_unit_id=p_business_unit_id and period_month=p_period_month for update;
  if not found or v_close.share_cents<=0 then
    return jsonb_build_object('closingId',coalesce(v_close.id,null),'status','closed','idempotent',true);
  end if;
  v_key:='franchise-close:'||p_business_unit_id::text||':'||p_period_month::text;
  select * into v_request from public.eva_finance_approval_requests
   where empresa_id=p_empresa_id and kind='franchise_close' and idempotency_key=v_key;
  if found then
    return jsonb_build_object('id',v_request.id,'status',v_request.status,'idempotent',true);
  end if;
  insert into public.eva_finance_approval_requests(
    empresa_id,unidade_id,kind,subject_id,idempotency_key,requested_by,reason,payload
  ) values(
    p_empresa_id,p_business_unit_id,'franchise_close',v_close.id,v_key,auth.uid(),trim(p_reason),
    jsonb_build_object('periodMonth',p_period_month,'shareCents',v_close.share_cents)
  ) returning * into v_request;
  update private.eva_franchise_monthly_closings set approval_request_id=v_request.id where id=v_close.id;
  perform private.eva_finance_audit(p_empresa_id,'approval.requested','approval',v_request.id,p_reason,null,to_jsonb(v_request));
  return jsonb_build_object('id',v_request.id,'status',v_request.status,'idempotent',false);
end;
$$;

create or replace function private.eva_finance_apply_franchise_close_approval(
  p_request public.eva_finance_approval_requests
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_close private.eva_franchise_monthly_closings; v_unit private.eva_business_units; v_wallet uuid;
begin
  select * into v_close from private.eva_franchise_monthly_closings where id=p_request.subject_id for update;
  if not found or v_close.empresa_id<>p_request.empresa_id then raise exception 'Franchise close not found' using errcode='22023'; end if;
  select * into v_unit from private.eva_business_units where id=v_close.business_unit_id and active;
  if not found or v_unit.franchise_owner_user_id is null then raise exception 'Franchise owner is required' using errcode='22023'; end if;
  if v_unit.franchise_owner_user_id=auth.uid() then raise exception 'Beneficiary cannot approve own franchise close' using errcode='42501'; end if;
  insert into public.eva_finance_wallet_entries(
    empresa_id,beneficiary_user_id,source_franchise_closing_id,entry_kind,amount_cents,
    sequence_number,sequence_total,status,approval_reason,approved_by,approved_at,available_at
  ) values(
    p_request.empresa_id,v_unit.franchise_owner_user_id,v_close.id,'commission',v_close.share_cents,
    1,1,'available',p_request.review_reason,auth.uid(),now(),now()
  ) on conflict (source_franchise_closing_id) where source_franchise_closing_id is not null
    do update set amount_cents=excluded.amount_cents, status='available',approved_by=excluded.approved_by,
      approved_at=excluded.approved_at,available_at=excluded.available_at
  returning id into v_wallet;
  update private.eva_franchise_monthly_closings set status='closed',approved_at=now() where id=v_close.id;
  return v_wallet;
end;
$$;

create or replace function public.eva_finance_review_financial_approval(
  p_approval_id uuid,p_decision text,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_request public.eva_finance_approval_requests;
  v_subject_id uuid;
begin
  select * into v_request from public.eva_finance_approval_requests where id=p_approval_id for update;
  if not found then raise exception 'Approval request not found' using errcode='22023'; end if;
  if v_actor is null or not private.eva_finance_is_c_level(v_request.empresa_id) then
    raise exception 'C-Level approval required' using errcode='42501';
  end if;
  if v_request.status<>'pending' then
    return jsonb_build_object('id',v_request.id,'status',v_request.status,'idempotent',true);
  end if;
  if v_request.requested_by=v_actor then raise exception 'Requester cannot approve own request' using errcode='42501'; end if;
  if p_decision not in ('approved','rejected') or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Decision and reason are required' using errcode='22023';
  end if;
  if p_decision='rejected' then
    update public.eva_finance_approval_requests
       set status='rejected',reviewed_by=v_actor,review_reason=trim(p_reason),reviewed_at=now()
     where id=v_request.id;
    perform private.eva_finance_audit(v_request.empresa_id,'approval.rejected','approval',v_request.id,p_reason,to_jsonb(v_request),null);
    return jsonb_build_object('id',v_request.id,'status','rejected','idempotent',false);
  end if;

  if v_request.kind='receipt' then
    v_subject_id:=private.eva_finance_apply_internal_receipt(
      v_request.empresa_id,v_request.subject_id,v_request.idempotency_key,
      (v_request.payload->>'amountCents')::bigint,(v_request.payload->>'paidAt')::timestamptz,
      coalesce(v_request.reason,trim(p_reason))
    );
  elsif v_request.kind='expense' then
    v_subject_id:=private.eva_finance_apply_expense_approval(v_request);
  else
    v_subject_id:=private.eva_finance_apply_franchise_close_approval(v_request);
  end if;

  update public.eva_finance_approval_requests
     set status='approved',reviewed_by=v_actor,review_reason=trim(p_reason),reviewed_at=now()
   where id=v_request.id;
  perform private.eva_finance_audit(
    v_request.empresa_id,'approval.approved','approval',v_request.id,p_reason,to_jsonb(v_request),
    jsonb_build_object('subjectResultId',v_subject_id)
  );
  return jsonb_build_object('id',v_request.id,'status','approved','subjectResultId',v_subject_id,'idempotent',false);
end;
$$;

create or replace function public.eva_finance_confirm_internal_payment(
  p_empresa_id uuid,p_installment_id uuid,p_confirmation_key text,p_amount_cents bigint,
  p_paid_at timestamptz default now(),p_reason text default null
) returns public.eva_finance_payments
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_payment public.eva_finance_payments; v_payment_id uuid;
begin
  if not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'C-Level financial governance required' using errcode='42501';
  end if;
  v_payment_id:=private.eva_finance_apply_internal_receipt(
    p_empresa_id,p_installment_id,p_confirmation_key,p_amount_cents,p_paid_at,p_reason
  );
  select * into v_payment from public.eva_finance_payments where id=v_payment_id;
  return v_payment;
end;
$$;

create or replace function public.eva_finance_reverse_internal_payment(
  p_payment_id uuid,p_reason text
) returns public.eva_finance_payments
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_payment public.eva_finance_payments;
  v_installment public.eva_finance_installments;
  v_remaining_paid bigint;
begin
  select * into v_payment from public.eva_finance_payments where id=p_payment_id for update;
  if not found or v_payment.provider<>'internal_eva' then raise exception 'Internal payment not found' using errcode='22023'; end if;
  if not private.eva_finance_is_c_level(v_payment.empresa_id) then raise exception 'C-Level financial governance required' using errcode='42501'; end if;
  if v_payment.status<>'confirmed' or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Only confirmed payment with reason can be reversed' using errcode='22023';
  end if;
  update public.eva_finance_payments
     set status='refunded',reversed_at=now(),reversal_reason=trim(p_reason),updated_at=now()
   where id=v_payment.id returning * into v_payment;
  update public.eva_finance_receivables
     set status='reversed',reversed_at=now(),reversal_reason=trim(p_reason),updated_at=now()
   where payment_id=v_payment.id and status<>'reversed';
  update public.eva_finance_commissions
     set status='reversed',adjustment_reason=trim(p_reason),updated_at=now()
   where payment_id=v_payment.id and status<>'reversed';
  update public.eva_finance_wallet_entries
     set status='reversed',approval_reason=trim(p_reason),updated_at=now()
   where source_payment_id=v_payment.id and status in ('pending_approval','available');

  select * into v_installment from public.eva_finance_installments where id=v_payment.installment_id for update;
  select coalesce(sum(amount_cents),0) into v_remaining_paid
    from public.eva_finance_payments where installment_id=v_installment.id and status='confirmed';
  update public.eva_finance_installments
     set status=case
       when v_remaining_paid=0 then 'pending'
       when v_remaining_paid<v_installment.amount_cents then 'partial'
       else 'paid'
     end,updated_at=now()
   where id=v_installment.id;
  perform private.eva_finance_audit(
    v_payment.empresa_id,'payment.reversed.internal','payment',v_payment.id,p_reason,
    jsonb_build_object('status','confirmed'),jsonb_build_object('status','refunded','remainingPaidCents',v_remaining_paid)
  );
  return v_payment;
end;
$$;

-- Fail closed in every environment. Asaas remains a future inbound/read integration;
-- no public database command can enable an outbound provider call.
create or replace function public.eva_finance_can_operate_asaas(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path=pg_catalog,public,private
as $$ select false; $$;

-- Preserve an already-deployed return type. PostgreSQL cannot change a function's
-- composite return type with CREATE OR REPLACE; production has the historical
-- gateway composite, while a clean V11 build intentionally has no gateway type.
do $eva_asaas_return_compat$
declare
  v_return_schema name;
  v_return_type name;
begin
  select return_namespace.nspname,return_type.typname
    into v_return_schema,v_return_type
    from pg_proc procedure
    join pg_namespace procedure_namespace on procedure_namespace.oid=procedure.pronamespace
    join pg_type return_type on return_type.oid=procedure.prorettype
    join pg_namespace return_namespace on return_namespace.oid=return_type.typnamespace
   where procedure_namespace.nspname='public'
     and procedure.proname='eva_finance_activate_asaas_receivables'
     and procedure.oid=to_regprocedure(
       'public.eva_finance_activate_asaas_receivables(uuid,timestamp with time zone)'
     );

  if v_return_schema='public' and v_return_type='eva_finance_gateway_configs' then
    execute $eva_asaas_gateway_hard_stop$
      create or replace function public.eva_finance_activate_asaas_receivables(
        p_empresa_id uuid,p_connection_verified_at timestamptz default now()
      ) returns public.eva_finance_gateway_configs
      language plpgsql
      security definer
      set search_path=pg_catalog,public,private
      as $eva_asaas_hard_stop$
      begin
        raise exception 'Asaas external calls are fail-closed by EVA policy' using errcode='42501';
      end;
      $eva_asaas_hard_stop$;
    $eva_asaas_gateway_hard_stop$;
  elsif v_return_schema is null
     or (v_return_schema='public' and v_return_type='eva_finance_settings') then
    execute $eva_asaas_settings_hard_stop$
      create or replace function public.eva_finance_activate_asaas_receivables(
        p_empresa_id uuid,p_connection_verified_at timestamptz default now()
      ) returns public.eva_finance_settings
      language plpgsql
      security definer
      set search_path=pg_catalog,public,private
      as $eva_asaas_hard_stop$
      begin
        raise exception 'Asaas external calls are fail-closed by EVA policy' using errcode='42501';
      end;
      $eva_asaas_hard_stop$;
    $eva_asaas_settings_hard_stop$;
  else
    raise exception
      'Unsupported existing Asaas activation return type %.%; refusing to change it',
      v_return_schema,v_return_type
      using errcode='42804';
  end if;
end;
$eva_asaas_return_compat$;

-- V11 has no provider configuration surface. The legacy gateway table is
-- intentionally optional in a clean schema; this hard-stop never creates,
-- mutates or calls an external provider.

-- Forward-only MobiMedical operational and financial history purge. The tenant,
-- identities, memberships, profiles and capability overrides are deliberately outside scope.
do $eva_mobi_purge$
declare
  v_empresa uuid:='8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_before jsonb;
  v_after jsonb;
  v_before_hash text;
  v_after_hash text;
  v_protected_before jsonb;
  v_protected_after jsonb;
begin
  if not pg_try_advisory_xact_lock(hashtextextended('eva-finance:mobimedical-purge:' || v_empresa::text, 0)) then
    raise exception 'MobiMedical purge is already running' using errcode='55P03';
  end if;

  perform 1 from public.crm_empresas
   where id=v_empresa and name='MobiMedical'
   for update;
  -- Clean local history deliberately does not fabricate the historical Mobi
  -- tenant. With no verified tenant, there is no scoped data to purge.
  if found then

  select jsonb_build_object(
    'empresaRows',(select count(*) from public.crm_empresas where id=v_empresa),
    'memberships',(select count(*) from public.crm_empresa_members where empresa_id=v_empresa),
    'profilesForMembers',(select count(*) from public.profiles p join public.crm_empresa_members m on m.user_id=p.id where m.empresa_id=v_empresa),
    'capabilityOverrides',(select count(*) from private.eva_user_capability_overrides where empresa_id=v_empresa)
  ) into v_protected_before;

  select jsonb_build_object(
    'approvalRequests',(select count(*) from public.eva_finance_approval_requests where empresa_id=v_empresa),
    'walletEntries',(select count(*) from public.eva_finance_wallet_entries where empresa_id=v_empresa),
    'payoutApprovals',(select count(*) from public.eva_finance_payout_approvals where empresa_id=v_empresa),
    'payouts',(select count(*) from public.eva_finance_payouts where empresa_id=v_empresa),
    'legacyCommissions',(select count(*) from public.eva_finance_commissions where empresa_id=v_empresa),
    'salesAdjustments',(select count(*) from private.eva_sales_commission_adjustments where empresa_id=v_empresa),
    'salesSettlements',(select count(*) from private.eva_sales_commission_settlements s join private.eva_sales_commission_entitlements e on e.id=s.entitlement_id where e.empresa_id=v_empresa),
    'salesEntitlements',(select count(*) from private.eva_sales_commission_entitlements where empresa_id=v_empresa),
    'salesClosings',(select count(*) from private.eva_sales_period_closings where empresa_id=v_empresa),
    'franchiseAdjustments',(select count(*) from private.eva_franchise_share_adjustments where empresa_id=v_empresa),
    'franchiseClosings',(select count(*) from private.eva_franchise_monthly_closings where empresa_id=v_empresa),
    'franchiseEntries',(select count(*) from private.eva_franchise_share_entries where empresa_id=v_empresa),
    'franchiseAssignments',(select count(*) from private.eva_franchise_customer_assignments where empresa_id=v_empresa),
    'managementEntries',(select count(*) from private.eva_finance_management_entries where empresa_id=v_empresa),
    'receivables',(select count(*) from public.eva_finance_receivables where empresa_id=v_empresa),
    'payments',(select count(*) from public.eva_finance_payments where empresa_id=v_empresa),
    'payables',(select count(*) from public.eva_finance_payables where empresa_id=v_empresa),
    'salesAllocations',(select count(*) from public.eva_finance_sales_allocations where empresa_id=v_empresa),
    'contractItems',(select count(*) from public.eva_finance_contract_items i join public.eva_finance_contracts c on c.id=i.contract_id where c.empresa_id=v_empresa),
    'legalTenders',(select count(*) from private.eva_legal_tenders t join public.eva_finance_contracts c on c.id=t.contract_id where c.empresa_id=v_empresa),
    'installments',(select count(*) from public.eva_finance_installments where empresa_id=v_empresa),
    'contracts',(select count(*) from public.eva_finance_contracts where empresa_id=v_empresa),
    'customers',(select count(*) from public.eva_finance_customers where empresa_id=v_empresa),
    'leadAudits',(select count(*) from public.crm_lead_audit_events where empresa_id=v_empresa),
    'leadIdentities',(select count(*) from public.crm_lead_identities where empresa_id=v_empresa),
    'leadTags',(select count(*) from public.crm_lead_tag_links where empresa_id=v_empresa),
    'leadTasks',(select count(*) from public.lead_tasks t join public.crm_leads l on l.id=t.lead_id where l.empresa_id=v_empresa),
    'leadImportRows',(select count(*) from public.crm_lead_import_rows r join public.crm_leads l on l.id=r.lead_id where l.empresa_id=v_empresa),
    'leadAssignments',(select count(*) from private.eva_lead_commercial_assignments where empresa_id=v_empresa),
    'leads',(select count(*) from public.crm_leads where empresa_id=v_empresa),
    'campaignJourney',(select count(*) from public.crm_campaign_lead_journey where empresa_id=v_empresa),
    'campaignSnapshotRecipients',(select count(*) from public.crm_campaign_snapshot_recipients where empresa_id=v_empresa),
    'companyEvents',(select count(*) from public.crm_company_events where empresa_id=v_empresa),
    'companyNotes',(select count(*) from public.crm_company_notes where empresa_id=v_empresa),
    'companyProductEvents',(select count(*) from public.crm_company_product_events where empresa_id=v_empresa),
    'companyProductContacts',(select count(*) from public.crm_company_product_contacts where empresa_id=v_empresa)
  ) into v_before;
  v_before_hash:=encode(extensions.digest(v_before::text,'sha256'),'hex');

  delete from public.eva_finance_approval_requests where empresa_id=v_empresa;
  delete from public.eva_finance_wallet_entries where empresa_id=v_empresa;
  delete from public.eva_finance_payout_approvals where empresa_id=v_empresa;
  delete from public.eva_finance_payouts where empresa_id=v_empresa;
  delete from public.eva_finance_commissions where empresa_id=v_empresa;
  delete from private.eva_sales_commission_adjustments where empresa_id=v_empresa;
  delete from private.eva_sales_commission_settlements
   where entitlement_id in (select id from private.eva_sales_commission_entitlements where empresa_id=v_empresa);
  delete from private.eva_sales_commission_entitlements where empresa_id=v_empresa;
  delete from private.eva_sales_period_closings where empresa_id=v_empresa;
  delete from private.eva_franchise_share_adjustments where empresa_id=v_empresa;
  delete from private.eva_franchise_monthly_closings where empresa_id=v_empresa;
  delete from private.eva_franchise_share_entries where empresa_id=v_empresa;
  delete from private.eva_franchise_customer_assignments where empresa_id=v_empresa;
  delete from private.eva_finance_management_entries where empresa_id=v_empresa;
  delete from public.eva_finance_receivables where empresa_id=v_empresa;
  delete from public.eva_finance_payments where empresa_id=v_empresa;
  delete from public.eva_finance_payables where empresa_id=v_empresa;
  delete from public.eva_finance_sales_allocations where empresa_id=v_empresa;
  delete from public.eva_finance_contract_items
   where contract_id in (select id from public.eva_finance_contracts where empresa_id=v_empresa);
  delete from private.eva_legal_tenders
   where contract_id in (select id from public.eva_finance_contracts where empresa_id=v_empresa);
  delete from public.eva_finance_installments where empresa_id=v_empresa;
  delete from public.eva_finance_contracts where empresa_id=v_empresa;
  delete from public.eva_finance_customers where empresa_id=v_empresa;
  delete from public.crm_lead_audit_events where empresa_id=v_empresa;
  delete from public.crm_lead_identities where empresa_id=v_empresa;
  delete from public.crm_lead_tag_links where empresa_id=v_empresa;
  delete from public.lead_tasks where lead_id in (select id from public.crm_leads where empresa_id=v_empresa);
  delete from public.crm_lead_import_rows where lead_id in (select id from public.crm_leads where empresa_id=v_empresa);
  delete from private.eva_lead_commercial_assignments where empresa_id=v_empresa;

  -- Finalized campaign snapshots are immutable in normal operation. This nested
  -- PL/pgSQL block is a subtransaction: if its scoped purge fails, its ALTER TABLE
  -- is rolled back before the error escapes, restoring the trigger's prior state.
  if exists (
    select 1
      from pg_trigger trigger
      join pg_class relation on relation.oid=trigger.tgrelid
      join pg_namespace schema on schema.oid=relation.relnamespace
     where schema.nspname='public'
       and relation.relname='crm_campaign_snapshot_recipients'
       and trigger.tgname='crm_guard_campaign_snapshot_recipient'
       and not trigger.tgisinternal
  ) then
    begin
      execute 'alter table only public.crm_campaign_snapshot_recipients disable trigger crm_guard_campaign_snapshot_recipient';
      execute 'delete from public.crm_campaign_snapshot_recipients where empresa_id=$1' using v_empresa;
      execute 'alter table only public.crm_campaign_snapshot_recipients enable trigger crm_guard_campaign_snapshot_recipient';
    exception when others then
      raise;
    end;
  else
    delete from public.crm_campaign_snapshot_recipients where empresa_id=v_empresa;
  end if;

  delete from public.crm_leads where empresa_id=v_empresa;
  delete from public.crm_campaign_lead_journey where empresa_id=v_empresa;
  delete from public.crm_company_events where empresa_id=v_empresa;
  delete from public.crm_company_notes where empresa_id=v_empresa;
  delete from public.crm_company_product_events where empresa_id=v_empresa;
  delete from public.crm_company_product_contacts where empresa_id=v_empresa;
  delete from public.eva_finance_audit_events where empresa_id=v_empresa;

  select jsonb_build_object(
    'approvalRequests',(select count(*) from public.eva_finance_approval_requests where empresa_id=v_empresa),
    'walletEntries',(select count(*) from public.eva_finance_wallet_entries where empresa_id=v_empresa),
    'payoutApprovals',(select count(*) from public.eva_finance_payout_approvals where empresa_id=v_empresa),
    'payouts',(select count(*) from public.eva_finance_payouts where empresa_id=v_empresa),
    'legacyCommissions',(select count(*) from public.eva_finance_commissions where empresa_id=v_empresa),
    'salesAdjustments',(select count(*) from private.eva_sales_commission_adjustments where empresa_id=v_empresa),
    'salesSettlements',(select count(*) from private.eva_sales_commission_settlements s join private.eva_sales_commission_entitlements e on e.id=s.entitlement_id where e.empresa_id=v_empresa),
    'salesEntitlements',(select count(*) from private.eva_sales_commission_entitlements where empresa_id=v_empresa),
    'salesClosings',(select count(*) from private.eva_sales_period_closings where empresa_id=v_empresa),
    'franchiseAdjustments',(select count(*) from private.eva_franchise_share_adjustments where empresa_id=v_empresa),
    'franchiseClosings',(select count(*) from private.eva_franchise_monthly_closings where empresa_id=v_empresa),
    'franchiseEntries',(select count(*) from private.eva_franchise_share_entries where empresa_id=v_empresa),
    'franchiseAssignments',(select count(*) from private.eva_franchise_customer_assignments where empresa_id=v_empresa),
    'managementEntries',(select count(*) from private.eva_finance_management_entries where empresa_id=v_empresa),
    'receivables',(select count(*) from public.eva_finance_receivables where empresa_id=v_empresa),
    'payments',(select count(*) from public.eva_finance_payments where empresa_id=v_empresa),
    'payables',(select count(*) from public.eva_finance_payables where empresa_id=v_empresa),
    'salesAllocations',(select count(*) from public.eva_finance_sales_allocations where empresa_id=v_empresa),
    'contractItems',(select count(*) from public.eva_finance_contract_items i join public.eva_finance_contracts c on c.id=i.contract_id where c.empresa_id=v_empresa),
    'legalTenders',(select count(*) from private.eva_legal_tenders t join public.eva_finance_contracts c on c.id=t.contract_id where c.empresa_id=v_empresa),
    'installments',(select count(*) from public.eva_finance_installments where empresa_id=v_empresa),
    'contracts',(select count(*) from public.eva_finance_contracts where empresa_id=v_empresa),
    'customers',(select count(*) from public.eva_finance_customers where empresa_id=v_empresa),
    'leadAudits',(select count(*) from public.crm_lead_audit_events where empresa_id=v_empresa),
    'leadIdentities',(select count(*) from public.crm_lead_identities where empresa_id=v_empresa),
    'leadTags',(select count(*) from public.crm_lead_tag_links where empresa_id=v_empresa),
    'leadTasks',(select count(*) from public.lead_tasks t join public.crm_leads l on l.id=t.lead_id where l.empresa_id=v_empresa),
    'leadImportRows',(select count(*) from public.crm_lead_import_rows r join public.crm_leads l on l.id=r.lead_id where l.empresa_id=v_empresa),
    'leadAssignments',(select count(*) from private.eva_lead_commercial_assignments where empresa_id=v_empresa),
    'leads',(select count(*) from public.crm_leads where empresa_id=v_empresa),
    'campaignJourney',(select count(*) from public.crm_campaign_lead_journey where empresa_id=v_empresa),
    'campaignSnapshotRecipients',(select count(*) from public.crm_campaign_snapshot_recipients where empresa_id=v_empresa),
    'companyEvents',(select count(*) from public.crm_company_events where empresa_id=v_empresa),
    'companyNotes',(select count(*) from public.crm_company_notes where empresa_id=v_empresa),
    'companyProductEvents',(select count(*) from public.crm_company_product_events where empresa_id=v_empresa),
    'companyProductContacts',(select count(*) from public.crm_company_product_contacts where empresa_id=v_empresa)
  ) into v_after;
  v_after_hash:=encode(extensions.digest(v_after::text,'sha256'),'hex');

  if exists(select 1 from jsonb_each_text(v_after) as item(key,value) where item.value::bigint<>0) then
    raise exception 'MobiMedical purge final validation failed: %',v_after using errcode='22023';
  end if;

  select jsonb_build_object(
    'empresaRows',(select count(*) from public.crm_empresas where id=v_empresa),
    'memberships',(select count(*) from public.crm_empresa_members where empresa_id=v_empresa),
    'profilesForMembers',(select count(*) from public.profiles p join public.crm_empresa_members m on m.user_id=p.id where m.empresa_id=v_empresa),
    'capabilityOverrides',(select count(*) from private.eva_user_capability_overrides where empresa_id=v_empresa)
  ) into v_protected_after;
  if v_protected_before is distinct from v_protected_after then
    raise exception 'MobiMedical purge touched protected identity or capability state' using errcode='22023';
  end if;

  insert into public.eva_finance_audit_events(
    empresa_id,actor_user_id,event_type,entity_type,entity_id,reason,after_data
  ) values (
    v_empresa,null,'mobimedical.legacy_purged','empresa',v_empresa,
    'Forward-only locked operational and financial purge',
    jsonb_build_object(
      'migration','20260809193000_eva_finance_v11_unified_core',
      'scope','operational_financial_only',
      'beforeCounts',v_before,'afterCounts',v_after,
      'beforeSha256',v_before_hash,'afterSha256',v_after_hash,
      'protectedBefore',v_protected_before,'protectedAfter',v_protected_after,
      'validated',true
    )
  );
  end if;
end;
$eva_mobi_purge$;

revoke all on function public.eva_hr_publish_remuneration_rule(uuid,text,text,integer,smallint,date,jsonb) from public,anon;
revoke all on function public.eva_assign_lead_commercial_context(uuid,uuid,uuid,uuid,uuid,text) from public,anon;
revoke all on function public.eva_finance_submit_internal_receipt(uuid,uuid,bigint,timestamptz,text,text,text) from public,anon;
revoke all on function public.eva_finance_submit_expense(uuid,uuid,text,text,date,date,bigint,text,uuid,uuid,text,text,text) from public,anon;
revoke all on function public.eva_finance_review_financial_approval(uuid,text,text) from public,anon;
revoke all on function public.eva_franchise_submit_month_close(uuid,uuid,date,text) from public,anon;
revoke all on function public.eva_finance_confirm_internal_payment(uuid,uuid,text,bigint,timestamptz,text) from public,anon;
revoke all on function public.eva_finance_reverse_internal_payment(uuid,text) from public,anon;
revoke all on function public.eva_finance_can_operate_asaas(uuid) from public,anon;
revoke all on function public.eva_finance_activate_asaas_receivables(uuid,timestamptz) from public,anon;

grant select on public.eva_finance_approval_requests to authenticated;
grant execute on function public.eva_hr_publish_remuneration_rule(uuid,text,text,integer,smallint,date,jsonb) to authenticated;
grant execute on function public.eva_assign_lead_commercial_context(uuid,uuid,uuid,uuid,uuid,text) to authenticated;
grant execute on function public.eva_finance_submit_internal_receipt(uuid,uuid,bigint,timestamptz,text,text,text) to authenticated;
grant execute on function public.eva_finance_submit_expense(uuid,uuid,text,text,date,date,bigint,text,uuid,uuid,text,text,text) to authenticated;
grant execute on function public.eva_finance_review_financial_approval(uuid,text,text) to authenticated;
grant execute on function public.eva_franchise_submit_month_close(uuid,uuid,date,text) to authenticated;
grant execute on function public.eva_finance_confirm_internal_payment(uuid,uuid,text,bigint,timestamptz,text) to authenticated;
grant execute on function public.eva_finance_reverse_internal_payment(uuid,text) to authenticated;
grant execute on function public.eva_finance_can_operate_asaas(uuid) to authenticated;

revoke all on function private.eva_capture_contract_commercial_snapshot() from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_ensure_pj_entitlement_for_payment(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_apply_internal_receipt(uuid,uuid,text,bigint,timestamptz,text) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_apply_expense_approval(public.eva_finance_approval_requests) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_apply_franchise_close_approval(public.eva_finance_approval_requests) from public,anon,authenticated,service_role;
