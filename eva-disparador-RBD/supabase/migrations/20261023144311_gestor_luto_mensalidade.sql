-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200010_luto_mensalidade.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente G15 / L15 (Cruzeiro do Sul): mensalidade do plano no motor universal
-- de cobrança (billing_agreements da 202609200025).
--
-- O que muda:
--   1. gestor.plan_billing_rules: cópia do bloco planRules de
--      config/luto-cruzeiro/business-rules.v1.json por empresa. É de onde o
--      banco lê adesão, manutenção, vencimento, atraso, inadimplência e
--      reajuste. Campo com "PENDENTE_CLIENTE" (ou sem linha nenhuma) vale como
--      não configurado e cai no padrão seguro de cada regra (documentado na
--      função que a usa). Leitura: gestor_private.plan_rules, gestor_private.plan_rule_int e
--      gestor_private.plan_rule_text. A gravação é pelo comando da 202610200040.
--   2. billing_components.billing_schedule_id: cada componente aponta para o
--      próprio cronograma. gestor_private.generate_billing_obligations (mesma assinatura
--      da 0025) gera só os componentes do cronograma e respeita as datas de
--      início e fim do componente. Antes ele pegava todos os componentes com a
--      mesma frequência, então adesão parcelada e manutenção mensal no mesmo
--      acordo saíam misturadas (cada cronograma gerava os dois). Componente
--      sem cronograma (acordos antigos do Flow) segue a regra antiga.
--      A data de "hoje" passa a ser a da empresa (São Paulo), não a do servidor
--      (UTC). Parcela de adesão com resto de centavos: o resto vai na última.
--   3. gestor_private.ensure_subscription_billing_agreement: a assinatura assinada
--      (PENDING_PAYMENT) ou já ativa ganha um acordo SUBSCRIPTION com
--      cronogramas separados: ADESAO_* (parcelas mensais), MENSAL (manutenção e
--      telemedicina) e UNICA (taxa única). Os valores saem do preço gravado na
--      venda (subscriptions.snapshot.pricing.lines, calculado pela plan-sale
--      com a oferta). O vencimento é o dia escolhido na venda (billing_day).
--      Gatilho: quando a assinatura vira PENDING_PAYMENT (contrato assinado).
--   4. gestor_private.plan_generate_invoices: o GENERATE_INVOICES gera as mensalidades
--      dos próximos meses (PLANNED) e abre (OPEN) as do mês. Antes nada abria
--      a mensalidade futura. Ligado ao job na 202610200030.
--   5. command_create_billing (primeira cobrança antiga): grava o gateway da
--      empresa (gestor_private.payment_gateway_for) em vez de "MANUAL" fixo e recusa a
--      cobrança antiga quando a assinatura já está no motor universal (evita
--      cobrar em dobro).
--   6. gestor_private.apply_funeral_telemedicine_template: data de início das ofertas,
--      versões e preços no dia de São Paulo (a plan-sale compara com o dia de
--      São Paulo; em UTC, depois das 21h a oferta nascia "amanhã"). Também
--      cria as chaves liga/desliga da empresa (todas desligadas) e as rotinas
--      padrão (gestor_private.ensure_default_scheduled_jobs).
--
-- Isolamento (regra do dono): só empresa de planos (gestor_private.tenant_uses_plan_jobs)
-- ganha acordo de assinatura. Celomar e demais empresas de veículos não usam
-- assinatura e nada do que eles usam muda (acordos sem billing_schedule_id
-- seguem a regra antiga do gerador).

-- ---------------------------------------------------------------------------
-- 1. Regras do plano (planRules)
-- ---------------------------------------------------------------------------

create table if not exists gestor.plan_billing_rules (
  organization_id uuid primary key references gestor.organizations(id),
  rules jsonb not null default '{}'::jsonb check (jsonb_typeof(rules) = 'object'),
  revision integer not null default 1 check (revision > 0),
  source text not null default 'config/luto-cruzeiro/business-rules.v1.json#planRules',
  updated_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

comment on table gestor.plan_billing_rules is
  'Bloco planRules da empresa de planos. Valor PENDENTE_CLIENTE vale como não configurado (padrão seguro).';

drop trigger if exists plan_billing_rules_touch_updated_at on gestor.plan_billing_rules;
create trigger plan_billing_rules_touch_updated_at
before update on gestor.plan_billing_rules
for each row execute function gestor_private.touch_updated_at();

alter table gestor.plan_billing_rules enable row level security;

drop policy if exists plan_billing_rules_member_read on gestor.plan_billing_rules;
create policy plan_billing_rules_member_read
on gestor.plan_billing_rules for select
to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

revoke all on table gestor.plan_billing_rules from public, anon, authenticated;
grant select on table gestor.plan_billing_rules to authenticated;
grant all on table gestor.plan_billing_rules to service_role;

create or replace function gestor_private.plan_rules(target_organization_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select r.rules from gestor.plan_billing_rules r where r.organization_id = target_organization_id),
    '{}'::jsonb
  );
$$;

