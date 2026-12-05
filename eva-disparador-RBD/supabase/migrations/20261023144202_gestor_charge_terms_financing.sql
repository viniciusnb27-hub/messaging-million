-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170003_charge_terms_financing.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente 6 (docs/28_FLOW_CELOMAR_CONTRATOS.md, seção 2): juros e taxas são
-- definidos no cadastro da venda, locação ou cobrança e ficam gravados como
-- snapshot imutável no plano de recebíveis.
--
-- Paridade com packages/domain/src/financing.ts:
--   gestor_private.price_payment_cents         <-> pricePaymentCents
--   gestor_private.build_installment_schedule  <-> buildInstallmentSchedule
--   gestor_private.calculate_late_charges      <-> calculateLateCharges
-- Golden tests: config/golden-tests/financing-price.json, verificados pelo
-- pgTAP (supabase/tests/005_financing_price_golden.test.sql) e pelo vitest
-- (packages/domain/tests/financing-golden.test.ts).
--
-- Compatibilidade: planos existentes ficam em late_interest_mode
-- 'DAILY_SIMPLE' e continuam usando daily_interest_basis_points com a regra
-- antiga. Planos novos usam 'MONTHLY_PRO_RATA' (multa única + mora mensal pro
-- rata die), exceto quando um cliente antigo envia apenas
-- dailyInterestBasisPoints > 0.

-- ---------------------------------------------------------------------------
-- 1. Termos no plano de recebíveis e divisão principal/juros por parcela
-- ---------------------------------------------------------------------------

-- Nome do contrato (docs/28): earlyPaymentDiscountBasisPoints. A coluna antiga
-- só era usada por funções redefinidas nesta migration.
alter table gestor.receivable_plans
  rename column early_discount_basis_points to early_payment_discount_basis_points;

alter table gestor.receivable_plans
  add column if not exists financing_monthly_rate_basis_points integer not null default 0,
  add column if not exists amortization_method text not null default 'LINEAR',
  add column if not exists late_interest_monthly_basis_points integer not null default 0,
  add column if not exists late_interest_mode text not null default 'DAILY_SIMPLE',
  add column if not exists charge_terms_locked_at timestamptz;

-- Linhas existentes ficam com charge_terms_locked_at nulo (sem trava); toda
-- linha nova nasce travada, inclusive as criadas por outros caminhos.
alter table gestor.receivable_plans
  alter column charge_terms_locked_at set default timezone('utc', now());

alter table gestor.receivable_plans
  add constraint receivable_plans_financing_rate_range
    check (financing_monthly_rate_basis_points between 0 and 2000),
  add constraint receivable_plans_amortization_method_check
    check (amortization_method in ('PRICE', 'LINEAR')),
  add constraint receivable_plans_financing_requires_monthly_price_sale
    check (
      financing_monthly_rate_basis_points = 0
      or (
        amortization_method = 'PRICE'
        and frequency = 'MONTHLY'
        and schedule_type = 'VEHICLE_SALE'
      )
    ),
  add constraint receivable_plans_late_interest_monthly_range
    check (late_interest_monthly_basis_points between 0 and 2000),
  add constraint receivable_plans_late_interest_mode_check
    check (late_interest_mode in ('DAILY_SIMPLE', 'MONTHLY_PRO_RATA')),
  add constraint receivable_plans_late_interest_mode_consistency
    check (
      (late_interest_mode = 'MONTHLY_PRO_RATA' and daily_interest_basis_points = 0)
      or (late_interest_mode = 'DAILY_SIMPLE' and late_interest_monthly_basis_points = 0)
    );

comment on column gestor.receivable_plans.financing_monthly_rate_basis_points is
  'Juros do parcelamento ao mês (bp). Só em venda com frequência MONTHLY e Tabela Price.';
comment on column gestor.receivable_plans.amortization_method is
  'PRICE (com juros) ou LINEAR (divide o principal sem juros).';
comment on column gestor.receivable_plans.late_interest_monthly_basis_points is
  'Juros de mora ao mês (bp), pro rata die (dias/30), quando late_interest_mode = MONTHLY_PRO_RATA.';
comment on column gestor.receivable_plans.late_interest_mode is
  'DAILY_SIMPLE: regra legada com daily_interest_basis_points. MONTHLY_PRO_RATA: calculateLateCharges do domínio.';
comment on column gestor.receivable_plans.charge_terms_locked_at is
  'Momento em que os termos de cobrança viraram snapshot imutável. Nulo apenas em planos anteriores a 202610170003.';

alter table gestor.receivable_installments
  add column if not exists principal_cents bigint,
  add column if not exists interest_cents bigint not null default 0;

-- Backfill sem mexer em updated_at das parcelas existentes.
alter table gestor.receivable_installments
  disable trigger receivable_installments_touch_updated_at;
update gestor.receivable_installments
set principal_cents = original_amount_cents
where principal_cents is null;
alter table gestor.receivable_installments
  enable trigger receivable_installments_touch_updated_at;

alter table gestor.receivable_installments
  alter column principal_cents set not null,
  add constraint receivable_installments_interest_nonnegative
    check (interest_cents >= 0),
  add constraint receivable_installments_principal_interest_sum
    check (principal_cents + interest_cents = original_amount_cents);

comment on column gestor.receivable_installments.principal_cents is
  'Amortização do principal contida em original_amount_cents.';
comment on column gestor.receivable_installments.interest_cents is
  'Juros do parcelamento contidos em original_amount_cents (não confundir com mora).';

-- Inserções que não informam a divisão (locações, gerador recorrente) ficam
-- com principal = valor original e juros 0.
create or replace function gestor_private.fill_receivable_installment_split()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  new.interest_cents := coalesce(new.interest_cents, 0);
  if tg_op = 'INSERT' then
    new.principal_cents := coalesce(
      new.principal_cents,
      new.original_amount_cents - new.interest_cents
    );
  elsif new.original_amount_cents is distinct from old.original_amount_cents
     and new.principal_cents is not distinct from old.principal_cents
     and new.interest_cents = 0 then
    new.principal_cents := new.original_amount_cents;
  end if;
  return new;
end;
$$;

drop trigger if exists receivable_installments_charge_split on gestor.receivable_installments;
create trigger receivable_installments_charge_split
before insert or update of original_amount_cents, principal_cents, interest_cents
on gestor.receivable_installments
for each row execute function gestor_private.fill_receivable_installment_split();

-- Snapshot imutável: renegociação cria novo plano.
create or replace function gestor_private.guard_receivable_plan_charge_terms()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  if old.charge_terms_locked_at is null then
    return new;
  end if;
  if new.charge_terms_locked_at is distinct from old.charge_terms_locked_at
     or new.financing_monthly_rate_basis_points is distinct from old.financing_monthly_rate_basis_points
     or new.amortization_method is distinct from old.amortization_method
     or new.late_fee_basis_points is distinct from old.late_fee_basis_points
     or new.late_interest_monthly_basis_points is distinct from old.late_interest_monthly_basis_points
     or new.late_interest_mode is distinct from old.late_interest_mode
     or new.daily_interest_basis_points is distinct from old.daily_interest_basis_points
     or new.grace_days is distinct from old.grace_days
     or new.early_payment_discount_basis_points is distinct from old.early_payment_discount_basis_points
     or new.early_discount_days_before_due is distinct from old.early_discount_days_before_due then
    raise exception 'Termos de cobrança do plano são imutáveis (incompatível alterar após o cadastro); renegocie criando um novo plano.'
      using errcode = '55000';
  end if;
  return new;
end;
$$;

drop trigger if exists receivable_plans_charge_terms_guard on gestor.receivable_plans;
create trigger receivable_plans_charge_terms_guard
before update on gestor.receivable_plans
for each row execute function gestor_private.guard_receivable_plan_charge_terms();

-- ---------------------------------------------------------------------------
-- 2. Funções puras de paridade com financing.ts
-- ---------------------------------------------------------------------------

