-- Forward-fix (teste real do dono, 29/10): o vídeo pelo WhatsApp era negado para quem ativou pelo portal,
-- porque o claim exigia vínculo verificado com a LSX (eva_clinic_provider_bindings) e a ativação do
-- portal cria vínculo + direito (entitlement), não o binding.
-- Escolha: o claim aceita a MESMA cobertura que abre o pronto atendimento no portal
-- (private.eva_clinic_received_pa_entitlement_ids: direito PA ativo, com recibo, cortesia ou degustação
-- viva) em vez de criar binding na ativação. Motivo: o binding é uma prova de identidade na LSX que só a
-- conciliação com a LSX pode gravar; fabricá-lo aqui seria afirmar o que ninguém verificou. A identidade
-- continua exigida por inteiro (uma só pessoa com Auth confirmado, telefone igual no WhatsApp, CRM e perfil,
-- CPF válido); o paciente é encontrado/criado na LSX pela Edge, com o CPF em memória, como no portal.
-- Sem binding verificado, o direito é travado e a cota (remaining_uses) é descontada, como no portal.
-- Nunca abre sem cobertura: sem binding verificado E sem direito ativo = DENIED com reason NO_COVERAGE.
-- DENIED passa a trazer reason: NO_ACCOUNT (identidade não confere) ou NO_COVERAGE (conta ok, sem cobertura).
-- Devolução da cota (revisão do trem 49): a sessão guarda qual direito foi usado (entitlement_id) e,
-- como no portal (20261019120000, 20261026300000, 20261026660000), a cota volta uma vez só
-- (entitlement_restored_at) quando a sessão falha (complete com UNKNOWN: a LSX não devolveu link) ou
-- expira sem resposta (COMMIT_PENDING há mais de 10 minutos, limpo no próximo claim da conversa).
-- Sessão ACTIVE vencida não devolve: o link chegou ao paciente e não há prova de que não foi usado.
-- Mais de um vínculo ACTIVE na empresa para o lead ou o telefone: recusa com reason AMBIGUOUS_ACCOUNT
-- (nunca escolhe um); CPF e usuário saem da mesma consulta (mesmos filtros) que a contagem.
-- SECURITY DEFINER (justificativa): igual à função substituída; EXECUTE só do service_role.
-- Flag eva.whatsapp_cadastro_chat (desligada).
-- dono: Ederson (Diretoria).
begin;

alter table private.eva_clinic_whatsapp_video_sessions
  add column if not exists entitlement_id uuid references public.eva_clinic_entitlements(id) on delete restrict,
  add column if not exists entitlement_restored_at timestamptz;

-- Devolve uma vez a cota reservada pela sessão. Idempotente: a marca entitlement_restored_at é gravada
-- no mesmo UPDATE que confere que ainda não foi devolvida; a segunda chamada não acha a linha.
-- SECURITY DEFINER (justificativa): grava private.eva_clinic_whatsapp_video_sessions e o direito; só as
-- funções DEFINER do vídeo pelo WhatsApp chamam, sem EXECUTE para nenhum papel da API.
create or replace function private.eva_clinic_whatsapp_video_restore_use(p_session_id uuid,p_reason text)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_s private.eva_clinic_whatsapp_video_sessions; v_restored integer:=0;
begin
 update private.eva_clinic_whatsapp_video_sessions set entitlement_restored_at=now()
  where id=p_session_id and entitlement_id is not null and entitlement_restored_at is null
  returning * into v_s;
 if not found then return false; end if;
 update public.eva_clinic_entitlements set remaining_uses=remaining_uses+1,updated_at=now()
  where id=v_s.entitlement_id and remaining_uses is not null;
 get diagnostics v_restored=row_count;
 if v_restored>0 then
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
  values(v_s.empresa_id,v_s.product_id,'clinic.entitlement',v_s.entitlement_id,'clinic.entitlement.use_restored','SYSTEM_RECONCILIATION',
   jsonb_build_object('attemptId',v_s.id,'channel','whatsapp','motivo',left(coalesce(p_reason,'sessao_sem_link'),80)),v_s.command_id);
 end if;
 return v_restored>0;
end; $$;
revoke all on function private.eva_clinic_whatsapp_video_restore_use(uuid,text) from public,anon,authenticated,service_role;

