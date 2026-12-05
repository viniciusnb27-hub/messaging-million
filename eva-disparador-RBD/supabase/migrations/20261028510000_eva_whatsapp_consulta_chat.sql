-- MobiMedical pelo WhatsApp, frente C2: consulta e vídeo pelo chat (26/10, decisão do dono).
--
-- O cliente pede "quero uma consulta" no WhatsApp e recebe o link da vídeo no chat, pelo MESMO
-- caminho do portal: a sessão continua saindo de eva_clinic_whatsapp_video_session_claim (telefone
-- do titular + CPF conferido, uma sessão por conversa). Esta migration só acrescenta o que faltava
-- em volta, tudo atrás da flag eva.whatsapp_cadastro_chat (a mesma da frente C1), DESLIGADA:
--   * eva_whatsapp_consulta_cobertura: decide, por status do cliente, o que a Eva responde
--     (COBERTA, DEGUSTACAO, PAGA, HUMANO, REGULARIZAR, CANCELADO, SEM_CADASTRO, DESLIGADO).
--     Só leitura mais um evento no ledger, sem dado pessoal.
--   * eva_whatsapp_consulta_reenviar: devolve o link da sessão ativa quando o cliente pede de novo.
--   * eva_whatsapp_consulta_lembrete_claim: lista, uma vez só, as sessões ativas sem entrada.
-- SECURITY DEFINER (justificativa): a sessão e o status ficam no schema private e a Edge roda com
-- service_role; as três funções recusam qualquer outro papel e o EXECUTE é só do service_role.
-- dono: Ederson (Diretoria) liga a flag eva.whatsapp_cadastro_chat com o coordenador, depois da C1.
-- Nenhuma chamada a provedor, cobrança ou mensagem sai desta migration.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.whatsapp_cadastro_chat',false)
on conflict(flag_key) do nothing;

alter table private.eva_clinic_whatsapp_video_sessions
  add column if not exists reminder_sent_at timestamptz,
  add column if not exists resent_count integer not null default 0 check (resent_count between 0 and 5);

