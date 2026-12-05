begin;

-- Native Supabase Auth remains the sole identity/session issuer. These rows
-- contain encrypted native credentials and device proofs, never passwords,
-- plaintext PINs, custom JWTs, or a replacement identity.
create table private.eva_patient_auth_accounts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id),
  enrolled_at timestamptz not null default now(),
  failed_pin_attempts integer not null default 0 check(failed_pin_attempts between 0 and 5)
);
create table private.eva_patient_auth_rollout (
  singleton boolean primary key default true check(singleton),
  enabled_at timestamptz,
  release_sha text check(release_sha is null or release_sha ~ '^[0-9a-f]{40}$'),
  actor_user_id uuid references auth.users(id)
);
insert into private.eva_patient_auth_rollout(singleton) values(true);
alter table private.eva_patient_auth_rollout enable row level security;
revoke all on private.eva_patient_auth_rollout from public,anon,authenticated,service_role;
create table private.eva_patient_auth_devices (
  token_hash text primary key check(token_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null references private.eva_patient_auth_accounts(user_id) on delete cascade,
  native_session_id uuid not null unique,
  proof_hash text not null check(proof_hash ~ '^[0-9a-f]{64}$'),
  ciphertext text,
  pin_hash text check(pin_hash is null or pin_hash ~ '^[0-9a-f]{64}$'),
  failed_pin_attempts integer not null default 0 check(failed_pin_attempts between 0 and 5),
  otp_verified_at timestamptz not null default now(),
  unlocked_until timestamptz not null default now() + interval '15 minutes',
  expires_at timestamptz not null default now() + interval '30 days',
  revoked_at timestamptz,
  version integer not null default 1,
  refresh_lease uuid,
  refresh_lease_until timestamptz,
  created_at timestamptz not null default now()
);
create index on private.eva_patient_auth_devices(user_id);
create table private.eva_patient_auth_challenges (
  token_hash text primary key check(token_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid references auth.users(id) on delete cascade,
  empresa_id uuid references public.crm_empresas(id),
  identifier_hash text not null check(identifier_hash ~ '^[0-9a-f]{64}$'),
  browser_hash text not null check(browser_hash ~ '^[0-9a-f]{64}$'),
  ip_hash text not null check(ip_hash ~ '^[0-9a-f]{64}$'),
  status text not null default 'REQUESTED' check(status in ('REQUESTED','SENDING','SENT','FAILED','VERIFYING','CONSUMED')),
  attempts integer not null default 0 check(attempts between 0 and 5),
  verify_lease uuid,
  verify_lease_until timestamptz,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '10 minutes'
);
create index on private.eva_patient_auth_challenges(identifier_hash,created_at);
create index on private.eva_patient_auth_challenges(user_id,created_at);
create index on private.eva_patient_auth_challenges(browser_hash,created_at);
create index on private.eva_patient_auth_challenges(ip_hash,created_at);

-- Configure this native Before User Created hook before globally enabling
-- phone Auth. Email/staff creation is unchanged; arbitrary public phone signup
-- is denied, while the existing service-admin verified registration may create
-- its exact challenge-bound identity. Client user_metadata cannot authorize it.
create function public.eva_patient_auth_before_user_created(event jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_user jsonb:=event->'user'; v_challenge text:=event->'user'->'app_metadata'->>'eva_patient_self_registration_challenge_id';
begin
  if coalesce(v_user->>'phone','')='' then return '{}'::jsonb; end if;
  if exists(select 1 from private.eva_patient_self_registration_challenges c
    where c.id::text=v_challenge and c.status='VERIFIED' and c.expires_at>now()
      and c.verified_at is not null and c.phone=regexp_replace(v_user->>'phone','[^0-9]','','g')) then return '{}'::jsonb; end if;
  return jsonb_build_object('error',jsonb_build_object('http_code',403,'message','Phone registration requires verified patient registration.'));
end;
$$;
revoke all on function public.eva_patient_auth_before_user_created(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.eva_patient_auth_before_user_created(jsonb) to supabase_auth_admin;
create table private.eva_patient_auth_hook_receipts (
  hook_id_hash text primary key check(hook_id_hash ~ '^[0-9a-f]{64}$'),
  challenge_hash text not null references private.eva_patient_auth_challenges(token_hash),
  outbox_id uuid not null references public.message_delivery_outbox(id),
  created_at timestamptz not null default now()
);
alter table private.eva_patient_auth_accounts enable row level security;
alter table private.eva_patient_auth_devices enable row level security;
alter table private.eva_patient_auth_challenges enable row level security;
alter table private.eva_patient_auth_hook_receipts enable row level security;
revoke all on private.eva_patient_auth_accounts,private.eva_patient_auth_devices,
  private.eva_patient_auth_challenges,private.eva_patient_auth_hook_receipts
  from public,anon,authenticated,service_role;

create function private.eva_patient_auth_eligible(p_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from auth.users u
    join public.eva_identity_profiles i on i.user_id=u.id
    join public.profiles p on p.id=u.id
    where u.id=p_user_id and u.phone_confirmed_at is not null
      and coalesce(u.banned_until,now()-interval '1 second')<now()
      and p.active and i.status='active' and i.eva_role='client'
      and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=regexp_replace(coalesce(i.phone,''),'[^0-9]','','g')
      and exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text='client')
      and not exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text<>'client')
      and not exists(select 1 from public.crm_empresa_members m where m.user_id=u.id and m.role::text<>'client')
      and (i.identity_source='portal_self_registration'
        or exists(select 1 from public.eva_client_auth_links l where l.user_id=u.id and l.status='ACTIVE')));
$$;
revoke all on function private.eva_patient_auth_eligible(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_auth_scoped(p_user uuid,p_empresa uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.eva_clinic_product_config c
   join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
   join public.crm_empresas e on e.id=c.empresa_id and e.active
   where c.empresa_id=p_empresa and c.provider_key='MOBIMEDICAL')
 and (exists(select 1 from public.eva_client_auth_links l where l.user_id=p_user and l.empresa_id=p_empresa and l.status='ACTIVE')
   or (exists(select 1 from public.eva_identity_profiles i where i.user_id=p_user and i.identity_source='portal_self_registration')
     and exists(select 1 from private.eva_patient_self_registration_consents c where c.user_id=p_user and c.completed_at is not null)
     and not exists(select 1 from public.eva_client_auth_links l where l.user_id=p_user and l.status='ACTIVE')
     and exists(select 1 from private.eva_patient_self_registration_active_route() r where r.empresa_id=p_empresa)));
$$;
revoke all on function private.eva_patient_auth_scoped(uuid,uuid) from public,anon,authenticated,service_role;

-- A native JWT by itself cannot bypass the lock. The server-only proof is
-- required in addition to the live native session and unlocked device row.
create function private.eva_patient_auth_session_allowed()
returns boolean language plpgsql stable security definer set search_path='' as $$
declare v_user uuid:=auth.uid(); v_sid text:=auth.jwt()->>'session_id'; v_proof text; v_cutover timestamptz;
begin
  if v_user is null then return true; end if;
  if not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_user) then
    select enabled_at into v_cutover from private.eva_patient_auth_rollout where singleton;
    if v_cutover is null or not private.eva_patient_auth_eligible(v_user)
      or not exists(select 1 from public.eva_clinic_product_config c where c.provider_key='MOBIMEDICAL' and private.eva_patient_auth_scoped(v_user,c.empresa_id)) then return true; end if;
    -- The human-approved rollout, never an anonymous request, defines cutover.
    -- Preserve preexisting native sessions until verified enrollment. ALL new
    -- native grants (OTP, phone password, email OTP) of pure eligible patients
    -- require the BFF; otherwise first OTP can be redeemed directly at Auth.
    return exists(select 1 from auth.sessions s where s.user_id=v_user and s.id::text=v_sid
      and s.created_at<v_cutover and (s.not_after is null or s.not_after>now()));
  end if;
  if not private.eva_patient_auth_eligible(v_user) or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_user and private.eva_patient_auth_scoped(v_user,a.empresa_id)) then return false; end if;
  v_proof:=coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','');
  if v_sid is null or v_proof !~ '^[0-9a-f]{64}$' then return false; end if;
  return exists(select 1 from private.eva_patient_auth_devices d
    join auth.sessions s on s.id=d.native_session_id and s.user_id=d.user_id
    where d.user_id=v_user and d.native_session_id::text=v_sid
      and d.proof_hash=encode(extensions.digest(v_proof,'sha256'),'hex')
      and d.revoked_at is null and d.expires_at>now() and d.unlocked_until>now()
      and (s.not_after is null or s.not_after>now()));
end;
$$;
revoke all on function private.eva_patient_auth_session_allowed() from public,anon,authenticated;
grant execute on function private.eva_patient_auth_session_allowed() to service_role;

create function public.eva_patient_auth_session_gate()
returns boolean language sql stable security definer set search_path='' as $$
  select private.eva_patient_auth_session_allowed();
$$;
revoke all on function public.eva_patient_auth_session_gate() from public,anon;
grant execute on function public.eva_patient_auth_session_gate() to anon,authenticated,service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,external_effect)
values('patient.auth.transition','PATIENT','AUTH_SESSION','CUSTOM','patient.self','HIGH',false)
on conflict(command_type) do nothing;

