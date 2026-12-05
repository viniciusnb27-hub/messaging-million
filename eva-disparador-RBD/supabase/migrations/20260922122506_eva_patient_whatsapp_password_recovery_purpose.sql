begin;

create table private.eva_patient_password_recovery_challenges (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  phone text not null check (phone ~ '^[0-9]{10,15}$'),
  otp_sha256 text check (otp_sha256 is null or otp_sha256 ~ '^[0-9a-f]{64}$'),
  status text not null default 'ISSUED' check (status in ('ISSUED','PASSWORD_UPDATE_CLAIMED','CONSUMED','EXPIRED','REVOKED')),
  verification_attempts integer not null default 0 check (verification_attempts between 0 and 5),
  delivery_outbox_id uuid references public.message_delivery_outbox(id) on delete set null,
  delivery_claimed_at timestamptz,
  delivery_generation integer not null default 0 check (delivery_generation between 0 and 3),
  verified_at timestamptz,
  consumed_at timestamptz,
  expires_at timestamptz not null,
  request_ip_hash text not null check (request_ip_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table private.eva_patient_password_recovery_challenges enable row level security;
revoke all on private.eva_patient_password_recovery_challenges from public, anon, authenticated, service_role;
create index eva_patient_password_recovery_active_idx on private.eva_patient_password_recovery_challenges (phone, created_at desc) where status in ('ISSUED','PASSWORD_UPDATE_CLAIMED');

create or replace function public.eva_patient_password_recovery_start(p_identifier text,p_request_ip_hash text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare v text:=lower(btrim(coalesce(p_identifier,''))); d text:=regexp_replace(v,'[^0-9]','','g'); p public.eva_identity_profiles; l public.crm_leads; dev public.devices; n integer; cid uuid; v_auth_phone text; v_lead_count integer; v_device_count integer;
begin
  if auth.role() is distinct from 'service_role' or p_request_ip_hash is null or p_request_ip_hash !~ '^[0-9a-f]{64}$' then raise exception 'patient_password_recovery_start_denied' using errcode='42501'; end if;
  if position('@' in v)>1 then select count(*) into n from public.eva_identity_profiles where lower(email)=v; select * into p from public.eva_identity_profiles where lower(email)=v limit 1;
  else select count(*) into n from public.eva_identity_profiles x where x.cpf_digits=d or regexp_replace(coalesce(x.phone,''),'[^0-9]','','g')=d; select * into p from public.eva_identity_profiles x where x.cpf_digits=d or regexp_replace(coalesce(x.phone,''),'[^0-9]','','g')=d limit 1; end if;
  select regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') into v_auth_phone from auth.users u where u.id=p.user_id and u.phone_confirmed_at is not null and coalesce(u.banned_until,now()-interval '1 second')<now();
  if n<>1 or p.status<>'active' or v_auth_phone is null or v_auth_phone<>regexp_replace(coalesce(p.phone,''),'[^0-9]','','g') then return jsonb_build_object('outcome','ACCEPTED'); end if;
  perform pg_advisory_xact_lock(hashtextextended('patient-password-recovery:phone:'||v_auth_phone,0));
  perform pg_advisory_xact_lock(hashtextextended('patient-password-recovery:ip:'||p_request_ip_hash,0));
  select count(*) into v_lead_count from public.crm_leads where regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=v_auth_phone;
  if v_lead_count<>1 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  select * into l from public.crm_leads where regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=v_auth_phone limit 1;
  select count(*) into v_device_count from public.devices d join public.device_empresa_assignments a on a.device_id=d.id and a.empresa_id=l.empresa_id and a.released_at is null where d.status='connected' and d.provider='uazapi';
  if v_device_count<>1 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  select d.* into dev from public.devices d join public.device_empresa_assignments a on a.device_id=d.id and a.empresa_id=l.empresa_id and a.released_at is null where d.status='connected' and d.provider='uazapi' limit 1;
  if exists(select 1 from private.eva_patient_password_recovery_challenges x where x.phone=v_auth_phone and x.status in ('ISSUED','PASSWORD_UPDATE_CLAIMED') and x.expires_at>now()) then return jsonb_build_object('outcome','ACCEPTED'); end if;
  if (select count(*) from private.eva_patient_password_recovery_challenges x where x.phone=v_auth_phone and x.created_at>now()-interval '1 hour')>=3 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  if (select count(*) from private.eva_patient_password_recovery_challenges x where x.request_ip_hash=p_request_ip_hash and x.created_at>now()-interval '1 hour')>=10 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  insert into private.eva_patient_password_recovery_challenges(user_id,empresa_id,device_id,phone,expires_at,request_ip_hash) values(p.user_id,l.empresa_id,dev.id,v_auth_phone,now()+interval '10 minutes',p_request_ip_hash) returning id into cid;
  return jsonb_build_object('outcome','ACCEPTED','challengeId',cid);
end; $$;

create or replace function public.eva_patient_password_recovery_candidates(p_limit integer default 10)
returns setof jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare r record;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'patient_password_recovery_candidates_denied' using errcode='42501'; end if;
  for r in
    select c.id,c.phone,c.device_id,c.delivery_generation,d.provider,d.api_url,d.instance_name
    from private.eva_patient_password_recovery_challenges c
    join public.devices d on d.id=c.device_id
    where c.status='ISSUED' and c.expires_at>now() and c.otp_sha256 is null
      and c.delivery_generation<3 and d.status='connected' and d.provider='uazapi'
      and exists(select 1 from public.device_empresa_assignments a
        where a.device_id=c.device_id and a.empresa_id=c.empresa_id and a.released_at is null)
    order by c.created_at limit greatest(1,least(coalesce(p_limit,10),50))
  loop return next jsonb_build_object('recoveryId',r.id,'phone',r.phone,'deviceId',r.device_id,'provider',r.provider,'apiUrl',r.api_url,'instanceName',r.instance_name,'purpose','PASSWORD_RECOVERY','deliveryGeneration',r.delivery_generation);
  end loop;
end; $$;

create or replace function public.eva_patient_password_recovery_issue(p_recovery_id uuid,p_otp_sha256 text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare v_generation integer;
begin
 if auth.role() is distinct from 'service_role' or p_otp_sha256 is null or p_otp_sha256 !~ '^[0-9a-f]{64}$' then raise exception 'patient_password_recovery_issue_denied' using errcode='42501'; end if;
 update private.eva_patient_password_recovery_challenges c
 set otp_sha256=p_otp_sha256,delivery_claimed_at=null,delivery_generation=delivery_generation+1,updated_at=now()
 where c.id=p_recovery_id and c.status='ISSUED' and c.expires_at>now() and c.otp_sha256 is null and c.delivery_generation<3
   and exists(select 1 from public.devices d join public.device_empresa_assignments a on a.device_id=d.id
     where d.id=c.device_id and d.status='connected' and d.provider='uazapi'
       and a.empresa_id=c.empresa_id and a.released_at is null);
 if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
 select delivery_generation into v_generation from private.eva_patient_password_recovery_challenges where id=p_recovery_id;
 return jsonb_build_object('outcome','PENDING_DELIVERY','recoveryId',p_recovery_id,'deliveryGeneration',v_generation);
end; $$;

create or replace function public.eva_patient_password_recovery_delivery_record(p_recovery_id uuid,p_outbox_id uuid)
returns boolean language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
begin
 if auth.role() is distinct from 'service_role' then raise exception 'patient_password_recovery_delivery_denied' using errcode='42501'; end if;
 update private.eva_patient_password_recovery_challenges c
 set delivery_outbox_id=p_outbox_id,delivery_claimed_at=now(),updated_at=now()
 where c.id=p_recovery_id and c.status='ISSUED' and c.expires_at>now()
   and c.otp_sha256 is not null and c.delivery_outbox_id is null
   and exists(select 1 from public.devices d join public.device_empresa_assignments a on a.device_id=d.id
     where d.id=c.device_id and d.status='connected' and d.provider='uazapi'
       and a.empresa_id=c.empresa_id and a.released_at is null)
   and exists(select 1 from public.message_delivery_outbox o where o.id=p_outbox_id and o.device_id=c.device_id);
 return found;
end; $$;

create or replace function public.eva_patient_password_recovery_delivery_failed(p_recovery_id uuid)
returns boolean language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
begin if auth.role() is distinct from 'service_role' then raise exception 'patient_password_recovery_delivery_failed_denied' using errcode='42501'; end if; update private.eva_patient_password_recovery_challenges set status='EXPIRED',delivery_outbox_id=null,delivery_claimed_at=null,updated_at=now() where id=p_recovery_id and status='ISSUED'; return found; end; $$;

create or replace function public.eva_patient_password_recovery_verify(p_recovery_id uuid,p_otp_sha256 text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare c private.eva_patient_password_recovery_challenges; p public.eva_identity_profiles; v_auth_phone text;
begin
 if auth.role() is distinct from 'service_role' or p_otp_sha256 is null or p_otp_sha256 !~ '^[0-9a-f]{64}$' then raise exception 'patient_password_recovery_verify_denied' using errcode='42501'; end if;
 select * into c from private.eva_patient_password_recovery_challenges where id=p_recovery_id for update;
 if not found or c.expires_at<=now() or c.status<>'ISSUED' then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
 if c.verification_attempts>=5 then update private.eva_patient_password_recovery_challenges set status='REVOKED',updated_at=now() where id=c.id; return jsonb_build_object('outcome','UNAVAILABLE'); end if;
 if c.otp_sha256 is null or c.otp_sha256<>p_otp_sha256 then update private.eva_patient_password_recovery_challenges set verification_attempts=verification_attempts+1,updated_at=now() where id=c.id; return jsonb_build_object('outcome','UNAVAILABLE'); end if;
 select * into p from public.eva_identity_profiles where user_id=c.user_id and status='active' for share;
 select regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') into v_auth_phone from auth.users u where u.id=c.user_id and u.phone_confirmed_at is not null and coalesce(u.banned_until,now()-interval '1 second')<now();
 if not found or p.user_id is null or v_auth_phone is null or v_auth_phone is distinct from c.phone or v_auth_phone<>regexp_replace(coalesce(p.phone,''),'[^0-9]','','g') then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
 update private.eva_patient_password_recovery_challenges set status='PASSWORD_UPDATE_CLAIMED',verified_at=now(),updated_at=now() where id=c.id and status='ISSUED';
 return jsonb_build_object('outcome','PASSWORD_UPDATE_CLAIMED','userId',c.user_id,'aliases',jsonb_build_array(p.cpf_digits,c.phone,p.email));
end; $$;

create or replace function public.eva_patient_password_recovery_consume(p_recovery_id uuid,p_user_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
begin
 if auth.role() is distinct from 'service_role' then raise exception 'patient_password_recovery_consume_denied' using errcode='42501'; end if;
 update private.eva_patient_password_recovery_challenges set status='CONSUMED',consumed_at=now(),updated_at=now() where id=p_recovery_id and user_id=p_user_id and status='PASSWORD_UPDATE_CLAIMED' and expires_at>now();
 return jsonb_build_object('outcome',case when found then 'CONSUMED' else 'UNAVAILABLE' end);
end; $$;

revoke all on function public.eva_patient_password_recovery_start(text,text),public.eva_patient_password_recovery_candidates(integer),public.eva_patient_password_recovery_issue(uuid,text),public.eva_patient_password_recovery_delivery_record(uuid,uuid),public.eva_patient_password_recovery_delivery_failed(uuid),public.eva_patient_password_recovery_verify(uuid,text),public.eva_patient_password_recovery_consume(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_patient_password_recovery_start(text,text),public.eva_patient_password_recovery_candidates(integer),public.eva_patient_password_recovery_issue(uuid,text),public.eva_patient_password_recovery_delivery_record(uuid,uuid),public.eva_patient_password_recovery_delivery_failed(uuid),public.eva_patient_password_recovery_verify(uuid,text),public.eva_patient_password_recovery_consume(uuid,uuid) to service_role;
commit;
