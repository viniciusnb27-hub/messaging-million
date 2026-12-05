-- eva_chip_router_otp_conversa_20261025: o OTP do portal sai pelo chip que já conversa com o
-- paciente; sem conversa (ou com o chip dela fora), segue a regra de hoje.
--
-- Plano "pool de chips" (Parte A, item 6): "OTP sai pelo chip que já fala com o cliente; se
-- não houver, sorteia do pool. O chip dedicado atual vira só reserva." Hoje, com a flag
-- 'eva.chips_roteador' ligada, private.eva_chip_router_otp_device (20261024050000) começa
-- pelo chip configurado (patientRegistrationDeviceId) e o paciente recebe o código de um
-- número com que nunca falou.
--
-- Com a flag 'eva.chips_roteador' LIGADA para a empresa (continua DESLIGADA):
--   1. public.eva_patient_auth_command (o comando do portal nativo, só service_role) guarda o
--      telefone do pedido 'hook_claim' (o envio do código pelo gancho de SMS do Auth) numa
--      configuração local da transação (eva.chip_router_otp_phone). Qualquer outro pedido
--      limpa essa configuração. O comando em si não muda.
--   2. private.eva_chip_router_otp_device, nessa mesma transação, procura a conversa mais
--      recente do cliente na empresa (mesma chave de cliente da conversa por cliente:
--      telefone 55 + DDD + 9) e usa o chip dela se for uazapi, da empresa, conectado, sem
--      circuito aberto, em rampa ou ativo e com cota de OTP. Senão segue exatamente a ordem
--      de 20261024050000: cota de OTP com o configurado primeiro, chip saudável ignorando a
--      cota, e por fim o configurado.
--   A rota (eva_patient_self_registration_active_route) e a conferência
--   (eva_chip_router_otp_route_pinned) chamam a mesma função na mesma transação, então
--   escolhem o mesmo chip. A verificação depois da entrega já aceita qualquer chip do mesmo
--   grupo (20261024050000, pre_separate_principal).
--
-- Com a flag desligada nada muda: a função devolve o chip configurado, como antes.
-- Não toca provedor, segredo, dados nem Edge Function.

create or replace function private.eva_chip_router_otp_device(p_empresa_id uuid, p_configured uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_device uuid;
  v_key text;
begin
  if p_empresa_id is null or not private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador') then
    return p_configured;
  end if;
  -- (0) Chip da conversa do paciente, quando o pedido trouxe o telefone.
  v_key := private.eva_customer_conversation_key(
    nullif(current_setting('eva.chip_router_otp_phone', true), ''));
  if v_key is not null then
    select c.device_id into v_device
      from public.conversations c
      join public.devices d on d.id = c.device_id and d.provider = 'uazapi'
     where c.empresa_id = p_empresa_id
       and private.eva_customer_conversation_key(c.contact_number) = v_key
       and c.archived_at is null
       and c.merged_into_conversation_id is null
     order by c.last_message_at desc nulls last, c.id
     limit 1;
    if v_device is not null and private.eva_chip_router_device_ok(p_empresa_id, v_device, 'otp') then
      return v_device;
    end if;
    v_device := null;
  end if;
  -- (a) Dentro da cota de OTP do grupo; o chip configurado primeiro.
  select candidate into v_device
    from private.eva_chip_router_candidates(p_empresa_id, 'otp', p_configured, null, 'uazapi') candidate
   limit 1;
  if v_device is not null then
    return v_device;
  end if;
  -- (b) Cota de OTP esgotada em todos: o código sai mesmo assim por um chip saudável.
  select d.id into v_device
    from public.devices d
    join public.device_empresa_assignments a
      on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
   where d.provider = 'uazapi'
     and d.status = 'connected'
     and (d.circuit_open_until is null or d.circuit_open_until <= now())
     and private.eva_chip_pool_effective_stage(d.id, p_empresa_id) in ('rampa', 'ativo')
   order by (d.id = p_configured) desc nulls last,
            coalesce(d.failure_streak, 0),
            (private.eva_chip_pool_effective_stage(d.id, p_empresa_id) = 'ativo') desc,
            d.health_score desc nulls last,
            d.id
   limit 1;
  -- (c) Nenhum chip saudável: o configurado, exatamente como com a flag desligada.
  return coalesce(v_device, p_configured);
end;
$$;
revoke all on function private.eva_chip_router_otp_device(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_otp_device(uuid, uuid) to service_role;

create or replace function public.eva_patient_auth_command(p_action text, p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform set_config('eva.chip_router_otp_phone',
    case when p_action = 'hook_claim'
      then coalesce(regexp_replace(p_payload->>'phone', '[^0-9]', '', 'g'), '') else '' end,
    true);
  return private.eva_patient_auth_command(p_action, p_payload);
end;
$$;
revoke all on function public.eva_patient_auth_command(text, jsonb) from public, anon, authenticated;
grant execute on function public.eva_patient_auth_command(text, jsonb) to service_role;
