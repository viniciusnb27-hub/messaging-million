-- Yatta Aquecimento: warm-up engine for Eva-owned WhatsApp chips.
--
-- The legacy warm-up (chip_warmups, device_warmup_events, chip-warmup,
-- warmup-processor, chip-warmup-aquecedor-canary) never sent anything in
-- production: chip-warmup answers 423, warmup-processor only simulates
-- contacts in the database and the canary is a one-shot bound to an external
-- "Automind" maturator. They are left untouched here.
--
-- This engine makes the chips of the company talk to EACH OTHER with
-- human-like dialogues, never to a customer: a destination is accepted only
-- when it is the phone of another active member of the same pool. Volume
-- follows a daily ramp capped by the owner's chip budget
-- (private.eva_chip_provisioning_budgets.default_daily_limit) and the whole
-- engine stops with the same kill switch (budget.enabled = false). Delivery
-- results, replies and disconnects feed a readiness score per chip.
--
-- Depends on 20261020000000 (budget table and private.eva_chip_pipeline_require_owner).

begin;

create table if not exists private.eva_warmup_pool_members (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  persona_name text not null check (length(persona_name) between 1 and 40),
  active boolean not null default true,
  reason text not null check (length(reason) between 1 and 500),
  enrolled_by uuid not null references auth.users(id) on delete restrict,
  enrolled_at timestamptz not null default now(),
  retired_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (device_id)
);

