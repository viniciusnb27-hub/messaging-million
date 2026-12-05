begin;

-- Frente G15 / L29 (Cruzeiro do Sul): multa, juros de mora e reajuste anual
-- da mensalidade do plano.
--
-- Atenção às palavras: aqui "tolerância" (graceDays) são os dias depois do
-- vencimento sem multa nem juros, no mesmo sentido do Flow (grace_days do
-- acordo). Não tem nada a ver com a carência da Luto (prazo até ter direito ao
-- benefício, waitingPeriods), que fica na ativação (202610200020).
--
-- 1. Multa e juros (planRules.lateCharges):
--      lateFeeBasisPoints: multa única, limitada a 200 (2%, CDC art. 52 § 1º);
--      lateInterestMonthlyBasisPoints: juros de mora ao mês, pro rata die;
--      graceDays: tolerância.
--    Pendente = 0 (não cobra multa nem juros). Gravados no acordo quando ele
--    nasce (late_fee_basis_points, grace_days e
--    terms_snapshot.lateInterestMonthlyBasisPoints, que a payment-gateway.ts
--    já lê em lateTermsFromRow). O cálculo é o do Flow
--    (app.calculate_late_charges, 0003).
-- 2. Segunda via (app_public_payment_directory_v2, a partir da 202610170022) e
--    command_create_universal_charge (a partir da 0041): acordo com
--    lateInterestMonthlyBasisPoints usa app.calculate_late_charges; os demais
--    (Flow) seguem a conta diária de antes. A cobrança local passa a gravar o
--    gateway da empresa (app.payment_gateway_for) em vez de "PAGLOG" fixo.
-- 3. Reajuste anual (planRules.annualAdjustment):
--      index (IPCA, IGPM...) com a taxa de 12 meses em public.price_index_rates,
--      ou fixedRateBasisPoints (index ausente ou "FIXED");
--      month: "CONTRACT_ANNIVERSARY" ou o número do mês (1 a 12);
--      noticeDays: aviso ao cliente antes de valer;
--      appliesTo: lista de MAINTENANCE, TELEMEDICINE e ADHESION. Pendente =
--        MAINTENANCE e TELEMEDICINE (só as mensalidades; parcela de adesão é
--        preço de venda);
--      negativeIndex: "APPLY" aplica índice negativo; qualquer outro valor
--        mantém o preço.
--    Nunca antes de 12 meses da ativação do contrato. Sem índice/percentual ou
--    sem noticeDays, não reajusta. O aviso sai pela EVA
--    (subscription.price_adjustment.notice.v1); se o aviso sair atrasado, a
--    data de valer anda para respeitar os dias de aviso. Aplicado só nas
--    mensalidades futuras (PLANNED, ou OPEN sem fatura nem pagamento) e nos
--    componentes do acordo. Registro em public.plan_price_adjustments. Roda no
--    GENERATE_INVOICES.
-- 4. public.command_set_plan_billing_rules: grava o bloco planRules da
--    empresa (recusa multa acima de 2%) e, se pedido, aplica a multa/juros
--    aos acordos que nasceram com os termos pendentes.

-- ---------------------------------------------------------------------------
-- 1. Termos de atraso do plano
-- ---------------------------------------------------------------------------

