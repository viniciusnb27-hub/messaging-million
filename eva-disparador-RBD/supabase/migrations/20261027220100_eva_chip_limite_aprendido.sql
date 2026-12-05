-- eva_chip_limite_aprendido_20261027: limite diário por chip que começa baixo e sobe com a saúde.
--
-- Hoje o limite do chip é fixo (private.eva_chip_pool_settings: daily_limit / ramp_daily_limit).
-- O ciclo diário abaixo guarda, por chip, um limite "aprendido" em private.eva_chip_learned_limits:
--   * sem histórico: começa no limite de rampa (o piso);
--   * saúde >= 0,9, falha de ontem < 5% e uso de ontem >= 70% do limite: sobe 25%, até o teto
--     (o limite diário da empresa ou o ajuste manual do chip);
--   * saúde < 0,6 ou falha de ontem >= 15%: cai pela metade, nunca abaixo do piso;
--   * senão, fica como está.
-- O ciclo roda no máximo uma vez por chip por dia (São Paulo) e SEMPRE grava (modo sombra).
-- A cota só passa a respeitar o valor aprendido na empresa que tiver a flag
-- 'eva.chips_limite_aprendido' ligada (nasce DESLIGADA). O aprendido só reduz o limite,
-- nunca passa do que o dono configurou. Chips em aquecimento, quarentena ou aposentados
-- não entram. Não toca provedor, WhatsApp, fila, financeiro nem segredo.

-- dono: Diretoria (Ederson); liga e desliga pela flag, depois de liberar o efeito externo.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.chips_limite_aprendido',
  false,
  jsonb_build_object(
    'description', 'Limite diário do chip aprendido pela saúde: começa na rampa e sobe até o teto da empresa.',
    'release', 'eva_chip_limite_aprendido_20261027'
  )
)
on conflict (flag_key) do nothing;

