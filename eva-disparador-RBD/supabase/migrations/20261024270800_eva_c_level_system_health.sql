-- Central de saúde dos sistemas (C-Level → Sistema EVA → Saúde dos sistemas).
--
-- One read-only snapshot of the queues, scheduler leases and chips that
-- ESCALA-60MIL-RELATORIO.md §8 asks the owner to watch on launch day. It only
-- counts rows: no phone numbers, tokens, payloads or customer data leave it.
--
-- SECURITY DEFINER is required: the queues live in `private`, where
-- `authenticated` has no USAGE (20261020100000_eva_hardening_grants). The
-- function is restricted to the active C-Level owner (same rule as the Live
-- Map, private.eva_is_c_level_owner), runs with a fixed search_path and a
-- statement timeout, and EXECUTE is granted to `authenticated` only.
--
-- Alerts (WhatsApp/e-mail) are a proposal behind the flag
-- `eva.system_health_alerts`, created disabled. Nothing here sends anything.

insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.system_health_alerts',
  false,
  jsonb_build_object(
    'status', 'proposal',
    'channels', jsonb_build_array('whatsapp', 'email'),
    'externalEffects', jsonb_build_array('whatsapp', 'email'),
    'cooldownMinutes', 30,
    'note', 'Desligado. Ligar exige autorização do dono e o efeito externo liberado.'
  )
)
on conflict (flag_key) do nothing;

create or replace function public.eva_c_level_system_health()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
set statement_timeout = '5s'
as $$
declare
  v_user uuid := auth.uid();
  v_now timestamptz := now();
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_queues jsonb;
  v_leases jsonb;
  v_chips jsonb;
  v_devices jsonb;
  v_alerts_enabled boolean;
