-- eva_blast_meta_diaria_20261028: meta diária de disparos com rampa, distribuída entre os chips.
--
-- O dono quer começar com ~1.000 disparos por dia e chegar a 10.000 em 30 dias. Hoje o único
-- freio é a cota diária por chip (eva_chip_pool_capacity / device_daily_usage): com 70 chips
-- prontos o sistema gastaria a capacidade inteira já no primeiro dia, e de manhã.
--
-- Esta migration acrescenta, atrás da flag 'eva.blast_meta_diaria' (nasce DESLIGADA):
--   * private.eva_blast_daily_targets: meta da empresa com rampa (meta inicial, meta final, dia
--     inicial, dias de rampa). Meta do dia = interpolação linear, depois fica na final;
--   * private.eva_blast_campaign_daily_targets: teto diário opcional por campanha;
--   * private.eva_blast_daily_target_usage: contador atômico por empresa/campanha/dia;
--   * eva_blast_daily_target_reserve / _release (só service_role): o blast-processor reserva 1
--     da meta ANTES de reservar o chip e devolve se o envio não saiu. A resposta traz quanto
--     falta e quantos segundos faltam da janela de envio, para o processador espalhar o resto
--     da meta pela janela (ritmo da meta) em vez de gastar tudo de manhã;
--   * eva_blast_daily_target_configure / eva_blast_campaign_daily_target_set (dono C-level) e
--     eva_blast_daily_target_overview (leitura: meta de hoje, enviados, chips, cota por chip).
--   * dois índices de fila (campanhas running; último envio por chip) e autovacuum mais
--     frequente nas duas tabelas quentes do disparo.
--
-- A meta só REDUZ o que sai: a cota por chip, a reserva de OTP/respostas, o opt-out, a janela
-- de envio e a reserva atômica do chip continuam valendo do mesmo jeito. Sem flag ou sem meta
-- configurada, a reserva devolve allowed=true e não grava nada. Não toca provedor, WhatsApp,
-- financeiro nem segredo.

-- dono: Diretoria (Ederson); liga e desliga pela flag eva.blast_meta_diaria depois de configurar a meta.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.blast_meta_diaria',
  false,
  jsonb_build_object(
    'description', 'Meta diária de disparos com rampa (ex.: 1.000 a 10.000 em 30 dias), espalhada pela janela de envio.',
    'release', 'eva_blast_meta_diaria_20261028'
  )
)
on conflict (flag_key) do nothing;

