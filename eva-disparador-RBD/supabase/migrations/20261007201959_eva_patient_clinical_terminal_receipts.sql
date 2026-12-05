-- Only authenticated provider history may end a clinical session. A link,
-- browser return, timeout or cancellation is never proof of a doctor's visit.
begin;
alter table private.eva_clinic_emergency_sessions add column provider_history_checked_at timestamptz;
alter table private.eva_clinic_emergency_sessions drop constraint eva_clinic_emergency_sessions_status_check;
alter table private.eva_clinic_emergency_sessions add constraint eva_clinic_emergency_sessions_status_check
 check(status in ('COMMIT_PENDING','ACTIVE','UNKNOWN','FINISHED','CANCELED'));
create table private.eva_clinic_consultation_terminal_receipts (
 attempt_id uuid primary key references private.eva_clinic_emergency_sessions(id),
 empresa_id uuid not null references public.crm_empresas(id), product_id uuid not null references public.eva_products(id),
 client_id uuid not null references public.crm_leads(id), consultation_code text not null,
 status text not null check(status in ('FINISHED','CANCELED')), ended_at timestamptz,
 observed_at timestamptz not null default now(),
 receipt_hash text not null check(receipt_hash ~ '^[0-9a-f]{64}$'),
 doctor_cpf_hash text, doctor_crm_hash text,
 command_id uuid not null references public.eva_commands(id), created_at timestamptz not null default now(),
 check((status='FINISHED' and ended_at is not null and doctor_cpf_hash ~ '^[0-9a-f]{64}$' and doctor_cpf_hash is not null
  and doctor_crm_hash ~ '^[0-9a-f]{64}$' and doctor_crm_hash is not null)
  or (status='CANCELED' and doctor_cpf_hash is null and doctor_crm_hash is null)),
 unique(empresa_id,product_id,consultation_code)
);
alter table private.eva_clinic_consultation_terminal_receipts enable row level security;
revoke all on private.eva_clinic_consultation_terminal_receipts from public,anon,authenticated,service_role;
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
 values('patient.clinic.consultation.terminal','CLINIC','PATIENT','CUSTOM','patient.plan.self','HIGH',false,false)
 on conflict(command_type) do nothing;

create function private.eva_clinic_terminal_scope_ok(s private.eva_clinic_emergency_sessions)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.eva_clinic_provider_bindings b
  join public.eva_client_auth_links l on l.empresa_id=b.empresa_id and l.client_id=b.client_id and l.status='ACTIVE' and l.user_id=s.actor_user_id
  join public.eva_identity_profiles ip on ip.user_id=l.user_id and ip.status='active'
  join public.eva_clinic_product_config cfg on cfg.empresa_id=b.empresa_id and cfg.product_id=b.product_id
  join public.eva_products p on p.id=cfg.product_id and p.code='MOBIMEDICAL' and p.status='active'
  join public.crm_empresas e on e.id=cfg.empresa_id and e.active
  join public.agents a on a.id=cfg.default_agent_id and a.empresa_id=cfg.empresa_id
  where b.empresa_id=s.empresa_id and b.product_id=s.product_id and b.client_id=s.beneficiary_client_id
   and private.eva_clinic_financial_binding_owned(b) and private.eva_clinic_valid_cpf(ip.cpf_digits)
   and b.provider_client_ref_hash=encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')
   and cfg.provider_key='MOBIMEDICAL' and cfg.enabled and cfg.effect_mode='ACTIVE')
 and exists(select 1 from public.eva_event_ledger e where e.empresa_id=s.empresa_id and e.product_id=s.product_id
  and e.aggregate_id=s.id and e.actor_user_id=s.actor_user_id and e.event_type='clinic.emergency_session.claimed'
  and e.payload->>'accessKind'=s.access_kind)
 and exists(select 1 from public.eva_event_ledger e where e.empresa_id=s.empresa_id and e.product_id=s.product_id
  and e.aggregate_id=s.id and e.actor_user_id=s.actor_user_id and e.event_type='clinic.emergency_session.completed'
  and e.payload->>'status'='ACTIVE');
$$;
revoke all on function private.eva_clinic_terminal_scope_ok(private.eva_clinic_emergency_sessions) from public,anon,authenticated,service_role;

