-- Paciente encerra o próprio pronto atendimento que ainda está na fila (28/10).
--
-- A clínica parceira publicou POST /api/clinic/cancel-emergency-consultation/
-- ({"consultation_code": ...}): encerra um pronto atendimento que ainda espera na
-- fila e registra abandono da fila (status ABANDONED), igual a quando o paciente
-- desiste no painel da clínica; o magic_link deixa de funcionar. Consulta já
-- encerrada devolve 200 com canceled=false (repetir é seguro); 409 quando um
-- profissional já está atendendo.
--
-- Antes o paciente que perdia a conexão ficava preso: o portal o mandava de volta
-- para a consulta antiga até a conferência no histórico ou a janela de 45 minutos.
--
-- Esta migration acrescenta, sem nenhuma regra nova de crédito:
--
-- 0. A flag por empresa eva.clinic_patient_cancel_pa, desligada. Desligada, não há
--    alvo (motivo feature_disabled): a Edge não chama a clínica e o portal não
--    mostra o botão. O efeito externo nunca foi exercitado no provedor real.
-- 1. private.eva_clinic_emergency_cancel_actor_relation: quem pode encerrar. Só o
--    próprio beneficiário (SELF) ou o responsável com vínculo ativo (GUARDIAN), pelo
--    vínculo de login do ator. Sem o caminho de equipe (org.manage) de
--    eva_clinic_emergency_actor_allowed: encerrar pela equipe ainda não tem desenho.
-- 2. public.eva_clinic_emergency_session_cancel_target: a sessão aberta do escopo com
--    o código da consulta (nunca vem do navegador), sem a idade mínima de 1 minuto da
--    conferência no histórico. A consulta grátis 207 antiga (access_kind TRIAL) não é
--    alvo (motivo trial_not_cancelable): o recibo terminal a daria como usada
--    (TRIAL_TERMINAL) e o paciente perderia a consulta grátis; ela continua com
--    "Continuar pronto atendimento".
-- 3. public.eva_clinic_emergency_session_cancel_close: depois da resposta da clínica
--    (ABANDONED ou CANCELED), fecha a sessão pelo MESMO recibo terminal da conferência
--    no histórico (public.eva_clinic_consultation_terminal_record com CANCELED e sem
--    horário de fim). Créditos e direitos ficam como num abandono visto pelo histórico:
--    PAID com remaining_uses recebe o uso de volta uma vez (20261019120000); ilimitado
--    (null) não muda; a degustação nova só conta FINISHED (20261026210000). Devolve
--    newVisitAvailable (o direito da sessão continua valendo e tem uso) para o portal
--    não prometer um atendimento que não existe. Grava clinic.emergency_session.
--    cancelled_by_patient com actorRelationship (SELF/GUARDIAN), sem CPF, telefone,
--    link nem código da consulta. Clique duplo ou duas abas: a sessão é travada; a
--    segunda chamada encontra a sessão fechada e devolve alreadyClosed sem gravar nada.
--
-- FINISHED, 400, 404 e respostas ambíguas não passam por aqui: a Edge usa a
-- conferência no histórico que já existe. Sem chamada à clínica pelo SQL, segredo ou
-- cobrança.
begin;

-- dono: Diretoria da MobiMedical liga e desliga por empresa, depois de um teste real acompanhado.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_patient_cancel_pa',false)
on conflict(flag_key) do nothing;

-- SECURITY DEFINER (justificativa): lê os vínculos de login e de responsável do ator;
-- sem EXECUTE para nenhum papel da API, só as duas RPCs DEFINER abaixo chamam.
create function private.eva_clinic_emergency_cancel_actor_relation(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_actor_user_id uuid)
returns text language plpgsql security definer set search_path='' as $$
declare v_client uuid;
begin
  if p_actor_user_id is null or p_empresa_id is null or p_product_id is null or p_beneficiary_client_id is null
    or not coalesce(private.eva_patient_principal_mutation_allowed(p_actor_user_id),false)
    or not coalesce(private.eva_clinic_emergency_actor_allowed(p_empresa_id,p_product_id,p_beneficiary_client_id,p_actor_user_id),false) then
    return null; end if;
  v_client:=private.eva_current_client_id(p_empresa_id,p_actor_user_id);
  if v_client is null then return null; end if;
  if v_client=p_beneficiary_client_id then return 'SELF'; end if;
  if coalesce(private.eva_client_relationship_active(p_empresa_id,p_product_id,v_client,p_beneficiary_client_id),false) then
    return 'GUARDIAN'; end if;
  return null;
