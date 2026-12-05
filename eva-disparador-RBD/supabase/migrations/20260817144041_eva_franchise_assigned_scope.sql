begin;

-- Franchise capabilities are scoped grants.  A capability named *.own.* is
-- insufficient on its own: the caller must also be assigned to the requested
-- business unit.  Keep this predicate separate from eva_business_unit_can_access,
-- whose historical contract intentionally permits a global capability.
create or replace function private.eva_business_unit_has_assigned_scope(
  p_empresa_id uuid,
  p_user_id uuid,
  p_business_unit_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists(
    select 1
    from private.eva_business_units as unit
    where unit.id = p_business_unit_id
      and unit.empresa_id = p_empresa_id
      and unit.active
      and (
        unit.franchise_owner_user_id = p_user_id
        or unit.supervisor_user_id = p_user_id
      )
  );
$$;

create or replace function private.eva_business_unit_can_access_scoped(
  p_empresa_id uuid,
  p_user_id uuid,
  p_business_unit_id uuid,
  p_global_capability text,
  p_own_capability text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select private.eva_has_capability(p_empresa_id, p_user_id, p_global_capability)
      or (
        private.eva_has_capability(p_empresa_id, p_user_id, p_own_capability)
        and private.eva_business_unit_has_assigned_scope(
          p_empresa_id,
          p_user_id,
          p_business_unit_id
        )
      );
$$;

create or replace function public.eva_unit_360(
  p_empresa_id uuid,
  p_business_unit_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_unit private.eva_business_units;
  v_team jsonb;
  v_customers jsonb;
  v_share jsonb;
begin
  if v_user is null then
    raise exception 'Sessao obrigatoria' using errcode = '42501';
  end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    v_user,
    p_business_unit_id,
    'finance.units.read',
    'franchise.own.read'
  ) then
    raise exception 'Sem acesso a unidade' using errcode = '42501';
  end if;

  select * into v_unit
  from private.eva_business_units
  where id = p_business_unit_id
    and empresa_id = p_empresa_id
    and active;
  if not found then
    raise exception 'Unidade inexistente' using errcode = '22023';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'userId', member.seller_user_id,
    'name', coalesce(profile.name, profile.email, member.seller_user_id::text),
    'active', member.active
  ) order by coalesce(profile.name, profile.email, member.seller_user_id::text)), '[]'::jsonb)
  into v_team
  from public.commercial_team_members as member
  left join public.profiles as profile on profile.id = member.seller_user_id
  where v_unit.source_commercial_team_id is not null
    and member.team_id = v_unit.source_commercial_team_id
    and member.active;

  select jsonb_build_object(
    'total', count(*),
    'activeContracts', count(*) filter(where contract.status = 'active'),
    'grossContractedCents', coalesce(sum(contract.gross_amount_cents), 0)
  )
  into v_customers
  from private.eva_franchise_customer_assignments as assignment
  left join public.eva_finance_contracts as contract on contract.id = assignment.contract_id
  where assignment.empresa_id = p_empresa_id
    and assignment.business_unit_id = p_business_unit_id
    and assignment.active;

  select jsonb_build_object(
    'accruedCents', coalesce(sum(share.share_cents), 0),
    'paidCents', coalesce(sum(share.share_cents) filter(where share.status = 'paid'), 0)
  )
  into v_share
  from private.eva_franchise_share_entries as share
  where share.empresa_id = p_empresa_id
    and share.business_unit_id = p_business_unit_id;

  return jsonb_build_object(
    'unit', jsonb_build_object(
      'id', v_unit.id,
      'code', v_unit.code,
      'name', v_unit.name,
      'unitType', v_unit.unit_type,
      'consolidationMode', v_unit.consolidation_mode,
      'ownershipPercent', v_unit.ownership_percent,
      'externalShareBps', v_unit.external_share_bps,
      'supervisorUserId', v_unit.supervisor_user_id,
      'franchiseOwnerUserId', v_unit.franchise_owner_user_id
    ),
    'team', v_team,
    'customers', coalesce(v_customers, '{}'::jsonb),
    'share', coalesce(v_share, '{}'::jsonb)
  );
end;
$$;