create function public.eva_clinic_consultation_terminal_candidates(p_empresa_id uuid,p_product_id uuid,p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; cfg public.eva_clinic_product_config;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 25 then
  raise exception 'clinical_terminal_scope_invalid' using errcode='22023'; end if;
 select config.* into cfg from public.eva_clinic_product_config config
  join public.eva_products p on p.id=config.product_id and p.code='MOBIMEDICAL' and p.status='active'
  join public.crm_empresas e on e.id=config.empresa_id and e.active
  join public.agents a on a.id=config.default_agent_id and a.empresa_id=config.empresa_id
  where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL'
   and config.enabled and config.effect_mode='ACTIVE';
 if cfg.empresa_id is null then raise exception 'clinical_terminal_scope_denied' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('attemptId',s.id,'consultationCode',s.consultation_code,'createdAt',s.created_at,
  'empresaId',s.empresa_id,'productId',s.product_id,'clientId',s.beneficiary_client_id,'cpf',ip.cpf_digits,'providerBaseUrl',cfg.base_url)),'[]'::jsonb)
 into result from (select * from private.eva_clinic_emergency_sessions x where x.empresa_id=p_empresa_id and x.product_id=p_product_id
  and x.status='ACTIVE' and private.eva_clinic_terminal_scope_ok(x)
  order by x.provider_history_checked_at nulls first,x.updated_at,x.id limit p_limit for update skip locked) s
 join public.eva_identity_profiles ip on ip.user_id=s.actor_user_id;
 -- Rotate the bounded read queue. An old consultation still in progress must
 -- not starve newer attempts forever when there are more than 25 active ones.
 update private.eva_clinic_emergency_sessions set provider_history_checked_at=clock_timestamp()
  where id in (select (item->>'attemptId')::uuid from jsonb_array_elements(result) item);
 return jsonb_build_object('records',result,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_consultation_terminal_candidates(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_consultation_terminal_candidates(uuid,uuid,integer) to service_role;

create function public.eva_clinic_consultation_terminal_record(p_attempt_id uuid,p_code text,p_status text,p_ended_at timestamptz,
 p_receipt_hash text,p_doctor_cpf_hash text default null,p_doctor_crm_hash text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; r private.eva_clinic_consultation_terminal_receipts;
 cmd uuid:=gen_random_uuid(); payload jsonb;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_status is null or p_status not in ('FINISHED','CANCELED') or (p_status='FINISHED' and p_ended_at is null) or p_ended_at>now()
  or p_code is null or length(p_code) not between 1 and 180 or p_code ~ '[[:space:][:cntrl:]]'
  or coalesce(p_receipt_hash,'') !~ '^[0-9a-f]{64}$'
  or (p_status='FINISHED' and (coalesce(p_doctor_cpf_hash,'') !~ '^[0-9a-f]{64}$' or coalesce(p_doctor_crm_hash,'') !~ '^[0-9a-f]{64}$'))
  or (p_status='CANCELED' and (p_doctor_cpf_hash is not null or p_doctor_crm_hash is not null)) then
  raise exception 'clinical_terminal_receipt_invalid' using errcode='22023'; end if;
 select * into s from private.eva_clinic_emergency_sessions where id=p_attempt_id for update;
 if s.id is null or not coalesce(private.eva_clinic_terminal_scope_ok(s),false) then
  raise exception 'clinical_terminal_scope_denied' using errcode='42501'; end if;
 if s.consultation_code is distinct from p_code then raise exception 'clinical_terminal_code_conflict' using errcode='23505'; end if;
 if p_ended_at<s.created_at then raise exception 'clinical_terminal_receipt_invalid' using errcode='22023'; end if;
 select * into r from private.eva_clinic_consultation_terminal_receipts where attempt_id=s.id;
 if r.attempt_id is not null then
  if r.status is distinct from p_status or r.ended_at is distinct from p_ended_at or r.receipt_hash is distinct from p_receipt_hash
   or r.doctor_cpf_hash is distinct from p_doctor_cpf_hash or r.doctor_crm_hash is distinct from p_doctor_crm_hash then
   raise exception 'clinical_terminal_receipt_conflict' using errcode='23505'; end if;
  return jsonb_build_object('attemptId',s.id,'status',r.status,'clinicalCompleted',r.status='FINISHED','replayed',true,'externalEffects',false);
 end if;
 if s.status<>'ACTIVE' then raise exception 'clinical_terminal_transition_denied' using errcode='55000'; end if;
 payload:=jsonb_build_object('attemptId',s.id,'clientId',s.beneficiary_client_id,'consultationCode',p_code,'status',p_status,
  'endedAt',p_ended_at,'receiptHash',p_receipt_hash,'doctorCpfHash',p_doctor_cpf_hash,'doctorCrmHash',p_doctor_crm_hash,'clinicalCompleted',p_status='FINISHED');
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values(cmd,s.empresa_id,s.product_id,'patient.clinic.consultation.terminal','clinic.emergency_session',s.id,'clinical-terminal:'||s.id,
  payload,'EXECUTED','patient.plan.self','HIGH',false,'SYSTEM_RECONCILIATION',s.actor_user_id);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,'patient.clinic.consultation.terminal','SYSTEM_RECONCILIATION',payload,cmd,s.actor_user_id);
 insert into private.eva_clinic_consultation_terminal_receipts(attempt_id,empresa_id,product_id,client_id,consultation_code,status,ended_at,receipt_hash,doctor_cpf_hash,doctor_crm_hash,command_id)
 values(s.id,s.empresa_id,s.product_id,s.beneficiary_client_id,p_code,p_status,p_ended_at,p_receipt_hash,p_doctor_cpf_hash,p_doctor_crm_hash,cmd);
 update private.eva_clinic_emergency_sessions set status=p_status,magic_link=null,safe_error=null,
  finished_at=p_ended_at,reconciliation_ref='lsx-history:'||p_code,reconciliation_receipt_sha256=p_receipt_hash,updated_at=now() where id=s.id;
 return jsonb_build_object('attemptId',s.id,'status',p_status,'clinicalCompleted',p_status='FINISHED','replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_consultation_terminal_record(uuid,text,text,timestamptz,text,text,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_consultation_terminal_record(uuid,text,text,timestamptz,text,text,text) to service_role;
-- Retire the historical path which had no required physician evidence.
revoke all on function public.eva_clinic_emergency_session_reconcile_finished(uuid,uuid,uuid,text,text,text,timestamptz) from public,anon,authenticated,service_role;

-- Clinical access projection is intentionally separate from finance. A closed
-- free visit blocks LSX 207 without inventing a canceled financial contract.
create function private.eva_clinic_access_projection(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb; terminal private.eva_clinic_consultation_terminal_receipts;
begin
 state:=private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id);
 if state->>'financialStatus' is distinct from 'PENDENTE' then return state; end if;
 select r.* into terminal from private.eva_clinic_consultation_terminal_receipts r
  join private.eva_clinic_emergency_sessions s on s.id=r.attempt_id and s.access_kind='TRIAL' and s.status=r.status
  join public.eva_commands c on c.id=r.command_id and c.empresa_id=r.empresa_id and c.product_id=r.product_id
   and c.aggregate_id=r.attempt_id and c.command_type='patient.clinic.consultation.terminal' and c.status='EXECUTED'
   and c.payload->>'receiptHash'=r.receipt_hash and c.payload->>'status'=r.status
  join public.eva_event_ledger e on e.causation_id=c.id and e.empresa_id=c.empresa_id and e.product_id=c.product_id
   and e.aggregate_id=c.aggregate_id and e.event_type=c.command_type and e.payload=c.payload
  where r.empresa_id=p_empresa_id and r.product_id=p_product_id and r.client_id=p_client_id
  order by r.created_at desc limit 1;
 if terminal.attempt_id is null then return state; end if;
 return state||jsonb_build_object('financialStatus','CANCELADO','providerPlanId',null,'coverageUntil',null,'canConsultPaid',false,
  'clinicalAccessReason','TRIAL_TERMINAL','trialTerminalAttemptId',terminal.attempt_id,
  'version',encode(extensions.digest(state::text||':'||terminal.receipt_hash,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_clinic_access_projection(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Forward-only, asserted patch of two canonical workers: the original finance
-- projection remains unchanged for the patient financial UI and ledger.
do $$ declare body text; previous text; begin
 select pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure) into body;
 previous:=body;
 body:=replace(body,'private.eva_patient_plan_financial_state(b.empresa_id,b.product_id,b.client_id)',
  'private.eva_clinic_access_projection(b.empresa_id,b.product_id,b.client_id)');
 if body=previous then raise exception 'clinical_projection_claim_patch_missing'; end if;
 previous:=body;
 body:=replace(body,'or state->>''contractId'' is null then continue;',
  'or (state->>''contractId'' is null and state->>''clinicalAccessReason'' is distinct from ''TRIAL_TERMINAL'') then continue;');
 if body=previous then raise exception 'clinical_projection_contract_patch_missing'; end if;
 execute body;
 select pg_get_functiondef('public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text)'::regprocedure) into body;
 previous:=body;
 body:=replace(body,'private.eva_patient_plan_financial_state(q.empresa_id,q.product_id,q.client_id)',
  'private.eva_clinic_access_projection(q.empresa_id,q.product_id,q.client_id)');
 if body=previous then raise exception 'clinical_projection_complete_patch_missing'; end if;
 execute body;
 select pg_get_functiondef('private.eva_clinic_emergency_session_claim_paid_legacy(uuid,uuid,uuid,uuid,uuid)'::regprocedure) into body;
 previous:=body; body:=replace(body,'s.status=''FINISHED''','s.status in (''FINISHED'',''CANCELED'')');
 if body=previous then raise exception 'clinical_canceled_replay_patch_missing'; end if;
 execute body;
end; $$;
notify pgrst,'reload schema';
commit;