end; $$;
revoke all on function private.eva_clinic_emergency_cancel_actor_relation(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): lê private.eva_clinic_emergency_sessions e o CPF do
-- beneficiário (private.eva_clinic_document_for_scope) para a Edge; EXECUTE só para
-- service_role, e o ator humano é conferido no corpo (só SELF ou GUARDIAN).
create function public.eva_clinic_emergency_session_cancel_target(
  p_actor_user_id uuid,p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; cfg public.eva_clinic_product_config; cpf text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  if private.eva_clinic_emergency_cancel_actor_relation(p_empresa_id,p_product_id,p_beneficiary_client_id,p_actor_user_id) is null then
    raise exception 'Clinical access denied' using errcode='42501'; end if;
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_patient_cancel_pa') then
    return jsonb_build_object('target',null,'reason','feature_disabled','externalEffects',false); end if;
  -- Há no máximo uma sessão aberta por escopo (índice eva_clinic_emergency_one_open).
  select * into s from private.eva_clinic_emergency_sessions x
    where x.empresa_id=p_empresa_id and x.product_id=p_product_id and x.beneficiary_client_id=p_beneficiary_client_id
      and x.status in ('COMMIT_PENDING','ACTIVE','UNKNOWN')
    order by x.created_at desc limit 1;
  if s.id is null then
    return jsonb_build_object('target',null,'reason','no_open_session','externalEffects',false); end if;
  if s.status<>'ACTIVE' or s.consultation_code is null then
    return jsonb_build_object('target',null,'reason','session_not_active','externalEffects',false); end if;
  if s.access_kind<>'PAID' then
    return jsonb_build_object('target',null,'reason','trial_not_cancelable','externalEffects',false); end if;
  if not coalesce(private.eva_clinic_terminal_scope_ok(s),false) then
    return jsonb_build_object('target',null,'reason','terminal_scope_not_ok','externalEffects',false); end if;
  select config.* into cfg from public.eva_clinic_product_config config
    where config.empresa_id=s.empresa_id and config.product_id=s.product_id and config.provider_key='MOBIMEDICAL'
      and config.enabled and config.effect_mode='ACTIVE';
  if cfg.empresa_id is null then
    return jsonb_build_object('target',null,'reason','provider_config_missing','externalEffects',false); end if;
  cpf:=private.eva_clinic_document_for_scope(s.empresa_id,s.product_id,s.beneficiary_client_id);
  if cpf is null then
    return jsonb_build_object('target',null,'reason','identity_document_missing','externalEffects',false); end if;
  return jsonb_build_object('target',jsonb_build_object('attemptId',s.id,'consultationCode',s.consultation_code,
    'createdAt',s.created_at,'empresaId',s.empresa_id,'productId',s.product_id,'clientId',s.beneficiary_client_id,
    'cpf',cpf,'providerBaseUrl',cfg.base_url,'accessKind',s.access_kind),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_session_cancel_target(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_cancel_target(uuid,uuid,uuid,uuid) to service_role;

-- SECURITY DEFINER (justificativa): fecha a sessão em private pelo recibo terminal existente
-- (eva_clinic_consultation_terminal_record, que só o service_role executa) e grava o evento
-- de auditoria; EXECUTE só para service_role, com o ator humano conferido no corpo.
create function public.eva_clinic_emergency_session_cancel_close(
  p_actor_user_id uuid,p_attempt_id uuid,p_code text,p_provider_status text,p_provider_canceled boolean,p_receipt_hash text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; e public.eva_clinic_entitlements; r jsonb; v_command uuid;
  v_restored boolean; v_relation text; v_new_visit boolean;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  if p_actor_user_id is null or p_attempt_id is null or p_provider_canceled is null
    or p_provider_status is null or p_provider_status not in ('ABANDONED','CANCELED')
    or coalesce(p_receipt_hash,'') !~ '^[0-9a-f]{64}$' then
    raise exception 'clinic_emergency_cancel_invalid' using errcode='22023'; end if;
  select * into s from private.eva_clinic_emergency_sessions where id=p_attempt_id for update;
  v_relation:=case when s.id is null then null else
    private.eva_clinic_emergency_cancel_actor_relation(s.empresa_id,s.product_id,s.beneficiary_client_id,p_actor_user_id) end;
  if v_relation is null then
    raise exception 'Clinical access denied' using errcode='42501'; end if;
  if s.consultation_code is distinct from p_code then
    raise exception 'clinical_terminal_code_conflict' using errcode='23505'; end if;
  -- Clique duplo, outra aba ou a conferência no histórico chegou antes: nada a fazer.
  if s.status<>'ACTIVE' then
    return jsonb_build_object('attemptId',s.id,'status',s.status,'alreadyClosed',true,
      'usageRestored',false,'newVisitAvailable',false,'externalEffects',false);
  end if;
  -- A consulta grátis 207 antiga nunca é encerrada por aqui (o alvo já a recusa).
  if s.access_kind<>'PAID' then
    raise exception 'clinic_emergency_cancel_trial_refused' using errcode='22023'; end if;
  r:=public.eva_clinic_consultation_terminal_record(s.id,p_code,'CANCELED',null,p_receipt_hash,null,null);
  if r->>'status' is distinct from 'CANCELED' then
    raise exception 'clinic_emergency_cancel_unconfirmed' using errcode='55000'; end if;
  v_restored:=coalesce((r->>'usageRestored')::boolean,false);
  -- Um novo pronto atendimento só é prometido se o direito desta sessão continua valendo e tem uso.
  select * into e from public.eva_clinic_entitlements where id=s.entitlement_id;
  v_new_visit:=e.id is not null and coalesce(private.eva_clinic_emergency_session_right_ok(s),false)
    and (e.remaining_uses is null or e.remaining_uses>0);
  select t.command_id into v_command from private.eva_clinic_consultation_terminal_receipts t where t.attempt_id=s.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,'clinic.emergency_session.cancelled_by_patient','USER_REQUEST',
    jsonb_build_object('attemptId',s.id,'accessKind',s.access_kind,'actorRelationship',v_relation,
      'providerStatus',p_provider_status,'providerCanceled',p_provider_canceled,'usageRestored',v_restored,
      'newVisitAvailable',v_new_visit,'replayed',coalesce((r->>'replayed')::boolean,false)),
    v_command,p_actor_user_id);
  return jsonb_build_object('attemptId',s.id,'status','CANCELED','alreadyClosed',false,
    'usageRestored',v_restored,'newVisitAvailable',v_new_visit,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_session_cancel_close(uuid,uuid,text,text,boolean,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_cancel_close(uuid,uuid,text,text,boolean,text) to service_role;

notify pgrst,'reload schema';
commit;
