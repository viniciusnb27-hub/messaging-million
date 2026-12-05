-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200009_job_handlers.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

alter table gestor.subscriptions
  add column if not exists active_at timestamptz;

alter table gestor.invoices
  add column if not exists billing_schedule_id uuid references gestor.billing_schedules(id),
  add column if not exists billing_period date;

create unique index if not exists invoices_schedule_period_unique
  on gestor.invoices(billing_schedule_id, billing_period)
  where billing_schedule_id is not null and billing_period is not null;

create or replace function gestor_private.generate_due_invoices(
  target_organization_id uuid,
  target_date date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare
  schedule_row gestor.billing_schedules%rowtype;
  invoice_id uuid;
  created_count integer := 0;
  period_start date;
  line_product_code text;
  line_type text;
begin
  for schedule_row in
    select *
    from gestor.billing_schedules
    where organization_id = target_organization_id
      and status = 'ACTIVE'
      and next_invoice_date is not null
      and next_invoice_date <= target_date
    order by next_invoice_date
    for update skip locked
  loop
    period_start := date_trunc('month', schedule_row.next_invoice_date)::date;

    if exists (
      select 1
      from gestor.invoices
      where billing_schedule_id = schedule_row.id
        and billing_period = period_start
    ) then
      update gestor.billing_schedules
      set next_invoice_date = (schedule_row.next_invoice_date + interval '1 month')::date
      where id = schedule_row.id;
      continue;
    end if;

    select s.product_code
      into line_product_code
    from gestor.subscriptions s
    where s.id = schedule_row.subscription_id;

    line_type := case
      when schedule_row.schedule_type = 'INSTALLMENT' then 'INSTALLMENT'
      when line_product_code = 'TELEMEDICINE' then 'TELEMEDICINE'
      else 'MAINTENANCE'
    end;

    insert into gestor.invoices (
      organization_id,
      household_id,
      number,
      status,
      issue_date,
      due_date,
      subtotal_cents,
      total_cents,
      billing_schedule_id,
      billing_period,
      metadata
    )
    select
      schedule_row.organization_id,
      s.household_id,
      gestor_private.next_number(schedule_row.organization_id, 'invoice'),
      'OPEN',
      target_date,
      schedule_row.next_invoice_date,
      schedule_row.amount_cents,
      schedule_row.amount_cents,
      schedule_row.id,
      period_start,
      jsonb_build_object(
        'generatedBy', 'gestor_private.generate_due_invoices',
        'scheduleType', schedule_row.schedule_type
      )
    from gestor.subscriptions s
    where s.id = schedule_row.subscription_id
    returning id into invoice_id;

    insert into gestor.invoice_items (
      organization_id,
      invoice_id,
      subscription_id,
      product_code,
      line_type,
      description,
      quantity,
      unit_amount_cents,
      total_amount_cents,
      pricing_snapshot
    )
    values (
      schedule_row.organization_id,
      invoice_id,
      schedule_row.subscription_id,
      line_product_code,
      line_type,
      case
        when schedule_row.schedule_type = 'INSTALLMENT' then 'Parcela de adesão'
        when line_product_code = 'TELEMEDICINE' then 'Mensalidade de telemedicina'
        else 'Manutenção do plano funerário'
      end,
      1,
      schedule_row.amount_cents,
      schedule_row.amount_cents,
      schedule_row.pricing_snapshot
    );

    update gestor.billing_schedules
    set
      installments_generated = installments_generated + case when schedule_type = 'INSTALLMENT' then 1 else 0 end,
      status = case
        when schedule_type = 'INSTALLMENT'
          and installments_generated + 1 >= total_installments
        then 'COMPLETED'
        else status
      end,
      next_invoice_date = case
        when schedule_type = 'INSTALLMENT'
          and installments_generated + 1 >= total_installments
        then null
        else (next_invoice_date + interval '1 month')::date
      end
    where id = schedule_row.id;

    created_count := created_count + 1;
  end loop;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'targetDate', target_date,
    'created', created_count
  );
end;
$$;

create or replace function gestor_private.mark_overdue_invoices(
  target_organization_id uuid,
  target_date date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare changed_count integer;
begin
  update gestor.invoices
  set status = 'OVERDUE'
  where organization_id = target_organization_id
    and status in ('OPEN','PARTIALLY_PAID')
    and due_date < target_date
    and balance_cents > 0;

  get diagnostics changed_count = row_count;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'targetDate', target_date,
    'changed', changed_count
  );
end;
$$;

