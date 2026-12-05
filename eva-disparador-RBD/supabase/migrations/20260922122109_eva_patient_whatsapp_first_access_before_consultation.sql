begin;

alter table private.eva_patient_first_access_otp_challenges
  alter column completion_receipt_id drop not null;
alter table private.eva_patient_first_access_otp_challenges
  add column if not exists delivery_generation integer not null default 0 check (delivery_generation between 0 and 3);

-- Phone-native patients do not receive a synthetic e-mail identity. Existing
-- e-mail-backed profiles remain valid; only the new phone path may be NULL.
alter table public.eva_identity_profiles alter column email drop not null;
alter table public.eva_identity_profiles drop constraint if exists eva_identity_profiles_email_check;
alter table public.eva_identity_profiles add constraint eva_identity_profiles_email_check check (email is null or position('@' in email)>1);

-- First access is WhatsApp/OTP-led and may happen before the first consultation.
-- The signed handoff remains short-lived and the provider-completion receipt is
-- deliberately not a prerequisite.  Completion is still recorded separately
-- by the clinical webhook after the appointment.
create or replace function public.eva_patient_first_access_otp_candidates(p_limit integer default 10)
returns setof jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth as $$
declare r record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_first_access_otp_candidates_denied' using errcode = '42501';
  end if;
  for r in
    select h.id handoff_id, h.empresa_id, h.product_id,
      regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g') phone,
      d.id device_id, d.provider, d.api_url, d.instance_name,
      coalesce((select o.delivery_generation from private.eva_patient_first_access_otp_challenges o where o.handoff_id=h.id order by o.created_at desc limit 1),0) delivery_generation
    from private.eva_patient_whatsapp_clinic_guest_handoffs h
    join public.crm_leads l on l.id=h.lead_id and l.empresa_id=h.empresa_id
    join public.devices d on d.id=(select ch.device_id from private.eva_patient_first_access_challenges ch where ch.id=h.challenge_id)
    join public.device_empresa_assignments a on a.device_id=d.id and a.empresa_id=h.empresa_id and a.released_at is null
    where h.guest_state='FIRST_CONSULTATION_PENDING' and h.expires_at>now()
      and d.status='connected' and d.provider='uazapi'
      and length(regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')) between 10 and 15
      and not exists (select 1 from private.eva_patient_first_access_otp_challenges o where o.handoff_id=h.id and (o.status='REVOKED' or o.delivery_generation>=3 or o.status in ('VERIFIED','COMPLETED') or (o.status='ISSUED' and o.expires_at>now())))
    order by h.redeemed_at limit greatest(1,least(coalesce(p_limit,10),50))
  loop
    return next jsonb_build_object('handoffId',r.handoff_id,'empresaId',r.empresa_id,'productId',r.product_id,'phone',r.phone,'deviceId',r.device_id,'provider',r.provider,'apiUrl',r.api_url,'instanceName',r.instance_name,'deliveryGeneration',r.delivery_generation);
  end loop;
end; $$;

create or replace function public.eva_patient_first_access_otp_issue(p_handoff_id uuid,p_otp_sha256 text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth as $$
declare v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs; v_otp private.eva_patient_first_access_otp_challenges; v_command_id uuid:=gen_random_uuid();
begin
  if auth.role() is distinct from 'service_role' or p_handoff_id is null or p_otp_sha256 is null or p_otp_sha256 !~ '^[0-9a-f]{64}$' then raise exception 'patient_first_access_otp_issue_denied' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('patient-first-access-otp:'||p_handoff_id::text,0));
  select * into v_handoff from private.eva_patient_whatsapp_clinic_guest_handoffs where id=p_handoff_id and guest_state='FIRST_CONSULTATION_PENDING' and expires_at>now() for update;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  select * into v_otp from private.eva_patient_first_access_otp_challenges where handoff_id=v_handoff.id for update;
  if found and v_otp.status='ISSUED' and v_otp.expires_at>now() then return jsonb_build_object('outcome','PENDING_DELIVERY','otpId',v_otp.id,'deliveryGeneration',v_otp.delivery_generation,'replayed',true); end if;
  if found and (v_otp.status in ('VERIFIED','COMPLETED','REVOKED') or v_otp.verification_attempts>=5) then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if found then
    if v_otp.delivery_generation>=3 then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
    update private.eva_patient_first_access_otp_challenges set completion_receipt_id=null,otp_sha256=p_otp_sha256,status='ISSUED',expires_at=now()+interval '10 minutes',verification_attempts=0,verified_at=null,completed_at=null,delivery_outbox_id=null,delivery_claimed_at=null,delivery_generation=delivery_generation+1,updated_at=now() where id=v_otp.id returning * into v_otp;
  else
    insert into private.eva_patient_first_access_otp_challenges(handoff_id,completion_receipt_id,otp_sha256,expires_at,delivery_generation) values(v_handoff.id,null,p_otp_sha256,now()+interval '10 minutes',1) returning * into v_otp;
  end if;
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result)
    values(v_command_id,v_handoff.empresa_id,v_handoff.product_id,'clinic.patient.first-access.otp.issue','clinic.patient_first_access_otp',v_otp.id,'patient-first-access-otp:'||v_otp.id::text||':'||v_otp.delivery_generation::text,jsonb_build_object('delivery','PENDING_EXTERNAL_DISPATCH','beforeFirstConsultation',true),'EXECUTED','system.internal','HIGH',false,false,'CLINIC_OPERATION',jsonb_build_object('externalEffects',false));
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
    values(v_handoff.empresa_id,v_handoff.product_id,'clinic.patient_first_access_otp',v_otp.id,'clinic.patient.first-access.otp-issued','CLINIC_OPERATION',jsonb_build_object('externalEffects',false,'beforeFirstConsultation',true),v_command_id);
  return jsonb_build_object('outcome','PENDING_DELIVERY','otpId',v_otp.id,'deliveryGeneration',v_otp.delivery_generation,'replayed',false);