-- Tentativa sem resposta há mais de 10 minutos (a Edge caiu entre o claim e o complete): vira UNKNOWN,
-- o comando falha e a cota volta. Mesmo prazo que o claim já usava para não bloquear a conversa.
-- SECURITY DEFINER (justificativa): igual à de cima; só o claim DEFINER chama, sem EXECUTE para a API.
create or replace function private.eva_clinic_whatsapp_video_expire_unresolved(p_conversation_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare v_s private.eva_clinic_whatsapp_video_sessions; v_n integer:=0;
begin
 for v_s in select * from private.eva_clinic_whatsapp_video_sessions
   where conversation_id=p_conversation_id and status='COMMIT_PENDING' and updated_at<now()-interval '10 minutes'
   for update
 loop
  update private.eva_clinic_whatsapp_video_sessions set status='UNKNOWN',consultation_code=null,magic_link=null,
   safe_error='session_outcome_unresolved',updated_at=now() where id=v_s.id;
  update public.eva_commands set status='FAILED',result=jsonb_build_object('status','UNKNOWN','externalEffects',false),
   updated_at=now() where id=v_s.command_id;
  perform private.eva_clinic_whatsapp_video_restore_use(v_s.id,'tentativa_sem_resposta_da_lsx_10min');
  v_n:=v_n+1;
 end loop;
 return v_n;
end; $$;
revoke all on function private.eva_clinic_whatsapp_video_expire_unresolved(uuid) from public,anon,authenticated,service_role;

create or replace function public.eva_whatsapp_consulta_video_claim(p_conversation_id uuid,p_idempotency_key uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth as $$
declare
 v_conv public.conversations; v_lead public.crm_leads; v_cfg public.eva_clinic_product_config;
 v_session private.eva_clinic_whatsapp_video_sessions; v_phone text; v_cpf text; v_actor uuid;
 v_count integer; v_command public.eva_commands; v_now timestamptz:=clock_timestamp();
 v_bound boolean; v_ent_id uuid; v_rem integer;
begin
 if auth.role() is distinct from 'service_role' or p_conversation_id is null or p_idempotency_key is null then
  raise exception 'WhatsApp video command denied' using errcode='42501';
 end if;
 select * into v_conv from public.conversations where id=p_conversation_id and archived_at is null and status='active' for share;
 if not found or not private.eva_patient_plan_flag(v_conv.empresa_id,'eva.whatsapp_cadastro_chat') then
  return jsonb_build_object('outcome','DENIED','reason','NO_ACCOUNT');
 end if;
 v_phone:=private.eva_patient_principal_phone(v_conv.contact_number);
 if v_phone is null then return jsonb_build_object('outcome','DENIED','reason','NO_ACCOUNT'); end if;
 perform pg_advisory_xact_lock(hashtextextended('clinic.whatsapp.video.conversation:'||p_conversation_id::text,0));

 select * into v_lead from public.crm_leads where conversation_id=p_conversation_id and empresa_id=v_conv.empresa_id for share;
 if not found or v_phone is distinct from private.eva_patient_principal_phone(v_lead.contact_number) then
  return jsonb_build_object('outcome','DENIED','reason','NO_ACCOUNT');
 end if;
 select c.* into v_cfg from public.eva_clinic_product_config c
  join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
  where c.empresa_id=v_conv.empresa_id and c.provider_key='MOBIMEDICAL' and c.enabled and c.effect_mode='ACTIVE'
    and c.default_agent_id is not null and c.base_url is not null for share;
 if v_cfg.id is null or not exists(
   select 1 from public.agents a join public.agent_clinic_config ac on ac.agent_id=a.id and ac.magic_link_enabled
    where a.id=v_conv.agent_id and a.empresa_id=v_conv.empresa_id and a.status='active') then
  return jsonb_build_object('outcome','DENIED','reason','NO_ACCOUNT');
 end if;

 -- Mais de um vínculo ACTIVE possível (o do lead e/ou outro da empresa com o mesmo telefone):
 -- recusa com motivo claro em vez de escolher um.
 if (select count(distinct al.user_id) from public.eva_client_auth_links al
      left join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
      where al.empresa_id=v_conv.empresa_id and al.status='ACTIVE'
       and (al.client_id=v_lead.id or private.eva_patient_principal_phone(ip.phone)=v_phone))>1 then
  return jsonb_build_object('outcome','DENIED','reason','AMBIGUOUS_ACCOUNT');
 end if;
 -- Identidade (sem exigir binding): uma única pessoa, Auth confirmado, mesmo telefone em tudo.
 -- CPF e usuário saem da MESMA consulta da contagem (mesmos filtros), nunca de um limit 1 à parte.
 select count(*)::integer,(array_agg(ip.cpf_digits))[1],(array_agg(al.user_id))[1] into v_count,v_cpf,v_actor
  from public.eva_client_auth_links al
  join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
  join auth.users u on u.id=al.user_id and u.phone_confirmed_at is not null and u.deleted_at is null
   and not coalesce(u.is_anonymous,false) and (u.banned_until is null or u.banned_until<=v_now)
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
 if v_count<>1 then return jsonb_build_object('outcome','DENIED','reason','NO_ACCOUNT'); end if;
 if v_cpf is null or v_actor is null then return jsonb_build_object('outcome','DENIED','reason','NO_ACCOUNT'); end if;

 -- Cobertura: binding verificado com a LSX (como antes) OU direito PA ativo (como o portal).
 v_bound:=exists(select 1 from public.eva_clinic_provider_bindings b
   where b.empresa_id=v_conv.empresa_id and b.client_id=v_lead.id and b.product_id=v_cfg.product_id
    and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE' and b.last_verified_at is not null
    and b.metadata->>'identityHashScheme'='sha256-cpf-digits-v1'
    and b.provider_client_ref_hash=encode(sha256(convert_to(v_cpf,'UTF8')),'hex'));
 if not v_bound and not exists(select 1 from private.eva_clinic_received_pa_entitlement_ids(v_conv.empresa_id,v_cfg.product_id,v_lead.id)) then
  return jsonb_build_object('outcome','DENIED','reason','NO_COVERAGE');
 end if;

 -- Repetição do mesmo job devolve o mesmo resultado; link ativo recente é reaproveitado.
 select * into v_session from private.eva_clinic_whatsapp_video_sessions
  where conversation_id=p_conversation_id and idempotency_key=p_idempotency_key for update;
 if found then
  if v_session.status='ACTIVE' then return jsonb_build_object('outcome','ACTIVE','sessionUrl',v_session.magic_link); end if;
  if v_session.status='COMMIT_PENDING' then return jsonb_build_object('outcome','PENDING'); end if;
  return jsonb_build_object('outcome','DENIED','reason','NO_ACCOUNT');
 end if;
 select * into v_session from private.eva_clinic_whatsapp_video_sessions
  where conversation_id=p_conversation_id and status='ACTIVE' and magic_link is not null
    and updated_at>v_now-interval '2 hours' order by created_at desc limit 1;
 if found then return jsonb_build_object('outcome','ACTIVE','sessionUrl',v_session.magic_link); end if;
 -- Tentativa presa sem resposta: expira e devolve a cota antes de decidir.
 perform private.eva_clinic_whatsapp_video_expire_unresolved(p_conversation_id);
 if exists(select 1 from private.eva_clinic_whatsapp_video_sessions where conversation_id=p_conversation_id and status='COMMIT_PENDING'
     and updated_at>v_now-interval '10 minutes') then return jsonb_build_object('outcome','PENDING'); end if;
 if (select count(*) from private.eva_clinic_whatsapp_video_sessions
      where conversation_id=p_conversation_id and created_at>v_now-interval '1 day')>=3 then
  return jsonb_build_object('outcome','DENIED','reason','LIMIT');
 end if;

 -- Sem binding verificado, a cobertura é o direito: trava a linha e desconta a cota, como no portal.
 if not v_bound then
  select ent.id,ent.remaining_uses into v_ent_id,v_rem from public.eva_clinic_entitlements ent
   where ent.id in (select private.eva_clinic_received_pa_entitlement_ids(v_conv.empresa_id,v_cfg.product_id,v_lead.id))
    and ent.status='ACTIVE' and ent.valid_from<=now() and (ent.valid_until is null or ent.valid_until>=now())
    and (ent.remaining_uses is null or ent.remaining_uses>0)
   order by ent.valid_until nulls last,ent.id limit 1 for update of ent;
  if v_ent_id is null then return jsonb_build_object('outcome','DENIED','reason','NO_COVERAGE'); end if;
  if v_rem is not null then
   update public.eva_clinic_entitlements set remaining_uses=remaining_uses-1,updated_at=now() where id=v_ent_id;
  end if;
 end if;

 insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id)
 values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp.video-session','clinic.whatsapp_video_session',p_conversation_id,p_idempotency_key::text,
  jsonb_build_object('conversationId',p_conversation_id,'leadId',v_lead.id,'identity','WHATSAPP_PHONE',
   'coverage',case when v_bound then 'BINDING' else 'ENTITLEMENT' end),'EXECUTING','system.internal','HIGH',true,false,
  'CLINIC_OPERATION',jsonb_build_object('externalEffects',false),v_actor) returning * into v_command;
 insert into private.eva_clinic_whatsapp_video_sessions(empresa_id,product_id,conversation_id,beneficiary_client_id,command_id,idempotency_key,status,entitlement_id)
 values(v_conv.empresa_id,v_cfg.product_id,p_conversation_id,v_lead.id,v_command.id,p_idempotency_key,'COMMIT_PENDING',
  case when not v_bound and v_rem is not null then v_ent_id end) returning * into v_session;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(v_conv.empresa_id,v_cfg.product_id,'clinic.whatsapp_video_session',v_session.id,'clinic.whatsapp.video-session.claimed','CLINIC_OPERATION',
  jsonb_build_object('conversationId',p_conversation_id,'channel','whatsapp','identity','WHATSAPP_PHONE',
   'coverage',case when v_bound then 'BINDING' else 'ENTITLEMENT' end,'externalEffects',false),v_command.id,v_actor);
 return jsonb_build_object('outcome','CLAIMED','attemptId',v_session.id,'patientCpf',v_cpf,
  'providerBaseUrl',v_cfg.base_url,'providerAgentId',v_cfg.default_agent_id);
