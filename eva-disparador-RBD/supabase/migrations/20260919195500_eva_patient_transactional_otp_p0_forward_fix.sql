begin;

-- P0 forward fix: credentials never cross the SQL/JSON boundary.
alter table private.eva_patient_first_access_otp_challenges
  add column if not exists bound_user_id uuid;
alter table public.message_delivery_outbox
  drop constraint if exists message_delivery_outbox_source_check;
alter table public.message_delivery_outbox
  add constraint message_delivery_outbox_source_check check (source in
    ('agent','followup','appointment_reminder','transfer','clinic_activation',
     'seller_distribution','manual','clinic_first_access_otp'));

create or replace function public.eva_patient_first_access_otp_candidates(p_limit integer default 10)
returns setof jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth as $$
declare r record;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'patient_first_access_otp_candidates_denied' using errcode = '42501'; end if;
  for r in select h.id handoff_id, h.empresa_id, h.product_id,
      regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g') phone,
      d.id device_id, d.provider, d.api_url, d.instance_name
    from private.eva_patient_whatsapp_clinic_guest_handoffs h
    join private.eva_clinic_provider_completion_receipts c on c.handoff_id=h.id
    join public.crm_leads l on l.id=h.lead_id and l.empresa_id=h.empresa_id
    join public.devices d on d.id=(select ch.device_id from private.eva_patient_first_access_challenges ch where ch.id=h.challenge_id)
    join public.device_empresa_assignments a on a.device_id=d.id and a.empresa_id=h.empresa_id and a.released_at is null
   where h.guest_state='FIRST_CONSULTATION_PENDING' and h.expires_at>now()
     and d.status='connected' and d.provider='uazapi'
     and length(regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')) between 10 and 15
     and not exists (select 1 from private.eva_patient_first_access_otp_challenges o where o.handoff_id=h.id and o.status in ('ISSUED','VERIFIED','COMPLETED'))
   order by h.redeemed_at limit greatest(1,least(coalesce(p_limit,10),50)) loop
    return next jsonb_build_object('handoffId',r.handoff_id,'empresaId',r.empresa_id,'productId',r.product_id,'phone',r.phone,'deviceId',r.device_id,'provider',r.provider,'apiUrl',r.api_url,'instanceName',r.instance_name);
  end loop;
end; $$;

create or replace function public.eva_patient_first_access_otp_delivery_failed(p_otp_id uuid)
returns boolean language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null then raise exception 'patient_first_access_otp_delivery_failed_denied' using errcode='42501'; end if;
  update private.eva_patient_first_access_otp_challenges set status='EXPIRED',delivery_outbox_id=null,delivery_claimed_at=null,updated_at=now() where id=p_otp_id and status='ISSUED';
  return found;
end; $$;

create or replace function public.eva_patient_first_access_otp_context(p_handoff_id uuid,p_otp_sha256 text,p_cpf_digits text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare v_otp_id uuid; v_result jsonb; v_done boolean;
begin
  if auth.role() is distinct from 'service_role' or p_handoff_id is null then raise exception 'patient_first_access_otp_context_denied' using errcode='42501'; end if;
  select id,status='COMPLETED' into v_otp_id,v_done from private.eva_patient_first_access_otp_challenges where handoff_id=p_handoff_id order by created_at desc limit 1;
  if v_otp_id is null then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  if v_done then
    if not exists(select 1 from private.eva_patient_first_access_otp_challenges o join private.eva_patient_whatsapp_clinic_guest_handoffs h on h.id=o.handoff_id where o.id=v_otp_id and o.otp_sha256=p_otp_sha256 and h.cpf_sha256=encode(sha256(convert_to(regexp_replace(coalesce(p_cpf_digits,''),'[^0-9]','','g'),'UTF8')),'hex')) then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  else
    v_result:=public.eva_patient_first_access_otp_verify(v_otp_id,p_otp_sha256,p_cpf_digits);
    if v_result->>'outcome' <> 'VERIFIED' then return v_result; end if;
  end if;
  return jsonb_build_object('outcome',case when v_done then 'COMPLETED' else 'VERIFIED' end,'otpId',v_otp_id,'reservedUserId',(select bound_user_id from private.eva_patient_first_access_otp_challenges where id=v_otp_id),'email',(select lower(nullif(btrim(l.primary_email),'')) from private.eva_patient_whatsapp_clinic_guest_handoffs h join public.crm_leads l on l.id=h.lead_id and l.empresa_id=h.empresa_id where h.id=p_handoff_id),'phone',(select regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g') from private.eva_patient_whatsapp_clinic_guest_handoffs h join public.crm_leads l on l.id=h.lead_id and l.empresa_id=h.empresa_id where h.id=p_handoff_id));
end; $$;

create or replace function public.eva_patient_first_access_auth_user_lookup(p_otp_id uuid,p_email text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare o private.eva_patient_first_access_otp_challenges; h private.eva_patient_whatsapp_clinic_guest_handoffs; e text:=lower(btrim(coalesce(p_email,''))); u uuid;
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or position('@' in e)<=1 then raise exception 'patient_first_access_auth_lookup_denied' using errcode='42501'; end if;
  select * into o from private.eva_patient_first_access_otp_challenges where id=p_otp_id for share; select * into h from private.eva_patient_whatsapp_clinic_guest_handoffs where id=o.handoff_id for share;
  if o.status<>'VERIFIED' or o.expires_at<=now() or h.guest_state<>'FIRST_CONSULTATION_PENDING' or h.expires_at<=now() or not exists(select 1 from public.crm_leads l where l.id=h.lead_id and l.empresa_id=h.empresa_id and lower(nullif(btrim(l.primary_email),''))=e) then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  select id into u from auth.users where lower(email)=e limit 1; return jsonb_build_object('outcome','READY','userId',u);
end; $$;

create or replace function public.eva_patient_first_access_otp_reserve_user(p_otp_id uuid,p_user_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare o private.eva_patient_first_access_otp_challenges; h private.eva_patient_whatsapp_clinic_guest_handoffs;
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or p_user_id is null then raise exception 'patient_first_access_otp_reserve_user_denied' using errcode='42501'; end if;
  select * into o from private.eva_patient_first_access_otp_challenges where id=p_otp_id for update; select * into h from private.eva_patient_whatsapp_clinic_guest_handoffs where id=o.handoff_id for share;
  if o.status<>'VERIFIED' or o.expires_at<=now() or h.guest_state<>'FIRST_CONSULTATION_PENDING' or h.expires_at<=now() or (o.bound_user_id is not null and o.bound_user_id<>p_user_id) then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  update private.eva_patient_first_access_otp_challenges set bound_user_id=p_user_id,updated_at=now() where id=p_otp_id; return jsonb_build_object('outcome','RESERVED','userId',p_user_id);
end; $$;

create or replace function public.eva_patient_first_access_otp_bind_reserved_account(p_otp_id uuid,p_user_id uuid,p_email text,p_cpf_digits text,p_cnpj_digits text default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare o private.eva_patient_first_access_otp_challenges; r jsonb;
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or p_user_id is null then raise exception 'patient_first_access_otp_bind_reserved_denied' using errcode='42501'; end if;
  select * into o from private.eva_patient_first_access_otp_challenges where id=p_otp_id for update;
  if o.bound_user_id<>p_user_id or o.status<>'VERIFIED' or o.expires_at<=now() then return jsonb_build_object('outcome','UNAVAILABLE'); end if;
  r:=public.eva_patient_first_access_otp_bind_account(p_otp_id,p_user_id,p_email,p_cpf_digits,p_cnpj_digits); return r;
end; $$;

-- The legacy bind remains an implementation detail of the reserved wrapper;
-- callers cannot bypass the OTP lock/reservation boundary.
revoke execute on function public.eva_patient_first_access_otp_bind_account(uuid,uuid,text,text,text) from service_role;

revoke all on function public.eva_patient_first_access_otp_candidates(integer),public.eva_patient_first_access_otp_delivery_failed(uuid),public.eva_patient_first_access_otp_context(uuid,text,text),public.eva_patient_first_access_auth_user_lookup(uuid,text),public.eva_patient_first_access_otp_reserve_user(uuid,uuid),public.eva_patient_first_access_otp_bind_reserved_account(uuid,uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.eva_patient_first_access_otp_candidates(integer),public.eva_patient_first_access_otp_delivery_failed(uuid),public.eva_patient_first_access_otp_context(uuid,text,text),public.eva_patient_first_access_auth_user_lookup(uuid,text),public.eva_patient_first_access_otp_reserve_user(uuid,uuid),public.eva_patient_first_access_otp_bind_reserved_account(uuid,uuid,text,text,text) to service_role;
commit;
