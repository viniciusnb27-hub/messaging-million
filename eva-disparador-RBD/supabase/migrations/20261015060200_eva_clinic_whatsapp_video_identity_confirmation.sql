-- WhatsApp may request an individual emergency-session link only after the
-- current inbound message confirms the CPF for the verified phone identity.
-- This migration stores verification state and bounded counters only; CPF is
-- compared in memory inside the service-only RPC and is never persisted here.
begin;

create table private.eva_clinic_whatsapp_video_identity_checks (
  conversation_id uuid primary key references public.conversations(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  status text not null default 'PENDING' check (status in ('PENDING','CONSUMED','BLOCKED')),
  failed_attempts integer not null default 0 check (failed_attempts between 0 and 3),
  window_started_at timestamptz,
  expires_at timestamptz not null default clock_timestamp()+interval '10 minutes',
  last_request_key uuid not null,
  last_attempt_key uuid,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp()
);
alter table private.eva_clinic_whatsapp_video_identity_checks enable row level security;
revoke all on private.eva_clinic_whatsapp_video_identity_checks from public,anon,authenticated,service_role;

-- Retire the old service-only signature so a stale Function cannot bypass the
-- CPF confirmation boundary after this migration is applied.
drop function public.eva_clinic_whatsapp_video_session_claim(uuid,uuid);

create function public.eva_clinic_whatsapp_video_session_claim(
  p_conversation_id uuid,
  p_idempotency_key uuid,
  p_confirmed_cpf text default null
) returns jsonb
language plpgsql security definer
set search_path=pg_catalog,public,private,auth
as $$
declare
  v_conv public.conversations;
  v_lead public.crm_leads;
  v_cfg public.eva_clinic_product_config;
  v_session private.eva_clinic_whatsapp_video_sessions;
  v_check private.eva_clinic_whatsapp_video_identity_checks;
  v_phone text;
  v_cpf text;
  v_actor uuid;
  v_candidate_count integer;
  v_phone_attempts integer;
  v_command public.eva_commands;
  v_now timestamptz:=clock_timestamp();
begin
  if auth.role() is distinct from 'service_role'
     or p_conversation_id is null or p_idempotency_key is null then
    raise exception 'WhatsApp video command denied' using errcode='42501';
  end if;

  select * into v_conv from public.conversations
   where id=p_conversation_id and archived_at is null and status='active' for share;
  if not found then return jsonb_build_object('outcome','DENIED'); end if;
  v_phone:=private.eva_patient_principal_phone(v_conv.contact_number);
  if v_phone is null then return jsonb_build_object('outcome','DENIED'); end if;

  -- Serialize per normalized WhatsApp phone so creating another conversation
  -- cannot reset the bounded one-hour confirmation attempt budget.
  perform pg_advisory_xact_lock(hashtextextended('clinic.whatsapp.video.phone:'||v_phone,0));
  perform pg_advisory_xact_lock(hashtextextended('clinic.whatsapp.video.conversation:'||p_conversation_id::text,0));

  insert into private.eva_clinic_whatsapp_video_identity_checks(
    conversation_id,empresa_id,status,failed_attempts,window_started_at,expires_at,last_request_key
  ) values (p_conversation_id,v_conv.empresa_id,'PENDING',0,null,v_now+interval '10 minutes',p_idempotency_key)
  on conflict (conversation_id) do nothing;
  select * into v_check from private.eva_clinic_whatsapp_video_identity_checks
   where conversation_id=p_conversation_id for update;

  -- A same-job retry of the first prompt remains a prompt. It cannot convert
  -- the CPF from that original message into a confirmation.
  if v_check.last_request_key=p_idempotency_key then
    return jsonb_build_object('outcome','NEED_CPF');
  end if;

  if v_check.status='BLOCKED' or v_check.failed_attempts>=3 then
    return jsonb_build_object('outcome','DENIED');
  end if;
  if v_check.status='PENDING' and v_check.expires_at<=v_now then
    update private.eva_clinic_whatsapp_video_identity_checks
       set expires_at=v_now+interval '10 minutes',last_request_key=p_idempotency_key,updated_at=v_now
     where conversation_id=p_conversation_id;
    return jsonb_build_object('outcome','NEED_CPF');
  end if;
  if p_confirmed_cpf is null or p_confirmed_cpf !~ '^[0-9]{11}$' then
    if v_check.status='CONSUMED' then return jsonb_build_object('outcome','DENIED'); end if;
    update private.eva_clinic_whatsapp_video_identity_checks
       set last_request_key=p_idempotency_key,updated_at=v_now where conversation_id=p_conversation_id;
    return jsonb_build_object('outcome','NEED_CPF');
  end if;
  if v_check.last_attempt_key=p_idempotency_key then
    return jsonb_build_object('outcome','DENIED');
  end if;

  -- Match the patient-auth identifier budget (three attempts per hour),
  -- keyed by the already-stored normalized conversation phone.
  select coalesce(sum(checks.failed_attempts),0)::integer into v_phone_attempts
    from private.eva_clinic_whatsapp_video_identity_checks checks
    join public.conversations conv on conv.id=checks.conversation_id
   where private.eva_patient_principal_phone(conv.contact_number)=v_phone
     and checks.window_started_at>v_now-interval '1 hour';
  if v_phone_attempts>=3 then
    update private.eva_clinic_whatsapp_video_identity_checks
       set status='BLOCKED',updated_at=v_now where conversation_id=p_conversation_id;
    return jsonb_build_object('outcome','DENIED');
  end if;

  -- Establish the same neutral CPF prompt before checking whether this phone
  -- has a patient record; otherwise prompt wording would enumerate accounts.
  select * into v_lead from public.crm_leads
   where conversation_id=p_conversation_id and empresa_id=v_conv.empresa_id for share;
  if not found or v_phone is distinct from private.eva_patient_principal_phone(v_lead.contact_number) then
    v_candidate_count:=0;
  else
    select c.* into v_cfg
      from public.eva_clinic_product_config c
      join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
     where c.empresa_id=v_conv.empresa_id and c.provider_key='MOBIMEDICAL'
       and c.enabled and c.effect_mode='ACTIVE' and c.default_agent_id is not null and c.base_url is not null
       for share;
    if v_cfg.id is not null and exists(
      select 1 from public.agents a
      join public.agent_clinic_config ac on ac.agent_id=a.id and ac.magic_link_enabled
      where a.id=v_conv.agent_id and a.empresa_id=v_conv.empresa_id and a.status='active'
    ) then
      -- Require one and only one canonical identity whose Auth phone is
      -- confirmed and exactly matches WhatsApp, CRM and the identity profile.
      select count(*)::integer into v_candidate_count
        from public.eva_client_auth_links al
        join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
        join auth.users u on u.id=al.user_id and u.phone_confirmed_at is not null
          and u.deleted_at is null and not coalesce(u.is_anonymous,false)
          and (u.banned_until is null or u.banned_until<=v_now)
        join public.eva_clinic_provider_bindings b
          on b.empresa_id=al.empresa_id and b.client_id=al.client_id
          and b.product_id=v_cfg.product_id and b.provider_key='MOBIMEDICAL'
          and b.status='ACTIVE' and b.last_verified_at is not null
          and b.metadata->>'identityHashScheme'='sha256-cpf-digits-v1'
          and b.provider_client_ref_hash=encode(sha256(convert_to(ip.cpf_digits,'UTF8')),'hex')
       where al.empresa_id=v_conv.empresa_id and al.client_id=v_lead.id and al.status='ACTIVE'
         and private.eva_patient_principal_phone(u.phone)=v_phone
         and private.eva_patient_principal_phone(ip.phone)=v_phone
         and not exists(
           select 1 from auth.users other_u
            where other_u.id<>u.id and other_u.phone_confirmed_at is not null
              and other_u.deleted_at is null and not coalesce(other_u.is_anonymous,false)
              and (other_u.banned_until is null or other_u.banned_until<=v_now)
              and private.eva_patient_principal_phone(other_u.phone)=v_phone
         )
         and not exists(
           select 1 from public.eva_client_auth_links other_al
           join public.eva_identity_profiles other_ip on other_ip.user_id=other_al.user_id and other_ip.status='active'
            where other_al.empresa_id=al.empresa_id and other_al.status='ACTIVE'
              and other_al.user_id<>al.user_id
              and private.eva_patient_principal_phone(other_ip.phone)=v_phone
         )
         and private.eva_clinic_valid_cpf(ip.cpf_digits);
      if v_candidate_count=1 then
        select ip.cpf_digits,al.user_id into v_cpf,v_actor
          from public.eva_client_auth_links al
          join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
          join auth.users u on u.id=al.user_id and u.phone_confirmed_at is not null
            and u.deleted_at is null and not coalesce(u.is_anonymous,false)
            and (u.banned_until is null or u.banned_until<=v_now)
          join public.eva_clinic_provider_bindings b
            on b.empresa_id=al.empresa_id and b.client_id=al.client_id
            and b.product_id=v_cfg.product_id and b.provider_key='MOBIMEDICAL'
            and b.status='ACTIVE' and b.last_verified_at is not null
            and b.metadata->>'identityHashScheme'='sha256-cpf-digits-v1'
            and b.provider_client_ref_hash=encode(sha256(convert_to(ip.cpf_digits,'UTF8')),'hex')
         where al.empresa_id=v_conv.empresa_id and al.client_id=v_lead.id and al.status='ACTIVE'
           and private.eva_patient_principal_phone(u.phone)=v_phone
           and private.eva_patient_principal_phone(ip.phone)=v_phone
            and not exists(
              select 1 from auth.users other_u
               where other_u.id<>u.id and other_u.phone_confirmed_at is not null
                 and other_u.deleted_at is null and not coalesce(other_u.is_anonymous,false)
                 and (other_u.banned_until is null or other_u.banned_until<=v_now)
                 and private.eva_patient_principal_phone(other_u.phone)=v_phone
            )
            and not exists(
              select 1 from public.eva_client_auth_links other_al
              join public.eva_identity_profiles other_ip on other_ip.user_id=other_al.user_id and other_ip.status='active'
               where other_al.empresa_id=al.empresa_id and other_al.status='ACTIVE'
                 and other_al.user_id<>al.user_id
                 and private.eva_patient_principal_phone(other_ip.phone)=v_phone
            )
           and private.eva_clinic_valid_cpf(ip.cpf_digits)
         limit 1 for share of al,ip,u,b;
        if v_actor is null or v_cpf is null then v_candidate_count:=0; end if;
      end if;
    else
      v_candidate_count:=0;
    end if;
  end if;

  -- The supplied CPF is transient input. It is never persisted in verification
  -- rows, command payloads, event payloads, or application logs.
  if v_candidate_count<>1 or not private.eva_clinic_valid_cpf(p_confirmed_cpf)
     or p_confirmed_cpf is distinct from v_cpf then
    update private.eva_clinic_whatsapp_video_identity_checks
       set failed_attempts=case when window_started_at is null or window_started_at<=v_now-interval '1 hour' then 1 else failed_attempts+1 end,
           window_started_at=case when window_started_at is null or window_started_at<=v_now-interval '1 hour' then v_now else window_started_at end,
           last_attempt_key=p_idempotency_key,
           status=case when v_phone_attempts+1>=3 then 'BLOCKED'
             when v_check.status='CONSUMED' then 'CONSUMED' else 'PENDING' end,
           updated_at=v_now
     where conversation_id=p_conversation_id;
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
      values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp_video_session',p_conversation_id,
        'clinic.whatsapp.video-session.identity-denied','CLINIC_OPERATION',
        jsonb_build_object('outcome','DENIED','externalEffects',false));
    return jsonb_build_object('outcome','DENIED');
  end if;

  -- Revalidate identity before any idempotent URL replay. A different inbound
  -- job cannot mint another session for this conversation, even after UNKNOWN.
  select * into v_session from private.eva_clinic_whatsapp_video_sessions
   where conversation_id=p_conversation_id and idempotency_key=p_idempotency_key for update;
  if found then
    if exists(select 1 from public.eva_commands c where c.id=v_session.command_id and c.actor_user_id=v_actor) then
      if v_session.status='ACTIVE' then
        return jsonb_build_object('outcome','ACTIVE','sessionUrl',v_session.magic_link);
      elsif v_session.status='COMMIT_PENDING' then
        return jsonb_build_object('outcome','PENDING');
      end if;
    end if;
    return jsonb_build_object('outcome','DENIED');
  end if;
  if exists(select 1 from private.eva_clinic_whatsapp_video_sessions where conversation_id=p_conversation_id)
     or v_check.status<>'PENDING' then
    return jsonb_build_object('outcome','DENIED');
  end if;

  update private.eva_clinic_whatsapp_video_identity_checks
     set status='CONSUMED',last_attempt_key=p_idempotency_key,updated_at=v_now
   where conversation_id=p_conversation_id;

  insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id)
  values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp.video-session','clinic.whatsapp_video_session',p_conversation_id,p_idempotency_key::text,
    jsonb_build_object('conversationId',p_conversation_id,'leadId',v_lead.id),'EXECUTING','system.internal','HIGH',true,false,
    'CLINIC_OPERATION',jsonb_build_object('externalEffects',false),v_actor) returning * into v_command;
  insert into private.eva_clinic_whatsapp_video_sessions(empresa_id,product_id,conversation_id,beneficiary_client_id,command_id,idempotency_key,status)
  values(v_conv.empresa_id,v_cfg.product_id,p_conversation_id,v_lead.id,v_command.id,p_idempotency_key,'COMMIT_PENDING') returning * into v_session;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp_video_session',v_session.id,'clinic.whatsapp.video-session.claimed','CLINIC_OPERATION',
    jsonb_build_object('conversationId',p_conversation_id,'externalEffects',false),v_command.id,v_actor);
  return jsonb_build_object('outcome','CLAIMED','attemptId',v_session.id,'patientCpf',v_cpf,
    'providerBaseUrl',v_cfg.base_url,'providerAgentId',v_cfg.default_agent_id);
end;
$$;
revoke all on function public.eva_clinic_whatsapp_video_session_claim(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_whatsapp_video_session_claim(uuid,uuid,text) to service_role;

commit;
