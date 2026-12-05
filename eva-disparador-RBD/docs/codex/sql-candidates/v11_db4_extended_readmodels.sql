-- CANDIDATE ONLY. Sol DB lane must reconcile before migration materialization.
-- Extends DB4 with the remaining high-value management read models so UI lanes do not design SQL ad hoc.

create or replace function public.eva_team_management_summary(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_units jsonb;
  v_people jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_has_capability(p_empresa_id,v_user,'org.read')
     and not private.eva_has_capability(p_empresa_id,v_user,'executive.read') then
    raise exception 'Sem acesso a estrutura organizacional' using errcode='42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',u.id,'code',u.code,'name',u.name,'unitType',u.unit_type,
    'parentUnitId',u.parent_unit_id,'active',u.active
  ) order by u.name),'[]'::jsonb)
  into v_units
  from private.eva_org_units u
  where u.empresa_id=p_empresa_id and u.active;

  select coalesce(jsonb_agg(jsonb_build_object(
    'positionId',p.id,'userId',p.user_id,'name',coalesce(pr.name,pr.email,p.user_id::text),
    'email',pr.email,'positionKey',p.position_key,'title',p.title,'unitId',p.unit_id,
    'reportsToPositionId',p.reports_to_position_id,'primary',p.is_primary,'active',p.active
  ) order by p.is_primary desc, p.title, coalesce(pr.name,pr.email,p.user_id::text)),'[]'::jsonb)
  into v_people
  from private.eva_org_positions p
  left join public.profiles pr on pr.id=p.user_id
  where p.empresa_id=p_empresa_id and p.active
    and p.active_from <= current_date and (p.active_until is null or p.active_until >= current_date);

  return jsonb_build_object('units',v_units,'people',v_people);
end;
$$;

create or replace function public.eva_person_360(p_empresa_id uuid,p_target_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_profile public.profiles;
  v_positions jsonb;
  v_employment jsonb;
  v_quota jsonb;
  v_sales jsonb;
  v_compensation jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if v_user <> p_target_user_id
     and not private.eva_has_capability(p_empresa_id,v_user,'org.read')
     and not private.eva_has_capability(p_empresa_id,v_user,'hr.read') then
    raise exception 'Sem acesso a pessoa' using errcode='42501';
  end if;

  select * into v_profile from public.profiles where id=p_target_user_id;
  if not found then raise exception 'Pessoa inexistente' using errcode='22023'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id',p.id,'positionKey',p.position_key,'title',p.title,'unitId',p.unit_id,
    'unitName',u.name,'reportsToPositionId',p.reports_to_position_id,'primary',p.is_primary
  ) order by p.is_primary desc,p.title),'[]'::jsonb)
  into v_positions
  from private.eva_org_positions p
  join private.eva_org_units u on u.id=p.unit_id
  where p.empresa_id=p_empresa_id and p.user_id=p_target_user_id and p.active;

  select jsonb_build_object(
    'employmentType',e.employment_type,'jobTitle',e.job_title,'managerUserId',e.manager_user_id,
    'businessUnitId',e.business_unit_id,'admittedAt',e.admitted_at,'endedAt',e.ended_at,'status',e.status
  ) into v_employment
  from private.eva_hr_employee_records e
  where e.empresa_id=p_empresa_id and e.user_id=p_target_user_id;

  select jsonb_build_object(
    'targetCents',coalesce(sum(q.target_cents*q.ramp_percent/100.0)::bigint,0),
    'periodMonth',date_trunc('month',current_date)::date
  ) into v_quota
  from private.eva_sales_quotas q
  where q.empresa_id=p_empresa_id and q.owner_type='seller' and q.owner_id=p_target_user_id
    and q.period_month=date_trunc('month',current_date)::date;

  select jsonb_build_object(
    'openLeads',count(*) filter(where l.lifecycle_status='active'),
    'pipelineValue',coalesce(sum(l.value) filter(where l.lifecycle_status='active'),0)
  ) into v_sales
  from public.crm_leads l
  where l.empresa_id=p_empresa_id and l.assigned_seller_id=p_target_user_id;

  select jsonb_build_object(
    'entitlementCents',coalesce(sum(e.entitlement_cents),0),
    'productionCents',coalesce(sum(e.production_cents),0)
  ) into v_compensation
  from private.eva_sales_commission_entitlements e
  where e.empresa_id=p_empresa_id and e.seller_user_id=p_target_user_id
    and e.period_month=date_trunc('month',current_date)::date;

  return jsonb_build_object(
    'identity',jsonb_build_object('userId',v_profile.id,'name',v_profile.name,'email',v_profile.email,'active',v_profile.active),
    'positions',v_positions,
    'employment',coalesce(v_employment,'{}'::jsonb),
    'quota',coalesce(v_quota,'{}'::jsonb),
    'sales',coalesce(v_sales,'{}'::jsonb),
    'compensation',coalesce(v_compensation,'{}'::jsonb)
  );
