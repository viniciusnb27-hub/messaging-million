-- Consulta por vídeo e consulta grátis: estado intermediário não trava mais o paciente.
--
-- Rodada final de 25/10 (frente portal e clínica), mesma família dos bugs do dia
-- (2ª consulta paga, link de vídeo reaproveitado já usado):
--
-- 1. Uma sessão de vídeo COMMIT_PENDING (a Edge caiu entre a reserva e a resposta
--    da LSX) ou UNKNOWN (a LSX respondeu erro ou demorou) ficava assim para sempre:
--    não havia nenhum worker que resolvesse. Enquanto existia, todo pedido novo do
--    mesmo beneficiário voltava "em verificação" e o portal mostrava
--    RECONCILIATION_PENDING com o botão desligado, sem saída; o uso PAID reservado
--    ficava gasto. Agora, passados 5 minutos sem resposta (cada chamada à LSX
--    desiste em 12 s), o claim expira a tentativa (EXPIRED, safe_error
--    session_outcome_unresolved), devolve o uso PAID uma única vez e segue como
--    pedido novo. A LSX devolve a consulta aberta do mesmo CPF quando ela existe
--    (campo created=false), então não nasce consulta em dobro. A consulta grátis
--    (TRIAL) continua contada como usada, como no teto de 6 h.
--    A prontidão (eva_clinic_patient_readiness) deixa de considerar essas
--    tentativas vencidas, para o botão voltar e o claim poder limpá-las.
-- 2. A consulta grátis 207 em CLAIMED não tinha prazo: se a Edge caísse depois da
--    reserva, o portal dizia "está sendo preparado" para sempre. Agora a preparação
--    (eva_patient_clinic_trial_prepare) vira UNKNOWN passados 2 minutos, igual ao
--    plano pago (eva_patient_clinic_paid_prepare), e o portal pede a conferência
--    somente leitura na LSX (reconcile_trial), que já existia.
--
-- Patches pelo texto vivo, cada trecho exatamente uma vez; dono, ACL, DEFINER,
-- search_path e volatilidade iguais. Sem chamada à LSX, segredo, flag ou cobrança.
begin;

-- SECURITY DEFINER (justificativa): expira tentativas em private.eva_clinic_emergency_sessions,
-- devolve o uso PAID e grava o evento; só o wrapper DEFINER do claim chama, sem EXECUTE
-- para nenhum papel da API.
create function private.eva_clinic_emergency_session_expire_unresolved(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; expired integer:=0; restored integer;
begin
  for s in select * from private.eva_clinic_emergency_sessions
    where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_client_id
      and status in ('COMMIT_PENDING','UNKNOWN') and updated_at<now()-interval '5 minutes'
    for update
  loop
    restored:=0;
    update private.eva_clinic_emergency_sessions set status='EXPIRED',magic_link=null,
      safe_error='session_outcome_unresolved',finished_at=now(),updated_at=now() where id=s.id;
    -- O paciente não recebeu link: a consulta paga reservada volta.
    if s.access_kind='PAID' and s.entitlement_id is not null then
      update public.eva_clinic_entitlements set remaining_uses=remaining_uses+1,updated_at=now()
        where id=s.entitlement_id and remaining_uses is not null;
      get diagnostics restored=row_count;
      if restored>0 then
        insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
        values(s.empresa_id,s.product_id,'clinic.entitlement',s.entitlement_id,'clinic.entitlement.use_restored','SYSTEM_RECONCILIATION',
          jsonb_build_object('attemptId',s.id,'motivo','tentativa_sem_resposta_da_lsx_5min'),s.actor_user_id);
      end if;
    end if;
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
    values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,'clinic.emergency_session.expired','SYSTEM_RECONCILIATION',
      jsonb_build_object('accessKind',s.access_kind,'previousStatus',s.status,'ageLimit','5 minutes without provider outcome',
        'motivo','tentativa_sem_resposta_da_lsx','clinicalCompleted',null,'usageRestored',restored>0),s.actor_user_id);
    expired:=expired+1;
  end loop;
  return expired;
end; $$;
revoke all on function private.eva_clinic_emergency_session_expire_unresolved(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_destrava_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_destrava_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_destrava_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_destrava_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- 1a. O claim limpa a tentativa vencida antes de decidir (depois das expirações de 20261026490300).
select private.eva_clinic_destrava_patch('public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)',
 $old$perform private.eva_clinic_emergency_session_expire_unentitled(p_empresa_id,p_product_id,p_beneficiary_client_id);$old$,
 $new$perform private.eva_clinic_emergency_session_expire_unentitled(p_empresa_id,p_product_id,p_beneficiary_client_id);
 perform private.eva_clinic_emergency_session_expire_unresolved(p_empresa_id,p_product_id,p_beneficiary_client_id);$new$);

-- 1b. A prontidão não trava o botão por uma tentativa que o claim já vai expirar.
select private.eva_clinic_destrava_patch('public.eva_clinic_patient_readiness(uuid,uuid,uuid)',
 $old$and session.status in ('COMMIT_PENDING', 'ACTIVE', 'UNKNOWN')$old$,
 $new$and session.status in ('COMMIT_PENDING', 'ACTIVE', 'UNKNOWN')
    and (session.status = 'ACTIVE' or session.updated_at >= now() - interval '5 minutes')$new$);

-- 2. Consulta grátis 207: CLAIMED sem resposta há 2 minutos vira UNKNOWN (conferência só leitura).
select private.eva_clinic_destrava_patch('public.eva_patient_clinic_trial_prepare(boolean)',
 $old$update private.eva_clinic_trial_provisionings set native_session_id=sid,proof_hash=ph where id=t.id returning * into t;$old$,
 $new$update private.eva_clinic_trial_provisionings set native_session_id=sid,proof_hash=ph,
   status=case when status='CLAIMED' and updated_at<=now()-interval '2 minutes' then 'UNKNOWN' else status end,
   updated_at=case when status='CLAIMED' and updated_at<=now()-interval '2 minutes' then now() else updated_at end
   where id=t.id returning * into t;$new$);

drop function private.eva_clinic_destrava_patch(regprocedure,text,text);
notify pgrst,'reload schema';
commit;