create or replace function public.eva_franchise_customers(
  p_empresa_id uuid,
  p_business_unit_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_rows jsonb;
begin
  if v_user is null then
    raise exception 'Sessao obrigatoria' using errcode = '42501';
  end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    v_user,
    p_business_unit_id,
    'franchise.read.all',
    'franchise.own.read'
  ) then
    raise exception 'Sem acesso clientes da unidade' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'customerId', assignment.customer_id,
    'contractId', assignment.contract_id,
    'contractNumber', contract.contract_number,
    'contractStatus', contract.status,
    'grossAmountCents', contract.gross_amount_cents,
    'sellerUserId', contract.seller_user_id,
    'lastPaymentAt', (
      select max(payment.paid_at)
      from public.eva_finance_receivables as receivable
      join public.eva_finance_payments as payment on payment.id = receivable.payment_id
      where receivable.source_contract_id = contract.id
        and receivable.reversed_at is null
    ),
    'receivedNetCents', (
      select coalesce(sum(receivable.net_amount_cents), 0)
      from public.eva_finance_receivables as receivable
      where receivable.source_contract_id = contract.id
        and receivable.status = 'available'
        and receivable.reversed_at is null
    )
  ) order by contract.created_at desc), '[]'::jsonb)
  into v_rows
  from private.eva_franchise_customer_assignments as assignment
  join public.eva_finance_contracts as contract on contract.id = assignment.contract_id
  where assignment.empresa_id = p_empresa_id
    and assignment.business_unit_id = p_business_unit_id
    and assignment.active;

  return jsonb_build_object('customers', v_rows);
end;
$$;