end;
$$;

create or replace function public.eva_unit_360(p_empresa_id uuid,p_business_unit_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_unit private.eva_business_units;
  v_team jsonb;
  v_customers jsonb;
  v_share jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'finance.units.read')
     and not private.eva_has_capability(p_empresa_id,v_user,'franchise.own.read') then
    raise exception 'Sem acesso a unidade' using errcode='42501';
  end if;
  select * into v_unit from private.eva_business_units where id=p_business_unit_id and empresa_id=p_empresa_id and active;
  if not found then raise exception 'Unidade inexistente' using errcode='22023'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'userId',m.seller_user_id,'name',coalesce(pr.name,pr.email,m.seller_user_id::text),'active',m.active
  ) order by coalesce(pr.name,pr.email,m.seller_user_id::text)),'[]'::jsonb)
  into v_team
  from public.commercial_team_members m
  left join public.profiles pr on pr.id=m.seller_user_id
  where v_unit.source_commercial_team_id is not null and m.team_id=v_unit.source_commercial_team_id and m.active;

  select jsonb_build_object(
    'total',count(*),
    'activeContracts',count(*) filter(where c.status='active'),
    'grossContractedCents',coalesce(sum(c.gross_amount_cents),0)
  ) into v_customers
  from private.eva_franchise_customer_assignments a
  left join public.eva_finance_contracts c on c.id=a.contract_id
  where a.empresa_id=p_empresa_id and a.business_unit_id=p_business_unit_id and a.active;

  select jsonb_build_object(
    'accruedCents',coalesce(sum(s.share_cents),0),
    'paidCents',coalesce(sum(s.share_cents) filter(where s.status='paid'),0)
  ) into v_share
  from private.eva_franchise_share_entries s
  where s.empresa_id=p_empresa_id and s.business_unit_id=p_business_unit_id;

  return jsonb_build_object(
    'unit',jsonb_build_object(
      'id',v_unit.id,'code',v_unit.code,'name',v_unit.name,'unitType',v_unit.unit_type,
      'consolidationMode',v_unit.consolidation_mode,'ownershipPercent',v_unit.ownership_percent,
      'externalShareBps',v_unit.external_share_bps,'supervisorUserId',v_unit.supervisor_user_id,
      'franchiseOwnerUserId',v_unit.franchise_owner_user_id
    ),
    'team',v_team,'customers',coalesce(v_customers,'{}'::jsonb),'share',coalesce(v_share,'{}'::jsonb)
  );
end;
$$;

create or replace function public.eva_hr_summary(p_empresa_id uuid,p_period_month date default date_trunc('month',current_date)::date)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_headcount integer; v_salary bigint; v_variable bigint; v_pending integer;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'hr.read') then
    raise exception 'Sem acesso RH' using errcode='42501';
  end if;
  select count(*)::int into v_headcount from private.eva_hr_employee_records e where e.empresa_id=p_empresa_id and e.status='active';
  select coalesce(sum(s.salary_cents),0) into v_salary
  from private.eva_hr_salary_versions s
  where s.empresa_id=p_empresa_id and s.active_from <= (p_period_month + interval '1 month - 1 day')::date
    and (s.active_until is null or s.active_until >= p_period_month);
  select coalesce(sum(i.amount_cents),0),count(*) filter(where i.status='pending')::int into v_variable,v_pending
  from private.eva_hr_payroll_cycles c join private.eva_hr_payroll_items i on i.cycle_id=c.id
  where c.empresa_id=p_empresa_id and c.period_month=p_period_month;
  return jsonb_build_object('periodMonth',p_period_month,'headcount',v_headcount,'salaryBaseCents',v_salary,'payrollItemsCents',v_variable,'pendingPayrollItems',v_pending);
end;
$$;

create or replace function public.eva_goals_summary(p_empresa_id uuid,p_period_month date default date_trunc('month',current_date)::date)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'goals.read') then raise exception 'Sem acesso metas' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'ownerType',q.owner_type,'ownerId',q.owner_id,'metricKey',q.metric_key,'targetCents',q.target_cents,
    'rampPercent',q.ramp_percent,'effectiveTargetCents',round(q.target_cents*q.ramp_percent/100.0)::bigint
  ) order by q.owner_type,q.owner_id,q.metric_key),'[]'::jsonb)
  into v_rows from private.eva_sales_quotas q where q.empresa_id=p_empresa_id and q.period_month=p_period_month;
  return jsonb_build_object('periodMonth',p_period_month,'assignments',v_rows);
