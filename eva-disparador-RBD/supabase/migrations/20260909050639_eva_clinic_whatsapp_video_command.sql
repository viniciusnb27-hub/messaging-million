-- WhatsApp is a transport, never a clinical identity authority.  This command
-- resolves the existing EVA patient from the conversation and keeps the
-- provider-only document inside a service-role RPC result.
begin;

create table private.eva_clinic_whatsapp_video_sessions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  beneficiary_client_id uuid not null references public.crm_leads(id) on delete restrict,
  command_id uuid not null references public.eva_commands(id) on delete restrict,
  idempotency_key uuid not null,
  status text not null check (status in ('COMMIT_PENDING','ACTIVE','UNKNOWN')),
  consultation_code text,
  magic_link text,
  safe_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, idempotency_key)
);
alter table private.eva_clinic_whatsapp_video_sessions enable row level security;
revoke all on private.eva_clinic_whatsapp_video_sessions from public, anon, authenticated, service_role;

insert into public.eva_command_catalog(command_type, domain, record_type, mutation_mode, required_capability, risk_class, requires_human_approval, external_effect)
values ('clinic.whatsapp.video-session', 'CLINIC', 'VIDEO_SESSION', 'CUSTOM', 'system.internal', 'HIGH', false, true)
on conflict (command_type) do update set active=true, external_effect=true;

create or replace function public.eva_clinic_whatsapp_video_session_claim(p_conversation_id uuid, p_idempotency_key uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare v_conv public.conversations; v_lead public.crm_leads; v_cfg public.eva_clinic_product_config;
  v_session private.eva_clinic_whatsapp_video_sessions; v_cpf text; v_actor uuid; v_command public.eva_commands;
begin
 if auth.role() is distinct from 'service_role' or p_conversation_id is null or p_idempotency_key is null then raise exception 'WhatsApp video command denied' using errcode='42501'; end if;
 select * into v_conv from public.conversations where id=p_conversation_id and archived_at is null and status='active' for share;
 select * into v_lead from public.crm_leads where conversation_id=p_conversation_id and empresa_id=v_conv.empresa_id for share;
 if v_conv.id is null or v_lead.id is null or regexp_replace(coalesce(v_conv.contact_number,''),'[^0-9]','','g')<>regexp_replace(coalesce(v_lead.contact_number,''),'[^0-9]','','g') then return jsonb_build_object('outcome','DENIED'); end if;
 select c.* into v_cfg from public.eva_clinic_product_config c join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
  where c.empresa_id=v_conv.empresa_id and c.provider_key='MOBIMEDICAL' and c.enabled and c.effect_mode='ACTIVE' and c.default_agent_id is not null and c.base_url is not null for share;
 if v_cfg.id is null or not exists(select 1 from public.agents a join public.agent_clinic_config ac on ac.agent_id=a.id and ac.magic_link_enabled where a.id=v_conv.agent_id and a.empresa_id=v_conv.empresa_id and a.status='active') then return jsonb_build_object('outcome','DENIED'); end if;
 select ip.cpf_digits, al.user_id into v_cpf,v_actor from public.eva_client_auth_links al join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
  join public.eva_clinic_provider_bindings b on b.empresa_id=al.empresa_id and b.client_id=al.client_id and b.product_id=v_cfg.product_id and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE' and b.last_verified_at is not null
  where al.empresa_id=v_conv.empresa_id and al.client_id=v_lead.id and al.status='ACTIVE' and ip.cpf_digits ~ '^[0-9]{11}$' limit 1;
 if v_cpf is null then return jsonb_build_object('outcome','DENIED'); end if;
 perform pg_advisory_xact_lock(hashtextextended('clinic.whatsapp.video:'||v_conv.empresa_id::text||':'||p_idempotency_key::text,0));
 select * into v_session from private.eva_clinic_whatsapp_video_sessions where empresa_id=v_conv.empresa_id and idempotency_key=p_idempotency_key for update;
 if found then
  if v_session.conversation_id<>p_conversation_id then raise exception 'WhatsApp video idempotency conflict' using errcode='23505'; end if;
  if v_session.status='ACTIVE' then return jsonb_build_object('outcome','ACTIVE','sessionUrl',v_session.magic_link); end if;
  return jsonb_build_object('outcome','PENDING');
 end if;
 insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id)
 values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp.video-session','clinic.whatsapp_video_session',p_conversation_id,p_idempotency_key::text,jsonb_build_object('conversationId',p_conversation_id,'leadId',v_lead.id),'EXECUTING','system.internal','HIGH',true,false,'CLINIC_OPERATION',jsonb_build_object('externalEffects',false),v_actor) returning * into v_command;
 insert into private.eva_clinic_whatsapp_video_sessions(empresa_id,product_id,conversation_id,beneficiary_client_id,command_id,idempotency_key,status)
 values(v_conv.empresa_id,v_cfg.product_id,p_conversation_id,v_lead.id,v_command.id,p_idempotency_key,'COMMIT_PENDING') returning * into v_session;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp_video_session',v_session.id,'clinic.whatsapp.video-session.claimed','CLINIC_OPERATION',jsonb_build_object('conversationId',p_conversation_id),v_command.id,v_actor);
 return jsonb_build_object('outcome','CLAIMED','attemptId',v_session.id,'patientCpf',v_cpf,'providerBaseUrl',v_cfg.base_url,'providerAgentId',v_cfg.default_agent_id);
end; $$;
revoke all on function public.eva_clinic_whatsapp_video_session_claim(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_whatsapp_video_session_claim(uuid,uuid) to service_role;

create or replace function public.eva_clinic_whatsapp_video_session_complete(p_attempt_id uuid,p_status text,p_consultation_code text,p_magic_link text,p_safe_error text default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare s private.eva_clinic_whatsapp_video_sessions; begin
 if auth.role() is distinct from 'service_role' or p_status not in ('ACTIVE','UNKNOWN') then raise exception 'WhatsApp video completion denied' using errcode='42501'; end if;
 select * into s from private.eva_clinic_whatsapp_video_sessions where id=p_attempt_id for update;
 if not found or s.status<>'COMMIT_PENDING' then raise exception 'WhatsApp video completion conflict' using errcode='23505'; end if;
 if p_status='ACTIVE' and (p_consultation_code is null or p_magic_link is null or p_magic_link !~ '^https://') then raise exception 'WhatsApp video receipt invalid' using errcode='22023'; end if;
 update private.eva_clinic_whatsapp_video_sessions set status=p_status,consultation_code=case when p_status='ACTIVE' then p_consultation_code else null end,magic_link=case when p_status='ACTIVE' then p_magic_link else null end,safe_error=case when p_status='UNKNOWN' then left(coalesce(p_safe_error,'provider_outcome_unknown'),180) else null end,updated_at=now() where id=s.id;
 update public.eva_commands set status=case when p_status='ACTIVE' then 'EXECUTED' else 'FAILED' end,result=jsonb_build_object('status',p_status,'externalEffects',p_status='ACTIVE'),updated_at=now() where id=s.command_id;
 return jsonb_build_object('status',p_status,'attemptId',s.id);
end; $$;
revoke all on function public.eva_clinic_whatsapp_video_session_complete(uuid,text,text,text,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_whatsapp_video_session_complete(uuid,text,text,text,text) to service_role;
commit;
