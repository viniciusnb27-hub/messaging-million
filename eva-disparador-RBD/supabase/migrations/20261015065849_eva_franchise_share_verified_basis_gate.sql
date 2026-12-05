-- CANDIDATE ONLY. The 30% franchise base remains unverified until the MobiMedical
-- invoice is emitted and reconciled and the effective LSX cost per covered life is
-- linked to the same period. Do not apply this migration to a database in this task.
begin;

-- Do not accrue the legacy 30% value from the receivable's estimated tax/fee net.
-- Returning NULL keeps ordinary receipt processing intact while withholding the
-- unsupported franchise share entry.
create or replace function private.eva_franchise_accrue_share_for_payment(p_payment_id uuid)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin
  return null;
end;
$$;

-- Old accrued rows must not be replayed into the management ledger either.
create or replace function private.eva_finance_post_franchise_share(p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin
  return jsonb_build_object(
    'posted',0,
    'reason','FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'
  );
end;
$$;

-- Keep unverified legacy franchise-share ledger rows out of the derived DRE
-- projection without modifying the immutable management ledger itself.
create or replace function private.eva_management_aggregate_insert()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_section text;
  v_signed bigint;
  v_unit_key uuid;
begin
  if new.source_entity_type='eva_franchise_share' then
    return new;
  end if;

  select c.dre_section into v_section
    from private.eva_finance_chart_accounts c
   where c.empresa_id=new.empresa_id
     and c.code=new.account_code
     and c.active
   order by c.version desc
   limit 1;
  v_section:=coalesce(v_section,'unmapped');
  v_signed:=case when new.direction='credit' then new.amount_cents else -new.amount_cents end;
  v_unit_key:=coalesce(new.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid);

  insert into private.eva_finance_monthly_aggregates(
    empresa_id,business_unit_key,ledger_scope,competence_month,dre_section,signed_cents,entry_count
  ) values (
    new.empresa_id,v_unit_key,new.ledger_scope,new.competence_month,v_section,v_signed,1
  )
  on conflict(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section)
  do update set
    signed_cents=private.eva_finance_monthly_aggregates.signed_cents+excluded.signed_cents,
    entry_count=private.eva_finance_monthly_aggregates.entry_count+1,
    updated_at=now();
  return new;
end;
$$;

drop trigger if exists trg_eva_management_aggregate_insert on private.eva_finance_management_entries;
create trigger trg_eva_management_aggregate_insert
after insert on private.eva_finance_management_entries
for each row execute function private.eva_management_aggregate_insert();

-- Reverse only these rows' contribution to the materialized projection. Source
-- ledger rows stay immutable and available for audit; ordinary entries remain.
with franchise_share_projection as (
  select
    entry.empresa_id,
    coalesce(entry.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid) as business_unit_key,
    entry.ledger_scope,
    entry.competence_month,
    coalesce(account.dre_section,'unmapped') as dre_section,
    sum(case when entry.direction='credit' then entry.amount_cents else -entry.amount_cents end) as signed_cents,
    count(*) as entry_count
  from private.eva_finance_management_entries entry
  left join lateral (
    select chart.dre_section
    from private.eva_finance_chart_accounts chart
    where chart.empresa_id=entry.empresa_id
      and chart.code=entry.account_code
      and chart.active
    order by chart.version desc
    limit 1
  ) account on true
  where entry.source_entity_type='eva_franchise_share'
  group by
    entry.empresa_id,
    coalesce(entry.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid),
    entry.ledger_scope,
    entry.competence_month,
    coalesce(account.dre_section,'unmapped')
)
update private.eva_finance_monthly_aggregates aggregate
   set signed_cents=aggregate.signed_cents-franchise_share_projection.signed_cents,
       entry_count=greatest(aggregate.entry_count-franchise_share_projection.entry_count,0),
       updated_at=now()
  from franchise_share_projection
 where aggregate.empresa_id=franchise_share_projection.empresa_id
   and aggregate.business_unit_key=franchise_share_projection.business_unit_key
   and aggregate.ledger_scope=franchise_share_projection.ledger_scope
   and aggregate.competence_month=franchise_share_projection.competence_month
   and aggregate.dre_section=franchise_share_projection.dre_section;

-- Return an explicit pending basis marker from the DRE read model. The numeric
-- DRE remains partial after unverified franchise-share rows are removed above.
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
    'dataQualityStatus', 'attention',
    'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis',
    'periodStart', p_period_start,
    'periodEnd', p_period_end,
    'businessUnitId', p_business_unit_id
  );