-- roundHalfUp(numerator, denominator) de financing.ts. div/mod do Postgres
-- truncam em direção a zero como BigInt, então o resultado é idêntico também
-- para numeradores negativos.
create or replace function gestor_private.round_half_up_div(numerator numeric, denominator numeric)
returns bigint
language sql
immutable
strict
parallel safe
set search_path = pg_catalog
as $$
  select (
    div(numerator, denominator)
    + case when mod(numerator, denominator) * 2 >= denominator then 1 else 0 end
  )::bigint;
$$;

-- Math.round do JavaScript (empate vai para +infinito). round(double
-- precision) do Postgres usa rint (empate para o par), por isso não serve.
create or replace function gestor_private.js_math_round(value double precision)
returns double precision
language sql
immutable
strict
parallel safe
set search_path = pg_catalog
as $$
  select case
    when ceil(value) - 0.5::double precision > value then ceil(value) - 1::double precision
    else ceil(value)
  end;
$$;

-- pricePaymentCents: mesma sequência de operações IEEE 754 do TypeScript
-- (rate = bp / 10000; factor = rate / (1 - (1 + rate)^-n);
-- round(P * factor * 1e6) em micro-centavos; roundHalfUp para centavos).
create or replace function gestor_private.price_payment_cents(
  p_principal_cents bigint,
  p_monthly_rate_basis_points integer,
  p_installment_count integer
)
returns bigint
language plpgsql
immutable
strict
parallel safe
set search_path = pg_catalog, gestor_private
as $$
declare
  v_rate double precision;
  v_factor double precision;
  v_scaled bigint;
begin
  if p_installment_count <= 0 then
    raise exception 'installmentCount inválido: deve ser um inteiro positivo.'
      using errcode = '22023';
  end if;
  if p_monthly_rate_basis_points = 0 then
    return gestor_private.round_half_up_div(p_principal_cents, p_installment_count);
  end if;
  v_rate := p_monthly_rate_basis_points::double precision / 10000::double precision;
  v_factor := v_rate / (
    1::double precision
    - power(1::double precision + v_rate, (-p_installment_count)::double precision)
  );
  v_scaled := gestor_private.js_math_round(
    p_principal_cents::double precision * v_factor * 1000000::double precision
  )::bigint;
  return gestor_private.round_half_up_div(v_scaled, 1000000);
end;
$$;

-- buildInstallmentSchedule. Datas mensais com date + interval 'n months'
-- (fixa no último dia do mês), como addMonths do TypeScript.
create or replace function gestor_private.build_installment_schedule(
  p_principal_cents bigint,
  p_installment_count integer,
  p_first_due_date date,
  p_frequency text,
  p_financing_monthly_rate_basis_points integer,
  p_amortization_method text
)
returns table (
  sequence integer,
  due_date date,
  amount_cents bigint,
  principal_cents bigint,
  interest_cents bigint,
  balance_after_cents bigint
)
language plpgsql
immutable
parallel safe
set search_path = pg_catalog, gestor_private
as $$
declare
  v_rate integer := coalesce(p_financing_monthly_rate_basis_points, 0);
  v_method text := coalesce(p_amortization_method, 'LINEAR');
  v_balance bigint := p_principal_cents;
  v_base bigint;
  v_remainder bigint;
  v_payment bigint;
  v_interest bigint;
  v_principal bigint;
  v_amount bigint;
  v_index integer;
begin
  if p_principal_cents is null or p_principal_cents <= 0 then
    raise exception 'Valor financiado inválido: deve ser positivo.' using errcode = '22023';
  end if;
  if p_installment_count is null or p_installment_count <= 0 then
    raise exception 'installmentCount inválido: deve ser um inteiro positivo.' using errcode = '22023';
  end if;
  if p_first_due_date is null then
    raise exception 'firstDueDate inválida.' using errcode = '22023';
  end if;
  if p_frequency is null or p_frequency not in ('ONCE', 'DAILY', 'WEEKLY', 'MONTHLY') then
    raise exception 'frequency inválida.' using errcode = '22023';
  end if;
  if p_frequency = 'ONCE' and p_installment_count <> 1 then
    raise exception 'Frequência ONCE exige uma parcela (installmentCount inválido).' using errcode = '22023';
  end if;
  if v_method not in ('PRICE', 'LINEAR') then
    raise exception 'amortizationMethod inválido.' using errcode = '22023';
  end if;
  if v_rate < 0 or v_rate > 2000 then
    raise exception 'financingMonthlyRateBasisPoints inválido: use de 0 a 2000.' using errcode = '22023';
  end if;
  if v_rate > 0 and (v_method <> 'PRICE' or p_frequency <> 'MONTHLY') then
    raise exception 'Juros de parcelamento exigem Tabela Price e frequência mensal (termos inválidos).'
      using errcode = '22023';
  end if;

  if v_rate = 0 then
    -- Sem juros: divide o principal; o resto vai para a primeira parcela.
    v_base := p_principal_cents / p_installment_count;
    v_remainder := p_principal_cents % p_installment_count;
  else
    v_payment := gestor_private.price_payment_cents(p_principal_cents, v_rate, p_installment_count);
  end if;

  for v_index in 0 .. p_installment_count - 1 loop
    if v_rate = 0 then
      v_amount := case when v_index = 0 then v_base + v_remainder else v_base end;
      v_interest := 0;
      v_principal := v_amount;
    else
      v_interest := gestor_private.round_half_up_div(v_balance::numeric * v_rate, 10000);
      if v_index = p_installment_count - 1 then
        v_principal := v_balance;
        v_amount := v_balance + v_interest;
      else
        v_principal := v_payment - v_interest;
        v_amount := v_payment;
      end if;
    end if;
    v_balance := v_balance - v_principal;

    sequence := v_index + 1;
    due_date := case p_frequency
      when 'MONTHLY' then (p_first_due_date + make_interval(months => v_index))::date
      when 'WEEKLY' then p_first_due_date + v_index * 7
      when 'DAILY' then p_first_due_date + v_index
      else p_first_due_date
    end;
    amount_cents := v_amount;
    principal_cents := v_principal;
    interest_cents := v_interest;
    balance_after_cents := v_balance;
    return next;
  end loop;
end;
$$;

-- calculateLateCharges: multa única e mora pro rata die sobre o valor
-- informado; dentro da carência não há encargos; depois dela, contam desde o
-- vencimento.
create or replace function gestor_private.calculate_late_charges(
  p_original_amount_cents bigint,
  p_due_date date,
  p_reference_date date,
  p_late_fee_basis_points integer,
  p_late_interest_monthly_basis_points integer,
  p_grace_days integer
)
returns table (
  days_late integer,
  late_fee_cents bigint,
  late_interest_cents bigint,
  total_cents bigint
)
language sql
immutable
parallel safe
set search_path = pg_catalog, gestor_private
as $$
  with delay as (
    select greatest(0, p_reference_date - p_due_date)::integer as days
  ),
  charges as (
    select
      d.days,
      case
        when d.days = 0 or d.days <= coalesce(p_grace_days, 0) then 0::bigint
        else gestor_private.round_half_up_div(
          p_original_amount_cents::numeric * coalesce(p_late_fee_basis_points, 0),
          10000
        )
      end as fee,
      case
        when d.days = 0 or d.days <= coalesce(p_grace_days, 0) then 0::bigint
        else gestor_private.round_half_up_div(
          p_original_amount_cents::numeric
            * coalesce(p_late_interest_monthly_basis_points, 0)
            * d.days,
          300000
        )
      end as interest
    from delay d
  )
  select
    c.days,
    c.fee,
    c.interest,
    (p_original_amount_cents + c.fee + c.interest)::bigint
  from charges c;
$$;

-- ---------------------------------------------------------------------------
-- 3. Leitura e validação dos termos recebidos pelos comandos
-- ---------------------------------------------------------------------------

create or replace function gestor_private.charge_term_integer(
  input jsonb,
  field text,
  min_value integer,
  max_value integer
)
returns integer
language plpgsql
immutable
set search_path = pg_catalog
as $$
declare
  v_raw text;
  v_value integer;
