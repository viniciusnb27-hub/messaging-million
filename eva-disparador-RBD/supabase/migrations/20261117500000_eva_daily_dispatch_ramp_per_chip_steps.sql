-- eva_rampa_por_chip_20261117: teto por chip vindo da config e rampa automática por chip.
--
-- Hoje, com eva.daily_dispatch_ramp ligada, private.eva_daily_dispatch_ramp_chip_allows usa
-- constantes fixas (teto 140, reserva quente 42, folga 14, respostas 40, OTP 20) e
-- public.eva_reserve_device_send_capacity corta o chip em least(daily_limit, 140). Na prática o
-- chip para em ~84 frios por dia, e o config.perChip da flag não é lido.
--
-- Esta migration (aditiva; só recria funções e acrescenta chaves que faltam na config):
--   1. O teto por chip passa a vir de config.perChip da flag eva.daily_dispatch_ramp, com merge
--      default || override da empresa e o valor de hoje como fallback:
--        dispatches (140), replies (40), otps (20), hotReservePct (30), bufferPct (10).
--      Com a config de hoje o resultado é idêntico ao anterior (42 = 30% de 140, 14 = 10%).
--   2. Rampa automática por chip, atrás de perChip.coldStepsEnabled (nasce false):
--        patamares perChip.coldSteps (padrão 50, 75, 100, 150, 200 frios por dia); o chip sobe um
--        patamar por dia anterior (São Paulo) em que realmente enviou disparo
--        (device_daily_usage.sent_count > 0) e não foi pausado por reputação
--        (eva_chip_reputation_events: decision 'pause', enforced). A data de criação do chip não
--        conta. A reserva quente e a folga crescem na mesma proporção do frio (30%/10% do total),
--        e o teto total vira o maior entre perChip.dispatches e frio + reserva + folga; o teto de
--        respostas e de OTP cresce na mesma razão, nunca abaixo do configurado. O frio do dia
--        continua limitado por agent_devices.daily_limit do vínculo (least na reserva).
--   3. Desligado (coldStepsEnabled false), nada muda além de ler os números da config.
--
-- Não toca provedor, WhatsApp, fila, financeiro nem segredo. A reputação do chip
-- (eva.disparo_seguro) não muda: só é lida para não subir patamar no dia da pausa.
-- dono: Diretoria (Ederson); liga a rampa por chip em config.perChip.coldStepsEnabled da flag
-- eva.daily_dispatch_ramp (override da empresa) e desliga voltando para false.

begin;

-- ── Config: só acrescenta as chaves que faltam (o que já existe vence) ───────────────────
update private.eva_feature_flag_defaults
   set config = config || jsonb_build_object('perChip',
         jsonb_build_object(
           'dispatches', 140, 'replies', 40, 'otps', 20,
           'hotReservePct', 30, 'bufferPct', 10,
           'coldStepsEnabled', false,
           'coldSteps', jsonb_build_array(50, 75, 100, 150, 200))
         || coalesce(case when jsonb_typeof(config->'perChip') = 'object' then config->'perChip' end,
                     '{}'::jsonb))
 where flag_key = 'eva.daily_dispatch_ramp';