create function private.eva_patient_auth_record(p_user uuid,p_empresa uuid,p_action text,p_id uuid,p_version integer)
returns void language plpgsql security definer set search_path='' as $$
declare v_id uuid:=gen_random_uuid();
begin
  if not exists(select 1 from public.eva_command_catalog where command_type='patient.auth.transition' and domain='PATIENT' and mutation_mode='CUSTOM' and risk_class='HIGH' and not external_effect and active) then raise exception 'patient_auth_catalog_mismatch'; end if;
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,actor_user_id,result)
  values(v_id,p_empresa,'patient.auth.transition','PATIENT_AUTH',p_id,p_id::text||':'||p_action||':'||p_version::text,
    jsonb_build_object('action',p_action),'EXECUTED','patient.self','HIGH',p_user,jsonb_build_object('completed',true)) on conflict(empresa_id,command_type,idempotency_key) do nothing;
  if not found then return; end if;
  perform private.eva_emit_event_for_command(v_id,jsonb_build_object('action',p_action,'completed',true));
end;
$$;
revoke all on function private.eva_patient_auth_record(uuid,uuid,text,uuid,integer) from public,anon,authenticated,service_role;

create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_hash text:=p_payload->>'token_hash';
  v_identifier text:=regexp_replace(coalesce(p_payload->>'identifier',''),'[^0-9]','','g');
  v_user uuid; v_count integer; v_phone text; v_route record;
  v_challenge private.eva_patient_auth_challenges%rowtype;
  v_device private.eva_patient_auth_devices%rowtype;
  v_account private.eva_patient_auth_accounts%rowtype;
  v_session uuid; v_lease uuid; v_outbox uuid; v_empresa uuid;
