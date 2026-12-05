begin;

-- Dedicated patient self-registration sender. This route is explicit in
-- config.metadata and deliberately has no inbound agent/device binding.
insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,
  risk_class,requires_human_approval,external_effect
)
values(
  'patient.self_registration_sender.configure','PATIENT','PROVIDER_CONFIG',
  'UPSERT_RECORD','org.manage','HIGH',true,false
)
on conflict(command_type) do nothing;

create or replace function private.eva_patient_self_registration_active_route()
returns table(empresa_id uuid,agent_id uuid,device_id uuid,provider text,api_url text,instance_name text)
language sql
stable
security definer
set search_path = ''
as $$
  with exclusive_routes as (
    select config.empresa_id,agent.id agent_id,device.id device_id,
           device.provider::text provider,device.api_url,device.instance_name
      from public.eva_clinic_product_config config
      join public.eva_products product
        on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
      join public.agents agent
        on agent.id=case when (config.metadata->>'patientRegistrationAgentId') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
          then (config.metadata->>'patientRegistrationAgentId')::uuid end
       and agent.empresa_id=config.empresa_id and agent.type='receptive' and agent.status='active'
       and agent.restrictions='PATIENT_SELF_REGISTRATION_OTP_ONLY'
       and not agent.crm_enabled and agent.followup_max=0
      join public.devices device
        on device.id=case when (config.metadata->>'patientRegistrationDeviceId') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
          then (config.metadata->>'patientRegistrationDeviceId')::uuid end
       and device.status='connected' and device.provider='uazapi'
      join public.device_empresa_assignments assignment
        on assignment.device_id=device.id and assignment.empresa_id=config.empresa_id
       and assignment.released_at is null
     where config.provider_key='MOBIMEDICAL'
       and (coalesce(config.metadata,'{}'::jsonb) ? 'patientRegistrationAgentId'
         or coalesce(config.metadata,'{}'::jsonb) ? 'patientRegistrationDeviceId')
       and not exists(select 1 from public.agent_devices binding where binding.agent_id=agent.id)
       and not exists(select 1 from public.blast_campaigns campaign where campaign.agent_id=agent.id)
       and not exists(select 1 from private.eva_whatsapp_agent_reply_scopes scope where scope.agent_id=agent.id)
       and not exists(select 1 from public.agent_message_jobs job where job.agent_id=agent.id)
  ), legacy_routes as (
    -- Preserve the pre-existing resolver exactly for configs with neither
    -- explicit registration metadata key. Any partial/invalid explicit config
    -- is fail-closed and cannot fall through to the clinical default.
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
     where config.provider_key='MOBIMEDICAL'
       and not (coalesce(config.metadata,'{}'::jsonb) ? 'patientRegistrationAgentId'
         or coalesce(config.metadata,'{}'::jsonb) ? 'patientRegistrationDeviceId')
  ), selected_routes as (
    select * from exclusive_routes
    union all
    select * from legacy_routes
  )
  select route.empresa_id,route.agent_id,route.device_id,route.provider,route.api_url,route.instance_name
    from selected_routes route
   where (select count(*) from selected_routes)=1;
$$;

