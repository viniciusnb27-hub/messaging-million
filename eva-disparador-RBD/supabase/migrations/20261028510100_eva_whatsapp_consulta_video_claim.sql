-- C2: pelo número de WhatsApp cadastrado, a vídeo sai sem CPF, OTP ou PIN (decisão do dono, 26/10).
-- Vale para o titular e para o dependente com cadastro e WhatsApp próprios. Quem fala de outro número
-- continua no comando com CPF (eva_clinic_whatsapp_video_session_claim).
-- Mesma identidade exigida pelo comando antigo (uma única pessoa com Auth confirmado, telefone igual no
-- WhatsApp, no CRM e no perfil, vínculo ativo com o provedor), mas sem digitar o CPF: o CPF só sai daqui
-- para a Edge, em memória, e nunca é gravado. Até 3 sessões por conversa por dia; o link ativo recente é
-- reaproveitado. SECURITY DEFINER (justificativa): lê auth.users e o schema private; EXECUTE só do
-- service_role. Atrás da flag eva.whatsapp_cadastro_chat (desligada).
-- dono: Ederson (Diretoria) liga a flag com o coordenador, depois da C1.
begin;

create function public.eva_whatsapp_consulta_video_claim(p_conversation_id uuid,p_idempotency_key uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare
 v_conv public.conversations; v_lead public.crm_leads; v_cfg public.eva_clinic_product_config;
 v_session private.eva_clinic_whatsapp_video_sessions; v_phone text; v_cpf text; v_actor uuid;
 v_count integer; v_command public.eva_commands; v_now timestamptz:=clock_timestamp();
begin
 if auth.role() is distinct from 'service_role' or p_conversation_id is null or p_idempotency_key is null then
  raise exception 'WhatsApp video command denied' using errcode='42501';
 end if;
 select * into v_conv from public.conversations where id=p_conversation_id and archived_at is null and status='active' for share;
 if not found or not private.eva_patient_plan_flag(v_conv.empresa_id,'eva.whatsapp_cadastro_chat') then
  return jsonb_build_object('outcome','DENIED');
 end if;
 v_phone:=private.eva_patient_principal_phone(v_conv.contact_number);
 if v_phone is null then return jsonb_build_object('outcome','DENIED'); end if;
 perform pg_advisory_xact_lock(hashtextextended('clinic.whatsapp.video.conversation:'||p_conversation_id::text,0));

 select * into v_lead from public.crm_leads where conversation_id=p_conversation_id and empresa_id=v_conv.empresa_id for share;
 if not found or v_phone is distinct from private.eva_patient_principal_phone(v_lead.contact_number) then
  return jsonb_build_object('outcome','DENIED');
 end if;
 select c.* into v_cfg from public.eva_clinic_product_config c
  join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
  where c.empresa_id=v_conv.empresa_id and c.provider_key='MOBIMEDICAL' and c.enabled and c.effect_mode='ACTIVE'
    and c.default_agent_id is not null and c.base_url is not null for share;
 if v_cfg.id is null or not exists(
   select 1 from public.agents a join public.agent_clinic_config ac on ac.agent_id=a.id and ac.magic_link_enabled
    where a.id=v_conv.agent_id and a.empresa_id=v_conv.empresa_id and a.status='active') then
  return jsonb_build_object('outcome','DENIED');
 end if;

 select count(*)::integer into v_count
  from public.eva_client_auth_links al
  join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
  join auth.users u on u.id=al.user_id and u.phone_confirmed_at is not null and u.deleted_at is null
   and not coalesce(u.is_anonymous,false) and (u.banned_until is null or u.banned_until<=v_now)
  join public.eva_clinic_provider_bindings b on b.empresa_id=al.empresa_id and b.client_id=al.client_id
   and b.product_id=v_cfg.product_id and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE'
   and b.last_verified_at is not null and b.metadata->>'identityHashScheme'='sha256-cpf-digits-v1'
   and b.provider_client_ref_hash=encode(sha256(convert_to(ip.cpf_digits,'UTF8')),'hex')
  where al.empresa_id=v_conv.empresa_id and al.client_id=v_lead.id and al.status='ACTIVE'
   and private.eva_patient_principal_phone(u.phone)=v_phone and private.eva_patient_principal_phone(ip.phone)=v_phone
   and not exists(select 1 from auth.users o where o.id<>u.id and o.phone_confirmed_at is not null and o.deleted_at is null
     and not coalesce(o.is_anonymous,false) and (o.banned_until is null or o.banned_until<=v_now)
     and private.eva_patient_principal_phone(o.phone)=v_phone)
   and not exists(select 1 from public.eva_client_auth_links oal
     join public.eva_identity_profiles oip on oip.user_id=oal.user_id and oip.status='active'
     where oal.empresa_id=al.empresa_id and oal.status='ACTIVE' and oal.user_id<>al.user_id
     and private.eva_patient_principal_phone(oip.phone)=v_phone)
   and private.eva_clinic_valid_cpf(ip.cpf_digits);
 if v_count<>1 then return jsonb_build_object('outcome','DENIED'); end if;
 select ip.cpf_digits,al.user_id into v_cpf,v_actor
  from public.eva_client_auth_links al join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
  where al.empresa_id=v_conv.empresa_id and al.client_id=v_lead.id and al.status='ACTIVE' limit 1;
 if v_cpf is null or v_actor is null then return jsonb_build_object('outcome','DENIED'); end if;

 -- Repetição do mesmo job devolve o mesmo resultado; link ativo recente é reaproveitado.
 select * into v_session from private.eva_clinic_whatsapp_video_sessions
  where conversation_id=p_conversation_id and idempotency_key=p_idempotency_key for update;
 if found then
  if v_session.status='ACTIVE' then return jsonb_build_object('outcome','ACTIVE','sessionUrl',v_session.magic_link); end if;
  if v_session.status='COMMIT_PENDING' then return jsonb_build_object('outcome','PENDING'); end if;
  return jsonb_build_object('outcome','DENIED');
 end if;
 select * into v_session from private.eva_clinic_whatsapp_video_sessions
  where conversation_id=p_conversation_id and status='ACTIVE' and magic_link is not null
    and updated_at>v_now-interval '2 hours' order by created_at desc limit 1;
 if found then return jsonb_build_object('outcome','ACTIVE','sessionUrl',v_session.magic_link); end if;
 if exists(select 1 from private.eva_clinic_whatsapp_video_sessions where conversation_id=p_conversation_id and status='COMMIT_PENDING'
     and updated_at>v_now-interval '10 minutes') then return jsonb_build_object('outcome','PENDING'); end if;
 if (select count(*) from private.eva_clinic_whatsapp_video_sessions
      where conversation_id=p_conversation_id and created_at>v_now-interval '1 day')>=3 then
  return jsonb_build_object('outcome','DENIED');
 end if;

 insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id)
 values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp.video-session','clinic.whatsapp_video_session',p_conversation_id,p_idempotency_key::text,
  jsonb_build_object('conversationId',p_conversation_id,'leadId',v_lead.id,'identity','WHATSAPP_PHONE'),'EXECUTING','system.internal','HIGH',true,false,
  'CLINIC_OPERATION',jsonb_build_object('externalEffects',false),v_actor) returning * into v_command;
 insert into private.eva_clinic_whatsapp_video_sessions(empresa_id,product_id,conversation_id,beneficiary_client_id,command_id,idempotency_key,status)
 values(v_conv.empresa_id,v_cfg.product_id,p_conversation_id,v_lead.id,v_command.id,p_idempotency_key,'COMMIT_PENDING') returning * into v_session;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp_video_session',v_session.id,'clinic.whatsapp.video-session.claimed','CLINIC_OPERATION',
  jsonb_build_object('conversationId',p_conversation_id,'channel','whatsapp','identity','WHATSAPP_PHONE','externalEffects',false),v_command.id,v_actor);
 return jsonb_build_object('outcome','CLAIMED','attemptId',v_session.id,'patientCpf',v_cpf,
  'providerBaseUrl',v_cfg.base_url,'providerAgentId',v_cfg.default_agent_id);
end; $$;
revoke all on function public.eva_whatsapp_consulta_video_claim(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_whatsapp_consulta_video_claim(uuid,uuid) to service_role;

commit;
