begin;

-- Patient self-registration creates an EVA account only. It intentionally does
-- not create a CRM record, clinic link, plan, entitlement, or clinical visit.
-- Raw CPF is validated in the request but never stored in the challenge. The
-- Edge Function supplies purpose-separated HMAC-SHA256 keys for rate limiting
-- and duplicate checks; name and phone remain private only until expiry or
-- successful account binding so the existing WhatsApp worker can deliver OTP.

create table private.eva_patient_self_registration_challenges (
  id uuid primary key,
  challenge_sha256 text not null unique check (challenge_sha256 ~ '^[0-9a-f]{64}$'),
  full_name text,
  phone text,
  -- CPF is an unverified claim at signup. Its keyed digest is transient rate-
  -- limiting data only; it is never a canonical patient identity.
  cpf_key_hash text check (cpf_key_hash is null or cpf_key_hash ~ '^[0-9a-f]{64}$'),
  phone_key_hash text not null check (phone_key_hash ~ '^[0-9a-f]{64}$'),
  request_ip_hash text not null check (request_ip_hash ~ '^[0-9a-f]{64}$'),
  consent_version text not null check (consent_version = 'portal-patient-registration-v1'),
  status text not null default 'PENDING_DELIVERY'
    check (status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED','COMPLETED','REJECTED','EXPIRED','REVOKED')),
  otp_sha256 text check (otp_sha256 is null or otp_sha256 ~ '^[0-9a-f]{64}$'),
  verification_attempts integer not null default 0 check (verification_attempts between 0 and 5),
  delivery_generation integer not null default 0 check (delivery_generation between 0 and 3),
  route_empresa_id uuid references public.crm_empresas(id) on delete set null,
  route_agent_id uuid references public.agents(id) on delete set null,
  device_id uuid references public.devices(id) on delete set null,
  delivery_outbox_id uuid references public.message_delivery_outbox(id) on delete set null,
  bound_user_id uuid references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '10 minutes'),
  otp_issued_at timestamptz,
  otp_delivered_at timestamptz,
  verified_at timestamptz,
  completed_at timestamptz,
  scrubbed_at timestamptz,
  updated_at timestamptz not null default now(),
  check ((status = 'COMPLETED') = (completed_at is not null)),
  check ((status = 'COMPLETED') = (bound_user_id is not null)),
  check ((status in ('COMPLETED','EXPIRED','REJECTED','REVOKED')) or (full_name is not null and phone is not null))
);

create index eva_patient_self_registration_challenges_worker_idx
  on private.eva_patient_self_registration_challenges (created_at, expires_at)
  where status in ('PENDING_DELIVERY','OTP_ISSUED');
create index eva_patient_self_registration_challenges_cpf_rate_idx
  on private.eva_patient_self_registration_challenges (cpf_key_hash, created_at desc);
create index eva_patient_self_registration_challenges_phone_rate_idx
  on private.eva_patient_self_registration_challenges (phone_key_hash, created_at desc);
create index eva_patient_self_registration_challenges_ip_rate_idx
  on private.eva_patient_self_registration_challenges (request_ip_hash, created_at desc);
create unique index eva_patient_self_registration_one_live_phone_idx
  on private.eva_patient_self_registration_challenges (phone_key_hash)
  where status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED');
create table private.eva_patient_self_registration_consents (
  challenge_id uuid primary key references private.eva_patient_self_registration_challenges(id) on delete restrict,
  user_id uuid references auth.users(id) on delete restrict,
  consent_version text not null check (consent_version = 'portal-patient-registration-v1'),
  channel text not null default 'PATIENT_PORTAL' check (channel = 'PATIENT_PORTAL'),
  accepted_at timestamptz not null default now(),
  completed_at timestamptz,
  request_ip_hash text not null check (request_ip_hash ~ '^[0-9a-f]{64}$'),
  check (completed_at is null or user_id is not null)
);

alter table private.eva_patient_self_registration_challenges enable row level security;
alter table private.eva_patient_self_registration_consents enable row level security;
revoke all on private.eva_patient_self_registration_challenges from public, anon, authenticated, service_role;
revoke all on private.eva_patient_self_registration_consents from public, anon, authenticated, service_role;

-- Keep the existing outbox allowlist intact while allowing the narrowly scoped
-- registration OTP source. Delivery remains in the existing worker; tokens are
-- resolved there using get_device_credentials_for_service(device_id).
alter table public.message_delivery_outbox
  drop constraint if exists message_delivery_outbox_source_check;
alter table public.message_delivery_outbox
  add constraint message_delivery_outbox_source_check check (source in
    ('agent','followup','appointment_reminder','transfer','clinic_activation',
     'seller_distribution','manual','clinic_first_access_otp','clinic_self_registration_otp'));

create or replace function private.eva_patient_self_registration_active_route()
returns table(empresa_id uuid,agent_id uuid,device_id uuid,provider text,api_url text,instance_name text)
language sql
stable
security definer
set search_path = ''
as $$
  with routes as (
    select config.empresa_id,agent.id agent_id,device.id device_id,
           device.provider::text provider,device.api_url,device.instance_name
      from public.eva_clinic_product_config config
      join public.eva_products product
        on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
      join public.agents agent
        on agent.id=config.default_agent_id and agent.empresa_id=config.empresa_id
       and agent.type='receptive' and agent.status='active'
      join public.agent_devices binding
        on binding.agent_id=agent.id and binding.lifecycle='active'
      join public.devices device
        on device.id=binding.device_id and device.status='connected' and device.provider='uazapi'
      join public.device_empresa_assignments assignment
        on assignment.device_id=device.id and assignment.empresa_id=config.empresa_id
       and assignment.released_at is null
     where config.provider_key='MOBIMEDICAL' and config.enabled and config.effect_mode='ACTIVE'
  )
  select route.empresa_id,route.agent_id,route.device_id,route.provider,route.api_url,route.instance_name
    from routes route
   where (select count(*) from routes)=1;
