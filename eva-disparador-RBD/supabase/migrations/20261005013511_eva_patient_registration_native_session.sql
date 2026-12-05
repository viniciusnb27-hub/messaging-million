begin;

-- Forward-only onboarding: Auth still issues the only session. A pending
-- identity has no profile, role, membership, clinical link or native device.
alter table private.eva_patient_self_registration_challenges
  drop constraint eva_patient_self_registration_challenges_status_check;
alter table private.eva_patient_self_registration_challenges
  add constraint eva_patient_self_registration_challenges_status_check check
  (status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED','COMPLETED','REJECTED','EXPIRED','REVOKED','NATIVE_PENDING'));
drop index private.eva_patient_self_registration_one_live_phone_idx;
create unique index eva_patient_self_registration_one_live_phone_idx
  on private.eva_patient_self_registration_challenges(phone_key_hash)
  where status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED','NATIVE_PENDING');

create table private.eva_patient_registration_native (
  challenge_id uuid primary key references private.eva_patient_self_registration_challenges(id),
  token_hash text not null unique check(token_hash ~ '^[0-9a-f]{64}$'),
  browser_hash text not null check(browser_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid references auth.users(id),
  status text not null default 'PREPARING' check(status in ('PREPARING','PENDING','COMPLETED','EXPIRED')),
  send_attempts integer not null default 1 check(send_attempts between 1 and 3),
  send_claimed_generation integer not null default 0 check(send_claimed_generation between 0 and 3),
  last_send_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now()+interval '10 minutes'
);
create index on private.eva_patient_registration_native(user_id);
alter table private.eva_patient_registration_native enable row level security;
revoke all on private.eva_patient_registration_native from public,anon,authenticated,service_role;

-- Preserve the legacy bounded cleanup, and extend it for native reservations.
alter function public.eva_patient_self_registration_expire_and_scrub(integer)
  rename to eva_patient_self_registration_expire_and_scrub_pre_native;
revoke all on function public.eva_patient_self_registration_expire_and_scrub_pre_native(integer)
  from public,anon,authenticated,service_role;
create function public.eva_patient_self_registration_expire_and_scrub(p_limit integer default 200)
returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer; v_old integer;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'patient_registration_denied' using errcode='42501'; end if;
  with expired as (
    select c.id from private.eva_patient_self_registration_challenges c
    where c.status='NATIVE_PENDING' and c.expires_at<=now()
    order by c.expires_at limit greatest(1,least(coalesce(p_limit,200),1000)) for update skip locked
  ) update private.eva_patient_self_registration_challenges c set status='EXPIRED',full_name=null,phone=null,
    cpf_key_hash=null,otp_sha256=null,route_empresa_id=null,route_agent_id=null,device_id=null,
    delivery_outbox_id=null,scrubbed_at=now(),updated_at=now() from expired e where c.id=e.id;
  get diagnostics v_count=row_count;
  update private.eva_patient_registration_native set status='EXPIRED'
    where status in ('PREPARING','PENDING') and expires_at<=now();
  -- IDs/hashed browser bindings survive expiry to deny and safely identify an
  -- abandoned provisional identity. They never become a login credential.
  v_old:=public.eva_patient_self_registration_expire_and_scrub_pre_native(p_limit);
  return v_count+v_old;
end; $$;
revoke all on function public.eva_patient_self_registration_expire_and_scrub(integer) from public,anon,authenticated;
grant execute on function public.eva_patient_self_registration_expire_and_scrub(integer) to service_role;

create or replace function public.eva_patient_auth_before_user_created(event jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_user jsonb:=event->'user'; v_challenge text:=event->'user'->'app_metadata'->>'eva_patient_self_registration_challenge_id';
begin
  if coalesce(v_user->>'phone','')='' then return '{}'::jsonb; end if;
  if exists(select 1 from private.eva_patient_self_registration_challenges c
    where c.id::text=v_challenge and c.status='VERIFIED' and c.expires_at>now()
      and c.verified_at is not null and c.phone=regexp_replace(v_user->>'phone','[^0-9]','','g')) then return '{}'::jsonb; end if;
  if v_user->'app_metadata'->>'eva_patient_native_registration'='true'
    and exists(select 1 from private.eva_patient_registration_native e
      join private.eva_patient_self_registration_challenges c on c.id=e.challenge_id
      where e.challenge_id::text=v_challenge and e.status='PREPARING' and e.user_id is null
        and e.expires_at>now() and c.status='NATIVE_PENDING' and c.expires_at>now()
        and c.phone=regexp_replace(v_user->>'phone','[^0-9]','','g')) then return '{}'::jsonb; end if;
  return jsonb_build_object('error',jsonb_build_object('http_code',403,'message','Phone registration requires verified patient registration.'));
end; $$;
revoke all on function public.eva_patient_auth_before_user_created(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.eva_patient_auth_before_user_created(jsonb) to supabase_auth_admin;

create or replace function private.eva_patient_auth_session_allowed()
returns boolean language plpgsql stable security definer set search_path='' as $$
declare v_user uuid:=auth.uid(); v_sid text:=auth.jwt()->>'session_id'; v_proof text; v_cutover timestamptz;
begin
  if v_user is null then return true; end if;
  -- This deny survives expiration/scrub and also covers a session obtained
  -- directly from Auth before the verified BFF transaction has enrolled it.
  if exists(select 1 from auth.users u where u.id=v_user
      and u.raw_app_meta_data->>'eva_patient_native_registration'='true')
    and not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_user) then return false; end if;
  if not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_user) then
    select enabled_at into v_cutover from private.eva_patient_auth_rollout where singleton;
    if v_cutover is null or not private.eva_patient_auth_eligible(v_user)
      or not exists(select 1 from public.eva_clinic_product_config c where c.provider_key='MOBIMEDICAL' and private.eva_patient_auth_scoped(v_user,c.empresa_id)) then return true; end if;
    return exists(select 1 from auth.sessions s where s.user_id=v_user and s.id::text=v_sid
      and s.created_at<v_cutover and (s.not_after is null or s.not_after>now()));
  end if;
  if not private.eva_patient_auth_eligible(v_user) or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_user and private.eva_patient_auth_scoped(v_user,a.empresa_id)) then return false; end if;
  v_proof:=coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','');
  if v_sid is null or v_proof !~ '^[0-9a-f]{64}$' then return false; end if;
  return exists(select 1 from private.eva_patient_auth_devices d join auth.sessions s on s.id=d.native_session_id and s.user_id=d.user_id
    where d.user_id=v_user and d.native_session_id::text=v_sid
      and d.proof_hash=encode(extensions.digest(v_proof,'sha256'),'hex')
      and d.revoked_at is null and d.expires_at>now() and d.unlocked_until>now()
      and (s.not_after is null or s.not_after>now()));
end; $$;

-- Existing actions retain the reviewed native authority. Only this wrapper
-- adds explicit onboarding transitions; the service-only public entry remains.
alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_registration;
revoke all on function private.eva_patient_auth_command_pre_registration(text,jsonb) from public,anon,authenticated,service_role;
create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_hash text:=p_payload->>'token_hash'; v_browser text:=p_payload->>'browser_hash';
  e private.eva_patient_registration_native%rowtype;
  c private.eva_patient_self_registration_challenges%rowtype;
  n private.eva_patient_auth_challenges%rowtype;
  v_route record; v_user uuid; v_id uuid; v_lease uuid; v_outbox uuid; v_result jsonb;
  v_phone text; v_name text; v_phone_hash text; v_cpf_hash text; v_ip text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'patient_auth_denied' using errcode='42501'; end if;
  if p_action not in ('registration_reserve','registration_bind_pending','registration_verify_reserve','registration_verify_fail','registration_complete','hook_claim','hook_finish') then
    return private.eva_patient_auth_command_pre_registration(p_action,p_payload);
  end if;
  if not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then return '{}'::jsonb; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
  if p_action='hook_finish' then
    select en.* into e from private.eva_patient_registration_native en
      join private.eva_patient_auth_hook_receipts h on h.challenge_hash=en.token_hash
      where h.hook_id_hash=p_payload->>'hook_id_hash' for update of en;
    if found and e.status='PENDING' and not exists(
      select 1 from private.eva_patient_auth_hook_receipts h join public.message_delivery_outbox o on o.id=h.outbox_id
      where h.hook_id_hash=p_payload->>'hook_id_hash'
        and o.idempotency_key='patient-native-registration:'||e.token_hash||':'||e.send_attempts::text
    ) then return '{}'::jsonb; end if;
    return private.eva_patient_auth_command_pre_registration(p_action,p_payload);
  end if;
  if p_action='hook_claim' then
    v_user:=(p_payload->>'user_id')::uuid;
    select * into e from private.eva_patient_registration_native where user_id=v_user and status='PENDING' and expires_at>now() for update;
    if not found then return private.eva_patient_auth_command_pre_registration(p_action,p_payload); end if;
    select * into c from private.eva_patient_self_registration_challenges where id=e.challenge_id for update;
    if c.status<>'NATIVE_PENDING' or c.expires_at<=now() or c.phone is distinct from regexp_replace(p_payload->>'phone','[^0-9]','','g')
      or coalesce(p_payload->>'hook_id_hash','') !~ '^[0-9a-f]{64}$'
      or exists(select 1 from private.eva_patient_auth_hook_receipts where hook_id_hash=p_payload->>'hook_id_hash') then return '{}'::jsonb; end if;
    select * into n from private.eva_patient_auth_challenges where token_hash=e.token_hash and user_id=v_user
      and status='REQUESTED' and created_at>now()-interval '30 seconds' and expires_at>now() for update;
    if not found then return '{}'::jsonb; end if;
    select r.* into v_route from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
      where r.empresa_id=n.empresa_id and cfg.metadata->>'patientRegistrationDeviceId'=r.device_id::text
        and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    if v_route.device_id is null then return '{}'::jsonb; end if;
    insert into public.message_delivery_outbox(conversation_id,device_id,source,idempotency_key,content,status,attempt_count,last_attempt_at)
      values(null,v_route.device_id,'clinic_first_access_otp','patient-native-registration:'||n.token_hash||':'||e.send_attempts::text,
        'Código de acesso ao Portal MobiMedical','sending',1,now()) returning id into v_outbox;
    insert into private.eva_patient_auth_hook_receipts(hook_id_hash,challenge_hash,outbox_id)
      values(p_payload->>'hook_id_hash',n.token_hash,v_outbox);
    update private.eva_patient_auth_challenges set status='SENDING' where token_hash=n.token_hash;
    return jsonb_build_object('device_id',v_route.device_id,'instance_name',v_route.instance_name,'api_url',v_route.api_url,'outbox_id',v_outbox);
  end if;
  if coalesce(v_hash,'') !~ '^[0-9a-f]{64}$' or coalesce(v_browser,'') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
  if p_action='registration_reserve' then
    v_phone:=regexp_replace(coalesce(p_payload->>'phone',''),'[^0-9]','','g');
    v_name:=regexp_replace(btrim(coalesce(p_payload->>'full_name','')),'\s+',' ','g');
    v_phone_hash:=p_payload->>'phone_key_hash'; v_cpf_hash:=p_payload->>'cpf_key_hash'; v_ip:=p_payload->>'ip_hash';
    if v_phone !~ '^[0-9]{10,15}$' or length(v_name) not between 3 and 160 or v_name !~ '[[:alpha:]]'
      or not private.eva_clinic_valid_cpf(p_payload->>'cpf_digits')
      or p_payload->>'consent_version' is distinct from 'portal-patient-registration-v1'
      or coalesce(v_phone_hash,'') !~ '^[0-9a-f]{64}$' or coalesce(v_cpf_hash,'') !~ '^[0-9a-f]{64}$'
      or coalesce(v_ip,'') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'challenge_sha256','') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:cpf:'||v_cpf_hash,0));
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:phone:'||v_phone_hash,0));
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:ip:'||v_ip,0));
    perform public.eva_patient_self_registration_expire_and_scrub(200);
    select * into e from private.eva_patient_registration_native where token_hash=v_hash for update;
    if found then
      select * into c from private.eva_patient_self_registration_challenges where id=e.challenge_id for update;
      if e.browser_hash<>v_browser or e.status not in ('PREPARING','PENDING') or e.expires_at<=now()
        or c.phone is distinct from v_phone or c.full_name is distinct from v_name
        or c.cpf_key_hash is distinct from v_cpf_hash or c.phone_key_hash is distinct from v_phone_hash then return '{}'::jsonb; end if;
      if coalesce((p_payload->>'resend')::boolean,false) then
        if e.status<>'PENDING' or e.last_send_at>now()-interval '60 seconds' or e.send_attempts>=3
          or c.id::text is distinct from p_payload->>'challenge_id' or c.challenge_sha256 is distinct from p_payload->>'challenge_sha256' then return '{}'::jsonb; end if;
        select * into n from private.eva_patient_auth_challenges where token_hash=v_hash for update;
        if n.status not in ('SENT','FAILED') and not
          (n.status='REQUESTED' and n.created_at<=now()-interval '60 seconds') then return '{}'::jsonb; end if;
        update private.eva_patient_registration_native set send_attempts=send_attempts+1,last_send_at=now() where challenge_id=e.challenge_id;
        update private.eva_patient_auth_challenges set status='REQUESTED',created_at=now() where token_hash=v_hash;
        return jsonb_build_object('accepted',true,'challenge_id',e.challenge_id,'user_id',e.user_id,'send',true);
      end if;
      -- Recover only an Auth row created for this exact private reservation,
      -- if the previous admin creation succeeded but its response was lost.
      if e.status='PREPARING' and e.user_id is null then
        select u.id into v_user from auth.users u where regexp_replace(u.phone,'[^0-9]','','g')=c.phone
          and u.raw_app_meta_data->>'eva_patient_native_registration'='true'
          and u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text
          and not exists(select 1 from public.profiles p where p.id=u.id)
          and not exists(select 1 from public.user_roles r where r.user_id=u.id)
          and not exists(select 1 from public.crm_empresa_members m where m.user_id=u.id)
          and not exists(select 1 from public.eva_identity_profiles i where i.user_id=u.id)
          and not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=u.id)
          and not exists(select 1 from public.eva_client_auth_links l where l.user_id=u.id);
        if v_user is not null then
          update private.eva_patient_registration_native set user_id=v_user where challenge_id=e.challenge_id;
          e.user_id:=v_user;
        end if;
      end if;
      return jsonb_build_object('accepted',true,'challenge_id',e.challenge_id,'user_id',e.user_id,'send',e.status='PREPARING',
        'rebind',e.status='PREPARING' and exists(select 1 from auth.users u where u.id=e.user_id
          and u.raw_app_meta_data->>'eva_patient_native_registration'='true'
          and u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id' is distinct from c.id::text));
    end if;
    if coalesce((p_payload->>'resend')::boolean,false) then return '{}'::jsonb; end if;
    if exists(select 1 from private.eva_patient_self_registration_challenges where phone_key_hash=v_phone_hash
      and status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED','NATIVE_PENDING')) then return '{}'::jsonb; end if;
    if (select count(*) from private.eva_patient_self_registration_challenges where request_ip_hash=v_ip and created_at>now()-interval '1 hour')>=10
      or (select count(*) from private.eva_patient_self_registration_challenges where cpf_key_hash=v_cpf_hash and created_at>now()-interval '1 hour')>=3
      or (select count(*) from private.eva_patient_self_registration_challenges where phone_key_hash=v_phone_hash and created_at>now()-interval '1 hour')>=3
      or (select count(*) from private.eva_patient_registration_native where browser_hash=v_browser and created_at>now()-interval '1 hour')>=5 then return '{}'::jsonb; end if;
    if exists(select 1 from public.eva_identity_profiles where regexp_replace(coalesce(phone,''),'[^0-9]','','g')=v_phone) then return '{}'::jsonb; end if;
    select id into v_user from auth.users where regexp_replace(coalesce(phone,''),'[^0-9]','','g')=v_phone;
    if v_user is not null and (not exists(select 1 from auth.users u join private.eva_patient_registration_native old
        on old.challenge_id::text=u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'
        where u.id=v_user and u.raw_app_meta_data->>'eva_patient_native_registration'='true' and old.status='EXPIRED'
          and (old.user_id=u.id or old.user_id is null) and (u.banned_until is null or u.banned_until<=now()))
      or exists(select 1 from public.profiles where id=v_user) or exists(select 1 from public.user_roles where user_id=v_user)
      or exists(select 1 from public.crm_empresa_members where user_id=v_user)
      or exists(select 1 from public.eva_identity_profiles where user_id=v_user)
      or exists(select 1 from private.eva_patient_auth_accounts where user_id=v_user)
      or exists(select 1 from public.eva_client_auth_links where user_id=v_user)) then return '{}'::jsonb; end if;
    select r.* into v_route from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
      where cfg.metadata->>'patientRegistrationDeviceId'=r.device_id::text and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    if v_route.device_id is null then return '{}'::jsonb; end if;
    v_id:=(p_payload->>'challenge_id')::uuid;
    insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,
      consent_version,status,route_empresa_id,route_agent_id,device_id)
      values(v_id,p_payload->>'challenge_sha256',v_name,v_phone,v_cpf_hash,v_phone_hash,v_ip,p_payload->>'consent_version','NATIVE_PENDING',v_route.empresa_id,v_route.agent_id,v_route.device_id);
    insert into private.eva_patient_self_registration_consents(challenge_id,consent_version,channel,request_ip_hash)
      values(v_id,p_payload->>'consent_version','PATIENT_PORTAL',v_ip);
    insert into private.eva_patient_registration_native(challenge_id,token_hash,browser_hash,user_id)
      values(v_id,v_hash,v_browser,v_user);
    return jsonb_build_object('accepted',true,'challenge_id',v_id,'user_id',v_user,'rebind',v_user is not null,'send',true);
  end if;
  select * into e from private.eva_patient_registration_native where token_hash=v_hash for update;
  if not found or e.browser_hash<>v_browser or e.expires_at<=now() or e.status not in ('PREPARING','PENDING') then return '{}'::jsonb; end if;
  select * into c from private.eva_patient_self_registration_challenges where id=e.challenge_id for update;
  if c.status<>'NATIVE_PENDING' or c.expires_at<=now() then return '{}'::jsonb; end if;
  if p_action='registration_bind_pending' then
    v_user:=(p_payload->>'user_id')::uuid;
    if e.challenge_id::text is distinct from p_payload->>'challenge_id' or (e.user_id is not null and e.user_id<>v_user)
      or not exists(select 1 from auth.users u where u.id=v_user and regexp_replace(u.phone,'[^0-9]','','g')=c.phone
        and u.raw_app_meta_data->>'eva_patient_native_registration'='true'
        and u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text
        and coalesce(u.banned_until,now()-interval '1 second')<now())
      or exists(select 1 from public.profiles where id=v_user) or exists(select 1 from public.user_roles where user_id=v_user)
      or exists(select 1 from public.crm_empresa_members where user_id=v_user)
      or exists(select 1 from public.eva_identity_profiles where user_id=v_user)
      or exists(select 1 from private.eva_patient_auth_accounts where user_id=v_user)
      or exists(select 1 from public.eva_client_auth_links where user_id=v_user) then return '{}'::jsonb; end if;
    if e.status='PENDING' then
      if e.send_claimed_generation>=e.send_attempts then return jsonb_build_object('completed',true,'send',false); end if;
      update private.eva_patient_registration_native set send_claimed_generation=send_attempts where challenge_id=e.challenge_id;
      return jsonb_build_object('completed',true,'send',true);
    end if;
    update private.eva_patient_registration_native set user_id=v_user,status='PENDING',send_claimed_generation=send_attempts where challenge_id=e.challenge_id;
    insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash,expires_at)
      values(v_hash,v_user,c.route_empresa_id,c.phone_key_hash,v_browser,c.request_ip_hash,e.expires_at);
    return jsonb_build_object('completed',true,'send',true);
  end if;
  if e.status<>'PENDING' or e.user_id is null then return '{}'::jsonb; end if;
  select * into n from private.eva_patient_auth_challenges where token_hash=v_hash for update;
  if not found or n.user_id is distinct from e.user_id or n.browser_hash<>v_browser or n.expires_at<=now() then return '{}'::jsonb; end if;
  if p_action='registration_verify_reserve' then
    if n.status not in ('SENT','VERIFYING') or n.attempts>=5 or (n.status='VERIFYING' and n.verify_lease_until>now()) then return '{}'::jsonb; end if;
    v_lease:=gen_random_uuid();
    update private.eva_patient_auth_challenges set status='VERIFYING',attempts=attempts+1,verify_lease=v_lease,verify_lease_until=now()+interval '30 seconds' where token_hash=v_hash;
    return jsonb_build_object('phone','+'||c.phone,'user_id',e.user_id,'lease',v_lease);
  end if;
  if n.status<>'VERIFYING' or n.verify_lease::text is distinct from p_payload->>'lease' or n.verify_lease_until<=now() then return '{}'::jsonb; end if;
  if p_action='registration_verify_fail' then
    update private.eva_patient_auth_challenges set status='SENT',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
    return '{}'::jsonb;
  end if;
  if p_action='registration_complete' then
    if e.challenge_id::text is distinct from p_payload->>'challenge_id' or c.challenge_sha256 is distinct from p_payload->>'challenge_sha256'
      or c.cpf_key_hash is distinct from p_payload->>'cpf_key_hash' or c.phone_key_hash is distinct from p_payload->>'phone_key_hash'
      or e.user_id::text is distinct from p_payload->>'user_id'
      or not exists(select 1 from auth.sessions s join auth.users u on u.id=s.user_id
        where s.id::text=p_payload->>'native_session_id' and s.user_id=e.user_id and s.created_at>=e.created_at
          and (s.not_after is null or s.not_after>now()) and u.phone_confirmed_at is not null
          and regexp_replace(u.phone,'[^0-9]','','g')=c.phone
          and u.raw_app_meta_data->>'eva_patient_native_registration'='true'
          and u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text)
      or coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'proof_hash','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_payload->>'ciphertext','') not like 'v1.%' or length(p_payload->>'ciphertext')>12000 then return '{}'::jsonb; end if;
    update private.eva_patient_self_registration_challenges set status='VERIFIED',verified_at=now(),updated_at=now() where id=c.id;
    v_result:=public.eva_patient_self_registration_bind_account(c.id,e.user_id,p_payload->>'cpf_digits',c.cpf_key_hash,c.phone_key_hash);
    if v_result->>'outcome' is distinct from 'COMPLETED' then raise exception 'patient_registration_binding_failed'; end if;
    v_result:=private.eva_patient_auth_command_pre_registration('verify_complete',p_payload);
    if v_result->>'completed' is distinct from 'true' then raise exception 'patient_registration_session_failed'; end if;
    update private.eva_patient_registration_native set status='COMPLETED' where challenge_id=e.challenge_id;
    return v_result;
  end if;
  return '{}'::jsonb;
end; $$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;
create or replace function public.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language sql security definer set search_path='' as $$ select private.eva_patient_auth_command(p_action,p_payload); $$;
revoke all on function public.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_auth_command(text,jsonb) to service_role;
notify pgrst,'reload schema';
commit;