create table if not exists private.eva_warmup_sessions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  day date not null,
  device_a uuid not null references public.devices(id) on delete restrict,
  device_b uuid not null references public.devices(id) on delete restrict,
  planned_messages integer not null check (planned_messages between 1 and 200),
  sent_messages integer not null default 0 check (sent_messages >= 0),
  failed_messages integer not null default 0 check (failed_messages >= 0),
  next_index integer not null default 0 check (next_index >= 0),
  next_due_at timestamptz not null default now(),
  script jsonb check (script is null or jsonb_typeof(script) = 'array'),
  status text not null default 'planned'
    check (status in ('planned', 'running', 'completed', 'failed', 'cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (device_a <> device_b),
  unique (day, device_a, device_b)
);

create table if not exists private.eva_warmup_messages (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references private.eva_warmup_sessions(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  from_device_id uuid not null references public.devices(id) on delete restrict,
  to_device_id uuid not null references public.devices(id) on delete restrict,
  line_index integer not null check (line_index >= 0),
  body text not null check (length(body) between 1 and 400),
  status text not null check (status in ('sent', 'failed', 'replied')),
  provider_message_id text,
  error_code text,
  sent_at timestamptz not null default now(),
  replied_at timestamptz,
  unique (session_id, line_index)
);

create index if not exists eva_warmup_sessions_due_idx
  on private.eva_warmup_sessions (empresa_id, status, next_due_at);
create index if not exists eva_warmup_messages_device_idx
  on private.eva_warmup_messages (from_device_id, sent_at desc);
create index if not exists eva_warmup_messages_to_idx
  on private.eva_warmup_messages (to_device_id, sent_at desc);

alter table private.eva_warmup_pool_members enable row level security;
alter table private.eva_warmup_sessions enable row level security;
alter table private.eva_warmup_messages enable row level security;
revoke all on private.eva_warmup_pool_members from public, anon, authenticated;
revoke all on private.eva_warmup_sessions from public, anon, authenticated;
revoke all on private.eva_warmup_messages from public, anon, authenticated;
grant all on private.eva_warmup_pool_members to service_role;
grant all on private.eva_warmup_sessions to service_role;
grant all on private.eva_warmup_messages to service_role;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('CHIP_WARMUP', 'INTEGRATIONS', 'Yatta Aquecimento: chips conversando entre si', 'HIGH')
on conflict (code) do nothing;

-- Kill switch of the engine = the chip budget of the company.
create or replace function private.eva_warmup_enabled(p_empresa_id uuid)
returns boolean
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select coalesce((select enabled from private.eva_chip_provisioning_budgets where empresa_id = p_empresa_id), false);
$$;
revoke all on function private.eva_warmup_enabled(uuid) from public, anon, authenticated;

create or replace function private.eva_warmup_daily_cap(p_empresa_id uuid)
returns integer
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select coalesce((select default_daily_limit from private.eva_chip_provisioning_budgets where empresa_id = p_empresa_id), 0);
$$;
revoke all on function private.eva_warmup_daily_cap(uuid) from public, anon, authenticated;

-- Daily ramp (same table as _shared/warmupEngine.ts): 10 / 20 / 40 / 60 messages
-- per day from day 0 / 4 / 8 / 15 of connection, capped by the budget.
create or replace function private.eva_warmup_ramp(p_days_connected integer, p_cap integer)
returns integer
language sql
immutable
as $$
  select greatest(0, least(coalesce(p_cap, 0),
    case
      when coalesce(p_days_connected, 0) >= 15 then 60
      when coalesce(p_days_connected, 0) >= 8 then 40
      when coalesce(p_days_connected, 0) >= 4 then 20
      else 10
    end));
$$;
revoke all on function private.eva_warmup_ramp(integer, integer) from public, anon, authenticated;

-- Readiness score 0..100 (mirrored by readinessOf in _shared/warmupEngine.ts).
create or replace function private.eva_warmup_readiness(p_device_id uuid)
returns jsonb
language plpgsql
stable
set search_path = pg_catalog, public, private
as $$
declare
  v_device public.devices;
  v_days integer := 0;
  v_delivered integer := 0;
  v_failed integer := 0;
  v_replied integer := 0;
  v_attempts integer;
  v_ratio numeric;
  v_replied_ratio numeric;
  v_score numeric;
  v_connected boolean;
begin
  select * into v_device from public.devices where id = p_device_id;
  if v_device.id is null then return jsonb_build_object('score', 0, 'ready', false); end if;
  v_connected := v_device.status = 'connected';
  if v_device.last_connected_at is not null then
    v_days := greatest(0, floor(extract(epoch from (now() - v_device.last_connected_at)) / 86400))::integer;
  end if;
  select count(*) filter (where status in ('sent', 'replied')),
         count(*) filter (where status = 'failed'),
         count(*) filter (where status = 'replied')
    into v_delivered, v_failed, v_replied
    from private.eva_warmup_messages
   where from_device_id = p_device_id and sent_at >= now() - interval '7 days';
  v_attempts := v_delivered + v_failed;
  v_ratio := case when v_attempts = 0 then 0.5 else v_delivered::numeric / v_attempts end;
  v_replied_ratio := case when v_delivered = 0 then 0 else least(1, v_replied::numeric / v_delivered) end;
  v_score := least(40, v_days * 6) + 30 * v_ratio + 10 * v_replied_ratio
           + 20 * greatest(0, least(1, coalesce(v_device.health_score, 1)))
           - 10 * greatest(0, coalesce(v_device.failure_streak, 0))
           - case when v_connected then 0 else 30 end;
  v_score := round(greatest(0, least(100, v_score)));
  return jsonb_build_object(
    'score', v_score::integer,
    'ready', v_connected and v_days >= 7 and v_score >= 70,
    'daysConnected', v_days,
    'delivered7d', v_delivered,
    'failed7d', v_failed,
    'replied7d', v_replied,
    'connected', v_connected,
    'healthScore', coalesce(v_device.health_score, 1),
    'failureStreak', coalesce(v_device.failure_streak, 0)
  );
end;
$$;
revoke all on function private.eva_warmup_readiness(uuid) from public, anon, authenticated;

-- Owner: add a chip to the pool (or retire it). The chip must be assigned to
-- the company and have a phone number: that number is the only kind of
-- destination the engine will ever accept.
create or replace function public.eva_warmup_pool_set(
  p_empresa_id uuid,
  p_device_id uuid,
  p_active boolean,
  p_persona_name text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_chip_pipeline_require_owner(p_empresa_id);
  v_member private.eva_warmup_pool_members;
  v_phone text;
begin
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Reason required' using errcode = '22023';
  end if;
  select d.phone_number into v_phone from public.devices d
   where d.id = p_device_id
     and exists (select 1 from public.device_empresa_assignments x
                  where x.device_id = d.id and x.empresa_id = p_empresa_id and x.released_at is null);
  if not found then
    raise exception 'Device is not assigned to the company' using errcode = '22023';
  end if;
  if coalesce(p_active, true) and nullif(regexp_replace(coalesce(v_phone, ''), '\D', '', 'g'), '') is null then
    raise exception 'Device has no phone number yet; connect it first' using errcode = '23514';
  end if;
  insert into private.eva_warmup_pool_members(empresa_id, device_id, persona_name, active, reason, enrolled_by)
  values (p_empresa_id, p_device_id, coalesce(nullif(btrim(p_persona_name), ''), 'Chip'), coalesce(p_active, true),
          left(btrim(p_reason), 500), v_user)
  on conflict (device_id) do update set
    empresa_id = excluded.empresa_id,
    persona_name = excluded.persona_name,
    active = excluded.active,
    reason = excluded.reason,
    retired_at = case when excluded.active then null else now() end,
    updated_at = now()
  returning * into v_member;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'warmup_pool_member', v_member.id,
          case when v_member.active then 'CHIP_WARMUP_POOL_JOINED' else 'CHIP_WARMUP_POOL_RETIRED' end,
          'CHIP_WARMUP', jsonb_build_object('deviceId', p_device_id, 'persona', v_member.persona_name,
            'reason', v_member.reason, 'externalEffects', false), v_user);
  return jsonb_build_object('memberId', v_member.id, 'deviceId', v_member.device_id, 'active', v_member.active,
    'persona', v_member.persona_name, 'externalEffects', false);
end;
$$;

create or replace function public.eva_warmup_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Warm-up overview access denied' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'enabled', private.eva_warmup_enabled(p_empresa_id),
    'dailyCap', private.eva_warmup_daily_cap(p_empresa_id),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user),
    'pool', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'memberId', m.id, 'deviceId', m.device_id, 'deviceName', d.name, 'persona', m.persona_name,
        'active', m.active, 'status', d.status, 'phoneSuffix', right(coalesce(d.phone_number, ''), 4),
        'readiness', private.eva_warmup_readiness(m.device_id),
        'todayTarget', private.eva_warmup_ramp(
          coalesce((private.eva_warmup_readiness(m.device_id)->>'daysConnected')::integer, 0),
          private.eva_warmup_daily_cap(p_empresa_id)),
        'todaySent', (select count(*) from private.eva_warmup_messages w
                       where w.from_device_id = m.device_id and (w.sent_at at time zone 'America/Sao_Paulo')::date = v_today)
      ) order by m.enrolled_at), '[]'::jsonb)
      from private.eva_warmup_pool_members m join public.devices d on d.id = m.device_id
      where m.empresa_id = p_empresa_id
    ),
    'sessionsToday', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'deviceA', s.device_a, 'deviceB', s.device_b, 'planned', s.planned_messages,
        'sent', s.sent_messages, 'failed', s.failed_messages, 'status', s.status,
        'nextDueAt', s.next_due_at, 'hasScript', s.script is not null
      ) order by s.created_at), '[]'::jsonb)
      from private.eva_warmup_sessions s where s.empresa_id = p_empresa_id and s.day = v_today
    ),
    'candidates', (
      select coalesce(jsonb_agg(jsonb_build_object('deviceId', d.id, 'name', d.name, 'status', d.status,
        'phoneSuffix', right(coalesce(d.phone_number, ''), 4)) order by d.name), '[]'::jsonb)
      from public.devices d
      where exists (select 1 from public.device_empresa_assignments x
                     where x.device_id = d.id and x.empresa_id = p_empresa_id and x.released_at is null)
        and not exists (select 1 from private.eva_warmup_pool_members m where m.device_id = d.id)
    )
  );