create table if not exists private.eva_chip_learned_limits (
  device_id uuid primary key references public.devices(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  learned_limit integer not null check (learned_limit between 1 and 10000),
  last_day date not null,
  last_action text not null check (last_action in ('start', 'up', 'down', 'hold')),
  last_health numeric,
  last_fail_pct numeric,
  last_used integer,
  updated_at timestamptz not null default now()
);
alter table private.eva_chip_learned_limits enable row level security;
drop policy if exists eva_chip_learned_limits_service on private.eva_chip_learned_limits;
create policy eva_chip_learned_limits_service on private.eva_chip_learned_limits
  for all to service_role using (true) with check (true);
revoke all on table private.eva_chip_learned_limits from public, anon, authenticated;
grant select, insert, update on table private.eva_chip_learned_limits to service_role;

-- Decisão pura do novo limite (testável sem fixtures).
create or replace function private.eva_chip_learned_limit_next(
  p_current integer, p_floor integer, p_ceiling integer,
  p_health numeric, p_fail_pct numeric, p_used integer)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select case
    when p_current is null
      then jsonb_build_object('limit', least(p_floor, p_ceiling), 'action', 'start')
    when p_health < 0.6 or p_fail_pct >= 15
      then jsonb_build_object('limit', greatest(least(p_floor, p_ceiling), floor(p_current * 0.5)::integer), 'action', 'down')
    when p_health >= 0.9 and p_fail_pct < 5 and p_used >= ceil(p_current * 0.7)
      then jsonb_build_object('limit', least(p_ceiling, ceil(p_current * 1.25)::integer), 'action', 'up')
    else jsonb_build_object('limit', least(p_current, p_ceiling), 'action', 'hold')
  end;
$$;
revoke all on function private.eva_chip_learned_limit_next(integer, integer, integer, numeric, numeric, integer)
  from public, anon, authenticated;
grant execute on function private.eva_chip_learned_limit_next(integer, integer, integer, numeric, numeric, integer)
  to service_role;

-- SECURITY DEFINER (justificativa): grava em private.eva_chip_learned_limits; exige service_role dentro e o EXECUTE é só dele.
create or replace function public.eva_chip_learned_limit_cycle(p_now timestamptz default now())
returns jsonb
language plpgsql
volatile
security definer
set search_path = pg_catalog, public, private
set statement_timeout = '20s'
as $$
declare
  v_today date := (p_now at time zone 'America/Sao_Paulo')::date;
  v_yesterday_start timestamptz := (((p_now at time zone 'America/Sao_Paulo')::date - 1)::timestamp at time zone 'America/Sao_Paulo');
  v_today_start timestamptz := ((p_now at time zone 'America/Sao_Paulo')::date)::timestamp at time zone 'America/Sao_Paulo';
  v_row record;
  v_settings private.eva_chip_pool_settings;
  v_ceiling integer;
  v_floor integer;
  v_failed integer;
  v_total integer;
  v_blast integer;
  v_fail_pct numeric;
  v_next jsonb;
  v_count integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_chip_learned_limit_service_role_required' using errcode = '42501';
  end if;

  for v_row in
    select d.id as device_id, a.empresa_id, coalesce(d.health_score, 1) as health,
           m.daily_limit_override, l.learned_limit, l.last_day
      from public.devices d
      join public.device_empresa_assignments a on a.device_id = d.id and a.released_at is null
      left join private.eva_chip_pool_members m on m.device_id = d.id
      left join private.eva_chip_learned_limits l on l.device_id = d.id
     where coalesce(m.stage, 'ativo') in ('ativo', 'rampa')
       and (l.last_day is null or l.last_day < v_today)
  loop
    v_settings := private.eva_chip_pool_settings_for(v_row.empresa_id);
    v_ceiling := coalesce(v_row.daily_limit_override, v_settings.daily_limit);
    v_floor := least(v_settings.ramp_daily_limit, v_ceiling);

    select count(*)::integer, count(*) filter (where o.status = 'failed')::integer
      into v_total, v_failed
      from public.message_delivery_outbox o
     where o.device_id = v_row.device_id
       and o.created_at >= v_yesterday_start and o.created_at < v_today_start
       and o.status in ('sent', 'delivery_unknown', 'failed', 'accepted', 'delivered', 'read');
    select coalesce(u.sent_count, 0) into v_blast
      from public.device_daily_usage u
     where u.device_id = v_row.device_id and u.day = v_today - 1;
    v_blast := coalesce(v_blast, 0);
    v_fail_pct := case when v_total > 0 then v_failed * 100.0 / v_total else 0 end;

    v_next := private.eva_chip_learned_limit_next(
      v_row.learned_limit, v_floor, v_ceiling, v_row.health, v_fail_pct, coalesce(v_total, 0) + v_blast);

    insert into private.eva_chip_learned_limits as l
      (device_id, empresa_id, learned_limit, last_day, last_action, last_health, last_fail_pct, last_used, updated_at)
    values (v_row.device_id, v_row.empresa_id, (v_next->>'limit')::integer, v_today, v_next->>'action',
            v_row.health, round(v_fail_pct, 2), coalesce(v_total, 0) + v_blast, p_now)
    on conflict (device_id) do update set
      learned_limit = excluded.learned_limit, last_day = excluded.last_day,
      last_action = excluded.last_action, last_health = excluded.last_health,
      last_fail_pct = excluded.last_fail_pct, last_used = excluded.last_used,
      updated_at = excluded.updated_at;
    v_count := v_count + 1;
  end loop;

  return jsonb_build_object('day', v_today, 'updated', v_count);
end;
$$;
revoke all on function public.eva_chip_learned_limit_cycle(timestamptz) from public, anon, authenticated;
grant execute on function public.eva_chip_learned_limit_cycle(timestamptz) to service_role;
comment on function public.eva_chip_learned_limit_cycle(timestamptz) is
  'Ajusta o limite aprendido de cada chip uma vez por dia (modo sombra); a cota só o usa com eva.chips_limite_aprendido ligada.';

-- A cota passa a respeitar o limite aprendido (só reduz), com a flag ligada na empresa.
-- Mesmo corpo de antes; só entra um trecho entre o cálculo do limite e a divisão por tipo.
do $patch$
declare
  v_def text := pg_get_functiondef('private.eva_chip_pool_capacity(uuid, timestamptz)'::regprocedure);
  v_marker constant text := '  v_otp_cap := floor(v_limit * v_settings.otp_pct / 100.0)::integer;';
  v_inject constant text :=
    E'  if v_limit > 0 and private.eva_chips_flag(v_empresa_id, ''eva.chips_limite_aprendido'') then\n'
    || E'    v_limit := least(v_limit, coalesce(\n'
    || E'      (select l.learned_limit from private.eva_chip_learned_limits l where l.device_id = p_device_id), v_limit));\n'
    || E'  end if;\n';
begin
  if position(v_marker in v_def) = 0 then
    raise exception 'eva_chip_pool_capacity: ponto de troca não encontrado';
  end if;
  if position('eva.chips_limite_aprendido' in v_def) = 0 then
    execute replace(v_def, v_marker, v_inject || v_marker);
  end if;
end
$patch$;