-- ── 1. Tabelas ───────────────────────────────────────────────────────────────────────────
create table if not exists private.eva_blast_daily_targets (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  start_target integer not null check (start_target between 1 and 100000),
  final_target integer not null check (final_target between 1 and 100000),
  start_day date not null,
  ramp_days integer not null default 30 check (ramp_days between 1 and 365),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_blast_campaign_daily_targets (
  campaign_id uuid primary key references public.blast_campaigns(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  daily_target integer not null check (daily_target between 1 and 100000),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_blast_daily_target_usage (
  scope_kind text not null check (scope_kind in ('empresa', 'campaign')),
  scope_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  day date not null,
  used integer not null default 0 check (used >= 0),
  updated_at timestamptz not null default now(),
  primary key (scope_kind, scope_id, day)
);

alter table private.eva_blast_daily_targets enable row level security;
alter table private.eva_blast_campaign_daily_targets enable row level security;
alter table private.eva_blast_daily_target_usage enable row level security;
drop policy if exists eva_blast_daily_targets_service on private.eva_blast_daily_targets;
create policy eva_blast_daily_targets_service on private.eva_blast_daily_targets
  for all to service_role using (true) with check (true);
drop policy if exists eva_blast_campaign_daily_targets_service on private.eva_blast_campaign_daily_targets;
create policy eva_blast_campaign_daily_targets_service on private.eva_blast_campaign_daily_targets
  for all to service_role using (true) with check (true);
drop policy if exists eva_blast_daily_target_usage_service on private.eva_blast_daily_target_usage;
create policy eva_blast_daily_target_usage_service on private.eva_blast_daily_target_usage
  for all to service_role using (true) with check (true);
revoke all on table private.eva_blast_daily_targets from public, anon, authenticated;
revoke all on table private.eva_blast_campaign_daily_targets from public, anon, authenticated;
revoke all on table private.eva_blast_daily_target_usage from public, anon, authenticated;
grant select, insert, update, delete on table private.eva_blast_daily_targets to service_role;
grant select, insert, update, delete on table private.eva_blast_campaign_daily_targets to service_role;
grant select, insert, update on table private.eva_blast_daily_target_usage to service_role;

-- ── 2. Funções puras ─────────────────────────────────────────────────────────────────────
-- Meta do dia: dia inicial = meta inicial; dia (inicial + rampa - 1) em diante = meta final.
create or replace function private.eva_blast_ramp_target(
  p_start integer, p_final integer, p_start_day date, p_ramp_days integer, p_day date)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case
    when p_start is null or p_final is null or p_start_day is null or p_day is null then null
    when p_day <= p_start_day then p_start
    when coalesce(p_ramp_days, 1) <= 1 or p_day >= p_start_day + (p_ramp_days - 1) then p_final
    else round(p_start + (p_final - p_start)::numeric * (p_day - p_start_day) / (p_ramp_days - 1))::integer
  end;
$$;
revoke all on function private.eva_blast_ramp_target(integer, integer, date, integer, date) from public, anon, authenticated;
grant execute on function private.eva_blast_ramp_target(integer, integer, date, integer, date) to service_role;

-- Segundos que faltam na janela de envio de hoje (0 fora da janela ou em dia sem envio).
create or replace function private.eva_blast_window_seconds_left(
  p_timezone text, p_window_start time, p_window_end time, p_weekdays smallint[],
  p_at timestamptz default now())
returns integer
language plpgsql
stable
set search_path = ''
as $$
declare
  v_local timestamp;
  v_start time := coalesce(p_window_start, time '09:00');
  v_end time := coalesce(p_window_end, time '18:00');
begin
  v_local := p_at at time zone coalesce(nullif(p_timezone, ''), 'America/Sao_Paulo');
  if not (extract(isodow from v_local)::smallint = any(coalesce(p_weekdays, array[1,2,3,4,5]::smallint[]))) then
    return 0;
  end if;
  if v_local::time >= v_end then
    return 0;
  end if;
  return greatest(0, extract(epoch from (v_end - greatest(v_local::time, v_start)))::integer);
exception when invalid_parameter_value then
  return 0;
end;
$$;
revoke all on function private.eva_blast_window_seconds_left(text, time, time, smallint[], timestamptz) from public, anon, authenticated;
grant execute on function private.eva_blast_window_seconds_left(text, time, time, smallint[], timestamptz) to service_role;

-- Meta da empresa para um dia (null = sem meta).
create or replace function private.eva_blast_daily_target_for(p_empresa_id uuid, p_day date)
returns integer
language sql
stable
set search_path = ''
as $$
  select private.eva_blast_ramp_target(t.start_target, t.final_target, t.start_day, t.ramp_days, p_day)
    from private.eva_blast_daily_targets t
   where t.empresa_id = p_empresa_id;
$$;
revoke all on function private.eva_blast_daily_target_for(uuid, date) from public, anon, authenticated;
grant execute on function private.eva_blast_daily_target_for(uuid, date) to service_role;

-- ── 3. Reserva e devolução (blast-processor) ─────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê a flag e as tabelas em private e grava o contador
-- atômico; só o service_role (blast-processor) executa, conferido também por auth.role().
create or replace function public.eva_blast_daily_target_reserve(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_campaign record;
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
  v_empresa_target integer;
  v_campaign_target integer;
  v_empresa_used integer;
  v_campaign_used integer;
  v_remaining integer;
  v_window_left integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role required' using errcode = '42501';
  end if;
  select c.id, c.empresa_id, c.send_timezone, c.send_window_start, c.send_window_end, c.send_weekdays
    into v_campaign
    from public.blast_campaigns c where c.id = p_campaign_id;
  if v_campaign.id is null then
    return jsonb_build_object('enforced', false, 'allowed', false, 'reason', 'campaign_missing');
  end if;
  if not private.eva_chips_flag(v_campaign.empresa_id, 'eva.blast_meta_diaria') then
    return jsonb_build_object('enforced', false, 'allowed', true);
  end if;

  v_empresa_target := private.eva_blast_daily_target_for(v_campaign.empresa_id, v_day);
  select t.daily_target into v_campaign_target
    from private.eva_blast_campaign_daily_targets t where t.campaign_id = p_campaign_id;
  if v_empresa_target is null and v_campaign_target is null then
    return jsonb_build_object('enforced', false, 'allowed', true);
  end if;

  v_window_left := private.eva_blast_window_seconds_left(v_campaign.send_timezone,
    v_campaign.send_window_start, v_campaign.send_window_end, v_campaign.send_weekdays, now());

  if v_empresa_target is not null then
    insert into private.eva_blast_daily_target_usage as u (scope_kind, scope_id, empresa_id, day, used)
    values ('empresa', v_campaign.empresa_id, v_campaign.empresa_id, v_day, 1)
    on conflict (scope_kind, scope_id, day) do update
      set used = u.used + 1, updated_at = now()
      where u.used < v_empresa_target
    returning used into v_empresa_used;
    if v_empresa_used is null or v_empresa_used > v_empresa_target then
      if v_empresa_used is not null then
        update private.eva_blast_daily_target_usage
           set used = greatest(used - 1, 0), updated_at = now()
         where scope_kind = 'empresa' and scope_id = v_campaign.empresa_id and day = v_day;
      end if;
      return jsonb_build_object('enforced', true, 'allowed', false, 'reason', 'daily_target_reached',
        'scope', 'empresa', 'day', v_day, 'target', v_empresa_target, 'windowSecondsLeft', v_window_left);
    end if;
  end if;

  if v_campaign_target is not null then
    insert into private.eva_blast_daily_target_usage as u (scope_kind, scope_id, empresa_id, day, used)
    values ('campaign', p_campaign_id, v_campaign.empresa_id, v_day, 1)
    on conflict (scope_kind, scope_id, day) do update
      set used = u.used + 1, updated_at = now()
      where u.used < v_campaign_target
    returning used into v_campaign_used;
    if v_campaign_used is null or v_campaign_used > v_campaign_target then
      if v_campaign_used is not null then
        update private.eva_blast_daily_target_usage
           set used = greatest(used - 1, 0), updated_at = now()
         where scope_kind = 'campaign' and scope_id = p_campaign_id and day = v_day;
      end if;
      if v_empresa_used is not null then
        update private.eva_blast_daily_target_usage
           set used = greatest(used - 1, 0), updated_at = now()
         where scope_kind = 'empresa' and scope_id = v_campaign.empresa_id and day = v_day;
      end if;
      return jsonb_build_object('enforced', true, 'allowed', false, 'reason', 'daily_target_reached',
        'scope', 'campaign', 'day', v_day, 'target', v_campaign_target, 'windowSecondsLeft', v_window_left);
    end if;
  end if;

  v_remaining := least(
    coalesce(v_empresa_target - v_empresa_used, 2147483647),
    coalesce(v_campaign_target - v_campaign_used, 2147483647));
  return jsonb_build_object(
    'enforced', true,
    'allowed', true,
    'day', v_day,
    'empresaTarget', v_empresa_target,
    'empresaUsed', v_empresa_used,
    'campaignTarget', v_campaign_target,
    'campaignUsed', v_campaign_used,
    'remaining', v_remaining,
    'windowSecondsLeft', v_window_left);
end;
$$;
revoke all on function public.eva_blast_daily_target_reserve(uuid) from public, anon, authenticated;
grant execute on function public.eva_blast_daily_target_reserve(uuid) to service_role;

-- SECURITY DEFINER (justificativa): devolve a unidade reservada no contador em private quando
-- o envio não saiu (chip negou, provedor recusou); só service_role, conferido por auth.role().
create or replace function public.eva_blast_daily_target_release(p_campaign_id uuid, p_day date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role required' using errcode = '42501';
  end if;
  select c.empresa_id into v_empresa_id from public.blast_campaigns c where c.id = p_campaign_id;
  if v_empresa_id is null or p_day is null then
    return false;
  end if;
  update private.eva_blast_daily_target_usage
     set used = greatest(used - 1, 0), updated_at = now()
   where day = p_day
     and ((scope_kind = 'empresa' and scope_id = v_empresa_id)
       or (scope_kind = 'campaign' and scope_id = p_campaign_id));
  return found;
end;
$$;
revoke all on function public.eva_blast_daily_target_release(uuid, date) from public, anon, authenticated;
grant execute on function public.eva_blast_daily_target_release(uuid, date) to service_role;

-- ── 4. Leitura e configuração (Diretoria) ────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): junta meta, contador e cota dos chips (tabelas em private)
-- para quem tem integrations.read na empresa; não devolve telefone, token nem nome de chip.
create or replace function public.eva_blast_daily_target_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
  v_target private.eva_blast_daily_targets;
  v_today integer;
  v_tomorrow integer;
  v_used integer;
  v_connected integer := 0;
  v_blast_capacity integer := 0;
  v_blast_used integer := 0;
  v_cap jsonb;
  r record;
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Blast target access denied' using errcode = '42501';
  end if;
  select * into v_target from private.eva_blast_daily_targets where empresa_id = p_empresa_id;
  v_today := private.eva_blast_daily_target_for(p_empresa_id, v_day);
  v_tomorrow := private.eva_blast_daily_target_for(p_empresa_id, v_day + 1);
  select u.used into v_used from private.eva_blast_daily_target_usage u
   where u.scope_kind = 'empresa' and u.scope_id = p_empresa_id and u.day = v_day;

  for r in
    select d.id
      from public.device_empresa_assignments a
      join public.devices d on d.id = a.device_id
     where a.empresa_id = p_empresa_id and a.released_at is null
       and d.status = 'connected'
       and coalesce(d.provider, '') <> 'meta_cloud'
       and (d.circuit_open_until is null or d.circuit_open_until <= now())
  loop
    v_connected := v_connected + 1;
    v_cap := private.eva_chip_pool_capacity(r.id, now());
    v_blast_capacity := v_blast_capacity + coalesce((v_cap->'caps'->>'blast')::integer, 0);
    v_blast_used := v_blast_used + coalesce((v_cap->'used'->>'blast')::integer, 0);
  end loop;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.blast_meta_diaria'),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false),
    'day', v_day,
    'ramp', case when v_target.empresa_id is null then null else jsonb_build_object(
      'startTarget', v_target.start_target, 'finalTarget', v_target.final_target,
      'startDay', v_target.start_day, 'rampDays', v_target.ramp_days) end,
    'targetToday', v_today,
    'targetTomorrow', v_tomorrow,
    'usedToday', coalesce(v_used, 0),
    'healthyChips', v_connected,
    'chipBlastCapacityToday', v_blast_capacity,
    'chipBlastUsedToday', v_blast_used,
    'plannedToday', case when v_today is null then v_blast_capacity else least(v_today, v_blast_capacity) end,
    'perChipShare', case when v_connected = 0 then 0
      else ceil(coalesce(least(v_today, v_blast_capacity), v_blast_capacity)::numeric / v_connected)::integer end,
    'capacityShortfall', case when v_today is null then 0 else greatest(v_today - v_blast_capacity, 0) end
  );
end;
$$;
revoke all on function public.eva_blast_daily_target_overview(uuid) from public, anon;
grant execute on function public.eva_blast_daily_target_overview(uuid) to authenticated;

-- SECURITY DEFINER (justificativa): grava a meta em private só para o dono C-level ativo
-- (private.eva_chip_pipeline_require_owner) e registra a mudança na auditoria do grupo.
-- p_start_target null remove a meta (o disparo volta a ser limitado só pela cota dos chips).
create or replace function public.eva_blast_daily_target_configure(
  p_empresa_id uuid, p_start_target integer, p_final_target integer, p_start_day date,
  p_ramp_days integer, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_previous private.eva_blast_daily_targets;
  v_new private.eva_blast_daily_targets;
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'blast_target_reason_required' using errcode = '22023';
  end if;
  select * into v_previous from private.eva_blast_daily_targets where empresa_id = p_empresa_id;
  if p_start_target is null then
    delete from private.eva_blast_daily_targets where empresa_id = p_empresa_id;
  else
    if p_start_target not between 1 and 100000
       or coalesce(p_final_target, p_start_target) not between 1 and 100000
       or coalesce(p_ramp_days, 1) not between 1 and 365 then
      raise exception 'blast_target_invalid' using errcode = '22023';
    end if;
    insert into private.eva_blast_daily_targets as t(
      empresa_id, start_target, final_target, start_day, ramp_days, updated_by, updated_at)
    values (p_empresa_id, p_start_target, coalesce(p_final_target, p_start_target),
      coalesce(p_start_day, (now() at time zone 'America/Sao_Paulo')::date),
      coalesce(p_ramp_days, 1), v_user, now())
    on conflict (empresa_id) do update set
      start_target = excluded.start_target,
      final_target = excluded.final_target,
      start_day = excluded.start_day,
      ramp_days = excluded.ramp_days,
      updated_by = excluded.updated_by,
      updated_at = now()
    returning * into v_new;
  end if;

  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa_id, 'settings',
    jsonb_build_object('kind', 'blast_daily_target', 'value', to_jsonb(v_previous) - 'updated_by' - 'updated_at'),
    jsonb_build_object('kind', 'blast_daily_target', 'value', coalesce(to_jsonb(v_new) - 'updated_by' - 'updated_at', 'null'::jsonb)),
    btrim(p_reason), v_user);

  return public.eva_blast_daily_target_overview(p_empresa_id);
end;
$$;
revoke all on function public.eva_blast_daily_target_configure(uuid, integer, integer, date, integer, text) from public, anon;
grant execute on function public.eva_blast_daily_target_configure(uuid, integer, integer, date, integer, text) to authenticated;

-- SECURITY DEFINER (justificativa): teto diário de UMA campanha em private, só para o dono
-- C-level ativo da empresa da campanha; null remove o teto. Auditado no grupo de chips.
create or replace function public.eva_blast_campaign_daily_target_set(
  p_campaign_id uuid, p_daily_target integer, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_empresa_id uuid;
  v_previous integer;
begin
  select c.empresa_id into v_empresa_id from public.blast_campaigns c where c.id = p_campaign_id;
  if v_empresa_id is null then
    raise exception 'blast_campaign_missing' using errcode = '22023';
  end if;
  v_user := private.eva_chip_pipeline_require_owner(v_empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'blast_target_reason_required' using errcode = '22023';
  end if;
  select daily_target into v_previous from private.eva_blast_campaign_daily_targets where campaign_id = p_campaign_id;
  if p_daily_target is null then
    delete from private.eva_blast_campaign_daily_targets where campaign_id = p_campaign_id;
  else
    if p_daily_target not between 1 and 100000 then
      raise exception 'blast_target_invalid' using errcode = '22023';
    end if;
    insert into private.eva_blast_campaign_daily_targets as t(campaign_id, empresa_id, daily_target, updated_by, updated_at)
    values (p_campaign_id, v_empresa_id, p_daily_target, v_user, now())
    on conflict (campaign_id) do update set daily_target = excluded.daily_target,
      updated_by = excluded.updated_by, updated_at = now();
  end if;
  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (v_empresa_id, 'settings',
    jsonb_build_object('kind', 'blast_campaign_daily_target', 'campaignId', p_campaign_id, 'value', v_previous),
    jsonb_build_object('kind', 'blast_campaign_daily_target', 'campaignId', p_campaign_id, 'value', p_daily_target),
    btrim(p_reason), v_user);
  return jsonb_build_object('campaignId', p_campaign_id, 'dailyTarget', p_daily_target);
end;
$$;
revoke all on function public.eva_blast_campaign_daily_target_set(uuid, integer, text) from public, anon;
grant execute on function public.eva_blast_campaign_daily_target_set(uuid, integer, text) to authenticated;

-- ── 5. Índices e manutenção das filas do disparo ─────────────────────────────────────────
-- Lista das campanhas running a cada tique (antes: varredura de blast_campaigns).
create index if not exists blast_campaigns_running_started_idx
  on public.blast_campaigns (started_at, id) where status = 'running';
-- Último envio por chip (ritmo por saúde do chip no blast-processor).
create index if not exists blast_delivery_attempts_device_created_idx
  on public.blast_delivery_attempts (device_id, created_at desc) where device_id is not null;
-- Com 10 mil envios por dia estas tabelas acumulam linhas mortas rápido; o padrão (20%) só
-- limparia depois de centenas de milhares e deixaria o claim (skip locked) mais lento.
alter table public.blast_contacts set (autovacuum_vacuum_scale_factor = 0.02, autovacuum_analyze_scale_factor = 0.02);
alter table public.blast_delivery_attempts set (autovacuum_vacuum_scale_factor = 0.02, autovacuum_analyze_scale_factor = 0.02);

-- ── 6. Devolver o lease da campanha ao terminar o lote ──────────────────────────────────
-- Antes o lease `blast:<campanha>` só vencia pelo tempo (25 s). Com o agendador a cada 15 s e
-- o lote usando o orçamento inteiro, a chamada seguinte encontrava o lease ainda preso e
-- pulava a campanha ("leased"): metade dos tiques não enviava nada (medido no teste de carga).
-- SECURITY DEFINER (justificativa): apaga só o lease em private.job_leases cujo id o próprio
-- chamador recebeu de acquire_job_lease; só service_role, conferido por auth.role().
create or replace function public.eva_release_job_lease(p_job_name text, p_lease_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role required' using errcode = '42501';
  end if;
  if p_job_name is null or p_lease_id is null then
    return false;
  end if;
  update private.job_leases
     set locked_until = now() - interval '1 second', updated_at = now()
   where job_name = p_job_name and lease_id = p_lease_id and locked_until > now();
  return found;
end;
$$;
revoke all on function public.eva_release_job_lease(text, uuid) from public, anon, authenticated;
grant execute on function public.eva_release_job_lease(text, uuid) to service_role;
