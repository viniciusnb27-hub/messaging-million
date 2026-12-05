-- CANDIDATE ONLY. DB Sol lane must reconcile/materialize and add pgTAP before activation.

create table if not exists private.eva_kpi_definitions (
  id uuid primary key default gen_random_uuid(), empresa_id uuid, key text not null, name text not null,
  description text not null, domain text not null, unit text not null, aggregation text not null,
  source_model text not null, owner_position_key text, freshness_sla_seconds integer not null default 300,
  active boolean not null default true, version integer not null, created_at timestamptz not null default now(),
  unique(empresa_id,key,version)
);
create table if not exists private.eva_kpi_snapshots (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid references private.eva_business_units(id), kpi_key text not null, bucket_date date not null,
  granularity text not null, value_numeric numeric not null, trust_level text not null,
  calculated_at timestamptz not null default now(), source_watermark timestamptz,
  dimensions jsonb not null default '{}'::jsonb, unique(empresa_id,business_unit_id,kpi_key,bucket_date,granularity)
);
create table if not exists private.eva_management_insights (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid references private.eva_business_units(id), insight_type text not null, severity text not null,
  title text not null, summary text not null, confidence numeric not null, impact_cents bigint,
  drivers jsonb not null default '[]'::jsonb, recommended_actions jsonb not null default '[]'::jsonb,
  status text not null default 'open', created_at timestamptz not null default now(), resolved_at timestamptz
);

create or replace function private.eva_business_unit_can_access(
  p_empresa_id uuid,p_user_id uuid,p_business_unit_id uuid,p_capability text
) returns boolean
language sql security definer set search_path=pg_catalog,public,private as $$
  select private.eva_has_capability(p_empresa_id,p_user_id,p_capability)
      or private.eva_has_capability(p_empresa_id,p_user_id,'franchise.read.all')
      or exists(
        select 1 from private.eva_business_units u
        where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active
          and (u.franchise_owner_user_id=p_user_id or u.supervisor_user_id=p_user_id)
      );
$$;

create or replace function public.eva_finance_create_expense(
  p_empresa_id uuid,
  p_business_unit_id uuid,
  p_description text,
  p_supplier_name text,
  p_competence_date date,
  p_due_date date,
  p_amount_cents bigint,
  p_account_code text,
  p_cost_center_id uuid default null,
  p_profit_center_id uuid default null,
  p_reason text default null
) returns uuid
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare
  v_user uuid := auth.uid();
  v_payable_id uuid;
  v_scope text := 'corporate';
  v_unit private.eva_business_units;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if p_amount_cents <= 0 or p_competence_date is null or p_due_date is null or nullif(trim(p_description),'') is null then
    raise exception 'Dados de despesa invalidos' using errcode='22023';
  end if;
  if p_business_unit_id is not null then
    select * into v_unit from private.eva_business_units where id=p_business_unit_id and empresa_id=p_empresa_id and active;
    if not found then raise exception 'Unidade invalida' using errcode='22023'; end if;
    if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'finance.management.manage')
       and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.manage') then
      raise exception 'Sem permissao financeira nesta unidade' using errcode='42501';
    end if;
    if v_unit.unit_type='franchise_external' and v_unit.consolidation_mode <> 'full' then v_scope := 'unit_internal'; end if;
  elsif not private.eva_has_capability(p_empresa_id,v_user,'finance.management.manage') then
    raise exception 'Sem permissao financeira' using errcode='42501';
  end if;

  insert into public.eva_finance_payables(
    empresa_id,description,supplier_name,due_date,amount_cents,status,competence_date,
    business_unit_id,cost_center_id,profit_center_id,account_code,approval_status
  ) values (
    p_empresa_id,trim(p_description),nullif(trim(coalesce(p_supplier_name,'')),''),p_due_date,p_amount_cents,'pending',p_competence_date,
    p_business_unit_id,p_cost_center_id,p_profit_center_id,p_account_code,'approved'
  ) returning id into v_payable_id;

  insert into private.eva_finance_management_entries(
    empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
    business_unit_id,cost_center_id,profit_center_id,source_entity_type,source_entity_id,trust_level,metadata
  ) values (
    p_empresa_id,'payable:'||v_payable_id::text,'expense',p_competence_date,date_trunc('month',p_competence_date)::date,
    p_account_code,'debit',p_amount_cents,v_scope,p_business_unit_id,p_cost_center_id,p_profit_center_id,
    'eva_finance_payable',v_payable_id,'verified_by_eva',jsonb_build_object('reason',p_reason,'actor',v_user)
  ) on conflict (empresa_id,event_key,line_key) do nothing;

  return v_payable_id;
end;
$$;

