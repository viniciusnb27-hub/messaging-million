begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create or replace function public.claim_report_delivery_schedules(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.report_delivery_schedules
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_limit is null or p_limit < 1 or p_limit > 25 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select schedule.id
    from public.report_delivery_schedules schedule
    join public.crm_empresas empresa
      on empresa.id = schedule.empresa_id
     and empresa.active
    where schedule.status = 'active'
      and (
        (schedule.claimed_at is null and schedule.next_run_at <= now())
        or schedule.claimed_at < now() - interval '10 minutes'
      )
    order by schedule.next_run_at, schedule.created_at
    for update of schedule skip locked
    limit p_limit
  )
  update public.report_delivery_schedules schedule
  set claimed_at = now(), claim_token = p_worker_id
  from candidates
  where schedule.id = candidates.id
  returning schedule.*;
end;
$$;

revoke all on function public.claim_report_delivery_schedules(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_report_delivery_schedules(integer, uuid)
  to service_role;

-- Scheduled execution may only materialize a snapshot for an active member of
-- the exact active operation stored on the same-company preset/schedule pair.
create or replace function public.get_scheduled_report_snapshot(
  p_user_id uuid,
  p_empresa_id uuid,
  p_channel text,
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select auth.role()) <> 'service_role' then
    raise exception 'service role required' using errcode = '42501';
  end if;
  if p_user_id is null or p_empresa_id is null then
    raise exception 'report operation required' using errcode = '22023';
  end if;
  if p_channel not in ('whatsapp', 'email') then
    raise exception 'invalid report channel' using errcode = '22023';
  end if;
  if not private.eva_profile_is_active(p_user_id) then
    raise exception 'active report profile required' using errcode = '42501';
  end if;
  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.crm_empresas empresa
      on empresa.id = member.empresa_id
     and empresa.active
    where member.user_id = p_user_id
      and member.empresa_id = p_empresa_id
      and member.active
      and member.role::text in (
        'admin', 'operator', 'c_level', 'sales_manager',
        'franchise_manager', 'supervisor'
      )
  ) then
    raise exception 'active report operation membership required' using errcode = '42501';
  end if;

  if p_channel = 'email' then
    return public.get_email_operational_report(p_empresa_id, coalesce(p_filters, '{}'::jsonb));
  end if;
  return public.get_operational_report(p_empresa_id, coalesce(p_filters, '{}'::jsonb));
end;
$$;

-- Retire the user-only overload: it cannot prove which operation owns the
-- scheduled report. Keep it present only for migration compatibility.
revoke all on function public.get_scheduled_report_snapshot(uuid, text, jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.get_scheduled_report_snapshot(uuid, uuid, text, jsonb)
  from public, anon, authenticated;
grant execute on function public.get_scheduled_report_snapshot(uuid, uuid, text, jsonb)
  to service_role;

-- Report outbox rows intentionally have no campaign. Gate every category by
-- the canonical outbox operation, while retaining the campaign operation as
-- the first source for campaign rows and requiring an active company.
create or replace function public.claim_email_delivery_outbox(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.email_delivery_outbox
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_limit is null or p_limit < 1 or p_limit > 50 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode = '22023';
  end if;
  return query
  with candidates as (
    select outbox.id
    from public.email_delivery_outbox as outbox
    left join public.email_campaigns as campaign
      on campaign.id = outbox.campaign_id
    join public.crm_empresas as empresa
      on empresa.id = coalesce(campaign.empresa_id, outbox.empresa_id)
     and empresa.active
    where private.eva_external_effect_allowed_internal(
            'email',
            coalesce(campaign.empresa_id, outbox.empresa_id)
          )
      and outbox.empresa_id = empresa.id
      and (campaign.id is null or campaign.empresa_id = outbox.empresa_id)
      and (outbox.category = 'test' or outbox.campaign_id is null or campaign.status = 'running')
      and (
        (outbox.status = 'pending' and outbox.next_attempt_at <= now())
        or (outbox.status = 'sending' and outbox.claimed_at < now() - interval '10 minutes')
      )
    order by outbox.next_attempt_at, outbox.created_at
    for update of outbox skip locked
    limit p_limit
  )
  update public.email_delivery_outbox as outbox
  set status = 'sending',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = outbox.attempt_count + 1,
      last_attempt_at = now(),
      last_error = null
  from candidates
  where outbox.id = candidates.id
  returning outbox.*;
end;
$$;

revoke all on function public.claim_email_delivery_outbox(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_email_delivery_outbox(integer, uuid)
  to service_role;

commit;