end;
$$;

-- Read models expose the basis status but no legacy share amounts/rates.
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

  return jsonb_build_object(
    'dre', v_dre,
    'shareAccruedCents', null,
    'sharePaidCents', null,
    'openAdjustmentCents', null,
    'monthlyClosings', null,
    'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'
  );
end;
$$;

-- Budget-versus-actual is also used by franchise BI. Exclude unverified legacy
-- share entries from its actual total and mark the comparison as partial.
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
     and entry.source_entity_type is distinct from 'eva_franchise_share'
     and (p_business_unit_id is null or entry.business_unit_id = p_business_unit_id);

  return jsonb_build_object(
    'periodMonth', p_period_month,
    'budgetCents', v_budget,
    'actualCents', v_actual,
    'varianceCents', v_budget - v_actual,
    'variancePercent', case when v_budget > 0 then round((v_actual - v_budget) * 100.0 / v_budget, 2) else 0 end,
    'dataQualityStatus', 'attention',
    'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'
  );
end;
$$;

create or replace function public.eva_unit_360(p_empresa_id uuid, p_business_unit_id uuid)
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
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode = '42501'; end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id, v_user, p_business_unit_id,
    'finance.units.read', 'franchise.own.read'
  ) then
    raise exception 'Sem acesso a unidade' using errcode = '42501';
  end if;
  select * into v_unit
    from private.eva_business_units
   where id = p_business_unit_id and empresa_id = p_empresa_id and active;
  if not found then raise exception 'Unidade inexistente' using errcode = '22023'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'userId', member.seller_user_id,
    'name', coalesce(profile.name, profile.email, member.seller_user_id::text),
    'active', member.active
  ) order by coalesce(profile.name, profile.email, member.seller_user_id::text)), '[]'::jsonb)
  into v_team
  from public.commercial_team_members member
  left join public.profiles profile on profile.id = member.seller_user_id
  where v_unit.source_commercial_team_id is not null
    and member.team_id = v_unit.source_commercial_team_id
    and member.active;

  select jsonb_build_object(
    'total', count(*),
    'activeContracts', count(*) filter(where contract.status = 'active'),
    'grossContractedCents', coalesce(sum(contract.gross_amount_cents), 0)
  ) into v_customers
  from private.eva_franchise_customer_assignments assignment
  left join public.eva_finance_contracts contract on contract.id = assignment.contract_id
  where assignment.empresa_id = p_empresa_id
    and assignment.business_unit_id = p_business_unit_id
    and assignment.active;

  return jsonb_build_object(
    'unit', jsonb_build_object(
      'id', v_unit.id,
      'code', v_unit.code,
      'name', v_unit.name,
      'unitType', v_unit.unit_type,
      'consolidationMode', v_unit.consolidation_mode,
      'ownershipPercent', v_unit.ownership_percent,
      'externalShareBps', null,
      'supervisorUserId', v_unit.supervisor_user_id,
      'franchiseOwnerUserId', v_unit.franchise_owner_user_id
    ),
    'team', v_team,
    'customers', coalesce(v_customers, '{}'::jsonb),
    'share', jsonb_build_object('accruedCents', null, 'paidCents', null),
    'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'
  );
end;
$$;

create or replace function public.eva_franchise_management_summary(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id, v_user, 'franchise.read.all') then
    raise exception 'Sem acesso franquias' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', unit.id,
    'code', unit.code,
    'name', unit.name,
    'unitType', unit.unit_type,
    'consolidationMode', unit.consolidation_mode,
    'externalShareBps', null,
    'supervisorUserId', unit.supervisor_user_id,
    'franchiseOwnerUserId', unit.franchise_owner_user_id,
    'customerCount', (
      select count(*)
        from private.eva_franchise_customer_assignments assignment
       where assignment.business_unit_id = unit.id and assignment.active
    ),
    'shareAccruedCents', null,
    'sharePaidCents', null,
    'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'
  ) order by unit.name), '[]'::jsonb)
  into v_rows
  from private.eva_business_units unit
  where unit.empresa_id = p_empresa_id
    and unit.active
    and unit.unit_type in ('franchise_external', 'franchise_like');

  return jsonb_build_object(
    'franchises', v_rows,
    'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'
  );
