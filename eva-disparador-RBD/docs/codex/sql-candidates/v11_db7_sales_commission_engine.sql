-- EVA V11 DB7 — SELLER COMMISSION ENGINE
-- Deterministic rule:
-- 1) production metric = new_paid_mrr: monthly recurring contract amount whose first available, non-reversed receivable falls in the period;
-- 2) seller of record = active seller sales allocation when present, otherwise contract.seller_user_id;
-- 3) first R$10k (or plan threshold) is non-commissionable; contracts are ordered by first confirmed receivable and only the portion crossing the threshold becomes excess;
-- 4) final monthly multiplier applies to every excess portion: 100% at threshold, +5pp per R$5k by plan fields, capped by an explicit plan max;
-- 5) each contract entitlement vests across exactly its first three confirmed receivables.

alter table private.eva_sales_compensation_plans
  add column if not exists production_metric text not null default 'new_paid_mrr',
  add column if not exists max_multiplier_bps integer;

do $$ begin
  if not exists(select 1 from pg_constraint where conname='eva_sales_compensation_plans_max_multiplier_check') then
    alter table private.eva_sales_compensation_plans add constraint eva_sales_compensation_plans_max_multiplier_check
      check(max_multiplier_bps is null or max_multiplier_bps between 10000 and 30000);
  end if;
end $$;

alter table private.eva_sales_commission_entitlements
  add column if not exists contract_id uuid references public.eva_finance_contracts(id),
  add column if not exists source_first_payment_id uuid references public.eva_finance_payments(id),
  add column if not exists first_payment_at timestamptz,
  add column if not exists contract_production_cents bigint,
  add column if not exists contract_excess_cents bigint,
  add column if not exists production_sequence integer;

create unique index if not exists eva_sales_entitlement_contract_plan_period_uq
  on private.eva_sales_commission_entitlements(empresa_id,seller_user_id,period_month,plan_id,contract_id)
  where contract_id is not null;

alter table private.eva_sales_commission_settlements
  add column if not exists reversed_at timestamptz,
  add column if not exists reversal_reason text;

create table if not exists private.eva_sales_period_closings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  seller_user_id uuid not null references auth.users(id),
  period_month date not null,
  plan_id uuid not null references private.eva_sales_compensation_plans(id),
  plan_version integer not null,
  production_metric text not null,
  total_production_cents bigint not null,
  threshold_cents bigint not null,
  excess_cents bigint not null,
  multiplier_bps integer not null,
  total_entitlement_cents bigint not null,
  status text not null default 'closed' check(status in ('preview','closed','reopened','adjusted')),
  closed_by uuid references auth.users(id),
  closed_at timestamptz not null default now(),
  snapshot jsonb not null default '{}'::jsonb,
  unique(empresa_id,seller_user_id,period_month,plan_id)
);

create table if not exists private.eva_sales_commission_adjustments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  seller_user_id uuid not null references auth.users(id),
  entitlement_id uuid not null references private.eva_sales_commission_entitlements(id),
  settlement_id uuid references private.eva_sales_commission_settlements(id),
  amount_cents bigint not null,
  adjustment_type text not null check(adjustment_type in ('payment_reversal','manual_correction')),
  reason text not null,
  status text not null default 'open' check(status in ('open','applied','cancelled')),
  created_at timestamptz not null default now(),
  unique(settlement_id,adjustment_type)
);

create or replace function private.eva_sales_seller_of_record(p_contract_id uuid)
returns uuid
language sql
security definer
set search_path=pg_catalog,public,private
as $$
  select coalesce(
    (
      select a.beneficiary_user_id
      from public.eva_finance_sales_allocations a
      where a.contract_id=p_contract_id and a.active and a.beneficiary_role='seller'
      order by a.created_at asc,a.id asc limit 1
    ),
    (select c.seller_user_id from public.eva_finance_contracts c where c.id=p_contract_id)
  );
$$;

create or replace function private.eva_sales_first_available_receivable(p_contract_id uuid)
returns table(payment_id uuid,first_payment_at timestamptz)
language sql
security definer
set search_path=pg_catalog,public
as $$
  select r.payment_id,coalesce(r.available_at,p.paid_at,r.created_at)
  from public.eva_finance_receivables r
  join public.eva_finance_payments p on p.id=r.payment_id
  where r.source_contract_id=p_contract_id and r.status='available' and r.reversed_at is null
  order by coalesce(r.available_at,p.paid_at,r.created_at),r.id
  limit 1;
$$;