end;
$$;

-- Service: plan today's dialogues. Pairs connected pool chips, each at most
-- its ramp target. Idempotent per day (existing sessions are kept).
create or replace function public.eva_warmup_plan_day(p_empresa_id uuid, p_day date default null)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_day date := coalesce(p_day, (now() at time zone 'America/Sao_Paulo')::date);
  v_cap integer := private.eva_warmup_daily_cap(p_empresa_id);
  v_chips uuid[];
  v_budget integer[];
  v_n integer;
  v_i integer;
  v_a uuid; v_b uuid; v_msgs integer;
  v_created uuid[] := '{}';
  v_session private.eva_warmup_sessions;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if not private.eva_warmup_enabled(p_empresa_id) then
    raise exception 'Warm-up disabled (kill switch)' using errcode = '23514';
  end if;
  select array_agg(m.device_id order by m.enrolled_at),
         array_agg(private.eva_warmup_ramp(
           coalesce((private.eva_warmup_readiness(m.device_id)->>'daysConnected')::integer, 0), v_cap)
           order by m.enrolled_at)
    into v_chips, v_budget
    from private.eva_warmup_pool_members m join public.devices d on d.id = m.device_id
   where m.empresa_id = p_empresa_id and m.active and d.status = 'connected'
     and nullif(regexp_replace(coalesce(d.phone_number, ''), '\D', '', 'g'), '') is not null;
  v_n := coalesce(cardinality(v_chips), 0);
  if v_n < 2 then
    return jsonb_build_object('day', v_day, 'sessions', '[]'::jsonb, 'reason', 'need_two_connected_chips');
  end if;
  -- Already-planned pairs of the day keep their budget out of the new plan.
  for v_i in 1..v_n loop
    v_budget[v_i] := v_budget[v_i] - coalesce((
      select sum(planned_messages) from private.eva_warmup_sessions s
       where s.day = v_day and (s.device_a = v_chips[v_i] or s.device_b = v_chips[v_i])), 0);
  end loop;
  v_i := 1;
  while v_i + 1 <= v_n loop
    v_a := v_chips[v_i]; v_b := v_chips[v_i + 1];
    v_msgs := least(v_budget[v_i], v_budget[v_i + 1]);
    if v_msgs >= 1 then
      insert into private.eva_warmup_sessions(empresa_id, day, device_a, device_b, planned_messages)
      values (p_empresa_id, v_day, v_a, v_b, least(v_msgs, 200))
      on conflict (day, device_a, device_b) do nothing
      returning * into v_session;
      if v_session.id is not null then v_created := v_created || v_session.id; end if;
      v_budget[v_i] := v_budget[v_i] - v_msgs; v_budget[v_i + 1] := v_budget[v_i + 1] - v_msgs;
    end if;
    v_i := v_i + 2;
  end loop;
  if v_n % 2 = 1 then
    v_a := v_chips[v_n]; v_b := v_chips[1];
    v_msgs := least(v_budget[v_n], v_budget[1]);
    if v_msgs >= 1 then
      v_session := null;
      insert into private.eva_warmup_sessions(empresa_id, day, device_a, device_b, planned_messages)
      values (p_empresa_id, v_day, v_a, v_b, least(v_msgs, 200))
      on conflict (day, device_a, device_b) do nothing
      returning * into v_session;
      if v_session.id is not null then v_created := v_created || v_session.id; end if;
    end if;
  end if;
  if cardinality(v_created) > 0 then
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
    values (p_empresa_id, 'warmup_day', null, 'CHIP_WARMUP_DAY_PLANNED', 'CHIP_WARMUP',
      jsonb_build_object('day', v_day, 'sessionIds', to_jsonb(v_created), 'externalEffects', false));
  end if;
  return jsonb_build_object('day', v_day, 'sessions', (
    select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'deviceA', s.device_a, 'deviceB', s.device_b,
      'planned', s.planned_messages, 'hasScript', s.script is not null,
      'personaA', (select persona_name from private.eva_warmup_pool_members where device_id = s.device_a),
      'personaB', (select persona_name from private.eva_warmup_pool_members where device_id = s.device_b))), '[]'::jsonb)
    from private.eva_warmup_sessions s where s.empresa_id = p_empresa_id and s.day = v_day and s.status in ('planned', 'running')
  ));