end;
$$;

create or replace function public.eva_business_units_summary(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id, v_user, 'finance.units.read') then
    raise exception 'Sem acesso unidades' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', unit.id,
    'code', unit.code,
    'name', unit.name,
    'unitType', unit.unit_type,
    'consolidationMode', unit.consolidation_mode,
    'ownershipPercent', unit.ownership_percent,
    'externalShareBps', null,
    'supervisorUserId', unit.supervisor_user_id,
    'franchiseOwnerUserId', unit.franchise_owner_user_id,
    'sourceCommercialTeamId', unit.source_commercial_team_id,
    'active', unit.active
  ) order by unit.name), '[]'::jsonb)
  into v_rows
  from private.eva_business_units unit
  where unit.empresa_id = p_empresa_id and unit.active;

  return jsonb_build_object(
    'units', v_rows,
    'franchiseShareBasisStatus', 'pending_verified_nf_lsx_basis'
  );
end;
$$;

-- The existing month-close RPC calculates 30% from legacy share rows. Keep both
-- calculate and submit fail-closed until a verified NF/LSX basis is available.
create or replace function public.eva_franchise_calculate_month_close(
  p_empresa_id uuid,p_business_unit_id uuid,p_period_month date,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid := auth.uid();
  v_role text := coalesce(auth.role(),'');
  v_close private.eva_franchise_monthly_closings;
begin
  if v_actor is null and v_role <> 'service_role' then
    raise exception 'Sessao obrigatoria' using errcode='42501';
  end if;
  if v_role <> 'service_role' and not private.eva_business_unit_can_access_scoped(
    p_empresa_id,v_actor,p_business_unit_id,'finance.closing.manage','franchise.finance.own.manage'
  ) then
    raise exception 'Sem permissao para fechamento' using errcode='42501';
  end if;
  if p_period_month is null or date_trunc('month',p_period_month)::date <> p_period_month
     or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Fechamento invalido' using errcode='22023';
  end if;

  select * into v_close
  from private.eva_franchise_monthly_closings
  where empresa_id=p_empresa_id and business_unit_id=p_business_unit_id and period_month=p_period_month
  for update;
  if found and v_close.status in ('paid','closed') then
    return jsonb_build_object(
      'closingId',v_close.id,'status',v_close.status,'immutable',true,'shareCents',v_close.share_cents
    );
  end if;

  raise exception 'FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'
    using errcode='P0001',
          detail='NF MobiMedical emitida e reconciliada e custo LSX efetivo por vida ainda não estão verificados para o período.';
end;
$$;

create or replace function public.eva_franchise_submit_month_close(
  p_empresa_id uuid,p_business_unit_id uuid,p_period_month date,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin
  raise exception 'FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'
    using errcode='P0001',
          detail='A aprovação de participação fica bloqueada até a NF MobiMedical e o custo LSX efetivo por vida serem verificados para o período.';
end;
$$;

-- MobiMedical emits the invoice. The legacy franchise-submitted invoice command
-- cannot establish that evidence or the LSX cost basis, so it remains disabled.
create or replace function public.eva_franchise_submit_invoice(
  p_empresa_id uuid,p_closing_id uuid,p_document_ref text,p_invoice_number text,
  p_amount_cents bigint,p_reason text
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid;
  v_close private.eva_franchise_monthly_closings;
begin
  v_actor := private.eva_command_actor(p_empresa_id, 'franchise.finance.own.manage');
  if nullif(trim(coalesce(p_document_ref, '')), '') is null
     or p_amount_cents <= 0
     or nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'NF invalida' using errcode='22023';
  end if;

  select * into v_close
  from private.eva_franchise_monthly_closings
  where id=p_closing_id and empresa_id=p_empresa_id
  for update;
  if not found then raise exception 'Fechamento inexistente' using errcode='22023'; end if;
  if not private.eva_business_unit_can_access_scoped(
    p_empresa_id,coalesce(v_actor,auth.uid()),v_close.business_unit_id,
    'franchise.read.all','franchise.finance.own.manage'
  ) then
    raise exception 'Sem acesso a unidade' using errcode='42501';
  end if;
  if p_amount_cents <> v_close.share_cents then
    raise exception 'Valor da NF deve corresponder ao fechamento' using errcode='22023';
  end if;

  raise exception 'FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'
    using errcode='P0001',
          detail='A NF emitida e reconciliada pela MobiMedical e o custo efetivo LSX por vida ainda não estão ligados ao período.';
end;
$$;

-- The legacy C-Level review RPC creates an available wallet row before changing
-- the approval request. This trigger makes that insert fail in the same transaction,
-- so neither an approval nor a wallet credit can persist.
create or replace function private.eva_finance_block_unverified_franchise_wallet_credit()
returns trigger
language plpgsql
set search_path=pg_catalog
as $$
begin
  if tg_op='INSERT' and new.source_franchise_closing_id is not null then
    raise exception 'FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'
      using errcode='P0001',
            detail='Aprovação e crédito de participação bloqueados até verificação da NF MobiMedical e do custo real LSX por vida.';
  end if;

  if tg_op='UPDATE' and (
    (old.source_franchise_closing_id is distinct from new.source_franchise_closing_id
      and new.source_franchise_closing_id is not null)
    or (new.source_franchise_closing_id is not null
      and new.status in ('available','withdrawn')
      and old.status is distinct from new.status)
  ) then
    raise exception 'FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'
      using errcode='P0001',
            detail='Liberação e saque de participação bloqueados até verificação da NF MobiMedical e do custo real LSX por vida.';
  end if;

  return new;
end;
$$;
revoke all on function private.eva_finance_block_unverified_franchise_wallet_credit()
  from public,anon,authenticated,service_role;
drop trigger if exists eva_finance_block_unverified_franchise_wallet_credit
  on public.eva_finance_wallet_entries;
create trigger eva_finance_block_unverified_franchise_wallet_credit
before insert or update on public.eva_finance_wallet_entries
for each row execute function private.eva_finance_block_unverified_franchise_wallet_credit();

-- Remove any legacy pending/available internal credit while preserving the
-- wallet row and its audit fields for review.
update public.eva_finance_wallet_entries
   set status='rejected',
       approval_reason=concat_ws(
         E'\n',
         nullif(trim(approval_reason),''),
         'Bloqueado: base NF MobiMedical/LSX pendente de verificação.'
       ),
       available_at=null,
       updated_at=now()
 where source_franchise_closing_id is not null
   and status in ('pending_approval','available');

-- Also prevent an already-existing franchise wallet row from entering payout flow.
create or replace function private.eva_finance_block_unverified_franchise_payout()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin
  if new.wallet_entry_id is not null and exists (
    select 1
      from public.eva_finance_wallet_entries wallet
     where wallet.id=new.wallet_entry_id
       and wallet.source_franchise_closing_id is not null
  ) then
    raise exception 'FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'
      using errcode='P0001',
            detail='Payout de participação bloqueado até verificação da NF MobiMedical e do custo real LSX por vida.';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_finance_block_unverified_franchise_payout()
  from public,anon,authenticated,service_role;

-- Keep previously requested/approved, but unpaid franchise payouts from being
-- mistaken for a verified disbursement. Already-paid history is retained.
update public.eva_finance_payouts payout
   set status='rejected',
       rejection_reason='Bloqueado: base NF MobiMedical/LSX pendente de verificação.',
       reviewed_at=now(),
       updated_at=now()
 where payout.wallet_entry_id in (
   select wallet.id
     from public.eva_finance_wallet_entries wallet
    where wallet.source_franchise_closing_id is not null
 )
   and payout.status in ('requested','approved');

drop trigger if exists eva_finance_block_unverified_franchise_payout
  on public.eva_finance_payouts;
create trigger eva_finance_block_unverified_franchise_payout
before insert or update on public.eva_finance_payouts
for each row execute function private.eva_finance_block_unverified_franchise_payout();

commit;
