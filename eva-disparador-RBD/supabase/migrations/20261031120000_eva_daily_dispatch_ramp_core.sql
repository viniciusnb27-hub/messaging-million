-- eva_rampa_diaria_20261029: cold-dispatch ramp and hot-lead capacity guard.
-- All enforcement is gated by eva.daily_dispatch_ramp, inserted disabled.
-- dono: Diretoria autoriza e controla a ativação da flag; ela nasce desligada.

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.daily_dispatch_ramp',
  false,
  jsonb_build_object(
    'description', 'Rampa diária de disparos frios com reserva para respostas e leads quentes.',
    'release', 'eva_rampa_diaria_20261029',
    'startingColdTarget', 1000,
    'dailyGrowthPct', 20,
    'maxBlockedPctExclusive', 2,
    'minReplyPctExclusive', 8,
    'minimumMatureDelivered', 100,
    'maturityHours', 24,
    'hotCapacityPct', 30,
    'hotLeadSlaSeconds', 10,
    'perChip', jsonb_build_object('dispatches', 140, 'replies', 40, 'otps', 20)
  )
)
on conflict (flag_key) do nothing;

create table if not exists private.eva_daily_dispatch_ramp_state (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  current_target integer not null default 1000 check (current_target between 1000 and 1000000),
  last_evaluated_day date not null,
  last_decision text not null default 'first_day',
  last_metrics jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table private.eva_daily_dispatch_ramp_state enable row level security;
revoke all on table private.eva_daily_dispatch_ramp_state from public, anon, authenticated, service_role;

-- Pure decision function: thresholds are strict, so exactly 2% blocks or 8% replies hold.
create or replace function private.eva_daily_dispatch_ramp_decide(
  p_current_target integer,
  p_blocked_attempts integer,
  p_cold_attempts integer,
  p_unique_replies integer,
  p_mature_delivered integer,
  p_stuck_priority_items integer
) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  v_current integer := greatest(coalesce(p_current_target, 0), 0);
  v_attempts integer := greatest(coalesce(p_cold_attempts, 0), 0);
  v_blocked integer := least(greatest(coalesce(p_blocked_attempts, 0), 0), v_attempts);
  v_delivered integer := greatest(coalesce(p_mature_delivered, 0), 0);
  v_replies integer := least(greatest(coalesce(p_unique_replies, 0), 0), v_delivered);
  v_blocked_rate numeric;
  v_reply_rate numeric;
  v_reason text := 'increase';
begin
  if v_current = 0 then
    return jsonb_build_object('eligibleToIncrease', false, 'nextColdTarget', 1000,
      'blockedRate', null, 'replyRate', null, 'reason', 'first_day');
  end if;

  v_blocked_rate := case when v_attempts > 0 then v_blocked::numeric / v_attempts end;
  v_reply_rate := case when v_delivered > 0 then v_replies::numeric / v_delivered end;

  if v_delivered < 100 or v_attempts = 0 then
    v_reason := 'sample_insufficient';
  elsif v_blocked_rate is null or v_blocked_rate >= 0.02 then
    v_reason := 'blocked_rate';
  elsif v_reply_rate is null or v_reply_rate <= 0.08 then
    v_reason := 'reply_rate';
  elsif greatest(coalesce(p_stuck_priority_items, 0), 0) > 0 then
    v_reason := 'priority_queue';
  end if;

  return jsonb_build_object(
    'eligibleToIncrease', v_reason = 'increase',
    'nextColdTarget', case when v_reason = 'increase' then round(v_current * 1.20)::integer else v_current end,
    'blockedRate', v_blocked_rate,
    'replyRate', v_reply_rate,
    'reason', v_reason
  );
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_decide(integer, integer, integer, integer, integer, integer)
  from public, anon, authenticated;
grant execute on function private.eva_daily_dispatch_ramp_decide(integer, integer, integer, integer, integer, integer)
  to service_role;

-- Counts ad openings and site-form conversations whose first response is still queued.
-- SECURITY DEFINER (justificativa): lê filas e tabelas privadas por empresa; execução restrita a service_role.
create or replace function private.eva_daily_dispatch_ramp_hot_queue_counts(
  p_empresa_id uuid, p_now timestamptz default now()
) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_pending integer := 0;
  v_stuck integer := 0;
  v_ad_pending integer := 0;
  v_ad_stuck integer := 0;
  v_site_pending integer := 0;
  v_site_stuck integer := 0;
begin
  select count(*)::integer,
         count(*) filter (where opening.created_at <= p_now - interval '10 seconds')::integer
    into v_ad_pending, v_ad_stuck
    from public.eva_ad_lead_openings opening
   where opening.empresa_id = p_empresa_id
     and opening.status = 'PENDING'
     and not exists (
       select 1 from private.eva_followup_touches touch
        where touch.conversation_id = opening.conversation_id
          and touch.touch_kind = 'ad_lead_opener'
          and touch.subject_ref = opening.id::text
          and touch.status = 'SENT'
     );

  select count(*)::integer,
         count(*) filter (where job.created_at <= p_now - interval '10 seconds')::integer
    into v_site_pending, v_site_stuck
    from public.agent_message_jobs job
    join public.conversations conversation on conversation.id = job.conversation_id
    join public.crm_leads lead on lead.conversation_id = conversation.id
   where conversation.empresa_id = p_empresa_id
     and lead.empresa_id = p_empresa_id
     and lead.routing_source = 'eva_captacao'
     and job.status in ('pending', 'processing');

  v_pending := coalesce(v_ad_pending, 0) + coalesce(v_site_pending, 0);
  v_stuck := coalesce(v_ad_stuck, 0) + coalesce(v_site_stuck, 0);
  return jsonb_build_object('pendingCount', v_pending, 'stuckCount', v_stuck,
    'adPending', coalesce(v_ad_pending, 0), 'sitePending', coalesce(v_site_pending, 0));
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_hot_queue_counts(uuid, timestamptz)
  from public, anon, authenticated;
grant execute on function private.eva_daily_dispatch_ramp_hot_queue_counts(uuid, timestamptz)
  to service_role;

-- Initializes at 1,000 and advances only on a fully mature São Paulo day.
-- The company row lock serializes concurrent campaign workers through final reservation.
-- SECURITY DEFINER (justificativa): atualiza o estado privado e lê métricas de disparo; valida service_role e restringe EXECUTE.
create or replace function private.eva_daily_dispatch_ramp_prepare(
  p_empresa_id uuid, p_now timestamptz default now()
) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := (p_now at time zone 'America/Sao_Paulo')::date;
  v_cohort_day date := (p_now at time zone 'America/Sao_Paulo')::date - 2;
  v_start timestamptz;
  v_end timestamptz;
  v_state private.eva_daily_dispatch_ramp_state%rowtype;
  v_queue jsonb;
  v_attempts integer := 0;
  v_blocked integer := 0;
  v_delivered integer := 0;
  v_replies integer := 0;
  v_decision jsonb;
  v_metrics jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'eva_daily_dispatch_ramp_service_role_required' using errcode = '42501';
  end if;

  insert into private.eva_daily_dispatch_ramp_state (empresa_id, current_target, last_evaluated_day)
  values (p_empresa_id, 1000, v_today - 1)
  on conflict (empresa_id) do nothing;
  select * into v_state from private.eva_daily_dispatch_ramp_state
   where empresa_id = p_empresa_id for update;

  if v_cohort_day > v_state.last_evaluated_day then
    v_start := v_cohort_day::timestamp at time zone 'America/Sao_Paulo';
    v_end := (v_cohort_day + 1)::timestamp at time zone 'America/Sao_Paulo';

    select count(*)::integer,
           count(*) filter (where attempt.outcome = 'rejected'
             and coalesce(attempt.error_category, 'unknown') in ('validation', 'unknown'))::integer
      into v_attempts, v_blocked
      from public.blast_delivery_attempts attempt
      join public.blast_campaigns campaign on campaign.id = attempt.campaign_id
     where campaign.empresa_id = p_empresa_id
       and attempt.created_at >= v_start and attempt.created_at < v_end;

    select count(distinct coalesce('lead:' || contact.lead_id::text,
                                  'phone:' || regexp_replace(coalesce(contact.phone, ''), '\D', '', 'g')))
             filter (where contact.status::text in ('sent', 'replied'))::integer,
           count(distinct coalesce('lead:' || contact.lead_id::text,
                                  'phone:' || regexp_replace(coalesce(contact.phone, ''), '\D', '', 'g')))
             filter (where contact.status::text = 'replied'
               or exists (
                 select 1 from public.conversations conversation
                 join public.messages message on message.conversation_id = conversation.id
                where conversation.empresa_id = campaign.empresa_id
                  and right(regexp_replace(coalesce(conversation.contact_number, ''), '\D', '', 'g'), 8)
                    = right(regexp_replace(coalesce(contact.phone, ''), '\D', '', 'g'), 8)
                  and message.role::text = 'user' and message.created_at > contact.sent_at
               ))::integer
      into v_delivered, v_replies
      from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
     where campaign.empresa_id = p_empresa_id
       and contact.sent_at >= v_start and contact.sent_at < v_end
       and contact.sent_at <= p_now - interval '24 hours'
       and (contact.lead_id is not null or regexp_replace(coalesce(contact.phone, ''), '\D', '', 'g') <> '');

    v_queue := private.eva_daily_dispatch_ramp_hot_queue_counts(p_empresa_id, p_now);
    v_decision := private.eva_daily_dispatch_ramp_decide(
      v_state.current_target, v_blocked, v_attempts, v_replies, v_delivered,
      (v_queue->>'stuckCount')::integer);
    v_metrics := jsonb_build_object(
      'cohortDay', v_cohort_day, 'coldAttempts', v_attempts, 'blockedAttempts', v_blocked,
      'matureDelivered', v_delivered, 'uniqueReplies', v_replies,
      'stuckPriorityItems', coalesce((v_queue->>'stuckCount')::integer, 0));

    update private.eva_daily_dispatch_ramp_state
       set current_target = (v_decision->>'nextColdTarget')::integer,
           last_evaluated_day = v_cohort_day,
           last_decision = v_decision->>'reason',
           last_metrics = v_metrics,
           updated_at = p_now
     where empresa_id = p_empresa_id
     returning * into v_state;
  end if;

  return jsonb_build_object('empresaId', p_empresa_id, 'day', v_today,
    'currentTarget', v_state.current_target, 'lastEvaluatedDay', v_state.last_evaluated_day,
    'lastDecision', v_state.last_decision, 'lastMetrics', v_state.last_metrics);
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_prepare(uuid, timestamptz)
  from public, anon, authenticated;
grant execute on function private.eva_daily_dispatch_ramp_prepare(uuid, timestamptz)
  to service_role;

-- SECURITY DEFINER (justificativa): serializa e reserva a cota fria da empresa em estado privado; valida service_role.
create or replace function private.eva_daily_dispatch_ramp_reserve_company(
  p_empresa_id uuid, p_now timestamptz default now()
) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := (p_now at time zone 'America/Sao_Paulo')::date;
  v_state jsonb;
  v_queue jsonb;
  v_used integer := 0;
  v_target integer;
  v_configured_target integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'eva_daily_dispatch_ramp_service_role_required' using errcode = '42501';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.daily_dispatch_ramp') then
    return jsonb_build_object('allowed', true, 'reason', 'flag_off');
  end if;

  v_state := private.eva_daily_dispatch_ramp_prepare(p_empresa_id, p_now);
  v_target := (v_state->>'currentTarget')::integer;
  -- PR #988's processor owns the atomic per-send usage reserve; this applies its configured
  -- company target as an additional ceiling when installed and enabled.
  -- Dynamic lookup keeps this migration valid on branches where that optional migration is absent.
  if private.eva_chips_flag(p_empresa_id, 'eva.blast_meta_diaria')
     and to_regprocedure('private.eva_blast_daily_target_for(uuid,date)') is not null then
    execute 'select private.eva_blast_daily_target_for($1, $2)'
      into v_configured_target using p_empresa_id, v_today;
    if v_configured_target is not null then
      v_target := least(v_target, v_configured_target);
    end if;
  end if;
  v_queue := private.eva_daily_dispatch_ramp_hot_queue_counts(p_empresa_id, p_now);
  select count(*)::integer into v_used
    from private.eva_whatsapp_device_dispatch_leases lease
   where lease.empresa_id = p_empresa_id and lease.capacity_day = v_today;

  if coalesce((v_queue->>'pendingCount')::integer, 0) > 0 then
    return jsonb_build_object('allowed', false, 'reason', 'daily_ramp_priority_queue',
      'pendingHotLeads', (v_queue->>'pendingCount')::integer,
      'stuckHotLeads', (v_queue->>'stuckCount')::integer, 'target', v_target, 'used', v_used);
  end if;
  if v_used >= v_target then
    return jsonb_build_object('allowed', false, 'reason', 'daily_ramp_limit',
      'target', v_target, 'used', v_used);
  end if;
  return jsonb_build_object('allowed', true, 'reason', 'daily_ramp_available',
    'target', v_target, 'used', v_used);
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_reserve_company(uuid, timestamptz)
  from public, anon, authenticated;
grant execute on function private.eva_daily_dispatch_ramp_reserve_company(uuid, timestamptz)
  to service_role;

-- Hard chip-level limits used by routing and the outbox reservation trigger.
-- SECURITY DEFINER (justificativa): consulta atribuição, flag e outbox sob limites privados; EXECUTE fica restrito a service_role.
create or replace function private.eva_daily_dispatch_ramp_chip_allows(
  p_device_id uuid, p_kind text, p_at timestamptz default now()
) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  v_empresa_id uuid;
  v_day date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_cold integer := 0;
  v_reply integer := 0;
  v_otp integer := 0;
  v_total integer := 0;
  v_hot_reserve_left integer;
  v_queue jsonb;
begin
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last limit 1;
  if v_empresa_id is null or not private.eva_chips_flag(v_empresa_id, 'eva.daily_dispatch_ramp') then
    return true;
  end if;

  select coalesce(usage.sent_count, 0)::integer into v_cold
    from public.device_daily_usage usage where usage.device_id = p_device_id and usage.day = v_day;
  v_cold := coalesce(v_cold, 0);
  select count(*) filter (where private.eva_chip_pool_outbox_kind(outbox.source) = 'reply')::integer,
         count(*) filter (where private.eva_chip_pool_outbox_kind(outbox.source) = 'otp')::integer
    into v_reply, v_otp
    from public.message_delivery_outbox outbox
   where outbox.device_id = p_device_id
     and outbox.created_at >= v_day::timestamp at time zone 'America/Sao_Paulo'
     and outbox.created_at < (v_day + 1)::timestamp at time zone 'America/Sao_Paulo'
     and outbox.status in ('pending', 'sending', 'sent', 'delivery_unknown');
  v_reply := coalesce(v_reply, 0);
  v_otp := coalesce(v_otp, 0);
  v_total := v_cold + v_reply + v_otp;
  v_hot_reserve_left := greatest(42 - v_reply, 0);

  if p_kind = 'blast' then
    v_queue := private.eva_daily_dispatch_ramp_hot_queue_counts(v_empresa_id, p_at);
    return v_cold < 140 and v_total + v_hot_reserve_left + 14 < 140
      and coalesce((v_queue->>'pendingCount')::integer, 0) = 0;
  elsif p_kind = 'reply' then
    return v_reply < 40 and v_total < 140;
  elsif p_kind = 'otp' then
    return v_otp < 20 and v_total + v_hot_reserve_left < 140;
  end if;
  return false;
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_chip_allows(uuid, text, timestamptz)
  from public, anon, authenticated;
grant execute on function private.eva_daily_dispatch_ramp_chip_allows(uuid, text, timestamptz)
  to service_role;

comment on function private.eva_daily_dispatch_ramp_prepare(uuid, timestamptz) is
  'Advances the cold-send target from a 24-hour-mature cohort; requires service_role and the caller keeps the company row lock through dispatch reservation.';
comment on function private.eva_daily_dispatch_ramp_reserve_company(uuid, timestamptz) is
  'Atomic per-company cold-send allowance. Holds all cold dispatch while a site/ad hot lead waits, and enforces the daily target.';

notify pgrst, 'reload schema';
commit;