create or replace function public.eva_patient_self_registration_sender_configure(
  p_empresa_id uuid,
  p_product_id uuid,
  p_device_id uuid,
  p_actor_user_id uuid,
  p_authorization_reference text,
  p_reason text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private,auth
as $$
declare
  v_config public.eva_clinic_product_config;
  v_actor uuid:=private.eva_resolve_profile_user_id(p_actor_user_id);
  v_device public.devices;
  v_agent_id uuid:=gen_random_uuid();
  v_command_id uuid:=gen_random_uuid();
  v_payload jsonb;
  v_command public.eva_commands;
  v_result jsonb;
  v_capabilities text[];
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_product_id is null or p_device_id is null
    or p_actor_user_id is null
    or char_length(btrim(coalesce(p_authorization_reference,''))) not between 8 and 300
    or char_length(btrim(coalesce(p_reason,''))) not between 8 and 300
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 50 and 70
    or btrim(p_idempotency_key) !~ '^patient-registration-sender:[a-f0-9]{40}$' then
    raise exception 'patient_registration_sender_invalid' using errcode='22023';
  end if;
  if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false)
    or not coalesce(private.eva_is_c_level_owner(v_actor),false) then
    raise exception 'patient_registration_sender_actor_denied' using errcode='42501';
  end if;
  -- eva_has_capability intentionally grants the service role a bypass. Check
  -- the named actor's persisted capability set directly, not the caller JWT.
  v_capabilities:=private.eva_effective_capabilities(p_empresa_id,v_actor);
  if not coalesce(private.eva_is_member(p_empresa_id,v_actor),false)
    or not coalesce('*'=any(v_capabilities) or 'org.manage'=any(v_capabilities),false) then
    raise exception 'patient_registration_sender_actor_denied' using errcode='42501';
  end if;

  select * into v_config from public.eva_clinic_product_config
   where empresa_id=p_empresa_id and product_id=p_product_id and provider_key='MOBIMEDICAL'
   for update;
  if not found then
    raise exception 'patient_registration_sender_config_required' using errcode='22023';
  end if;
  perform 1 from public.eva_products
   where id=p_product_id and code='MOBIMEDICAL' and status='active' for share;
  if not found then
    raise exception 'patient_registration_sender_config_required' using errcode='22023';
  end if;

  v_payload:=jsonb_build_object(
    'deviceId',p_device_id,'authorizationReference',btrim(p_authorization_reference),
    'reason',btrim(p_reason)
  );
  select * into v_command from public.eva_commands
   where empresa_id=p_empresa_id and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.command_type is distinct from 'patient.self_registration_sender.configure'
      or v_command.actor_user_id is distinct from v_actor
      or v_command.product_id is distinct from p_product_id
      or v_command.payload is distinct from v_payload then
      raise exception 'patient_registration_sender_idempotency_conflict' using errcode='22023';
    end if;
    if not exists(select 1 from private.eva_patient_self_registration_active_route() route
      where route.empresa_id=p_empresa_id and route.agent_id=(v_command.result->>'agentId')::uuid
        and route.device_id=p_device_id) then
      raise exception 'patient_registration_sender_route_unavailable' using errcode='22023';
    end if;
    return v_command.result;
  end if;

  if coalesce(v_config.metadata,'{}'::jsonb) ? 'patientRegistrationAgentId'
    or coalesce(v_config.metadata,'{}'::jsonb) ? 'patientRegistrationDeviceId' then
    raise exception 'patient_registration_sender_already_configured' using errcode='22023';
  end if;
  select * into v_device from public.devices
   where id=p_device_id and provider='uazapi' and status='connected' for share;
  if not found then
    raise exception 'patient_registration_sender_device_unavailable' using errcode='22023';
  end if;
  perform 1 from public.device_empresa_assignments
   where device_id=p_device_id and empresa_id=p_empresa_id and released_at is null for share;
  if not found then
    raise exception 'patient_registration_sender_device_unavailable' using errcode='22023';
  end if;

  insert into public.agents(
    id,user_id,empresa_id,name,type,status,llm_api_key,prompt_compiled,
    custom_prompt_enabled,followup_start_message,followup_max,followup_interval_minutes,
    restrictions,crm_enabled,crm_pipeline_id,crm_default_stage_id
  ) values(
    v_agent_id,v_actor,p_empresa_id,'MobiMedical patient registration OTP','receptive','active',
    null,null,false,0,0,0,'PATIENT_SELF_REGISTRATION_OTP_ONLY',false,null,null
  );

  update public.eva_clinic_product_config
     set metadata=coalesce(metadata,'{}'::jsonb)||jsonb_build_object(
       'patientRegistrationAgentId',v_agent_id,
       'patientRegistrationDeviceId',p_device_id
     ),updated_by=v_actor,updated_at=now()
   where id=v_config.id;

  if exists(select 1 from public.agent_devices where agent_id=v_agent_id)
    or exists(select 1 from public.blast_campaigns where agent_id=v_agent_id)
    or exists(select 1 from private.eva_whatsapp_agent_reply_scopes where agent_id=v_agent_id)
    or exists(select 1 from public.agent_message_jobs where agent_id=v_agent_id)
    or not exists(select 1 from private.eva_patient_self_registration_active_route() route
      where route.empresa_id=p_empresa_id and route.agent_id=v_agent_id and route.device_id=p_device_id) then
    raise exception 'patient_registration_sender_route_unavailable' using errcode='22023';
  end if;

  v_result:=jsonb_build_object(
    'outcome','READY','externalEffects',false,'empresaId',p_empresa_id,
    'productId',p_product_id,'agentId',v_agent_id,'deviceId',p_device_id,
    'provider','uazapi','authorizationReference',btrim(p_authorization_reference)
  );
  insert into public.eva_commands(
    id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,
    dry_run,reason_code,result,actor_user_id,approved_by,approved_at
  ) values(
    v_command_id,p_empresa_id,p_product_id,'patient.self_registration_sender.configure',
    'patient.registration_sender',v_agent_id,btrim(p_idempotency_key),v_payload,'EXECUTED',
    'org.manage','HIGH',false,false,'CLEVEL_DECISION',v_result,v_actor,v_actor,now()
  );
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,
    payload,causation_id,actor_user_id
  ) values(
    p_empresa_id,p_product_id,'patient.registration_sender',v_agent_id,
    'patient.self_registration_sender.configured','CLEVEL_DECISION',
    v_payload||jsonb_build_object('agentId',v_agent_id,'externalEffects',false),
    v_command_id,v_actor
  );
  return v_result;
end;
$$;

revoke all on function private.eva_patient_self_registration_active_route()
  from public,anon,authenticated,service_role;
revoke all on function public.eva_patient_self_registration_sender_configure(uuid,uuid,uuid,uuid,text,text,text)
  from public,anon,authenticated;
grant execute on function public.eva_patient_self_registration_sender_configure(uuid,uuid,uuid,uuid,text,text,text)
  to service_role;

commit;
