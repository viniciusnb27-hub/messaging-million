-- Corrige: o telefone cadastrado do paciente mora em public.eva_identity_profiles.phone.
-- O Auth (auth.users.phone) fica vazio nas contas criadas pelo portal/chat; o chat o usava
-- como "numero seguro" e como destino do codigo, entao: (1) o proprio numero cadastrado era
-- tratado como outro numero (pedia PIN/codigo) e (2) o codigo nunca era emitido (destino vazio).
-- Fonte unica agora: o perfil, com auth.users.phone so como reserva.
-- SECURITY DEFINER (justificativa): lê o telefone em public.eva_identity_profiles e auth.users, fora do alcance de quem chama; só funções do chat a usam; search_path vazio, sem EXECUTE para anon/authenticated.
create or replace function private.eva_whatsapp_chat_user_phone(p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select nullif(regexp_replace(coalesce(i.phone, ''), '[^0-9]', '', 'g'), '')
       from public.eva_identity_profiles i where i.user_id = p_user_id and i.status = 'active' limit 1),
    (select nullif(regexp_replace(coalesce(u.phone, ''), '[^0-9]', '', 'g'), '')
       from auth.users u where u.id = p_user_id));
$$;
revoke all on function private.eva_whatsapp_chat_user_phone(uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê tabelas private do chat e o perfil do paciente; só as RPCs service_role do chat a chamam; search_path vazio, sem EXECUTE para anon/authenticated.
create or replace function private.eva_whatsapp_chat_session_json(s private.eva_whatsapp_chat_sessions)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_holder boolean := false; v_pin boolean := false; v_registered boolean := false;
begin
  if s.user_id is not null then
    v_holder := private.eva_whatsapp_chat_phone(private.eva_whatsapp_chat_user_phone(s.user_id)) = s.contact_phone;
    v_pin := exists(select 1 from private.eva_patient_auth_accounts a where a.user_id = s.user_id and a.pin_hash is not null);
    v_registered := exists(select 1 from public.eva_identity_profiles i where i.user_id = s.user_id and i.status = 'active');
  end if;
  return jsonb_build_object(
    'id', s.id, 'flow', s.flow, 'step', s.step, 'returnStep', s.return_step, 'status', s.status,
    'invalidCount', s.invalid_count, 'fullName', s.full_name,
    'hasBirthDate', s.birth_date is not null, 'hasCpf', s.cpf_digits is not null,
    'dependents', coalesce((select jsonb_agg(jsonb_build_object('name', d->>'name')) from jsonb_array_elements(s.dependents) d), '[]'::jsonb),
    'draftDependentName', s.draft_dependent->>'name',
    'consentAccepted', s.consent_at is not null, 'pinPending', s.pin_pending_hash is not null,
    'registered', v_registered, 'holderPhone', coalesce(v_holder, false), 'pinConfigured', v_pin,
    'authorized', v_registered and (coalesce(v_holder, false) or coalesce(s.pin_verified_until > now(), false)),
    'pinLocked', s.pin_failures >= 5 or exists(select 1 from private.eva_patient_auth_accounts a
      where a.user_id = s.user_id and a.failed_pin_attempts >= 5), 'otpVerified', coalesce(s.otp_verified_at > now() - interval '10 minutes', false),
    'planCode', s.plan_code, 'checkoutStatus', s.checkout_status, 'paid', s.paid_at is not null);
end $$;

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
  v_destination := private.eva_whatsapp_chat_user_phone(s.user_id);
  v_holder := private.eva_whatsapp_chat_phone(v_destination) = s.contact_phone;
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

-- SECURITY DEFINER (justificativa): altera o PIN da conta private; só service_role executa e a primeira linha exige service_role; search_path vazio, sem EXECUTE para anon/authenticated.
create or replace function public.eva_whatsapp_chat_pin_reset(p_conversation_id uuid, p_pin_secret text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; a private.eva_patient_auth_accounts; v_holder boolean;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  v_holder := private.eva_whatsapp_chat_phone(private.eva_whatsapp_chat_user_phone(s.user_id)) = s.contact_phone;
  if s.id is null or s.user_id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id)
    or (not coalesce(v_holder, false)
        and (s.otp_verified_at is null or s.otp_verified_at <= now() - interval '10 minutes'))
    or coalesce(p_pin_secret, '') !~ '^[0-9a-f]{64}$' or s.pin_pending_hash is null
    or extensions.crypt(p_pin_secret, s.pin_pending_hash) <> s.pin_pending_hash then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  update private.eva_patient_auth_accounts set pin_hash = extensions.crypt(p_pin_secret, extensions.gen_salt('bf', 10)),
      pin_set_at = clock_timestamp(), pin_version = pin_version + 1, failed_pin_attempts = 0
   where user_id = s.user_id returning * into a;
  if a.user_id is null then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  update private.eva_patient_auth_devices set revoked_at = now(), ciphertext = null, pin_hash = null,
      unlocked_until = now(), version = version + 1
   where user_id = s.user_id and revoked_at is null;
  perform private.eva_patient_auth_record(s.user_id, a.empresa_id, 'account_pin_reset', s.user_id, a.pin_version);
  perform private.eva_patient_auth_queue_notice(s.user_id, a.empresa_id, 'PIN_RESET');
  update private.eva_whatsapp_chat_sessions set pin_pending_hash = null, otp_verified_at = null, pin_failures = 0,
      pin_verified_until = now() + interval '15 minutes', updated_at = now()
   where id = s.id returning * into s;
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.pin.reset');
  return jsonb_build_object('outcome', 'OK');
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
  v_phone := private.eva_whatsapp_chat_user_phone(s.user_id);
  if v_phone is null then return jsonb_build_object('outcome', 'NOT_ELIGIBLE'); end if;
  return jsonb_build_object('outcome', 'READY', 'userId', s.user_id, 'phone', '+' || v_phone,
    'credentialVersion', greatest(a.native_credential_version, 1), 'needsCredential', a.native_credential_version = 0);
end $$;
revoke all on function private.eva_whatsapp_chat_session_json(private.eva_whatsapp_chat_sessions) from public, anon, authenticated, service_role;
revoke all on function public.eva_whatsapp_chat_otp_issue(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_otp_issue(uuid) to service_role;
revoke all on function public.eva_whatsapp_chat_pin_reset(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_pin_reset(uuid, text) to service_role;
revoke all on function public.eva_whatsapp_chat_native_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_native_context(uuid) to service_role;
