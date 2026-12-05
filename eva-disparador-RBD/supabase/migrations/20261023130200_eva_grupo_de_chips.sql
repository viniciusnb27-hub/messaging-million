-- eva_grupo_de_chips_20261021: todo chip conectado da empresa entra num grupo gerido pela EVA.
-- PR 3 de 5 do pedido do dono "qualquer chip faz tudo, a EVA controla e o histórico do
-- cliente é único". Empilhado sobre a conversa por cliente (20261023130100).
--
-- Com a flag 'eva.chips_pool' LIGADA para a empresa (nasce DESLIGADA):
--   1. Grupo: todo chip com atribuição ativa à empresa (device_empresa_assignments) faz
--      parte do grupo. Não precisa cadastrar.
--   2. Ciclo de vida por chip: aquecimento -> rampa -> ativo -> quarentena -> aposentado.
--      Chip sem registro conta como 'ativo' (o chip01 de hoje continua como está). Só rampa e
--      ativo trabalham; aquecimento, quarentena e aposentado têm cota zero. A troca de etapa é
--      do dono pelo C-Level (/devices/plano) e fica registrada.
--   3. Cota diária por chip (padrão 200; rampa usa a cota de rampa, padrão 50), dividida por
--      tipo de mensagem:
--        * OTP: até 20% reservados. A reserva não usada passa para respostas depois das 20h
--          (horário de São Paulo), nunca para disparo.
--        * Respostas: prioridade. Usam tudo o que sobra, menos a reserva de OTP ainda livre;
--          pelo menos 30% ficam garantidos (o disparo nunca come esse piso).
--        * Disparo: no máximo 50%.
--      Contagem do dia (São Paulo): disparo = public.device_daily_usage (o mesmo contador de
--      hoje); OTP e respostas = public.message_delivery_outbox do chip (OTP =
--      clinic_first_access_otp, clinic_self_registration_otp, patient_auth_security_notice;
--      o resto é resposta).
--   4. Kill switch por tipo (OTP, respostas, disparo) por empresa.
--   5. Disparo: public.eva_reserve_device_send_capacity passa a respeitar também a cota de
--      disparo do grupo (e a etapa e o kill switch do chip). OTP e respostas usam a cota a
--      partir da parte 4 (escolha do chip).
--
-- Com a flag desligada nada muda: eva_reserve_device_send_capacity faz exatamente o que fazia.
--
-- Tabelas novas no schema private (sem acesso do navegador), RLS ligada com policy de
-- service_role. O C-Level lê e muda por RPC: leitura com 'integrations.read', escrita só do
-- dono C-Level (a mesma regra do plano de chips). As RPCs públicas são SECURITY DEFINER porque
-- leem tabelas do schema private e conferem a permissão por dentro; GRANT só para
-- authenticated. Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function.

begin;

-- ── 1. Flag ──────────────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.chips_pool',
  false,
  jsonb_build_object(
    'description', 'Grupo de chips da EVA: ciclo de vida e cota diária por tipo (OTP, respostas, disparo).',
    'release', 'eva_grupo_de_chips_20261021'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Configuração por empresa ──────────────────────────────────────────────────────────
create table if not exists private.eva_chip_pool_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  daily_limit integer not null default 200 check (daily_limit between 1 and 10000),
  ramp_daily_limit integer not null default 50 check (ramp_daily_limit between 1 and 10000),
  otp_pct integer not null default 20 check (otp_pct between 0 and 100),
  reply_min_pct integer not null default 30 check (reply_min_pct between 0 and 100),
  blast_max_pct integer not null default 50 check (blast_max_pct between 0 and 100),
  otp_spill_hour integer not null default 20 check (otp_spill_hour between 0 and 24),
  otp_enabled boolean not null default true,
  reply_enabled boolean not null default true,
  blast_enabled boolean not null default true,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  constraint eva_chip_pool_settings_split_check check (otp_pct + reply_min_pct <= 100 and otp_pct + blast_max_pct <= 100 and reply_min_pct + blast_max_pct <= 100)
);
alter table private.eva_chip_pool_settings enable row level security;
drop policy if exists eva_chip_pool_settings_service on private.eva_chip_pool_settings;
create policy eva_chip_pool_settings_service on private.eva_chip_pool_settings
  for all to service_role using (true) with check (true);
revoke all on table private.eva_chip_pool_settings from public, anon, authenticated;
grant select, insert, update on table private.eva_chip_pool_settings to service_role;

