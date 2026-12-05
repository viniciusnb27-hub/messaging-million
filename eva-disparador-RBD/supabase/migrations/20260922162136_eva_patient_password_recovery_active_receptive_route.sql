begin;

-- Recovery is an identity flow, not a clinical-provider flow.  Its transport
-- may use only one currently active tenant-bound receptive route; a configured
-- clinic default agent is intentionally not a substitute for this proof.
create or replace function private.eva_patient_password_recovery_select_active_receptive_device(
  p_empresa_id uuid
)
returns uuid
language sql
security definer
set search_path = pg_catalog, public, private
as $$
  select case
    when count(*) = 1 then (array_agg(candidate.device_id))[1]
    else null::uuid
  end
  from (
    select device.id as device_id
    from public.devices device
    join public.device_empresa_assignments assignment
      on assignment.device_id = device.id
     and assignment.empresa_id = p_empresa_id
     and assignment.released_at is null
    join public.agent_devices binding
      on binding.device_id = device.id
     and binding.lifecycle = 'active'
    join public.agents agent
      on agent.id = binding.agent_id
     and agent.empresa_id = p_empresa_id
     and agent.type = 'receptive'
     and agent.status = 'active'
    where device.status = 'connected'
      and device.provider = 'uazapi'
  ) candidate;
$$;
revoke all on function private.eva_patient_password_recovery_select_active_receptive_device(uuid)
  from public, anon, authenticated, service_role;

create or replace function public.eva_patient_password_recovery_start(p_identifier text,p_request_ip_hash text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare v text:=lower(btrim(coalesce(p_identifier,''))); d text:=regexp_replace(v,'[^0-9]','','g'); p public.eva_identity_profiles; l public.crm_leads; n integer; cid uuid; v_auth_phone text; v_lead_count integer; v_device_id uuid;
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
  select private.eva_patient_password_recovery_select_active_receptive_device(l.empresa_id) into v_device_id;
  if v_device_id is null then return jsonb_build_object('outcome','ACCEPTED'); end if;
  if exists(select 1 from private.eva_patient_password_recovery_challenges x where x.phone=v_auth_phone and x.status in ('ISSUED','PASSWORD_UPDATE_CLAIMED') and x.expires_at>now()) then return jsonb_build_object('outcome','ACCEPTED'); end if;
  if (select count(*) from private.eva_patient_password_recovery_challenges x where x.phone=v_auth_phone and x.created_at>now()-interval '1 hour')>=3 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  if (select count(*) from private.eva_patient_password_recovery_challenges x where x.request_ip_hash=p_request_ip_hash and x.created_at>now()-interval '1 hour')>=10 then return jsonb_build_object('outcome','ACCEPTED'); end if;
  insert into private.eva_patient_password_recovery_challenges(user_id,empresa_id,device_id,phone,expires_at,request_ip_hash) values(p.user_id,l.empresa_id,v_device_id,v_auth_phone,now()+interval '10 minutes',p_request_ip_hash) returning id into cid;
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
      and c.delivery_generation<3
      and c.device_id = private.eva_patient_password_recovery_select_active_receptive_device(c.empresa_id)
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
   and c.device_id = private.eva_patient_password_recovery_select_active_receptive_device(c.empresa_id);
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
   and c.device_id = private.eva_patient_password_recovery_select_active_receptive_device(c.empresa_id)
   and exists(select 1 from public.message_delivery_outbox o where o.id=p_outbox_id and o.device_id=c.device_id);
 return found;
end; $$;

revoke all on function public.eva_patient_password_recovery_start(text,text),public.eva_patient_password_recovery_candidates(integer),public.eva_patient_password_recovery_issue(uuid,text),public.eva_patient_password_recovery_delivery_record(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_patient_password_recovery_start(text,text),public.eva_patient_password_recovery_candidates(integer),public.eva_patient_password_recovery_issue(uuid,text),public.eva_patient_password_recovery_delivery_record(uuid,uuid) to service_role;

commit;
