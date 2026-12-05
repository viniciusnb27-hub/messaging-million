-- Limited onboarding is a separate, temporary capability. It must not enter
-- the legacy FIRST_CONSULTATION_PENDING OTP/account-provisioning pipeline.
begin;

alter table private.eva_patient_whatsapp_clinic_guest_handoffs
  drop constraint if exists eva_patient_whatsapp_clinic_guest_handoffs_guest_state_check,
  add constraint eva_patient_whatsapp_clinic_guest_handoffs_guest_state_check
    check (guest_state in ('FIRST_CONSULTATION_PENDING','INITIAL_ACCESS_ONLY','REVOKED','EXPIRED'));

alter table private.eva_patient_whatsapp_clinic_guest_handoffs
  add column if not exists initial_full_name text,
  add column if not exists initial_pin_hash text,
  add column if not exists initial_pin_failed_attempts integer not null default 0,
  add column if not exists initial_unlocked_until timestamptz,
  add column if not exists initial_pin_created_at timestamptz,
  add constraint eva_patient_whatsapp_clinic_guest_handoffs_initial_pin_hash_check
    check (initial_pin_hash is null or initial_pin_hash ~ '^[0-9a-f]{64}$'),
  add constraint eva_patient_whatsapp_clinic_guest_handoffs_initial_pin_failures_check
    check (initial_pin_failed_attempts between 0 and 5),
  add constraint eva_patient_whatsapp_clinic_guest_handoffs_initial_pin_pair_check
    check ((initial_pin_hash is null) = (initial_pin_created_at is null));