begin
  if input is null
     or not (input ? field)
     or jsonb_typeof(input -> field) = 'null' then
    return null;
  end if;
  if jsonb_typeof(input -> field) not in ('number', 'string') then
    raise exception '% inválido: informe um inteiro entre % e %.', field, min_value, max_value
      using errcode = '22023';
  end if;
  v_raw := btrim(input ->> field);
  if v_raw = '' then
    return null;
  end if;
  if v_raw !~ '^[0-9]{1,9}$' then
    raise exception '% inválido: informe um inteiro entre % e %.', field, min_value, max_value
      using errcode = '22023';
  end if;
  v_value := v_raw::integer;
  if v_value < min_value or v_value > max_value then
    raise exception '% inválido: informe um inteiro entre % e %.', field, min_value, max_value
      using errcode = '22023';
  end if;
  return v_value;
end;
$$;

-- Normaliza os termos de docs/28 seção 2 a partir do input do comando.
-- p_allow_financing = true só para venda; locação usa juros de parcelamento 0.
-- p_frequency é a frequência efetiva do cronograma ('ONCE' para venda à vista).
create or replace function gestor_private.resolve_charge_terms(
  input jsonb,
  p_frequency text,
  p_allow_financing boolean
)
returns jsonb
language plpgsql
immutable
set search_path = pg_catalog, gestor_private
as $$
declare
  v_rate integer;
  v_contract_rate integer;
  v_method text;
  v_late_fee integer;
  v_monthly integer;
  v_daily integer;
  v_mode text;
  v_grace integer;
  v_discount integer;
  v_legacy_discount integer;
  v_discount_days integer;
begin
  v_rate := gestor_private.charge_term_integer(input, 'financingMonthlyRateBasisPoints', 0, 2000);
  v_contract_rate := gestor_private.charge_term_integer(input, 'contractInterestBasisPoints', 0, 2000);
  if v_contract_rate is not null and v_contract_rate <> coalesce(v_rate, 0) then
    raise exception 'contractInterestBasisPoints incompatível com financingMonthlyRateBasisPoints; envie só financingMonthlyRateBasisPoints.'
      using errcode = '22023';
  end if;
  v_rate := coalesce(v_rate, 0);

  v_method := upper(nullif(btrim(input ->> 'amortizationMethod'), ''));
  if v_method is not null and v_method not in ('PRICE', 'LINEAR') then
    raise exception 'amortizationMethod inválido: use PRICE ou LINEAR.' using errcode = '22023';
  end if;
  v_method := coalesce(v_method, case when v_rate > 0 then 'PRICE' else 'LINEAR' end);
  if v_method = 'LINEAR' and v_rate <> 0 then
    raise exception 'Juros de parcelamento exigem amortizationMethod PRICE (LINEAR inválido com juros).'
      using errcode = '22023';
  end if;

  if not p_allow_financing then
    if v_rate <> 0 then
      raise exception 'financingMonthlyRateBasisPoints inválido: locação usa juros de parcelamento 0.'
        using errcode = '22023';
    end if;
    if v_method <> 'LINEAR' then
      raise exception 'amortizationMethod inválido: locação usa LINEAR.' using errcode = '22023';
    end if;
  elsif v_rate > 0 and coalesce(p_frequency, '') <> 'MONTHLY' then
    raise exception 'Juros de parcelamento só valem para venda parcelada mensal (frequency inválida).'
      using errcode = '22023';
  end if;

  v_late_fee := coalesce(gestor_private.charge_term_integer(input, 'lateFeeBasisPoints', 0, 10000), 0);
  v_monthly := gestor_private.charge_term_integer(input, 'lateInterestMonthlyBasisPoints', 0, 2000);
  v_daily := gestor_private.charge_term_integer(input, 'dailyInterestBasisPoints', 0, 10000);
  if v_monthly is not null and coalesce(v_daily, 0) <> 0 then
    raise exception 'dailyInterestBasisPoints incompatível com lateInterestMonthlyBasisPoints; informe só lateInterestMonthlyBasisPoints.'
      using errcode = '22023';
  end if;
  v_mode := case
    when v_monthly is null and coalesce(v_daily, 0) > 0 then 'DAILY_SIMPLE'
    else 'MONTHLY_PRO_RATA'
  end;

  v_grace := coalesce(gestor_private.charge_term_integer(input, 'graceDays', 0, 90), 0);

  v_discount := gestor_private.charge_term_integer(input, 'earlyPaymentDiscountBasisPoints', 0, 10000);
  v_legacy_discount := gestor_private.charge_term_integer(input, 'earlyDiscountBasisPoints', 0, 10000);
  if v_discount is not null and v_legacy_discount is not null
     and v_discount <> v_legacy_discount then
    raise exception 'earlyDiscountBasisPoints incompatível com earlyPaymentDiscountBasisPoints; envie só earlyPaymentDiscountBasisPoints.'
      using errcode = '22023';
  end if;
  v_discount := coalesce(v_discount, v_legacy_discount, 0);
  v_discount_days := coalesce(
    gestor_private.charge_term_integer(input, 'earlyDiscountDaysBeforeDue', 0, 365),
    0
  );

  return jsonb_build_object(
    'financingMonthlyRateBasisPoints', v_rate,
    'amortizationMethod', v_method,
    'lateFeeBasisPoints', v_late_fee,
    'lateInterestMonthlyBasisPoints',
      case when v_mode = 'MONTHLY_PRO_RATA' then coalesce(v_monthly, 0) else 0 end,
    'lateInterestMode', v_mode,
    'dailyInterestBasisPoints', case when v_mode = 'DAILY_SIMPLE' then v_daily else 0 end,
    'graceDays', v_grace,
    'earlyPaymentDiscountBasisPoints', v_discount,
    'earlyDiscountDaysBeforeDue', v_discount_days
  );
end;
$$;

-- Termos efetivos de um plano no formato ChargeTerms (camelCase). Para planos
-- legados (DAILY_SIMPLE), lateInterestMonthlyBasisPoints traz o equivalente
-- mensal (diária x 30) para uso nos campos nativos de mora do gateway.
-- Security invoker: respeita RLS de receivable_plans.
create or replace function gestor_private.receivable_plan_charge_terms(target_receivable_plan_id uuid)
returns jsonb
language sql
stable
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
  select jsonb_build_object(
    'financingMonthlyRateBasisPoints', p.financing_monthly_rate_basis_points,
    'amortizationMethod', p.amortization_method,
    'lateFeeBasisPoints', p.late_fee_basis_points,
    'lateInterestMonthlyBasisPoints', case
      when p.late_interest_mode = 'MONTHLY_PRO_RATA' then p.late_interest_monthly_basis_points
      else p.daily_interest_basis_points * 30
    end,
    'graceDays', p.grace_days,
    'earlyPaymentDiscountBasisPoints', p.early_payment_discount_basis_points,
    'earlyDiscountDaysBeforeDue', p.early_discount_days_before_due,
    'lateInterestMode', p.late_interest_mode,
    'dailyInterestBasisPoints', p.daily_interest_basis_points,
    'lockedAt', p.charge_terms_locked_at
  )
  from gestor.receivable_plans p
  where p.id = target_receivable_plan_id;
$$;

-- create-charge: os termos já foram definidos no cadastro do plano. Campos
-- enviados na cobrança são validados e precisam coincidir com o snapshot.
create or replace function gestor_private.assert_charge_terms_match_plan(
  target_receivable_plan_id uuid,
  input jsonb
)
returns jsonb
language plpgsql
stable
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
declare
  v_plan gestor.receivable_plans%rowtype;
  v_method text;
  v_value integer;
  v_field text;
  v_expected integer;
