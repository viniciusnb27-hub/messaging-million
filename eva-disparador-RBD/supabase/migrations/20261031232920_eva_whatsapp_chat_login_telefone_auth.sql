-- Login do paciente pelo chat (Trem 47, F3, bloco E3 do escopo).
--
-- 1. public.eva_whatsapp_chat_native_context: a sessão nativa entra no Auth com
--    signInWithPassword({ phone }), e o Auth só aceita o telefone que ELE guarda
--    (auth.users.phone). Desde 20261029480100 o contexto devolvia o telefone do perfil
--    (public.eva_identity_profiles.phone) primeiro; quando os dois diferem (perfil com ou
--    sem 55, sem o 9º dígito, ou número digitado na ficha), a entrada falhava (SIGN_IN) e
--    o pagamento pelo chat não abria. Agora: o telefone do Auth (confirmado) primeiro e o
--    do perfil só quando o Auth não tem nenhum.
-- 2. public.eva_whatsapp_chat_otp_issue: o destino do código vinha cru do perfil; um
--    número guardado sem 55 (10 ou 11 dígitos) não passava no formato ^[0-9]{12,15}$ e o
--    paciente via "não consegui continuar". O destino agora é normalizado pela mesma regra
--    do chat (private.eva_whatsapp_chat_phone: 55 + 9º dígito do celular).
--
-- Nada muda para quem já funcionava: mesmo número de Auth e perfil dá o mesmo resultado.
-- O chat continua atrás da flag eva.whatsapp_cadastro_chat (desligada por padrão).
begin;

-- SECURITY DEFINER (justificativa): lê o telefone confirmado em auth.users, fora do alcance de
-- quem chama; só as RPCs service_role do chat a usam; search_path vazio, sem EXECUTE para a API.
create function private.eva_whatsapp_chat_auth_phone(p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select nullif(private.eva_whatsapp_chat_phone(u.phone), '')
    from auth.users u
   where u.id = p_user_id and u.phone_confirmed_at is not null and nullif(u.phone, '') is not null;
$$;
revoke all on function private.eva_whatsapp_chat_auth_phone(uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava o código (hash) na sessão private e lê o telefone cadastrado; só service_role executa e a primeira linha exige service_role; search_path vazio, sem EXECUTE para anon/authenticated.
create or replace function public.eva_whatsapp_chat_otp_issue(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v_code text; v_holder boolean; v_destination text;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or s.user_id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  -- 20261031232920: destino normalizado (55 + 9º dígito), igual ao número da conversa.
  v_destination := nullif(private.eva_whatsapp_chat_phone(private.eva_whatsapp_chat_user_phone(s.user_id)), '');
  v_holder := v_destination = s.contact_phone;
  if coalesce(v_holder, false) then return jsonb_build_object('outcome', 'HOLDER_PHONE'); end if;
  if coalesce(v_destination, '') !~ '^[0-9]{12,15}$' then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  if s.otp_window_started_at is null or s.otp_window_started_at <= now() - interval '1 hour' then
    s.otp_window_started_at := now(); s.otp_issued_count := 0;
  end if;
  if s.otp_issued_count >= 3 then return jsonb_build_object('outcome', 'RATE_LIMITED'); end if;
  v_code := lpad(((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
  update private.eva_whatsapp_chat_sessions set
      otp_sha256 = encode(extensions.digest(s.id::text || ':' || v_code, 'sha256'), 'hex'),
      otp_expires_at = now() + interval '10 minutes', otp_attempts = 0, otp_verified_at = null,
      otp_window_started_at = s.otp_window_started_at, otp_issued_count = s.otp_issued_count + 1, updated_at = now()
   where id = s.id returning * into s;
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.otp.issued');
  return jsonb_build_object('outcome', 'ISSUED', 'code', v_code, 'destination', '+' || v_destination,
    'destinationHint', right(v_destination, 4));
end $$;

-- SECURITY DEFINER (justificativa): lê a conta e o telefone do paciente para a sessão nativa; só service_role executa e a primeira linha exige service_role; search_path vazio, sem EXECUTE para anon/authenticated.
create or replace function public.eva_whatsapp_chat_native_context(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; a private.eva_patient_auth_accounts; v jsonb; v_phone text;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  if s.id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  v := private.eva_whatsapp_chat_session_json(s);
  if (v->>'authorized')::boolean is not true then return jsonb_build_object('outcome', 'NOT_AUTHORIZED'); end if;
  select * into a from private.eva_patient_auth_accounts where user_id = s.user_id;
  if a.user_id is null or not private.eva_patient_auth_eligible(s.user_id) or not private.eva_patient_auth_scoped(s.user_id, a.empresa_id) then
    return jsonb_build_object('outcome', 'NOT_ELIGIBLE');
  end if;
  -- 20261031232920: o telefone do Auth primeiro (é o que signInWithPassword aceita).
  v_phone := coalesce(private.eva_whatsapp_chat_auth_phone(s.user_id),
    nullif(private.eva_whatsapp_chat_phone(private.eva_whatsapp_chat_user_phone(s.user_id)), ''));
  if coalesce(v_phone, '') !~ '^[0-9]{12,15}$' then return jsonb_build_object('outcome', 'NOT_ELIGIBLE'); end if;
  return jsonb_build_object('outcome', 'READY', 'userId', s.user_id, 'phone', '+' || v_phone,
    'credentialVersion', greatest(a.native_credential_version, 1), 'needsCredential', a.native_credential_version = 0);
end $$;

revoke all on function public.eva_whatsapp_chat_otp_issue(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_otp_issue(uuid) to service_role;
revoke all on function public.eva_whatsapp_chat_native_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_native_context(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
