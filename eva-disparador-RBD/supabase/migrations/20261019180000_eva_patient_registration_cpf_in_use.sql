-- Patient self-registration with a CPF that already has an EVA identity
-- (2026-10-17, a C-Level staff member trying to register as a patient).
--
-- registration_reserve accepts any valid CPF, the OTP is sent and verified,
-- and only then eva_patient_self_registration_bind_account refuses because the
-- CPF is already on another eva_identity_profiles row. That refusal raised
-- patient_registration_binding_failed: the whole completion rolled back, the
-- BFF signed the new session out, and the person only saw a generic error, on
-- every retry.
--
-- This wrapper keeps every gate of registration_complete (exact reservation,
-- verification lease, Auth session of the confirmed phone, challenge and CPF
-- hashes). Only when that completion fails on binding and the CPF is already
-- registered does it return {completed:false, reason:'CPF_IN_USE'}; the failed
-- attempt is still fully rolled back (savepoint), so nothing is bound and the
-- verification lease stays as before for the BFF to release. The person has
-- just verified the phone, so the answer is not a CPF lookup for anonymous
-- callers, and reservations stay rate-limited per CPF and phone. Any other
-- binding failure keeps raising as before. A staff member who also wants a
-- patient account keeps using the separate patient principal flow.
begin;

alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_cpf_in_use;
revoke all on function private.eva_patient_auth_command_pre_cpf_in_use(text,jsonb) from public,anon,authenticated,service_role;

create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_cpf text;
begin
  if p_action is distinct from 'registration_complete' then
    return private.eva_patient_auth_command_pre_cpf_in_use(p_action,p_payload);
  end if;
  begin
    return private.eva_patient_auth_command_pre_cpf_in_use(p_action,p_payload);
  exception when raise_exception then
    if sqlerrm is distinct from 'patient_registration_binding_failed' then raise; end if;
    v_cpf:=regexp_replace(coalesce(p_payload->>'cpf_digits',''),'[^0-9]','','g');
    if v_cpf !~ '^[0-9]{11}$'
      or not exists(select 1 from public.eva_identity_profiles where cpf_digits=v_cpf) then
      raise;
    end if;
    return jsonb_build_object('completed',false,'reason','CPF_IN_USE');
  end;
end; $$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;

notify pgrst, 'reload schema';
commit;