begin
  select * into v_plan from gestor.receivable_plans where id = target_receivable_plan_id;
  if v_plan.id is null then
    raise exception 'receivable plan not found';
  end if;

  v_method := upper(nullif(btrim(input ->> 'amortizationMethod'), ''));
  if v_method is not null and v_method not in ('PRICE', 'LINEAR') then
    raise exception 'amortizationMethod inválido: use PRICE ou LINEAR.' using errcode = '22023';
  end if;
  if v_method is not null and v_method <> v_plan.amortization_method then
    raise exception 'amortizationMethod incompatível com o plano de recebíveis: os termos são definidos no cadastro; renegocie para alterar.'
      using errcode = '22023';
  end if;

  foreach v_field in array array[
    'financingMonthlyRateBasisPoints',
    'lateFeeBasisPoints',
    'lateInterestMonthlyBasisPoints',
    'dailyInterestBasisPoints',
    'graceDays',
    'earlyPaymentDiscountBasisPoints',
    'earlyDiscountBasisPoints'
  ] loop
    v_value := gestor_private.charge_term_integer(
      input,
      v_field,
      0,
      case
        when v_field in ('financingMonthlyRateBasisPoints', 'lateInterestMonthlyBasisPoints') then 2000
        when v_field = 'graceDays' then 90
        else 10000
      end
    );
    continue when v_value is null;
    v_expected := case v_field
      when 'financingMonthlyRateBasisPoints' then v_plan.financing_monthly_rate_basis_points
      when 'lateFeeBasisPoints' then v_plan.late_fee_basis_points
      when 'lateInterestMonthlyBasisPoints' then v_plan.late_interest_monthly_basis_points
      when 'dailyInterestBasisPoints' then v_plan.daily_interest_basis_points
      when 'graceDays' then v_plan.grace_days
      else v_plan.early_payment_discount_basis_points
    end;
    if v_value <> v_expected then
      raise exception '% incompatível com o plano de recebíveis: os termos são definidos no cadastro; renegocie para alterar.', v_field
        using errcode = '22023';
    end if;
  end loop;

  return gestor_private.receivable_plan_charge_terms(v_plan.id);
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Geração do cronograma com Tabela Price
-- ---------------------------------------------------------------------------

create or replace function gestor_private.generate_receivable_installments(
  target_receivable_plan_id uuid
)
returns integer
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_plan gestor.receivable_plans%rowtype;
  v_count integer;
begin
  select *
  into v_plan
  from gestor.receivable_plans
  where id = target_receivable_plan_id
  for update;

  if not found then
    raise exception 'receivable plan not found';
  end if;

  if exists (
    select 1
    from gestor.receivable_installments ri
    where ri.receivable_plan_id = target_receivable_plan_id
  ) then
    return (
      select count(*)::integer
      from gestor.receivable_installments ri
      where ri.receivable_plan_id = target_receivable_plan_id
    );
  end if;

  v_count := coalesce(v_plan.installment_count, 1);

  insert into gestor.receivable_installments (
    organization_id,
    receivable_plan_id,
    sequence,
    due_date,
    original_amount_cents,
    principal_cents,
    interest_cents,
    status
  )
  select
    v_plan.organization_id,
    v_plan.id,
    s.sequence,
    s.due_date,
    s.amount_cents,
    s.principal_cents,
    s.interest_cents,
    case when v_plan.status = 'ACTIVE' then 'OPEN' else 'PLANNED' end
  from gestor_private.build_installment_schedule(
    v_plan.principal_cents,
    v_count,
    v_plan.first_due_date,
    v_plan.frequency,
    v_plan.financing_monthly_rate_basis_points,
    v_plan.amortization_method
  ) s
  order by s.sequence;

  return v_count;
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Valor atualizado (segunda via e backoffice)
-- ---------------------------------------------------------------------------

-- Mesma assinatura de 202609200016 (views dependem dela). Planos
-- MONTHLY_PRO_RATA usam gestor_private.calculate_late_charges sobre o saldo em aberto;
-- days_late passa a ser dias corridos desde o vencimento (daysLate do
-- domínio) e o desconto vale só até o vencimento menos
-- early_discount_days_before_due. Planos DAILY_SIMPLE mantêm exatamente a
-- regra antiga.
create or replace function gestor_private.calculate_receivable_amount(
  target_installment_id uuid,
  as_of_date date default current_date
)
returns table (
  principal_balance_cents bigint,
  days_late integer,
  days_until_due integer,
  discount_cents bigint,
  late_fee_cents bigint,
  interest_cents bigint,
  correction_cents bigint,
  updated_amount_cents bigint
)
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  with source as (
    select
      greatest(i.original_amount_cents - i.paid_amount_cents, 0)::bigint as principal,
      i.correction_cents as correction,
      i.due_date as due,
      p.late_fee_basis_points as fee_bp,
      p.daily_interest_basis_points as daily_bp,
      p.late_interest_monthly_basis_points as monthly_bp,
      p.late_interest_mode as mode,
      p.grace_days as grace,
      p.early_payment_discount_basis_points as discount_bp,
      p.early_discount_days_before_due as discount_days
    from gestor.receivable_installments i
    join gestor.receivable_plans p on p.id = i.receivable_plan_id
    where i.id = target_installment_id
  ),
  amounts as (
    select
      s.principal,
      s.correction,
      greatest(s.due - as_of_date, 0)::integer as until_due,
      case
        when s.mode = 'MONTHLY_PRO_RATA' then lc.days_late
        else greatest((as_of_date - s.due) - s.grace, 0)::integer
      end as late_days,
      case
        when s.mode = 'MONTHLY_PRO_RATA' then
          case
            when s.principal > 0
              and s.discount_bp > 0
              and as_of_date <= s.due - s.discount_days
            then gestor_private.round_half_up_div(s.principal::numeric * s.discount_bp, 10000)
            else 0::bigint
          end
        else
          case
            when s.principal > 0
              and greatest(s.due - as_of_date, 0) >= s.discount_days
              and s.discount_bp > 0
            then round((s.principal::numeric * s.discount_bp::numeric) / 10000)::bigint
            else 0::bigint
          end
      end as discount,
      case
        when s.mode = 'MONTHLY_PRO_RATA' then lc.late_fee_cents
        when greatest((as_of_date - s.due) - s.grace, 0) > 0 then
          round((s.principal::numeric * s.fee_bp::numeric) / 10000)::bigint
        else 0::bigint
      end as late_fee,
      case
        when s.mode = 'MONTHLY_PRO_RATA' then lc.late_interest_cents
        when greatest((as_of_date - s.due) - s.grace, 0) > 0 then
          round(
            (
              s.principal::numeric
              * s.daily_bp::numeric
              * greatest((as_of_date - s.due) - s.grace, 0)::numeric
            ) / 10000
          )::bigint
        else 0::bigint
      end as interest
    from source s
    cross join lateral gestor_private.calculate_late_charges(
      s.principal,
      s.due,
      as_of_date,
      s.fee_bp,
      s.monthly_bp,
      s.grace
    ) lc
  )
  select
    a.principal,
    a.late_days,
    a.until_due,
    a.discount,
    a.late_fee,
    a.interest,
    a.correction,
    greatest(a.principal + a.late_fee + a.interest + a.correction - a.discount, 0)::bigint
  from amounts a;
$$;

-- ---------------------------------------------------------------------------
-- 6. Comandos de cadastro (redefinem 202609200021 aceitando os termos)
-- ---------------------------------------------------------------------------