end;
$$;

create or replace function public.eva_supervisor_commercial_summary(p_empresa_id uuid,p_period_month date default date_trunc('month',current_date)::date)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_team public.commercial_teams; v_sellers jsonb; v_target bigint; v_actual bigint;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'sales.workspace.read') then raise exception 'Sem acesso supervisor' using errcode='42501'; end if;
  select * into v_team from public.commercial_teams t where t.empresa_id=p_empresa_id and t.supervisor_user_id=v_user and t.active order by t.created_at limit 1;
  if not found then raise exception 'Supervisor sem equipe ativa' using errcode='22023'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'userId',m.seller_user_id,'name',coalesce(pr.name,pr.email,m.seller_user_id::text),
    'openLeads',(select count(*) from public.crm_leads l where l.empresa_id=p_empresa_id and l.assigned_seller_id=m.seller_user_id and l.lifecycle_status='active'),
    'productionCents',(select coalesce(sum(e.production_cents),0) from private.eva_sales_commission_entitlements e where e.empresa_id=p_empresa_id and e.seller_user_id=m.seller_user_id and e.period_month=p_period_month)
  ) order by coalesce(pr.name,pr.email,m.seller_user_id::text)),'[]'::jsonb)
  into v_sellers from public.commercial_team_members m left join public.profiles pr on pr.id=m.seller_user_id where m.team_id=v_team.id and m.active;
  select coalesce(sum(q.target_cents*q.ramp_percent/100.0)::bigint,0) into v_target from private.eva_sales_quotas q join public.commercial_team_members m on m.seller_user_id=q.owner_id and m.team_id=v_team.id and m.active where q.empresa_id=p_empresa_id and q.period_month=p_period_month and q.owner_type='seller';
  select coalesce(sum(e.production_cents),0) into v_actual from private.eva_sales_commission_entitlements e join public.commercial_team_members m on m.seller_user_id=e.seller_user_id and m.team_id=v_team.id and m.active where e.empresa_id=p_empresa_id and e.period_month=p_period_month;
  return jsonb_build_object('team',jsonb_build_object('id',v_team.id,'name',v_team.name),'periodMonth',p_period_month,'targetCents',v_target,'actualCents',v_actual,'attainmentPercent',case when v_target>0 then round(v_actual*100.0/v_target,2) else 0 end,'sellers',v_sellers);
end;
$$;

create or replace function public.eva_finance_command_center(p_empresa_id uuid,p_period_start date,p_period_end date)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_dre jsonb; v_payables bigint; v_overdue_payables bigint; v_receivables bigint; v_overdue_receivables bigint; v_debt bigint; v_units jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.management.read') then raise exception 'Sem acesso financeiro' using errcode='42501'; end if;
  v_dre := public.eva_management_dre(p_empresa_id,p_period_start,p_period_end,null);
  select coalesce(sum(amount_cents) filter(where status='pending'),0),coalesce(sum(amount_cents) filter(where status='pending' and due_date<current_date),0) into v_payables,v_overdue_payables from public.eva_finance_payables where empresa_id=p_empresa_id;
  select coalesce(sum(net_amount_cents) filter(where status='available'),0),0 into v_receivables,v_overdue_receivables from public.eva_finance_receivables where empresa_id=p_empresa_id;
  select coalesce(sum(d.principal_cents - coalesce((select sum(i.principal_due_cents) from private.eva_finance_debt_installments i where i.debt_id=d.id and i.status='paid'),0)),0) into v_debt from private.eva_finance_debts d where d.empresa_id=p_empresa_id and d.status='active';
  select coalesce(jsonb_agg(jsonb_build_object('id',u.id,'name',u.name,'type',u.unit_type,'consolidationMode',u.consolidation_mode) order by u.name),'[]'::jsonb) into v_units from private.eva_business_units u where u.empresa_id=p_empresa_id and u.active;
  return jsonb_build_object('dre',v_dre,'payablesPendingCents',v_payables,'payablesOverdueCents',v_overdue_payables,'receivablesAvailableCents',v_receivables,'receivablesOverdueCents',v_overdue_receivables,'debtBalanceCents',v_debt,'units',v_units);
end;
$$;