-- Número inteiro do planRules; texto (PENDENTE_CLIENTE), nulo ou ausente = null.
create or replace function gestor_private.plan_rule_int(rules jsonb, path text[])
returns integer
language sql
immutable
set search_path = ''
as $$
  select case
    when jsonb_typeof(rules #> path) = 'number'
      and (rules #>> path) ~ '^-?[0-9]{1,9}(\.0+)?$'
    then (rules #>> path)::numeric::integer
  end;
$$;

-- Texto do planRules; marcador de pendência ou exemplo vale como null.
create or replace function gestor_private.plan_rule_text(rules jsonb, path text[])
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when jsonb_typeof(rules #> path) = 'string'
      and (rules #>> path) not in ('PENDENTE_CLIENTE', 'EXEMPLO_ILUSTRATIVO', '')
    then rules #>> path
  end;
$$;

revoke all on function gestor_private.plan_rules(uuid) from public, anon, authenticated;
revoke all on function gestor_private.plan_rule_int(jsonb, text[]) from public, anon;
revoke all on function gestor_private.plan_rule_text(jsonb, text[]) from public, anon;
grant execute on function gestor_private.plan_rules(uuid) to service_role;
grant execute on function gestor_private.plan_rule_int(jsonb, text[]) to authenticated, service_role;
grant execute on function gestor_private.plan_rule_text(jsonb, text[]) to authenticated, service_role;

-- Termos de atraso do plano. Nesta migration é só o padrão seguro (sem multa
-- nem juros); a leitura do planRules.lateCharges entra na 202610200040 (L29).
create or replace function gestor_private.plan_late_terms(target_organization_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'lateFeeBasisPoints', 0,
    'lateInterestMonthlyBasisPoints', 0,
    'graceDays', 0,
    'source', 'PENDENTE_CLIENTE'
  );
$$;

revoke all on function gestor_private.plan_late_terms(uuid) from public, anon, authenticated;
grant execute on function gestor_private.plan_late_terms(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 2. Componente ligado ao cronograma e gerador corrigido
-- ---------------------------------------------------------------------------

alter table gestor.billing_components
  add column if not exists billing_schedule_id uuid references gestor.billing_agreement_schedules(id);

create index if not exists billing_components_schedule_idx
  on gestor.billing_components(billing_schedule_id)
  where billing_schedule_id is not null;

-- Vencimento no dia escolhido, N meses depois do mês de base (dia até 28).
create or replace function gestor_private.plan_due_date(base_date date, due_day integer, months_ahead integer)
returns date
language sql
immutable
set search_path = ''
as $$
  select (date_trunc('month', base_date)::date + make_interval(months => months_ahead))::date
    + (least(greatest(coalesce(due_day, 1), 1), 28) - 1);
$$;

revoke all on function gestor_private.plan_due_date(date, integer, integer) from public, anon;
grant execute on function gestor_private.plan_due_date(date, integer, integer) to authenticated, service_role;

-- Mesma assinatura e retorno da 0025.
create or replace function gestor_private.generate_billing_obligations(
  target_schedule_id uuid,
  generate_through date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_schedule gestor.billing_agreement_schedules%rowtype;
  v_component gestor.billing_components%rowtype;
  v_today date;
  v_linked boolean;
  v_due date;
  v_sequence integer;
  v_count integer := 0;
  v_limit integer;
  v_amount bigint;
  v_total bigint;
  v_installments integer;
  v_period_start date;
  v_period_end date;
begin
  select * into v_schedule
  from gestor.billing_agreement_schedules
  where id = target_schedule_id
  for update;

  if not found then raise exception 'billing schedule not found'; end if;
  if v_schedule.status <> 'ACTIVE' then raise exception 'billing schedule is not active'; end if;

  v_today := gestor_private.organization_today(v_schedule.organization_id);
  v_limit := coalesce(v_schedule.installment_count, 1200);
  v_linked := exists (
    select 1 from gestor.billing_components c where c.billing_schedule_id = v_schedule.id
  );

  for v_component in
    select c.* from gestor.billing_components c
    where c.billing_agreement_id = v_schedule.billing_agreement_id
      and (
        (v_linked and c.billing_schedule_id = v_schedule.id)
        or (not v_linked and c.billing_schedule_id is null and c.frequency = v_schedule.frequency)
      )
    order by c.priority, c.code
  loop
    v_total := nullif(v_component.configuration->>'totalAmountCents', '')::bigint;
    v_installments := nullif(v_component.configuration->>'installments', '')::integer;
    v_sequence := 1;
    loop
      exit when v_sequence > v_limit;
      if v_schedule.frequency = 'ONCE' then
        v_due := v_schedule.first_due_date;
      elsif v_schedule.frequency = 'DAILY' then
        v_due := v_schedule.first_due_date + (v_sequence - 1);
      elsif v_schedule.frequency = 'WEEKLY' then
        v_due := v_schedule.first_due_date + ((v_sequence - 1) * 7);
      elsif v_schedule.frequency = 'MONTHLY' then
        v_due := (v_schedule.first_due_date + make_interval(months => v_sequence - 1))::date;
      else
        v_due := (v_schedule.first_due_date + make_interval(years => v_sequence - 1))::date;
      end if;

      exit when v_due > generate_through;
      exit when v_schedule.recurrence_ends_at is not null and v_due > v_schedule.recurrence_ends_at;
      exit when v_component.ends_at is not null and v_due > v_component.ends_at;

      -- Componente que começa depois (manutenção depois da adesão): pula o mês.
      if v_component.starts_at is null or v_due >= v_component.starts_at then
        v_amount := coalesce(v_component.amount_cents, 0);
        if v_component.quantity is not null then
          v_amount := round(v_amount * v_component.quantity)::bigint;
        end if;
        -- Parcelas de um total: o resto dos centavos vai na última parcela.
        if v_total is not null and v_installments is not null and v_installments > 0
           and v_sequence = v_installments then
          v_amount := v_total - (v_total / v_installments) * (v_installments - 1);
        end if;
        if v_component.component_kind in ('DISCOUNT','CREDIT') then
          v_amount := -v_amount;
        end if;

        if v_schedule.frequency = 'MONTHLY' then
          v_period_start := date_trunc('month', v_due)::date;
          v_period_end := (date_trunc('month', v_due) + interval '1 month - 1 day')::date;
        else
          v_period_start := null;
          v_period_end := null;
        end if;

        insert into gestor.receivable_obligations (
          organization_id, billing_agreement_id, billing_schedule_id,
          billing_component_id, sequence, period_start, period_end, due_date, description,
          original_amount_cents, status, source_snapshot
        ) values (
          v_schedule.organization_id, v_schedule.billing_agreement_id, v_schedule.id,
          v_component.id, v_sequence, v_period_start, v_period_end, v_due,
          case
            when v_installments is not null and v_installments > 1
              then concat(v_component.label, ' — parcela ', v_sequence, ' de ', v_installments)
            else v_component.label
          end,
          v_amount, case when v_due <= v_today then 'OPEN' else 'PLANNED' end,
          jsonb_build_object(
            'componentCode', v_component.code,
            'componentKind', v_component.component_kind,
            'scheduleCode', v_schedule.code,
            'frequency', v_schedule.frequency
          )
        ) on conflict (billing_schedule_id, sequence, billing_component_id) do nothing;

        if found then v_count := v_count + 1; end if;
      end if;

      if v_schedule.frequency = 'ONCE' then exit; end if;
      v_sequence := v_sequence + 1;
    end loop;
  end loop;

  update gestor.billing_agreement_schedules
  set last_generated_through = greatest(coalesce(last_generated_through, generate_through), generate_through),
      status = case
        when installment_count is not null
          and not exists (
            select 1 from gestor.billing_components c
            where c.billing_schedule_id = target_schedule_id
              and (
                select count(*) from gestor.receivable_obligations ro
                where ro.billing_schedule_id = target_schedule_id and ro.billing_component_id = c.id
              ) < installment_count
          )
          and exists (select 1 from gestor.billing_components c where c.billing_schedule_id = target_schedule_id)
        then 'COMPLETED'
        else status
      end,
      updated_at = timezone('utc', now())
  where id = target_schedule_id;

  return jsonb_build_object('scheduleId', target_schedule_id, 'generated', v_count, 'through', generate_through);
end;
$$;

revoke all on function gestor_private.generate_billing_obligations(uuid, date) from public, anon, authenticated;
grant execute on function gestor_private.generate_billing_obligations(uuid, date) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Acordo de cobrança da assinatura
-- ---------------------------------------------------------------------------

-- Cria (uma vez) o acordo SUBSCRIPTION da assinatura com os cronogramas e as
-- primeiras mensalidades. Devolve o acordo existente quando já há um. Nunca
-- cobra em dobro: pedido que já tem a primeira cobrança antiga
-- (command_create_billing) fica fora (LEGACY_BILLING).
--
-- Regras lidas do planRules (pendente = padrão):
--   pricing.maintenance.startsAt: "AFTER_ADHESION_INSTALLMENTS" faz a
--     manutenção começar depois da última parcela de adesão. Padrão: junto com
--     a 1ª parcela (o mesmo que o preço da venda já soma no 1º ciclo).
--   pricing.dueDate.fixedDay: dia fixo da empresa, só quando a venda não
--     escolheu um dia. Padrão: o dia de hoje (até 28).
create or replace function gestor_private.ensure_subscription_billing_agreement(target_subscription_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sub gestor.subscriptions%rowtype;
  v_existing gestor.billing_agreements%rowtype;
  v_order_id uuid;
  v_account gestor.customer_accounts%rowtype;
  v_rules jsonb;
  v_terms jsonb;
  v_today date;
  v_day integer;
  v_first_due date;
  v_lines jsonb;
  v_line jsonb;
  v_cadence text;
  v_total bigint;
  v_installments integer;
  v_code text;
  v_label text;
  v_kind text;
  v_max_installments integer := 0;
  v_has_installments boolean := false;
  v_has_recurring boolean := false;
  v_has_once boolean := false;
  v_discount bigint := 0;
  v_maintenance_rule text;
  v_maintenance_first date;
  v_agreement_id uuid;
  v_schedule_id uuid;
  v_monthly_schedule_id uuid;
  v_once_schedule_id uuid;
  v_priority integer := 10;
  v_schedule record;
  v_generated integer := 0;
  v_first_obligation uuid;
  v_first_amount bigint;
begin
  select * into v_sub
  from gestor.subscriptions s
  where s.id = target_subscription_id
  for update;
  if v_sub.id is null then
    raise exception 'assinatura não encontrada.' using errcode = 'P0002';
  end if;

  select * into v_existing
  from gestor.billing_agreements ba
  where ba.subscription_id = v_sub.id and ba.status <> 'CANCELLED'
  order by ba.created_at
  limit 1;
  if v_existing.id is not null then
    return jsonb_build_object('billingAgreementId', v_existing.id, 'created', false);
  end if;

  if v_sub.status not in ('PENDING_PAYMENT', 'WAITING_CARENCY', 'PROVISIONING', 'ACTIVE', 'OVERDUE') then
    return jsonb_build_object('created', false, 'skipped', 'SUBSCRIPTION_NOT_BILLABLE', 'status', v_sub.status);
  end if;
  if not gestor_private.tenant_uses_plan_jobs(v_sub.organization_id) then
    return jsonb_build_object('created', false, 'skipped', 'NOT_PLAN_TENANT');
  end if;

  select oi.order_id into v_order_id
  from gestor.order_items oi
  where oi.id = v_sub.order_item_id;
  if exists (
    select 1 from gestor.invoices i
    where i.organization_id = v_sub.organization_id
      and i.order_id = v_order_id
      and i.status <> 'CANCELLED'
  ) then
    return jsonb_build_object('created', false, 'skipped', 'LEGACY_BILLING');
  end if;

  -- Linhas do preço da venda (plan-sale). Sem linhas, a mensalidade gravada.
  v_lines := v_sub.snapshot #> '{pricing,lines}';
  if v_lines is null or jsonb_typeof(v_lines) <> 'array' or jsonb_array_length(v_lines) = 0 then
    if coalesce(v_sub.recurring_amount_cents, 0) > 0 then
      v_lines := jsonb_build_array(jsonb_build_object(
        'componentCode', v_sub.product_code || '_MONTHLY',
        'label', case when v_sub.product_code = 'TELEMEDICINE' then 'Mensalidade de telemedicina' else 'Mensalidade do plano' end,
        'cadence', 'RECURRING',
        'installments', 1,
        'totalAmountCents', v_sub.recurring_amount_cents::text
      ));
    else
      return jsonb_build_object('created', false, 'skipped', 'NO_AMOUNTS');
    end if;
  end if;

  for v_line in select value from jsonb_array_elements(v_lines)
  loop
    v_cadence := upper(coalesce(v_line->>'cadence', ''));
    v_total := coalesce(nullif(v_line->>'totalAmountCents', '')::bigint, 0);
    if v_cadence = 'INSTALLMENT' and v_total > 0 then
      v_has_installments := true;
      v_max_installments := greatest(v_max_installments, greatest(coalesce(nullif(v_line->>'installments', '')::integer, 1), 1));
    elsif v_cadence = 'RECURRING' and v_total > 0 then
      v_has_recurring := true;
    elsif v_cadence = 'ONE_TIME' and v_total > 0 then
      v_has_once := true;
    elsif v_cadence = 'DISCOUNT' and v_total < 0 then
      v_discount := v_discount + abs(v_total);
    end if;
  end loop;

  if not (v_has_installments or v_has_recurring or v_has_once) then
    return jsonb_build_object('created', false, 'skipped', 'NO_AMOUNTS');
  end if;

  -- Conta do cliente (família), criada se ainda não existe.
  select * into v_account
  from gestor.customer_accounts ca
  where ca.organization_id = v_sub.organization_id and ca.household_id = v_sub.household_id;
  if v_account.id is null then
    insert into gestor.customer_accounts (organization_id, account_kind, household_id, display_name, status)
    select h.organization_id, 'HOUSEHOLD', h.id, h.display_name, 'ACTIVE'
    from gestor.households h
    where h.id = v_sub.household_id
    on conflict (organization_id, household_id) do nothing;
    select * into v_account
    from gestor.customer_accounts ca
    where ca.organization_id = v_sub.organization_id and ca.household_id = v_sub.household_id;
  end if;

  v_rules := gestor_private.plan_rules(v_sub.organization_id);
  v_terms := gestor_private.plan_late_terms(v_sub.organization_id);
  v_today := gestor_private.organization_today(v_sub.organization_id);
  v_day := coalesce(
    v_sub.billing_day,
    case when gestor_private.plan_rule_int(v_rules, array['pricing','dueDate','fixedDay']) between 1 and 28
      then gestor_private.plan_rule_int(v_rules, array['pricing','dueDate','fixedDay']) end,
    least(extract(day from v_today)::integer, 28)
  );
  v_first_due := gestor_private.plan_due_date(v_today, v_day, 0);
  if v_first_due < v_today then
    v_first_due := gestor_private.plan_due_date(v_today, v_day, 1);
  end if;

  v_maintenance_rule := gestor_private.plan_rule_text(v_rules, array['pricing','maintenance','startsAt']);
  v_maintenance_first := case
    when v_maintenance_rule = 'AFTER_ADHESION_INSTALLMENTS' and v_has_installments
      then (v_first_due + make_interval(months => v_max_installments))::date
    else v_first_due
  end;

  insert into gestor.billing_agreements (
    organization_id, number, agreement_kind, source_kind, subscription_id, order_id,
    household_id, counterparty_id, customer_account_id, status, starts_at, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    terms_snapshot, metadata
  ) values (
    v_sub.organization_id,
    gestor_private.next_number(v_sub.organization_id, 'PLAN_BILLING'),
    case
      when v_has_recurring and (v_has_installments or v_has_once) then 'HYBRID'
      when v_has_recurring then 'RECURRING'
      when v_has_installments then 'FIXED_INSTALLMENTS'
      else 'ONE_TIME'
    end,
    'SUBSCRIPTION', v_sub.id, v_order_id,
    v_sub.household_id, v_account.counterparty_id, v_account.id,
    'ACTIVE', v_today, v_first_due, v_day,
    coalesce((v_terms->>'lateFeeBasisPoints')::integer, 0),
    0,
    coalesce((v_terms->>'graceDays')::integer, 0),
    jsonb_build_object(
      'displayName', case when v_sub.product_code = 'TELEMEDICINE' then 'Telemedicina' else 'Plano funerário' end,
      'productCode', v_sub.product_code,
      'lateInterestMonthlyBasisPoints', coalesce((v_terms->>'lateInterestMonthlyBasisPoints')::integer, 0),
      'lateTermsSource', coalesce(v_terms->>'source', 'PENDENTE_CLIENTE'),
      'maintenanceStartsAt', coalesce(v_maintenance_rule, 'WITH_FIRST_ADHESION_INSTALLMENT'),
      'dueDay', v_day,
      'dueDaySource', case when v_sub.billing_day is not null then 'SALE' else 'DEFAULT' end,
      'discountFirstCycleCents', v_discount,
      'pricingLines', v_lines
    ),
    jsonb_build_object('createdBy', 'gestor_private.ensure_subscription_billing_agreement')
  ) returning id into v_agreement_id;

  -- Cronogramas e componentes, um cronograma por tipo de cobrança.
  for v_line in select value from jsonb_array_elements(v_lines)
  loop
    v_cadence := upper(coalesce(v_line->>'cadence', ''));
    v_total := coalesce(nullif(v_line->>'totalAmountCents', '')::bigint, 0);
    v_installments := greatest(coalesce(nullif(v_line->>'installments', '')::integer, 1), 1);
    v_code := upper(regexp_replace(coalesce(nullif(v_line->>'componentCode', ''), 'ITEM'), '[^A-Za-z0-9_]', '_', 'g'));
    v_label := coalesce(nullif(v_line->>'label', ''), v_code);
    v_priority := v_priority + 1;

    if v_cadence = 'INSTALLMENT' and v_total > 0 then
      insert into gestor.billing_agreement_schedules (
        organization_id, billing_agreement_id, code, frequency, first_due_date,
        installment_count, generation_horizon_days, status, configuration
      ) values (
        v_sub.organization_id, v_agreement_id, 'ADESAO_' || v_code, 'MONTHLY', v_first_due,
        v_installments, 62, 'ACTIVE',
        jsonb_build_object('kind', 'ADHESION', 'componentCode', v_code)
      ) returning id into v_schedule_id;

      insert into gestor.billing_components (
        organization_id, billing_agreement_id, billing_schedule_id, code, component_kind, label,
        calculation_mode, amount_cents, frequency, starts_at, priority, configuration
      ) values (
        v_sub.organization_id, v_agreement_id, v_schedule_id, v_code, 'INSTALLMENT', v_label,
        'FIXED', v_total / v_installments, 'MONTHLY', v_first_due, v_priority,
        jsonb_build_object(
          'cadence', 'INSTALLMENT', 'totalAmountCents', v_total, 'installments', v_installments,
          'productCode', coalesce(v_line->>'productCode', v_sub.product_code), 'lineType', 'ADHESION'
        )
      );
    elsif v_cadence = 'RECURRING' and v_total > 0 then
      if v_monthly_schedule_id is null then
        insert into gestor.billing_agreement_schedules (
          organization_id, billing_agreement_id, code, frequency, first_due_date,
          generation_horizon_days, status, configuration
        ) values (
          v_sub.organization_id, v_agreement_id, 'MENSAL', 'MONTHLY', v_first_due,
          62, 'ACTIVE', jsonb_build_object('kind', 'MONTHLY')
        ) returning id into v_monthly_schedule_id;
      end if;

      insert into gestor.billing_components (
        organization_id, billing_agreement_id, billing_schedule_id, code, component_kind, label,
        calculation_mode, amount_cents, frequency, starts_at, priority, configuration
      ) values (
        v_sub.organization_id, v_agreement_id, v_monthly_schedule_id, v_code, 'RECURRING_FEE', v_label,
        'FIXED', v_total, 'MONTHLY',
        case when v_sub.product_code = 'TELEMEDICINE' then v_first_due else v_maintenance_first end,
        v_priority,
        jsonb_build_object(
          'cadence', 'RECURRING',
          'productCode', coalesce(v_line->>'productCode', v_sub.product_code),
          'lineType', case when coalesce(v_line->>'productCode', v_sub.product_code) = 'TELEMEDICINE'
            then 'TELEMEDICINE' else 'MAINTENANCE' end
        )
      );
    elsif v_cadence = 'ONE_TIME' and v_total > 0 then
      if v_once_schedule_id is null then
        insert into gestor.billing_agreement_schedules (
          organization_id, billing_agreement_id, code, frequency, first_due_date,
          installment_count, status, configuration
        ) values (
          v_sub.organization_id, v_agreement_id, 'UNICA', 'ONCE', v_first_due,
          1, 'ACTIVE', jsonb_build_object('kind', 'ONE_TIME')
        ) returning id into v_once_schedule_id;
      end if;

      insert into gestor.billing_components (
        organization_id, billing_agreement_id, billing_schedule_id, code, component_kind, label,
        calculation_mode, amount_cents, frequency, starts_at, priority, configuration
      ) values (
        v_sub.organization_id, v_agreement_id, v_once_schedule_id, v_code, 'OTHER', v_label,
        'FIXED', v_total, 'ONCE', v_first_due, v_priority,
        jsonb_build_object('cadence', 'ONE_TIME', 'productCode', coalesce(v_line->>'productCode', v_sub.product_code))
      );
    end if;
  end loop;

  -- Primeiras mensalidades: o 1º vencimento e os próximos dois meses.
  for v_schedule in
    select s.id from gestor.billing_agreement_schedules s
    where s.billing_agreement_id = v_agreement_id
    order by s.code
  loop
    v_generated := v_generated + coalesce((gestor_private.generate_billing_obligations(
      v_schedule.id, greatest(v_first_due, v_today + 62)
    )->>'generated')::integer, 0);
  end loop;

  -- Desconto do 1º ciclo (o mesmo que o preço da venda abate do 1º ciclo):
  -- abatimento na maior mensalidade do 1º vencimento, nunca acima dela.
  if v_discount > 0 then
    select ro.id, ro.original_amount_cents into v_first_obligation, v_first_amount
    from gestor.receivable_obligations ro
    where ro.billing_agreement_id = v_agreement_id and ro.due_date = v_first_due
    order by ro.original_amount_cents desc, ro.sequence
    limit 1;
    if v_first_obligation is not null then
      insert into gestor.receivable_adjustments (
        organization_id, receivable_obligation_id, adjustment_type, amount_cents, reason, calculation_snapshot
      ) values (
        v_sub.organization_id, v_first_obligation, 'DISCOUNT', -least(v_discount, v_first_amount),
        'Desconto da venda no 1º ciclo',
        jsonb_build_object('discountCents', v_discount, 'source', 'subscriptions.snapshot.pricing')
      );
    end if;
  end if;

  perform gestor_private.open_plan_obligations(v_sub.organization_id, v_today, v_agreement_id);

  update gestor.subscriptions
  set customer_account_id = coalesce(customer_account_id, v_account.id),
      updated_at = timezone('utc', now())
  where id = v_sub.id;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, new_data, metadata
  ) values (
    v_sub.organization_id, null, 'PLAN_BILLING', 'billing_agreements', v_agreement_id::text, 'INSERT',
    jsonb_build_object('subscriptionId', v_sub.id, 'firstDueDate', v_first_due, 'dueDay', v_day),
    jsonb_build_object('obligationsGenerated', v_generated)
  );

  return jsonb_build_object(
    'billingAgreementId', v_agreement_id,
    'created', true,
    'firstDueDate', v_first_due,
    'dueDay', v_day,
    'obligationsGenerated', v_generated
  );
end;
$$;

-- Abre (PLANNED → OPEN) as mensalidades do mês. Abre tudo que vence até o fim
-- do mês corrente ou nos próximos N dias, o que for mais longe.
-- N = planRules.pricing.dueDate.sendDaysBefore; pendente = 0 (só o mês).
create or replace function gestor_private.open_plan_obligations(
  target_organization_id uuid,
  target_date date default null,
  target_billing_agreement_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(target_date, gestor_private.organization_today(target_organization_id));
  v_lead integer;
  v_limit date;
  v_count integer;
begin
  v_lead := greatest(coalesce(gestor_private.plan_rule_int(
    gestor_private.plan_rules(target_organization_id), array['pricing','dueDate','sendDaysBefore']
  ), 0), 0);
  v_limit := greatest(
    (date_trunc('month', v_today) + interval '1 month - 1 day')::date,
    v_today + v_lead
  );

  update gestor.receivable_obligations ro
  set status = 'OPEN', updated_at = timezone('utc', now())
  from gestor.billing_agreements ba
  where ba.id = ro.billing_agreement_id
    and ba.organization_id = target_organization_id
    and ba.source_kind = 'SUBSCRIPTION'
    and ba.status in ('ACTIVE', 'SUSPENDED')
    and (target_billing_agreement_id is null or ba.id = target_billing_agreement_id)
    and ro.organization_id = target_organization_id
    and ro.status = 'PLANNED'
    and ro.due_date <= v_limit;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Rotina do GENERATE_INVOICES para planos: acordo para assinatura assinada
-- (PENDING_PAYMENT) que ainda não tem (rede de segurança do gatilho),
-- mensalidades dos próximos meses e abertura das do mês. Assinatura já ativa
-- sem acordo (carteira antiga, importação) não começa a ser cobrada sozinha:
-- precisa de gestor_private.ensure_subscription_billing_agreement chamado de propósito.
create or replace function gestor_private.plan_generate_invoices(
  target_organization_id uuid,
  target_date date default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(target_date, gestor_private.organization_today(target_organization_id));
  v_sub record;
  v_schedule record;
  v_result jsonb;
  v_agreements integer := 0;
  v_generated integer := 0;
  v_opened integer := 0;
begin
  if not gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    return jsonb_build_object('agreementsCreated', 0, 'generated', 0, 'opened', 0, 'skipped', 'NOT_PLAN_TENANT');
  end if;

  for v_sub in
    select s.id
    from gestor.subscriptions s
    where s.organization_id = target_organization_id
      and s.status = 'PENDING_PAYMENT'
      and not exists (
        select 1 from gestor.billing_agreements ba
        where ba.subscription_id = s.id and ba.status <> 'CANCELLED'
      )
    order by s.created_at
  loop
    v_result := gestor_private.ensure_subscription_billing_agreement(v_sub.id);
    if coalesce((v_result->>'created')::boolean, false) then
      v_agreements := v_agreements + 1;
    end if;
  end loop;

  for v_schedule in
    select s.id, s.generation_horizon_days
    from gestor.billing_agreement_schedules s
    join gestor.billing_agreements ba on ba.id = s.billing_agreement_id
    where ba.organization_id = target_organization_id
      and ba.source_kind = 'SUBSCRIPTION'
      and ba.status = 'ACTIVE'
      and s.status = 'ACTIVE'
    order by s.created_at
    for update of s skip locked
  loop
    v_generated := v_generated + coalesce((gestor_private.generate_billing_obligations(
      v_schedule.id, v_today + least(v_schedule.generation_horizon_days, 62)
    )->>'generated')::integer, 0);
  end loop;

  v_opened := gestor_private.open_plan_obligations(target_organization_id, v_today, null);

  return jsonb_build_object(
    'agreementsCreated', v_agreements,
    'generated', v_generated,
    'opened', v_opened,
    'targetDate', v_today
  );
end;
$$;

-- Contrato assinado (assinatura PENDING_PAYMENT): acordo e 1ª mensalidade.
create or replace function gestor_private.subscription_billing_agreement_on_signature()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform gestor_private.ensure_subscription_billing_agreement(new.id);
  return new;
end;
$$;

drop trigger if exists subscriptions_billing_agreement_on_signature on gestor.subscriptions;
create trigger subscriptions_billing_agreement_on_signature
after update of status on gestor.subscriptions
for each row
when (new.status = 'PENDING_PAYMENT' and old.status is distinct from 'PENDING_PAYMENT')
execute function gestor_private.subscription_billing_agreement_on_signature();

revoke all on function gestor_private.ensure_subscription_billing_agreement(uuid) from public, anon, authenticated;
revoke all on function gestor_private.open_plan_obligations(uuid, date, uuid) from public, anon, authenticated;
revoke all on function gestor_private.plan_generate_invoices(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.subscription_billing_agreement_on_signature() from public, anon, authenticated;
grant execute on function gestor_private.ensure_subscription_billing_agreement(uuid) to service_role;
grant execute on function gestor_private.open_plan_obligations(uuid, date, uuid) to service_role;
grant execute on function gestor_private.plan_generate_invoices(uuid, date) to service_role;

-- ---------------------------------------------------------------------------
-- 5. Primeira cobrança antiga: gateway da empresa e sem cobrança em dobro
-- ---------------------------------------------------------------------------
-- Igual à 202610180010, exceto: provider = gateway da empresa
-- (gestor_private.payment_gateway_for; sem configuração continua MANUAL) e recusa quando
-- uma assinatura do pedido já tem acordo no motor universal.
create or replace function gestor.command_create_billing(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  order_id uuid := (input->>'orderId')::uuid;
  invoice_id uuid;
  invoice_number text;
  charge_id uuid;
  line jsonb;
  allocation jsonb;
  order_item_id uuid;
  invoice_item_id uuid;
  split_rule_id uuid;
  line_type text;
  quote jsonb := input->'quote';
  skipped_allocations jsonb := '[]'::jsonb;
  v_provider text;
begin
  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'finance.write') then
    raise exception 'Finance permission required';
  end if;

  if exists (
    select 1
    from gestor.billing_agreements ba
    join gestor.subscriptions s on s.id = ba.subscription_id
    join gestor.order_items oi on oi.id = s.order_item_id
    where oi.order_id = order_id
      and ba.organization_id = target_org_id
      and ba.status <> 'CANCELLED'
  ) then
    raise exception 'Order already billed by the universal billing engine';
  end if;

  v_provider := coalesce(gestor_private.payment_gateway_for(target_org_id)->>'gateway', 'MANUAL');

  invoice_number := gestor_private.next_number(target_org_id, 'INVOICE');

  insert into gestor.invoices (
    organization_id,
    household_id,
    order_id,
    number,
    status,
    issue_date,
    due_date,
    subtotal_cents,
    discount_cents,
    total_cents
  ) values (
    target_org_id,
    (input->>'householdId')::uuid,
    order_id,
    invoice_number,
    'OPEN',
    current_date,
    (input->>'dueDate')::date,
    (quote->>'grandFirstCycleCents')::bigint,
    abs(least((quote->>'discountTotalCents')::bigint, 0)),
    (quote->>'grandFirstCycleCents')::bigint
  ) returning id into invoice_id;

  for line in select value from jsonb_array_elements(quote->'lines')
  loop
    select oi.id into order_item_id
    from gestor.order_items oi
    where oi.order_id = order_id
      and oi.product_code = line->>'productCode'
    order by oi.created_at
    limit 1;

    line_type := case
      when upper(line->>'componentCode') like '%ADHESION%' then 'ADHESION'
      when upper(line->>'componentCode') like '%MAINTENANCE%' then 'MAINTENANCE'
      when line->>'productCode' = 'TELEMEDICINE' then 'TELEMEDICINE'
      when line->>'cadence' = 'DISCOUNT' then 'DISCOUNT'
      when line->>'cadence' = 'INSTALLMENT' then 'INSTALLMENT'
      else 'ADDON'
    end;

    insert into gestor.invoice_items (
      organization_id,
      invoice_id,
      order_item_id,
      subscription_id,
      product_code,
      line_type,
      description,
      quantity,
      unit_amount_cents,
      total_amount_cents,
      pricing_snapshot
    ) values (
      target_org_id,
      invoice_id,
      order_item_id,
      (select s.id from gestor.subscriptions s where s.order_item_id = order_item_id),
      line->>'productCode',
      line_type,
      coalesce(line->>'label', line->>'componentCode'),
      (line->>'quantity')::integer,
      (line->>'unitAmountCents')::bigint,
      case
        when line->>'cadence' = 'INSTALLMENT'
          then (line->>'totalAmountCents')::bigint / greatest((line->>'installments')::integer, 1)
        else (line->>'totalAmountCents')::bigint
      end,
      line
    );
  end loop;

  insert into gestor.charges (
    organization_id,
    invoice_id,
    provider,
    idempotency_key,
    method,
    status,
    amount_cents,
    due_date
  ) values (
    target_org_id,
    invoice_id,
    v_provider,
    input->>'idempotencyKey',
    input->>'method',
    'CREATED',
    (quote->>'grandFirstCycleCents')::bigint,
    (input->>'dueDate')::date
  ) returning id into charge_id;

  for allocation in select value from jsonb_array_elements(coalesce(input->'allocations', '[]'::jsonb))
  loop
    split_rule_id := null;

    select sr.id into split_rule_id
    from gestor.split_rules sr
    where sr.organization_id = target_org_id
      and sr.product_code = allocation->>'productCode'
      and sr.version = (allocation->>'ruleVersion')::integer
      and sr.status = 'ACTIVE'
      and sr.effective_from <= current_date
      and (sr.effective_to is null or sr.effective_to >= current_date)
    order by sr.effective_from desc
    limit 1;

    if split_rule_id is null then
      if exists (
        select 1 from gestor.split_rules sr
        where sr.organization_id = target_org_id
          and sr.product_code = allocation->>'productCode'
          and sr.status = 'ACTIVE'
          and sr.effective_from <= current_date
          and (sr.effective_to is null or sr.effective_to >= current_date)
      ) then
        raise exception 'Active split rule not found for product % version %',
          allocation->>'productCode', allocation->>'ruleVersion';
      end if;

      skipped_allocations := skipped_allocations || jsonb_build_array(jsonb_build_object(
        'productCode', allocation->>'productCode',
        'recipientCode', allocation->>'recipientCode',
        'amountCents', allocation->>'amountCents',
        'reason', 'NO_ACTIVE_SPLIT_RULE'
      ));
      continue;
    end if;

    select ii.id into invoice_item_id
    from gestor.invoice_items ii
    where ii.invoice_id = invoice_id
      and ii.product_code = allocation->>'productCode'
    order by ii.created_at
    limit 1;

    insert into gestor.charge_split_allocations (
      organization_id,
      charge_id,
      invoice_item_id,
      split_rule_id,
      split_rule_version,
      product_code,
      recipient_code,
      amount_cents,
      status
    ) values (
      target_org_id,
      charge_id,
      invoice_item_id,
      split_rule_id,
      (allocation->>'ruleVersion')::integer,
      allocation->>'productCode',
      allocation->>'recipientCode',
      (allocation->>'amountCents')::bigint,
      'EXPECTED'
    );
  end loop;

  update gestor.orders set status = 'AWAITING_PAYMENT' where id = order_id;
  update gestor.contracts
  set status = case when status = 'SIGNED' then 'AWAITING_FIRST_PAYMENT' else status end
  where gestor.contracts.order_id = order_id;

  return jsonb_build_object(
    'invoiceId', invoice_id,
    'chargeId', charge_id,
    'chargeAmountCents', quote->>'grandFirstCycleCents',
    'idempotencyKey', input->>'idempotencyKey',
    'splitAllocationsSkipped', skipped_allocations,
    'provider', v_provider
  );
end;
$$;

revoke all on function gestor.command_create_billing(jsonb) from public, anon;
grant execute on function gestor.command_create_billing(jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Catálogo modelo: data de São Paulo, chaves e rotinas
-- ---------------------------------------------------------------------------
-- Igual à 202609200014, exceto:
--   * effective_from no dia da empresa (São Paulo), não em current_date (UTC);
--     linha já existente com data à frente volta para a menor data (corrige o
--     que foi gravado em UTC);
--   * cria as chaves liga/desliga da empresa, todas desligadas, sem mexer em
--     chave que já existe (mesma lista da 202609200007);
--   * cria as rotinas padrão que faltam (gestor_private.ensure_default_scheduled_jobs).
create or replace function gestor_private.apply_funeral_telemedicine_template(
  target_organization_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := gestor_private.organization_today(target_organization_id);
  v_funeral_product uuid;
  v_telemedicine_product uuid;
  v_funeral_version uuid;
  v_telemedicine_version uuid;
  v_funeral_pricing uuid;
  v_telemedicine_pricing uuid;
  v_funeral_offer uuid;
  v_telemedicine_offer uuid;
  v_combo_offer uuid;
  v_benefit record;
begin
  insert into gestor.products (
    organization_id, code, name, product_type, owner_code, provider_code, status
  )
  values (
    target_organization_id, 'FUNERAL', 'Plano Funerário',
    'FUNERAL', 'LUTO_CRUZEIRO', 'LUTO_CRUZEIRO', 'ACTIVE'
  )
  on conflict (organization_id, code) do update
  set name = excluded.name, status = 'ACTIVE'
  returning id into v_funeral_product;

  insert into gestor.products (
    organization_id, code, name, product_type, owner_code, provider_code, status
  )
  values (
    target_organization_id, 'TELEMEDICINE', 'Telemedicina MobiMedical',
    'TELEMEDICINE', 'YATTA', 'MOBIMEDICAL', 'ACTIVE'
  )
  on conflict (organization_id, code) do update
  set name = excluded.name, status = 'ACTIVE'
  returning id into v_telemedicine_product;

  insert into gestor.product_versions (
    organization_id, product_id, version, name, description, effective_from,
    waiting_period_days, coverage_area, limits, exclusions, terms_snapshot, status
  )
  values (
    target_organization_id, v_funeral_product, 1, 'Plano Funerário v1',
    'Configuração inicial bloqueada para produção até aprovação comercial e jurídica.',
    v_today, 0, '{}'::jsonb, '{}'::jsonb, '[]'::jsonb,
    '{"draft": true, "productionBlocked": true}'::jsonb, 'ACTIVE'
  )
  on conflict (product_id, version) do update
  set name = excluded.name,
      description = excluded.description,
      terms_snapshot = excluded.terms_snapshot,
      effective_from = least(gestor.product_versions.effective_from, excluded.effective_from)
  returning id into v_funeral_version;

  insert into gestor.product_versions (
    organization_id, product_id, version, name, description, effective_from,
    waiting_period_days, coverage_area, limits, exclusions, terms_snapshot, status
  )
  values (
    target_organization_id, v_telemedicine_product, 1, 'Telemedicina v1',
    'Configuração inicial MobiMedical bloqueada até homologação da API e preço do canal.',
    v_today, 0, '{}'::jsonb, '{}'::jsonb, '[]'::jsonb,
    '{"draft": true, "productionBlocked": true}'::jsonb, 'ACTIVE'
  )
  on conflict (product_id, version) do update
  set name = excluded.name,
      description = excluded.description,
      terms_snapshot = excluded.terms_snapshot,
      effective_from = least(gestor.product_versions.effective_from, excluded.effective_from)
  returning id into v_telemedicine_version;

  for v_benefit in
    select * from (values
      ('FUNERAL_ASSISTANCE', 'Assistência Funeral', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('TRANSFER', 'Translado', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('CREMATION', 'Cremação', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('OSSUARY', 'Ossuário', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('BURIAL', 'Sepultamento', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('PEDRO_FUSS', 'Cemitério Pedro Fuss', 'FUNERAL', 'PEDRO_FUSS')
    ) as b(code, name, benefit_type, provider_reference)
  loop
    insert into gestor.benefits (
      organization_id, code, name, benefit_type, provider_reference, status
    )
    values (
      target_organization_id, v_benefit.code, v_benefit.name,
      v_benefit.benefit_type, v_benefit.provider_reference, 'ACTIVE'
    )
    on conflict (organization_id, code) do update
    set name = excluded.name, status = 'ACTIVE';

    insert into gestor.product_version_benefits (
      product_version_id, benefit_id, included, limits
    )
    select v_funeral_version, b.id, true, '{}'::jsonb
    from gestor.benefits b
    where b.organization_id = target_organization_id
      and b.code = v_benefit.code
    on conflict do nothing;
  end loop;

  insert into gestor.pricing_rules (
    organization_id, product_version_id, version, name, currency,
    effective_from, status, metadata
  )
  values (
    target_organization_id, v_funeral_version, 1, 'Preço Funeral — Rascunho',
    'BRL', v_today, 'ACTIVE',
    '{"demo": true, "productionPricePending": true}'::jsonb
  )
  on conflict (product_version_id, version) do update
  set name = excluded.name,
      metadata = excluded.metadata,
      effective_from = least(gestor.pricing_rules.effective_from, excluded.effective_from)
  returning id into v_funeral_pricing;

  insert into gestor.pricing_rules (
    organization_id, product_version_id, version, name, currency,
    effective_from, status, metadata
  )
  values (
    target_organization_id, v_telemedicine_version, 1,
    'Preço Telemedicina — Rascunho', 'BRL', v_today, 'ACTIVE',
    '{"demo": true, "productionPricePending": true}'::jsonb
  )
  on conflict (product_version_id, version) do update
  set name = excluded.name,
      metadata = excluded.metadata,
      effective_from = least(gestor.pricing_rules.effective_from, excluded.effective_from)
  returning id into v_telemedicine_pricing;

  insert into gestor.pricing_components (
    organization_id, pricing_rule_id, code, label, component_type,
    amount_cents, installments, applies_to_roles, required,
    selected_by_default, sort_order, metadata
  )
  values (
    target_organization_id, v_funeral_pricing, 'FUNERAL_ADHESION',
    'Adesão funerária por vida — demo', 'INSTALLMENT_PER_PERSON',
    50000, 10, array['PRIMARY_HOLDER', 'SECONDARY_HOLDER', 'DEPENDENT'],
    true, true, 1,
    '{"demo": true, "productionBlocked": true}'::jsonb
  )
  on conflict (pricing_rule_id, code) do update
  set amount_cents = excluded.amount_cents,
      installments = excluded.installments,
      metadata = excluded.metadata;

  insert into gestor.pricing_components (
    organization_id, pricing_rule_id, code, label, component_type,
    basis_points, base_component_code, applies_to_roles, required,
    selected_by_default, sort_order, metadata
  )
  values (
    target_organization_id, v_funeral_pricing, 'FUNERAL_MAINTENANCE',
    'Manutenção mensal — demo', 'RECURRING_PERCENTAGE_OF_BASE',
    100, 'FUNERAL_ADHESION', '{}'::text[], true, true, 2,
    '{"demo": true, "productionBlocked": true}'::jsonb
  )
  on conflict (pricing_rule_id, code) do update
  set basis_points = excluded.basis_points,
      base_component_code = excluded.base_component_code,
      metadata = excluded.metadata;

  insert into gestor.pricing_components (
    organization_id, pricing_rule_id, code, label, component_type,
    amount_cents, applies_to_roles, required,
    selected_by_default, sort_order, metadata
  )
  values (
    target_organization_id, v_telemedicine_pricing, 'TELEMEDICINE_MONTHLY',
    'Telemedicina por vida — demo', 'RECURRING_PER_PERSON',
    3990, array['TELEMEDICINE_BENEFICIARY'], true, true, 1,
    '{"demo": true, "productionPricePending": true}'::jsonb
  )
  on conflict (pricing_rule_id, code) do update
  set amount_cents = excluded.amount_cents,
      metadata = excluded.metadata;

  insert into gestor.offers (
    organization_id, code, name, offer_type, effective_from, status, metadata
  )
  values (
    target_organization_id, 'FUNERAL_ONLY', 'Plano Funerário',
    'FUNERAL_ONLY', v_today, 'ACTIVE', '{"draft": true}'::jsonb
  )
  on conflict (organization_id, code) do update
  set name = excluded.name, status = 'ACTIVE',
      effective_from = least(gestor.offers.effective_from, excluded.effective_from)
  returning id into v_funeral_offer;

  insert into gestor.offers (
    organization_id, code, name, offer_type, effective_from, status, metadata
  )
  values (
    target_organization_id, 'TELEMEDICINE_ONLY', 'Telemedicina',
    'TELEMEDICINE_ONLY', v_today, 'ACTIVE', '{"draft": true}'::jsonb
  )
  on conflict (organization_id, code) do update
  set name = excluded.name, status = 'ACTIVE',
      effective_from = least(gestor.offers.effective_from, excluded.effective_from)
  returning id into v_telemedicine_offer;

  insert into gestor.offers (
    organization_id, code, name, offer_type, effective_from, status, metadata
  )
  values (
    target_organization_id, 'COMBO', 'Proteção Funeral + Saúde',
    'COMBO', v_today, 'ACTIVE', '{"draft": true}'::jsonb
  )
  on conflict (organization_id, code) do update
  set name = excluded.name, status = 'ACTIVE',
      effective_from = least(gestor.offers.effective_from, excluded.effective_from)
  returning id into v_combo_offer;

  insert into gestor.offer_items (
    organization_id, offer_id, product_version_id, pricing_rule_id,
    required, activation_independent, cancellation_independent, sort_order
  )
  values
    (target_organization_id, v_funeral_offer, v_funeral_version, v_funeral_pricing, true, true, true, 1),
    (target_organization_id, v_telemedicine_offer, v_telemedicine_version, v_telemedicine_pricing, true, true, true, 1),
    (target_organization_id, v_combo_offer, v_funeral_version, v_funeral_pricing, true, true, true, 1),
    (target_organization_id, v_combo_offer, v_telemedicine_version, v_telemedicine_pricing, true, true, true, 2)
  on conflict (offer_id, product_version_id) do update
  set pricing_rule_id = excluded.pricing_rule_id,
      activation_independent = true,
      cancellation_independent = true;

  insert into gestor.integration_connections (
    organization_id, provider, mode, status, configuration
  )
  values
    (target_organization_id, 'EVA', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb),
    (target_organization_id, 'MANUAL', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb),
    (target_organization_id, 'MOBIMEDICAL', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb),
    (target_organization_id, 'SIGNATURE', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb)
  on conflict (organization_id, provider) do update
  set mode = 'FAKE',
      status = 'HEALTHY',
      configuration = excluded.configuration,
      updated_at = timezone('utc', now());

  -- Chaves liga/desliga (mesma lista da 202609200007), todas desligadas.
  insert into gestor.system_switches (organization_id, switch_key, enabled, reason, configuration)
  select target_organization_id, k.switch_key, false,
         'Bloqueado até homologação e aprovação de produção.', '{}'::jsonb
  from (values
    ('billing.create_external_charges'),
    ('billing.pix'),
    ('billing.boleto'),
    ('billing.split'),
    ('telemedicine.provision'),
    ('eva.publish'),
    ('signature.send'),
    ('subscriptions.auto_suspend'),
    ('collections.auto_contact'),
    ('commission.auto_pay')
  ) as k(switch_key)
  on conflict (organization_id, switch_key) do nothing;

  perform gestor_private.ensure_default_scheduled_jobs(target_organization_id);

  return jsonb_build_object(
    'funeralProductId', v_funeral_product,
    'telemedicineProductId', v_telemedicine_product,
    'funeralOfferId', v_funeral_offer,
    'telemedicineOfferId', v_telemedicine_offer,
    'comboOfferId', v_combo_offer
  );
end;
$$;

revoke all on function gestor_private.apply_funeral_telemedicine_template(uuid) from public, anon, authenticated;
grant execute on function gestor_private.apply_funeral_telemedicine_template(uuid) to service_role;

commit;

reset search_path;