create or replace function gestor.command_create_vehicle_sale(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_vehicle_sale';
  v_idempotency_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_agreement_id uuid;
  v_contract_id uuid;
  v_plan_id uuid;
  v_number text;
  v_contract_number text;
  v_sale_mode text := input->>'saleMode';
  v_sale_price bigint := (input->>'salePriceCents')::bigint;
  v_down_payment bigint := coalesce(nullif(input->>'downPaymentCents', '')::bigint, 0);
  -- A tela (Frente 7) não envia receivablePrincipalCents: principal = preço - entrada.
  v_principal bigint := coalesce(
    nullif(input->>'receivablePrincipalCents', '')::bigint,
    v_sale_price - v_down_payment
  );
  v_installments integer := coalesce(nullif(input->>'installmentCount', '')::integer, 1);
  v_frequency text;
  v_terms jsonb;
  v_first_amount bigint;
  v_total_amount bigint;
  v_total_interest bigint;
  v_response jsonb;
  v_asset gestor.business_assets%rowtype;
begin
  if v_idempotency_key is null or length(v_idempotency_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_idempotency_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_idempotency_key, input);
  if v_cached is not null then return v_cached; end if;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'vehicle_sales.write') then
    raise exception 'Vehicle sales permission required';
  end if;

  select * into v_asset
  from gestor.business_assets
  where id = (input->>'assetId')::uuid
    and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'VEHICLE' then
    raise exception 'vehicle not found';
  end if;
  if v_asset.status <> 'AVAILABLE' then
    raise exception 'vehicle is not available';
  end if;
  if not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'counterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active counterparty not found';
  end if;
  if nullif(input->>'sellerId', '') is not null and not exists (
    select 1
    from gestor.sellers
    where id = (input->>'sellerId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active seller not found';
  end if;

  if v_sale_mode not in ('CASH', 'INSTALLMENT') then raise exception 'invalid sale mode'; end if;
  if v_sale_price <= 0 or v_principal <= 0 then raise exception 'invalid sale values'; end if;
  if v_down_payment < 0 or v_down_payment + v_principal > v_sale_price then
    raise exception 'down payment and principal exceed sale price';
  end if;
  if v_sale_mode = 'CASH' then v_installments := 1; end if;
  if v_installments <= 0 then
    raise exception 'installmentCount inválido: deve ser um inteiro positivo.' using errcode = '22023';
  end if;
  if v_principal < v_installments then
    raise exception 'receivablePrincipalCents inválido: menor que a quantidade de parcelas.'
      using errcode = '22023';
  end if;

  v_frequency := coalesce(
    nullif(input->>'frequency', ''),
    case when v_sale_mode = 'CASH' then 'ONCE' else 'MONTHLY' end
  );
  if v_frequency not in ('ONCE', 'DAILY', 'WEEKLY', 'MONTHLY') then
    raise exception 'frequency inválida.' using errcode = '22023';
  end if;
  -- Juros de parcelamento só em venda parcelada mensal.
  v_terms := gestor_private.resolve_charge_terms(
    input,
    case when v_sale_mode = 'INSTALLMENT' then v_frequency else 'ONCE' end,
    true
  );

  v_number := coalesce(nullif(input->>'agreementNumber', ''), gestor_private.next_number(target_org_id, 'VEHICLE_SALE'));

  insert into gestor.asset_agreements (
    organization_id,
    number,
    agreement_type,
    asset_id,
    counterparty_id,
    responsible_seller_id,
    status,
    starts_at,
    total_contract_cents,
    due_day,
    terms_snapshot,
    metadata,
    created_by
  ) values (
    target_org_id,
    v_number,
    'VEHICLE_SALE',
    (input->>'assetId')::uuid,
    (input->>'counterpartyId')::uuid,
    nullif(input->>'sellerId', '')::uuid,
    'AWAITING_SIGNATURE',
    coalesce(nullif(input->>'startsAt', '')::date, current_date),
    v_sale_price,
    extract(day from (input->>'firstDueDate')::date)::integer,
    coalesce(input->'termsSnapshot', '{}'::jsonb) || jsonb_build_object('chargeTerms', v_terms),
    coalesce(input->'metadata', '{}'::jsonb),
    auth.uid()
  ) returning id into v_agreement_id;

  insert into gestor.vehicle_sales (
    agreement_id,
    organization_id,
    sale_mode,
    sale_price_cents,
    down_payment_cents,
    financed_principal_cents,
    installment_count,
    first_due_date,
    installment_frequency,
    contract_interest_basis_points,
    delivery_date,
    trade_in_asset_description,
    trade_in_value_cents
  ) values (
    v_agreement_id,
    target_org_id,
    v_sale_mode,
    v_sale_price,
    v_down_payment,
    v_principal,
    v_installments,
    (input->>'firstDueDate')::date,
    v_frequency,
    (v_terms->>'financingMonthlyRateBasisPoints')::integer,
    nullif(input->>'deliveryDate', '')::date,
    nullif(input->>'tradeInDescription', ''),
    nullif(input->>'tradeInValueCents', '')::bigint
  );

  v_contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
  insert into gestor.contracts (
    organization_id,
    order_id,
    household_id,
    counterparty_id,
    number,
    contract_type,
    status,
    template_snapshot,
    product_snapshot,
    pricing_snapshot,
    coverage_snapshot
  ) values (
    target_org_id,
    null,
    null,
    (input->>'counterpartyId')::uuid,
    v_contract_number,
    'VEHICLE_SALE',
    'AWAITING_SIGNATURE',
    jsonb_build_object('template', 'vehicle-sale.html', 'legalApproved', false),
    jsonb_build_object('agreementId', v_agreement_id, 'assetId', input->>'assetId'),
    jsonb_build_object(
      'salePriceCents', v_sale_price,
      'downPaymentCents', v_down_payment,
      'receivablePrincipalCents', v_principal,
      'installmentCount', v_installments,
      'chargeTerms', v_terms
    ),
    '{}'::jsonb
  ) returning id into v_contract_id;

  update gestor.asset_agreements
  set contract_id = v_contract_id
  where id = v_agreement_id;

  insert into gestor.receivable_plans (
    organization_id,
    agreement_id,
    counterparty_id,
    schedule_type,
    frequency,
    principal_cents,
    installment_count,
    first_due_date,
    due_day,
    late_fee_basis_points,
    daily_interest_basis_points,
    grace_days,
    early_payment_discount_basis_points,
    early_discount_days_before_due,
    financing_monthly_rate_basis_points,
    amortization_method,
    late_interest_monthly_basis_points,
    late_interest_mode,
    charge_terms_locked_at,
    correction_mode,
    correction_reference,
    status,
    terms_snapshot
  ) values (
    target_org_id,
    v_agreement_id,
    (input->>'counterpartyId')::uuid,
    'VEHICLE_SALE',
    v_frequency,
    v_principal,
    v_installments,
    (input->>'firstDueDate')::date,
    extract(day from (input->>'firstDueDate')::date)::integer,
    (v_terms->>'lateFeeBasisPoints')::integer,
    (v_terms->>'dailyInterestBasisPoints')::integer,
    (v_terms->>'graceDays')::integer,
    (v_terms->>'earlyPaymentDiscountBasisPoints')::integer,
    (v_terms->>'earlyDiscountDaysBeforeDue')::integer,
    (v_terms->>'financingMonthlyRateBasisPoints')::integer,
    v_terms->>'amortizationMethod',
    (v_terms->>'lateInterestMonthlyBasisPoints')::integer,
    v_terms->>'lateInterestMode',
    timezone('utc', now()),
    coalesce(input->>'correctionMode', 'NONE'),
    nullif(input->>'correctionReference', ''),
    'DRAFT',
    coalesce(input->'termsSnapshot', '{}'::jsonb) || jsonb_build_object('chargeTerms', v_terms)
  ) returning id into v_plan_id;

  perform gestor_private.generate_receivable_installments(v_plan_id);
  update gestor.business_assets set status = 'RESERVED', updated_at = timezone('utc', now()) where id = v_asset.id;

  select
    min(ri.original_amount_cents) filter (where ri.sequence = 1),
    sum(ri.original_amount_cents)::bigint,
    sum(ri.interest_cents)::bigint
  into v_first_amount, v_total_amount, v_total_interest
  from gestor.receivable_installments ri
  where ri.receivable_plan_id = v_plan_id;

  v_response := jsonb_build_object(
    'agreementId', v_agreement_id,
    'agreementNumber', v_number,
    'contractId', v_contract_id,
    'contractNumber', v_contract_number,
    'receivablePlanId', v_plan_id,
    'installments', v_installments,
    'chargeTerms', v_terms,
    'firstInstallmentCents', v_first_amount,
    'totalReceivableCents', v_total_amount,
    'totalFinancingInterestCents', v_total_interest
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_idempotency_key, input, v_response);
  return v_response;
end;
$$;

create or replace function gestor.command_create_property_lease(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_property_lease';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_agreement_id uuid;
  v_contract_id uuid;
  v_plan_id uuid;
  v_number text;
  v_contract_number text;
  v_response jsonb;
  v_rent bigint := (input->>'monthlyRentCents')::bigint;
  v_terms jsonb;
  v_asset gestor.business_assets%rowtype;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'leases.write') then
    raise exception 'Lease permission required';
  end if;

  select * into v_asset
  from gestor.business_assets
  where id = (input->>'assetId')::uuid
    and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'PROPERTY' then
    raise exception 'property not found';
  end if;
  if v_asset.status <> 'AVAILABLE' then
    raise exception 'property is not available';
  end if;
  if not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'counterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active counterparty not found';
  end if;
  if v_rent <= 0 then raise exception 'invalid rent'; end if;

  -- Locação: juros de parcelamento 0; multa, mora e carência valem.
  v_terms := gestor_private.resolve_charge_terms(input, 'MONTHLY', false);

  v_number := coalesce(nullif(input->>'agreementNumber', ''), gestor_private.next_number(target_org_id, 'PROPERTY_LEASE'));
  insert into gestor.asset_agreements (
    organization_id, number, agreement_type, asset_id, counterparty_id,
    status, starts_at, ends_at, recurring_amount_cents, due_day,
    terms_snapshot, metadata, created_by
  ) values (
    target_org_id, v_number, 'PROPERTY_LEASE', (input->>'assetId')::uuid,
    (input->>'counterpartyId')::uuid, 'AWAITING_SIGNATURE',
    (input->>'startsAt')::date, nullif(input->>'endsAt', '')::date,
    v_rent, (input->>'dueDay')::integer,
    coalesce(input->'termsSnapshot', '{}'::jsonb) || jsonb_build_object('chargeTerms', v_terms),
    coalesce(input->'metadata', '{}'::jsonb), auth.uid()
  ) returning id into v_agreement_id;

  insert into gestor.property_leases (
    agreement_id, organization_id, monthly_rent_cents, security_deposit_cents,
    guarantee_type, guarantor_counterparty_id, adjustment_mode, adjustment_index,
    adjustment_basis_points, adjustment_anniversary_month, utilities_responsibility
  ) values (
    v_agreement_id, target_org_id, v_rent,
    coalesce(nullif(input->>'securityDepositCents', '')::bigint, 0),
    coalesce(input->>'guaranteeType', 'NONE'),
    nullif(input->>'guarantorCounterpartyId', '')::uuid,
    coalesce(input->>'adjustmentMode', 'MANUAL'),
    nullif(input->>'adjustmentIndex', ''),
    nullif(input->>'adjustmentBasisPoints', '')::integer,
    nullif(input->>'adjustmentAnniversaryMonth', '')::integer,
    coalesce(input->'utilitiesResponsibility', '{}'::jsonb)
  );

  v_contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
  insert into gestor.contracts (
    organization_id, order_id, household_id, counterparty_id, number,
    contract_type, status, template_snapshot, product_snapshot,
    pricing_snapshot, coverage_snapshot
  ) values (
    target_org_id, null, null, (input->>'counterpartyId')::uuid,
    v_contract_number, 'PROPERTY_LEASE', 'AWAITING_SIGNATURE',
    jsonb_build_object('template', 'property-lease.html', 'legalApproved', false),
    jsonb_build_object('agreementId', v_agreement_id, 'assetId', input->>'assetId'),
    jsonb_build_object('monthlyRentCents', v_rent, 'dueDay', input->>'dueDay', 'chargeTerms', v_terms),
    '{}'::jsonb
  ) returning id into v_contract_id;
  update gestor.asset_agreements set contract_id = v_contract_id where id = v_agreement_id;

  insert into gestor.receivable_plans (
    organization_id, agreement_id, counterparty_id, schedule_type, frequency,
    principal_cents, installment_count, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    early_payment_discount_basis_points, early_discount_days_before_due,
    financing_monthly_rate_basis_points, amortization_method,
    late_interest_monthly_basis_points, late_interest_mode, charge_terms_locked_at,
    correction_mode, correction_reference, status, terms_snapshot
  ) values (
    target_org_id, v_agreement_id, (input->>'counterpartyId')::uuid,
    'PROPERTY_RENT', 'MONTHLY', v_rent, null,
    (input->>'firstDueDate')::date, (input->>'dueDay')::integer,
    (v_terms->>'lateFeeBasisPoints')::integer,
    (v_terms->>'dailyInterestBasisPoints')::integer,
    (v_terms->>'graceDays')::integer,
    (v_terms->>'earlyPaymentDiscountBasisPoints')::integer,
    (v_terms->>'earlyDiscountDaysBeforeDue')::integer,
    0, 'LINEAR',
    (v_terms->>'lateInterestMonthlyBasisPoints')::integer,
    v_terms->>'lateInterestMode',
    timezone('utc', now()),
    coalesce(input->>'correctionMode', 'INDEX'),
    nullif(input->>'correctionReference', ''), 'DRAFT',
    coalesce(input->'termsSnapshot', '{}'::jsonb) || jsonb_build_object('chargeTerms', v_terms)
  ) returning id into v_plan_id;

  insert into gestor.receivable_installments (
    organization_id, receivable_plan_id, sequence, due_date,
    original_amount_cents, principal_cents, interest_cents, status
  ) values (
    target_org_id, v_plan_id, 1, (input->>'firstDueDate')::date, v_rent, v_rent, 0, 'PLANNED'
  );
  update gestor.business_assets set status = 'RESERVED', updated_at = timezone('utc', now()) where id = v_asset.id;

  v_response := jsonb_build_object(
    'agreementId', v_agreement_id, 'agreementNumber', v_number,
    'contractId', v_contract_id, 'contractNumber', v_contract_number,
    'receivablePlanId', v_plan_id,
    'chargeTerms', v_terms
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

create or replace function gestor.command_create_vehicle_rental(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_vehicle_rental';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_agreement_id uuid;
  v_contract_id uuid;
  v_plan_id uuid;
  v_number text;
  v_contract_number text;
  v_response jsonb;
  v_amount bigint := (input->>'rentalAmountCents')::bigint;
  v_frequency text := input->>'frequency';
  v_terms jsonb;
  v_asset gestor.business_assets%rowtype;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'leases.write') then
    raise exception 'Lease permission required';
  end if;

  select * into v_asset
  from gestor.business_assets
  where id = (input->>'assetId')::uuid
    and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'VEHICLE' then
    raise exception 'vehicle not found';
  end if;
  if v_asset.status <> 'AVAILABLE' then
    raise exception 'vehicle is not available';
  end if;
  if not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'counterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active counterparty not found';
  end if;
  if nullif(input->>'driverCounterpartyId', '') is not null and not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'driverCounterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active driver not found';
  end if;
  if v_amount <= 0 or v_frequency not in ('DAILY', 'WEEKLY', 'MONTHLY') then
    raise exception 'invalid rental terms';
  end if;

  -- Locação: juros de parcelamento 0; multa, mora e carência valem.
  v_terms := gestor_private.resolve_charge_terms(input, v_frequency, false);

  v_number := coalesce(nullif(input->>'agreementNumber', ''), gestor_private.next_number(target_org_id, 'VEHICLE_RENTAL'));
  insert into gestor.asset_agreements (
    organization_id, number, agreement_type, asset_id, counterparty_id,
    status, starts_at, ends_at, recurring_amount_cents, due_day,
    terms_snapshot, metadata, created_by
  ) values (
    target_org_id, v_number, 'VEHICLE_RENTAL', (input->>'assetId')::uuid,
    (input->>'counterpartyId')::uuid, 'AWAITING_SIGNATURE',
    (input->>'startsAt')::date, nullif(input->>'endsAt', '')::date,
    v_amount, nullif(input->>'dueDay', '')::integer,
    coalesce(input->'termsSnapshot', '{}'::jsonb) || jsonb_build_object('chargeTerms', v_terms),
    coalesce(input->'metadata', '{}'::jsonb), auth.uid()
  ) returning id into v_agreement_id;

  insert into gestor.vehicle_rentals (
    agreement_id, organization_id, driver_counterparty_id, rental_frequency,
    rental_amount_cents, security_deposit_cents, start_mileage,
    mileage_limit_per_period, excess_mileage_amount_cents,
    maintenance_responsibility, insurance_responsibility,
    traffic_fine_responsibility, ride_hailing_platform,
    driver_license_expires_at
  ) values (
    v_agreement_id, target_org_id,
    coalesce(nullif(input->>'driverCounterpartyId', '')::uuid, (input->>'counterpartyId')::uuid),
    v_frequency, v_amount,
    coalesce(nullif(input->>'securityDepositCents', '')::bigint, 0),
    coalesce(nullif(input->>'startMileage', '')::integer, 0),
    nullif(input->>'mileageLimitPerPeriod', '')::integer,
    nullif(input->>'excessMileageAmountCents', '')::bigint,
    coalesce(input->>'maintenanceResponsibility', 'OWNER'),
    coalesce(input->>'insuranceResponsibility', 'OWNER'),
    coalesce(input->>'trafficFineResponsibility', 'DRIVER'),
    nullif(input->>'rideHailingPlatform', ''),
    nullif(input->>'driverLicenseExpiresAt', '')::date
  );

  v_contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
  insert into gestor.contracts (
    organization_id, order_id, household_id, counterparty_id, number,
    contract_type, status, template_snapshot, product_snapshot,
    pricing_snapshot, coverage_snapshot
  ) values (
    target_org_id, null, null, (input->>'counterpartyId')::uuid,
    v_contract_number, 'VEHICLE_RENTAL', 'AWAITING_SIGNATURE',
    jsonb_build_object('template', 'vehicle-rental.html', 'legalApproved', false),
    jsonb_build_object('agreementId', v_agreement_id, 'assetId', input->>'assetId'),
    jsonb_build_object('rentalAmountCents', v_amount, 'frequency', v_frequency, 'chargeTerms', v_terms),
    '{}'::jsonb
  ) returning id into v_contract_id;
  update gestor.asset_agreements set contract_id = v_contract_id where id = v_agreement_id;

  insert into gestor.receivable_plans (
    organization_id, agreement_id, counterparty_id, schedule_type, frequency,
    principal_cents, installment_count, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    early_payment_discount_basis_points, early_discount_days_before_due,
    financing_monthly_rate_basis_points, amortization_method,
    late_interest_monthly_basis_points, late_interest_mode, charge_terms_locked_at,
    correction_mode, correction_reference, status, terms_snapshot
  ) values (
    target_org_id, v_agreement_id, (input->>'counterpartyId')::uuid,
    'VEHICLE_RENT', v_frequency, v_amount, null,
    (input->>'firstDueDate')::date, nullif(input->>'dueDay', '')::integer,
    (v_terms->>'lateFeeBasisPoints')::integer,
    (v_terms->>'dailyInterestBasisPoints')::integer,
    (v_terms->>'graceDays')::integer,
    (v_terms->>'earlyPaymentDiscountBasisPoints')::integer,
    (v_terms->>'earlyDiscountDaysBeforeDue')::integer,
    0, 'LINEAR',
    (v_terms->>'lateInterestMonthlyBasisPoints')::integer,
    v_terms->>'lateInterestMode',
    timezone('utc', now()),
    coalesce(input->>'correctionMode', 'NONE'),
    nullif(input->>'correctionReference', ''), 'DRAFT',
    coalesce(input->'termsSnapshot', '{}'::jsonb) || jsonb_build_object('chargeTerms', v_terms)
  ) returning id into v_plan_id;

  insert into gestor.receivable_installments (
    organization_id, receivable_plan_id, sequence, due_date,
    original_amount_cents, principal_cents, interest_cents, status
  ) values (
    target_org_id, v_plan_id, 1, (input->>'firstDueDate')::date, v_amount, v_amount, 0, 'PLANNED'
  );
  update gestor.business_assets set status = 'RESERVED', updated_at = timezone('utc', now()) where id = v_asset.id;

  v_response := jsonb_build_object(
    'agreementId', v_agreement_id, 'agreementNumber', v_number,
    'contractId', v_contract_id, 'contractNumber', v_contract_number,
    'receivablePlanId', v_plan_id,
    'chargeTerms', v_terms
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

-- create-charge: mesma lógica de 202609200021 + validação dos termos contra o
-- snapshot do plano e chargeTerms na fatura e na resposta (para o gateway).
create or replace function gestor.command_create_asset_charge(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_installment gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_agreement gestor.asset_agreements%rowtype;
  v_invoice_id uuid;
  v_charge_id uuid;
  v_existing_charge gestor.charges%rowtype;
  v_amount bigint;
  v_product_code text;
  v_line_type text;
  v_calc record;
  v_terms jsonb;
begin
  if nullif(input->>'idempotencyKey', '') is null
     or length(input->>'idempotencyKey') < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  if input->>'method' not in ('PIX', 'BOLETO') then
    raise exception 'invalid payment method';
  end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'finance.write') then
    raise exception 'Finance permission required';
  end if;

  select * into v_existing_charge
  from gestor.charges
  where organization_id = target_org_id
    and idempotency_key = input->>'idempotencyKey';
  if v_existing_charge.id is not null then
    return jsonb_build_object(
      'invoiceId', v_existing_charge.invoice_id,
      'chargeId', v_existing_charge.id,
      'amountCents', v_existing_charge.amount_cents,
      'duplicate', true
    );
  end if;

  select * into v_installment
  from gestor.receivable_installments
  where id = (input->>'installmentId')::uuid
    and organization_id = target_org_id
  for update;
  if v_installment.id is null then raise exception 'installment not found'; end if;

  select * into v_plan
  from gestor.receivable_plans
  where id = v_installment.receivable_plan_id
    and organization_id = target_org_id;
  select * into v_agreement
  from gestor.asset_agreements
  where id = v_plan.agreement_id
    and organization_id = target_org_id;

  if v_plan.id is null or v_agreement.id is null then
    raise exception 'receivable agreement not found';
  end if;
  if v_plan.status <> 'ACTIVE'
     or v_agreement.status not in ('ACTIVE', 'OVERDUE')
     or v_installment.status not in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID') then
    raise exception 'receivable is not available for billing';
  end if;

  -- Termos definidos no cadastro do plano; campos enviados precisam coincidir.
  v_terms := gestor_private.assert_charge_terms_match_plan(v_plan.id, input);

  select * into v_calc
  from gestor_private.calculate_receivable_amount(
    v_installment.id,
    coalesce(nullif(input->>'asOfDate', '')::date, current_date)
  );
  v_amount := v_calc.updated_amount_cents;
  if v_amount <= 0 then raise exception 'installment has no open balance'; end if;

  v_product_code := case v_plan.schedule_type
    when 'VEHICLE_SALE' then 'VEHICLE_SALE'
    when 'PROPERTY_RENT' then 'PROPERTY_RENT'
    else 'VEHICLE_RENT'
  end;
  v_line_type := case v_plan.schedule_type
    when 'VEHICLE_SALE' then 'SALE_INSTALLMENT'
    when 'PROPERTY_RENT' then 'PROPERTY_RENT'
    else 'VEHICLE_RENT'
  end;

  if v_installment.invoice_id is null then
    insert into gestor.invoices (
      organization_id, household_id, counterparty_id, order_id, number, status,
      issue_date, due_date, subtotal_cents, discount_cents, interest_cents,
      fine_cents, total_cents, metadata
    ) values (
      target_org_id, null, v_plan.counterparty_id, null,
      gestor_private.next_number(target_org_id, 'INVOICE'), 'OPEN', current_date,
      coalesce(nullif(input->>'chargeDueDate', '')::date, current_date),
      v_calc.principal_balance_cents + v_calc.correction_cents,
      v_calc.discount_cents, v_calc.interest_cents, v_calc.late_fee_cents,
      v_amount,
      jsonb_build_object(
        'agreementId', v_agreement.id,
        'receivableInstallmentId', v_installment.id,
        'calculationAsOfDate', coalesce(input->>'asOfDate', current_date::text),
        'chargeTerms', v_terms
      )
    ) returning id into v_invoice_id;

    insert into gestor.invoice_items (
      organization_id, invoice_id, product_code, line_type, description,
      quantity, unit_amount_cents, total_amount_cents, pricing_snapshot
    ) values (
      target_org_id, v_invoice_id, v_product_code, v_line_type,
      concat(v_agreement.number, ' — parcela ', v_installment.sequence),
      1, v_amount, v_amount,
      jsonb_build_object(
        'principalBalanceCents', v_calc.principal_balance_cents,
        'discountCents', v_calc.discount_cents,
        'lateFeeCents', v_calc.late_fee_cents,
        'interestCents', v_calc.interest_cents,
        'correctionCents', v_calc.correction_cents,
        'updatedAmountCents', v_amount
      )
    );
    update gestor.receivable_installments
    set invoice_id = v_invoice_id,
        updated_amount_snapshot = jsonb_build_object(
          'asOfDate', coalesce(input->>'asOfDate', current_date::text),
          'updatedAmountCents', v_amount,
          'lateFeeCents', v_calc.late_fee_cents,
          'interestCents', v_calc.interest_cents,
          'correctionCents', v_calc.correction_cents,
          'discountCents', v_calc.discount_cents
        )
    where id = v_installment.id;
  else
    v_invoice_id := v_installment.invoice_id;
    if exists (
      select 1
      from gestor.invoices
      where id = v_invoice_id
        and status = 'PAID'
    ) then
      raise exception 'invoice already paid';
    end if;

    update gestor.invoices
    set issue_date = current_date,
        due_date = coalesce(nullif(input->>'chargeDueDate', '')::date, current_date),
        subtotal_cents = v_calc.principal_balance_cents + v_calc.correction_cents,
        discount_cents = v_calc.discount_cents,
        interest_cents = v_calc.interest_cents,
        fine_cents = v_calc.late_fee_cents,
        total_cents = v_amount,
        paid_cents = least(paid_cents, v_amount),
        status = case when paid_cents > 0 then 'PARTIALLY_PAID' else 'OPEN' end,
        updated_at = timezone('utc', now())
    where id = v_invoice_id;

    update gestor.invoice_items
    set product_code = v_product_code,
        line_type = v_line_type,
        description = concat(v_agreement.number, ' — parcela ', v_installment.sequence),
        quantity = 1,
        unit_amount_cents = v_amount,
        total_amount_cents = v_amount,
        pricing_snapshot = jsonb_build_object(
          'principalBalanceCents', v_calc.principal_balance_cents,
          'discountCents', v_calc.discount_cents,
          'lateFeeCents', v_calc.late_fee_cents,
          'interestCents', v_calc.interest_cents,
          'correctionCents', v_calc.correction_cents,
          'updatedAmountCents', v_amount
        )
    where invoice_id = v_invoice_id;

    if not found then
      insert into gestor.invoice_items (
        organization_id, invoice_id, product_code, line_type, description,
        quantity, unit_amount_cents, total_amount_cents, pricing_snapshot
      ) values (
        target_org_id, v_invoice_id, v_product_code, v_line_type,
        concat(v_agreement.number, ' — parcela ', v_installment.sequence),
        1, v_amount, v_amount,
        jsonb_build_object(
          'principalBalanceCents', v_calc.principal_balance_cents,
          'discountCents', v_calc.discount_cents,
          'lateFeeCents', v_calc.late_fee_cents,
          'interestCents', v_calc.interest_cents,
          'correctionCents', v_calc.correction_cents,
          'updatedAmountCents', v_amount
        )
      );
    end if;

    update gestor.receivable_installments
    set updated_amount_snapshot = jsonb_build_object(
          'asOfDate', coalesce(input->>'asOfDate', current_date::text),
          'updatedAmountCents', v_amount,
          'lateFeeCents', v_calc.late_fee_cents,
          'interestCents', v_calc.interest_cents,
          'correctionCents', v_calc.correction_cents,
          'discountCents', v_calc.discount_cents
        ),
        updated_at = timezone('utc', now())
    where id = v_installment.id;
  end if;

  select * into v_existing_charge
  from gestor.charges
  where organization_id = target_org_id
    and invoice_id = v_invoice_id
    and method = input->>'method'
    and status in ('CREATED', 'REGISTERED', 'PENDING')
  order by created_at desc
  limit 1;

  if v_existing_charge.id is not null then
    if v_existing_charge.amount_cents = v_amount then
      return jsonb_build_object(
        'invoiceId', v_existing_charge.invoice_id,
        'chargeId', v_existing_charge.id,
        'amountCents', v_existing_charge.amount_cents,
        'chargeTerms', v_terms,
        'duplicate', true
      );
    end if;
    raise exception 'an open charge with a different amount must be reconciled before reissue';
  end if;

  insert into gestor.charges (
    organization_id, invoice_id, provider, idempotency_key, method,
    status, amount_cents, due_date
  ) values (
    target_org_id, v_invoice_id, 'MANUAL', input->>'idempotencyKey',
    input->>'method', 'CREATED', v_amount,
    coalesce(nullif(input->>'chargeDueDate', '')::date, current_date)
  ) returning id into v_charge_id;

  return jsonb_build_object(
    'invoiceId', v_invoice_id,
    'chargeId', v_charge_id,
    'amountCents', v_amount,
    'chargeTerms', v_terms,
    'duplicate', false
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Permissões
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.fill_receivable_installment_split() from public, anon, authenticated;
revoke all on function gestor_private.guard_receivable_plan_charge_terms() from public, anon, authenticated;

revoke all on function gestor_private.round_half_up_div(numeric, numeric) from public, anon;
revoke all on function gestor_private.js_math_round(double precision) from public, anon;
revoke all on function gestor_private.price_payment_cents(bigint, integer, integer) from public, anon;
revoke all on function gestor_private.build_installment_schedule(bigint, integer, date, text, integer, text) from public, anon;
revoke all on function gestor_private.calculate_late_charges(bigint, date, date, integer, integer, integer) from public, anon;
revoke all on function gestor_private.charge_term_integer(jsonb, text, integer, integer) from public, anon;
revoke all on function gestor_private.resolve_charge_terms(jsonb, text, boolean) from public, anon;
revoke all on function gestor_private.receivable_plan_charge_terms(uuid) from public, anon;
revoke all on function gestor_private.assert_charge_terms_match_plan(uuid, jsonb) from public, anon;

grant execute on function gestor_private.round_half_up_div(numeric, numeric) to authenticated, service_role;
grant execute on function gestor_private.js_math_round(double precision) to authenticated, service_role;
grant execute on function gestor_private.price_payment_cents(bigint, integer, integer) to authenticated, service_role;
grant execute on function gestor_private.build_installment_schedule(bigint, integer, date, text, integer, text) to authenticated, service_role;
grant execute on function gestor_private.calculate_late_charges(bigint, date, date, integer, integer, integer) to authenticated, service_role;
grant execute on function gestor_private.charge_term_integer(jsonb, text, integer, integer) to authenticated, service_role;
grant execute on function gestor_private.resolve_charge_terms(jsonb, text, boolean) to authenticated, service_role;
grant execute on function gestor_private.receivable_plan_charge_terms(uuid) to authenticated, service_role;
grant execute on function gestor_private.assert_charge_terms_match_plan(uuid, jsonb) to authenticated, service_role;

-- Funções redefinidas mantêm as permissões de 202609200016/18/21; reafirmadas aqui.
revoke all on function gestor_private.generate_receivable_installments(uuid) from public, anon, authenticated;
grant execute on function gestor_private.generate_receivable_installments(uuid) to service_role;
revoke all on function gestor_private.calculate_receivable_amount(uuid, date) from public, anon;
grant execute on function gestor_private.calculate_receivable_amount(uuid, date) to authenticated, service_role;
revoke all on function gestor.command_create_vehicle_sale(jsonb) from public, anon;
revoke all on function gestor.command_create_property_lease(jsonb) from public, anon;
revoke all on function gestor.command_create_vehicle_rental(jsonb) from public, anon;
revoke all on function gestor.command_create_asset_charge(jsonb) from public, anon;
grant execute on function gestor.command_create_vehicle_sale(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_property_lease(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_vehicle_rental(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_asset_charge(jsonb) to authenticated, service_role;

commit;

reset search_path;
