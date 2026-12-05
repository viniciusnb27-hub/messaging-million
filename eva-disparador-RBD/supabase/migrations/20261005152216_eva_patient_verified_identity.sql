begin;

-- A profile's contact number is not proof of phone ownership. Count native
-- confirmed identities before eligibility, and never infer or transfer a CPF.
create function private.eva_patient_auth_resolve_identifier(p_identifier text)
returns uuid language sql stable security invoker set search_path='' as $$
  with candidates as (
    select i.user_id from public.eva_identity_profiles i
      where p_identifier ~ '^[0-9]{10,15}$' and i.cpf_digits=p_identifier
    union
    select u.id from auth.users u
      where p_identifier ~ '^[0-9]{10,15}$' and u.phone_confirmed_at is not null
        and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') in (
          p_identifier,
          case when p_identifier ~ '^[0-9]{10,11}$' then '55'||p_identifier else p_identifier end
        )
  )
  select case when count(*)=1 then min(user_id::text)::uuid else null end from candidates;
$$;
revoke all on function private.eva_patient_auth_resolve_identifier(text) from public,anon,authenticated,service_role;

-- Preserve all reviewed native authority transitions and registration wrapper
-- delegation. Only request resolution and its bounded failure receipt change.
alter function private.eva_patient_auth_command_pre_registration(text,jsonb)
  rename to eva_patient_auth_command_pre_verified_identity;
revoke all on function private.eva_patient_auth_command_pre_verified_identity(text,jsonb) from public,anon,authenticated,service_role;

create function private.eva_patient_auth_command_pre_registration(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_hash text:=p_payload->>'token_hash';
  v_identifier text:=regexp_replace(coalesce(p_payload->>'identifier',''),'[^0-9]','','g');
  v_user uuid; v_phone text; v_route record;
  v_challenge private.eva_patient_auth_challenges%rowtype;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'patient_auth_denied' using errcode='42501'; end if;
  if p_action not in ('request','request_fail') then
    return private.eva_patient_auth_command_pre_verified_identity(p_action,p_payload);
  end if;
  if not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then return '{}'::jsonb; end if;
  if coalesce(v_hash,'') !~ '^[0-9a-f]{64}$'
    or coalesce(p_payload->>'browser_hash','') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
  if p_action='request_fail' then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    select c.* into v_challenge from private.eva_patient_auth_challenges c
      where c.token_hash=v_hash and c.browser_hash=p_payload->>'browser_hash'
        and c.user_id is not null and c.status='REQUESTED' and c.expires_at>now() for update;
    if not found then return '{}'::jsonb; end if;
    update private.eva_patient_auth_challenges set status='FAILED' where token_hash=v_hash;
    perform private.eva_patient_auth_record(v_challenge.user_id,v_challenge.empresa_id,'otp_request_unconfirmed',substring(v_hash from 1 for 32)::uuid,1);
    return '{}'::jsonb;
  end if;
  if v_identifier !~ '^[0-9]{10,15}$'
    or coalesce(p_payload->>'identifier_hash','') !~ '^[0-9a-f]{64}$'
    or coalesce(p_payload->>'ip_hash','') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
  v_user:=private.eva_patient_auth_resolve_identifier(v_identifier);
  if v_user is not null and not private.eva_patient_auth_eligible(v_user) then v_user:=null; end if;
  if (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour'
    and (c.identifier_hash=p_payload->>'identifier_hash' or (v_user is not null and c.user_id=v_user)))>=3
    or (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour' and c.browser_hash=p_payload->>'browser_hash')>=5
    or (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour' and c.ip_hash=p_payload->>'ip_hash')>=20
    or exists(select 1 from private.eva_patient_auth_challenges c where c.user_id=v_user and c.created_at>now()-interval '60 seconds') then return '{}'::jsonb; end if;
  select r.* into v_route from private.eva_patient_self_registration_active_route() r
    join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
    where cfg.metadata->>'patientRegistrationDeviceId'=r.device_id::text
      and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
  if v_route.device_id is null then return '{}'::jsonb; end if;
  if v_user is not null and not private.eva_patient_auth_scoped(v_user,v_route.empresa_id) then v_user:=null; end if;
  insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash)
    values(v_hash,v_user,v_route.empresa_id,p_payload->>'identifier_hash',p_payload->>'browser_hash',p_payload->>'ip_hash');
  if v_user is null then return '{}'::jsonb; end if;
  select '+'||regexp_replace(u.phone,'[^0-9]','','g') into v_phone from auth.users u where u.id=v_user;
  return jsonb_build_object('phone',v_phone);
end;
$$;
revoke all on function private.eva_patient_auth_command_pre_registration(text,jsonb) from public,anon,authenticated,service_role;

commit;