create or replace function gestor_private.end_waiting_periods(
  target_organization_id uuid,
  target_date date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare member_count integer := 0;
declare subscription_count integer := 0;
begin
  update gestor.subscription_members
  set status = 'ACTIVE',
      updated_at = timezone('utc', now())
  where organization_id = target_organization_id
    and status = 'WAITING_CARENCY'
    and waiting_period_ends_at <= target_date;
  get diagnostics member_count = row_count;

  update gestor.subscriptions s
  set status = 'ACTIVE',
      active_at = coalesce(active_at, timezone('utc', now())),
      updated_at = timezone('utc', now())
  where s.organization_id = target_organization_id
    and s.status = 'WAITING_CARENCY'
    and s.waiting_period_ends_at <= target_date
    and not exists (
      select 1
      from gestor.subscription_members sm
      where sm.subscription_id = s.id
        and sm.status = 'WAITING_CARENCY'
    );
  get diagnostics subscription_count = row_count;

  return jsonb_build_object(
    'membersActivated', member_count,
    'subscriptionsActivated', subscription_count
  );
end;
$$;

create or replace function gestor_private.make_commissions_eligible(
  target_organization_id uuid,
  target_time timestamptz default timezone('utc', now())
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare changed_count integer;
begin
  update gestor.commission_entries
  set status = 'ELIGIBLE',
      updated_at = timezone('utc', now())
  where organization_id = target_organization_id
    and status = 'AWAITING_ELIGIBILITY'
    and eligible_at <= target_time;

  get diagnostics changed_count = row_count;
  return jsonb_build_object('eligible', changed_count);
end;
$$;

create or replace function gestor_private.emit_delinquency_events(
  target_organization_id uuid,
  target_date date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare emitted_count integer := 0;
declare invoice_row gestor.invoices%rowtype;
declare order_id_value uuid;
declare correlation_id_value uuid;
declare event_key text;
begin
  if not gestor_private.action_enabled(target_organization_id, 'collections.auto_contact') then
    return jsonb_build_object('emitted', 0, 'disabled', true);
  end if;

  for invoice_row in
    select *
    from gestor.invoices
    where organization_id = target_organization_id
      and status = 'OVERDUE'
      and balance_cents > 0
  loop
    select o.id, o.correlation_id
      into order_id_value, correlation_id_value
    from gestor.orders o
    where o.id = invoice_row.order_id;

    if order_id_value is null then
      continue;
    end if;

    event_key := invoice_row.id::text || ':' || (target_date - invoice_row.due_date)::text;

    insert into gestor.integration_outbox (
      organization_id,
      destination,
      event_id,
      event_type,
      aggregate_type,
      aggregate_id,
      correlation_id,
      payload
    )
    values (
      target_organization_id,
      'EVA',
      gen_random_uuid(),
      'subscription.overdue.v1',
      'invoice',
      invoice_row.id,
      correlation_id_value,
      jsonb_build_object(
        'invoiceId', invoice_row.id,
        'orderId', order_id_value,
        'daysOverdue', target_date - invoice_row.due_date,
        'balanceCents', invoice_row.balance_cents,
        'deduplicationKey', event_key
      )
    )
    on conflict do nothing;

    emitted_count := emitted_count + 1;
  end loop;

  return jsonb_build_object('emitted', emitted_count);
end;
$$;

create or replace function gestor_private.run_safe_job_handler(
  target_job_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, extensions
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
    when 'GENERATE_INVOICES' then gestor_private.generate_due_invoices(job_row.organization_id, current_date)
    when 'MARK_OVERDUE' then gestor_private.mark_overdue_invoices(job_row.organization_id, current_date)
    when 'EMIT_DELINQUENCY_EVENTS' then gestor_private.emit_delinquency_events(job_row.organization_id, current_date)
    when 'END_WAITING_PERIODS' then gestor_private.end_waiting_periods(job_row.organization_id, current_date)
    when 'MAKE_COMMISSIONS_ELIGIBLE' then gestor_private.make_commissions_eligible(job_row.organization_id, timezone('utc', now()))
    else jsonb_build_object(
      'status', 'DELEGATED',
      'jobType', job_row.job_type,
      'message', 'Requires provider-specific worker'
    )
  end;

  return result;
end;
$$;

grant execute on function gestor_private.generate_due_invoices(uuid, date) to service_role;
grant execute on function gestor_private.mark_overdue_invoices(uuid, date) to service_role;
grant execute on function gestor_private.end_waiting_periods(uuid, date) to service_role;
grant execute on function gestor_private.make_commissions_eligible(uuid, timestamptz) to service_role;
grant execute on function gestor_private.emit_delinquency_events(uuid, date) to service_role;
grant execute on function gestor_private.run_safe_job_handler(uuid) to service_role;

commit;

reset search_path;