create or replace function app.plan_late_terms(target_organization_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rules jsonb := app.plan_rules(target_organization_id);
  v_fee integer := app.plan_rule_int(v_rules, array['lateCharges','lateFeeBasisPoints']);
  v_max integer := app.plan_rule_int(v_rules, array['lateCharges','legalLimits','lateFeeBasisPointsMax']);
  v_monthly integer := app.plan_rule_int(v_rules, array['lateCharges','lateInterestMonthlyBasisPoints']);
  v_grace integer := app.plan_rule_int(v_rules, array['lateCharges','graceDays']);
begin
  v_max := least(coalesce(v_max, 200), 200);
  return jsonb_build_object(
    'lateFeeBasisPoints', least(greatest(coalesce(v_fee, 0), 0), v_max),
    'lateInterestMonthlyBasisPoints', greatest(coalesce(v_monthly, 0), 0),
    'graceDays', greatest(coalesce(v_grace, 0), 0),
    'source', case
      when v_fee is null and v_monthly is null and v_grace is null then 'PENDENTE_CLIENTE'
      else 'PLAN_RULES'
    end
  );
end;
$$;

revoke all on function app.plan_late_terms(uuid) from public, anon, authenticated;
grant execute on function app.plan_late_terms(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 2. Segunda via e emissão da cobrança universal
-- ---------------------------------------------------------------------------

-- Mesma definição (colunas, ordem e filtros) da 202610170022. Só muda, no lado
-- universal, a multa e os juros de acordo com juros ao mês no terms_snapshot.
create or replace view public.app_public_payment_directory_v2
with (security_invoker = true)
as
with universal_base as (
  select
    ro.*,
    ba.customer_account_id as ba_customer_account_id,
    ba.counterparty_id as ba_counterparty_id,
    ba.number as ba_number,
    ba.agreement_kind as ba_agreement_kind,
    ba.grace_days as ba_grace_days,
    ba.late_fee_basis_points as ba_late_fee_basis_points,
    ba.daily_interest_basis_points as ba_daily_interest_basis_points,
    nullif(ba.terms_snapshot->>'lateInterestMonthlyBasisPoints', '')::integer as ba_monthly_bp,
    ba.terms_snapshot as ba_terms_snapshot,
    aa.asset_id as aa_asset_id,
    aa.agreement_type as aa_agreement_type,
    aa.organization_id as aa_organization_id,
    s.product_id as s_product_id,
    s.product_version_id as s_product_version_id,
    coalesce(adj.adjustment_cents, 0)::bigint as adj_cents
  from public.receivable_obligations ro
  join public.billing_agreements ba on ba.id = ro.billing_agreement_id
  left join public.asset_agreements aa on aa.id = ba.asset_agreement_id
  left join public.subscriptions s on s.id = ba.subscription_id
  left join lateral (
    select sum(ra.amount_cents)::bigint as adjustment_cents
    from public.receivable_adjustments ra
    where ra.receivable_obligation_id = ro.id
  ) adj on true
  where ro.status in ('OPEN','PARTIALLY_PAID','OVERDUE')
    and ba.status in ('ACTIVE','SUSPENDED')
), universal_charges as (
  select
    u.*,
    case
      when u.ba_monthly_bp is not null then lc.late_fee_cents
      when current_date > u.due_date + u.ba_grace_days
      then round(greatest(u.original_amount_cents - u.paid_amount_cents, 0) * u.ba_late_fee_basis_points / 10000.0)::bigint
      else 0::bigint
    end as calc_late_fee_cents,
    case
      when u.ba_monthly_bp is not null then lc.late_interest_cents
      when current_date > u.due_date + u.ba_grace_days
      then round(greatest(u.original_amount_cents - u.paid_amount_cents, 0)
        * u.ba_daily_interest_basis_points
        * greatest(current_date - u.due_date - u.ba_grace_days, 0) / 10000.0)::bigint
      else 0::bigint
    end as calc_interest_cents
  from universal_base u
  left join lateral app.calculate_late_charges(
    greatest(u.original_amount_cents + u.correction_cents + u.adj_cents
      - u.paid_amount_cents - u.waived_amount_cents, 0),
    u.due_date, app.organization_today(u.organization_id), u.ba_late_fee_basis_points, u.ba_monthly_bp, u.ba_grace_days
  ) lc on u.ba_monthly_bp is not null
), universal as (
  select
    'UNIVERSAL'::text as receivable_source,
    u.id as receivable_id,
    null::uuid as legacy_installment_id,
    u.id as receivable_obligation_id,
    u.organization_id,
    u.ba_customer_account_id as customer_account_id,
    u.ba_counterparty_id as counterparty_id,
    u.ba_number as agreement_number,
    u.ba_agreement_kind as agreement_type,
    coalesce(a.name, p.name, pv.name, u.ba_terms_snapshot->>'displayName', 'Contrato') as asset_name,
    u.sequence,
    u.due_date,
    u.original_amount_cents,
    u.paid_amount_cents,
    u.status,
    greatest(current_date - u.due_date, 0) as days_late,
    greatest(u.due_date - current_date, 0) as days_until_due,
    0::bigint as discount_cents,
    u.calc_late_fee_cents as late_fee_cents,
    u.calc_interest_cents as interest_cents,
    u.correction_cents + u.adj_cents as correction_cents,
    greatest(
      u.original_amount_cents + u.correction_cents + u.adj_cents
      - u.paid_amount_cents - u.waived_amount_cents,
      0
    )::bigint
    + u.calc_late_fee_cents
    + u.calc_interest_cents as updated_amount_cents,
    veh.asset_id as vehicle_asset_id,
    nullif(concat_ws(' ', nullif(btrim(veh.make), ''), nullif(btrim(veh.model), ''),
      nullif(btrim(veh."trim"), '')), '')::text as vehicle_model,
    null::integer as installment_count
  from universal_charges u
  left join public.business_assets a on a.id = u.aa_asset_id
  left join public.vehicles veh
    on u.aa_agreement_type in ('VEHICLE_SALE', 'VEHICLE_RENTAL')
    and veh.asset_id = u.aa_asset_id
    and veh.organization_id = u.aa_organization_id
  left join public.products p on p.id = u.s_product_id
  left join public.product_versions pv on pv.id = u.s_product_version_id
), legacy as (
  select
    'LEGACY_ASSET'::text as receivable_source,
    d.installment_id as receivable_id,
    d.installment_id as legacy_installment_id,
    null::uuid as receivable_obligation_id,
    d.organization_id,
    ca.id as customer_account_id,
    d.counterparty_id,
    d.agreement_number,
    d.agreement_type,
    d.asset_name,
    d.sequence,
    d.due_date,
    d.original_amount_cents,
    d.paid_amount_cents,
    d.status,
    d.days_late,
    d.days_until_due,
    d.discount_cents,
    d.late_fee_cents,
    d.interest_cents,
    d.correction_cents,
    d.updated_amount_cents,
    d.vehicle_asset_id,
    d.vehicle_model,
    d.installment_count
  from public.app_public_receivable_directory d
  join public.customer_accounts ca
    on ca.organization_id = d.organization_id and ca.counterparty_id = d.counterparty_id
)
select * from universal
union all
select * from legacy;

-- Mesma regra da 202609200041, exceto:
--   * provider = gateway da empresa (app.payment_gateway_for; sem configuração
--     continua PAGLOG);
--   * acordo com terms_snapshot.lateInterestMonthlyBasisPoints: multa e juros
--     por app.calculate_late_charges; demais acordos, conta diária de antes;
--   * acordo de assinatura: "hoje" da empresa e tipo de linha do componente
--     (ADHESION, MAINTENANCE, TELEMEDICINE).
create or replace function public.command_create_universal_charge(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_obligation public.receivable_obligations%rowtype;
  v_agreement public.billing_agreements%rowtype;
  v_account public.customer_accounts%rowtype;
  v_invoice_id uuid;
  v_invoice_item_id uuid;
  v_charge_id uuid;
  v_existing public.charges%rowtype;
  v_adjustments bigint;
  v_base bigint;
  v_days_late integer;
  v_late_fee bigint;
  v_interest bigint;
  v_total bigint;
  v_as_of date;
  v_monthly integer;
  v_calc record;
  v_component_line text;
  v_provider text;
  v_product_code text := 'GENERIC_RECEIVABLE';
  v_line_type text := 'GENERIC_RECEIVABLE';
begin
  if nullif(input->>'idempotencyKey','') is null or length(input->>'idempotencyKey') < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  if input->>'method' not in ('PIX','BOLETO') then raise exception 'invalid payment method'; end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not app.has_permission(target_org_id,'finance.write') then
    raise exception 'Finance permission required';
  end if;

  select * into v_existing from public.charges
  where organization_id=target_org_id and idempotency_key=input->>'idempotencyKey';
  if v_existing.id is not null then
    return jsonb_build_object('invoiceId',v_existing.invoice_id,'chargeId',v_existing.id,'amountCents',v_existing.amount_cents,'duplicate',true);
  end if;

  select * into v_obligation
  from public.receivable_obligations
  where id=(input->>'receivableObligationId')::uuid and organization_id=target_org_id
  for update;
  if v_obligation.id is null then raise exception 'receivable obligation not found'; end if;
  if v_obligation.status not in ('OPEN','OVERDUE','PARTIALLY_PAID') then raise exception 'receivable is not open'; end if;

  select * into v_agreement from public.billing_agreements
  where id=v_obligation.billing_agreement_id and organization_id=target_org_id;
  if v_agreement.id is null or v_agreement.status not in ('ACTIVE','SUSPENDED') then raise exception 'billing agreement unavailable'; end if;

  select * into v_account from public.customer_accounts
  where id=v_agreement.customer_account_id and organization_id=target_org_id;
  if v_account.id is null then raise exception 'customer account not found'; end if;

  v_as_of := coalesce(
    nullif(input->>'asOfDate','')::date,
    case when v_agreement.source_kind = 'SUBSCRIPTION' then app.organization_today(target_org_id) else current_date end
  );

  select coalesce(sum(amount_cents),0)::bigint into v_adjustments
  from public.receivable_adjustments where receivable_obligation_id=v_obligation.id;
  v_base := greatest(v_obligation.original_amount_cents + v_obligation.correction_cents + v_adjustments - v_obligation.paid_amount_cents - v_obligation.waived_amount_cents,0);

  v_monthly := nullif(v_agreement.terms_snapshot->>'lateInterestMonthlyBasisPoints','')::integer;
  if v_monthly is not null then
    select * into v_calc from app.calculate_late_charges(
      v_base, v_obligation.due_date, v_as_of,
      v_agreement.late_fee_basis_points, v_monthly, v_agreement.grace_days
    );
    v_days_late := v_calc.days_late;
    v_late_fee := v_calc.late_fee_cents;
    v_interest := v_calc.late_interest_cents;
  else
    v_days_late := greatest(v_as_of - v_obligation.due_date - v_agreement.grace_days,0);
    v_late_fee := case when v_days_late > 0 then round(v_base * v_agreement.late_fee_basis_points / 10000.0)::bigint else 0 end;
    v_interest := case when v_days_late > 0 then round(v_base * v_agreement.daily_interest_basis_points * v_days_late / 10000.0)::bigint else 0 end;
  end if;
  v_total := v_base + v_late_fee + v_interest;
  if v_total <= 0 then raise exception 'receivable has no open balance'; end if;

  if v_agreement.subscription_id is not null then
    select p.code into v_product_code
    from public.subscriptions s join public.products p on p.id=s.product_id
    where s.id=v_agreement.subscription_id;
    select bc.configuration->>'lineType' into v_component_line
    from public.billing_components bc where bc.id = v_obligation.billing_component_id;
    v_line_type := case
      when v_component_line in ('ADHESION','MAINTENANCE','TELEMEDICINE') then v_component_line
      when v_product_code='TELEMEDICINE' then 'TELEMEDICINE'
      else 'INSTALLMENT'
    end;
  elsif v_agreement.asset_agreement_id is not null then
    select case aa.agreement_type when 'VEHICLE_SALE' then 'VEHICLE_SALE' when 'PROPERTY_LEASE' then 'PROPERTY_RENT' else 'VEHICLE_RENT' end,
           case aa.agreement_type when 'VEHICLE_SALE' then 'SALE_INSTALLMENT' when 'PROPERTY_LEASE' then 'PROPERTY_RENT' else 'VEHICLE_RENT' end
    into v_product_code,v_line_type
    from public.asset_agreements aa where aa.id=v_agreement.asset_agreement_id;
  end if;

  if v_obligation.invoice_id is null then
    insert into public.invoices (
      organization_id,household_id,counterparty_id,customer_account_id,number,status,
      issue_date,due_date,subtotal_cents,discount_cents,interest_cents,fine_cents,total_cents,metadata
    ) values (
      target_org_id,v_account.household_id,v_account.counterparty_id,v_account.id,
      app.next_number(target_org_id,'INVOICE'),'OPEN',current_date,
      coalesce(nullif(input->>'chargeDueDate','')::date,current_date),
      v_base,0,v_interest,v_late_fee,v_total,
      jsonb_build_object('billingAgreementId',v_agreement.id,'receivableObligationId',v_obligation.id,'asOfDate',v_as_of)
    ) returning id into v_invoice_id;

    insert into public.invoice_items (
      organization_id,invoice_id,product_code,line_type,description,quantity,
      unit_amount_cents,total_amount_cents,pricing_snapshot,receivable_obligation_id
    ) values (
      target_org_id,v_invoice_id,coalesce(v_product_code,'GENERIC_RECEIVABLE'),coalesce(v_line_type,'GENERIC_RECEIVABLE'),
      concat(v_agreement.number,' — ',v_obligation.description),1,v_total,v_total,
      jsonb_build_object('baseCents',v_base,'lateFeeCents',v_late_fee,'interestCents',v_interest,'updatedAmountCents',v_total,'daysLate',v_days_late),
      v_obligation.id
    ) returning id into v_invoice_item_id;

    update public.receivable_obligations set invoice_id=v_invoice_id,invoice_item_id=v_invoice_item_id,updated_at=timezone('utc',now()) where id=v_obligation.id;
  else
    v_invoice_id := v_obligation.invoice_id;
    update public.invoices
    set issue_date=current_date,due_date=coalesce(nullif(input->>'chargeDueDate','')::date,current_date),
        subtotal_cents=v_base,discount_cents=0,interest_cents=v_interest,fine_cents=v_late_fee,total_cents=v_total,
        status=case when paid_cents>0 then 'PARTIALLY_PAID' else 'OPEN' end,
        updated_at=timezone('utc',now())
    where id=v_invoice_id and status<>'PAID';
    if not found then raise exception 'invoice already paid or unavailable'; end if;
    update public.invoice_items
    set unit_amount_cents=v_total,total_amount_cents=v_total,
        pricing_snapshot=jsonb_build_object('baseCents',v_base,'lateFeeCents',v_late_fee,'interestCents',v_interest,'updatedAmountCents',v_total,'daysLate',v_days_late)
    where receivable_obligation_id=v_obligation.id
    returning id into v_invoice_item_id;
  end if;

  select * into v_existing from public.charges
  where organization_id=target_org_id and invoice_id=v_invoice_id and method=input->>'method'
    and status in ('CREATED','REGISTERED','PENDING')
  order by created_at desc limit 1;
  if v_existing.id is not null then
    if v_existing.amount_cents=v_total then
      return jsonb_build_object('invoiceId',v_invoice_id,'chargeId',v_existing.id,'amountCents',v_total,'duplicate',true);
    end if;
    raise exception 'open charge with different amount requires reconciliation';
  end if;

  v_provider := coalesce(app.payment_gateway_for(target_org_id)->>'gateway','PAGLOG');

  insert into public.charges (
    organization_id,invoice_id,provider,idempotency_key,method,status,amount_cents,due_date
  ) values (
    target_org_id,v_invoice_id,v_provider,input->>'idempotencyKey',input->>'method','CREATED',v_total,
    coalesce(nullif(input->>'chargeDueDate','')::date,current_date)
  ) returning id into v_charge_id;

  return jsonb_build_object('invoiceId',v_invoice_id,'invoiceItemId',v_invoice_item_id,'chargeId',v_charge_id,'amountCents',v_total,'duplicate',false,'provider',v_provider);
end;
$$;

revoke all on function public.command_create_universal_charge(jsonb) from public,anon;
grant execute on function public.command_create_universal_charge(jsonb) to authenticated,service_role;

-- ---------------------------------------------------------------------------
-- 3. Reajuste anual
-- ---------------------------------------------------------------------------

-- Taxa acumulada em 12 meses de cada índice (cadastrada pela Yatta a partir da
-- fonte oficial; nada é gravado aqui). Tabela sem empresa: vale para todas.
create table if not exists public.price_index_rates (
  index_code text not null check (index_code ~ '^[A-Z0-9_]{2,20}$'),
  reference_month date not null check (extract(day from reference_month) = 1),
  twelve_month_basis_points integer not null check (twelve_month_basis_points between -10000 and 100000),
  source text not null,
  created_at timestamptz not null default timezone('utc', now()),
  primary key (index_code, reference_month)
);

alter table public.price_index_rates enable row level security;
drop policy if exists price_index_rates_read on public.price_index_rates;
create policy price_index_rates_read
on public.price_index_rates for select to authenticated using (true);
revoke all on table public.price_index_rates from public, anon, authenticated;
grant select on table public.price_index_rates to authenticated;
grant all on table public.price_index_rates to service_role;

create table if not exists public.plan_price_adjustments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  billing_agreement_id uuid not null references public.billing_agreements(id),
  subscription_id uuid references public.subscriptions(id),
  cycle integer not null check (cycle > 0),
  anniversary_date date not null,
  effective_date date not null,
  status text not null default 'AWAITING_INDEX'
    check (status in ('AWAITING_INDEX', 'NOTIFIED', 'APPLIED', 'SKIPPED')),
  index_code text,
  reference_month date,
  rate_basis_points integer,
  notice_days integer,
  applies_to text[] not null default array['MAINTENANCE', 'TELEMEDICINE'],
  notified_at timestamptz,
  applied_at timestamptz,
  components_before jsonb,
  components_after jsonb,
  obligations_updated integer not null default 0,
  reason text,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (billing_agreement_id, cycle)
);

drop trigger if exists plan_price_adjustments_touch_updated_at on public.plan_price_adjustments;
create trigger plan_price_adjustments_touch_updated_at
before update on public.plan_price_adjustments
for each row execute function app.touch_updated_at();

alter table public.plan_price_adjustments enable row level security;
drop policy if exists plan_price_adjustments_member_read on public.plan_price_adjustments;
create policy plan_price_adjustments_member_read
on public.plan_price_adjustments for select
to authenticated
using (app.is_active_member(organization_id) or app.is_platform_member(null));
revoke all on table public.plan_price_adjustments from public, anon, authenticated;
grant select on table public.plan_price_adjustments to authenticated;
grant all on table public.plan_price_adjustments to service_role;

-- Data de aniversário do ciclo N (N >= 1), nunca antes de 12 meses do início.
create or replace function app.plan_adjustment_anniversary(
  contract_start date,
  month_rule jsonb,
  target_cycle integer
)
returns date
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_first date := (contract_start + make_interval(months => 12))::date;
  v_month integer;
  v_candidate date;
begin
  if jsonb_typeof(month_rule) = 'number' and (month_rule #>> '{}') ~ '^[0-9]{1,2}$' then
    v_month := (month_rule #>> '{}')::integer;
  end if;
  if v_month between 1 and 12 then
    v_candidate := make_date(extract(year from v_first)::integer, v_month, 1);
    if v_candidate < v_first then
      v_candidate := (v_candidate + interval '1 year')::date;
    end if;
    return (v_candidate + make_interval(years => target_cycle - 1))::date;
  end if;
  -- CONTRACT_ANNIVERSARY (e o padrão): mesma data do início, a cada 12 meses.
  return (contract_start + make_interval(months => 12 * target_cycle))::date;
end;
$$;

revoke all on function app.plan_adjustment_anniversary(date, jsonb, integer) from public, anon;
grant execute on function app.plan_adjustment_anniversary(date, jsonb, integer) to authenticated, service_role;

create or replace function app.plan_apply_annual_adjustments(
  target_organization_id uuid,
  target_date date default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(target_date, app.organization_today(target_organization_id));
  v_rules jsonb := app.plan_rules(target_organization_id);
  v_index text := app.plan_rule_text(v_rules, array['annualAdjustment','index']);
  v_fixed integer := app.plan_rule_int(v_rules, array['annualAdjustment','fixedRateBasisPoints']);
  v_notice integer := app.plan_rule_int(v_rules, array['annualAdjustment','noticeDays']);
  v_month_rule jsonb := v_rules #> '{annualAdjustment,month}';
  v_negative text := app.plan_rule_text(v_rules, array['annualAdjustment','negativeIndex']);
  v_applies text[];
  v_agreement record;
  v_adjustment public.plan_price_adjustments%rowtype;
  v_cycle integer;
  v_start date;
  v_anniversary date;
  v_effective date;
  v_rate integer;
  v_reference date;
  v_before jsonb;
  v_after jsonb;
  v_updated integer;
  v_notified integer := 0;
  v_applied integer := 0;
  v_waiting integer := 0;
begin
  if (v_index is null or upper(v_index) = 'FIXED') and v_fixed is null then
    return jsonb_build_object('skipped', 'NOT_CONFIGURED', 'missing', 'index/fixedRateBasisPoints');
  end if;
  if v_notice is null or v_notice < 0 then
    return jsonb_build_object('skipped', 'NOT_CONFIGURED', 'missing', 'noticeDays');
  end if;

  if jsonb_typeof(v_rules #> '{annualAdjustment,appliesTo}') = 'array' then
    select array_agg(upper(x.value)) into v_applies
    from jsonb_array_elements_text(v_rules #> '{annualAdjustment,appliesTo}') x(value)
    where upper(x.value) in ('MAINTENANCE', 'TELEMEDICINE', 'ADHESION');
  end if;
  v_applies := coalesce(v_applies, array['MAINTENANCE', 'TELEMEDICINE']);

  for v_agreement in
    select ba.id, ba.subscription_id, ba.starts_at, s.active_at, s.status as subscription_status
    from public.billing_agreements ba
    join public.subscriptions s on s.id = ba.subscription_id
    where ba.organization_id = target_organization_id
      and ba.source_kind = 'SUBSCRIPTION'
      and ba.status = 'ACTIVE'
      and s.status in ('ACTIVE', 'WAITING_CARENCY', 'PROVISIONING', 'SUSPENDED', 'OVERDUE')
      and s.active_at is not null
    order by ba.created_at
    for update of ba skip locked
  loop
    v_start := (timezone('America/Sao_Paulo', v_agreement.active_at))::date;
    select coalesce(max(a.cycle), 0) + 1 into v_cycle
    from public.plan_price_adjustments a
    where a.billing_agreement_id = v_agreement.id and a.status in ('APPLIED', 'SKIPPED');

    select * into v_adjustment
    from public.plan_price_adjustments a
    where a.billing_agreement_id = v_agreement.id and a.cycle = v_cycle
    for update;

    v_anniversary := app.plan_adjustment_anniversary(v_start, v_month_rule, v_cycle);
    continue when v_adjustment.id is null and v_today < v_anniversary - v_notice;

    -- Taxa: índice de 12 meses do mês anterior ao aniversário (até 3 meses
    -- antes) ou o percentual fixo.
    v_rate := null;
    v_reference := null;
    if v_index is not null and upper(v_index) <> 'FIXED' then
      select r.twelve_month_basis_points, r.reference_month into v_rate, v_reference
      from public.price_index_rates r
      where r.index_code = upper(v_index)
        and r.reference_month between (date_trunc('month', v_anniversary) - interval '3 months')::date
                                  and (date_trunc('month', v_anniversary) - interval '1 month')::date
      order by r.reference_month desc
      limit 1;
    else
      v_rate := v_fixed;
    end if;
    if v_rate is not null and v_rate < 0 and coalesce(v_negative, '') <> 'APPLY' then
      v_rate := 0;
    end if;

    if v_adjustment.id is null then
      insert into public.plan_price_adjustments (
        organization_id, billing_agreement_id, subscription_id, cycle, anniversary_date, effective_date,
        status, index_code, reference_month, rate_basis_points, notice_days, applies_to
      ) values (
        target_organization_id, v_agreement.id, v_agreement.subscription_id, v_cycle, v_anniversary,
        v_anniversary, 'AWAITING_INDEX', upper(coalesce(v_index, 'FIXED')), v_reference, v_rate, v_notice, v_applies
      ) returning * into v_adjustment;
    end if;

    -- Aviso (quando a taxa é conhecida). Aviso atrasado empurra a data de valer.
    if v_adjustment.status = 'AWAITING_INDEX' then
      if v_rate is null then
        v_waiting := v_waiting + 1;
        continue;
      end if;
      v_effective := greatest(v_adjustment.anniversary_date, v_today + v_notice);
      update public.plan_price_adjustments
      set status = 'NOTIFIED', notified_at = timezone('utc', now()), effective_date = v_effective,
          rate_basis_points = v_rate, reference_month = v_reference
      where id = v_adjustment.id
      returning * into v_adjustment;

      perform app.enqueue_outbox(
        target_organization_id, 'EVA', 'subscription.price_adjustment.notice.v1',
        'subscription', v_agreement.subscription_id, v_agreement.subscription_id,
        jsonb_build_object(
          'eventType', 'subscription.price_adjustment.notice.v1',
          'subscriptionId', v_agreement.subscription_id,
          'billingAgreementId', v_agreement.id,
          'effectiveDate', v_effective,
          'indexCode', v_adjustment.index_code,
          'rateBasisPoints', v_rate,
          'noticeDays', v_notice
        )
      );
      v_notified := v_notified + 1;
    end if;

    continue when v_adjustment.status <> 'NOTIFIED' or v_today < v_adjustment.effective_date;

    -- Aplicação: componentes e mensalidades futuras ainda não cobradas.
    select coalesce(jsonb_agg(jsonb_build_object('id', bc.id, 'code', bc.code, 'amountCents', bc.amount_cents)), '[]'::jsonb)
    into v_before
    from public.billing_components bc
    where bc.billing_agreement_id = v_agreement.id
      and bc.configuration->>'lineType' = any (v_applies);

    update public.billing_components bc
    set amount_cents = app.round_half_up_div(bc.amount_cents::numeric * (10000 + v_adjustment.rate_basis_points), 10000),
        configuration = case
          when bc.configuration ? 'totalAmountCents' then bc.configuration || jsonb_build_object(
            'totalAmountCents', app.round_half_up_div(
              (bc.configuration->>'totalAmountCents')::numeric * (10000 + v_adjustment.rate_basis_points), 10000))
          else bc.configuration
        end,
        updated_at = timezone('utc', now())
    where bc.billing_agreement_id = v_agreement.id
      and bc.configuration->>'lineType' = any (v_applies)
      and bc.amount_cents is not null;

    update public.receivable_obligations ro
    set original_amount_cents = app.round_half_up_div(
          ro.original_amount_cents::numeric * (10000 + v_adjustment.rate_basis_points), 10000),
        source_snapshot = ro.source_snapshot || jsonb_build_object(
          'annualAdjustmentId', v_adjustment.id, 'amountBeforeAdjustmentCents', ro.original_amount_cents),
        updated_at = timezone('utc', now())
    from public.billing_components bc
    where bc.id = ro.billing_component_id
      and ro.billing_agreement_id = v_agreement.id
      and bc.configuration->>'lineType' = any (v_applies)
      and ro.due_date >= v_adjustment.effective_date
      and ro.paid_amount_cents = 0
      and ro.invoice_id is null
      and ro.status in ('PLANNED', 'OPEN');
    get diagnostics v_updated = row_count;

    select coalesce(jsonb_agg(jsonb_build_object('id', bc.id, 'code', bc.code, 'amountCents', bc.amount_cents)), '[]'::jsonb)
    into v_after
    from public.billing_components bc
    where bc.billing_agreement_id = v_agreement.id
      and bc.configuration->>'lineType' = any (v_applies);

    update public.plan_price_adjustments
    set status = 'APPLIED', applied_at = timezone('utc', now()),
        components_before = v_before, components_after = v_after, obligations_updated = v_updated
    where id = v_adjustment.id;

    update public.subscriptions s
    set recurring_amount_cents = coalesce((
          select sum(bc.amount_cents) from public.billing_components bc
          where bc.billing_agreement_id = v_agreement.id and bc.component_kind = 'RECURRING_FEE'
        ), s.recurring_amount_cents),
        updated_at = timezone('utc', now())
    where s.id = v_agreement.subscription_id;

    insert into public.audit_logs (
      organization_id, actor_profile_id, source, table_name, record_id, operation, old_data, new_data, metadata
    ) values (
      target_organization_id, null, 'PLAN_ANNUAL_ADJUSTMENT', 'billing_agreements', v_agreement.id::text, 'UPDATE',
      jsonb_build_object('components', v_before), jsonb_build_object('components', v_after),
      jsonb_build_object('adjustmentId', v_adjustment.id, 'rateBasisPoints', v_adjustment.rate_basis_points,
        'effectiveDate', v_adjustment.effective_date, 'obligationsUpdated', v_updated)
    );
    v_applied := v_applied + 1;
  end loop;

  return jsonb_build_object('notified', v_notified, 'applied', v_applied, 'awaitingIndex', v_waiting);
end;
$$;

revoke all on function app.plan_apply_annual_adjustments(uuid, date) from public, anon, authenticated;
grant execute on function app.plan_apply_annual_adjustments(uuid, date) to service_role;

-- Igual à 202610200010, mais o reajuste anual antes de gerar as mensalidades
-- (as novas já nascem com o valor reajustado).
create or replace function app.plan_generate_invoices(
  target_organization_id uuid,
  target_date date default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(target_date, app.organization_today(target_organization_id));
  v_sub record;
  v_schedule record;
  v_result jsonb;
  v_adjustments jsonb;
  v_agreements integer := 0;
  v_generated integer := 0;
  v_opened integer := 0;
begin
  if not app.tenant_uses_plan_jobs(target_organization_id) then
    return jsonb_build_object('agreementsCreated', 0, 'generated', 0, 'opened', 0, 'skipped', 'NOT_PLAN_TENANT');
  end if;

  for v_sub in
    select s.id
    from public.subscriptions s
    where s.organization_id = target_organization_id
      and s.status = 'PENDING_PAYMENT'
      and not exists (
        select 1 from public.billing_agreements ba
        where ba.subscription_id = s.id and ba.status <> 'CANCELLED'
      )
    order by s.created_at
  loop
    v_result := app.ensure_subscription_billing_agreement(v_sub.id);
    if coalesce((v_result->>'created')::boolean, false) then
      v_agreements := v_agreements + 1;
    end if;
  end loop;

  v_adjustments := app.plan_apply_annual_adjustments(target_organization_id, v_today);

  for v_schedule in
    select s.id, s.generation_horizon_days
    from public.billing_agreement_schedules s
    join public.billing_agreements ba on ba.id = s.billing_agreement_id
    where ba.organization_id = target_organization_id
      and ba.source_kind = 'SUBSCRIPTION'
      and ba.status = 'ACTIVE'
      and s.status = 'ACTIVE'
    order by s.created_at
    for update of s skip locked
  loop
    v_generated := v_generated + coalesce((app.generate_billing_obligations(
      v_schedule.id, v_today + least(v_schedule.generation_horizon_days, 62)
    )->>'generated')::integer, 0);
  end loop;

  v_opened := app.open_plan_obligations(target_organization_id, v_today, null);

  return jsonb_build_object(
    'agreementsCreated', v_agreements,
    'generated', v_generated,
    'opened', v_opened,
    'annualAdjustments', v_adjustments,
    'targetDate', v_today
  );
end;
$$;

revoke all on function app.plan_generate_invoices(uuid, date) from public, anon, authenticated;
grant execute on function app.plan_generate_invoices(uuid, date) to service_role;

-- ---------------------------------------------------------------------------
-- 4. Gravação do planRules
-- ---------------------------------------------------------------------------

create or replace function public.command_set_plan_billing_rules(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_actor uuid;
  v_rules jsonb := input->'rules';
  v_fee integer;
  v_revision integer;
  v_terms jsonb;
  v_synced integer := 0;
begin
  begin
    v_org := nullif(input->>'organizationId', '')::uuid;
    v_actor := nullif(input->>'actorProfileId', '')::uuid;
  exception when invalid_text_representation then
    raise exception 'campos inválidos.' using errcode = '22023';
  end;
  if v_org is null then
    raise exception 'organizationId é obrigatório.' using errcode = '22023';
  end if;

  if coalesce(auth.role(), '') = 'service_role' then
    if v_actor is null then
      raise exception 'actorProfileId é obrigatório.' using errcode = '22023';
    end if;
  else
    if auth.uid() is null or (v_actor is not null and v_actor <> auth.uid()) then
      raise exception 'permissão negada.' using errcode = '42501';
    end if;
    v_actor := auth.uid();
  end if;
  if not app.tenant_uses_plan_jobs(v_org) then
    raise exception 'permissão negada: módulo de planos não habilitado.' using errcode = '42501';
  end if;
  if not app.profile_has_permission(v_actor, v_org, 'admin.full') then
    raise exception 'permissão negada.' using errcode = '42501';
  end if;

  if v_rules is null or jsonb_typeof(v_rules) <> 'object' then
    raise exception 'planRules inválido.' using errcode = '22023';
  end if;
  if pg_column_size(v_rules) > 262144 then
    raise exception 'planRules grande demais.' using errcode = '22023';
  end if;
  v_fee := app.plan_rule_int(v_rules, array['lateCharges','lateFeeBasisPoints']);
  if v_fee is not null and (v_fee < 0 or v_fee > 200) then
    raise exception 'multa acima de 2%% não é permitida (CDC art. 52).' using errcode = '22023';
  end if;
  if app.plan_rule_int(v_rules, array['lateCharges','lateInterestMonthlyBasisPoints']) < 0
     or app.plan_rule_int(v_rules, array['lateCharges','graceDays']) < 0 then
    raise exception 'juros e tolerância não podem ser negativos.' using errcode = '22023';
  end if;

  insert into public.plan_billing_rules (organization_id, rules, revision, source, updated_by)
  values (v_org, v_rules, 1, coalesce(nullif(input->>'source', ''), 'config/luto-cruzeiro/business-rules.v1.json#planRules'), v_actor)
  on conflict (organization_id) do update
  set rules = excluded.rules,
      revision = public.plan_billing_rules.revision + 1,
      source = excluded.source,
      updated_by = excluded.updated_by
  returning revision into v_revision;

  -- Acordos que nasceram sem multa/juros por falta de resposta do cliente.
  if coalesce((input->>'applyLateTermsToPendingAgreements')::boolean, false) then
    v_terms := app.plan_late_terms(v_org);
    if v_terms->>'source' = 'PLAN_RULES' then
      update public.billing_agreements ba
      set late_fee_basis_points = (v_terms->>'lateFeeBasisPoints')::integer,
          grace_days = (v_terms->>'graceDays')::integer,
          daily_interest_basis_points = 0,
          terms_snapshot = ba.terms_snapshot || jsonb_build_object(
            'lateInterestMonthlyBasisPoints', (v_terms->>'lateInterestMonthlyBasisPoints')::integer,
            'lateTermsSource', 'PLAN_RULES',
            'lateTermsRevision', v_revision
          ),
          updated_at = timezone('utc', now())
      where ba.organization_id = v_org
        and ba.source_kind = 'SUBSCRIPTION'
        and ba.status in ('ACTIVE', 'SUSPENDED')
        and coalesce(ba.terms_snapshot->>'lateTermsSource', 'PENDENTE_CLIENTE') = 'PENDENTE_CLIENTE';
      get diagnostics v_synced = row_count;
    end if;
  end if;

  insert into public.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    v_org, v_actor, 'PLAN_RULES', 'plan_billing_rules', v_org::text, 'UPDATE',
    jsonb_build_object('revision', v_revision),
    jsonb_build_object('agreementsSynced', v_synced)
  );

  return jsonb_build_object('organizationId', v_org, 'revision', v_revision, 'agreementsSynced', v_synced);
end;
$$;

revoke all on function public.command_set_plan_billing_rules(jsonb) from public, anon;
grant execute on function public.command_set_plan_billing_rules(jsonb) to authenticated, service_role;

commit;