end; $$;
revoke all on function public.eva_whatsapp_consulta_video_claim(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_whatsapp_consulta_video_claim(uuid,uuid) to service_role;

-- Mesmo contrato de 20260909050639; acrescenta só a devolução da cota quando a tentativa falha
-- (UNKNOWN = a LSX não devolveu link ao paciente). Devolver de novo não dá cota a mais.
-- SECURITY DEFINER (justificativa): igual à função substituída; EXECUTE só do service_role.
create or replace function public.eva_clinic_whatsapp_video_session_complete(p_attempt_id uuid,p_status text,p_consultation_code text,p_magic_link text,p_safe_error text default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare s private.eva_clinic_whatsapp_video_sessions; begin
 if auth.role() is distinct from 'service_role' or p_status not in ('ACTIVE','UNKNOWN') then raise exception 'WhatsApp video completion denied' using errcode='42501'; end if;
 select * into s from private.eva_clinic_whatsapp_video_sessions where id=p_attempt_id for update;
 if not found or s.status<>'COMMIT_PENDING' then raise exception 'WhatsApp video completion conflict' using errcode='23505'; end if;
 if p_status='ACTIVE' and (p_consultation_code is null or p_magic_link is null or p_magic_link !~ '^https://') then raise exception 'WhatsApp video receipt invalid' using errcode='22023'; end if;
 update private.eva_clinic_whatsapp_video_sessions set status=p_status,consultation_code=case when p_status='ACTIVE' then p_consultation_code else null end,magic_link=case when p_status='ACTIVE' then p_magic_link else null end,safe_error=case when p_status='UNKNOWN' then left(coalesce(p_safe_error,'provider_outcome_unknown'),180) else null end,updated_at=now() where id=s.id;
 update public.eva_commands set status=case when p_status='ACTIVE' then 'EXECUTED' else 'FAILED' end,result=jsonb_build_object('status',p_status,'externalEffects',p_status='ACTIVE'),updated_at=now() where id=s.command_id;
 if p_status='UNKNOWN' then
  perform private.eva_clinic_whatsapp_video_restore_use(s.id,left(coalesce(p_safe_error,'provider_outcome_unknown'),80));
 end if;
 return jsonb_build_object('status',p_status,'attemptId',s.id);
end; $$;
revoke all on function public.eva_clinic_whatsapp_video_session_complete(uuid,text,text,text,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_whatsapp_video_session_complete(uuid,text,text,text,text) to service_role;

commit;