begin
  if coalesce(auth.jwt()->>'role','')<>'service_role' then raise exception 'patient_auth_denied' using errcode='42501'; end if;
  if p_action='activation_preflight' then
    select count(*) into v_count from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config c on c.empresa_id=r.empresa_id and c.provider_key='MOBIMEDICAL'
      where c.metadata->>'patientRegistrationDeviceId'=r.device_id::text and c.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    return jsonb_build_object('migrationReady',true,'dedicatedSenderReady',v_count=1,
      'cutoverEnabled',(select enabled_at is not null from private.eva_patient_auth_rollout where singleton),
      'nonPatientPhonePasswordCount',(select count(*) from auth.users u where u.phone_confirmed_at is not null and coalesce(u.encrypted_password,'')<>''
        and (not exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text='client') or exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text<>'client'))));
  end if;
  if p_action='activate_cutover' then
    v_user:=(p_payload->>'actor_user_id')::uuid;
    if not coalesce(private.eva_is_c_level_owner(v_user),false) or not private.eva_profile_is_active(v_user)
      or coalesce(p_payload->>'release_sha','') !~ '^[0-9a-f]{40}$'
      or length(coalesce(p_payload->>'authorization_reference','')) not between 8 and 300 then return '{}'::jsonb; end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:activation',0));
    if (select enabled_at is not null from private.eva_patient_auth_rollout where singleton) then return jsonb_build_object('completed',true,'replayed',true); end if;
    select r.* into v_route from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config c on c.empresa_id=r.empresa_id and c.provider_key='MOBIMEDICAL'
      where c.metadata->>'patientRegistrationDeviceId'=r.device_id::text and c.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    if v_route.device_id is null then return '{}'::jsonb; end if;
    if exists(select 1 from auth.users u where u.phone_confirmed_at is not null and coalesce(u.encrypted_password,'')<>''
      and (not exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text='client') or exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text<>'client'))) then return '{}'::jsonb; end if;
    update private.eva_patient_auth_rollout set enabled_at=clock_timestamp(),release_sha=p_payload->>'release_sha',actor_user_id=v_user where singleton;
    perform private.eva_patient_auth_record(v_user,v_route.empresa_id,'native_cutover_enabled',v_user,1);
    return jsonb_build_object('completed',true,'replayed',false);
  end if;
  if p_action in ('request','hook_claim') and not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then return '{}'::jsonb; end if;
  if p_action='request' then
    if v_hash !~ '^[0-9a-f]{64}$' or v_identifier !~ '^[0-9]{10,15}$'
      or coalesce(p_payload->>'identifier_hash','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_payload->>'browser_hash','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_payload->>'ip_hash','') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
    -- Ordered database locks make all limits hold across replicas and IP changes.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    select count(*),min(i.user_id::text)::uuid into v_count,v_user from public.eva_identity_profiles i
      where i.cpf_digits=v_identifier or regexp_replace(coalesce(i.phone,''),'[^0-9]','','g')=v_identifier
        or regexp_replace(coalesce(i.phone,''),'[^0-9]','','g')='55'||v_identifier;
    if v_count<>1 or not private.eva_patient_auth_eligible(v_user) then v_user:=null; end if;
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
  end if;

  if p_action='hook_claim' then
    if coalesce(p_payload->>'hook_id_hash','') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
    v_user:=(p_payload->>'user_id')::uuid;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    if not private.eva_patient_auth_eligible(v_user)
      or exists(select 1 from private.eva_patient_auth_hook_receipts where hook_id_hash=p_payload->>'hook_id_hash') then return '{}'::jsonb; end if;
    select c.* into v_challenge from private.eva_patient_auth_challenges c
      join auth.users u on u.id=c.user_id
      where c.user_id=v_user and c.status='REQUESTED' and c.created_at>now()-interval '30 seconds'
        and regexp_replace(u.phone,'[^0-9]','','g')=regexp_replace(p_payload->>'phone','[^0-9]','','g')
      order by c.created_at desc limit 1 for update of c;
    if not found or not private.eva_patient_auth_scoped(v_user,v_challenge.empresa_id) then return '{}'::jsonb; end if;
    select r.* into v_route from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
      where r.empresa_id=v_challenge.empresa_id
        and cfg.metadata->>'patientRegistrationDeviceId'=r.device_id::text
        and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    if v_route.device_id is null then return '{}'::jsonb; end if;
    insert into public.message_delivery_outbox(conversation_id,device_id,source,idempotency_key,content,status,attempt_count,last_attempt_at)
      values(null,v_route.device_id,'clinic_first_access_otp','patient-native-auth:'||v_challenge.token_hash,
        'Código de acesso ao Portal MobiMedical','sending',1,now()) returning id into v_outbox;
    insert into private.eva_patient_auth_hook_receipts(hook_id_hash,challenge_hash,outbox_id)
      values(p_payload->>'hook_id_hash',v_challenge.token_hash,v_outbox);
    update private.eva_patient_auth_challenges set status='SENDING' where token_hash=v_challenge.token_hash;
    return jsonb_build_object('device_id',v_route.device_id,'instance_name',v_route.instance_name,'api_url',v_route.api_url,'outbox_id',v_outbox);
  end if;
  if p_action='hook_finish' then
    select c.* into v_challenge from private.eva_patient_auth_challenges c
      join private.eva_patient_auth_hook_receipts h on h.challenge_hash=c.token_hash
      where h.hook_id_hash=p_payload->>'hook_id_hash' for update of c;
    if not found or v_challenge.status<>'SENDING' then return '{}'::jsonb; end if;
    select outbox_id into v_outbox from private.eva_patient_auth_hook_receipts where hook_id_hash=p_payload->>'hook_id_hash';
    update public.message_delivery_outbox set status=case when p_payload->>'confirmed'='true' then 'sent' else 'delivery_unknown' end,
      provider_message_id=case when p_payload->>'confirmed'='true' then p_payload->>'message_id' end,
      sent_at=case when p_payload->>'confirmed'='true' then now() end,updated_at=now()
      where id=v_outbox and status='sending';
    update private.eva_patient_auth_challenges set status=case when p_payload->>'confirmed'='true' then 'SENT' else 'FAILED' end where token_hash=v_challenge.token_hash;
    return jsonb_build_object('completed',true);
  end if;

  if p_action in ('verify_reserve','verify_fail','verify_complete') then
    select * into v_challenge from private.eva_patient_auth_challenges where token_hash=v_hash for update;
    if not found or v_challenge.expires_at<=now() or v_challenge.user_id is null
      or v_challenge.browser_hash is distinct from p_payload->>'browser_hash'
      or not private.eva_patient_auth_eligible(v_challenge.user_id)
      or not private.eva_patient_auth_scoped(v_challenge.user_id,v_challenge.empresa_id) then return '{}'::jsonb; end if;
    if p_action='verify_reserve' then
      if v_challenge.status not in ('SENT','VERIFYING') or v_challenge.attempts>=5
        or (v_challenge.status='VERIFYING' and v_challenge.verify_lease_until>now()) then return '{}'::jsonb; end if;
      v_lease:=gen_random_uuid();
      update private.eva_patient_auth_challenges set attempts=attempts+1,status='VERIFYING',verify_lease=v_lease,verify_lease_until=now()+interval '30 seconds' where token_hash=v_hash;
      select '+'||regexp_replace(phone,'[^0-9]','','g') into v_phone from auth.users where id=v_challenge.user_id;
      return jsonb_build_object('phone',v_phone,'user_id',v_challenge.user_id,'lease',v_lease);
    end if;
    if v_challenge.status<>'VERIFYING' or v_challenge.verify_lease::text is distinct from p_payload->>'lease'
      or v_challenge.verify_lease_until<=now() then return '{}'::jsonb; end if;
    if p_action='verify_fail' then
      update private.eva_patient_auth_challenges set status='SENT',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
      return '{}'::jsonb;
    end if;
    v_session:=(p_payload->>'native_session_id')::uuid;
    if not exists(select 1 from auth.sessions where id=v_session and user_id=v_challenge.user_id and (not_after is null or not_after>now()))
      or p_payload->>'user_id' is distinct from v_challenge.user_id::text
      or coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_payload->>'proof_hash','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_payload->>'ciphertext','') not like 'v1.%' then return '{}'::jsonb; end if;
    insert into private.eva_patient_auth_accounts(user_id,empresa_id)
      values(v_challenge.user_id,v_challenge.empresa_id)
      on conflict(user_id) do update set failed_pin_attempts=0;
    -- Fresh OTP invalidates the old browser credential; the caller gets a new
    -- random cookie. Other devices keep their PIN, but their native session
    -- must still be live. A shared account limit is reset only by this OTP.
    update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,version=version+1
      where token_hash=p_payload->>'previous_device_hash' and user_id=v_challenge.user_id;
    insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext)
      values(p_payload->>'device_hash',v_challenge.user_id,v_session,p_payload->>'proof_hash',p_payload->>'ciphertext');
    update private.eva_patient_auth_challenges set status='CONSUMED',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
    perform private.eva_patient_auth_record(v_challenge.user_id,v_challenge.empresa_id,'otp_verified',v_session,1);
    return jsonb_build_object('completed',true,'unlocked_until',now()+interval '15 minutes');
  end if;

  -- Account lock is always acquired before the device lock to avoid races
  -- between PIN attempts on two trusted browsers.
  select user_id into v_user from private.eva_patient_auth_devices where token_hash=v_hash;
  if v_user is null then return '{}'::jsonb; end if;
  select * into v_account from private.eva_patient_auth_accounts where user_id=v_user for update;
  select * into v_device from private.eva_patient_auth_devices where token_hash=v_hash for update;
  if v_device.revoked_at is not null or v_device.expires_at<=now()
    or not private.eva_patient_auth_eligible(v_user)
    or not private.eva_patient_auth_scoped(v_user,v_account.empresa_id)
    or not exists(select 1 from auth.sessions where id=v_device.native_session_id and user_id=v_user and (not_after is null or not_after>now())) then return '{}'::jsonb; end if;
  if p_action='logout' then
    update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,pin_hash=null,unlocked_until=now(),version=version+1 where token_hash=v_hash;
    perform private.eva_patient_auth_record(v_user,v_account.empresa_id,'logout',v_device.native_session_id,v_device.version);
    return jsonb_build_object('completed',true,'ciphertext',v_device.ciphertext);
  end if;
  if p_action='lock' then
    if v_device.unlocked_until<=now() then return jsonb_build_object('completed',true); end if;
    update private.eva_patient_auth_devices set unlocked_until=now(),version=version+1 where token_hash=v_hash;
    perform private.eva_patient_auth_record(v_user,v_account.empresa_id,'lock',v_device.native_session_id,v_device.version);
    return jsonb_build_object('completed',true);
  end if;
  if p_action='pin' then
    if v_device.unlocked_until<=now() or v_device.otp_verified_at<=now()-interval '10 minutes'
      or coalesce(p_payload->>'pin_hash','') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
    if v_device.pin_hash=p_payload->>'pin_hash' then return jsonb_build_object('completed',true); end if;
    update private.eva_patient_auth_devices set pin_hash=p_payload->>'pin_hash',failed_pin_attempts=0,version=version+1 where token_hash=v_hash;
    perform private.eva_patient_auth_record(v_user,v_account.empresa_id,'pin_configured',v_device.native_session_id,v_device.version);
    return jsonb_build_object('completed',true);
  end if;
  if p_action='unlock' then
    if v_account.failed_pin_attempts>=5 or v_device.failed_pin_attempts>=5 or v_device.pin_hash is null then return '{}'::jsonb; end if;
    if v_device.pin_hash is distinct from p_payload->>'pin_hash' then
      update private.eva_patient_auth_accounts set failed_pin_attempts=failed_pin_attempts+1 where user_id=v_user;
      update private.eva_patient_auth_devices set failed_pin_attempts=failed_pin_attempts+1,unlocked_until=now(),version=version+1 where token_hash=v_hash;
      return '{}'::jsonb;
    end if;
    if v_device.unlocked_until>now() then return jsonb_build_object('completed',true); end if;
    update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes',version=version+1 where token_hash=v_hash;
    perform private.eva_patient_auth_record(v_user,v_account.empresa_id,'pin_unlocked',v_device.native_session_id,v_device.version);
    return jsonb_build_object('completed',true);
  end if;
  if p_action='refresh_reserve' then
    if v_device.unlocked_until<=now() or v_device.refresh_lease_until>now() then return '{}'::jsonb; end if;
    v_lease:=gen_random_uuid();
    update private.eva_patient_auth_devices set refresh_lease=v_lease,refresh_lease_until=now()+interval '30 seconds' where token_hash=v_hash;
    return jsonb_build_object('lease',v_lease,'version',v_device.version,'ciphertext',v_device.ciphertext);
  end if;
  if p_action='refresh_complete' then
    if v_device.unlocked_until<=now() or v_device.refresh_lease::text is distinct from p_payload->>'lease'
      or v_device.version is distinct from (p_payload->>'version')::integer
      or v_device.refresh_lease_until<=now() or coalesce(p_payload->>'ciphertext','') not like 'v1.%'
      or p_payload->>'native_session_id' is distinct from v_device.native_session_id::text then return '{}'::jsonb; end if;
    update private.eva_patient_auth_devices set ciphertext=p_payload->>'ciphertext',refresh_lease=null,refresh_lease_until=null,version=version+1 where token_hash=v_hash;
    return jsonb_build_object('completed',true);
  end if;
  if p_action='session' then
    return jsonb_build_object('state',case when v_device.unlocked_until>now() then 'authenticated' else 'locked' end,
      'user_id',v_user,'pin_configured',v_device.pin_hash is not null,
      'ciphertext',case when v_device.unlocked_until>now() then v_device.ciphertext end,
      'native_session_id',v_device.native_session_id,'unlocked_until',v_device.unlocked_until);
  end if;
  return '{}'::jsonb;