create or replace function public.eva_management_dre(
  p_empresa_id uuid,p_period_start date,p_period_end date,p_business_unit_id uuid default null
) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare
  v_user uuid := auth.uid();
  v_gross bigint := 0; v_deductions bigint := 0; v_direct bigint := 0; v_opex bigint := 0; v_financial bigint := 0;
  v_net bigint; v_contribution bigint; v_ebitda bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if p_period_start is null or p_period_end is null or p_period_end < p_period_start then raise exception 'Periodo invalido' using errcode='22023'; end if;
  if p_business_unit_id is null then
    if not private.eva_has_capability(p_empresa_id,v_user,'finance.dre.read')
       and not private.eva_has_capability(p_empresa_id,v_user,'bi.executive.read') then
      raise exception 'Sem permissao para DRE' using errcode='42501';
    end if;
  elsif not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'finance.dre.read')
        and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.read') then
    raise exception 'Sem permissao para DRE da unidade' using errcode='42501';
  end if;

  with lines as (
    select e.amount_cents,
           case when e.direction='credit' then e.amount_cents else -e.amount_cents end signed_amount,
           a.dre_section
    from private.eva_finance_management_entries e
    join lateral (
      select c.dre_section from private.eva_finance_chart_accounts c
      where c.empresa_id=e.empresa_id and c.code=e.account_code and c.active
      order by c.version desc limit 1
    ) a on true
    where e.empresa_id=p_empresa_id
      and e.competence_month between date_trunc('month',p_period_start)::date and date_trunc('month',p_period_end)::date
      and (p_business_unit_id is null or e.business_unit_id=p_business_unit_id)
  )
  select
    coalesce(sum(signed_amount) filter(where dre_section='gross_revenue'),0),
    coalesce(-sum(signed_amount) filter(where dre_section='deductions'),0),
    coalesce(-sum(signed_amount) filter(where dre_section='direct_costs'),0),
    coalesce(-sum(signed_amount) filter(where dre_section='operating_expenses'),0),
    coalesce(sum(signed_amount) filter(where dre_section='financial_result'),0)
  into v_gross,v_deductions,v_direct,v_opex,v_financial from lines;

  v_net := v_gross-v_deductions;
  v_contribution := v_net-v_direct;
  v_ebitda := v_contribution-v_opex;
  return jsonb_build_object(
    'grossRevenueCents',v_gross,'deductionsCents',v_deductions,'netRevenueCents',v_net,
    'directCostsCents',v_direct,'contributionMarginCents',v_contribution,
    'operatingExpensesCents',v_opex,'managementEbitdaCents',v_ebitda,
    'financialResultCents',v_financial,'managementResultCents',v_ebitda+v_financial,
    'periodStart',p_period_start,'periodEnd',p_period_end,'businessUnitId',p_business_unit_id
  );
end;
$$;

create or replace function public.eva_seller_workspace_summary(p_empresa_id uuid)
returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare
  v_user uuid := auth.uid(); v_open integer; v_overdue integer; v_pipeline numeric; v_target bigint; v_actual bigint; v_earned bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_has_capability(p_empresa_id,v_user,'sales.workspace.read') then raise exception 'Sem acesso seller' using errcode='42501'; end if;
  select count(*)::int,
         count(*) filter(where next_action_at is not null and next_action_at < now())::int,
         coalesce(sum(value),0)
    into v_open,v_overdue,v_pipeline
  from public.crm_leads where empresa_id=p_empresa_id and assigned_seller_id=v_user and lifecycle_status='active';
  select coalesce(sum(target_cents * ramp_percent / 100.0)::bigint,0) into v_target
  from private.eva_sales_quotas
  where empresa_id=p_empresa_id and owner_type='seller' and owner_id=v_user and period_month=date_trunc('month',current_date)::date;
  select coalesce(sum(production_cents),0),coalesce(sum(entitlement_cents),0) into v_actual,v_earned
  from private.eva_sales_commission_entitlements
  where empresa_id=p_empresa_id and seller_user_id=v_user and period_month=date_trunc('month',current_date)::date;
  return jsonb_build_object(
    'quota',jsonb_build_object('targetCents',v_target,'actualCents',v_actual,'attainmentPercent',case when v_target>0 then round(v_actual*100.0/v_target,2) else 0 end),
    'queue',jsonb_build_object('assignedOpen',v_open,'overdue',v_overdue),
    'pipeline',jsonb_build_object('openValue',v_pipeline),
    'earnings',jsonb_build_object('entitlementCents',v_earned)
  );
end;
$$;

create or replace function public.eva_franchise_finance_summary(
  p_empresa_id uuid,p_business_unit_id uuid,p_period_start date,p_period_end date
) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare
  v_user uuid := auth.uid(); v_dre jsonb; v_accrued bigint; v_paid bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all')
     and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.read') then
    raise exception 'Sem acesso a unidade' using errcode='42501';
  end if;
  v_dre := public.eva_management_dre(p_empresa_id,p_period_start,p_period_end,p_business_unit_id);
  select coalesce(sum(share_cents),0),coalesce(sum(share_cents) filter(where status='paid'),0)
    into v_accrued,v_paid
  from private.eva_franchise_share_entries
  where empresa_id=p_empresa_id and business_unit_id=p_business_unit_id
    and created_at::date between p_period_start and p_period_end;
  return jsonb_build_object('dre',v_dre,'shareAccruedCents',v_accrued,'sharePaidCents',v_paid);
end;
$$;

