-- eva_chip_pool_reserva_mobimedical_20261025: 30% do limite diário de cada chip da MobiMedical
-- fica para atendimento e OTP; o disparo usa no máximo 70%.
--
-- Decisão do dono (20/10): "reserva de 30% do limite diário de cada chip para atendimento +
-- OTP; o disparo nunca consome a reserva". O grupo de chips (20261023130200) já divide a cota
-- por tipo e a regra é configurável por empresa em private.eva_chip_pool_settings. O padrão
-- global continua o mesmo (OTP 20%, respostas 30%, disparo 50%); só a MobiMedical muda:
--   * OTP: 10% reservados (a reserva não usada passa para respostas às 20h, nunca para
--     disparo; com 20261024050000 o OTP sai mesmo com a reserva esgotada);
--   * respostas: 20% garantidos e tudo o que sobra do dia;
--   * disparo: no máximo 70%.
-- Com o limite padrão de 200 por chip: 20 de OTP, 40 garantidas de resposta, 140 de disparo.
--
-- Só vale com a flag 'eva.chips_pool' ligada para a empresa (continua desligada). Com ela
-- desligada a cota não é aplicada e nada muda.
--
-- private.eva_chip_pool_apply_reserve_20261025(empresa) grava a regra e a trilha em
-- private.eva_chip_pool_audit (só service_role, idempotente). A migration chama para a
-- MobiMedical (8669ed16-61bf-41e1-a95a-35d27ea2972e) quando a empresa existe; num banco sem
-- ela (CI, homologação) não faz nada. Os demais campos já configurados (limite, rampa,
-- horário e kill switch) ficam como estão.
--
-- Para desfazer: o dono muda pela tela do grupo de chips (eva_chip_pool_configure) ou
-- delete from private.eva_chip_pool_settings where empresa_id = <empresa> (volta ao padrão).
-- Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function.

create or replace function private.eva_chip_pool_apply_reserve_20261025(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_previous private.eva_chip_pool_settings;
  v_new private.eva_chip_pool_settings;
begin
  if p_empresa_id is null
     or not exists (select 1 from public.crm_empresas e where e.id = p_empresa_id) then
    return jsonb_build_object('applied', false, 'reason', 'empresa_not_found');
  end if;
  v_previous := private.eva_chip_pool_settings_for(p_empresa_id);
  if v_previous.otp_pct = 10 and v_previous.reply_min_pct = 20 and v_previous.blast_max_pct = 70 then
    return jsonb_build_object('applied', false, 'reason', 'already_applied');
  end if;

  insert into private.eva_chip_pool_settings as s(
    empresa_id, daily_limit, ramp_daily_limit, otp_pct, reply_min_pct, blast_max_pct,
    otp_spill_hour, otp_enabled, reply_enabled, blast_enabled, updated_by, updated_at)
  values (
    p_empresa_id, v_previous.daily_limit, v_previous.ramp_daily_limit, 10, 20, 70,
    v_previous.otp_spill_hour, v_previous.otp_enabled, v_previous.reply_enabled,
    v_previous.blast_enabled, null, now())
  on conflict (empresa_id) do update set
    otp_pct = excluded.otp_pct,
    reply_min_pct = excluded.reply_min_pct,
    blast_max_pct = excluded.blast_max_pct,
    updated_by = null,
    updated_at = now()
  returning * into v_new;

  insert into private.eva_chip_pool_audit(empresa_id, action, previous_value, new_value, reason, actor_user_id)
  values (p_empresa_id, 'settings', to_jsonb(v_previous) - 'updated_by' - 'updated_at',
    to_jsonb(v_new) - 'updated_by' - 'updated_at',
    'Decisão do dono (20/10): 30% do limite diário para atendimento e OTP, disparo até 70%', null);

  return jsonb_build_object('applied', true, 'otpPct', 10, 'replyMinPct', 20, 'blastMaxPct', 70);
end;
$$;
revoke all on function private.eva_chip_pool_apply_reserve_20261025(uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_apply_reserve_20261025(uuid) to service_role;

select private.eva_chip_pool_apply_reserve_20261025('8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid);
