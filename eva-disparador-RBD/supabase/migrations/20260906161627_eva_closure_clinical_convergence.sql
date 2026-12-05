-- Completion is an evidence-backed internal reconciliation, never a client
-- assertion or an expiry timer. Provider transport remains separately gated.
begin;

-- The (uuid,text,uuid) OS helper permits the service JWT itself. A service
-- executor must instead recheck the explicit human actor through the
-- (uuid,uuid,text) overload, which has no service-role shortcut.
create or replace function private.eva_clinic_emergency_actor_allowed(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_actor_user_id uuid
) returns boolean language sql stable security definer
set search_path=pg_catalog,public,private as $$
  select p_actor_user_id is not null
    and private.eva_is_member(p_empresa_id,p_actor_user_id)
    and exists(select 1 from public.crm_leads l where l.empresa_id=p_empresa_id and l.id=p_beneficiary_client_id)
    and (private.eva_has_capability(p_empresa_id,p_actor_user_id,'org.manage')
      or private.eva_client_relationship_active(p_empresa_id,p_product_id,
        private.eva_current_client_id(p_empresa_id,p_actor_user_id),p_beneficiary_client_id));
$$;
revoke all on function private.eva_clinic_emergency_actor_allowed(uuid,uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function public.eva_clinic_patient_document(p_actor_user_id uuid,p_request_id uuid)
returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,public,private as $$
declare r public.eva_clinic_appointment_requests; v_cpf text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select * into r from public.eva_clinic_appointment_requests where id=p_request_id;
  if not found or p_actor_user_id is null or not coalesce(private.eva_clinic_emergency_actor_allowed(
    r.empresa_id,r.product_id,r.beneficiary_client_id,p_actor_user_id),false)
    or not coalesce(private.eva_has_capability(r.empresa_id,p_actor_user_id,'org.manage')
      or private.eva_client_has_entitlement(r.empresa_id,r.product_id,r.beneficiary_client_id,null),false) then
    raise exception 'Clinical access denied' using errcode='42501';
  end if;
  v_cpf:=private.eva_clinic_document_for_scope(r.empresa_id,r.product_id,r.beneficiary_client_id);
  if v_cpf is null then raise exception 'Clinical identity not ready' using errcode='42501'; end if;
  return jsonb_build_object('patientCpf',v_cpf);
end;
$$;
revoke all on function public.eva_clinic_patient_document(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_patient_document(uuid,uuid) to service_role;

alter table private.eva_clinic_emergency_sessions
  add column finished_at timestamptz,
  add column reconciliation_ref text,
  add column reconciliation_receipt_sha256 text;

create unique index eva_clinic_emergency_reconciliation_ref
  on private.eva_clinic_emergency_sessions(empresa_id,product_id,reconciliation_ref)
  where reconciliation_ref is not null;

create or replace function public.eva_clinic_emergency_session_reconcile_finished(
  p_attempt_id uuid, p_empresa_id uuid, p_product_id uuid,
  p_consultation_code text, p_provider_receipt_ref text,
  p_receipt_sha256 text, p_provider_finished_at timestamptz
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private as $$
declare s private.eva_clinic_emergency_sessions;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_consultation_code is null or length(p_consultation_code) not between 1 and 180
    or p_consultation_code ~ '[[:space:][:cntrl:]]'
    or p_provider_receipt_ref is null or length(p_provider_receipt_ref) not between 1 and 180
    or p_provider_receipt_ref ~ '[[:space:][:cntrl:]]'
    or p_receipt_sha256 is null or p_receipt_sha256 !~ '^[a-f0-9]{64}$'
    or p_provider_finished_at is null or p_provider_finished_at > now() then
    raise exception 'Verified provider completion receipt required' using errcode='22023';
  end if;
  select * into s from private.eva_clinic_emergency_sessions
    where id=p_attempt_id and empresa_id=p_empresa_id and product_id=p_product_id for update;
  if not found then raise exception 'Clinical attempt missing' using errcode='22023'; end if;
  if p_provider_finished_at < s.created_at then
    raise exception 'Completion predates clinical attempt' using errcode='22023';
  end if;
  if s.consultation_code is not null and s.consultation_code<>p_consultation_code then
    raise exception 'Clinical consultation mismatch' using errcode='23505';
  end if;
  if s.status='FINISHED' then
    if s.reconciliation_ref is distinct from p_provider_receipt_ref
      or s.reconciliation_receipt_sha256 is distinct from p_receipt_sha256
      or s.finished_at is distinct from p_provider_finished_at then
      raise exception 'Clinical reconciliation conflict' using errcode='23505';
    end if;
    return jsonb_build_object('status','FINISHED','attemptId',s.id,'idempotent',true,'externalEffects',false);
  end if;
  if s.status not in ('ACTIVE','UNKNOWN') then
    raise exception 'Clinical attempt not reconcilable' using errcode='55000';
  end if;
  update private.eva_clinic_emergency_sessions set status='FINISHED',
    consultation_code=p_consultation_code, magic_link=null, safe_error=null,
    finished_at=p_provider_finished_at, reconciliation_ref=p_provider_receipt_ref,
    reconciliation_receipt_sha256=p_receipt_sha256, updated_at=now() where id=s.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,
    event_type,reason_code,payload,actor_user_id)
  values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,
    'clinic.emergency_session.reconciled','SYSTEM_RECONCILIATION',
    jsonb_build_object('fromStatus',s.status,'status','FINISHED',
      'providerReceiptRef',p_provider_receipt_ref,'receiptSha256',p_receipt_sha256,
      'finishedAt',p_provider_finished_at),s.actor_user_id);
  return jsonb_build_object('status','FINISHED','attemptId',s.id,'idempotent',false,'externalEffects',false);
end;
$$;
revoke all on function public.eva_clinic_emergency_session_reconcile_finished(uuid,uuid,uuid,text,text,text,timestamptz)
  from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_reconcile_finished(uuid,uuid,uuid,text,text,text,timestamptz)
  to service_role;
comment on function public.eva_clinic_emergency_session_reconcile_finished(uuid,uuid,uuid,text,text,text,timestamptz)
  is 'Internal only: caller must independently verify a provider completion receipt matched to this attempt. A timeout or browser return is not evidence. Never called by the portal.';

commit;