-- perChip efetivo da empresa: default || override (merge raso dentro de perChip).
create or replace function private.eva_daily_dispatch_ramp_chip_config(p_empresa_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce((select d.config->'perChip' from private.eva_feature_flag_defaults d
                    where d.flag_key = 'eva.daily_dispatch_ramp'
                      and jsonb_typeof(d.config->'perChip') = 'object'), '{}'::jsonb)
      || coalesce((select o.config->'perChip' from private.eva_feature_flag_overrides o
                    where o.empresa_id = p_empresa_id and o.flag_key = 'eva.daily_dispatch_ramp'
                      and jsonb_typeof(o.config->'perChip') = 'object'), '{}'::jsonb);
$$;
revoke all on function private.eva_daily_dispatch_ramp_chip_config(uuid)
  from public, anon, authenticated, service_role;

-- Inteiro da config dentro da faixa; qualquer outra coisa cai no fallback.
create or replace function private.eva_daily_dispatch_ramp_config_int(
  p_value jsonb, p_default integer, p_min integer, p_max integer
) returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text;
  v_number numeric;
begin
  if p_value is null or jsonb_typeof(p_value) not in ('number', 'string') then
    return p_default;
  end if;
  v_text := btrim(p_value #>> '{}');
  if v_text !~ '^[0-9]{1,9}(\.0+)?$' then
    return p_default;
  end if;
  v_number := v_text::numeric;
  if v_number < p_min or v_number > p_max then
    return p_default;
  end if;
  return v_number::integer;
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_config_int(jsonb, integer, integer, integer)
  from public, anon, authenticated, service_role;

-- Patamares válidos, em ordem crescente e sem repetição; vazio ou inválido cai no padrão.
create or replace function private.eva_daily_dispatch_ramp_config_steps(p_value jsonb)
returns integer[]
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_item jsonb;
  v_step integer;
  v_steps integer[] := '{}'::integer[];
begin
  if p_value is not null and jsonb_typeof(p_value) = 'array' then
    for v_item in select value from jsonb_array_elements(p_value) loop
      v_step := private.eva_daily_dispatch_ramp_config_int(v_item, null, 1, 100000);
      if v_step is not null then
        v_steps := array_append(v_steps, v_step);
      end if;
    end loop;
  end if;
  if coalesce(array_length(v_steps, 1), 0) = 0 then
    return array[50, 75, 100, 150, 200];
  end if;
  return (select array_agg(distinct step order by step) from unnest(v_steps) as step);
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_config_steps(jsonb)
  from public, anon, authenticated, service_role;

-- Limites do chip no dia. Chamada só de dentro das funções DEFINER da rampa (sem GRANT).
create or replace function private.eva_daily_dispatch_ramp_chip_limits(
  p_device_id uuid, p_empresa_id uuid, p_at timestamptz default now()
) returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_config jsonb := private.eva_daily_dispatch_ramp_chip_config(p_empresa_id);
  v_day date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_dispatches integer;
  v_replies integer;
  v_otps integer;
  v_hot_pct integer;
  v_buffer_pct integer;
  v_cold_pct integer;
  v_hot integer;
  v_buffer integer;
  v_steps integer[];
  v_used_days integer := 0;
  v_step_index integer;
  v_cold integer;
  v_total integer;
begin
  v_dispatches := private.eva_daily_dispatch_ramp_config_int(v_config->'dispatches', 140, 1, 100000);
  v_replies := private.eva_daily_dispatch_ramp_config_int(v_config->'replies', 40, 0, 100000);
  v_otps := private.eva_daily_dispatch_ramp_config_int(v_config->'otps', 20, 0, 100000);
  v_hot_pct := private.eva_daily_dispatch_ramp_config_int(v_config->'hotReservePct', 30, 0, 90);
  v_buffer_pct := private.eva_daily_dispatch_ramp_config_int(v_config->'bufferPct', 10, 0, 90);
  if v_hot_pct + v_buffer_pct >= 100 then
    v_hot_pct := 30;
    v_buffer_pct := 10;
  end if;
  v_hot := ceil(v_dispatches * v_hot_pct / 100.0)::integer;
  v_buffer := ceil(v_dispatches * v_buffer_pct / 100.0)::integer;

  if coalesce(v_config->>'coldStepsEnabled', 'false') <> 'true' then
    return jsonb_build_object('stepsEnabled', false,
      'coldLimit', v_dispatches, 'totalLimit', v_dispatches,
      'replyLimit', v_replies, 'otpLimit', v_otps,
      'hotReserve', v_hot, 'buffer', v_buffer);
  end if;

  v_steps := private.eva_daily_dispatch_ramp_config_steps(v_config->'coldSteps');
  -- Dias anteriores em que o chip enviou disparo e não teve pausa de reputação aplicada.
  select count(*)::integer into v_used_days
    from (
      select usage.day
        from public.device_daily_usage usage
       where usage.device_id = p_device_id
         and usage.day < v_day
         and usage.sent_count > 0
         and not exists (
           select 1 from private.eva_chip_reputation_events event
            where event.device_id = p_device_id
              and event.decision = 'pause'
              and event.enforced
              and event.created_at >= usage.day::timestamp at time zone 'America/Sao_Paulo'
              and event.created_at < (usage.day + 1)::timestamp at time zone 'America/Sao_Paulo')
       order by usage.day desc
       limit array_length(v_steps, 1) - 1
    ) used;
  v_step_index := least(coalesce(v_used_days, 0), array_length(v_steps, 1) - 1) + 1;
  v_cold := v_steps[v_step_index];

  v_cold_pct := 100 - v_hot_pct - v_buffer_pct;
  v_hot := greatest(v_hot, ceil(v_cold * v_hot_pct / v_cold_pct::numeric)::integer);
  v_buffer := greatest(v_buffer, ceil(v_cold * v_buffer_pct / v_cold_pct::numeric)::integer);
  v_total := greatest(v_dispatches, v_cold + v_hot + v_buffer);

  return jsonb_build_object('stepsEnabled', true,
    'coldLimit', v_cold, 'totalLimit', v_total,
    'replyLimit', greatest(v_replies, ceil(v_replies * v_total / v_dispatches::numeric)::integer),
    'otpLimit', greatest(v_otps, ceil(v_otps * v_total / v_dispatches::numeric)::integer),
    'hotReserve', v_hot, 'buffer', v_buffer,
    'step', v_cold, 'stepNumber', v_step_index, 'usedDays', coalesce(v_used_days, 0),
    'steps', to_jsonb(v_steps));
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_chip_limits(uuid, uuid, timestamptz)
  from public, anon, authenticated, service_role;

-- Mesma regra de antes, com os números vindos de eva_daily_dispatch_ramp_chip_limits.
-- SECURITY DEFINER (justificativa): consulta atribuição, flag, config e outbox sob limites privados; EXECUTE fica restrito a service_role.
create or replace function private.eva_daily_dispatch_ramp_chip_allows(
  p_device_id uuid, p_kind text, p_at timestamptz default now()
) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  v_empresa_id uuid;
  v_day date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_limits jsonb;
  v_cold integer := 0;
  v_reply integer := 0;
  v_otp integer := 0;
  v_total integer := 0;
  v_cold_limit integer;
  v_total_limit integer;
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

  v_limits := private.eva_daily_dispatch_ramp_chip_limits(p_device_id, v_empresa_id, p_at);
  v_cold_limit := (v_limits->>'coldLimit')::integer;
  v_total_limit := (v_limits->>'totalLimit')::integer;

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
  v_hot_reserve_left := greatest((v_limits->>'hotReserve')::integer - v_reply, 0);

  if p_kind = 'blast' then
    v_queue := private.eva_daily_dispatch_ramp_hot_queue_counts(v_empresa_id, p_at);
    return v_cold < v_cold_limit
      and v_total + v_hot_reserve_left + (v_limits->>'buffer')::integer < v_total_limit
      and coalesce((v_queue->>'pendingCount')::integer, 0) = 0;
  elsif p_kind = 'reply' then
    return v_reply < (v_limits->>'replyLimit')::integer and v_total < v_total_limit;
  elsif p_kind = 'otp' then
    return v_otp < (v_limits->>'otpLimit')::integer and v_total + v_hot_reserve_left < v_total_limit;
  end if;
  return false;
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_chip_allows(uuid, text, timestamptz)
  from public, anon, authenticated;
grant execute on function private.eva_daily_dispatch_ramp_chip_allows(uuid, text, timestamptz)
  to service_role;

-- Mesmo corpo da 20261031120300; o corte do frio deixa de ser 140 fixo e passa a ser o
-- coldLimit do chip (config ou patamar), sempre com least(daily_limit do vínculo).
-- SECURITY DEFINER (justificativa): reservado por workers de disparo para atomicidade da cota; EXECUTE restrito a service_role.
create or replace function public.eva_reserve_device_send_capacity(p_device_id uuid, p_daily_limit integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
  v_count integer;
  v_limit integer := p_daily_limit;
  v_empresa_id uuid;
  v_ramp jsonb;
  v_ramp_enabled boolean := false;
  v_cold_limit integer;
begin
  if p_daily_limit is null or p_daily_limit < 1 or p_daily_limit > 100000 then
    raise exception 'Invalid daily limit' using errcode = '22023';
  end if;
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last limit 1;

  if v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.daily_dispatch_ramp') then
    v_ramp_enabled := true;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
      'eva.daily_dispatch_ramp_lock' || ':' || p_device_id::text || ':' || v_day::text, 0));
    v_cold_limit := (private.eva_daily_dispatch_ramp_chip_limits(p_device_id, v_empresa_id, now())
      ->>'coldLimit')::integer;
    v_ramp := private.eva_daily_dispatch_ramp_reserve_company(v_empresa_id, now());
    if coalesce((v_ramp->>'allowed')::boolean, false) is not true then
      return jsonb_build_object('reserved', false, 'day', v_day,
        'limit', least(p_daily_limit, v_cold_limit), 'reason', v_ramp->>'reason');
    end if;
    v_limit := least(p_daily_limit, v_cold_limit);
  end if;

  if not private.eva_chip_pool_allows(p_device_id, 'blast') then
    return jsonb_build_object('reserved', false, 'day', v_day, 'limit', v_limit,
      'reason', case when v_empresa_id is not null
        and private.eva_chips_flag(v_empresa_id, 'eva.daily_dispatch_ramp')
        then 'daily_ramp_chip_capacity_exhausted' else 'chip_pool_blast_quota' end);
  end if;
  insert into public.device_daily_usage(device_id, day, sent_count)
  values (p_device_id, v_day, 1)
  on conflict (device_id, day) do update
    set sent_count = public.device_daily_usage.sent_count + 1
    where public.device_daily_usage.sent_count < v_limit
  returning sent_count into v_count;
  if v_count is null then
    if not v_ramp_enabled then
      -- Keep the legacy response shape byte-for-byte compatible while the ramp is off.
      return jsonb_build_object('reserved', false, 'day', v_day, 'limit', v_limit);
    end if;
    return jsonb_build_object('reserved', false, 'day', v_day, 'limit', v_limit,
      'reason', 'daily_ramp_chip_capacity_exhausted');
  end if;
  return jsonb_build_object('reserved', true, 'day', v_day, 'sentCount', v_count, 'limit', v_limit);
end;
$$;
revoke all on function public.eva_reserve_device_send_capacity(uuid, integer) from public, anon, authenticated;
grant execute on function public.eva_reserve_device_send_capacity(uuid, integer) to service_role;

comment on function private.eva_daily_dispatch_ramp_chip_limits(uuid, uuid, timestamptz) is
  'Limites do chip no dia: config.perChip da eva.daily_dispatch_ramp (fallback 140/40/20, 30%/10%) e, com coldStepsEnabled, o patamar frio pelo número de dias anteriores com envio e sem pausa de reputação.';

notify pgrst, 'reload schema';
commit;