end; $$;

-- A phone-native account has no e-mail dependency.  The phone was proven by
-- the WhatsApp OTP; Auth receives the phone credential directly.
create or replace function public.eva_patient_first_access_auth_user_lookup_phone(p_otp_id uuid,p_phone text)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private,auth as $$
declare o private.eva_patient_first_access_otp_challenges; h private.eva_patient_whatsapp_clinic_guest_handoffs; v_phone text:=regexp_replace(coalesce(p_phone,''),'[^0-9]','','g'); u uuid;
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or length(v_phone) not between 10 and 15 then raise exception 'patient_first_access_auth_lookup_phone_denied' using errcode='42501'; end if;
  select * into o from private.eva_patient_first_access_otp_challenges where id=p_otp_id for share;
  select * into h from private.eva_patient_whatsapp_clinic_guest_handoffs where id=o.handoff_id for share;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if o.status<>'VERIFIED' or o.expires_at<=now() or h.guest_state<>'FIRST_CONSULTATION_PENDING' or h.expires_at<=now() or not exists(select 1 from public.crm_leads l where l.id=h.lead_id and l.empresa_id=h.empresa_id and regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')=v_phone) then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  select id into u from auth.users where regexp_replace(coalesce(phone,''),'[^0-9]','','g')=v_phone limit 1;
  return jsonb_build_object('outcome','READY','userId',u,'reservedUserId',(select bound_user_id from private.eva_patient_first_access_otp_challenges where id=o.id),'phone',v_phone);
end; $$;

create or replace function public.eva_patient_first_access_auth_user_lookup(p_otp_id uuid,p_email text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare o private.eva_patient_first_access_otp_challenges; h private.eva_patient_whatsapp_clinic_guest_handoffs; e text:=lower(btrim(coalesce(p_email,''))); u uuid;
begin
 if auth.role() is distinct from 'service_role' or p_otp_id is null or position('@' in e)<=1 then raise exception 'patient_first_access_auth_lookup_denied' using errcode='42501'; end if;
 select * into o from private.eva_patient_first_access_otp_challenges where id=p_otp_id for share;
 select * into h from private.eva_patient_whatsapp_clinic_guest_handoffs where id=o.handoff_id for share;
 if not found or o.status<>'VERIFIED' or o.expires_at<=now() or h.guest_state<>'FIRST_CONSULTATION_PENDING' or h.expires_at<=now() or not exists(select 1 from public.crm_leads l where l.id=h.lead_id and l.empresa_id=h.empresa_id and lower(nullif(btrim(l.primary_email),''))=e) then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
 select id into u from auth.users where lower(email)=e limit 1;
 return jsonb_build_object('outcome','READY','userId',u,'reservedUserId',o.bound_user_id,'email',e);
end; $$;

create or replace function public.eva_patient_first_access_otp_bind_phone_account(p_otp_id uuid,p_user_id uuid,p_phone text,p_cpf_digits text)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private,auth as $$
declare o private.eva_patient_first_access_otp_challenges; h private.eva_patient_whatsapp_clinic_guest_handoffs; v_phone text:=regexp_replace(coalesce(p_phone,''),'[^0-9]','','g'); v_cpf text:=regexp_replace(coalesce(p_cpf_digits,''),'[^0-9]','','g'); v_email text; v_lead public.crm_leads; v_existing_user uuid;
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or p_user_id is null or length(v_phone) not between 10 and 15 or not private.eva_clinic_valid_cpf(v_cpf) then raise exception 'patient_first_access_phone_bind_denied' using errcode='42501'; end if;
  select * into o from private.eva_patient_first_access_otp_challenges where id=p_otp_id for update;
  select * into h from private.eva_patient_whatsapp_clinic_guest_handoffs where id=o.handoff_id for update;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  select * into v_lead from public.crm_leads where id=h.lead_id and empresa_id=h.empresa_id for share;
  if not found then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if o.bound_user_id is distinct from p_user_id or o.status<>'VERIFIED' or o.expires_at<=now() or h.guest_state<>'FIRST_CONSULTATION_PENDING' or h.expires_at<=now() or h.cpf_sha256<>encode(sha256(convert_to(v_cpf,'UTF8')),'hex') or regexp_replace(coalesce(v_lead.contact_number,''),'[^0-9]','','g')<>v_phone then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  select p.user_id into v_existing_user from public.eva_identity_profiles p where p.cpf_digits=v_cpf or regexp_replace(coalesce(p.phone,''),'[^0-9]','','g')=v_phone limit 1;
  if v_existing_user is not null and v_existing_user<>p_user_id then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if not exists (
    select 1 from auth.users u where u.id=p_user_id
      and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=v_phone
      and u.phone_confirmed_at is not null
  ) then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  v_email:=lower(nullif(btrim(v_lead.primary_email),''));
  if v_existing_user is null then
    insert into public.eva_identity_profiles(user_id,email,phone,cpf_digits,login_name,eva_role,status,identity_source) values(p_user_id,v_email,v_phone,v_cpf,v_cpf,'client','active','whatsapp_before_consultation');
  end if;
  insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by) values(h.empresa_id,h.lead_id,p_user_id,'ACTIVE',p_user_id) on conflict(empresa_id,client_id) do nothing;
  if not exists(select 1 from public.eva_client_auth_links where empresa_id=h.empresa_id and client_id=h.lead_id and user_id=p_user_id and status='ACTIVE') then raise exception 'patient_first_access_account_link_conflict' using errcode='23505'; end if;
  update private.eva_patient_first_access_otp_challenges set status='COMPLETED',completed_at=now(),updated_at=now() where id=o.id;
  update private.eva_patient_whatsapp_clinic_guest_handoffs set guest_state='EXPIRED',updated_at=now() where id=h.id;
  return jsonb_build_object('outcome','COMPLETED','phone',v_phone);
end; $$;

create or replace function public.eva_auth_login_resolve_identifier(p_identifier text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare v text:=lower(btrim(coalesce(p_identifier,''))); d text:=regexp_replace(v,'[^0-9]','','g'); p public.eva_identity_profiles; n integer; v_auth_phone text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'auth_login_resolve_denied' using errcode='42501'; end if;
  if position('@' in v)>1 then select count(*) into n from public.eva_identity_profiles where lower(email)=v; select * into p from public.eva_identity_profiles where lower(email)=v limit 1;
  elsif length(d) between 10 and 15 then select count(*) into n from public.eva_identity_profiles x where x.cpf_digits=d or x.cnpj_digits=d or regexp_replace(coalesce(x.phone,''),'[^0-9]','','g')=d; select * into p from public.eva_identity_profiles x where x.cpf_digits=d or x.cnpj_digits=d or regexp_replace(coalesce(x.phone,''),'[^0-9]','','g')=d limit 1;
  else return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if n<>1 then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  select regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') into v_auth_phone from auth.users u where u.id=p.user_id and u.phone_confirmed_at is not null;
  return jsonb_build_object('outcome','AVAILABLE','email',p.email,'phone',case when v_auth_phone=regexp_replace(coalesce(p.phone,''),'[^0-9]','','g') then v_auth_phone else null end,'status',p.status);
end; $$;

revoke all on function public.eva_patient_first_access_auth_user_lookup_phone(uuid,text),public.eva_patient_first_access_otp_bind_phone_account(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.eva_patient_first_access_auth_user_lookup_phone(uuid,text),public.eva_patient_first_access_otp_bind_phone_account(uuid,uuid,text,text) to service_role;
commit;
