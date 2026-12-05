-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200030_luto_inadimplencia.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente G15 / L28 (Cruzeiro do Sul): inadimplência do plano.
--
-- Política (planRules.delinquencyPolicy, todos pendentes do cliente):
--   suspendTelemedicineAfterDays (X): suspende a telemedicina da família e
--     avisa a EVA para inativar as vidas na LSX (outbox EVA,
--     telemedicine.subscription.suspended.v1);
--   suspendFuneralCoverageAfterDays (Y): suspende a cobertura funeral
--     (assinatura, pessoas e funeral_coverages);
--   cancelAfterDays (Z): cancela as assinaturas da família (a dívida vencida
--     continua cobrável; as mensalidades futuras são canceladas).
--   null, texto (PENDENTE_CLIENTE) ou ausente = nunca. Sem decisão nada muda.
-- Os dias contam do vencimento mais antigo ainda em aberto entre as
-- mensalidades de plano da família (todas as assinaturas dela).
--
-- Chave subscriptions.auto_suspend (system_switches, desligada por padrão):
-- desligada, a rotina só conta quem seria suspenso (dryRun) e não muda nada.
--
-- Reativação: quando a família quita tudo que estava vencido (pagamento pelo
-- Asaas ou baixa manual), as suspensões por atraso são desfeitas na hora
-- (gestor_private.plan_after_payment) e a EVA recebe telemedicine.subscription.reactivated.v1.
-- Cancelamento não é desfeito automaticamente (regra de reativação pendente).
-- Suspensão feita à mão (outro motivo) nunca é desfeita por esta rotina.
--
-- Rotinas (gestor_private.run_safe_job_handler, compartilhado com o Flow; todos os tipos
-- repetidos da 202610170022):
--   GENERATE_INVOICES: a de antes + gestor_private.plan_generate_invoices (L15);
--   MARK_OVERDUE: a de antes + mensalidades de plano vencidas viram OVERDUE;
--   SUSPEND_BENEFITS: gestor_private.plan_apply_delinquency (antes devolvia DELEGATED);
-- e a lista padrão de rotinas de planos ganha SUSPEND_BENEFITS (lista inteira
-- repetida; o tipo já existe na check constraint desde a 202609200005).

-- ---------------------------------------------------------------------------
-- 1. Atraso das mensalidades de plano
-- ---------------------------------------------------------------------------

