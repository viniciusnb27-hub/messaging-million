-- eva_chip_alerta_dono_20261027: aviso ao dono quando um chip cai ou a taxa de falha/bloqueio sobe.
--
-- Reaproveita o desenho do alerta de saúde dos sistemas (20261024270900): estado por item,
-- aviso ao ficar crítico, repetição só depois do intervalo e aviso de "voltou ao normal".
-- Tudo atrás da flag 'eva.chip_owner_alerts', criada DESLIGADA. Com ela desligada o ciclo só
-- grava o estado e devolve nada para enviar. Quem envia é a Edge eva-system-health-alert
-- (que ainda exige o efeito externo 'whatsapp' liberado e o destino do dono configurado).
--
-- Sinais (só chips de empresa, em etapa ativo/rampa):
--   * chip_down: desconectado ou com o circuito aberto;
--   * chip_failrate: na janela (60 min), ao menos 10 mensagens e 25% ou mais com falha,
--     ou nota de saúde abaixo de 0,5.
-- O texto leva só o nome do chip: nunca telefone, token ou conteúdo de mensagem.
-- Não toca provedor, WhatsApp, fila, financeiro nem segredo.

-- dono: Diretoria (Ederson); liga e desliga pela flag, depois de liberar o efeito externo.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.chip_owner_alerts',
  false,
  jsonb_build_object(
    'status', 'proposal',
    'cooldownMinutes', 60,
    'failRatePct', 25,
    'minMessages', 10,
    'windowMinutes', 60,
    'note', 'Desligado. Ligar exige autorização do dono e o efeito externo whatsapp liberado.'
  )
)
on conflict (flag_key) do nothing;

create table if not exists private.eva_chip_alert_state (
  alert_key text primary key check (alert_key ~ '^[a-z0-9][a-z0-9_.:-]{0,119}$'),
  status text not null check (status in ('critical', 'ok')),
  label text not null,
  first_seen_at timestamptz not null default now(),
  changed_at timestamptz not null default now(),
  last_notified_at timestamptz
);
alter table private.eva_chip_alert_state enable row level security;
revoke all on private.eva_chip_alert_state from public, anon, authenticated, service_role;
drop policy if exists eva_chip_alert_state_no_direct_access on private.eva_chip_alert_state;
create policy eva_chip_alert_state_no_direct_access
  on private.eva_chip_alert_state for all to authenticated, anon
  using (false) with check (false);

-- SECURITY DEFINER (justificativa): lê devices, outbox e tabelas private sem acesso do navegador; só service_role executa.
create or replace function private.eva_chip_alert_signals(p_now timestamptz default now())
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_config jsonb;
  v_window interval;
  v_min integer;
  v_pct numeric;
  v_out jsonb := '[]'::jsonb;
  v_row record;
begin
  select coalesce(d.config, '{}'::jsonb) into v_config
    from private.eva_feature_flag_defaults d where d.flag_key = 'eva.chip_owner_alerts';
  v_config := coalesce(v_config, '{}'::jsonb);
  v_window := make_interval(mins => greatest(5, least(1440, coalesce((v_config->>'windowMinutes')::integer, 60))));
  v_min := greatest(1, coalesce((v_config->>'minMessages')::integer, 10));
  v_pct := greatest(1, least(100, coalesce((v_config->>'failRatePct')::numeric, 25)));

  for v_row in
    select d.id, coalesce(nullif(d.name, ''), 'Chip') as name,
           (d.status is distinct from 'connected'
            or (d.circuit_open_until is not null and d.circuit_open_until > p_now)) as down,
           coalesce(d.health_score, 1) as health,
           coalesce(o.total, 0) as total, coalesce(o.failed, 0) as failed
      from public.devices d
      join public.device_empresa_assignments a on a.device_id = d.id and a.released_at is null
      left join private.eva_chip_pool_members m on m.device_id = d.id
      left join lateral (
        select count(*)::integer as total,
               count(*) filter (where x.status = 'failed')::integer as failed
          from public.message_delivery_outbox x
         where x.device_id = d.id and x.created_at >= p_now - v_window
           and x.status in ('sent', 'delivery_unknown', 'failed')
      ) o on true
     where coalesce(m.stage, 'ativo') in ('ativo', 'rampa')
  loop
    if v_row.down then
      v_out := v_out || jsonb_build_object('key', 'chip_down:' || v_row.id,
        'label', 'Chip "' || v_row.name || '" caiu (desconectado ou pausado)');
    elsif (v_row.total >= v_min and v_row.failed * 100.0 / v_row.total >= v_pct) or v_row.health < 0.5 then
      v_out := v_out || jsonb_build_object('key', 'chip_failrate:' || v_row.id,
        'label', 'Chip "' || v_row.name || '" com muitas falhas de envio (possível bloqueio)');
    end if;
  end loop;
  return v_out;