create or replace function private.eva_sales_period_contracts(
  p_empresa_id uuid,p_seller_user_id uuid,p_period_month date
) returns table(
  contract_id uuid,
  first_payment_id uuid,
  first_payment_at timestamptz,
  production_cents bigint,
  production_sequence integer,
  cumulative_before_cents bigint,
  cumulative_after_cents bigint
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
    and date_trunc('month',f.first_payment_at)::date=p_period_month
    and c.cancelled_at is null
), ranked as (
  select *,row_number() over(order by first_payment_at,contract_id)::integer production_sequence,
         coalesce(sum(production_cents) over(order by first_payment_at,contract_id rows between unbounded preceding and 1 preceding),0)::bigint cumulative_before_cents,
         sum(production_cents) over(order by first_payment_at,contract_id rows between unbounded preceding and current row)::bigint cumulative_after_cents
  from candidates
)
select contract_id,first_payment_id,first_payment_at,production_cents,production_sequence,cumulative_before_cents,cumulative_after_cents
from ranked order by production_sequence;
$$;

create or replace function public.eva_sales_preview_seller_period(
  p_empresa_id uuid,p_seller_user_id uuid,p_period_month date,p_plan_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_plan private.eva_sales_compensation_plans;
  v_total bigint:=0; v_excess bigint:=0; v_multiplier integer:=0; v_total_entitlement bigint:=0;
  v_contracts jsonb:='[]'::jsonb; v_row record; v_contract_excess bigint; v_contract_entitlement bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if date_trunc('month',p_period_month)::date<>p_period_month then raise exception 'Periodo deve ser primeiro dia do mes' using errcode='22023'; end if;
  if v_user<>p_seller_user_id
     and not private.eva_has_capability(p_empresa_id,v_user,'finance.management.read')
     and not private.eva_has_capability(p_empresa_id,v_user,'goals.manage') then
    raise exception 'Sem acesso ao preview de comissao' using errcode='42501';
  end if;
  if p_plan_id is not null then
    select * into v_plan from private.eva_sales_compensation_plans where id=p_plan_id and empresa_id=p_empresa_id;
  else
    select p.* into v_plan
    from private.eva_sales_seller_profiles s
    join private.eva_sales_compensation_plans p on p.id=s.compensation_plan_id
    where s.empresa_id=p_empresa_id and s.seller_user_id=p_seller_user_id and s.active
      and p.status='active' and p.active_from<=p_period_month and (p.active_until is null or p.active_until>=p_period_month)
    order by p.version desc limit 1;
  end if;
  if not found then raise exception 'Plano de compensacao ativo inexistente' using errcode='22023'; end if;
  if v_plan.production_metric<>'new_paid_mrr' then raise exception 'Metrica de producao ainda nao suportada por esta engine' using errcode='0A000'; end if;
  if v_plan.max_multiplier_bps is null then raise exception 'Plano sem teto de multiplicador; publique um teto antes de calcular' using errcode='22023'; end if;

  select coalesce(sum(production_cents),0) into v_total
  from private.eva_sales_period_contracts(p_empresa_id,p_seller_user_id,p_period_month);
  v_excess:=greatest(v_total-v_plan.threshold_cents,0);
  if v_excess>0 then
    v_multiplier:=least(
      10000 + floor(greatest(v_total-v_plan.threshold_cents,0)::numeric/v_plan.tier_step_cents)::integer * v_plan.tier_step_multiplier_bps,
      v_plan.max_multiplier_bps
    );
  end if;

  for v_row in select * from private.eva_sales_period_contracts(p_empresa_id,p_seller_user_id,p_period_month) loop
    v_contract_excess:=greatest(v_row.cumulative_after_cents-v_plan.threshold_cents,0)-greatest(v_row.cumulative_before_cents-v_plan.threshold_cents,0);
    v_contract_entitlement:=case when v_contract_excess>0 then round(v_contract_excess*v_multiplier/10000.0)::bigint else 0 end;
    v_total_entitlement:=v_total_entitlement+v_contract_entitlement;
    v_contracts:=v_contracts||jsonb_build_array(jsonb_build_object(
      'contractId',v_row.contract_id,'firstPaymentId',v_row.first_payment_id,'firstPaymentAt',v_row.first_payment_at,
      'productionCents',v_row.production_cents,'sequence',v_row.production_sequence,
      'cumulativeBeforeCents',v_row.cumulative_before_cents,'cumulativeAfterCents',v_row.cumulative_after_cents,
      'commissionableExcessCents',v_contract_excess,'entitlementCents',v_contract_entitlement
    ));
  end loop;
  return jsonb_build_object(
    'empresaId',p_empresa_id,'sellerUserId',p_seller_user_id,'periodMonth',p_period_month,'planId',v_plan.id,'planVersion',v_plan.version,
    'productionMetric',v_plan.production_metric,'totalProductionCents',v_total,'thresholdCents',v_plan.threshold_cents,
    'excessCents',v_excess,'multiplierBps',v_multiplier,'maxMultiplierBps',v_plan.max_multiplier_bps,
    'totalEntitlementCents',v_total_entitlement,'contracts',v_contracts
  );
end;
$$;

create or replace function private.eva_sales_payment_sequence(p_contract_id uuid,p_payment_id uuid)
returns integer
language sql
security definer
set search_path=pg_catalog,public
as $$
with ranked as (
  select r.payment_id,row_number() over(order by coalesce(r.available_at,p.paid_at,r.created_at),r.id)::integer seq
  from public.eva_finance_receivables r
  join public.eva_finance_payments p on p.id=r.payment_id
  where r.source_contract_id=p_contract_id and r.status='available' and r.reversed_at is null
)
select seq from ranked where payment_id=p_payment_id;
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
  select * into v_e
  from private.eva_sales_commission_entitlements
  where contract_id=v_r.source_contract_id and status in('vesting','earned')
  order by period_month desc,created_at desc limit 1;
  if not found then return jsonb_build_object('accrued',false,'reason','entitlement_not_found'); end if;
  v_seq:=private.eva_sales_payment_sequence(v_e.contract_id,p_payment_id);
  if v_seq is null or v_seq>3 then return jsonb_build_object('accrued',false,'reason','outside_first_three_receivables','sequence',v_seq); end if;
  select * into v_existing from private.eva_sales_commission_settlements where entitlement_id=v_e.id and sequence_number=v_seq;
  if found then return jsonb_build_object('accrued',false,'reason','already_accrued','settlementId',v_existing.id,'sequence',v_seq); end if;
  v_amount:=case when v_seq<3 then floor(v_e.entitlement_cents/3.0)::bigint else v_e.entitlement_cents-2*floor(v_e.entitlement_cents/3.0)::bigint end;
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

create or replace function private.eva_sales_reverse_settlement_for_payment(p_payment_id uuid,p_reason text)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_s private.eva_sales_commission_settlements; v_e private.eva_sales_commission_entitlements; v_r public.eva_finance_receivables; v_unit uuid; v_adjustment uuid;
begin
  select * into v_s from private.eva_sales_commission_settlements where payment_id=p_payment_id and status='earned' order by created_at desc limit 1;
  if not found then return jsonb_build_object('reversed',false,'reason','settlement_not_found'); end if;
  select * into v_e from private.eva_sales_commission_entitlements where id=v_s.entitlement_id;
  select * into v_r from public.eva_finance_receivables where payment_id=p_payment_id;
  update private.eva_sales_commission_settlements set status='reversed',reversed_at=now(),reversal_reason=p_reason where id=v_s.id;
  insert into private.eva_sales_commission_adjustments(empresa_id,seller_user_id,entitlement_id,settlement_id,amount_cents,adjustment_type,reason,status)
  values(v_e.empresa_id,v_e.seller_user_id,v_e.id,v_s.id,-v_s.amount_cents,'payment_reversal',coalesce(p_reason,'Recebimento revertido'),'open')
  on conflict(settlement_id,adjustment_type) do nothing returning id into v_adjustment;
  v_unit:=private.eva_management_business_unit_for_contract(v_e.contract_id);
  insert into private.eva_finance_management_entries(
    empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
    business_unit_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
  ) values(
    v_e.empresa_id,'seller_commission_reversal:'||v_s.id::text,'reversal',coalesce(v_r.reversed_at::date,current_date),
    date_trunc('month',coalesce(v_r.reversed_at::date,current_date))::date,'3.03','credit',v_s.amount_cents,'corporate',
    v_unit,v_e.contract_id,v_e.seller_user_id,'eva_sales_commission_settlement',v_s.id,'verified_by_eva',jsonb_build_object('reason',p_reason)
  ) on conflict(empresa_id,event_key,line_key) do nothing;
  return jsonb_build_object('reversed',true,'settlementId',v_s.id,'adjustmentId',v_adjustment,'amountCents',-v_s.amount_cents);
end;
$$;

create or replace function public.eva_sales_close_seller_period(
  p_empresa_id uuid,p_seller_user_id uuid,p_period_month date,p_plan_id uuid default null,p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid(); v_preview jsonb; v_plan private.eva_sales_compensation_plans; v_close_id uuid; v_item jsonb; v_entitlement_id uuid;
  v_existing private.eva_sales_period_closings; v_payment record;
begin
  if v_user is null or (not private.eva_has_capability(p_empresa_id,v_user,'finance.management.manage') and not private.eva_has_capability(p_empresa_id,v_user,'goals.manage')) then
    raise exception 'Sem permissao para fechamento de comissao' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Motivo obrigatorio' using errcode='22023'; end if;
  select * into v_existing from private.eva_sales_period_closings where empresa_id=p_empresa_id and seller_user_id=p_seller_user_id and period_month=p_period_month and (p_plan_id is null or plan_id=p_plan_id);
  if found and v_existing.status='closed' then return jsonb_build_object('closingId',v_existing.id,'alreadyClosed',true,'totalEntitlementCents',v_existing.total_entitlement_cents); end if;
  v_preview:=public.eva_sales_preview_seller_period(p_empresa_id,p_seller_user_id,p_period_month,p_plan_id);
  select * into v_plan from private.eva_sales_compensation_plans where id=(v_preview->>'planId')::uuid;
  insert into private.eva_sales_period_closings(
    empresa_id,seller_user_id,period_month,plan_id,plan_version,production_metric,total_production_cents,
    threshold_cents,excess_cents,multiplier_bps,total_entitlement_cents,status,closed_by,snapshot
  ) values(
    p_empresa_id,p_seller_user_id,p_period_month,v_plan.id,v_plan.version,v_plan.production_metric,
    (v_preview->>'totalProductionCents')::bigint,v_plan.threshold_cents,(v_preview->>'excessCents')::bigint,
    (v_preview->>'multiplierBps')::integer,(v_preview->>'totalEntitlementCents')::bigint,'closed',v_user,v_preview
  ) on conflict(empresa_id,seller_user_id,period_month,plan_id) do update
    set snapshot=excluded.snapshot,closed_at=now(),closed_by=excluded.closed_by,status='closed'
  returning id into v_close_id;

  for v_item in select value from jsonb_array_elements(v_preview->'contracts') loop
    if (v_item->>'entitlementCents')::bigint<=0 then continue; end if;
    insert into private.eva_sales_commission_entitlements(
      empresa_id,seller_user_id,period_month,plan_id,plan_version,production_cents,excess_cents,multiplier_bps,
      entitlement_cents,settlement_receivable_count,status,snapshot,contract_id,source_first_payment_id,first_payment_at,
      contract_production_cents,contract_excess_cents,production_sequence
    ) values(
      p_empresa_id,p_seller_user_id,p_period_month,v_plan.id,v_plan.version,(v_preview->>'totalProductionCents')::bigint,
      (v_preview->>'excessCents')::bigint,(v_preview->>'multiplierBps')::integer,(v_item->>'entitlementCents')::bigint,
      3,'vesting',v_item,(v_item->>'contractId')::uuid,(v_item->>'firstPaymentId')::uuid,(v_item->>'firstPaymentAt')::timestamptz,
      (v_item->>'productionCents')::bigint,(v_item->>'commissionableExcessCents')::bigint,(v_item->>'sequence')::integer
    ) on conflict(empresa_id,seller_user_id,period_month,plan_id,contract_id) where contract_id is not null do update
      set snapshot=excluded.snapshot
    returning id into v_entitlement_id;
    for v_payment in
      select r.payment_id from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id
      where r.source_contract_id=(v_item->>'contractId')::uuid and r.status='available' and r.reversed_at is null
      order by coalesce(r.available_at,p.paid_at,r.created_at),r.id limit 3
    loop perform private.eva_sales_accrue_settlement_for_payment(v_payment.payment_id); end loop;
  end loop;
  return jsonb_build_object('closingId',v_close_id,'alreadyClosed',false,'preview',v_preview);
end;
$$;

create or replace function private.eva_sales_receivable_commission_trigger()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin
  if new.status='available' and new.reversed_at is null then
    perform private.eva_sales_accrue_settlement_for_payment(new.payment_id);
  elsif new.reversed_at is not null then
    perform private.eva_sales_reverse_settlement_for_payment(new.payment_id,new.reversal_reason);
  end if;
  return new;
end;
$$;

drop trigger if exists trg_eva_sales_receivable_commission on public.eva_finance_receivables;
create trigger trg_eva_sales_receivable_commission
after insert or update of status,reversed_at,reversal_reason on public.eva_finance_receivables
for each row execute function private.eva_sales_receivable_commission_trigger();

revoke all on function public.eva_sales_preview_seller_period(uuid,uuid,date,uuid) from public,anon,authenticated;
revoke all on function public.eva_sales_close_seller_period(uuid,uuid,date,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_sales_preview_seller_period(uuid,uuid,date,uuid) to authenticated;
grant execute on function public.eva_sales_close_seller_period(uuid,uuid,date,uuid,text) to authenticated;

-- V11 SECURITY: DB7 private helpers are internal-only.
revoke all on function private.eva_sales_seller_of_record(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_first_available_receivable(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_period_contracts(uuid,uuid,date) from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_payment_sequence(uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_accrue_settlement_for_payment(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_reverse_settlement_for_payment(uuid,text) from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_receivable_commission_trigger() from public,anon,authenticated,service_role;