end;
$$;

create or replace function public.eva_warmup_session_set_script(p_session_id uuid, p_script jsonb)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_session private.eva_warmup_sessions;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_session from private.eva_warmup_sessions where id = p_session_id for update;
  if not found or v_session.status not in ('planned', 'running') then
    raise exception 'Warm-up session is not open' using errcode = '23514';
  end if;
  if p_script is null or jsonb_typeof(p_script) <> 'array' or jsonb_array_length(p_script) <> v_session.planned_messages then
    raise exception 'Script must have exactly the planned number of lines' using errcode = '22023';
  end if;
  update private.eva_warmup_sessions set script = p_script, updated_at = now()
   where id = p_session_id returning * into v_session;
  return jsonb_build_object('id', v_session.id, 'lines', jsonb_array_length(v_session.script));
end;
$$;

-- Service: the next due lines. The destination is always the phone of the
-- OTHER pool chip of the session; the engine has no other way to pick one.
create or replace function public.eva_warmup_claim_next(p_limit integer default 10)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_rows jsonb := '[]'::jsonb;
  v_s record;
  v_line jsonb;
  v_from uuid; v_to uuid; v_to_phone text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  for v_s in
    select s.* from private.eva_warmup_sessions s
     where s.status in ('planned', 'running') and s.script is not null
       and s.next_index < s.planned_messages and s.next_due_at <= now()
       and private.eva_warmup_enabled(s.empresa_id)
     order by s.next_due_at
     limit greatest(1, least(coalesce(p_limit, 10), 50))
     for update skip locked
  loop
    v_line := v_s.script -> v_s.next_index;
    if (v_line->>'from') = 'b' then v_from := v_s.device_b; v_to := v_s.device_a;
    else v_from := v_s.device_a; v_to := v_s.device_b; end if;
    select regexp_replace(coalesce(d.phone_number, ''), '\D', '', 'g') into v_to_phone
      from public.devices d join private.eva_warmup_pool_members m on m.device_id = d.id
     where d.id = v_to and m.active and d.status = 'connected';
    if v_to_phone is null or v_to_phone = '' then
      update private.eva_warmup_sessions set next_due_at = now() + interval '15 minutes', updated_at = now() where id = v_s.id;
      continue;
    end if;
    update private.eva_warmup_sessions set status = 'running', next_due_at = now() + interval '10 minutes', updated_at = now()
     where id = v_s.id;
    v_rows := v_rows || jsonb_build_object('sessionId', v_s.id, 'empresaId', v_s.empresa_id,
      'lineIndex', v_s.next_index, 'fromDeviceId', v_from, 'toDeviceId', v_to, 'toPhone', v_to_phone,
      'text', v_line->>'text');
  end loop;
  return v_rows;