create or replace function gestor_private.mark_plan_obligations_overdue(
  target_organization_id uuid,
  target_date date default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(target_date, gestor_private.organization_today(target_organization_id));
  v_count integer;
begin
  update gestor.receivable_obligations ro
  set status = 'OVERDUE', updated_at = timezone('utc', now())
  from gestor.billing_agreements ba
  where ba.id = ro.billing_agreement_id
    and ba.organization_id = target_organization_id
    and ba.source_kind = 'SUBSCRIPTION'
    and ro.organization_id = target_organization_id
    and ro.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID')
    and ro.due_date < v_today
    and ro.paid_amount_cents < ro.original_amount_cents + ro.correction_cents - ro.waived_amount_cents;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Dias de atraso da família: do vencimento mais antigo com saldo em aberto.
create or replace function gestor_private.plan_household_days_overdue(
  target_organization_id uuid,
  target_household_id uuid,
  target_date date
)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(max(target_date - ro.due_date), 0)::integer
  from gestor.receivable_obligations ro
  join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
  where ba.organization_id = target_organization_id
    and ba.household_id = target_household_id
    and ba.source_kind = 'SUBSCRIPTION'
    and ro.status in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID')
    and ro.due_date < target_date
    and ro.original_amount_cents + ro.correction_cents
      + coalesce((select sum(a.amount_cents) from gestor.receivable_adjustments a
                  where a.receivable_obligation_id = ro.id), 0)
      - ro.paid_amount_cents - ro.waived_amount_cents > 0;
$$;

-- ---------------------------------------------------------------------------
-- 2. Suspensão, cancelamento e reativação de uma família
-- ---------------------------------------------------------------------------

create or replace function gestor_private.plan_apply_delinquency_for_household(
  target_organization_id uuid,
  target_household_id uuid,
  target_date date default null,
  allow_suspend boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := coalesce(target_date, gestor_private.organization_today(target_organization_id));
  v_rules jsonb := gestor_private.plan_rules(target_organization_id);
  v_tele_days integer := gestor_private.plan_rule_int(v_rules, array['delinquencyPolicy','suspendTelemedicineAfterDays']);
  v_funeral_days integer := gestor_private.plan_rule_int(v_rules, array['delinquencyPolicy','suspendFuneralCoverageAfterDays']);
  v_cancel_days integer := gestor_private.plan_rule_int(v_rules, array['delinquencyPolicy','cancelAfterDays']);
  v_new_waiting integer := gestor_private.plan_rule_int(v_rules, array['delinquencyPolicy','reactivation','newWaitingPeriodDays']);
  v_enabled boolean := gestor_private.action_enabled(target_organization_id, 'subscriptions.auto_suspend');
  v_days integer;
  v_sub record;
  v_lives jsonb;
  v_correlation uuid;
  v_stage text;
  v_status text;
  v_ends date;
  v_suspended integer := 0;
  v_cancelled integer := 0;
  v_reactivated integer := 0;
  v_candidates integer := 0;
begin
  v_days := gestor_private.plan_household_days_overdue(target_organization_id, target_household_id, v_today);

  for v_sub in
    select s.*, o.correlation_id as order_correlation_id, o.id as order_id
    from gestor.subscriptions s
    join gestor.order_items oi on oi.id = s.order_item_id
    join gestor.orders o on o.id = oi.order_id
    where s.organization_id = target_organization_id
      and s.household_id = target_household_id
      and exists (
        select 1 from gestor.billing_agreements ba
        where ba.subscription_id = s.id and ba.source_kind = 'SUBSCRIPTION' and ba.status <> 'CANCELLED'
      )
    order by s.created_at
    for update of s
  loop
    v_correlation := coalesce(v_sub.order_correlation_id, v_sub.id);
    select coalesce(jsonb_agg(jsonb_build_object(
             'subscriptionMemberId', sm.id, 'personId', sm.person_id, 'role', sm.role
           ) order by sm.role desc, sm.created_at), '[]'::jsonb)
    into v_lives
    from gestor.subscription_members sm
    where sm.subscription_id = v_sub.id and sm.status <> 'CANCELLED';

    -- Reativação: nada vencido e suspensão por atraso.
    if v_days = 0 and v_sub.status = 'SUSPENDED'
       and v_sub.suspension_reason in ('DELINQUENCY_TELEMEDICINE', 'DELINQUENCY_FUNERAL') then
      v_ends := v_sub.waiting_period_ends_at;
      if v_new_waiting is not null and v_new_waiting > 0 then
        v_ends := greatest(coalesce(v_ends, v_today), v_today + v_new_waiting);
      end if;
      -- Telemedicina que ainda não tinha sido ativada na EVA volta a PROVISIONING.
      v_status := case
        when v_sub.product_code = 'TELEMEDICINE'
          and v_sub.snapshot #>> '{delinquency,previousStatus}' = 'PROVISIONING' then 'PROVISIONING'
        when v_ends is not null and v_ends > v_today then 'WAITING_CARENCY'
        else 'ACTIVE'
      end;

      update gestor.subscriptions
      set status = v_status,
          suspended_at = null,
          suspension_reason = null,
          waiting_period_ends_at = v_ends,
          snapshot = snapshot || jsonb_build_object('delinquency', jsonb_build_object(
            'stage', 'REACTIVATED', 'reactivatedAt', timezone('utc', now()),
            'previousReason', v_sub.suspension_reason
          )),
          updated_at = timezone('utc', now())
      where id = v_sub.id;

      update gestor.subscription_members
      set status = case when v_ends is not null and v_ends > v_today then 'WAITING_CARENCY' else 'ACTIVE' end,
          waiting_period_ends_at = coalesce(v_ends, waiting_period_ends_at),
          updated_at = timezone('utc', now())
      where subscription_id = v_sub.id and status = 'SUSPENDED';

      update gestor.funeral_coverages
      set status = 'ACTIVE',
          waiting_period_ends_at = case
            when v_new_waiting is not null and v_new_waiting > 0
              then greatest(coalesce(waiting_period_ends_at, v_today), v_today + v_new_waiting)
            else waiting_period_ends_at
          end
      where subscription_id = v_sub.id and status = 'SUSPENDED';

      update gestor.contracts
      set status = 'ACTIVE', updated_at = timezone('utc', now())
      where id = v_sub.contract_id and status = 'SUSPENDED';

      perform gestor_private.enqueue_outbox(
        target_organization_id, 'EVA',
        case when v_sub.product_code = 'TELEMEDICINE' then 'telemedicine.subscription.reactivated.v1'
          else 'funeral.subscription.reactivated.v1' end,
        'subscription', v_sub.id, v_correlation,
        jsonb_build_object(
          'eventType', case when v_sub.product_code = 'TELEMEDICINE' then 'telemedicine.subscription.reactivated.v1'
            else 'funeral.subscription.reactivated.v1' end,
          'subscriptionId', v_sub.id,
          'orderId', v_sub.order_id,
          'productCode', v_sub.product_code,
          'action', 'ACTIVATE',
          'reason', 'PAYMENT_RECEIVED',
          'lives', v_lives
        )
      );
      v_reactivated := v_reactivated + 1;
      continue;
    end if;

    continue when not allow_suspend or v_days = 0;
    continue when v_sub.status not in ('ACTIVE', 'WAITING_CARENCY', 'PROVISIONING', 'OVERDUE', 'SUSPENDED');

    v_stage := case
      when v_cancel_days is not null and v_days >= v_cancel_days then 'CANCEL'
      when v_sub.product_code = 'TELEMEDICINE' and v_tele_days is not null and v_days >= v_tele_days then 'SUSPEND'
      when v_sub.product_code = 'FUNERAL' and v_funeral_days is not null and v_days >= v_funeral_days then 'SUSPEND'
    end;
    continue when v_stage is null;
    continue when v_stage = 'SUSPEND' and v_sub.status = 'SUSPENDED';
    -- Suspensão manual (outro motivo) não é trocada por cancelamento automático.
    continue when v_sub.status = 'SUSPENDED'
      and coalesce(v_sub.suspension_reason, '') not in ('DELINQUENCY_TELEMEDICINE', 'DELINQUENCY_FUNERAL');

    v_candidates := v_candidates + 1;
    continue when not v_enabled;

    if v_stage = 'SUSPEND' then
      update gestor.subscriptions
      set status = 'SUSPENDED',
          suspended_at = timezone('utc', now()),
          suspension_reason = case when v_sub.product_code = 'TELEMEDICINE'
            then 'DELINQUENCY_TELEMEDICINE' else 'DELINQUENCY_FUNERAL' end,
          snapshot = snapshot || jsonb_build_object('delinquency', jsonb_build_object(
            'stage', 'SUSPENDED', 'daysOverdue', v_days, 'previousStatus', v_sub.status,
            'suspendedAt', timezone('utc', now())
          )),
          updated_at = timezone('utc', now())
      where id = v_sub.id;

      update gestor.subscription_members
      set status = 'SUSPENDED', updated_at = timezone('utc', now())
      where subscription_id = v_sub.id and status in ('PENDING', 'WAITING_CARENCY', 'ACTIVE');

      update gestor.funeral_coverages
      set status = 'SUSPENDED'
      where subscription_id = v_sub.id and status = 'ACTIVE';

      update gestor.contracts
      set status = 'SUSPENDED', updated_at = timezone('utc', now())
      where id = v_sub.contract_id and status = 'ACTIVE';

      perform gestor_private.enqueue_outbox(
        target_organization_id, 'EVA',
        case when v_sub.product_code = 'TELEMEDICINE' then 'telemedicine.subscription.suspended.v1'
          else 'funeral.subscription.suspended.v1' end,
        'subscription', v_sub.id, v_correlation,
        jsonb_build_object(
          'eventType', case when v_sub.product_code = 'TELEMEDICINE' then 'telemedicine.subscription.suspended.v1'
            else 'funeral.subscription.suspended.v1' end,
          'subscriptionId', v_sub.id,
          'orderId', v_sub.order_id,
          'productCode', v_sub.product_code,
          'action', 'INACTIVATE',
          'reason', 'DELINQUENCY',
          'daysOverdue', v_days,
          'lives', v_lives
        )
      );
      v_suspended := v_suspended + 1;
    else
      update gestor.subscriptions
      set status = 'CANCELLED',
          cancelled_at = timezone('utc', now()),
          cancellation_reason = 'DELINQUENCY',
          snapshot = snapshot || jsonb_build_object('delinquency', jsonb_build_object(
            'stage', 'CANCELLED', 'daysOverdue', v_days, 'previousStatus', v_sub.status,
            'cancelledAt', timezone('utc', now())
          )),
          updated_at = timezone('utc', now())
      where id = v_sub.id;

      update gestor.subscription_members
      set status = 'CANCELLED', ends_at = coalesce(ends_at, v_today), updated_at = timezone('utc', now())
      where subscription_id = v_sub.id and status <> 'CANCELLED';

      update gestor.funeral_coverages
      set status = 'CANCELLED'
      where subscription_id = v_sub.id and status <> 'CANCELLED';

      update gestor.contracts
      set status = 'CANCELLED', cancelled_at = timezone('utc', now()),
          cancellation_reason = 'DELINQUENCY', updated_at = timezone('utc', now())
      where id = v_sub.contract_id and status not in ('CANCELLED', 'EXPIRED', 'SUPERSEDED');

      -- Mensalidades futuras deixam de existir; a dívida vencida segue cobrável
      -- (o acordo fica SUSPENDED, e a segunda via continua mostrando o atraso).
      update gestor.receivable_obligations ro
      set status = 'CANCELLED', updated_at = timezone('utc', now())
      from gestor.billing_agreements ba
      where ba.id = ro.billing_agreement_id
        and ba.subscription_id = v_sub.id
        and ro.status = 'PLANNED';
      update gestor.billing_agreement_schedules sch
      set status = 'CANCELLED', updated_at = timezone('utc', now())
      from gestor.billing_agreements ba
      where ba.id = sch.billing_agreement_id
        and ba.subscription_id = v_sub.id
        and sch.status in ('DRAFT', 'ACTIVE', 'SUSPENDED');
      update gestor.billing_agreements
      set status = 'SUSPENDED',
          metadata = metadata || jsonb_build_object('cancelledByDelinquencyAt', timezone('utc', now())),
          updated_at = timezone('utc', now())
      where subscription_id = v_sub.id and status = 'ACTIVE';

      perform gestor_private.enqueue_outbox(
        target_organization_id, 'EVA', 'subscription.cancelled.v1',
        'subscription', v_sub.id, v_correlation,
        jsonb_build_object(
          'eventType', 'subscription.cancelled.v1',
          'subscriptionId', v_sub.id,
          'orderId', v_sub.order_id,
          'productCode', v_sub.product_code,
          'action', 'INACTIVATE',
          'reason', 'DELINQUENCY',
          'daysOverdue', v_days,
          'lives', v_lives
        )
      );
      v_cancelled := v_cancelled + 1;
    end if;

    insert into gestor.audit_logs (
      organization_id, actor_profile_id, source, table_name, record_id, operation, old_data, new_data, metadata
    ) values (
      target_organization_id, null, 'PLAN_DELINQUENCY', 'subscriptions', v_sub.id::text, 'STATE_TRANSITION',
      jsonb_build_object('status', v_sub.status),
      jsonb_build_object('status', case when v_stage = 'SUSPEND' then 'SUSPENDED' else 'CANCELLED' end),
      jsonb_build_object('daysOverdue', v_days, 'stage', v_stage)
    );
  end loop;

  if v_suspended + v_cancelled + v_reactivated > 0 then
    update gestor.customer_accounts ca
    set contract_status = case
          when exists (
            select 1 from gestor.subscriptions s
            where s.household_id = target_household_id
              and s.status in ('ACTIVE', 'WAITING_CARENCY', 'PROVISIONING')
          ) then 'ACTIVE'
          when exists (
            select 1 from gestor.subscriptions s
            where s.household_id = target_household_id and s.status = 'SUSPENDED'
          ) then 'SUSPENDED'
          when exists (
            select 1 from gestor.subscriptions s
            where s.household_id = target_household_id and s.status <> 'CANCELLED'
          ) then ca.contract_status
          else 'TERMINATED'
        end,
        updated_at = timezone('utc', now())
    where ca.organization_id = target_organization_id and ca.household_id = target_household_id;
  end if;

  return jsonb_build_object(
    'daysOverdue', v_days,
    'suspended', v_suspended,
    'cancelled', v_cancelled,
    'reactivated', v_reactivated,
    'candidates', v_candidates
  );
end;
$$;

-- Rotina SUSPEND_BENEFITS. Com a chave subscriptions.auto_suspend desligada,
-- só conta (dryRun) e reativa o que estiver suspenso por atraso e já quitado.
create or replace function gestor_private.plan_apply_delinquency(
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
  v_rules jsonb := gestor_private.plan_rules(target_organization_id);
  v_enabled boolean := gestor_private.action_enabled(target_organization_id, 'subscriptions.auto_suspend');
  v_household uuid;
  v_result jsonb;
  v_suspended integer := 0;
  v_cancelled integer := 0;
  v_reactivated integer := 0;
  v_candidates integer := 0;
  v_marked integer;
begin
  if not gestor_private.tenant_uses_plan_jobs(target_organization_id) then
    return jsonb_build_object('skipped', 'NOT_PLAN_TENANT');
  end if;

  v_marked := gestor_private.mark_plan_obligations_overdue(target_organization_id, v_today);

  for v_household in
    select distinct ba.household_id
    from gestor.billing_agreements ba
    where ba.organization_id = target_organization_id
      and ba.source_kind = 'SUBSCRIPTION'
      and ba.status <> 'CANCELLED'
      and ba.household_id is not null
    order by 1
  loop
    v_result := gestor_private.plan_apply_delinquency_for_household(target_organization_id, v_household, v_today, true);
    v_suspended := v_suspended + coalesce((v_result->>'suspended')::integer, 0);
    v_cancelled := v_cancelled + coalesce((v_result->>'cancelled')::integer, 0);
    v_reactivated := v_reactivated + coalesce((v_result->>'reactivated')::integer, 0);
    v_candidates := v_candidates + coalesce((v_result->>'candidates')::integer, 0);
  end loop;

  return jsonb_build_object(
    'targetDate', v_today,
    'autoSuspendEnabled', v_enabled,
    'dryRun', not v_enabled,
    'policy', jsonb_build_object(
      'suspendTelemedicineAfterDays', gestor_private.plan_rule_int(v_rules, array['delinquencyPolicy','suspendTelemedicineAfterDays']),
      'suspendFuneralCoverageAfterDays', gestor_private.plan_rule_int(v_rules, array['delinquencyPolicy','suspendFuneralCoverageAfterDays']),
      'cancelAfterDays', gestor_private.plan_rule_int(v_rules, array['delinquencyPolicy','cancelAfterDays'])
    ),
    'markedOverdue', v_marked,
    'candidates', v_candidates,
    'suspended', v_suspended,
    'cancelled', v_cancelled,
    'reactivated', v_reactivated
  );
end;
$$;

revoke all on function gestor_private.mark_plan_obligations_overdue(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.plan_household_days_overdue(uuid, uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.plan_apply_delinquency_for_household(uuid, uuid, date, boolean) from public, anon, authenticated;
revoke all on function gestor_private.plan_apply_delinquency(uuid, date) from public, anon, authenticated;
grant execute on function gestor_private.mark_plan_obligations_overdue(uuid, date) to service_role;
grant execute on function gestor_private.plan_household_days_overdue(uuid, uuid, date) to service_role;
grant execute on function gestor_private.plan_apply_delinquency_for_household(uuid, uuid, date, boolean) to service_role;
grant execute on function gestor_private.plan_apply_delinquency(uuid, date) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Pós-pagamento com reativação
-- ---------------------------------------------------------------------------
-- Igual à 202610200020, mais: depois da ativação, reativa a família quando o
-- pagamento quitou o atraso (sem suspender nada aqui).
create or replace function gestor_private.plan_after_payment(
  target_billing_agreement_id uuid,
  paid_at timestamptz,
  target_payment_transaction_id uuid default null,
  payment_source text default 'UNIVERSAL'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_agreement gestor.billing_agreements%rowtype;
  v_activation jsonb;
  v_delinquency jsonb;
begin
  select * into v_agreement from gestor.billing_agreements ba where ba.id = target_billing_agreement_id;
  if v_agreement.id is null or v_agreement.source_kind <> 'SUBSCRIPTION' or v_agreement.subscription_id is null then
    return '{}'::jsonb;
  end if;
  v_activation := gestor_private.plan_try_activate_subscription(
    v_agreement.subscription_id, paid_at, target_payment_transaction_id, payment_source
  );
  if v_agreement.household_id is not null then
    v_delinquency := gestor_private.plan_apply_delinquency_for_household(
      v_agreement.organization_id, v_agreement.household_id, null, false
    );
  end if;
  return jsonb_build_object('activation', v_activation, 'reactivation', coalesce(v_delinquency, '{}'::jsonb));
end;
$$;

revoke all on function gestor_private.plan_after_payment(uuid, timestamptz, uuid, text) from public, anon, authenticated;
grant execute on function gestor_private.plan_after_payment(uuid, timestamptz, uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 4. Rotinas
-- ---------------------------------------------------------------------------

-- Mesma definição da 202610170022 (todos os tipos repetidos), exceto:
--   GENERATE_INVOICES e MARK_OVERDUE fazem o de antes e, para empresa de
--   planos, também as mensalidades do motor universal;
--   SUSPEND_BENEFITS roda a política de inadimplência (antes: DELEGATED).
-- O "hoje" das partes novas é o da empresa (São Paulo).
create or replace function gestor_private.run_safe_job_handler(
  target_job_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  job_row gestor.scheduled_jobs%rowtype;
  result jsonb;
begin
  select * into job_row
  from gestor.scheduled_jobs
  where id = target_job_id;

  if job_row.id is null then
    raise exception 'Scheduled job not found: %', target_job_id;
  end if;

  result := case job_row.job_type
    when 'GENERATE_INVOICES' then
      gestor_private.generate_due_invoices(job_row.organization_id, current_date)
      || jsonb_build_object('plans', gestor_private.plan_generate_invoices(job_row.organization_id, null))
    when 'MARK_OVERDUE' then
      gestor_private.mark_overdue_invoices(job_row.organization_id, current_date)
      || jsonb_build_object('planObligationsOverdue', gestor_private.mark_plan_obligations_overdue(job_row.organization_id, null))
    when 'SUSPEND_BENEFITS' then gestor_private.plan_apply_delinquency(job_row.organization_id, null)
    when 'EMIT_DELINQUENCY_EVENTS' then gestor_private.emit_delinquency_events(job_row.organization_id, current_date)
    when 'END_WAITING_PERIODS' then gestor_private.end_waiting_periods(job_row.organization_id, current_date)
    when 'MAKE_COMMISSIONS_ELIGIBLE' then gestor_private.make_commissions_eligible(job_row.organization_id, timezone('utc', now()))
    when 'GENERATE_ASSET_RECEIVABLES' then gestor_private.generate_due_asset_receivables(job_row.organization_id, current_date + 31)
    when 'MARK_ASSET_RECEIVABLES_OVERDUE' then gestor_private.mark_asset_receivables_overdue(job_row.organization_id, current_date)
    when 'EXPIRE_PUBLIC_PAYMENT_SESSIONS' then gestor_private.expire_public_payment_sessions(job_row.organization_id, timezone('utc', now()))
    when 'EXPIRE_VEHICLE_RESERVATIONS' then jsonb_build_object(
      'expired', gestor_private.expire_vehicle_reservations_for_organization(job_row.organization_id, null)
    )
    else jsonb_build_object(
      'status', 'DELEGATED',
      'jobType', job_row.job_type,
      'message', 'Requires provider-specific worker'
    )
  end;

  return result;
end;
$$;

revoke all on function gestor_private.run_safe_job_handler(uuid) from public, anon, authenticated;
grant execute on function gestor_private.run_safe_job_handler(uuid) to service_role;

-- Lista inteira das rotinas padrão de planos (202610190040), mais
-- SUSPEND_BENEFITS (07:00, depois do MARK_OVERDUE das 06:00).
create or replace function gestor_private.default_scheduled_jobs()
returns table (job_type text, schedule_expression text, configuration jsonb)
language sql
immutable
set search_path = ''
as $$
  values
    ('GENERATE_INVOICES', '0 2 * * *', '{}'::jsonb),
    ('MARK_OVERDUE', '0 6 * * *', '{}'::jsonb),
    ('EMIT_DELINQUENCY_EVENTS', '15 6 * * *', '{}'::jsonb),
    ('END_WAITING_PERIODS', '15 6 * * *', '{}'::jsonb),
    ('MAKE_COMMISSIONS_ELIGIBLE', '30 6 * * *', '{}'::jsonb),
    ('SUSPEND_BENEFITS', '0 7 * * *', '{}'::jsonb),
    ('RETRY_INTEGRATIONS', '*/10 * * * *', '{}'::jsonb),
    ('MONITOR_DEAD_LETTERS', '*/15 * * * *', '{}'::jsonb),
    ('CHECK_PROVIDER_HEALTH', '*/5 * * * *', '{}'::jsonb),
    ('RECONCILE_MANUAL', '0 4 * * *', '{"requires_provider":"MANUAL"}'::jsonb),
    ('DELIVER_EVA_OUTBOX', '*/5 * * * *', '{"requires_provider":"EVA"}'::jsonb)
$$;

-- Empresas de planos que já existem ganham a rotina nova (idempotente: não
-- mexe em rotina existente).
select gestor_private.ensure_default_scheduled_jobs_all();

commit;

reset search_path;
