-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200020_asset_job_handlers.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Add vertical jobs to the shared scheduler without introducing another queue.
alter table gestor.scheduled_jobs
  drop constraint if exists scheduled_jobs_job_type_check;
alter table gestor.scheduled_jobs
  add constraint scheduled_jobs_job_type_check
  check (job_type in (
    'GENERATE_INVOICES',
    'CREATE_EXTERNAL_CHARGES',
    'MARK_OVERDUE',
    'EMIT_DELINQUENCY_EVENTS',
    'SUSPEND_BENEFITS',
    'END_WAITING_PERIODS',
    'MAKE_COMMISSIONS_ELIGIBLE',
    'RECONCILE_MANUAL',
    'DELIVER_EVA_OUTBOX',
    'RETRY_INTEGRATIONS',
    'MONITOR_DEAD_LETTERS',
    'CHECK_PROVIDER_HEALTH',
    'PURGE_TEMPORARY_FILES',
    'GENERATE_ASSET_RECEIVABLES',
    'MARK_ASSET_RECEIVABLES_OVERDUE',
    'EXPIRE_PUBLIC_PAYMENT_SESSIONS'
  ));

create or replace function gestor_private.next_receivable_due_date(
  current_due_date date,
  target_frequency text,
  target_due_day integer default null
)
returns date
language plpgsql
immutable
security invoker
as $$
declare
  original_day integer;
  month_start date;
  target_last_day integer;
begin
  if target_frequency = 'DAILY' then
    return current_due_date + 1;
  elsif target_frequency = 'WEEKLY' then
    return current_due_date + 7;
  elsif target_frequency = 'MONTHLY' then
    original_day := coalesce(
      target_due_day,
      extract(day from current_due_date)::integer
    );
    month_start := (date_trunc('month', current_due_date) + interval '1 month')::date;
    target_last_day := extract(
      day from (date_trunc('month', month_start) + interval '1 month - 1 day')
    )::integer;
    return month_start + least(original_day, target_last_day) - 1;
  end if;
  return current_due_date;
end;
$$;

create or replace function gestor_private.generate_due_asset_receivables(
  target_organization_id uuid,
  target_horizon date default current_date + 31
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  plan_row gestor.receivable_plans%rowtype;
  v_last_due date;
  v_next_due date;
  v_last_sequence integer;
  v_amount bigint;
  v_created integer := 0;
  v_full_schedule_count integer;
  v_agreement_ends_at date;
  v_agreement_status text;
begin
  if not gestor_private.action_enabled(target_organization_id, 'receivables.auto_generate') then
    return jsonb_build_object('created', 0, 'disabled', true);
  end if;

  for plan_row in
    select *
    from gestor.receivable_plans
    where organization_id = target_organization_id
      and status = 'ACTIVE'
    order by created_at
    for update skip locked
  loop
    select ends_at, status
    into v_agreement_ends_at, v_agreement_status
    from gestor.asset_agreements
    where id = plan_row.agreement_id
      and organization_id = target_organization_id;

    if v_agreement_status not in ('ACTIVE', 'OVERDUE') then
      continue;
    end if;

    if plan_row.installment_count is not null then
      select count(*)::integer into v_full_schedule_count
      from gestor.receivable_installments
      where receivable_plan_id = plan_row.id;

      if v_full_schedule_count = 0 then
        v_created := v_created + gestor_private.generate_receivable_installments(plan_row.id);
      end if;
      continue;
    end if;

    select max(due_date), coalesce(max(sequence), 0)
      into v_last_due, v_last_sequence
    from gestor.receivable_installments
    where receivable_plan_id = plan_row.id;

    v_amount := plan_row.principal_cents;
    v_next_due := coalesce(v_last_due, plan_row.first_due_date);

    if v_last_due is not null then
      v_next_due := gestor_private.next_receivable_due_date(
        v_last_due,
        plan_row.frequency,
        plan_row.due_day
      );
    end if;

    while v_next_due <= target_horizon
      and (v_agreement_ends_at is null or v_next_due <= v_agreement_ends_at)
    loop
      v_last_sequence := v_last_sequence + 1;
      insert into gestor.receivable_installments (
        organization_id,
        receivable_plan_id,
        sequence,
        due_date,
        original_amount_cents,
        status
      )
      values (
        plan_row.organization_id,
        plan_row.id,
        v_last_sequence,
        v_next_due,
        v_amount,
        'OPEN'
      )
      on conflict (receivable_plan_id, sequence) do nothing;

      if found then v_created := v_created + 1; end if;
      v_next_due := gestor_private.next_receivable_due_date(
        v_next_due,
        plan_row.frequency,
        plan_row.due_day
      );
      if plan_row.frequency = 'ONCE' then exit; end if;
    end loop;
  end loop;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'horizon', target_horizon,
    'created', v_created
  );