create or replace function public.eva_management_dre_scoped(
  p_empresa_id uuid,
  p_period_start date,
  p_period_end date,
  p_business_unit_id uuid,
  p_ledger_scope text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_gross bigint := 0;
  v_deductions bigint := 0;
  v_direct bigint := 0;
  v_opex bigint := 0;
  v_financial bigint := 0;
  v_unmapped bigint := 0;
  v_net bigint;
  v_contribution bigint;
  v_ebitda bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode = '42501'; end if;
  if p_period_start is null or p_period_end is null or p_period_end < p_period_start then
    raise exception 'Periodo invalido' using errcode = '22023';
  end if;
  if p_ledger_scope not in ('corporate', 'unit_internal') then
    raise exception 'Ledger scope invalido' using errcode = '22023';
  end if;

  if p_ledger_scope = 'corporate' then
    if not private.eva_has_capability(p_empresa_id, v_user, 'finance.dre.read')
       and not private.eva_has_capability(p_empresa_id, v_user, 'bi.executive.read') then
      raise exception 'Sem acesso ao DRE corporativo' using errcode = '42501';
    end if;
  else
    if p_business_unit_id is null then
      raise exception 'Unidade obrigatoria para DRE interno' using errcode = '22023';
    end if;
    if not private.eva_business_unit_can_access_scoped(
      p_empresa_id,
      v_user,
      p_business_unit_id,
      'franchise.read.all',
      'franchise.finance.own.read'
    ) then
      raise exception 'Sem acesso ao DRE interno da unidade' using errcode = '42501';
    end if;
  end if;

  select
    coalesce(sum(aggregate.signed_cents) filter(where aggregate.dre_section = 'gross_revenue'), 0),
    coalesce(-sum(aggregate.signed_cents) filter(where aggregate.dre_section = 'deductions'), 0),
    coalesce(-sum(aggregate.signed_cents) filter(where aggregate.dre_section = 'direct_costs'), 0),
    coalesce(-sum(aggregate.signed_cents) filter(where aggregate.dre_section = 'operating_expenses'), 0),
    coalesce(sum(aggregate.signed_cents) filter(where aggregate.dre_section = 'financial_result'), 0),
    coalesce(sum(abs(aggregate.signed_cents)) filter(where aggregate.dre_section = 'unmapped'), 0)
  into v_gross, v_deductions, v_direct, v_opex, v_financial, v_unmapped
  from private.eva_finance_monthly_aggregates as aggregate
  where aggregate.empresa_id = p_empresa_id
    and aggregate.ledger_scope = p_ledger_scope
    and aggregate.competence_month between date_trunc('month', p_period_start)::date and date_trunc('month', p_period_end)::date
    and (p_business_unit_id is null or aggregate.business_unit_key = p_business_unit_id);

  v_net := v_gross - v_deductions;
  v_contribution := v_net - v_direct;
  v_ebitda := v_contribution - v_opex;
  return jsonb_build_object(
    'ledgerScope', p_ledger_scope,
    'grossRevenueCents', v_gross,
    'deductionsCents', v_deductions,
    'netRevenueCents', v_net,
    'directCostsCents', v_direct,
    'contributionMarginCents', v_contribution,
    'operatingExpensesCents', v_opex,
    'managementEbitdaCents', v_ebitda,
    'financialResultCents', v_financial,
    'managementResultCents', v_ebitda + v_financial,
    'unmappedCents', v_unmapped,
    'dataQualityStatus', case when v_unmapped = 0 then 'ok' else 'attention' end,
    'periodStart', p_period_start,
    'periodEnd', p_period_end,
    'businessUnitId', p_business_unit_id
  );
end;
$$;

create or replace function public.eva_franchise_finance_summary(
  p_empresa_id uuid,
  p_business_unit_id uuid,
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
  v_accrued bigint;
  v_paid bigint;
  v_adjustments bigint;
  v_closings jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode = '42501'; end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    v_user,
    p_business_unit_id,
    'franchise.read.all',
    'franchise.finance.own.read'
  ) then
    raise exception 'Sem acesso a unidade' using errcode = '42501';
  end if;

  v_dre := public.eva_management_dre_scoped(
    p_empresa_id,
    p_period_start,
    p_period_end,
    p_business_unit_id,
    'unit_internal'
  );

  select
    coalesce(sum(share.share_cents), 0),
    coalesce(sum(share.share_cents) filter(where share.status = 'paid'), 0)
  into v_accrued, v_paid
  from private.eva_franchise_share_entries as share
  join public.eva_finance_receivables as receivable on receivable.payment_id = share.payment_id
  where share.empresa_id = p_empresa_id
    and share.business_unit_id = p_business_unit_id
    and coalesce(receivable.available_at::date, receivable.created_at::date)
      between p_period_start and p_period_end;

  select coalesce(sum(adjustment.amount_cents - adjustment.applied_amount_cents), 0)
  into v_adjustments
  from private.eva_franchise_share_adjustments as adjustment
  where adjustment.empresa_id = p_empresa_id
    and adjustment.business_unit_id = p_business_unit_id
    and adjustment.status = 'open';

  select coalesce(jsonb_agg(to_jsonb(closing) order by closing.period_month desc), '[]'::jsonb)
  into v_closings
  from private.eva_franchise_monthly_closings as closing
  where closing.empresa_id = p_empresa_id
    and closing.business_unit_id = p_business_unit_id
    and closing.period_month between date_trunc('month', p_period_start)::date and date_trunc('month', p_period_end)::date;

  return jsonb_build_object(
    'dre', v_dre,
    'shareAccruedCents', v_accrued,
    'sharePaidCents', v_paid,
    'openAdjustmentCents', v_adjustments,
    'monthlyClosings', v_closings
  );
end;
$$;

create or replace function public.eva_cash_forecast(
  p_empresa_id uuid,
  p_days integer default 30,
  p_business_unit_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_in bigint;
  v_out bigint;
  v_debt_out bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode = '42501'; end if;
  if p_days not between 1 and 365 then raise exception 'Horizonte invalido' using errcode = '22023'; end if;
  if p_business_unit_id is null then
    if not private.eva_has_capability(p_empresa_id, v_user, 'finance.cash.read') then
      raise exception 'Sem acesso fluxo de caixa' using errcode = '42501';
    end if;
  elsif not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    v_user,
    p_business_unit_id,
    'finance.cash.read',
    'franchise.bi.own.read'
  ) then
    raise exception 'Sem acesso fluxo de caixa' using errcode = '42501';
  end if;

  select coalesce(sum(receivable.net_amount_cents), 0)
  into v_in
  from public.eva_finance_receivables as receivable
  left join public.eva_finance_contracts as contract on contract.id = receivable.source_contract_id
  where receivable.empresa_id = p_empresa_id
    and receivable.status = 'available'
    and (
      p_business_unit_id is null
      or exists(
        select 1
        from private.eva_franchise_customer_assignments as assignment
        where assignment.contract_id = contract.id
          and assignment.business_unit_id = p_business_unit_id
          and assignment.active
      )
    );

  select coalesce(sum(payable.amount_cents), 0)
  into v_out
  from public.eva_finance_payables as payable
  where payable.empresa_id = p_empresa_id
    and payable.status = 'pending'
    and payable.due_date between current_date and current_date + p_days
    and (p_business_unit_id is null or payable.business_unit_id = p_business_unit_id);

  select coalesce(sum(installment.principal_due_cents + installment.interest_due_cents + installment.fees_due_cents), 0)
  into v_debt_out
  from private.eva_finance_debt_installments as installment
  join private.eva_finance_debts as debt on debt.id = installment.debt_id
  where debt.empresa_id = p_empresa_id
    and installment.status = 'pending'
    and installment.due_date between current_date and current_date + p_days
    and (p_business_unit_id is null or debt.business_unit_id = p_business_unit_id);

  return jsonb_build_object(
    'days', p_days,
    'expectedInflowCents', v_in,
    'expectedPayablesCents', v_out,
    'expectedDebtServiceCents', v_debt_out,
    'netForecastCents', v_in - v_out - v_debt_out
  );
end;
$$;

create or replace function public.eva_budget_vs_actual(
  p_empresa_id uuid,
  p_period_month date,
  p_business_unit_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_budget bigint;
  v_actual bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode = '42501'; end if;
  if p_business_unit_id is null then
    if not private.eva_has_capability(p_empresa_id, v_user, 'finance.budget.read') then
      raise exception 'Sem acesso orcamento' using errcode = '42501';
    end if;
  elsif not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    v_user,
    p_business_unit_id,
    'finance.budget.read',
    'franchise.bi.own.read'
  ) then
    raise exception 'Sem acesso orcamento' using errcode = '42501';
  end if;

  select coalesce(sum(line.amount_cents), 0)
  into v_budget
  from private.eva_unit_budgets as budget
  join private.eva_unit_budget_lines as line on line.budget_id = budget.id
  where budget.empresa_id = p_empresa_id
    and budget.period_month = p_period_month
    and budget.scenario = 'budget'
    and (p_business_unit_id is null or budget.business_unit_id = p_business_unit_id);

  select coalesce(sum(entry.amount_cents) filter(where entry.direction = 'debit'), 0)
  into v_actual
  from private.eva_finance_management_entries as entry
  where entry.empresa_id = p_empresa_id
    and entry.competence_month = p_period_month
    and (p_business_unit_id is null or entry.business_unit_id = p_business_unit_id);

  return jsonb_build_object(
    'periodMonth', p_period_month,
    'budgetCents', v_budget,
    'actualCents', v_actual,
    'varianceCents', v_budget - v_actual,
    'variancePercent', case when v_budget > 0 then round((v_actual - v_budget) * 100.0 / v_budget, 2) else 0 end
  );
end;
$$;

create or replace function public.eva_franchise_bi_summary(
  p_empresa_id uuid,
  p_business_unit_id uuid,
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
  v_finance jsonb;
  v_customers jsonb;
  v_forecast jsonb;
  v_budget jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode = '42501'; end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    v_user,
    p_business_unit_id,
    'franchise.read.all',
    'franchise.bi.own.read'
  ) then
    raise exception 'Sem acesso BI da unidade' using errcode = '42501';
  end if;

  v_finance := public.eva_franchise_finance_summary(
    p_empresa_id,
    p_business_unit_id,
    p_period_start,
    p_period_end
  );
  v_customers := public.eva_franchise_customers(p_empresa_id, p_business_unit_id);
  v_forecast := public.eva_cash_forecast(p_empresa_id, 30, p_business_unit_id);
  v_budget := public.eva_budget_vs_actual(
    p_empresa_id,
    date_trunc('month', p_period_start)::date,
    p_business_unit_id
  );

  return jsonb_build_object(
    'finance', v_finance,
    'customers', v_customers,
    'forecast30d', v_forecast,
    'budget', v_budget,
    'calculatedAt', now()
  );
end;
$$;

create or replace function public.eva_franchise_submit_invoice(
  p_empresa_id uuid,
  p_closing_id uuid,
  p_document_ref text,
  p_invoice_number text,
  p_amount_cents bigint,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid;
  v_close private.eva_franchise_monthly_closings;
  v_id uuid;
begin
  v_actor := private.eva_command_actor(p_empresa_id, 'franchise.finance.own.manage');
  if nullif(trim(coalesce(p_document_ref, '')), '') is null
     or p_amount_cents <= 0
     or nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'NF invalida' using errcode = '22023';
  end if;
  select * into v_close
  from private.eva_franchise_monthly_closings
  where id = p_closing_id
    and empresa_id = p_empresa_id
  for update;
  if not found then raise exception 'Fechamento inexistente' using errcode = '22023'; end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    coalesce(v_actor, auth.uid()),
    v_close.business_unit_id,
    'franchise.read.all',
    'franchise.finance.own.manage'
  ) then
    raise exception 'Sem acesso a unidade' using errcode = '42501';
  end if;
  if p_amount_cents <> v_close.share_cents then
    raise exception 'Valor da NF deve corresponder ao fechamento' using errcode = '22023';
  end if;

  insert into private.eva_franchise_invoice_documents(
    closing_id,
    document_ref,
    invoice_number,
    amount_cents,
    status
  ) values (
    p_closing_id,
    trim(p_document_ref),
    nullif(trim(coalesce(p_invoice_number, '')), ''),
    p_amount_cents,
    'submitted'
  ) returning id into v_id;

  update private.eva_franchise_monthly_closings
  set status = 'invoice_submitted'
  where id = p_closing_id
    and status not in ('paid', 'closed');

  insert into private.eva_management_command_audit(
    empresa_id,
    command_name,
    actor_user_id,
    actor_role,
    target_type,
    target_id,
    reason,
    after_value
  ) values (
    p_empresa_id,
    'eva_franchise_submit_invoice',
    v_actor,
    coalesce(auth.role(), ''),
    'franchise_invoice',
    v_id::text,
    trim(p_reason),
    jsonb_build_object('closingId', p_closing_id, 'amountCents', p_amount_cents)
  );
  return v_id;
end;
$$;

revoke all on function private.eva_business_unit_has_assigned_scope(uuid, uuid, uuid)
  from public, anon, authenticated;
revoke all on function private.eva_business_unit_can_access_scoped(uuid, uuid, uuid, text, text)
  from public, anon, authenticated;

revoke all on function public.eva_unit_360(uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_franchise_customers(uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_management_dre_scoped(uuid, date, date, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_franchise_finance_summary(uuid, uuid, date, date) from public, anon, authenticated;
revoke all on function public.eva_cash_forecast(uuid, integer, uuid) from public, anon, authenticated;
revoke all on function public.eva_budget_vs_actual(uuid, date, uuid) from public, anon, authenticated;
revoke all on function public.eva_franchise_bi_summary(uuid, uuid, date, date) from public, anon, authenticated;
revoke all on function public.eva_franchise_submit_invoice(uuid, uuid, text, text, bigint, text) from public, anon, authenticated;

grant execute on function public.eva_unit_360(uuid, uuid) to authenticated;
grant execute on function public.eva_franchise_customers(uuid, uuid) to authenticated;
grant execute on function public.eva_management_dre_scoped(uuid, date, date, uuid, text) to authenticated;
grant execute on function public.eva_franchise_finance_summary(uuid, uuid, date, date) to authenticated;
grant execute on function public.eva_cash_forecast(uuid, integer, uuid) to authenticated;
grant execute on function public.eva_budget_vs_actual(uuid, date, uuid) to authenticated;
grant execute on function public.eva_franchise_bi_summary(uuid, uuid, date, date) to authenticated;
grant execute on function public.eva_franchise_submit_invoice(uuid, uuid, text, text, bigint, text) to authenticated;

commit;