create or replace function public.eva_debt_summary(p_empresa_id uuid,p_business_unit_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_rows jsonb; v_total bigint;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.debt.read') then raise exception 'Sem acesso dividas' using errcode='42501'; end if;
  select coalesce(sum(d.principal_cents - coalesce((select sum(i.principal_due_cents) from private.eva_finance_debt_installments i where i.debt_id=d.id and i.status='paid'),0)),0),
         coalesce(jsonb_agg(jsonb_build_object('id',d.id,'lender',d.lender_name,'type',d.debt_type,'principalCents',d.principal_cents,'maturityDate',d.maturity_date,'status',d.status,'businessUnitId',d.business_unit_id) order by d.maturity_date nulls last),'[]'::jsonb)
  into v_total,v_rows
  from private.eva_finance_debts d where d.empresa_id=p_empresa_id and d.status='active' and (p_business_unit_id is null or d.business_unit_id=p_business_unit_id);
  return jsonb_build_object('balanceCents',v_total,'debts',v_rows);
end;
$$;

create or replace function public.eva_cash_forecast(p_empresa_id uuid,p_days integer default 30,p_business_unit_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_in bigint; v_out bigint; v_debt_out bigint;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.cash.read') then raise exception 'Sem acesso fluxo de caixa' using errcode='42501'; end if;
  if p_days not between 1 and 365 then raise exception 'Horizonte invalido' using errcode='22023'; end if;
  select coalesce(sum(r.net_amount_cents),0) into v_in
  from public.eva_finance_receivables r
  left join public.eva_finance_contracts c on c.id=r.source_contract_id
  where r.empresa_id=p_empresa_id and r.status='available' and (p_business_unit_id is null or exists(select 1 from private.eva_franchise_customer_assignments a where a.contract_id=c.id and a.business_unit_id=p_business_unit_id and a.active));
  select coalesce(sum(p.amount_cents),0) into v_out from public.eva_finance_payables p where p.empresa_id=p_empresa_id and p.status='pending' and p.due_date between current_date and current_date+p_days and (p_business_unit_id is null or p.business_unit_id=p_business_unit_id);
  select coalesce(sum(i.principal_due_cents+i.interest_due_cents+i.fees_due_cents),0) into v_debt_out from private.eva_finance_debt_installments i join private.eva_finance_debts d on d.id=i.debt_id where d.empresa_id=p_empresa_id and i.status='pending' and i.due_date between current_date and current_date+p_days and (p_business_unit_id is null or d.business_unit_id=p_business_unit_id);
  return jsonb_build_object('days',p_days,'expectedInflowCents',v_in,'expectedPayablesCents',v_out,'expectedDebtServiceCents',v_debt_out,'netForecastCents',v_in-v_out-v_debt_out);
end;
$$;

create or replace function public.eva_budget_vs_actual(p_empresa_id uuid,p_period_month date,p_business_unit_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_budget bigint; v_actual bigint;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.budget.read') then raise exception 'Sem acesso orcamento' using errcode='42501'; end if;
  select coalesce(sum(l.amount_cents),0) into v_budget from private.eva_unit_budgets b join private.eva_unit_budget_lines l on l.budget_id=b.id where b.empresa_id=p_empresa_id and b.period_month=p_period_month and b.scenario='budget' and (p_business_unit_id is null or b.business_unit_id=p_business_unit_id);
  select coalesce(sum(e.amount_cents) filter(where e.direction='debit'),0) into v_actual from private.eva_finance_management_entries e where e.empresa_id=p_empresa_id and e.competence_month=p_period_month and (p_business_unit_id is null or e.business_unit_id=p_business_unit_id);
  return jsonb_build_object('periodMonth',p_period_month,'budgetCents',v_budget,'actualCents',v_actual,'varianceCents',v_budget-v_actual,'variancePercent',case when v_budget>0 then round((v_actual-v_budget)*100.0/v_budget,2) else 0 end);
end;
$$;

create or replace function public.eva_tender_summary(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'legal.tenders.read') then raise exception 'Sem acesso licitacoes' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',t.id,'reference',t.reference,'publicEntity',t.public_entity,'object',t.object,'estimatedValueCents',t.estimated_value_cents,
    'status',t.status,'submissionDueAt',t.submission_due_at,'awardAt',t.award_at,'contractId',t.contract_id,
    'directCostsCents',coalesce((select sum(c.amount_cents) from private.eva_tender_costs c where c.tender_id=t.id and c.status='recognized'),0),
    'commissionPoolCents',coalesce((select max(p.pool_cents) from private.eva_tender_commission_pools p where p.tender_id=t.id and p.status in ('approved','vesting','paid')),0)
  ) order by t.submission_due_at nulls last,t.created_at desc),'[]'::jsonb) into v_rows from private.eva_legal_tenders t where t.empresa_id=p_empresa_id;
  return jsonb_build_object('tenders',v_rows);
