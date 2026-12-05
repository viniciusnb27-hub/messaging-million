-- Account-level patient PIN: CPF + 4-digit PIN signs in from any device.
--
-- Before this migration the PIN was a device unlock: its digest was keyed by
-- the trusted-browser cookie and a new device always needed the WhatsApp OTP.
-- Here the PIN becomes an account credential that only the patient BFF can
-- check:
--   * the BFF sends HMAC(pepper, pin), never the PIN; the database stores only
--     bcrypt(cost 10) of that HMAC, so a database copy alone reveals nothing and
--     every guess costs a bcrypt round;
--   * attempts are logged by keyed CPF digest, IP digest and browser digest.
--     5 failures in 15 minutes pause the PIN for that CPF; 10 failures in 24
--     hours keep it paused until a WhatsApp code is verified. The counters key
--     on the CPF digest, so an unknown CPF behaves exactly like a wrong PIN;
--   * a new device gets its own native Auth session through a server-only,
--     per-account credential (rotated on every PIN set/reset) and its own
--     device row, exactly like an OTP sign-in. Setting or resetting the PIN
--     still requires a WhatsApp OTP on that device in the last 10 minutes;
--   * new-device logins and PIN resets queue a WhatsApp security notice.
-- Legacy actions (pin, unlock, ...) are unchanged for the previous app build.
begin;

alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_account_pin;
revoke all on function private.eva_patient_auth_command_pre_account_pin(text,jsonb) from public,anon,authenticated,service_role;

alter table private.eva_patient_auth_accounts
  add column pin_hash text,
  add column pin_set_at timestamptz,
  add column pin_version integer not null default 0,
  add column native_credential_version integer not null default 0,
  add column pin_change_lease uuid,
  add column pin_change_lease_at timestamptz,
  add constraint eva_patient_auth_accounts_pin_hash_bcrypt
    check (pin_hash is null or pin_hash ~ '^[$]2[abxy][$][0-9]{2}[$][./A-Za-z0-9]{53}$'),
  add constraint eva_patient_auth_accounts_pin_versions_nonnegative
    check (pin_version >= 0 and native_credential_version >= 0);

