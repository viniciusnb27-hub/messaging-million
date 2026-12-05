-- Pré-cadastro do site e cadastro do portal: o primeiro código "incorreto" quando o CPF ou o
-- celular já tem conta (dono, 30/10).
--
-- Causa (produção, 2026-10-30 19:25:58 UTC): o cadastro achou a conta existente e mandou um
-- código de LOGIN pelo mesmo caminho do cadastro (outbox
-- 'patient-native-registration:'||<desafio>||':'||<envio>). O envio passou dos 2,5 s do hook e
-- ficou delivery_unknown; o hook respondeu 200 (20261029470000) e o Auth guardou o código, mas o
-- desafio ficou FAILED. A correção de 27/10 só rearma o desafio FAILED quando o envio é
-- 'patient-native-auth:'||<desafio> (o "Entrar com código"), então o código que chegou foi
-- recusado antes mesmo de ir ao Auth; só o reenvio, confirmado, funcionava.
--
-- Esta camada aplica a mesma regra ao código de login disparado pelo cadastro: só
-- verify_reserve, só o desafio WhatsApp deste navegador, ainda válido, com menos de 5
-- tentativas e sem reserva viva, e só quando o ÚLTIMO envio desse desafio tem a chave do
-- cadastro e ficou delivery_unknown (um envio mais novo, confirmado ou recusado, decide). A
-- reserva e a conferência seguem as mesmas da camada de baixo; se ela recusar, o desafio volta
-- a FAILED. O Auth continua sendo o único que confere o código; nada aqui valida OTP nem cria
-- sessão.
--
-- SECURITY DEFINER (justificativa): substitui o comando do BFF do paciente, que já é SECURITY
-- DEFINER e lê/grava as tabelas private do login (desafios, recibos do hook) e
-- public.message_delivery_outbox; search_path vazio, só service_role tem EXECUTE e a primeira
-- linha recusa qualquer JWT que não seja service_role.
begin;

alter function private.eva_patient_auth_command(text,jsonb)
  rename to eva_patient_auth_command_pre_registration_login_ambiguous;
revoke all on function private.eva_patient_auth_command_pre_registration_login_ambiguous(text,jsonb)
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
           from (
             select o.source, o.idempotency_key, o.status
               from private.eva_patient_auth_hook_receipts h
               join public.message_delivery_outbox o on o.id=h.outbox_id
              where h.challenge_hash=n.token_hash
              order by h.created_at desc
              limit 1
           ) last_send
          where last_send.source='clinic_first_access_otp'
            and last_send.idempotency_key like 'patient-native-registration:'||n.token_hash||':%'
            and last_send.status='delivery_unknown'
       )
    returning true into v_armed;

    if coalesce(v_armed,false) then
      -- Same bounded reservation/lease as a delivered code. If the remaining
      -- guards refuse the attempt, the challenge goes back to FAILED.
      v_result:=private.eva_patient_auth_command_pre_registration_login_ambiguous(p_action,p_payload);
      if coalesce(v_result->>'lease','')='' then
        update private.eva_patient_auth_challenges
           set status='FAILED'
         where token_hash=v_hash and status='SENT' and verify_lease is null;
      end if;
      return v_result;
    end if;
  end if;

  return private.eva_patient_auth_command_pre_registration_login_ambiguous(p_action,p_payload);
end;
$$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;
-- public.eva_patient_auth_command keeps calling private.eva_patient_auth_command
-- by name, now this function.

notify pgrst,'reload schema';
commit;