$$;
revoke all on function private.eva_patient_self_registration_active_route()
  from public, anon, authenticated, service_role;

create or replace function public.eva_patient_self_registration_request(
  p_challenge_id uuid,
  p_challenge_sha256 text,
  p_full_name text,
  p_cpf_digits text,
  p_phone text,
  p_consent_version text,
  p_cpf_key_hash text,
  p_phone_key_hash text,
  p_request_ip_hash text,
  p_resend boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := regexp_replace(btrim(coalesce(p_full_name,'')), '\s+', ' ', 'g');
  v_cpf text := regexp_replace(coalesce(p_cpf_digits,''), '[^0-9]', '', 'g');
  v_phone text := regexp_replace(coalesce(p_phone,''), '[^0-9]', '', 'g');
  v_existing_count integer;
  v_status text := 'PENDING_DELIVERY';
  v_challenge_hash text := lower(coalesce(p_challenge_sha256,''));
  v_cpf_hash text := lower(coalesce(p_cpf_key_hash,''));
  v_phone_hash text := lower(coalesce(p_phone_key_hash,''));
  v_ip_hash text := lower(coalesce(p_request_ip_hash,''));
  v_old private.eva_patient_self_registration_challenges%rowtype;
  v_active private.eva_patient_self_registration_challenges%rowtype;
  v_active_count integer;
  v_route record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_self_registration_request_denied' using errcode = '42501';
  end if;
  if p_challenge_id is null
    or v_challenge_hash !~ '^[0-9a-f]{64}$'
    or v_cpf_hash !~ '^[0-9a-f]{64}$'
    or v_phone_hash !~ '^[0-9a-f]{64}$'
    or v_ip_hash !~ '^[0-9a-f]{64}$'
    or p_consent_version is distinct from 'portal-patient-registration-v1'
    or char_length(v_name) not between 3 and 160
    or v_name !~ '[[:alpha:]]'
    or char_length(v_phone) not between 10 and 15
    or not private.eva_clinic_valid_cpf(v_cpf) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:cpf:'||v_cpf_hash,0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:phone:'||v_phone_hash,0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:ip:'||v_ip_hash,0));
  perform public.eva_patient_self_registration_expire_and_scrub(200);

  select * into v_old from private.eva_patient_self_registration_challenges where id=p_challenge_id for update;
  if found then
    if v_old.challenge_sha256 = v_challenge_hash
       and v_old.cpf_key_hash=v_cpf_hash and v_old.phone_key_hash=v_phone_hash
       and v_old.consent_version=p_consent_version and v_old.expires_at>now() then
      if not coalesce(p_resend,false)
         and v_old.status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED') then
        return jsonb_build_object('outcome','ACCEPTED','challenge_id',p_challenge_id);
      end if;
      if p_resend and v_old.status='OTP_DELIVERED'
         and v_old.otp_delivered_at is not null
         and v_old.otp_delivered_at<=now()-interval '60 seconds'
         and v_old.delivery_generation<3 then
        select * into v_route from private.eva_patient_self_registration_active_route();
        if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
        update private.eva_patient_self_registration_challenges
           set status='PENDING_DELIVERY',otp_sha256=null,otp_delivered_at=null,
               delivery_outbox_id=null,route_empresa_id=v_route.empresa_id,
               route_agent_id=v_route.agent_id,device_id=v_route.device_id,updated_at=now()
         where id=p_challenge_id;
        return jsonb_build_object('outcome','ACCEPTED','challenge_id',p_challenge_id,'resend',true);
      end if;
      return jsonb_build_object('outcome','UNAVAILABLE');
    end if;
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;

  -- Expired challenges cease to occupy a unique active key and no longer
  -- retain the temporary name, phone, OTP, or delivery route.
  update private.eva_patient_self_registration_challenges challenge
     set status='EXPIRED',full_name=null,phone=null,otp_sha256=null,device_id=null,
         route_empresa_id=null,route_agent_id=null,scrubbed_at=coalesce(scrubbed_at,now()),updated_at=now()
   where challenge.expires_at<=now()
     and challenge.status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED')
     and challenge.phone_key_hash=v_phone_hash;

  select count(*) into v_active_count
    from private.eva_patient_self_registration_challenges challenge
   where challenge.status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED')
     and challenge.expires_at>now()
     and challenge.phone_key_hash=v_phone_hash;
  if v_active_count>0 then
    select * into v_active
      from private.eva_patient_self_registration_challenges challenge
     where challenge.status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED')
       and challenge.expires_at>now()
       and challenge.cpf_key_hash=v_cpf_hash
       and challenge.phone_key_hash=v_phone_hash
       and challenge.full_name=v_name
       and challenge.consent_version=p_consent_version
     for update;
    if found then
      if not coalesce(p_resend,false) then
        return jsonb_build_object('outcome','ACCEPTED','challenge_id',v_active.id);
      end if;
      if v_active.status<>'OTP_DELIVERED'
         or v_active.otp_delivered_at is null
         or v_active.otp_delivered_at>now()-interval '60 seconds'
         or v_active.delivery_generation>=3 then
        return jsonb_build_object('outcome','UNAVAILABLE');
      end if;
      select * into v_route from private.eva_patient_self_registration_active_route();
      if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
      update private.eva_patient_self_registration_challenges
         set status='PENDING_DELIVERY',otp_sha256=null,otp_delivered_at=null,
             delivery_outbox_id=null,route_empresa_id=v_route.empresa_id,
             route_agent_id=v_route.agent_id,device_id=v_route.device_id,updated_at=now()
       where id=v_active.id;
      return jsonb_build_object('outcome','ACCEPTED','challenge_id',v_active.id,'resend',true);
    end if;
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if coalesce(p_resend,false) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;

  if (select count(*) from private.eva_patient_self_registration_challenges c
       where c.request_ip_hash=v_ip_hash and c.created_at>now()-interval '1 hour') >= 10
     or (select count(*) from private.eva_patient_self_registration_challenges c
       where c.cpf_key_hash=v_cpf_hash and c.created_at>now()-interval '1 hour') >= 3
     or (select count(*) from private.eva_patient_self_registration_challenges c
       where c.phone_key_hash=v_phone_hash and c.created_at>now()-interval '1 hour') >= 3 then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;

  -- Count only; never choose a matching account with LIMIT 1. A verified
  -- phone may identify an existing portal account; an unverified CPF claim
  -- cannot block or attach itself to another person's account.
  select count(*) into v_existing_count
    from public.eva_identity_profiles identity
   where regexp_replace(coalesce(identity.phone,''),'[^0-9]','','g')=v_phone;
  if v_existing_count > 0
    or exists(select 1 from auth.users auth_user
       where regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=v_phone) then
    v_status := 'REJECTED';
  end if;

  select * into v_route from private.eva_patient_self_registration_active_route();
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;

  insert into private.eva_patient_self_registration_challenges(
    id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,
    request_ip_hash,consent_version,status,expires_at,route_empresa_id,route_agent_id,device_id
  ) values (
    p_challenge_id,v_challenge_hash,v_name,v_phone,v_cpf_hash,v_phone_hash,
    v_ip_hash,p_consent_version,v_status,now()+interval '10 minutes',
    v_route.empresa_id,v_route.agent_id,v_route.device_id
  );

  insert into private.eva_patient_self_registration_consents(
    challenge_id,consent_version,channel,request_ip_hash
  ) values(p_challenge_id,p_consent_version,'PATIENT_PORTAL',v_ip_hash);

  if v_status<>'PENDING_DELIVERY' then
    update private.eva_patient_self_registration_challenges
       set full_name=null,phone=null,route_empresa_id=null,route_agent_id=null,device_id=null,
           scrubbed_at=now(),updated_at=now()
     where id=p_challenge_id;
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  return jsonb_build_object('outcome','ACCEPTED','challenge_id',p_challenge_id);
end;
$$;

create or replace function public.eva_patient_self_registration_otp_candidates(p_limit integer)
returns setof jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare r record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_self_registration_otp_candidates_denied' using errcode = '42501';
  end if;
  perform public.eva_patient_self_registration_expire_and_scrub(200);
  for r in
    select challenge.id as challenge_id,challenge.phone,challenge.full_name,
           challenge.delivery_generation,challenge.status,
           route.device_id,route.provider,route.api_url,route.instance_name,
           coalesce(challenge.delivery_outbox_id,(select outbox.id from public.message_delivery_outbox outbox
             where outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text
               and outbox.source='clinic_self_registration_otp'
               and outbox.device_id=challenge.device_id
               and outbox.status='pending')) as recovery_outbox_id,
           (challenge.status='OTP_ISSUED' and challenge.delivery_outbox_id is not null
             and exists(select 1 from public.message_delivery_outbox outbox
               where outbox.id=challenge.delivery_outbox_id
                 and outbox.source='clinic_self_registration_otp'
                 and outbox.device_id=challenge.device_id and outbox.status='sent'
                 and outbox.provider_message_id is not null
                 and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text)) as reconcile_delivered,
           (challenge.status='OTP_ISSUED' and challenge.delivery_outbox_id is not null
             and challenge.updated_at<=now()-interval '60 seconds'
             and exists(select 1 from public.message_delivery_outbox outbox
               where outbox.id=challenge.delivery_outbox_id
                 and outbox.source='clinic_self_registration_otp'
                 and outbox.device_id=challenge.device_id and outbox.status='pending'
                 and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text)) as recover_pending
      from private.eva_patient_self_registration_challenges challenge
      join private.eva_patient_self_registration_active_route() route
        on route.empresa_id=challenge.route_empresa_id
       and route.agent_id=challenge.route_agent_id
       and route.device_id=challenge.device_id
     where challenge.status in ('PENDING_DELIVERY','OTP_ISSUED')
       and challenge.expires_at>now()
       and challenge.full_name is not null and challenge.phone is not null
       and ((challenge.status='PENDING_DELIVERY' and challenge.delivery_generation<3)
         or (challenge.status='OTP_ISSUED'
           and challenge.delivery_outbox_id is not null
           and exists(select 1 from public.message_delivery_outbox outbox
             where outbox.id=challenge.delivery_outbox_id
               and outbox.source='clinic_self_registration_otp'
               and outbox.device_id=challenge.device_id and outbox.status='sent'
               and outbox.provider_message_id is not null
               and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text))
         or (challenge.status='OTP_ISSUED'
           and challenge.delivery_outbox_id is not null
           and challenge.updated_at<=now()-interval '60 seconds'
           and challenge.delivery_generation<3
           and exists(select 1 from public.message_delivery_outbox outbox
             where outbox.id=challenge.delivery_outbox_id
               and outbox.source='clinic_self_registration_otp'
               and outbox.device_id=challenge.device_id and outbox.status='pending'
               and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text))
         or (challenge.status='OTP_ISSUED'
           and challenge.delivery_outbox_id is null
           and challenge.otp_issued_at<=now()-interval '60 seconds'
           and not exists(select 1 from public.message_delivery_outbox outbox
             where outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text
               and outbox.source='clinic_self_registration_otp'
               and outbox.status in ('sending','sent','delivery_unknown'))))
     order by challenge.created_at
     limit greatest(1,least(coalesce(p_limit,10),50))
     for update of challenge skip locked
  loop
    return next jsonb_build_object(
      'challenge_id',r.challenge_id,'phone',r.phone,'full_name',r.full_name,
      'delivery_generation',case when r.status='OTP_ISSUED' then r.delivery_generation-1 else r.delivery_generation end,
      'recovery',r.status='OTP_ISSUED','reconcile_delivered',coalesce(r.reconcile_delivered,false),
      'recover_pending',coalesce(r.recover_pending,false),
      'outbox_id',r.recovery_outbox_id,'device_id',r.device_id,
      'provider',r.provider,'api_url',r.api_url,'instance_name',r.instance_name,
      'purpose','PATIENT_SELF_REGISTRATION'
    );
  end loop;
end;
$$;

create or replace function public.eva_patient_self_registration_otp_issue(
  p_challenge_id uuid,p_otp_sha256 text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c private.eva_patient_self_registration_challenges%rowtype;
  v_generation integer;
  v_outbox_id uuid;
  v_outbox_count integer;
begin
  if auth.role() is distinct from 'service_role' or p_otp_sha256 is null or p_otp_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'patient_self_registration_otp_issue_denied' using errcode='42501';
  end if;
  select * into c from private.eva_patient_self_registration_challenges
   where id=p_challenge_id for update;
  if not found or c.expires_at<=now() or c.device_id is null
     or c.status not in ('PENDING_DELIVERY','OTP_ISSUED') then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if not exists(select 1 from private.eva_patient_self_registration_active_route() route
       where route.empresa_id=c.route_empresa_id and route.agent_id=c.route_agent_id
         and route.device_id=c.device_id) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if c.status='OTP_ISSUED' then
    if c.delivery_outbox_id is not null or c.otp_issued_at is null
       or c.otp_issued_at>now()-interval '60 seconds' then
      return jsonb_build_object('outcome','UNAVAILABLE');
    end if;
    select count(*) into v_outbox_count
      from public.message_delivery_outbox outbox
     where outbox.idempotency_key='patient-self-registration:'||p_challenge_id::text||':'||c.delivery_generation::text
       and outbox.source='clinic_self_registration_otp' and outbox.device_id=c.device_id;
    if v_outbox_count>1 or exists(select 1 from public.message_delivery_outbox outbox
       where outbox.idempotency_key='patient-self-registration:'||p_challenge_id::text||':'||c.delivery_generation::text
         and outbox.source='clinic_self_registration_otp' and outbox.device_id=c.device_id
         and outbox.status<>'pending') then
      return jsonb_build_object('outcome','UNAVAILABLE');
    end if;
    select outbox.id into v_outbox_id from public.message_delivery_outbox outbox
     where outbox.idempotency_key='patient-self-registration:'||p_challenge_id::text||':'||c.delivery_generation::text
       and outbox.source='clinic_self_registration_otp' and outbox.device_id=c.device_id
       and outbox.status='pending';
    if v_outbox_id is not null then
      v_generation:=c.delivery_generation;
    else
      if c.delivery_generation>=3 then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
      v_generation:=c.delivery_generation+1;
    end if;
  else
    if c.delivery_generation>=3 then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
    v_generation:=c.delivery_generation+1;
  end if;
  update private.eva_patient_self_registration_challenges
     set otp_sha256=lower(p_otp_sha256),status='OTP_ISSUED',
         delivery_generation=v_generation,otp_issued_at=now(),
         otp_delivered_at=null,delivery_outbox_id=null,
         expires_at=now()+interval '10 minutes',updated_at=now()
   where id=p_challenge_id;
  return jsonb_build_object('outcome','READY','challenge_id',p_challenge_id,
    'delivery_generation',v_generation,'outbox_id',v_outbox_id,
    'idempotency_key','patient-self-registration:'||p_challenge_id::text||':'||v_generation::text);
end;
$$;

create or replace function public.eva_patient_self_registration_otp_claim_outbox(
  p_challenge_id uuid,p_outbox_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' or p_challenge_id is null or p_outbox_id is null then
    raise exception 'patient_self_registration_otp_claim_denied' using errcode='42501';
  end if;
  if exists(select 1 from private.eva_patient_self_registration_challenges challenge
      join public.message_delivery_outbox outbox on outbox.id=p_outbox_id
     where challenge.id=p_challenge_id and challenge.status='OTP_ISSUED'
       and challenge.expires_at>now() and challenge.otp_sha256 is not null
       and challenge.delivery_outbox_id=p_outbox_id
       and outbox.device_id=challenge.device_id
       and outbox.source='clinic_self_registration_otp' and outbox.status='pending'
       and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text) then
    return jsonb_build_object('outcome','READY','replayed',true);
  end if;
  update private.eva_patient_self_registration_challenges challenge
     set delivery_outbox_id=p_outbox_id,updated_at=now()
   where challenge.id=p_challenge_id and challenge.status='OTP_ISSUED'
     and challenge.expires_at>now() and challenge.otp_sha256 is not null
     and challenge.delivery_outbox_id is null
     and exists(select 1 from public.message_delivery_outbox outbox
       where outbox.id=p_outbox_id and outbox.device_id=challenge.device_id
         and outbox.source='clinic_self_registration_otp' and outbox.status='pending'
         and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text);
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  return jsonb_build_object('outcome','READY');
end;
$$;

create or replace function public.eva_patient_self_registration_otp_recover_pending(
  p_challenge_id uuid,p_otp_sha256 text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c private.eva_patient_self_registration_challenges%rowtype;
  v_new_generation integer;
  v_old_outbox public.message_delivery_outbox%rowtype;
  v_new_outbox_id uuid;
begin
  if auth.role() is distinct from 'service_role' or p_challenge_id is null
     or p_otp_sha256 is null or p_otp_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'patient_self_registration_otp_recovery_denied' using errcode='42501';
  end if;
  select * into c from private.eva_patient_self_registration_challenges
   where id=p_challenge_id for update;
  if not found or c.status<>'OTP_ISSUED' or c.expires_at<=now()
     or c.updated_at>now()-interval '60 seconds' or c.delivery_generation>=3
     or c.delivery_outbox_id is null or c.device_id is null
     or c.otp_sha256 is null or c.phone is null then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if not exists(select 1 from private.eva_patient_self_registration_active_route() route
       where route.empresa_id=c.route_empresa_id and route.agent_id=c.route_agent_id
         and route.device_id=c.device_id) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  select * into v_old_outbox from public.message_delivery_outbox outbox
   where outbox.id=c.delivery_outbox_id for update;
  if not found or v_old_outbox.device_id<>c.device_id
     or v_old_outbox.source<>'clinic_self_registration_otp'
     or v_old_outbox.status<>'pending'
     or v_old_outbox.idempotency_key<>'patient-self-registration:'||c.id::text||':'||c.delivery_generation::text then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;

  v_new_generation:=c.delivery_generation+1;
  update public.message_delivery_outbox
     set status='cancelled',provider_category='registration',
         provider_code='otp_recovery_before_send',
         last_error='A fila pendente foi substituída antes do envio.',updated_at=now()
   where id=c.delivery_outbox_id and status='pending';
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  insert into public.message_delivery_outbox(
    conversation_id,device_id,source,idempotency_key,content,status
  ) values(
    null,c.device_id,'clinic_self_registration_otp',
    'patient-self-registration:'||c.id::text||':'||v_new_generation::text,
    'Código de cadastro do Portal MobiMedical','pending'
  ) returning id into v_new_outbox_id;
  update private.eva_patient_self_registration_challenges
     set otp_sha256=lower(p_otp_sha256),delivery_generation=v_new_generation,
         otp_issued_at=now(),otp_delivered_at=null,delivery_outbox_id=v_new_outbox_id,
         expires_at=now()+interval '10 minutes',updated_at=now()
   where id=c.id;
  return jsonb_build_object('outcome','READY','challenge_id',c.id,
    'delivery_generation',v_new_generation,'outbox_id',v_new_outbox_id,
    'idempotency_key','patient-self-registration:'||c.id::text||':'||v_new_generation::text);
end;
$$;

create or replace function public.eva_patient_self_registration_otp_delivered(
  p_challenge_id uuid,p_outbox_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' or p_challenge_id is null or p_outbox_id is null then
    raise exception 'patient_self_registration_otp_delivered_denied' using errcode='42501';
  end if;
  if exists(select 1 from private.eva_patient_self_registration_challenges challenge
       where challenge.id=p_challenge_id and challenge.status='OTP_DELIVERED'
         and challenge.delivery_outbox_id=p_outbox_id
         and exists(select 1 from public.message_delivery_outbox outbox
           where outbox.id=p_outbox_id and outbox.device_id=challenge.device_id
             and outbox.source='clinic_self_registration_otp' and outbox.status='sent'
             and outbox.provider_message_id is not null
             and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text)) then
    return jsonb_build_object('outcome','READY','replayed',true);
  end if;
  update private.eva_patient_self_registration_challenges challenge
     set delivery_outbox_id=p_outbox_id,status='OTP_DELIVERED',otp_delivered_at=now(),updated_at=now()
   where challenge.id=p_challenge_id and challenge.status='OTP_ISSUED'
     and challenge.expires_at>now() and challenge.otp_sha256 is not null
     and challenge.delivery_outbox_id=p_outbox_id
     and exists(select 1 from public.message_delivery_outbox outbox
       where outbox.id=p_outbox_id and outbox.device_id=challenge.device_id
         and outbox.source='clinic_self_registration_otp'
         and outbox.status='sent' and outbox.provider_message_id is not null
         and outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':'||challenge.delivery_generation::text);
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  return jsonb_build_object('outcome','READY');
end;
$$;

create or replace function public.eva_patient_self_registration_otp_delivery_failed(p_challenge_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare c private.eva_patient_self_registration_challenges%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_self_registration_otp_delivery_failed_denied' using errcode='42501';
  end if;
  select * into c from private.eva_patient_self_registration_challenges
   where id=p_challenge_id for update;
  if not found or c.status<>'OTP_ISSUED' then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if c.delivery_outbox_id is not null and not exists(
       select 1 from public.message_delivery_outbox outbox
        where outbox.id=c.delivery_outbox_id and outbox.status='failed'
          and outbox.source='clinic_self_registration_otp'
          and outbox.idempotency_key='patient-self-registration:'||c.id::text||':'||c.delivery_generation::text
     ) and not exists(
       select 1 from public.message_delivery_outbox outbox
        where outbox.id=c.delivery_outbox_id and outbox.status='pending'
          and outbox.source='clinic_self_registration_otp'
          and outbox.idempotency_key='patient-self-registration:'||c.id::text||':'||c.delivery_generation::text
     ) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if c.delivery_outbox_id is not null then
    update public.message_delivery_outbox outbox
       set status='cancelled',provider_category='registration',
           provider_code='otp_not_dispatched',last_error='Dispatch stopped before provider request.',updated_at=now()
     where outbox.id=c.delivery_outbox_id and outbox.status='pending'
       and outbox.source='clinic_self_registration_otp'
       and outbox.idempotency_key='patient-self-registration:'||c.id::text||':'||c.delivery_generation::text;
  end if;
  if c.delivery_outbox_id is null then
    update public.message_delivery_outbox outbox
       set status='cancelled',provider_category='registration',
           provider_code='otp_not_claimed',last_error='Dispatch was not claimed.',updated_at=now()
     where outbox.device_id=c.device_id and outbox.source='clinic_self_registration_otp'
       and outbox.idempotency_key='patient-self-registration:'||c.id::text||':'||c.delivery_generation::text
       and outbox.status='pending';
  end if;
  update private.eva_patient_self_registration_challenges
     set status=case when c.delivery_generation>=3 or c.expires_at<=now() then 'EXPIRED' else 'PENDING_DELIVERY' end,
         otp_sha256=null,
         full_name=case when c.delivery_generation>=3 or c.expires_at<=now() then null else full_name end,
         phone=case when c.delivery_generation>=3 or c.expires_at<=now() then null else phone end,
         route_empresa_id=case when c.delivery_generation>=3 or c.expires_at<=now() then null else route_empresa_id end,
         route_agent_id=case when c.delivery_generation>=3 or c.expires_at<=now() then null else route_agent_id end,
         device_id=case when c.delivery_generation>=3 or c.expires_at<=now() then null else device_id end,
         scrubbed_at=case when c.delivery_generation>=3 or c.expires_at<=now() then now() else scrubbed_at end,
         delivery_outbox_id=null,otp_issued_at=null,otp_delivered_at=null,updated_at=now()
   where id=p_challenge_id;
  return jsonb_build_object('outcome','READY');
end;
$$;

create or replace function public.eva_patient_self_registration_expire_and_scrub(p_limit integer default 200)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_count integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_self_registration_expire_denied' using errcode='42501';
  end if;
  with expired as (
    select challenge.id
      from private.eva_patient_self_registration_challenges challenge
     where challenge.expires_at<=now()
       and challenge.status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED')
     order by challenge.expires_at
     limit greatest(1,least(coalesce(p_limit,200),1000))
     for update skip locked
  )
  update private.eva_patient_self_registration_challenges challenge
     set status='EXPIRED',full_name=null,phone=null,otp_sha256=null,
         route_empresa_id=null,route_agent_id=null,device_id=null,delivery_outbox_id=null,
         scrubbed_at=coalesce(scrubbed_at,now()),updated_at=now()
    from expired
   where challenge.id=expired.id;
  get diagnostics v_count=row_count;
  -- Remove old terminal CPF claims in bounded batches. This runs opportunistically
  -- on request/worker activity (there is no scheduler dependency); completed
  -- registrations clear the claim immediately during binding.
  with old_claims as (
    select challenge.id
      from private.eva_patient_self_registration_challenges challenge
     where challenge.cpf_key_hash is not null
       and challenge.created_at<=now()-interval '1 hour'
       and challenge.status in ('COMPLETED','REJECTED','EXPIRED','REVOKED')
     order by challenge.created_at
     limit greatest(1,least(coalesce(p_limit,200),1000))
     for update skip locked
  )
  update private.eva_patient_self_registration_challenges challenge
     set cpf_key_hash=null,updated_at=now()
    from old_claims
   where challenge.id=old_claims.id;
  return v_count;
end;
$$;

create or replace function public.eva_patient_self_registration_verify(
  p_challenge_id uuid,p_challenge_sha256 text,p_otp_sha256 text,
  p_cpf_key_hash text,p_phone_key_hash text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare c private.eva_patient_self_registration_challenges%rowtype;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_self_registration_verify_denied' using errcode='42501';
  end if;
  select * into c from private.eva_patient_self_registration_challenges where id=p_challenge_id for update;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if c.status='COMPLETED' then
    if c.challenge_sha256=lower(coalesce(p_challenge_sha256,''))
       and c.phone_key_hash=lower(coalesce(p_phone_key_hash,'')) then
      return jsonb_build_object('outcome','COMPLETED','user_id',c.bound_user_id);
    end if;
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if c.status='VERIFIED' and c.challenge_sha256=lower(coalesce(p_challenge_sha256,''))
     and c.cpf_key_hash=lower(coalesce(p_cpf_key_hash,''))
     and c.phone_key_hash=lower(coalesce(p_phone_key_hash,'')) and c.expires_at>now() then
    return jsonb_build_object('outcome','READY');
  end if;
  if c.status<>'OTP_DELIVERED' or c.expires_at<=now()
     or c.challenge_sha256<>lower(coalesce(p_challenge_sha256,''))
     or c.cpf_key_hash<>lower(coalesce(p_cpf_key_hash,''))
     or c.phone_key_hash<>lower(coalesce(p_phone_key_hash,'')) then
    if c.expires_at<=now() and c.status not in ('COMPLETED','EXPIRED','REJECTED','REVOKED') then
      update private.eva_patient_self_registration_challenges
         set status='EXPIRED',full_name=null,phone=null,otp_sha256=null,
             route_empresa_id=null,route_agent_id=null,device_id=null,delivery_outbox_id=null,
             scrubbed_at=now(),updated_at=now()
       where id=p_challenge_id;
    end if;
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if c.otp_sha256=lower(coalesce(p_otp_sha256,'')) then
    update private.eva_patient_self_registration_challenges
       set status='VERIFIED',otp_sha256=null,verified_at=now(),updated_at=now()
     where id=p_challenge_id;
    return jsonb_build_object('outcome','READY');
  end if;
  update private.eva_patient_self_registration_challenges
     set verification_attempts=verification_attempts+1,
         status=case when verification_attempts+1>=5 then 'REVOKED' else status end,
         otp_sha256=case when verification_attempts+1>=5 then null else otp_sha256 end,
         full_name=case when verification_attempts+1>=5 then null else full_name end,
         phone=case when verification_attempts+1>=5 then null else phone end,
         route_empresa_id=case when verification_attempts+1>=5 then null else route_empresa_id end,
         route_agent_id=case when verification_attempts+1>=5 then null else route_agent_id end,
         device_id=case when verification_attempts+1>=5 then null else device_id end,
         scrubbed_at=case when verification_attempts+1>=5 then now() else scrubbed_at end,
         updated_at=now()
   where id=p_challenge_id;
  return jsonb_build_object('outcome','UNAVAILABLE');
end;
$$;

create or replace function public.eva_patient_self_registration_find_auth_user(
  p_challenge_id uuid,p_phone_key_hash text,p_cpf_digits text,p_cpf_key_hash text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c private.eva_patient_self_registration_challenges%rowtype;
  v_phone_user_count integer;
  v_marker_user_count integer;
  v_user_id uuid;
  v_cpf text:=regexp_replace(coalesce(p_cpf_digits,''),'[^0-9]','','g');
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_self_registration_find_auth_user_denied' using errcode='42501';
  end if;
  select * into c from private.eva_patient_self_registration_challenges where id=p_challenge_id for share;
  if not found or c.phone_key_hash<>lower(coalesce(p_phone_key_hash,'')) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if c.status='COMPLETED' and c.bound_user_id is not null then
    if c.challenge_sha256 !~ '^[0-9a-f]{64}$' then
      return jsonb_build_object('outcome','UNAVAILABLE');
    end if;
    if exists(select 1 from auth.users auth_user where auth_user.id=c.bound_user_id
       and auth_user.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text
       and exists(select 1 from public.eva_identity_profiles identity
         where identity.user_id=auth_user.id
           and identity.phone=regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g'))) then
      return jsonb_build_object('outcome','COMPLETED','user_id',c.bound_user_id);
    end if;
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if c.status<>'VERIFIED' or c.expires_at<=now() or c.phone is null or c.full_name is null
     or c.cpf_key_hash is distinct from lower(coalesce(p_cpf_key_hash,''))
     or not private.eva_clinic_valid_cpf(v_cpf) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  select count(*) into v_phone_user_count from auth.users auth_user
   where regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=c.phone;
  select count(*) into v_marker_user_count from auth.users auth_user
   where regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=c.phone
     and auth_user.phone_confirmed_at is not null
     and auth_user.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text;
  if v_marker_user_count=1 and v_phone_user_count=1 then
    select auth_user.id into v_user_id from auth.users auth_user
     where regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=c.phone
       and auth_user.phone_confirmed_at is not null
       and auth_user.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text;
    if exists(select 1 from public.eva_identity_profiles identity
       where regexp_replace(coalesce(identity.phone,''),'[^0-9]','','g')=c.phone) then
      return jsonb_build_object('outcome','UNAVAILABLE');
    end if;
    return jsonb_build_object('outcome','COMPLETED','user_id',v_user_id,'full_name',c.full_name,'phone',c.phone);
  end if;
  if v_phone_user_count>0 or v_marker_user_count>0
     or exists(select 1 from public.eva_identity_profiles identity
        where regexp_replace(coalesce(identity.phone,''),'[^0-9]','','g')=c.phone) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  return jsonb_build_object('outcome','ACCEPTED','full_name',c.full_name,'phone',c.phone);
end;
$$;

create or replace function public.eva_patient_self_registration_bind_account(
  p_challenge_id uuid,p_user_id uuid,p_cpf_digits text,
  p_cpf_key_hash text,p_phone_key_hash text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare c private.eva_patient_self_registration_challenges%rowtype; v_cpf text:=regexp_replace(coalesce(p_cpf_digits,''),'[^0-9]','','g'); v_existing_count integer;
begin
  if auth.role() is distinct from 'service_role' or p_user_id is null then
    raise exception 'patient_self_registration_bind_account_denied' using errcode='42501';
  end if;
  select * into c from private.eva_patient_self_registration_challenges where id=p_challenge_id for update;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if c.status='COMPLETED' and c.bound_user_id=p_user_id
     and c.phone_key_hash=lower(coalesce(p_phone_key_hash,'')) then
    return jsonb_build_object('outcome','COMPLETED','user_id',p_user_id,'replayed',true);
  end if;
  if c.status<>'VERIFIED' or c.expires_at<=now() or c.full_name is null or c.phone is null
     or c.cpf_key_hash is distinct from lower(coalesce(p_cpf_key_hash,''))
     or c.phone_key_hash<>lower(coalesce(p_phone_key_hash,''))
     or not private.eva_clinic_valid_cpf(v_cpf) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if not exists(select 1 from auth.users auth_user where auth_user.id=p_user_id
       and auth_user.phone_confirmed_at is not null
       and regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=c.phone
       and auth_user.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text
       and coalesce(auth_user.banned_until,now()-interval '1 second')<now()) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:cpf:'||c.cpf_key_hash,0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:phone:'||c.phone_key_hash,0));

  select count(*) into v_existing_count from public.eva_identity_profiles identity
   where regexp_replace(coalesce(identity.phone,''),'[^0-9]','','g')=c.phone;
  if v_existing_count>0 then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;
  if exists(select 1 from auth.users auth_user where auth_user.id<>p_user_id
       and regexp_replace(coalesce(auth_user.phone,''),'[^0-9]','','g')=c.phone) then
    return jsonb_build_object('outcome','UNAVAILABLE');
  end if;

  insert into public.profiles(id,name,email,active)
  values(p_user_id,c.full_name,null,true)
  on conflict(id) do update set
    name=coalesce(nullif(public.profiles.name,''),excluded.name),
    email=coalesce(public.profiles.email,excluded.email),
    active=true,
    updated_at=now();

  insert into public.user_roles(user_id,role)
  values(p_user_id,'client'::public.app_role)
  on conflict(user_id,role) do nothing;

  insert into public.eva_identity_profiles(
    user_id,display_name,email,phone,cpf_digits,login_name,eva_role,status,identity_source
  ) values (
    p_user_id,c.full_name,null,c.phone,null,null,'client','active','portal_self_registration'
  );

  update private.eva_patient_self_registration_consents
     set user_id=p_user_id,completed_at=now()
   where challenge_id=p_challenge_id and user_id is null;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;

  update private.eva_patient_self_registration_challenges
     set status='COMPLETED',bound_user_id=p_user_id,completed_at=now(),full_name=null,phone=null,
         cpf_key_hash=null,otp_sha256=null,route_empresa_id=null,route_agent_id=null,device_id=null,
         scrubbed_at=now(),updated_at=now()
   where id=p_challenge_id;
  return jsonb_build_object('outcome','COMPLETED','user_id',p_user_id,'replayed',false);
end;
$$;

create or replace function public.eva_patient_portal_self_registration_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_user_id uuid:=auth.uid();
begin
  if v_user_id is null
    or not exists(select 1 from public.profiles profile where profile.id=v_user_id and coalesce(profile.active,true))
    or not exists(select 1 from public.user_roles role where role.user_id=v_user_id and role.role='client'::public.app_role)
    or not exists(select 1 from public.eva_identity_profiles identity where identity.user_id=v_user_id and identity.status='active' and identity.eva_role='client')
    or exists(select 1 from public.eva_client_auth_links link where link.user_id=v_user_id and link.status='ACTIVE') then
    raise exception 'patient_portal_registration_status_denied' using errcode='42501';
  end if;
  return jsonb_build_object('accountOnly',true,'clinicLinkPending',true,'externalEffects',false);
end;
$$;

revoke all on function public.eva_patient_self_registration_request(uuid,text,text,text,text,text,text,text,text,boolean) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_otp_candidates(integer) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_otp_issue(uuid,text) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_otp_claim_outbox(uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_otp_recover_pending(uuid,text) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_otp_delivered(uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_otp_delivery_failed(uuid) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_verify(uuid,text,text,text,text) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_find_auth_user(uuid,text,text,text) from public,anon,authenticated;
revoke all on function public.eva_patient_self_registration_bind_account(uuid,uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.eva_patient_self_registration_request(uuid,text,text,text,text,text,text,text,text,boolean) to service_role;
grant execute on function public.eva_patient_self_registration_otp_candidates(integer) to service_role;
grant execute on function public.eva_patient_self_registration_otp_issue(uuid,text) to service_role;
grant execute on function public.eva_patient_self_registration_otp_claim_outbox(uuid,uuid) to service_role;
grant execute on function public.eva_patient_self_registration_otp_recover_pending(uuid,text) to service_role;
grant execute on function public.eva_patient_self_registration_otp_delivered(uuid,uuid) to service_role;
grant execute on function public.eva_patient_self_registration_otp_delivery_failed(uuid) to service_role;
revoke all on function public.eva_patient_self_registration_expire_and_scrub(integer) from public,anon,authenticated;
grant execute on function public.eva_patient_self_registration_expire_and_scrub(integer) to service_role;
grant execute on function public.eva_patient_self_registration_verify(uuid,text,text,text,text) to service_role;
grant execute on function public.eva_patient_self_registration_find_auth_user(uuid,text,text,text) to service_role;
grant execute on function public.eva_patient_self_registration_bind_account(uuid,uuid,text,text,text) to service_role;
revoke all on function public.eva_patient_portal_self_registration_status() from public,anon;
grant execute on function public.eva_patient_portal_self_registration_status() to authenticated;

commit;