end;
$$;

create or replace function gestor_private.mark_asset_receivables_overdue(
  target_organization_id uuid,
  target_date date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_changed integer;
begin
  update gestor.receivable_installments i
  set status = 'OVERDUE',
      updated_at = timezone('utc', now())
  from gestor.receivable_plans p
  where p.id = i.receivable_plan_id
    and p.organization_id = target_organization_id
    and i.status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID')
    and i.due_date < target_date
    and i.paid_amount_cents < i.original_amount_cents;
  get diagnostics v_changed = row_count;

  update gestor.asset_agreements ag
  set status = 'OVERDUE',
      updated_at = timezone('utc', now())
  where ag.organization_id = target_organization_id
    and ag.status = 'ACTIVE'
    and exists (
      select 1
      from gestor.receivable_plans rp
      join gestor.receivable_installments ri on ri.receivable_plan_id = rp.id
      where rp.agreement_id = ag.id
        and ri.status = 'OVERDUE'
    );

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'targetDate', target_date,
    'changed', v_changed
  );
end;
$$;

create or replace function gestor_private.expire_public_payment_sessions(
  target_organization_id uuid,
  target_time timestamptz default timezone('utc', now())
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_sessions integer;
  v_challenges integer;
begin
  update gestor.public_payment_sessions
  set status = 'EXPIRED'
  where organization_id = target_organization_id
    and status = 'ACTIVE'
    and expires_at <= target_time;
  get diagnostics v_sessions = row_count;

  update gestor.public_payment_challenges
  set status = 'EXPIRED'
  where organization_id = target_organization_id
    and status = 'PENDING'
    and expires_at <= target_time;
  get diagnostics v_challenges = row_count;

  return jsonb_build_object(
    'sessionsExpired', v_sessions,
    'challengesExpired', v_challenges
  );
end;
$$;

create or replace function gestor_private.run_safe_job_handler(
  target_job_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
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
    when 'GENERATE_ASSET_RECEIVABLES' then gestor_private.generate_due_asset_receivables(job_row.organization_id, current_date + 31)
    when 'MARK_ASSET_RECEIVABLES_OVERDUE' then gestor_private.mark_asset_receivables_overdue(job_row.organization_id, current_date)
    when 'EXPIRE_PUBLIC_PAYMENT_SESSIONS' then gestor_private.expire_public_payment_sessions(job_row.organization_id, timezone('utc', now()))
    else jsonb_build_object(
      'status', 'DELEGATED',
      'jobType', job_row.job_type,
      'message', 'Requires provider-specific worker'
    )
  end;

  return result;
end;
$$;

revoke all on function gestor_private.next_receivable_due_date(date, text, integer)
  from public, anon;
revoke all on function gestor_private.generate_due_asset_receivables(uuid, date)
  from public, anon, authenticated;
revoke all on function gestor_private.mark_asset_receivables_overdue(uuid, date)
  from public, anon, authenticated;
revoke all on function gestor_private.expire_public_payment_sessions(uuid, timestamptz)
  from public, anon, authenticated;

grant execute on function gestor_private.next_receivable_due_date(date, text, integer)
  to authenticated, service_role;
grant execute on function gestor_private.generate_due_asset_receivables(uuid, date)
  to service_role;
grant execute on function gestor_private.mark_asset_receivables_overdue(uuid, date)
  to service_role;
grant execute on function gestor_private.expire_public_payment_sessions(uuid, timestamptz)
  to service_role;
grant execute on function gestor_private.run_safe_job_handler(uuid)
  to service_role;

commit;

reset search_path;
