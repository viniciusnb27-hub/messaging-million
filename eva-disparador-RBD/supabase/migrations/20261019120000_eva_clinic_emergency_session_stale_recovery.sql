-- A video visit (PA) link that LSX already canceled must not be reopened
-- forever. Before this release an ACTIVE session was reused with no age limit,
-- and only the history worker (off while clinical finance sync is off) could
-- close it, so "Continuar pronto atendimento" kept reopening a canceled visit.
--
-- 1. Before reusing a session, the Edge Function asks LSX's authenticated
--    consultation history (read-only) and records FINISHED/CANCELED through the
--    existing terminal receipt. This RPC hands it the one session to check.
-- 2. A provider-proven cancellation of a PAID session gives the PA use back.
-- 3. Fallback: an ACTIVE session older than 6 hours is EXPIRED at the next
--    request. EXPIRED is not proof of a visit or of a cancellation: it only
--    stops the old link from being reused. No use is restored for it.
begin;

alter table private.eva_clinic_emergency_sessions drop constraint eva_clinic_emergency_sessions_status_check;
alter table private.eva_clinic_emergency_sessions add constraint eva_clinic_emergency_sessions_status_check
 check(status in ('COMMIT_PENDING','ACTIVE','UNKNOWN','FINISHED','CANCELED','EXPIRED'));

create function private.eva_clinic_emergency_session_expire_stale(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; expired integer:=0;
begin
 for s in select * from private.eva_clinic_emergency_sessions
  where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=p_client_id
   and status='ACTIVE' and created_at<now()-interval '6 hours'
  for update loop
  update private.eva_clinic_emergency_sessions set status='EXPIRED',magic_link=null,safe_error='session_link_expired',
   finished_at=now(),updated_at=now() where id=s.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,'clinic.emergency_session.expired','SYSTEM_RECONCILIATION',
   jsonb_build_object('accessKind',s.access_kind,'consultationCode',s.consultation_code,'ageLimit','6 hours',
    'clinicalCompleted',null,'usageRestored',false),s.actor_user_id);
  expired:=expired+1;
 end loop;
 return expired;
end; $$;
revoke all on function private.eva_clinic_emergency_session_expire_stale(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Service-only: the one ACTIVE session of this scope that LSX history should
-- confirm before its link is reused. Same proof chain as the history worker.
create function public.eva_clinic_emergency_session_recheck_target(p_actor_user_id uuid,p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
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
 if s.id is null or not coalesce(private.eva_clinic_terminal_scope_ok(s),false) then
  return jsonb_build_object('target',null,'externalEffects',false); end if;
 select config.* into cfg from public.eva_clinic_product_config config
  where config.empresa_id=s.empresa_id and config.product_id=s.product_id and config.provider_key='MOBIMEDICAL'
   and config.enabled and config.effect_mode='ACTIVE';
 select ip.cpf_digits into cpf from public.eva_identity_profiles ip where ip.user_id=s.actor_user_id and ip.status='active';
 if cfg.empresa_id is null or cpf is null then return jsonb_build_object('target',null,'externalEffects',false); end if;
 update private.eva_clinic_emergency_sessions set provider_history_checked_at=clock_timestamp() where id=s.id;
 return jsonb_build_object('target',jsonb_build_object('attemptId',s.id,'consultationCode',s.consultation_code,
  'createdAt',s.created_at,'empresaId',s.empresa_id,'productId',s.product_id,'clientId',s.beneficiary_client_id,
  'cpf',cpf,'providerBaseUrl',cfg.base_url),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_session_recheck_target(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_recheck_target(uuid,uuid,uuid,uuid) to service_role;

-- Forward-only, asserted patches of the live bodies (they carry earlier
-- separate-principal patches, so they are never re-created from old text).
-- Each old fragment must occur exactly once, or the whole release fails.
create function private.eva_emergency_recovery_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare d text;
begin
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'emergency_recovery_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
end; $$;
revoke all on function private.eva_emergency_recovery_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_emergency_recovery_patch('public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)',
 $old$perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_empresa_id::text||':'||p_product_id::text||':'||p_beneficiary_client_id::text,0));$old$,
 $new$perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_empresa_id::text||':'||p_product_id::text||':'||p_beneficiary_client_id::text,0));
 perform private.eva_clinic_emergency_session_expire_stale(p_empresa_id,p_product_id,p_beneficiary_client_id);$new$);

select private.eva_emergency_recovery_patch('private.eva_clinic_emergency_session_claim_paid_legacy(uuid,uuid,uuid,uuid,uuid)',
 $old$s.status in ('FINISHED','CANCELED')$old$,
 $new$s.status in ('FINISHED','CANCELED','EXPIRED')$new$);

select private.eva_emergency_recovery_patch('public.eva_clinic_consultation_terminal_record(uuid,text,text,timestamptz,text,text,text)',
 $old$cmd uuid:=gen_random_uuid(); payload jsonb;$old$,
 $new$cmd uuid:=gen_random_uuid(); payload jsonb; restored integer:=0;$new$);

select private.eva_emergency_recovery_patch('public.eva_clinic_consultation_terminal_record(uuid,text,text,timestamptz,text,text,text)',
 $old$return jsonb_build_object('attemptId',s.id,'status',p_status,'clinicalCompleted',p_status='FINISHED','replayed',false,'externalEffects',false);$old$,
 $new$-- LSX proved the visit was canceled: a paid PA use reserved at claim time
 -- is given back once (a replay returns earlier and never reaches this point).
 if p_status='CANCELED' and s.access_kind='PAID' and s.entitlement_id is not null then
  update public.eva_clinic_entitlements set remaining_uses=remaining_uses+1,updated_at=now()
   where id=s.entitlement_id and remaining_uses is not null;
  get diagnostics restored=row_count;
  if restored>0 then
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(s.empresa_id,s.product_id,'clinic.entitlement',s.entitlement_id,'clinic.entitlement.use_restored','SYSTEM_RECONCILIATION',
    jsonb_build_object('attemptId',s.id,'consultationCode',p_code,'receiptHash',p_receipt_hash),cmd,s.actor_user_id);
  end if;
 end if;
 return jsonb_build_object('attemptId',s.id,'status',p_status,'clinicalCompleted',p_status='FINISHED','replayed',false,
  'usageRestored',restored>0,'externalEffects',false);$new$);

drop function private.eva_emergency_recovery_patch(regprocedure,text,text);
notify pgrst,'reload schema';
commit;