end;
$$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;
create function public.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select private.eva_patient_auth_command(p_action,p_payload);
$$;
revoke all on function public.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_auth_command(text,jsonb) to service_role;

-- Wrap, do not rewrite, the existing canonical portal enforcement hook.
create function public.eva_enforce_patient_data_api()
returns void language plpgsql security invoker set search_path='' as $$
begin
  if to_regprocedure('public.eva_enforce_portal_data_api()') is not null then
    -- INVOKER intentionally preserves the old function's caller ACL, including
    -- anonymous denial. Never use DEFINER for this composition wrapper.
    perform public.eva_enforce_portal_data_api();
  else
    -- Explicit clean-database branch: no out-of-band production hook exists.
    -- Compose the same canonical assertions without fabricating that function.
    if coalesce(auth.jwt()->>'role','') not in ('authenticated','service_role') then raise exception 'authentication_required' using errcode='42501'; end if;
    if auth.jwt()->>'role'='authenticated' then
      if not public.eva_assert_active_profile() or not public.eva_assert_portal_session_if_enforced() then raise exception 'portal_auth_required' using errcode='42501'; end if;
    end if;
  end if;
  if not public.eva_patient_auth_session_gate() then
    raise exception 'patient_auth_required' using errcode='42501';
  end if;
end;
$$;
revoke all on function public.eva_enforce_patient_data_api() from public;
grant execute on function public.eva_enforce_patient_data_api() to anon,authenticated,service_role;