-- ── 3. Etapa de cada chip ────────────────────────────────────────────────────────────────
create table if not exists private.eva_chip_pool_members (
  device_id uuid primary key references public.devices(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  stage text not null default 'ativo'
    check (stage in ('aquecimento', 'rampa', 'ativo', 'quarentena', 'aposentado')),
  stage_since timestamptz not null default now(),
  daily_limit_override integer check (daily_limit_override is null or daily_limit_override between 1 and 10000),
  reason text,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
create index if not exists eva_chip_pool_members_empresa_idx on private.eva_chip_pool_members (empresa_id, stage);
alter table private.eva_chip_pool_members enable row level security;
drop policy if exists eva_chip_pool_members_service on private.eva_chip_pool_members;
create policy eva_chip_pool_members_service on private.eva_chip_pool_members
  for all to service_role using (true) with check (true);
revoke all on table private.eva_chip_pool_members from public, anon, authenticated;
grant select, insert, update on table private.eva_chip_pool_members to service_role;

create table if not exists private.eva_chip_pool_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  device_id uuid references public.devices(id) on delete set null,
  action text not null check (action in ('settings', 'stage')),
  previous_value jsonb,
  new_value jsonb not null,
  reason text not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists eva_chip_pool_audit_empresa_idx on private.eva_chip_pool_audit (empresa_id, created_at desc);
alter table private.eva_chip_pool_audit enable row level security;
drop policy if exists eva_chip_pool_audit_service on private.eva_chip_pool_audit;
create policy eva_chip_pool_audit_service on private.eva_chip_pool_audit
  for all to service_role using (true) with check (true);
revoke all on table private.eva_chip_pool_audit from public, anon, authenticated;
grant select, insert on table private.eva_chip_pool_audit to service_role;

-- Contagem por chip e dia sem varrer a caixa de saída.
create index if not exists message_delivery_outbox_device_created_idx
  on public.message_delivery_outbox (device_id, created_at)
  where device_id is not null;

-- ── 4. Leitura da cota ───────────────────────────────────────────────────────────────────
create or replace function private.eva_chip_pool_settings_for(p_empresa_id uuid)
returns private.eva_chip_pool_settings
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select s from private.eva_chip_pool_settings s where s.empresa_id = p_empresa_id),
    row(p_empresa_id, 200, 50, 20, 30, 50, 20, true, true, true, null, now())::private.eva_chip_pool_settings);