end;
$$;
revoke all on function private.eva_chip_alert_signals(timestamptz) from public, anon, authenticated;
grant execute on function private.eva_chip_alert_signals(timestamptz) to service_role;

-- SECURITY DEFINER (justificativa): grava o estado em private.eva_chip_alert_state; exige service_role dentro e o EXECUTE é só dele.
create or replace function public.eva_chip_owner_alert_cycle()
returns jsonb
language plpgsql
volatile
security definer
set search_path = pg_catalog, public, private
set statement_timeout = '10s'
as $$
declare
  v_now timestamptz := now();
  v_signals jsonb := private.eva_chip_alert_signals(v_now);
  v_enabled boolean;
  v_config jsonb;
  v_cooldown interval;
  v_notify jsonb := '[]'::jsonb;
  v_item jsonb;
  v_state private.eva_chip_alert_state%rowtype;
  v_keys text[] := '{}';
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_chip_owner_alert_service_role_required' using errcode = '42501';
  end if;

  select coalesce(d.enabled, false), coalesce(d.config, '{}'::jsonb)
    into v_enabled, v_config
    from private.eva_feature_flag_defaults d where d.flag_key = 'eva.chip_owner_alerts';
  v_enabled := coalesce(v_enabled, false);
  v_config := coalesce(v_config, '{}'::jsonb);
  v_cooldown := make_interval(mins => greatest(5, least(1440, coalesce((v_config->>'cooldownMinutes')::integer, 60))));

  for v_item in select * from jsonb_array_elements(v_signals)
  loop
    v_keys := v_keys || (v_item->>'key');
    select * into v_state from private.eva_chip_alert_state where alert_key = v_item->>'key' for update;
    if not found then
      insert into private.eva_chip_alert_state (alert_key, status, label)
      values (v_item->>'key', 'critical', v_item->>'label') returning * into v_state;
    elsif v_state.status <> 'critical' then
      update private.eva_chip_alert_state
         set status = 'critical', label = v_item->>'label', changed_at = v_now, last_notified_at = null
       where alert_key = v_state.alert_key returning * into v_state;
    else
      update private.eva_chip_alert_state set label = v_item->>'label'
       where alert_key = v_state.alert_key returning * into v_state;
    end if;
    if v_enabled and (v_state.last_notified_at is null or v_state.last_notified_at < v_now - v_cooldown) then
      update private.eva_chip_alert_state set last_notified_at = v_now where alert_key = v_state.alert_key;
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'critical',
        'label', v_state.label, 'since', v_state.changed_at);
    end if;
  end loop;

  for v_state in
    update private.eva_chip_alert_state set status = 'ok', changed_at = v_now
     where status = 'critical' and not (alert_key = any(v_keys))
    returning *
  loop
    if v_enabled and v_state.last_notified_at is not null then
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'recovered',
        'label', v_state.label, 'since', v_state.changed_at);
    end if;
  end loop;

  delete from private.eva_chip_alert_state where status = 'ok' and changed_at < v_now - interval '30 days';

  return jsonb_build_object('generatedAt', v_now, 'enabled', v_enabled,
    'channels', jsonb_build_array('whatsapp'), 'critical', v_signals, 'notify', v_notify);
end;
$$;
revoke all on function public.eva_chip_owner_alert_cycle() from public, anon, authenticated;
grant execute on function public.eva_chip_owner_alert_cycle() to service_role;
comment on function public.eva_chip_owner_alert_cycle() is
  'Grava a transição de chips críticos; só devolve avisos com eva.chip_owner_alerts ligada (nasce desligada). Não envia nada.';
