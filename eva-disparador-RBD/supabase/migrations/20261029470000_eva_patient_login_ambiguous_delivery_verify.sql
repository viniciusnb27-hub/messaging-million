-- Portal do paciente: o primeiro código do WhatsApp sempre "incorreto".
--
-- Causa (produção, 2026-10-27 17:49 e 18:49 UTC): o envio do código ao número
-- novo levou mais que os 2,5 s do Send SMS hook; o hook respondeu 503
-- (delivery_unconfirmed) e o Supabase Auth, que só grava o OTP quando o hook
-- responde 200, descartou o código. A mensagem chegou mesmo assim, e o código
-- digitado voltava otp_expired; só o reenvio (mais rápido) funcionava.
--
-- A Edge eva-patient-auth-send-sms passa a responder 200 quando o envio é
-- ambíguo (tempo esgotado, sem confirmação): o Auth guarda o código, o outbox
-- fica delivery_unknown e o desafio FAILED, como antes. O cadastro já aceita
-- conferir esse desafio ambíguo (20261008170533). Esta migration faz o mesmo
-- para o código de login ("Entrar com código"): só o desafio WhatsApp deste
-- navegador, ainda válido, cujo envio tem recibo delivery_unknown, volta a
-- aceitar uma tentativa. O Auth continua sendo o único que confere o código;
-- nada aqui valida OTP nem cria sessão.
--
-- SECURITY DEFINER (justificativa): substitui o comando do BFF do paciente, que já
-- é SECURITY DEFINER e lê/grava as tabelas private do login (desafios, recibos do
-- hook) e public.message_delivery_outbox; search_path vazio, só service_role tem
-- EXECUTE e a primeira linha recusa qualquer JWT que não seja service_role.
begin;

alter function private.eva_patient_auth_command(text,jsonb)
  rename to eva_patient_auth_command_pre_login_ambiguous;
revoke all on function private.eva_patient_auth_command_pre_login_ambiguous(text,jsonb)
  from public,anon,authenticated,service_role;

create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_hash text:=p_payload->>'token_hash';
  v_browser text:=p_payload->>'browser_hash';
  v_armed boolean:=false;
  v_result jsonb;
begin
  if coalesce(auth.jwt()->>'role','') is distinct from 'service_role' then
    raise exception 'patient_auth_denied' using errcode='42501';
  end if;

  if p_action='verify_reserve'
    and coalesce(v_hash,'') ~ '^[0-9a-f]{64}$'
    and coalesce(v_browser,'') ~ '^[0-9a-f]{64}$' then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    update private.eva_patient_auth_challenges n
       set status='SENT'
     where n.token_hash=v_hash
       and n.delivery_channel='WHATSAPP'
       and n.status='FAILED'
       and n.user_id is not null
       and n.attempts<5
       and n.verify_lease is null
       and (n.verify_lease_until is null or n.verify_lease_until<=now())
       and n.expires_at>now()
       and n.browser_hash=v_browser
       and exists(
         select 1
           from private.eva_patient_auth_hook_receipts h
           join public.message_delivery_outbox o on o.id=h.outbox_id
          where h.challenge_hash=n.token_hash
            and o.source='clinic_first_access_otp'
            and o.idempotency_key='patient-native-auth:'||n.token_hash
            and o.status='delivery_unknown'
       )
    returning true into v_armed;

    if coalesce(v_armed,false) then
      -- Same bounded reservation/lease as a delivered code. If the remaining
      -- guards refuse the attempt, the challenge goes back to FAILED.
      v_result:=private.eva_patient_auth_command_pre_login_ambiguous(p_action,p_payload);
      if coalesce(v_result->>'lease','')='' then
        update private.eva_patient_auth_challenges
           set status='FAILED'
         where token_hash=v_hash and status='SENT' and verify_lease is null;
      end if;
      return v_result;
    end if;
  end if;

  return private.eva_patient_auth_command_pre_login_ambiguous(p_action,p_payload);
end;
$$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;
-- public.eva_patient_auth_command keeps calling private.eva_patient_auth_command
-- by name, now this function.

notify pgrst,'reload schema';
commit;
