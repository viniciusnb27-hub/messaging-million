-- Teto diário POR CHIP com os chips de venda compartilhados (fecha o TODO(teto-por-chip) de
-- 20261118100000).
--
-- public.device_daily_usage já é um contador por (chip, dia): N agentes no mesmo chip somam no
-- mesmo contador. O limite, porém, vinha do vínculo de quem reserva (b.daily_limit em
-- eva_reserve_authorized_whatsapp_device_dispatch e device.daily_limit nas bolhas extras do
-- blast-processor), então a soma dos agentes ficava limitada pelo MAIOR daily_limit entre eles.
--
-- Com a flag 'eva.chips_venda_compartilhados' LIGADA para a empresa dona do chip:
--   1. o limite do chip passa a ser o MENOR daily_limit entre os vínculos de prospecção ativos do
--      chip na empresa (private.eva_chips_venda_device_daily_limit), qualquer que seja o agente
--      que reserva; o contador continua o mesmo, então a soma dos agentes nunca passa desse teto;
--   2. com a rampa (eva.daily_dispatch_ramp) também ligada, o teto do dia do chip é
--      least(teto comum dos vínculos, coldLimit da rampa por chip de 20261117500000). Como o
--      coldLimit é calculado por chip (config.perChip e patamares), ele vale para todos os agentes.
--
-- Com a flag desligada nada muda: o helper devolve o limite pedido e
-- eva_reserve_device_send_capacity faz exatamente o que faz em 20261117500000.
--
-- dono: Ederson (Diretoria) liga e desliga eva.chips_venda_compartilhados por empresa (flag de
-- 20261118100000; esta migration não cria flag).
-- Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function.

begin;

-- Menor daily_limit entre os vínculos de prospecção ativos do chip, na empresa dona do chip.
-- Flag desligada, chip sem empresa ou chip sem vínculo de prospecção: devolve o limite pedido.
-- Só é chamada de dentro de eva_reserve_device_send_capacity (DEFINER); sem GRANT.
create or replace function private.eva_chips_venda_device_daily_limit(
  p_device_id uuid, p_daily_limit integer
) returns integer
language plpgsql
stable
set search_path = ''
as $$
declare
  v_empresa_id uuid;
  v_min integer;
begin
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa_id is null
    or not private.eva_chips_flag(v_empresa_id, 'eva.chips_venda_compartilhados') then
    return p_daily_limit;
  end if;
  select min(binding.daily_limit) into v_min
    from public.agent_devices binding
    join public.agents agent on agent.id = binding.agent_id
   where binding.device_id = p_device_id
     and binding.lifecycle = 'active'
     and binding.daily_limit >= 1
     and agent.status = 'active'
     and agent.type = 'prospecting'
     and agent.empresa_id = v_empresa_id;
  return least(p_daily_limit, coalesce(v_min, p_daily_limit));
end;
$$;
revoke all on function private.eva_chips_venda_device_daily_limit(uuid, integer)
  from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261117500000; muda só o limite inicial (teto comum do chip com a flag
-- ligada), e a rampa corta a partir dele: least(teto do chip, coldLimit).
-- Flag desligada: v_limit = p_daily_limit, idêntico ao anterior.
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
  v_limit := private.eva_chips_venda_device_daily_limit(p_device_id, p_daily_limit);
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
        'limit', least(v_limit, v_cold_limit), 'reason', v_ramp->>'reason');
    end if;
    v_limit := least(v_limit, v_cold_limit);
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

comment on function private.eva_chips_venda_device_daily_limit(uuid, integer) is
  'Teto diário comum do chip com eva.chips_venda_compartilhados: menor daily_limit entre os vínculos de prospecção ativos do chip; flag desligada devolve o limite pedido.';

notify pgrst, 'reload schema';
commit;
