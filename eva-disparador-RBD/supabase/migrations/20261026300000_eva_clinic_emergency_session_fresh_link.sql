-- Nova consulta por vídeo nunca reaproveita um link que pode já ter sido usado.
--
-- Incidente de 25/10: sessão ACTIVE das 14:06 foi reaproveitada às 17:30 e
-- devolveu o mesmo magic_link, já consumido. A conferência no histórico da LSX
-- não rodou (provider_history_checked_at nulo) e a expiração só ocorria após 6 h.
-- A LSX (create-emergency-consultation) não expõe rota para gerar novo link da
-- mesma consulta, então a janela de reaproveitamento encolhe:
--   * ACTIVE com menos de 45 min: reaproveita (paciente que recarregou a página);
--   * ACTIVE mais velha: só reaproveita se a LSX confirmou OPEN nos últimos 15 min;
--   * sem essa prova, vira EXPIRED, o uso PAID é devolvido (usageRestored=true no evento) e uma nova sessão é criada;
--   * teto absoluto de 6 h continua valendo e, como antes, não devolve uso.
begin;

alter table private.eva_clinic_emergency_sessions
  add column if not exists provider_open_confirmed_at timestamptz;

-- SECURITY DEFINER (justificativa): expira sessões em private.eva_clinic_emergency_sessions e devolve o uso PAID;
-- só é chamada por outras funções DEFINER, sem EXECUTE para nenhum papel da API.
create or replace function private.eva_clinic_emergency_session_expire_stale(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; expired integer:=0; restored integer; by_window boolean;
begin
 for s in select * from private.eva_clinic_emergency_sessions
  where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_client_id
   and status='ACTIVE'
   and (created_at<now()-interval '6 hours'
    or (created_at<now()-interval '45 minutes'
     and (provider_open_confirmed_at is null or provider_open_confirmed_at<now()-interval '15 minutes')))
  for update loop
  by_window:=s.created_at>=now()-interval '6 hours'; restored:=0;
  update private.eva_clinic_emergency_sessions set status='EXPIRED',magic_link=null,safe_error='session_link_expired',
   finished_at=now(),updated_at=now() where id=s.id;
  -- Expirada pela janela curta (sem prova de uso): o paciente não pode perder a
  -- consulta paga. Mesmo caminho do CANCELED provado. A regra de 6 h não devolve.
  if by_window and s.access_kind='PAID' and s.entitlement_id is not null then
   update public.eva_clinic_entitlements set remaining_uses=remaining_uses+1,updated_at=now()
    where id=s.entitlement_id and remaining_uses is not null;
   get diagnostics restored=row_count;
   if restored>0 then
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
    values(s.empresa_id,s.product_id,'clinic.entitlement',s.entitlement_id,'clinic.entitlement.use_restored','SYSTEM_RECONCILIATION',
     jsonb_build_object('attemptId',s.id,'consultationCode',s.consultation_code,'motivo','sessao_expirada_sem_prova_de_uso_45min'),s.actor_user_id);
   end if;
  end if;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,'clinic.emergency_session.expired','SYSTEM_RECONCILIATION',
   jsonb_build_object('accessKind',s.access_kind,'consultationCode',s.consultation_code,
    'ageLimit',case when s.created_at<now()-interval '6 hours' then '6 hours' else '45 minutes without OPEN proof' end,
    'clinicalCompleted',null,'usageRestored',restored>0),s.actor_user_id);
  expired:=expired+1;
 end loop;
 return expired;
end; $$;
revoke all on function private.eva_clinic_emergency_session_expire_stale(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Service-only: grava que a LSX confirmou a consulta OPEN agora.
-- SECURITY DEFINER (justificativa): grava em private.eva_clinic_emergency_sessions; EXECUTE só para service_role.
create function public.eva_clinic_emergency_session_open_confirmed(p_attempt_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare n integer;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 update private.eva_clinic_emergency_sessions set provider_open_confirmed_at=clock_timestamp()
  where id=p_attempt_id and status='ACTIVE';
 get diagnostics n=row_count;
 return jsonb_build_object('confirmed',n>0,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_session_open_confirmed(uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_open_confirmed(uuid) to service_role;

-- Mesmo alvo de antes, mas quando não há alvo devolve o motivo (sem dado pessoal),
-- para o log mostrar por que a conferência na LSX não rodou.
-- SECURITY DEFINER (justificativa): lê sessões e vínculos em private; EXECUTE só para service_role (Edge).
create or replace function public.eva_clinic_emergency_session_recheck_target(p_actor_user_id uuid,p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; cfg public.eva_clinic_product_config; cpf text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if not private.eva_patient_principal_mutation_allowed(p_actor_user_id)
  or not coalesce(private.eva_clinic_emergency_actor_allowed(p_empresa_id,p_product_id,p_beneficiary_client_id,p_actor_user_id),false) then
  raise exception 'Clinical access denied' using errcode='42501'; end if;
 select * into s from private.eva_clinic_emergency_sessions
  where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_beneficiary_client_id
   and status='ACTIVE' and consultation_code is not null and created_at<now()-interval '1 minute'
  order by created_at desc limit 1;
 if s.id is null then
  return jsonb_build_object('target',null,'reason','no_active_session','externalEffects',false); end if;
 if not coalesce(private.eva_clinic_terminal_scope_ok(s),false) then
  return jsonb_build_object('target',null,'reason','terminal_scope_not_ok','externalEffects',false); end if;
 select config.* into cfg from public.eva_clinic_product_config config
  where config.empresa_id=s.empresa_id and config.product_id=s.product_id and config.provider_key='MOBIMEDICAL'
   and config.enabled and config.effect_mode='ACTIVE';
 select ip.cpf_digits into cpf from public.eva_identity_profiles ip where ip.user_id=s.actor_user_id and ip.status='active';
 if cfg.empresa_id is null then
  return jsonb_build_object('target',null,'reason','provider_config_missing','externalEffects',false); end if;
 if cpf is null then
  return jsonb_build_object('target',null,'reason','identity_document_missing','externalEffects',false); end if;
 update private.eva_clinic_emergency_sessions set provider_history_checked_at=clock_timestamp() where id=s.id;
 return jsonb_build_object('target',jsonb_build_object('attemptId',s.id,'consultationCode',s.consultation_code,
  'createdAt',s.created_at,'empresaId',s.empresa_id,'productId',s.product_id,'clientId',s.beneficiary_client_id,
  'cpf',cpf,'providerBaseUrl',cfg.base_url),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_session_recheck_target(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_recheck_target(uuid,uuid,uuid,uuid) to service_role;

notify pgrst,'reload schema';
commit;