-- Keep the existing hook untouched. Refuse unknown hook chains, so a future
-- migration cannot accidentally disable another security boundary.
do $$
declare v_hook text; v_existing regprocedure;
begin
  select split_part(setting,'=',2) into v_hook from pg_db_role_setting settings,
    lateral unnest(settings.setconfig) setting
    where settings.setrole='authenticator'::regrole and settings.setdatabase=0
      and setting like 'pgrst.db_pre_request=%';
  v_existing:=to_regprocedure('public.eva_enforce_portal_data_api()');
  if v_hook is null and v_existing is null then
    alter role authenticator set pgrst.db_pre_request='public.eva_enforce_patient_data_api';
    return;
  end if;
  if v_hook is distinct from 'public.eva_enforce_portal_data_api' then
    raise exception 'patient_auth_previous_hook_reconciliation_required';
  end if;
  if v_existing is null or not exists(select 1 from pg_proc where oid=v_existing and prosecdef and proowner='postgres'::regrole) then
    raise exception 'patient_auth_previous_hook_authority_mismatch';
  end if;
  alter role authenticator set pgrst.db_pre_request='public.eva_enforce_patient_data_api';
end;
$$;
notify pgrst,'reload config';

-- Storage has a separate HTTP service and does not run PostgREST pre-request.
-- These restrictive policies affect only enrolled patient identities.
create policy eva_patient_auth_storage_lock on storage.objects as restrictive
  for all to authenticated using(public.eva_patient_auth_session_gate())
  with check(public.eva_patient_auth_session_gate());

-- Realtime does not execute the REST pre-request hook. Attach a restrictive
-- predicate to every currently RLS-protected public table, not just the UI's
-- RPC allowlist. SECURITY DEFINER internals are protected by pre-request and
-- the shared Edge requireUser gate, while staff identities are unaffected.
do $$
declare t record;
begin
  for t in select n.nspname,c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relkind in ('r','p') and c.relrowsecurity
  loop
    execute format('create policy eva_patient_auth_lock on %I.%I as restrictive for all to authenticated using(public.eva_patient_auth_session_gate()) with check(public.eva_patient_auth_session_gate())',t.nspname,t.relname);
  end loop;
  if to_regclass('realtime.messages') is not null then
    execute 'create policy eva_patient_auth_lock on realtime.messages as restrictive for all to authenticated using(public.eva_patient_auth_session_gate()) with check(public.eva_patient_auth_session_gate())';
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