create or replace function private.eva_franchise_accrue_share_for_payment(p_payment_id uuid)
returns uuid
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare
  v_receivable public.eva_finance_receivables; v_assignment private.eva_franchise_customer_assignments;
  v_contract public.eva_finance_contracts; v_unit private.eva_business_units; v_id uuid; v_share bigint;
begin
  select * into v_receivable from public.eva_finance_receivables where payment_id=p_payment_id and status='available';
  if not found then return null; end if;
  select * into v_contract from public.eva_finance_contracts where id=v_receivable.source_contract_id;
  if not found then return null; end if;
  select * into v_assignment from private.eva_franchise_customer_assignments
  where empresa_id=v_contract.empresa_id and customer_id=v_contract.customer_id and active order by assigned_at desc limit 1;
  if not found then return null; end if;
  select * into v_unit from private.eva_business_units where id=v_assignment.business_unit_id and active;
  if not found or v_unit.external_share_bps <= 0 then return null; end if;
  v_share := round(greatest(v_receivable.net_amount_cents,0) * v_unit.external_share_bps / 10000.0)::bigint;
  insert into private.eva_franchise_share_entries(
    empresa_id,business_unit_id,payment_id,gross_received_cents,tax_cents,eligible_base_cents,share_bps,share_cents,status
  ) values (
    v_contract.empresa_id,v_unit.id,p_payment_id,v_receivable.gross_amount_cents,v_receivable.tax_amount_cents,
    v_receivable.net_amount_cents,v_unit.external_share_bps,v_share,'accrued'
  ) on conflict (business_unit_id,payment_id) do update set
    gross_received_cents=excluded.gross_received_cents,tax_cents=excluded.tax_cents,eligible_base_cents=excluded.eligible_base_cents,
    share_bps=excluded.share_bps,share_cents=excluded.share_cents
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function private.eva_tender_assert_pool(p_pool_id uuid)
returns void
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_pool private.eva_tender_commission_pools; v_split integer;
begin
  select * into v_pool from private.eva_tender_commission_pools where id=p_pool_id;
  if not found then raise exception 'Pool inexistente'; end if;
  if v_pool.approved_pool_bps > 3000 or v_pool.pool_cents > round(greatest(v_pool.realized_contribution_profit_cents,0)*0.30)::bigint then
    raise exception 'Pool excede teto de 30%% do lucro realizado' using errcode='22023';
  end if;
  select coalesce(sum(split_bps),0) into v_split from private.eva_tender_commission_allocations where pool_id=p_pool_id;
  if v_split <> 10000 then raise exception 'Split deve somar 100%%' using errcode='22023'; end if;
end;
$$;

create or replace function public.eva_executive_bi_summary(p_empresa_id uuid,p_period_start date,p_period_end date)
returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid := auth.uid(); v_dre jsonb; v_units jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'bi.executive.read') then
    raise exception 'Sem acesso BI executivo' using errcode='42501';
  end if;
  v_dre := public.eva_management_dre(p_empresa_id,p_period_start,p_period_end,null);
  select coalesce(jsonb_agg(jsonb_build_object('id',u.id,'code',u.code,'name',u.name,'unitType',u.unit_type,'consolidationMode',u.consolidation_mode) order by u.name),'[]'::jsonb)
    into v_units from private.eva_business_units u where u.empresa_id=p_empresa_id and u.active;
  return jsonb_build_object('dre',v_dre,'units',v_units,'calculatedAt',now());
end;
$$;

-- Explicitly close SECURITY DEFINER helper execution surfaces.
revoke all on function private.eva_effective_capabilities(uuid,uuid) from public,anon,authenticated;
revoke all on function private.eva_has_capability(uuid,uuid,text) from public,anon,authenticated;
revoke all on function private.eva_business_unit_can_access(uuid,uuid,uuid,text) from public,anon,authenticated;
revoke all on function private.eva_franchise_accrue_share_for_payment(uuid) from public,anon,authenticated;
revoke all on function private.eva_tender_assert_pool(uuid) from public,anon,authenticated;

revoke all on function public.eva_finance_create_expense(uuid,uuid,text,text,date,date,bigint,text,uuid,uuid,text) from public,anon,authenticated;
revoke all on function public.eva_management_dre(uuid,date,date,uuid) from public,anon,authenticated;
revoke all on function public.eva_seller_workspace_summary(uuid) from public,anon,authenticated;
revoke all on function public.eva_franchise_finance_summary(uuid,uuid,date,date) from public,anon,authenticated;
revoke all on function public.eva_executive_bi_summary(uuid,date,date) from public,anon,authenticated;
grant execute on function public.eva_finance_create_expense(uuid,uuid,text,text,date,date,bigint,text,uuid,uuid,text) to authenticated;
grant execute on function public.eva_management_dre(uuid,date,date,uuid) to authenticated;
grant execute on function public.eva_seller_workspace_summary(uuid) to authenticated;
grant execute on function public.eva_franchise_finance_summary(uuid,uuid,date,date) to authenticated;
grant execute on function public.eva_executive_bi_summary(uuid,date,date) to authenticated;