end;
$$;

create or replace function public.eva_warmup_record_sent(
  p_session_id uuid,
  p_line_index integer,
  p_status text,
  p_provider_message_id text default null,
  p_error_code text default null,
  p_next_delay_seconds integer default 90
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_s private.eva_warmup_sessions;
  v_line jsonb;
  v_from uuid; v_to uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_status not in ('sent', 'failed') then
    raise exception 'Invalid warm-up record' using errcode = '42501';
  end if;
  select * into v_s from private.eva_warmup_sessions where id = p_session_id for update;
  if not found or v_s.next_index <> p_line_index then
    raise exception 'Warm-up line mismatch' using errcode = '23514';
  end if;
  v_line := v_s.script -> p_line_index;
  if (v_line->>'from') = 'b' then v_from := v_s.device_b; v_to := v_s.device_a;
  else v_from := v_s.device_a; v_to := v_s.device_b; end if;
  insert into private.eva_warmup_messages(session_id, empresa_id, from_device_id, to_device_id, line_index, body, status, provider_message_id, error_code)
  values (v_s.id, v_s.empresa_id, v_from, v_to, p_line_index, left(v_line->>'text', 400), p_status,
          nullif(left(coalesce(p_provider_message_id, ''), 200), ''), nullif(left(coalesce(p_error_code, ''), 100), ''))
  on conflict (session_id, line_index) do nothing;
  update private.eva_warmup_sessions
     set next_index = next_index + 1,
         sent_messages = sent_messages + case when p_status = 'sent' then 1 else 0 end,
         failed_messages = failed_messages + case when p_status = 'failed' then 1 else 0 end,
         next_due_at = now() + make_interval(secs => greatest(30, least(900, coalesce(p_next_delay_seconds, 90)))),
         status = case
           when next_index + 1 >= planned_messages then 'completed'
           when failed_messages + case when p_status = 'failed' then 1 else 0 end >= 3 then 'failed'
           else 'running' end,
         updated_at = now()
   where id = v_s.id returning * into v_s;
  return jsonb_build_object('sessionId', v_s.id, 'status', v_s.status, 'sent', v_s.sent_messages, 'failed', v_s.failed_messages);
end;
$$;

-- Service: an inbound message on a pool chip coming from another pool chip is
-- part of the warm-up, not a customer. Marks the latest line as replied and
-- tells the webhook to skip routing.
create or replace function public.eva_warmup_observe_inbound(p_device_id uuid, p_phone text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_from uuid;
  v_message_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if v_digits = '' or not exists (
    select 1 from private.eva_warmup_pool_members m where m.device_id = p_device_id and m.active
  ) then
    return jsonb_build_object('warmup', false);
  end if;
  select d.id into v_from
    from public.devices d join private.eva_warmup_pool_members m on m.device_id = d.id
   where m.active and d.id <> p_device_id
     and regexp_replace(coalesce(d.phone_number, ''), '\D', '', 'g') in (v_digits,
           case when v_digits like '55%' and length(v_digits) = 12
                then left(v_digits, 4) || '9' || substr(v_digits, 5) else v_digits end)
   limit 1;
  if v_from is null then return jsonb_build_object('warmup', false); end if;
  update private.eva_warmup_messages w
     set status = 'replied', replied_at = now()
   where w.id = (select id from private.eva_warmup_messages
                  where to_device_id = p_device_id and from_device_id = v_from and status = 'sent'
                  order by sent_at desc limit 1)
  returning w.id into v_message_id;
  return jsonb_build_object('warmup', true, 'fromDeviceId', v_from, 'messageId', v_message_id);
end;
$$;

revoke all on function public.eva_warmup_pool_set(uuid,uuid,boolean,text,text) from public, anon, service_role;
revoke all on function public.eva_warmup_overview(uuid) from public, anon, service_role;
revoke all on function public.eva_warmup_plan_day(uuid,date) from public, anon, authenticated;
revoke all on function public.eva_warmup_session_set_script(uuid,jsonb) from public, anon, authenticated;
revoke all on function public.eva_warmup_claim_next(integer) from public, anon, authenticated;
revoke all on function public.eva_warmup_record_sent(uuid,integer,text,text,text,integer) from public, anon, authenticated;
revoke all on function public.eva_warmup_observe_inbound(uuid,text) from public, anon, authenticated;
grant execute on function public.eva_warmup_pool_set(uuid,uuid,boolean,text,text) to authenticated;
grant execute on function public.eva_warmup_overview(uuid) to authenticated;
grant execute on function public.eva_warmup_plan_day(uuid,date) to service_role;
grant execute on function public.eva_warmup_session_set_script(uuid,jsonb) to service_role;
grant execute on function public.eva_warmup_claim_next(integer) to service_role;
grant execute on function public.eva_warmup_record_sent(uuid,integer,text,text,text,integer) to service_role;
grant execute on function public.eva_warmup_observe_inbound(uuid,text) to service_role;

comment on table private.eva_warmup_pool_members is
  'Eva-owned chips enrolled in Yatta Aquecimento. Only their phone numbers are ever accepted as warm-up destinations.';
comment on table private.eva_warmup_sessions is
  'One warm-up dialogue per day between two pool chips, with the script and the pacing cursor. Kill switch = the chip budget of the company.';
comment on table private.eva_warmup_messages is
  'Every warm-up line sent, its provider outcome and whether the other chip replied; feeds private.eva_warmup_readiness.';

commit;