end;
$$;

create or replace function public.eva_franchise_customers(p_empresa_id uuid,p_business_unit_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_rows jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all')
     and not private.eva_has_capability(p_empresa_id,v_user,'franchise.own.read') then raise exception 'Sem acesso clientes da unidade' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'customerId',a.customer_id,'contractId',a.contract_id,'contractNumber',c.contract_number,'contractStatus',c.status,
    'grossAmountCents',c.gross_amount_cents,'sellerUserId',c.seller_user_id,
    'lastPaymentAt',(select max(p.paid_at) from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id where r.source_contract_id=c.id and r.reversed_at is null),
    'receivedNetCents',(select coalesce(sum(r.net_amount_cents),0) from public.eva_finance_receivables r where r.source_contract_id=c.id and r.status='available' and r.reversed_at is null)
  ) order by c.created_at desc),'[]'::jsonb) into v_rows
  from private.eva_franchise_customer_assignments a join public.eva_finance_contracts c on c.id=a.contract_id
  where a.empresa_id=p_empresa_id and a.business_unit_id=p_business_unit_id and a.active;
  return jsonb_build_object('customers',v_rows);
end;
$$;

create or replace function public.eva_franchise_bi_summary(p_empresa_id uuid,p_business_unit_id uuid,p_period_start date,p_period_end date)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid := auth.uid(); v_finance jsonb; v_customers jsonb; v_forecast jsonb; v_budget jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all')
     and not private.eva_has_capability(p_empresa_id,v_user,'franchise.bi.own.read') then raise exception 'Sem acesso BI da unidade' using errcode='42501'; end if;
  v_finance := public.eva_franchise_finance_summary(p_empresa_id,p_business_unit_id,p_period_start,p_period_end);
  v_customers := public.eva_franchise_customers(p_empresa_id,p_business_unit_id);
  v_forecast := public.eva_cash_forecast(p_empresa_id,30,p_business_unit_id);
  v_budget := public.eva_budget_vs_actual(p_empresa_id,date_trunc('month',p_period_start)::date,p_business_unit_id);
  return jsonb_build_object('finance',v_finance,'customers',v_customers,'forecast30d',v_forecast,'budget',v_budget,'calculatedAt',now());
end;
$$;

revoke all on function public.eva_team_management_summary(uuid) from public,anon,authenticated;
revoke all on function public.eva_person_360(uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_unit_360(uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_hr_summary(uuid,date) from public,anon,authenticated;
revoke all on function public.eva_goals_summary(uuid,date) from public,anon,authenticated;
revoke all on function public.eva_supervisor_commercial_summary(uuid,date) from public,anon,authenticated;
revoke all on function public.eva_finance_command_center(uuid,date,date) from public,anon,authenticated;
revoke all on function public.eva_debt_summary(uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_cash_forecast(uuid,integer,uuid) from public,anon,authenticated;
revoke all on function public.eva_budget_vs_actual(uuid,date,uuid) from public,anon,authenticated;
revoke all on function public.eva_tender_summary(uuid) from public,anon,authenticated;
revoke all on function public.eva_franchise_customers(uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_franchise_bi_summary(uuid,uuid,date,date) from public,anon,authenticated;

grant execute on function public.eva_team_management_summary(uuid) to authenticated;
grant execute on function public.eva_person_360(uuid,uuid) to authenticated;
grant execute on function public.eva_unit_360(uuid,uuid) to authenticated;
grant execute on function public.eva_hr_summary(uuid,date) to authenticated;
grant execute on function public.eva_goals_summary(uuid,date) to authenticated;
grant execute on function public.eva_supervisor_commercial_summary(uuid,date) to authenticated;
grant execute on function public.eva_finance_command_center(uuid,date,date) to authenticated;
grant execute on function public.eva_debt_summary(uuid,uuid) to authenticated;
grant execute on function public.eva_cash_forecast(uuid,integer,uuid) to authenticated;
grant execute on function public.eva_budget_vs_actual(uuid,date,uuid) to authenticated;
grant execute on function public.eva_tender_summary(uuid) to authenticated;
grant execute on function public.eva_franchise_customers(uuid,uuid) to authenticated;
grant execute on function public.eva_franchise_bi_summary(uuid,uuid,date,date) to authenticated;