insert into public.eva_command_catalog (
  command_type,domain,record_type,mutation_mode,required_capability,
  risk_class,requires_human_approval,external_effect
) values (
  'clinic.patient.limited-first-access.mutate','CLINIC','PATIENT_GUEST_HANDOFF','CUSTOM',
  'system.internal','HIGH',false,false
) on conflict (command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=false,external_effect=false,active=true;

create or replace function private.eva_patient_limited_first_access_apply(
  p_action text,p_payload jsonb
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_handoff_id uuid;
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
  v_result jsonb;
  v_name text;
  v_first_name text;
  v_pin_hash text;
  v_old_unlock timestamptz;
  v_event text;
  v_target_state text := 'INITIAL_ACCESS_ONLY';
  v_idempotency text;
  v_command_id uuid;
  v_now timestamptz := now();
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_limited_first_access_denied' using errcode='42501';
  end if;
  if p_action is null or p_action not in ('redeem','session','pin','unlock','logout') then return '{}'::jsonb; end if;

  if p_action='redeem' then
    if coalesce(p_payload->>'challenge_id','') !~* '^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$'
      or coalesce(p_payload->>'cpf_digits','') !~ '^[0-9]{11}$' then return '{}'::jsonb; end if;
    perform pg_advisory_xact_lock(hashtextextended('patient-whatsapp-clinic-handoff:'||(p_payload->>'challenge_id'),0));
    -- Idempotent retry after a lost response: only the same self-asserted CPF
    -- and still-live limited handoff can recover the capability.
    select * into v_handoff
      from private.eva_patient_whatsapp_clinic_guest_handoffs h
      where h.challenge_id=(p_payload->>'challenge_id')::uuid
        and h.guest_state='INITIAL_ACCESS_ONLY' and h.expires_at>v_now;
    if found then
      if v_handoff.cpf_sha256 is distinct from encode(sha256(convert_to(p_payload->>'cpf_digits','UTF8')),'hex')
        or not exists(select 1 from private.eva_patient_first_access_challenges c where c.id=v_handoff.challenge_id
          and c.status='CLINIC_HANDOFF_REDEEMED' and c.expires_at>v_now) then return '{}'::jsonb; end if;
      return jsonb_build_object('accepted',true,'handoffId',v_handoff.id);
    end if;
    v_result := public.eva_patient_whatsapp_clinic_handoff_redeem(
      (p_payload->>'challenge_id')::uuid,p_payload->>'cpf_digits');
    if v_result->>'outcome' is distinct from 'REDEEMED' then return '{}'::jsonb; end if;
    v_handoff_id := (v_result->>'handoffId')::uuid;
    update private.eva_patient_whatsapp_clinic_guest_handoffs
       set guest_state='INITIAL_ACCESS_ONLY',updated_at=v_now
     where id=v_handoff_id and guest_state='FIRST_CONSULTATION_PENDING' and expires_at>v_now
     returning * into v_handoff;
    if not found then raise exception 'patient_limited_first_access_transition_conflict' using errcode='40001'; end if;
    v_event := 'clinic.patient.limited-first-access.redeemed';
    v_idempotency := 'limited-first-access:'||v_handoff.id::text||':redeem';
  else
    if coalesce(p_payload->>'handoff_id','') !~* '^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$' then return '{}'::jsonb; end if;
    v_handoff_id := (p_payload->>'handoff_id')::uuid;
    perform pg_advisory_xact_lock(hashtextextended('patient-limited-first-access:'||v_handoff_id::text,0));
    select * into v_handoff from private.eva_patient_whatsapp_clinic_guest_handoffs
     where id=v_handoff_id and expires_at>v_now
       and (guest_state='INITIAL_ACCESS_ONLY' or (p_action='logout' and guest_state='REVOKED'))
     for update;
    if not found then return '{}'::jsonb; end if;
    if p_action='logout' and v_handoff.guest_state='REVOKED' then
      return jsonb_build_object('accepted',true,'state','onboarding','limited',true,
        'pinConfigured',v_handoff.initial_pin_hash is not null,'unlocked',false,'expiresAt',v_handoff.expires_at);
    end if;
    v_old_unlock := v_handoff.initial_unlocked_until;

    v_first_name := nullif(split_part(btrim(coalesce(v_handoff.initial_full_name,'')),' ',1),'');
    if p_action='session' then
      return jsonb_build_object(
        'accepted',true,'state','onboarding','limited',true,
        'pinConfigured',v_handoff.initial_pin_hash is not null,
        'unlocked',coalesce(v_handoff.initial_unlocked_until>v_now,false),
        'expiresAt',v_handoff.expires_at,
        'firstName',case when v_handoff.initial_unlocked_until>v_now then v_first_name end
      );
    elsif p_action='pin' then
      v_name := btrim(coalesce(p_payload->>'full_name',''));
      v_pin_hash := p_payload->>'pin_hash';
      if length(v_name) not between 3 and 120 or coalesce(v_pin_hash,'') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
      if v_handoff.initial_pin_failed_attempts>=5 then return '{}'::jsonb; end if;
      if v_handoff.initial_pin_hash is not null then
        if v_handoff.initial_pin_hash=v_pin_hash then
          return jsonb_build_object('accepted',true,'state','onboarding','limited',true,'pinConfigured',true,
            'unlocked',v_handoff.initial_unlocked_until>v_now,'expiresAt',v_handoff.expires_at,
            'firstName',case when v_handoff.initial_unlocked_until>v_now then v_first_name end);
        end if;
        return '{}'::jsonb;
      end if;
      update private.eva_patient_whatsapp_clinic_guest_handoffs
         set initial_full_name=v_name,initial_pin_hash=v_pin_hash,initial_pin_created_at=v_now,
             initial_unlocked_until=v_now+interval '15 minutes',updated_at=v_now
       where id=v_handoff.id and initial_pin_hash is null;
      if not found then return '{}'::jsonb; end if;
      v_event := 'clinic.patient.limited-first-access.pin-configured';
      v_idempotency := 'limited-first-access:'||v_handoff.id::text||':pin';
    elsif p_action='unlock' then
      v_pin_hash := p_payload->>'pin_hash';
      if coalesce(v_pin_hash,'') !~ '^[0-9a-f]{64}$' or v_handoff.initial_pin_hash is null
        or v_handoff.initial_pin_failed_attempts>=5 then return '{}'::jsonb; end if;
      if v_handoff.initial_pin_hash<>v_pin_hash then
        update private.eva_patient_whatsapp_clinic_guest_handoffs
          set initial_pin_failed_attempts=least(initial_pin_failed_attempts+1,5),
              initial_unlocked_until=v_now,updated_at=v_now
          where id=v_handoff.id;
        return '{}'::jsonb;
      end if;
      -- A replay while already open is a no-op; the same command is not
      -- duplicated and cannot keep extending the unlock lease.
      if v_handoff.initial_unlocked_until>v_now then
        return jsonb_build_object('accepted',true,'state','onboarding','limited',true,'pinConfigured',true,
          'unlocked',true,'expiresAt',v_handoff.expires_at,'firstName',v_first_name);
      end if;
      update private.eva_patient_whatsapp_clinic_guest_handoffs
         set initial_unlocked_until=v_now+interval '15 minutes',updated_at=v_now where id=v_handoff.id;
      v_event := 'clinic.patient.limited-first-access.unlocked';
      v_idempotency := 'limited-first-access:'||v_handoff.id::text||':unlock:'||coalesce(to_char(v_old_unlock at time zone 'UTC','YYYYMMDDHH24MISSUS'),'never');
    else -- logout
      update private.eva_patient_whatsapp_clinic_guest_handoffs
         set guest_state='REVOKED',revoked_at=v_now,initial_unlocked_until=v_now,updated_at=v_now
       where id=v_handoff.id and guest_state='INITIAL_ACCESS_ONLY';
      v_event := 'clinic.patient.limited-first-access.logged-out';
      v_idempotency := 'limited-first-access:'||v_handoff.id::text||':logout:'||coalesce(to_char(v_old_unlock at time zone 'UTC','YYYYMMDDHH24MISSUS'),'never');
      v_target_state := 'REVOKED';
    end if;
  end if;

  v_command_id := gen_random_uuid();
  insert into public.eva_commands(
    id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,
    payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result
  ) values (
    v_command_id,v_handoff.empresa_id,v_handoff.product_id,
    'clinic.patient.limited-first-access.mutate','clinic.patient_guest_handoff',v_handoff.id,
    v_idempotency,jsonb_build_object('action',p_action,'externalEffects',false),
    'EXECUTED','system.internal','HIGH',false,false,'CLINIC_OPERATION',
    jsonb_build_object('accepted',true,'guestState',v_target_state,'externalEffects',false)
  ) on conflict (empresa_id,command_type,idempotency_key) do nothing;
  select id into v_command_id from public.eva_commands
   where empresa_id=v_handoff.empresa_id and command_type='clinic.patient.limited-first-access.mutate'
     and idempotency_key=v_idempotency;
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id
  ) values (
    v_handoff.empresa_id,v_handoff.product_id,'clinic.patient_guest_handoff',v_handoff.id,
    v_event,'CLINIC_OPERATION',jsonb_build_object('externalEffects',false,'guestState',v_target_state),v_command_id
  ) on conflict do nothing;

  if p_action='redeem' then return jsonb_build_object('accepted',true,'handoffId',v_handoff.id); end if;
  select * into v_handoff from private.eva_patient_whatsapp_clinic_guest_handoffs where id=v_handoff.id;
  v_first_name := nullif(split_part(btrim(coalesce(v_handoff.initial_full_name,'')),' ',1),'');
  return jsonb_build_object(
    'accepted',true,'state','onboarding','limited',true,
    'pinConfigured',v_handoff.initial_pin_hash is not null,
    'unlocked',coalesce(v_handoff.initial_unlocked_until>v_now,false),
    'expiresAt',v_handoff.expires_at,
    'firstName',case when v_handoff.initial_unlocked_until>v_now then v_first_name end
  );
end;
$$;

create or replace function public.eva_patient_limited_first_access_command(p_action text,p_payload jsonb)
returns jsonb language sql security definer
set search_path=pg_catalog,public,private,auth
as $$ select private.eva_patient_limited_first_access_apply(p_action,p_payload); $$;

revoke all on function private.eva_patient_limited_first_access_apply(text,jsonb) from public,anon,authenticated,service_role;
revoke all on function public.eva_patient_limited_first_access_command(text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_limited_first_access_command(text,jsonb) to service_role;

commit;