begin
  if v_user is null
     or coalesce(auth.role(), '') = 'service_role'
     or not coalesce(private.eva_is_c_level_owner(v_user), false) then
    raise exception 'eva_system_health_c_level_owner_required' using errcode = '42501';
  end if;

  with queue as (
    -- WhatsApp replies waiting for the process-message worker.
    select
      'agent_message_jobs'::text as key,
      'Respostas do WhatsApp na fila'::text as label,
      'process-message-worker'::text as worker,
      300 as threshold_seconds,
      count(*) as pending,
      count(*) filter (where j.created_at < v_now - interval '5 minutes') as stale,
      extract(epoch from v_now - min(j.created_at))::bigint as oldest_age_seconds,
      0::bigint as escalated
    from public.agent_message_jobs j
    where j.status = 'pending'
    union all
    -- Asaas webhooks waiting for the inbox worker.
    select
      'asaas_event_inbox',
      'Eventos do Asaas a processar',
      'asaas-payment-inbox-worker',
      300,
      count(*) filter (where i.status = 'PENDING_PROCESSING'),
      count(*) filter (
        where i.status = 'PENDING_PROCESSING' and i.received_at < v_now - interval '5 minutes'
      ),
      extract(epoch from v_now - min(i.received_at) filter (where i.status = 'PENDING_PROCESSING'))::bigint,
      count(*) filter (where i.status = 'HELD')
    from private.eva_finance_asaas_event_inbox i
    where i.status in ('PENDING_PROCESSING', 'HELD')
    union all
    -- Patient OTPs not yet handed to the WhatsApp outbox (self-registration,
    -- first access and password recovery), still within their validity.
    select
      'patient_otp_delivery',
      'Códigos de acesso do paciente aguardando envio',
      'eva-patient-first-access-otp-worker',
      120,
      count(*),
      count(*) filter (where o.created_at < v_now - interval '2 minutes'),
      extract(epoch from v_now - min(o.created_at))::bigint,
      0::bigint
    from (
      select c.created_at
      from private.eva_patient_self_registration_challenges c
      where c.status = 'PENDING_DELIVERY' and c.expires_at > v_now
      union all
      select c.created_at
      from private.eva_patient_first_access_otp_challenges c
      where c.status = 'ISSUED' and c.delivery_outbox_id is null and c.expires_at > v_now
      union all
      select c.created_at
      from private.eva_patient_password_recovery_challenges c
      where c.status = 'ISSUED' and c.delivery_outbox_id is null and c.expires_at > v_now
    ) o
    union all
    -- LSX (clinic) financial reconciliations with an unknown outcome.
    -- `escalated` counts the ones that already exhausted the automatic retries.
    select
      'lsx_reconciliation_unknown',
      'Conciliações da clínica (LSX) sem resposta',
      'asaas-payment-inbox-worker',
      0,
      count(*),
      count(*),
      extract(epoch from v_now - min(r.updated_at))::bigint,
      count(*) filter (where r.attempts >= 6)
    from private.eva_clinic_financial_reconciliations r
    where r.status = 'UNKNOWN'
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', q.key,
      'label', q.label,
      'worker', q.worker,
      'pending', q.pending,
      'stale', q.stale,
      'escalated', q.escalated,
      'oldestAgeSeconds', q.oldest_age_seconds,
      'thresholdSeconds', q.threshold_seconds,
      'status', case
        when q.escalated > 0 and q.key <> 'asaas_event_inbox' then 'critical'
        when q.stale > 0 and coalesce(q.oldest_age_seconds, 0) > greatest(q.threshold_seconds, 300) * 6
          then 'critical'
        when q.stale > 0 or q.escalated > 0 then 'attention'
        else 'ok'
      end
    ) order by q.key), '[]'::jsonb)
  into v_queues
  from queue q;

  -- The scheduler keeps its per-job state in a file on the VPS; the database
  -- only sees the leases of the jobs that take one.
  select coalesce(jsonb_agg(jsonb_build_object(
      'job', l.job_name,
      'lockedUntil', l.locked_until,
      'updatedAt', l.updated_at,
      'ageSeconds', extract(epoch from v_now - l.updated_at)::bigint
    ) order by l.job_name), '[]'::jsonb)
  into v_leases
  from private.job_leases l;

  with chip as (
    select
      d.id,
      d.name,
      d.status::text as status,
      coalesce(u.sent_count, 0) as sent_today,
      coalesce(cap.daily_limit, 200) as daily_limit,
      coalesce(d.failure_streak, 0) as failure_streak,
      coalesce(d.circuit_open_until > v_now, false) as circuit_open,
      d.last_health_check_at
    from public.devices d
    left join public.device_daily_usage u on u.device_id = d.id and u.day = v_today
    left join lateral (
      select max(ad.daily_limit) as daily_limit
      from public.agent_devices ad
      where ad.device_id = d.id
    ) cap on true
  )
  select
    jsonb_build_object(
      'total', count(*),
      'connected', count(*) filter (where c.status = 'connected'),
      'failing', count(*) filter (where c.failure_streak > 0 or c.circuit_open or c.status = 'error'),
      'sentToday', coalesce(sum(c.sent_today), 0),
      'capacityToday', coalesce(sum(c.daily_limit) filter (where c.status = 'connected'), 0),
      'nearCap', count(*) filter (where c.sent_today >= c.daily_limit * 0.9),
      'day', v_today
    ),
    coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id,
      'name', c.name,
      'status', c.status,
      'sentToday', c.sent_today,
      'dailyLimit', c.daily_limit,
      'failureStreak', c.failure_streak,
      'circuitOpen', c.circuit_open,
      'lastHealthCheckAt', c.last_health_check_at
    ) order by c.circuit_open desc, c.failure_streak desc, c.sent_today desc), '[]'::jsonb)
  into v_chips, v_devices
  from chip c;

  select coalesce(d.enabled, false)
  into v_alerts_enabled
  from private.eva_feature_flag_defaults d
  where d.flag_key = 'eva.system_health_alerts';

  return jsonb_build_object(
    'generatedAt', v_now,
    'queues', v_queues,
    'scheduler', jsonb_build_object('leases', v_leases),
    'chips', v_chips || jsonb_build_object('devices', v_devices),
    'alerts', jsonb_build_object(
      'flag', 'eva.system_health_alerts',
      'enabled', coalesce(v_alerts_enabled, false)
    )
  );
end;
$$;

revoke all on function public.eva_c_level_system_health() from public, anon, service_role;
grant execute on function public.eva_c_level_system_health() to authenticated;

comment on function public.eva_c_level_system_health() is
  'Read-only health snapshot (queues, scheduler leases, chips) for the active C-Level owner. Counts only; no PII.';