create table private.eva_patient_auth_pin_attempts(
  id bigint generated always as identity primary key,
  identifier_hash text not null check (identifier_hash ~ '^[0-9a-f]{64}$'),
  ip_hash text not null check (ip_hash ~ '^[0-9a-f]{64}$'),
  browser_hash text not null check (browser_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid,
  empresa_id uuid,
  outcome text not null check (outcome in ('SUCCESS','FAILURE','LOCKED','RATE_LIMITED','RESET')),
  created_at timestamptz not null default clock_timestamp()
);
create index eva_patient_auth_pin_attempts_identifier_idx on private.eva_patient_auth_pin_attempts(identifier_hash,created_at desc);
create index eva_patient_auth_pin_attempts_ip_idx on private.eva_patient_auth_pin_attempts(ip_hash,created_at desc);
create index eva_patient_auth_pin_attempts_user_idx on private.eva_patient_auth_pin_attempts(user_id,created_at desc) where user_id is not null;

create table private.eva_patient_auth_pin_logins(
  id uuid primary key default gen_random_uuid(),
  lease uuid not null default gen_random_uuid(),
  user_id uuid not null,
  empresa_id uuid not null,
  identifier_hash text not null check (identifier_hash ~ '^[0-9a-f]{64}$'),
  ip_hash text not null check (ip_hash ~ '^[0-9a-f]{64}$'),
  browser_hash text not null check (browser_hash ~ '^[0-9a-f]{64}$'),
  credential_version integer not null check (credential_version >= 0),
  status text not null default 'RESERVED' check (status in ('RESERVED','COMPLETED','ABORTED')),
  native_session_id uuid,
  new_device boolean,
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null default clock_timestamp() + interval '60 seconds'
);
create index eva_patient_auth_pin_logins_user_idx on private.eva_patient_auth_pin_logins(user_id,browser_hash) where status='COMPLETED';

create table private.eva_patient_auth_notices(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  empresa_id uuid not null,
  kind text not null check (kind in ('NEW_DEVICE_LOGIN','PIN_RESET')),
  status text not null default 'QUEUED' check (status in ('QUEUED','SENDING','SENT','FAILED','SKIPPED')),
  outbox_id uuid,
  created_at timestamptz not null default clock_timestamp(),
  finished_at timestamptz
);
create index eva_patient_auth_notices_user_idx on private.eva_patient_auth_notices(user_id,kind,created_at desc);

alter table private.eva_patient_auth_pin_attempts enable row level security;
alter table private.eva_patient_auth_pin_logins enable row level security;
alter table private.eva_patient_auth_notices enable row level security;
revoke all on table private.eva_patient_auth_pin_attempts,private.eva_patient_auth_pin_logins,private.eva_patient_auth_notices
  from public,anon,authenticated,service_role;

-- Security notices are transactional WhatsApp messages on the dedicated
-- patient sender; they get their own outbox source so OTP counts stay exact.
alter table public.message_delivery_outbox drop constraint message_delivery_outbox_source_check;
alter table public.message_delivery_outbox add constraint message_delivery_outbox_source_check check (source = any (array[
  'agent','followup','appointment_reminder','transfer','clinic_activation','seller_distribution','manual',
  'clinic_first_access_otp','clinic_self_registration_otp','patient_auth_security_notice']::text[]));

-- 'open', 'soft' (5 failures in 15 minutes) or 'hard' (10 failures in 24 hours).
-- Only a later SUCCESS or RESET (verified WhatsApp code) clears the counters.
create function private.eva_patient_auth_pin_lock_state(p_identifier_hash text)
returns text language sql stable security definer set search_path='' as $$
  with since as (
    select coalesce(max(a.created_at),'-infinity'::timestamptz) as at from private.eva_patient_auth_pin_attempts a
     where a.identifier_hash=p_identifier_hash and a.outcome in ('SUCCESS','RESET')
  ), failures as (
    select count(*) filter (where a.created_at>now()-interval '24 hours') as day,
           count(*) filter (where a.created_at>now()-interval '15 minutes') as recent
      from private.eva_patient_auth_pin_attempts a, since
     where a.identifier_hash=p_identifier_hash and a.outcome='FAILURE' and a.created_at>since.at
  ) select case when day>=10 then 'hard' when recent>=5 then 'soft' else 'open' end from failures;
$$;
revoke all on function private.eva_patient_auth_pin_lock_state(text) from public,anon,authenticated,service_role;

-- At most one notice of each kind per account every 10 minutes.
create function private.eva_patient_auth_queue_notice(p_user uuid,p_empresa uuid,p_kind text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
  if exists(select 1 from private.eva_patient_auth_notices n where n.user_id=p_user and n.kind=p_kind
    and n.created_at>now()-interval '10 minutes' and n.status<>'FAILED') then return null; end if;
  insert into private.eva_patient_auth_notices(user_id,empresa_id,kind) values(p_user,p_empresa,p_kind) returning id into v_id;
  return v_id;
end; $$;
revoke all on function private.eva_patient_auth_queue_notice(uuid,uuid,text) from public,anon,authenticated,service_role;

create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_identifier text:=regexp_replace(coalesce(p_payload->>'identifier',''),'[^0-9]','','g');
  v_identifier_hash text:=p_payload->>'identifier_hash';
  v_ip text:=p_payload->>'ip_hash';
  v_browser text:=p_payload->>'browser_hash';
  v_secret text:=p_payload->>'pin_secret';
  v_user uuid; v_route record; v_lock text; v_ok boolean:=false; v_legacy boolean:=false; v_had_pin boolean; v_ip_budget integer;
  v_account private.eva_patient_auth_accounts%rowtype;
  v_device private.eva_patient_auth_devices%rowtype;
  v_login private.eva_patient_auth_pin_logins%rowtype;
  v_notice private.eva_patient_auth_notices%rowtype;
  v_result jsonb; v_session uuid; v_new_device boolean; v_notice_id uuid; v_phone text; v_outbox uuid;
  -- Syntactically valid bcrypt value (chr(36) is the dollar sign, kept out of
  -- this dollar-quoted body): unknown accounts pay the same bcrypt cost.
  c_dummy constant text:=chr(36)||'2a'||chr(36)||'10'||chr(36)||'CwTycUXWue0Thq9StjUM0uJ8.5DqkV1vB3m6p0pLz6R5u2nXo1nGa';
begin
  if coalesce(auth.jwt()->>'role','') is distinct from 'service_role' then raise exception 'patient_auth_denied' using errcode='42501'; end if;

  if p_action='verify_complete' then
    v_result:=private.eva_patient_auth_command_pre_account_pin(p_action,p_payload);
    if v_result->>'completed'='true' then
      -- A verified WhatsApp code is the documented way to clear a PIN pause.
      if coalesce(v_identifier_hash,p_payload->>'pin_identifier_hash','') ~ '^[0-9a-f]{64}$'
        and coalesce(v_browser,'') ~ '^[0-9a-f]{64}$' then
        insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,user_id,outcome)
          values(coalesce(v_identifier_hash,p_payload->>'pin_identifier_hash'),repeat('0',64),v_browser,(p_payload->>'user_id')::uuid,'RESET');
      end if;
      v_result:=v_result||jsonb_build_object('pin_configured',exists(select 1 from private.eva_patient_auth_accounts a
        where a.user_id::text=p_payload->>'user_id' and a.pin_hash is not null));
    end if;
    return v_result;
  end if;

  if p_action='session' then
    v_result:=private.eva_patient_auth_command_pre_account_pin(p_action,p_payload);
    if v_result ? 'state' then
      v_result:=v_result||jsonb_build_object('pin_configured',coalesce((v_result->>'pin_configured')::boolean,false)
        or exists(select 1 from private.eva_patient_auth_accounts a where a.user_id::text=v_result->>'user_id' and a.pin_hash is not null));
    end if;
    return v_result;
  end if;

  if p_action not in ('pin_login','pin_login_complete','pin_login_abort','account_pin_prepare','account_pin_set','notice_claim','notice_finish') then
    return private.eva_patient_auth_command_pre_account_pin(p_action,p_payload);
  end if;
  if not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then return '{}'::jsonb; end if;

  if p_action='pin_login' then
    if coalesce(v_identifier_hash,'') !~ '^[0-9a-f]{64}$' or coalesce(v_ip,'') !~ '^[0-9a-f]{64}$'
      or coalesce(v_browser,'') !~ '^[0-9a-f]{64}$' or coalesce(v_secret,'') !~ '^[0-9a-f]{64}$'
      or not coalesce(private.eva_clinic_valid_cpf(v_identifier),false) then return '{}'::jsonb; end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:pin:'||v_identifier_hash,0));
    -- The BFF marks a request whose client IP it could not attribute, and those all
    -- share one digest, so their budget is wider than a single real IP's.
    -- (A CASE inside an IF condition would end the condition at its first THEN.)
    v_ip_budget:=case when p_payload->>'ip_known'='true' then 30 else 300 end;
    if (select count(*) from private.eva_patient_auth_pin_attempts a where a.ip_hash=v_ip and a.outcome='FAILURE'
        and a.created_at>now()-interval '1 hour')>=v_ip_budget then
      insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome) values(v_identifier_hash,v_ip,v_browser,'RATE_LIMITED');
      return jsonb_build_object('state','rate_limited');
    end if;
    v_lock:=private.eva_patient_auth_pin_lock_state(v_identifier_hash);
    if v_lock<>'open' then
      insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome) values(v_identifier_hash,v_ip,v_browser,'LOCKED');
      return jsonb_build_object('state','locked');
    end if;
    v_user:=private.eva_patient_auth_resolve_identifier(v_identifier);
    if v_user is not null and not private.eva_patient_auth_eligible(v_user) then v_user:=null; end if;
    if v_user is not null then
      select * into v_account from private.eva_patient_auth_accounts where user_id=v_user for update;
      if not found or not private.eva_patient_auth_scoped(v_user,v_account.empresa_id) then v_user:=null; end if;
    end if;
    if v_user is not null and v_account.pin_hash is not null then
      v_ok:=extensions.crypt(v_secret,v_account.pin_hash)=v_account.pin_hash;
    elsif v_user is not null and coalesce(p_payload->>'token_hash','') ~ '^[0-9a-f]{64}$'
      and coalesce(p_payload->>'legacy_pin_hash','') ~ '^[0-9a-f]{64}$' then
      -- Device PIN created before this release: accepted only on that same
      -- live trusted browser, then upgraded to the account PIN when allowed.
      perform extensions.crypt(v_secret,c_dummy);
      select * into v_device from private.eva_patient_auth_devices d where d.token_hash=p_payload->>'token_hash' and d.user_id=v_user for update;
      v_ok:=found and v_device.pin_hash is not null and v_device.pin_hash=p_payload->>'legacy_pin_hash';
      v_legacy:=v_ok;
    else
      perform extensions.crypt(v_secret,c_dummy);
    end if;
    if not v_ok then
      insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,user_id,empresa_id,outcome)
        values(v_identifier_hash,v_ip,v_browser,v_user,v_account.empresa_id,'FAILURE');
      return '{}'::jsonb;
    end if;
    insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,user_id,empresa_id,outcome)
      values(v_identifier_hash,v_ip,v_browser,v_user,v_account.empresa_id,'SUCCESS');
    if v_legacy and p_payload->>'upgrade_allowed'='true' then
      update private.eva_patient_auth_accounts set pin_hash=extensions.crypt(v_secret,extensions.gen_salt('bf',10)),
        pin_set_at=clock_timestamp(),pin_version=pin_version+1 where user_id=v_user returning * into v_account;
      perform private.eva_patient_auth_record(v_user,v_account.empresa_id,'account_pin_upgraded',v_device.native_session_id,v_account.pin_version);
    end if;
    -- The same browser with a live native session is simply unlocked.
    if coalesce(p_payload->>'token_hash','') ~ '^[0-9a-f]{64}$' then
      if not v_legacy then
        select * into v_device from private.eva_patient_auth_devices d where d.token_hash=p_payload->>'token_hash' and d.user_id=v_user for update;
      end if;
      if v_device.token_hash is not null and v_device.revoked_at is null and v_device.expires_at>now()
        and v_device.ciphertext is not null
        and exists(select 1 from auth.sessions s where s.id=v_device.native_session_id and s.user_id=v_user
          and (s.not_after is null or s.not_after>now())) then
        update private.eva_patient_auth_devices set unlocked_until=greatest(unlocked_until,now()+interval '15 minutes'),
          failed_pin_attempts=0,version=version+1 where token_hash=v_device.token_hash;
        perform private.eva_patient_auth_record(v_user,v_account.empresa_id,'pin_unlocked',v_device.native_session_id,v_device.version+1);
        return jsonb_build_object('completed',true,'mode','unlocked','unlocked_until',greatest(v_device.unlocked_until,now()+interval '15 minutes'));
      end if;
    end if;
    if v_account.pin_hash is null then return '{}'::jsonb; end if;
    select regexp_replace(u.phone,'[^0-9]','','g') into v_phone from auth.users u where u.id=v_user;
    insert into private.eva_patient_auth_pin_logins(user_id,empresa_id,identifier_hash,ip_hash,browser_hash,credential_version)
      values(v_user,v_account.empresa_id,v_identifier_hash,v_ip,v_browser,v_account.native_credential_version) returning * into v_login;
    return jsonb_build_object('mode','session','login_id',v_login.id,'lease',v_login.lease,'user_id',v_user,
      'phone','+'||v_phone,'credential_version',v_account.native_credential_version);
  end if;

  if p_action in ('pin_login_complete','pin_login_abort') then
    select * into v_login from private.eva_patient_auth_pin_logins where id::text=p_payload->>'login_id' for update;
    if not found or v_login.status<>'RESERVED' or v_login.lease::text is distinct from p_payload->>'lease'
      or v_login.browser_hash is distinct from v_browser then return '{}'::jsonb; end if;
    if p_action='pin_login_abort' then
      update private.eva_patient_auth_pin_logins set status='ABORTED' where id=v_login.id;
      return '{}'::jsonb;
    end if;
    select * into v_account from private.eva_patient_auth_accounts where user_id=v_login.user_id for update;
    v_session:=(p_payload->>'native_session_id')::uuid;
    if v_login.expires_at<=clock_timestamp() or v_account.pin_hash is null
      or not private.eva_patient_auth_eligible(v_login.user_id) or not private.eva_patient_auth_scoped(v_login.user_id,v_account.empresa_id)
      or (p_payload->>'credential_version')::integer is distinct from greatest(v_login.credential_version,1)
      or (v_login.credential_version>0 and v_account.native_credential_version<>v_login.credential_version)
      or not exists(select 1 from auth.sessions s join auth.mfa_amr_claims amr on amr.session_id=s.id
        where s.id=v_session and s.user_id=v_login.user_id and s.created_at>=v_login.created_at-interval '5 seconds'
          and (s.not_after is null or s.not_after>now()) and amr.authentication_method='password'
          and amr.created_at>=v_login.created_at-interval '5 seconds')
      or exists(select 1 from private.eva_patient_auth_devices d where d.native_session_id=v_session)
      or coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'proof_hash','') !~ '^[0-9a-f]{64}$'
      or coalesce(p_payload->>'ciphertext','') not like 'v1.%' or length(p_payload->>'ciphertext')>12000
      or exists(select 1 from private.eva_patient_auth_devices d where d.token_hash=p_payload->>'device_hash') then
      update private.eva_patient_auth_pin_logins set status='ABORTED' where id=v_login.id;
      return '{}'::jsonb;
    end if;
    if v_account.native_credential_version=0 then
      update private.eva_patient_auth_accounts set native_credential_version=1 where user_id=v_login.user_id;
    end if;
    update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,unlocked_until=now(),version=version+1
      where token_hash=p_payload->>'previous_device_hash' and user_id=v_login.user_id and revoked_at is null;
    -- Not OTP-proven: this device may not set or reset the PIN by itself.
    insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,otp_verified_at)
      values(p_payload->>'device_hash',v_login.user_id,v_session,p_payload->>'proof_hash',p_payload->>'ciphertext','epoch'::timestamptz);
    v_new_device:=not exists(select 1 from private.eva_patient_auth_challenges c where c.user_id=v_login.user_id
        and c.browser_hash=v_login.browser_hash and c.status='CONSUMED')
      and not exists(select 1 from private.eva_patient_auth_pin_logins l where l.user_id=v_login.user_id
        and l.browser_hash=v_login.browser_hash and l.status='COMPLETED');
    update private.eva_patient_auth_pin_logins set status='COMPLETED',native_session_id=v_session,new_device=v_new_device where id=v_login.id;
    perform private.eva_patient_auth_record(v_login.user_id,v_account.empresa_id,'pin_login',v_login.id,1);
    if v_new_device then v_notice_id:=private.eva_patient_auth_queue_notice(v_login.user_id,v_account.empresa_id,'NEW_DEVICE_LOGIN'); end if;
    return jsonb_build_object('completed',true,'unlocked_until',now()+interval '15 minutes','new_device',v_new_device)
      ||case when v_notice_id is null then '{}'::jsonb else jsonb_build_object('notice_id',v_notice_id) end;
  end if;

  if p_action in ('account_pin_prepare','account_pin_set') then
    select user_id into v_user from private.eva_patient_auth_devices where token_hash=p_payload->>'token_hash';
    if v_user is null then return '{}'::jsonb; end if;
    select * into v_account from private.eva_patient_auth_accounts where user_id=v_user for update;
    select * into v_device from private.eva_patient_auth_devices where token_hash=p_payload->>'token_hash' for update;
    -- Creating or replacing the PIN needs a WhatsApp code on this device in
    -- the last 10 minutes, exactly like the previous device PIN.
    if not found or v_device.revoked_at is not null or v_device.expires_at<=now() or v_device.unlocked_until<=now()
      or v_device.otp_verified_at<=now()-interval '10 minutes'
      or not private.eva_patient_auth_eligible(v_user) or not private.eva_patient_auth_scoped(v_user,v_account.empresa_id)
      -- Rotating the credential may already have ended the old session, so
      -- only the prepare step (which issues the 60-second lease) checks it.
      or (p_action='account_pin_prepare' and not exists(select 1 from auth.sessions s
        where s.id=v_device.native_session_id and s.user_id=v_user and (s.not_after is null or s.not_after>now()))) then
      return '{}'::jsonb;
    end if;
    if p_action='account_pin_prepare' then
      update private.eva_patient_auth_accounts set pin_change_lease=gen_random_uuid(),pin_change_lease_at=clock_timestamp()
        where user_id=v_user returning * into v_account;
      select regexp_replace(u.phone,'[^0-9]','','g') into v_phone from auth.users u where u.id=v_user;
      return jsonb_build_object('lease',v_account.pin_change_lease,'user_id',v_user,'phone','+'||v_phone,
        'had_pin',v_account.pin_hash is not null,'credential_version',v_account.native_credential_version+1);
    end if;
    v_session:=(p_payload->>'native_session_id')::uuid;
    if v_account.pin_change_lease is null or v_account.pin_change_lease::text is distinct from p_payload->>'lease'
      or v_account.pin_change_lease_at<=clock_timestamp()-interval '60 seconds'
      or coalesce(v_secret,'') !~ '^[0-9a-f]{64}$'
      or (p_payload->>'credential_version')::integer is distinct from v_account.native_credential_version+1
      or not exists(select 1 from auth.sessions s join auth.mfa_amr_claims amr on amr.session_id=s.id
        where s.id=v_session and s.user_id=v_user and s.created_at>=v_account.pin_change_lease_at-interval '5 seconds'
          and (s.not_after is null or s.not_after>now()) and amr.authentication_method='password'
          and amr.created_at>=v_account.pin_change_lease_at-interval '5 seconds')
      or exists(select 1 from private.eva_patient_auth_devices d where d.native_session_id=v_session)
      or coalesce(p_payload->>'ciphertext','') not like 'v1.%' or length(p_payload->>'ciphertext')>12000 then return '{}'::jsonb; end if;
    v_had_pin:=v_account.pin_hash is not null;
    update private.eva_patient_auth_accounts set pin_hash=extensions.crypt(v_secret,extensions.gen_salt('bf',10)),pin_set_at=clock_timestamp(),
      pin_version=pin_version+1,native_credential_version=native_credential_version+1,pin_change_lease=null,pin_change_lease_at=null,
      failed_pin_attempts=0 where user_id=v_user returning * into v_account;
    -- The rotated native credential already ends other native sessions in
    -- Auth, and their device rows are revoked too. This browser moves to the new
    -- session and spends its OTP proof, so one code changes the PIN once.
    update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,pin_hash=null,unlocked_until=now(),version=version+1
      where user_id=v_user and token_hash<>v_device.token_hash and revoked_at is null;
    update private.eva_patient_auth_devices set native_session_id=v_session,ciphertext=p_payload->>'ciphertext',pin_hash=null,
      otp_verified_at='epoch'::timestamptz,failed_pin_attempts=0,unlocked_until=now()+interval '15 minutes',
      refresh_lease=null,refresh_lease_until=null,version=version+1 where token_hash=v_device.token_hash;
    perform private.eva_patient_auth_record(v_user,v_account.empresa_id,case when v_had_pin then 'account_pin_reset' else 'account_pin_set' end,
      v_user,v_account.pin_version);
    if v_had_pin then v_notice_id:=private.eva_patient_auth_queue_notice(v_user,v_account.empresa_id,'PIN_RESET'); end if;
    return jsonb_build_object('completed',true,'reset',v_had_pin,'unlocked_until',now()+interval '15 minutes')
      ||case when v_notice_id is null then '{}'::jsonb else jsonb_build_object('notice_id',v_notice_id) end;
  end if;

  if p_action='notice_claim' then
    select * into v_notice from private.eva_patient_auth_notices where id::text=p_payload->>'notice_id' for update;
    if not found or v_notice.status<>'QUEUED' then return '{}'::jsonb; end if;
    if v_notice.created_at<=now()-interval '1 hour' then
      update private.eva_patient_auth_notices set status='SKIPPED',finished_at=now() where id=v_notice.id;
      return '{}'::jsonb;
    end if;
    select r.* into v_route from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
      where r.empresa_id=v_notice.empresa_id and cfg.metadata->>'patientRegistrationDeviceId'=r.device_id::text
        and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    select regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') into v_phone from auth.users u
      where u.id=v_notice.user_id and u.phone_confirmed_at is not null and coalesce(u.banned_until,now()-interval '1 second')<now();
    if v_route.device_id is null or coalesce(v_phone,'') !~ '^[0-9]{10,15}$' then
      update private.eva_patient_auth_notices set status='SKIPPED',finished_at=now() where id=v_notice.id;
      return '{}'::jsonb;
    end if;
    insert into public.message_delivery_outbox(conversation_id,device_id,source,idempotency_key,content,status,attempt_count,last_attempt_at)
      values(null,v_route.device_id,'patient_auth_security_notice','patient-auth-notice:'||v_notice.id,
        case v_notice.kind when 'PIN_RESET' then 'Aviso de troca de PIN do Portal MobiMedical' else 'Aviso de novo acesso ao Portal MobiMedical' end,
        'sending',1,now()) returning id into v_outbox;
    update private.eva_patient_auth_notices set status='SENDING',outbox_id=v_outbox where id=v_notice.id;
    return jsonb_build_object('device_id',v_route.device_id,'instance_name',v_route.instance_name,'api_url',v_route.api_url,
      'phone','+'||v_phone,'kind',v_notice.kind,'created_at',v_notice.created_at);
  end if;

  if p_action='notice_finish' then
    select * into v_notice from private.eva_patient_auth_notices where id::text=p_payload->>'notice_id' for update;
    if not found or v_notice.status<>'SENDING' then return '{}'::jsonb; end if;
    update public.message_delivery_outbox set status=case when p_payload->>'confirmed'='true' then 'sent' else 'delivery_unknown' end,
      provider_message_id=case when p_payload->>'confirmed'='true' then left(p_payload->>'message_id',200) end,
      sent_at=case when p_payload->>'confirmed'='true' then now() end,updated_at=now()
      where id=v_notice.outbox_id and status='sending';
    update private.eva_patient_auth_notices set status=case when p_payload->>'confirmed'='true' then 'SENT' else 'FAILED' end,finished_at=now()
      where id=v_notice.id;
    return jsonb_build_object('completed',true);
  end if;
  return '{}'::jsonb;
end; $$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;

notify pgrst,'reload schema';
commit;
