-- CPF is an identifier, never a credential. Match it to the authenticated
-- PIN device / verified OTP challenge atomically before opening portal access.
-- No identity backfill, provider call, grant or change to C-Level access.
begin;

do $migration$
declare
  target regprocedure := 'private.eva_patient_auth_command_pre_verified_identity(text,jsonb)'::regprocedure;
  before_row pg_catalog.pg_proc%rowtype;
  after_row pg_catalog.pg_proc%rowtype;
  definition text;
  old_pin text := 'if v_device.pin_hash is distinct from p_payload->>''pin_hash'' then';
  new_pin text := 'if v_device.pin_hash is distinct from p_payload->>''pin_hash''
      or not coalesce(private.eva_clinic_valid_cpf(p_payload->>''cpf_digits''),false)
      or not exists(select 1 from public.eva_identity_profiles identity
        where identity.user_id=v_user and identity.cpf_digits=p_payload->>''cpf_digits'' for share) then';
  old_otp text := 'v_session:=(p_payload->>''native_session_id'')::uuid;';
  new_otp text := 'if not coalesce(private.eva_clinic_valid_cpf(p_payload->>''cpf_digits''),false)
      or not exists(select 1 from public.eva_identity_profiles identity
        where identity.user_id=v_challenge.user_id and identity.cpf_digits=p_payload->>''cpf_digits'' for share)
      then return ''{}''::jsonb; end if;
    v_session:=(p_payload->>''native_session_id'')::uuid;';
begin
  select * into strict before_row from pg_catalog.pg_proc where oid=target;
  definition := pg_catalog.pg_get_functiondef(target);
  if (length(definition)-length(replace(definition,old_pin,'')))/length(old_pin) <> 1
    or (length(definition)-length(replace(definition,old_otp,'')))/length(old_otp) <> 1 then
    raise exception 'patient_cpf_login_definition_mismatch';
  end if;
  execute replace(replace(definition,old_pin,new_pin),old_otp,new_otp);
  select * into strict after_row from pg_catalog.pg_proc where oid=target;
  if after_row.oid is distinct from before_row.oid
    or after_row.proowner is distinct from before_row.proowner
    or after_row.proacl is distinct from before_row.proacl
    or after_row.prosecdef is distinct from before_row.prosecdef
    or after_row.proconfig is distinct from before_row.proconfig then
    raise exception 'patient_cpf_login_security_changed';
  end if;
end;
$migration$;

notify pgrst, 'reload schema';
commit;