$$;
revoke all on function private.eva_chip_pool_settings_for(uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_settings_for(uuid) to service_role;

-- Tipo da mensagem a partir da origem da caixa de saída.
create or replace function private.eva_chip_pool_outbox_kind(p_source text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_source in ('clinic_first_access_otp', 'clinic_self_registration_otp', 'patient_auth_security_notice')
      then 'otp'
    else 'reply'
  end;
$$;
revoke all on function private.eva_chip_pool_outbox_kind(text) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_outbox_kind(text) to service_role;

-- Cota de um chip agora. Devolve etapa, limite, usado, teto e o que resta por tipo.
-- p_at existe para testar o corte das 20h.
create or replace function private.eva_chip_pool_capacity(p_device_id uuid, p_at timestamptz default now())
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
  v_settings private.eva_chip_pool_settings;
  v_member private.eva_chip_pool_members;
  v_stage text;
  v_local timestamp := p_at at time zone 'America/Sao_Paulo';
  v_day date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_day_start timestamptz := ((p_at at time zone 'America/Sao_Paulo')::date)::timestamp at time zone 'America/Sao_Paulo';
  v_limit integer;
  v_otp_cap integer;
  v_reply_min integer;
  v_blast_cap integer;
  v_otp_used integer := 0;
  v_reply_used integer := 0;
  v_blast_used integer := 0;
  v_total_used integer;
  v_otp_reserve_left integer;
  v_otp_reserve_for_replies integer;
  v_reply_floor_left integer;
  v_spilled boolean;
  v_connected boolean;
begin
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa_id is null then
    return jsonb_build_object('deviceId', p_device_id, 'inPool', false);
  end if;

  v_settings := private.eva_chip_pool_settings_for(v_empresa_id);
  select * into v_member from private.eva_chip_pool_members m
   where m.device_id = p_device_id and m.empresa_id = v_empresa_id;
  v_stage := coalesce(v_member.stage, 'ativo');

  select d.status = 'connected' and (d.circuit_open_until is null or d.circuit_open_until <= p_at)
    into v_connected
    from public.devices d where d.id = p_device_id;

  v_limit := case v_stage
    when 'ativo' then coalesce(v_member.daily_limit_override, v_settings.daily_limit)
    when 'rampa' then least(v_settings.ramp_daily_limit, coalesce(v_member.daily_limit_override, v_settings.daily_limit))
    else 0 end;
  v_otp_cap := floor(v_limit * v_settings.otp_pct / 100.0)::integer;
  v_reply_min := ceil(v_limit * v_settings.reply_min_pct / 100.0)::integer;
  v_blast_cap := floor(v_limit * v_settings.blast_max_pct / 100.0)::integer;

  select coalesce(u.sent_count, 0) into v_blast_used
    from public.device_daily_usage u where u.device_id = p_device_id and u.day = v_day;
  v_blast_used := coalesce(v_blast_used, 0);
  select
    count(*) filter (where private.eva_chip_pool_outbox_kind(o.source) = 'otp'),
    count(*) filter (where private.eva_chip_pool_outbox_kind(o.source) = 'reply')
    into v_otp_used, v_reply_used
    from public.message_delivery_outbox o
   where o.device_id = p_device_id
     and o.created_at >= v_day_start
     and o.created_at < v_day_start + interval '1 day'
     and o.status in ('sending', 'accepted', 'delivered', 'read', 'sent', 'delivery_unknown');

  v_total_used := v_otp_used + v_reply_used + v_blast_used;
  v_spilled := extract(hour from v_local) >= v_settings.otp_spill_hour;
  v_otp_reserve_left := greatest(v_otp_cap - v_otp_used, 0);
  -- Depois das 20h a reserva de OTP não usada passa para respostas (nunca para disparo).
  v_otp_reserve_for_replies := case when v_spilled then 0 else v_otp_reserve_left end;
  v_reply_floor_left := greatest(v_reply_min - v_reply_used, 0);

  return jsonb_build_object(
    'deviceId', p_device_id,
    'empresaId', v_empresa_id,
    'inPool', true,
    'stage', v_stage,
    'stageSince', v_member.stage_since,
    'connected', coalesce(v_connected, false),
    'day', v_day,
    'limit', v_limit,
    'otpSpilledToReplies', v_spilled,
    'caps', jsonb_build_object('otp', v_otp_cap, 'replyMin', v_reply_min, 'blast', v_blast_cap),
    'used', jsonb_build_object('otp', v_otp_used, 'reply', v_reply_used, 'blast', v_blast_used, 'total', v_total_used),
    'enabled', jsonb_build_object('otp', v_settings.otp_enabled, 'reply', v_settings.reply_enabled, 'blast', v_settings.blast_enabled),
    'remaining', jsonb_build_object(
      'otp', case when v_settings.otp_enabled
        then greatest(least(v_otp_cap - v_otp_used, v_limit - v_total_used), 0) else 0 end,
      'reply', case when v_settings.reply_enabled
        then greatest(v_limit - v_total_used - v_otp_reserve_for_replies, 0) else 0 end,
      'blast', case when v_settings.blast_enabled
        then greatest(least(v_blast_cap - v_blast_used,
                            v_limit - v_total_used - v_otp_reserve_left - v_reply_floor_left), 0)
        else 0 end
    )
  );
end;
$$;
revoke all on function private.eva_chip_pool_capacity(uuid, timestamptz) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_capacity(uuid, timestamptz) to service_role;

-- O chip pode mandar mais uma mensagem deste tipo agora? (flag desligada = sempre sim)
create or replace function private.eva_chip_pool_allows(p_device_id uuid, p_kind text, p_at timestamptz default now())
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
  v_capacity jsonb;
begin
  if p_kind not in ('otp', 'reply', 'blast') then
    return false;
  end if;
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa_id is null or not private.eva_chips_flag(v_empresa_id, 'eva.chips_pool') then
    return true;
  end if;
  v_capacity := private.eva_chip_pool_capacity(p_device_id, p_at);
  return coalesce((v_capacity->'remaining'->>p_kind)::integer, 0) > 0;
end;
$$;
revoke all on function private.eva_chip_pool_allows(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_allows(uuid, text, timestamptz) to service_role;

-- ── 5. Disparo respeita a cota do grupo ──────────────────────────────────────────────────
-- Mesmo corpo de antes; com a flag ligada, antes de contar, confere a cota de disparo do
-- grupo (etapa do chip, teto de 50%, piso das respostas, reserva de OTP e kill switch).
create or replace function public.eva_reserve_device_send_capacity(p_device_id uuid, p_daily_limit integer)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_day date:=(now() at time zone 'America/Sao_Paulo')::date; v_count integer;
begin
  if p_daily_limit is null or p_daily_limit<1 or p_daily_limit>100000 then raise exception 'Invalid daily limit' using errcode='22023'; end if;
  if not private.eva_chip_pool_allows(p_device_id, 'blast') then
    return jsonb_build_object('reserved',false,'day',v_day,'limit',p_daily_limit,'reason','chip_pool_blast_quota');
  end if;
  insert into public.device_daily_usage(device_id,day,sent_count)
  values(p_device_id,v_day,1)
  on conflict(device_id,day) do update set sent_count=public.device_daily_usage.sent_count+1
  where public.device_daily_usage.sent_count<p_daily_limit
  returning sent_count into v_count;
  if v_count is null then return jsonb_build_object('reserved',false,'day',v_day,'limit',p_daily_limit); end if;
  return jsonb_build_object('reserved',true,'day',v_day,'sentCount',v_count,'limit',p_daily_limit);
end; $$;
revoke all on function public.eva_reserve_device_send_capacity(uuid, integer) from public, anon, authenticated;
grant execute on function public.eva_reserve_device_send_capacity(uuid, integer) to service_role;

-- ── 6. C-Level: ver e configurar ─────────────────────────────────────────────────────────
create or replace function public.eva_chip_pool_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_settings private.eva_chip_pool_settings;
begin
  if v_user is null or coalesce(auth.role(), '') = 'service_role'
     or not private.eva_has_capability(p_empresa_id, 'integrations.read', v_user) then
    raise exception 'Chip pool access denied' using errcode = '42501';
  end if;
  v_settings := private.eva_chip_pool_settings_for(p_empresa_id);
  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.chips_pool'),
    'ownerCanManage', coalesce(private.eva_is_c_level_owner(v_user), false)
      and private.eva_has_capability(p_empresa_id, 'integrations.salvy.manage', v_user),
    'settings', jsonb_build_object(
      'dailyLimit', v_settings.daily_limit,
      'rampDailyLimit', v_settings.ramp_daily_limit,
      'otpPct', v_settings.otp_pct,
      'replyMinPct', v_settings.reply_min_pct,
      'blastMaxPct', v_settings.blast_max_pct,
      'otpSpillHour', v_settings.otp_spill_hour,
      'otpEnabled', v_settings.otp_enabled,
      'replyEnabled', v_settings.reply_enabled,
      'blastEnabled', v_settings.blast_enabled,
      'updatedAt', v_settings.updated_at),
    'chips', (
      select coalesce(jsonb_agg(jsonb_build_object(
          'deviceId', d.id,
          'name', d.name,
          'phoneNumber', d.phone_number,
          'status', d.status,
          'circuitOpenUntil', d.circuit_open_until,
          'capacity', private.eva_chip_pool_capacity(d.id)
        ) order by d.name, d.id), '[]'::jsonb)
        from public.device_empresa_assignments assignment
        join public.devices d on d.id = assignment.device_id
       where assignment.empresa_id = p_empresa_id and assignment.released_at is null)
  );
end;
$$;
revoke all on function public.eva_chip_pool_overview(uuid) from public, anon;
grant execute on function public.eva_chip_pool_overview(uuid) to authenticated;

create or replace function public.eva_chip_pool_configure(p_empresa_id uuid, p_settings jsonb, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_previous private.eva_chip_pool_settings;
  v_new private.eva_chip_pool_settings;
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'chip_pool_reason_required' using errcode = '22023';
  end if;
  if p_settings is null or jsonb_typeof(p_settings) <> 'object' then
    raise exception 'chip_pool_settings_invalid' using errcode = '22023';
  end if;
  v_previous := private.eva_chip_pool_settings_for(p_empresa_id);

  insert into private.eva_chip_pool_settings as s(
    empresa_id, daily_limit, ramp_daily_limit, otp_pct, reply_min_pct, blast_max_pct,
    otp_spill_hour, otp_enabled, reply_enabled, blast_enabled, updated_by, updated_at)
  values (
    p_empresa_id,
    coalesce((p_settings->>'dailyLimit')::integer, v_previous.daily_limit),
    coalesce((p_settings->>'rampDailyLimit')::integer, v_previous.ramp_daily_limit),
    coalesce((p_settings->>'otpPct')::integer, v_previous.otp_pct),
    coalesce((p_settings->>'replyMinPct')::integer, v_previous.reply_min_pct),
    coalesce((p_settings->>'blastMaxPct')::integer, v_previous.blast_max_pct),
    coalesce((p_settings->>'otpSpillHour')::integer, v_previous.otp_spill_hour),
    coalesce((p_settings->>'otpEnabled')::boolean, v_previous.otp_enabled),
    coalesce((p_settings->>'replyEnabled')::boolean, v_previous.reply_enabled),
    coalesce((p_settings->>'blastEnabled')::boolean, v_previous.blast_enabled),
    v_user, now())
  on conflict (empresa_id) do update set
    daily_limit = excluded.daily_limit,
    ramp_daily_limit = excluded.ramp_daily_limit,
    otp_pct = excluded.otp_pct,
    reply_min_pct = excluded.reply_min_pct,
    blast_max_pct = excluded.blast_max_pct,
    otp_spill_hour = excluded.otp_spill_hour,
    otp_enabled = excluded.otp_enabled,
    reply_enabled = excluded.reply_enabled,
    blast_enabled = excluded.blast_enabled,
    updated_by = excluded.updated_by,
    updated_at = now()
  returning * into v_new;

  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa_id, 'settings', to_jsonb(v_previous) - 'updated_by' - 'updated_at',
    to_jsonb(v_new) - 'updated_by' - 'updated_at', btrim(p_reason), v_user);

  return public.eva_chip_pool_overview(p_empresa_id);
end;
$$;
revoke all on function public.eva_chip_pool_configure(uuid, jsonb, text) from public, anon;
grant execute on function public.eva_chip_pool_configure(uuid, jsonb, text) to authenticated;

-- Etapas: aquecimento -> rampa -> ativo -> quarentena -> aposentado. Quarentena volta para
-- rampa ou ativo; aposentado é final; qualquer etapa pode ir para quarentena ou aposentado.
create or replace function public.eva_chip_pool_set_stage(
  p_empresa_id uuid, p_device_id uuid, p_stage text, p_daily_limit_override integer, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid;
  v_previous private.eva_chip_pool_members;
  v_from text;
begin
  v_user := private.eva_chip_pipeline_require_owner(p_empresa_id);
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'chip_pool_reason_required' using errcode = '22023';
  end if;
  if p_stage not in ('aquecimento', 'rampa', 'ativo', 'quarentena', 'aposentado') then
    raise exception 'chip_pool_stage_invalid' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.device_empresa_assignments assignment
     where assignment.device_id = p_device_id and assignment.empresa_id = p_empresa_id
       and assignment.released_at is null) then
    raise exception 'chip_pool_device_not_in_company' using errcode = '42501';
  end if;

  select * into v_previous from private.eva_chip_pool_members m where m.device_id = p_device_id for update;
  v_from := coalesce(v_previous.stage, 'ativo');
  if v_from = 'aposentado' and p_stage <> 'aposentado' then
    raise exception 'chip_pool_stage_retired' using errcode = '22023';
  end if;
  if p_stage <> v_from and not (
       p_stage in ('quarentena', 'aposentado')
    or (v_from = 'aquecimento' and p_stage = 'rampa')
    or (v_from = 'rampa' and p_stage = 'ativo')
    or (v_from = 'quarentena' and p_stage in ('rampa', 'ativo'))
    or (v_from = 'ativo' and p_stage = 'rampa')) then
    raise exception 'chip_pool_stage_transition_invalid' using errcode = '22023';
  end if;

  insert into private.eva_chip_pool_members as m(
    device_id, empresa_id, stage, stage_since, daily_limit_override, reason, updated_by, updated_at)
  values (p_device_id, p_empresa_id, p_stage, now(), p_daily_limit_override, btrim(p_reason), v_user, now())
  on conflict (device_id) do update set
    empresa_id = excluded.empresa_id,
    stage = excluded.stage,
    stage_since = case when m.stage = excluded.stage then m.stage_since else now() end,
    daily_limit_override = excluded.daily_limit_override,
    reason = excluded.reason,
    updated_by = excluded.updated_by,
    updated_at = now();

  insert into private.eva_chip_pool_audit(empresa_id, device_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa_id, p_device_id, 'stage',
    jsonb_build_object('stage', v_from, 'dailyLimitOverride', v_previous.daily_limit_override),
    jsonb_build_object('stage', p_stage, 'dailyLimitOverride', p_daily_limit_override),
    btrim(p_reason), v_user);

  return private.eva_chip_pool_capacity(p_device_id);
end;
$$;
revoke all on function public.eva_chip_pool_set_stage(uuid, uuid, text, integer, text) from public, anon;
grant execute on function public.eva_chip_pool_set_stage(uuid, uuid, text, integer, text) to authenticated;

commit;