-- ── Cobertura ───────────────────────────────────────────────────────────────────────────────
create function public.eva_whatsapp_consulta_cobertura(p_conversation_id uuid,p_vidas integer default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 v_conv public.conversations; v_lead public.crm_leads; v_phone text; v_status text; v_decision text;
 v_product uuid; v_trial_used boolean; v_paid boolean; v_rule private.eva_consultation_price_rules;
begin
 if auth.role() is distinct from 'service_role' or p_conversation_id is null then
  raise exception 'whatsapp_consulta_denied' using errcode='42501';
 end if;
 select * into v_conv from public.conversations where id=p_conversation_id and archived_at is null and status='active';
 if not found then return jsonb_build_object('decision','SEM_CADASTRO'); end if;
 if not private.eva_patient_plan_flag(v_conv.empresa_id,'eva.whatsapp_cadastro_chat') then
  return jsonb_build_object('decision','DESLIGADO');
 end if;
 select id into v_product from public.eva_products where code='MOBIMEDICAL' and status='active';
 v_phone:=private.eva_patient_principal_phone(v_conv.contact_number);

 -- B2B com 5 ou mais vidas vai para uma pessoa, nunca para o fluxo automático.
 if coalesce(p_vidas,0)>=5 then v_decision:='HUMANO';
 else
  select * into v_lead from public.crm_leads where conversation_id=p_conversation_id and empresa_id=v_conv.empresa_id;
  -- Ação sensível: o telefone da conversa precisa ser o do titular cadastrado, com acesso ao portal.
  if v_phone is null or not found
     or v_phone is distinct from private.eva_patient_principal_phone(v_lead.contact_number)
     or not exists(select 1 from public.eva_client_auth_links al
                    where al.empresa_id=v_conv.empresa_id and al.client_id=v_lead.id and al.status='ACTIVE') then
   v_decision:='SEM_CADASTRO';
  else
   v_status:=public.eva_client_status_resolve(v_conv.empresa_id,v_lead.id)->>'status';
   v_trial_used:=exists(select 1 from private.eva_clinic_emergency_sessions x
                         where x.empresa_id=v_conv.empresa_id and x.beneficiary_client_id=v_lead.id and x.access_kind='TRIAL');
   v_decision:=case
    when v_status='CANCELADO' then 'CANCELADO'
    when v_status in ('SUSPENSO','INADIMPLENTE') then 'REGULARIZAR'
    when v_status in ('PAGANTE','DEPENDENTE','CORTESIA') then 'COBERTA'
    when v_status='DEGUSTACAO' and not v_trial_used then 'DEGUSTACAO'
    else 'PAGA' end;
  end if;
 end if;

 v_paid:=private.eva_patient_plan_flag(v_conv.empresa_id,'eva.clinic_paid_consultation');
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
 values(v_conv.empresa_id,v_product,'conversation',p_conversation_id,'whatsapp.consulta.solicitada','CLINIC_OPERATION',
  jsonb_build_object('channel','whatsapp','decision',v_decision,'clientStatus',v_status,'externalEffects',false));

 if v_decision='PAGA' then
  v_rule:=private.eva_consultation_price_rule(null);
  return jsonb_build_object('decision',v_decision,'paidEnabled',coalesce(v_paid,false),
   'nonSubscriberCents',v_rule.non_subscriber_cents,'subscriberCents',v_rule.subscriber_cents);
 end if;
 return jsonb_build_object('decision',v_decision);
end; $$;
revoke all on function public.eva_whatsapp_consulta_cobertura(uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_whatsapp_consulta_cobertura(uuid,integer) to service_role;

-- ── Reenvio do link ─────────────────────────────────────────────────────────────────────────
create function public.eva_whatsapp_consulta_reenviar(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_conv public.conversations; v_s private.eva_clinic_whatsapp_video_sessions; v_outcome text;
begin
 if auth.role() is distinct from 'service_role' or p_conversation_id is null then
  raise exception 'whatsapp_consulta_denied' using errcode='42501';
 end if;
 select * into v_conv from public.conversations where id=p_conversation_id and archived_at is null and status='active';
 if not found or not private.eva_patient_plan_flag(v_conv.empresa_id,'eva.whatsapp_cadastro_chat') then
  return jsonb_build_object('outcome','DESLIGADO');
 end if;
 select * into v_s from private.eva_clinic_whatsapp_video_sessions
  where conversation_id=p_conversation_id and status='ACTIVE' and magic_link is not null
  order by created_at desc limit 1 for update;
 if not found then v_outcome:='NENHUMA';
 elsif v_s.updated_at<=now()-interval '2 hours' then v_outcome:='EXPIRADA';
 elsif v_s.resent_count>=5 then v_outcome:='LIMITE';
 else
  update private.eva_clinic_whatsapp_video_sessions set resent_count=resent_count+1,updated_at=updated_at where id=v_s.id;
  v_outcome:='ACTIVE';
 end if;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
 values(v_conv.empresa_id,v_s.product_id,'conversation',p_conversation_id,'whatsapp.consulta.reenvio','CLINIC_OPERATION',
  jsonb_build_object('channel','whatsapp','outcome',v_outcome,'externalEffects',false));
 if v_outcome='ACTIVE' then return jsonb_build_object('outcome','ACTIVE','sessionUrl',v_s.magic_link); end if;
 return jsonb_build_object('outcome',v_outcome);
end; $$;
revoke all on function public.eva_whatsapp_consulta_reenviar(uuid) from public,anon,authenticated;
grant execute on function public.eva_whatsapp_consulta_reenviar(uuid) to service_role;

-- ── Lembrete (uma vez, entre 10 minutos e 2 horas depois do link) ───────────────────────────
create function public.eva_whatsapp_consulta_lembrete_claim(p_limit integer default 20)
returns table(conversation_id uuid,agent_id uuid,contact_number text,session_url text)
language plpgsql security definer set search_path='' as $$
declare r record;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_consulta_denied' using errcode='42501'; end if;
 for r in
  select s.id sid,s.empresa_id,s.product_id,s.conversation_id cid,s.magic_link,c.agent_id aid,c.contact_number num
    from private.eva_clinic_whatsapp_video_sessions s
    join public.conversations c on c.id=s.conversation_id and c.archived_at is null and c.status='active'
   where s.status='ACTIVE' and s.magic_link is not null and s.reminder_sent_at is null
     and s.updated_at<=now()-interval '10 minutes' and s.updated_at>now()-interval '2 hours'
     and private.eva_patient_plan_flag(s.empresa_id,'eva.whatsapp_cadastro_chat')
   order by s.updated_at limit greatest(1,least(coalesce(p_limit,20),100)) for update of s skip locked
 loop
  update private.eva_clinic_whatsapp_video_sessions set reminder_sent_at=now() where id=r.sid;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(r.empresa_id,r.product_id,'conversation',r.cid,'whatsapp.consulta.lembrete','CLINIC_OPERATION',
   jsonb_build_object('channel','whatsapp','externalEffects',false));
  conversation_id:=r.cid; agent_id:=r.aid; contact_number:=r.num; session_url:=r.magic_link;
  return next;
 end loop;
end; $$;
revoke all on function public.eva_whatsapp_consulta_lembrete_claim(integer) from public,anon,authenticated;
grant execute on function public.eva_whatsapp_consulta_lembrete_claim(integer) to service_role;

commit;
