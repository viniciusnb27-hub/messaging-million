-- Financial coverage is EVA authority; LSX enrollment happens only after the
-- patient's authenticated PA consent. Provider ambiguity is never POST-retried.
begin;
create table private.eva_clinic_financial_syncs (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 client_id uuid not null references public.crm_leads(id),
 actor_user_id uuid not null references auth.users(id),
 native_session_id uuid not null,
 proof_hash text not null check(proof_hash ~ '^[0-9a-f]{64}$'),
 cpf_sha256 text not null check(cpf_sha256 ~ '^[0-9a-f]{64}$'),
 config_sha256 text not null check(config_sha256 ~ '^[0-9a-f]{64}$'),
 financial_version text not null check(financial_version ~ '^[0-9a-f]{64}$'),
 financial_state jsonb not null,
 status text not null default 'READY' check(status in ('READY','CLAIMED','VERIFIED','UNKNOWN','SUPERSEDED')),
 consent_command_id uuid not null references public.eva_commands(id),
 dispatch_command_id uuid references public.eva_commands(id),
 receipt_command_id uuid references public.eva_commands(id),
 provider_patient_id text check(provider_patient_id ~ '^[1-9][0-9]{0,14}$'),
 tag_id text check(tag_id ~ '^[1-9][0-9]{0,14}$'),
 receipt_hash text check(receipt_hash ~ '^[0-9a-f]{64}$'),
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(empresa_id,product_id,client_id,financial_version),
 check(status='READY' or dispatch_command_id is not null),
 check(status not in ('VERIFIED','SUPERSEDED') or (provider_patient_id is not null and tag_id is not null and receipt_hash is not null and receipt_command_id is not null))
);
alter table private.eva_clinic_financial_syncs enable row level security;
revoke all on private.eva_clinic_financial_syncs from public,anon,authenticated,service_role;
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
 values ('patient.clinic.financial.consent','CLINIC','PATIENT','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.clinic.financial.provision','CLINIC','PATIENT','CUSTOM','patient.plan.self','HIGH',false,true),
 ('patient.clinic.financial.receipt','CLINIC','PATIENT','CUSTOM','patient.plan.self','HIGH',false,false)
 on conflict(command_type) do nothing;

create function private.eva_clinic_financial_identity_context_ok(t private.eva_clinic_financial_syncs)
returns boolean language sql stable security definer set search_path='' as $$
 select coalesce(private.eva_patient_plan_actor(t.actor_user_id),false)
 and exists(select 1 from private.eva_patient_auth_accounts a
  join private.eva_patient_auth_devices d on d.user_id=a.user_id
  join auth.sessions s on s.id=d.native_session_id and s.user_id=d.user_id
  where a.user_id=t.actor_user_id and a.empresa_id=t.empresa_id and d.native_session_id=t.native_session_id and d.proof_hash=t.proof_hash
   and d.revoked_at is null and d.expires_at>now() and d.unlocked_until>now() and (s.not_after is null or s.not_after>now()))
 and exists(select 1 from public.eva_identity_profiles ip join public.eva_client_auth_links l on l.user_id=ip.user_id
  where ip.user_id=t.actor_user_id and ip.status='active' and private.eva_clinic_valid_cpf(ip.cpf_digits)
   and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=t.cpf_sha256
   and l.empresa_id=t.empresa_id and l.client_id=t.client_id and l.status='ACTIVE')
 and t.config_sha256=private.eva_clinic_trial_config_hash(t.empresa_id,t.product_id)
 and exists(select 1 from public.eva_clinic_product_config cfg join public.eva_products p on p.id=cfg.product_id
  join public.crm_empresas e on e.id=cfg.empresa_id and e.active
  join public.agents a on a.id=cfg.default_agent_id and a.empresa_id=cfg.empresa_id
  where cfg.empresa_id=t.empresa_id and cfg.product_id=t.product_id and p.code='MOBIMEDICAL' and p.status='active'
   and cfg.provider_key='MOBIMEDICAL' and cfg.enabled and cfg.effect_mode='ACTIVE')
 and exists(select 1 from public.eva_commands c join public.eva_event_ledger e on e.causation_id=c.id
  where c.id=t.consent_command_id and c.empresa_id=t.empresa_id and c.product_id=t.product_id and c.actor_user_id=t.actor_user_id
   and c.command_type='patient.clinic.financial.consent' and c.aggregate_id=t.id and c.status='EXECUTED'
   and c.payload=jsonb_build_object('consentVersion','patient-clinic-paid-pa-v1','accepted',true,'clientId',t.client_id,'financialVersion',t.financial_version)
   and e.empresa_id=t.empresa_id and e.product_id=t.product_id and e.aggregate_id=t.id and e.payload=c.payload
   and e.event_type=c.command_type)
 and (t.status='READY' or exists(select 1 from public.eva_commands c join public.eva_event_ledger e on e.causation_id=c.id
  where c.id=t.dispatch_command_id and c.empresa_id=t.empresa_id and c.product_id=t.product_id and c.actor_user_id=t.actor_user_id
   and c.command_type='patient.clinic.financial.provision' and c.aggregate_id=t.id and c.status='EXECUTED'
   and c.payload=jsonb_build_object('syncId',t.id,'clientId',t.client_id,'financialVersion',t.financial_version,'externalEffects',true)
   and e.empresa_id=t.empresa_id and e.product_id=t.product_id and e.aggregate_id=t.id and e.payload=c.payload and e.event_type=c.command_type));
$$;
revoke all on function private.eva_clinic_financial_identity_context_ok(private.eva_clinic_financial_syncs) from public,anon,authenticated,service_role;
create function private.eva_clinic_financial_context_ok(t private.eva_clinic_financial_syncs)
returns boolean language sql stable security definer set search_path='' as $$
 select private.eva_clinic_financial_identity_context_ok(t)
 and t.financial_state=private.eva_patient_plan_financial_state(t.empresa_id,t.product_id,t.client_id)
 and t.financial_state->>'financialStatus'='PAGANTE' and (t.financial_state->>'canConsultPaid')::boolean
 and (t.financial_state->>'coverageUntil')::timestamptz>now()
 and t.financial_state->>'providerPlanId' in ('203','204','206');
$$;
revoke all on function private.eva_clinic_financial_context_ok(private.eva_clinic_financial_syncs) from public,anon,authenticated,service_role;

create function private.eva_clinic_financial_summary(t private.eva_clinic_financial_syncs)
returns jsonb language sql immutable set search_path='' as $$
 select jsonb_build_object('syncId',t.id,'status',case when t.status='CLAIMED' then 'IN_PROGRESS' else t.status end,
  'empresaId',t.empresa_id,'productId',t.product_id,'clientId',t.client_id,'financialVersion',t.financial_version,'externalEffects',false);
$$;
revoke all on function private.eva_clinic_financial_summary(private.eva_clinic_financial_syncs) from public,anon,authenticated,service_role;

-- Metadata alone is not ownership. Accept only an immutable verified receipt
-- from this native patient workflow or the preceding owned trial workflow.
create function private.eva_clinic_financial_binding_owned(b public.eva_clinic_provider_bindings)
returns boolean language sql stable security definer set search_path='' as $$
 select b.provider_key='MOBIMEDICAL' and b.metadata->>'identityHashScheme'='sha256-cpf-digits-v1'
 and coalesce(b.metadata->>'providerPatientId','') ~ '^[1-9][0-9]{0,14}$'
 and (
  exists(select 1 from private.eva_clinic_financial_syncs t
   join public.eva_commands c on c.id=t.receipt_command_id and c.empresa_id=t.empresa_id and c.product_id=t.product_id
    and c.aggregate_id=t.id and c.actor_user_id=t.actor_user_id and c.command_type='patient.clinic.financial.receipt' and c.status='EXECUTED'
   join public.eva_event_ledger e on e.causation_id=c.id and e.empresa_id=c.empresa_id and e.product_id=c.product_id
    and e.aggregate_id=c.aggregate_id and e.event_type=c.command_type and e.payload=c.payload
   where t.empresa_id=b.empresa_id and t.product_id=b.product_id and t.client_id=b.client_id and t.status in ('VERIFIED','SUPERSEDED')
    and t.cpf_sha256=b.provider_client_ref_hash and t.provider_patient_id=b.metadata->>'providerPatientId'
    and b.metadata->>'financialClientMarker'=b.client_id::text
    and c.payload->>'providerPatientId'=t.provider_patient_id and c.payload->>'receiptHash'=t.receipt_hash
    and c.payload->>'financialVersion'=t.financial_version)
  or exists(select 1 from private.eva_clinic_trial_provisionings t
   join public.eva_commands c on c.id=t.provider_command_id and c.empresa_id=t.empresa_id and c.product_id=t.product_id
    and c.aggregate_id=t.id and c.actor_user_id=t.actor_user_id and c.command_type='patient.clinic.trial.207.receipt' and c.status='EXECUTED'
   join public.eva_event_ledger e on e.causation_id=c.id and e.empresa_id=c.empresa_id and e.product_id=c.product_id
    and e.aggregate_id=c.aggregate_id and e.event_type=c.command_type and e.payload=c.payload
   where t.id::text=b.metadata->>'trialId' and t.empresa_id=b.empresa_id and t.product_id=b.product_id and t.client_id=b.client_id
    and t.cpf_sha256=b.provider_client_ref_hash and t.status='VERIFIED' and t.provider_patient_id=b.metadata->>'providerPatientId'
    and c.payload->>'status'='VERIFIED' and c.payload->>'receiptHash'=t.receipt_hash)
 );
$$;
revoke all on function private.eva_clinic_financial_binding_owned(public.eva_clinic_provider_bindings) from public,anon,authenticated,service_role;

create function public.eva_patient_clinic_paid_prepare(p_consent_accepted boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare scope jsonb; state jsonb; t private.eva_clinic_financial_syncs; uid uuid:=auth.uid(); cmd uuid:=gen_random_uuid();
 sync_id uuid:=gen_random_uuid(); payload jsonb; ip public.eva_identity_profiles; sid uuid; ph text;
begin
 if p_consent_accepted is distinct from true or not private.eva_clinic_trial_native_session_ok(uid)
  or not coalesce(private.eva_patient_plan_actor(uid),false) then raise exception 'patient_paid_clinic_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,true);
 state:=private.eva_patient_plan_financial_state((scope->>'empresaId')::uuid,(scope->>'productId')::uuid,(scope->>'clientId')::uuid);
 select * into ip from public.eva_identity_profiles where user_id=uid and status='active';
 if not private.eva_clinic_valid_cpf(ip.cpf_digits) then raise exception 'patient_paid_identity_denied' using errcode='42501'; end if;
 sid:=(auth.jwt()->>'session_id')::uuid;
 ph:=encode(extensions.digest(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','sha256'),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended((scope->>'empresaId')||':'||(scope->>'productId')||':'||(scope->>'clientId'),0));
 -- Resume an older uncertain provider write using fresh native proof even if
 -- money/coverage changed meanwhile. This grants only GET reconciliation.
 select * into t from private.eva_clinic_financial_syncs where empresa_id=(scope->>'empresaId')::uuid and product_id=(scope->>'productId')::uuid
  and client_id=(scope->>'clientId')::uuid and status in ('CLAIMED','UNKNOWN') order by created_at limit 1 for update;
 if t.id is not null then
  if t.actor_user_id is distinct from uid then raise exception 'patient_paid_scope_denied' using errcode='42501'; end if;
  update private.eva_clinic_financial_syncs set native_session_id=sid,proof_hash=ph,
   status=case when status='CLAIMED' and updated_at<=now()-interval '2 minutes' then 'UNKNOWN' else status end
   where id=t.id returning * into t;
  if not private.eva_clinic_financial_identity_context_ok(t) then raise exception 'patient_paid_scope_denied' using errcode='42501'; end if;
  return private.eva_clinic_financial_summary(t)||jsonb_build_object('financialReconciliationRequired',t.financial_state is distinct from state);
 end if;
 if state->>'financialStatus' is distinct from 'PAGANTE' or coalesce(state->>'providerPlanId','') not in ('203','204','206')
  or (state->>'coverageUntil')::timestamptz is null or (state->>'coverageUntil')::timestamptz<=now() then raise exception 'patient_paid_clinic_denied' using errcode='42501'; end if;
 select * into t from private.eva_clinic_financial_syncs where empresa_id=(scope->>'empresaId')::uuid and product_id=(scope->>'productId')::uuid
  and client_id=(scope->>'clientId')::uuid and financial_version=state->>'version' for update;
 if found then
  if t.actor_user_id is distinct from uid then raise exception 'patient_paid_scope_denied' using errcode='42501'; end if;
  update private.eva_clinic_financial_syncs set native_session_id=sid,proof_hash=ph where id=t.id returning * into t;
  if not private.eva_clinic_financial_context_ok(t) then raise exception 'patient_paid_scope_denied' using errcode='42501'; end if;
  return private.eva_clinic_financial_summary(t);
 end if;
 -- A different unresolved write cannot be repeated under a newer financial version.
 if exists(select 1 from private.eva_clinic_financial_syncs x where x.empresa_id=(scope->>'empresaId')::uuid
  and x.product_id=(scope->>'productId')::uuid and x.client_id=(scope->>'clientId')::uuid and x.status in ('CLAIMED','UNKNOWN'))
 then raise exception 'patient_paid_reconciliation_required' using errcode='42501'; end if;
 payload:=jsonb_build_object('consentVersion','patient-clinic-paid-pa-v1','accepted',true,'clientId',(scope->>'clientId')::uuid,'financialVersion',state->>'version');
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values(cmd,(scope->>'empresaId')::uuid,(scope->>'productId')::uuid,'patient.clinic.financial.consent','clinic.patient',sync_id,
  'patient-clinic-paid:'||uid||':'||(state->>'version'),payload,'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',uid);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values((scope->>'empresaId')::uuid,(scope->>'productId')::uuid,'clinic.patient',sync_id,'patient.clinic.financial.consent','CLINIC_OPERATION',payload,cmd,uid);
 insert into private.eva_clinic_financial_syncs(id,empresa_id,product_id,client_id,actor_user_id,native_session_id,proof_hash,cpf_sha256,config_sha256,financial_version,financial_state,consent_command_id)
 values(sync_id,(scope->>'empresaId')::uuid,(scope->>'productId')::uuid,(scope->>'clientId')::uuid,uid,sid,ph,
  encode(extensions.digest(ip.cpf_digits,'sha256'),'hex'),private.eva_clinic_trial_config_hash((scope->>'empresaId')::uuid,(scope->>'productId')::uuid),state->>'version',state,cmd) returning * into t;
 if not private.eva_clinic_financial_context_ok(t) then raise exception 'patient_paid_scope_denied' using errcode='42501'; end if;
 return private.eva_clinic_financial_summary(t);
end; $$;
revoke all on function public.eva_patient_clinic_paid_prepare(boolean) from public,anon,service_role;
grant execute on function public.eva_patient_clinic_paid_prepare(boolean) to authenticated;

create function public.eva_patient_clinic_paid_status(p_sync_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare t private.eva_clinic_financial_syncs;
begin
 select * into t from private.eva_clinic_financial_syncs where id=p_sync_id and actor_user_id=auth.uid();
 if not found or not private.eva_clinic_trial_native_session_ok(auth.uid()) or t.native_session_id::text is distinct from auth.jwt()->>'session_id'
  or not private.eva_clinic_financial_identity_context_ok(t)
  or (t.status not in ('CLAIMED','UNKNOWN','SUPERSEDED') and not private.eva_clinic_financial_context_ok(t)) then raise exception 'patient_paid_scope_denied' using errcode='42501'; end if;
 return private.eva_clinic_financial_summary(t);
end; $$;
revoke all on function public.eva_patient_clinic_paid_status(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_clinic_paid_status(uuid) to authenticated;

create function public.eva_clinic_financial_sync_command(p_sync_id uuid,p_actor_user_id uuid,p_action text,p_input jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.eva_clinic_financial_syncs; b public.eva_clinic_provider_bindings; ip public.eva_identity_profiles;
 cfg public.eva_clinic_product_config; cmd uuid; payload jsonb; holder_cpf text; provider_id text; trial_id text; result jsonb; final_status text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 select * into t from private.eva_clinic_financial_syncs where id=p_sync_id and actor_user_id=p_actor_user_id for update;
 if not found or not private.eva_clinic_financial_identity_context_ok(t)
  or (t.status in ('READY','VERIFIED') and not private.eva_clinic_financial_context_ok(t)) then raise exception 'patient_paid_scope_denied' using errcode='42501'; end if;
 if p_action='claim' then
  if t.status in ('VERIFIED','SUPERSEDED') then return private.eva_clinic_financial_summary(t); end if;
  if t.status='CLAIMED' and t.updated_at<=now()-interval '2 minutes' then
   update private.eva_clinic_financial_syncs set status='UNKNOWN',updated_at=now() where id=t.id returning * into t;
  end if;
  if t.status='CLAIMED' then return private.eva_clinic_financial_summary(t); end if;
  if t.status='UNKNOWN' and p_input->>'reconcile' is distinct from 'true' then return private.eva_clinic_financial_summary(t); end if;
  if t.status='READY' then
   cmd:=gen_random_uuid(); payload:=jsonb_build_object('syncId',t.id,'clientId',t.client_id,'financialVersion',t.financial_version,'externalEffects',true);
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
   values(cmd,t.empresa_id,t.product_id,'patient.clinic.financial.provision','clinic.patient',t.id,'clinic-financial-provision:'||t.id,payload,'EXECUTED','patient.plan.self','HIGH',true,'CLINIC_OPERATION',t.actor_user_id);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(t.empresa_id,t.product_id,'clinic.patient',t.id,'patient.clinic.financial.provision','CLINIC_OPERATION',payload,cmd,t.actor_user_id);
   update private.eva_clinic_financial_syncs set status='CLAIMED',dispatch_command_id=cmd,updated_at=now() where id=t.id returning * into t;
  end if;
  select * into ip from public.eva_identity_profiles where user_id=t.actor_user_id;
  select * into cfg from public.eva_clinic_product_config where empresa_id=t.empresa_id and product_id=t.product_id and provider_key='MOBIMEDICAL';
  select * into b from public.eva_clinic_provider_bindings where empresa_id=t.empresa_id and product_id=t.product_id and client_id=t.client_id and provider_key='MOBIMEDICAL';
  if b.id is not null then
   if not private.eva_clinic_financial_binding_owned(b) or b.provider_client_ref_hash is distinct from t.cpf_sha256 or b.metadata->>'identityHashScheme' is distinct from 'sha256-cpf-digits-v1'
    or coalesce(b.metadata->>'providerPatientId','') !~ '^[1-9][0-9]{0,14}$' then raise exception 'provider_binding_denied' using errcode='42501'; end if;
   provider_id:=b.metadata->>'providerPatientId'; trial_id:=b.metadata->>'trialId';
   if trial_id is not null and not exists(select 1 from private.eva_clinic_trial_provisionings trial where trial.id::text=trial_id and trial.empresa_id=t.empresa_id
    and trial.product_id=t.product_id and trial.client_id=t.client_id and trial.cpf_sha256=t.cpf_sha256 and trial.status='VERIFIED' and trial.provider_patient_id=provider_id)
   then raise exception 'provider_binding_denied' using errcode='42501'; end if;
   if trial_id is null and b.metadata->>'financialClientMarker' is distinct from t.client_id::text then raise exception 'provider_binding_denied' using errcode='42501'; end if;
   update private.eva_clinic_financial_syncs set provider_patient_id=provider_id where id=t.id returning * into t;
  end if;
  if t.financial_state->>'role'='dependent' then
   select identity.cpf_digits into holder_cpf from public.eva_finance_contracts contract
    join public.eva_client_auth_links link on link.empresa_id=contract.empresa_id and link.client_id=contract.source_lead_id and link.status='ACTIVE'
    join public.eva_identity_profiles identity on identity.user_id=link.user_id and identity.status='active'
    join public.eva_clinic_provider_bindings binding on binding.empresa_id=contract.empresa_id and binding.product_id=t.product_id and binding.client_id=contract.source_lead_id
     and binding.provider_key='MOBIMEDICAL' and binding.status='ACTIVE' and private.eva_clinic_financial_binding_owned(binding)
     and binding.provider_client_ref_hash=encode(extensions.digest(identity.cpf_digits,'sha256'),'hex')
    where contract.id=(t.financial_state->>'contractId')::uuid and contract.empresa_id=t.empresa_id;
   if not private.eva_clinic_valid_cpf(holder_cpf) then raise exception 'holder_provider_binding_required' using errcode='42501'; end if;
  end if;
  result:=private.eva_clinic_financial_summary(t)||jsonb_build_object('status',t.status,'cpf',ip.cpf_digits,'name',ip.display_name,'email',ip.email,'phone',ip.phone,
   'financialStatus','PAGANTE','providerPlanId',(t.financial_state->>'providerPlanId')::integer,'coverageUntil',t.financial_state->>'coverageUntil',
   'providerBaseUrl',cfg.base_url,'defaultAgentId',cfg.default_agent_id,'allowCreate',b.id is null,'holderCpf',holder_cpf,'providerPatientId',provider_id,'trialId',trial_id);
  return result;
 elsif p_action='unknown' then
  if t.status in ('VERIFIED','SUPERSEDED') then return private.eva_clinic_financial_summary(t); end if;
  if t.status<>'CLAIMED' then raise exception 'financial_sync_transition_denied'; end if;
  update private.eva_clinic_financial_syncs set status='UNKNOWN',updated_at=now() where id=t.id returning * into t;
  return private.eva_clinic_financial_summary(t);
 elsif p_action='finish' then
  if t.status in ('VERIFIED','SUPERSEDED') then
   if p_input->>'providerPatientId' is distinct from t.provider_patient_id or p_input->>'tagId' is distinct from t.tag_id
    or p_input->>'receiptHash' is distinct from t.receipt_hash or p_input->>'financialVersion' is distinct from t.financial_version then
    raise exception 'financial_sync_receipt_conflict' using errcode='23505'; end if;
   return private.eva_clinic_financial_summary(t);
  end if;
  if t.status not in ('CLAIMED','UNKNOWN') or coalesce(p_input->>'providerPatientId','') !~ '^[1-9][0-9]{0,14}$'
   or coalesce(p_input->>'tagId','') !~ '^[1-9][0-9]{0,14}$' or coalesce(p_input->>'receiptHash','') !~ '^[0-9a-f]{64}$'
   or p_input->>'financialVersion' is distinct from t.financial_version
   or (t.provider_patient_id is not null and t.provider_patient_id is distinct from p_input->>'providerPatientId') then raise exception 'financial_sync_receipt_denied'; end if;
  select * into b from public.eva_clinic_provider_bindings where empresa_id=t.empresa_id and product_id=t.product_id and client_id=t.client_id and provider_key='MOBIMEDICAL' for update;
  if b.id is not null and (not private.eva_clinic_financial_binding_owned(b) or b.provider_client_ref_hash is distinct from t.cpf_sha256 or b.metadata->>'providerPatientId' is distinct from p_input->>'providerPatientId')
  then raise exception 'provider_binding_denied' using errcode='42501'; end if;
  final_status:=case when private.eva_clinic_financial_context_ok(t) then 'VERIFIED' else 'SUPERSEDED' end;
  cmd:=gen_random_uuid(); payload:=jsonb_build_object('syncId',t.id,'financialVersion',t.financial_version,'providerPatientId',p_input->>'providerPatientId','tagId',p_input->>'tagId','receiptHash',p_input->>'receiptHash','status',final_status);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
  values(cmd,t.empresa_id,t.product_id,'patient.clinic.financial.receipt','clinic.patient',t.id,'clinic-financial-receipt:'||t.id,payload,'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',t.actor_user_id);
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(t.empresa_id,t.product_id,'clinic.patient',t.id,'patient.clinic.financial.receipt','CLINIC_OPERATION',payload,cmd,t.actor_user_id);
  insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
  values(t.empresa_id,t.product_id,t.client_id,'MOBIMEDICAL',t.cpf_sha256,case when final_status='VERIFIED' then 'ACTIVE' else 'STALE' end,now(),jsonb_build_object('identityHashScheme','sha256-cpf-digits-v1',
   'financialClientMarker',t.client_id,'providerPatientId',p_input->>'providerPatientId','financialVersion',case when final_status='VERIFIED' then t.financial_version end,'receiptHash',p_input->>'receiptHash'))
  on conflict(empresa_id,product_id,client_id,provider_key) do update set status=excluded.status,last_verified_at=now(),metadata=public.eva_clinic_provider_bindings.metadata||excluded.metadata;
  update private.eva_clinic_financial_syncs set status=final_status,provider_patient_id=p_input->>'providerPatientId',tag_id=p_input->>'tagId',receipt_hash=p_input->>'receiptHash',receipt_command_id=cmd,updated_at=now()
   where id=t.id returning * into t;
  return private.eva_clinic_financial_summary(t);
 end if;
 raise exception 'financial_sync_action_denied';
end; $$;
revoke all on function public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb) to service_role;

-- A provider binding can follow financial state while its patient is offline.
-- This queue can update an already-owned patient only; it cannot enroll one.
create table private.eva_clinic_financial_reconciliations (
 id uuid primary key default gen_random_uuid(),
 binding_id uuid not null references public.eva_clinic_provider_bindings(id) on delete restrict,
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 client_id uuid not null references public.crm_leads(id),
 actor_user_id uuid not null references auth.users(id),
 provider_patient_id text not null check(provider_patient_id ~ '^[1-9][0-9]{0,14}$'),
 cpf_sha256 text not null check(cpf_sha256 ~ '^[0-9a-f]{64}$'),
 config_sha256 text not null check(config_sha256 ~ '^[0-9a-f]{64}$'),
 financial_version text not null check(financial_version ~ '^[0-9a-f]{64}$'),
 financial_state jsonb not null,
 status text not null default 'READY' check(status in ('READY','CLAIMED','UNKNOWN','VERIFIED','SUPERSEDED')),
 dispatch_command_id uuid references public.eva_commands(id),
 receipt_command_id uuid references public.eva_commands(id),
 tag_id text check(tag_id ~ '^[1-9][0-9]{0,14}$'),
 receipt_hash text check(receipt_hash ~ '^[0-9a-f]{64}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(binding_id,financial_version),
 check(status='READY' or dispatch_command_id is not null),
 check(status not in ('VERIFIED','SUPERSEDED') or (receipt_command_id is not null and receipt_hash is not null and tag_id is not null))
);
alter table private.eva_clinic_financial_reconciliations enable row level security;
revoke all on private.eva_clinic_financial_reconciliations from public,anon,authenticated,service_role;
create unique index eva_clinic_financial_one_pending_binding on private.eva_clinic_financial_reconciliations(binding_id)
 where status in ('READY','CLAIMED','UNKNOWN');
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
 values ('patient.clinic.financial.reconcile','CLINIC','PATIENT','CUSTOM','patient.plan.self','HIGH',false,true),
 ('patient.clinic.financial.reconcile.receipt','CLINIC','PATIENT','CUSTOM','patient.plan.self','HIGH',false,false)
 on conflict(command_type) do nothing;

create function public.eva_clinic_financial_sync_claim_batch(p_empresa_id uuid,p_product_id uuid,p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path='' as $$
declare b public.eva_clinic_provider_bindings; cfg public.eva_clinic_product_config; ip public.eva_identity_profiles;
 q private.eva_clinic_financial_reconciliations; state jsonb; records jsonb:='[]'::jsonb; actor uuid;
 cmd uuid; payload jsonb; holder_cpf text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 25 then
  raise exception 'financial_sync_scope_invalid' using errcode='22023'; end if;
 select config.* into cfg from public.eva_clinic_product_config config
 join public.eva_products product on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
 join public.crm_empresas company on company.id=config.empresa_id and company.active
 join public.agents agent on agent.id=config.default_agent_id and agent.empresa_id=config.empresa_id
 where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL'
  and config.enabled and config.effect_mode='ACTIVE';
 if cfg.empresa_id is null then raise exception 'financial_sync_scope_denied' using errcode='42501'; end if;
 for b in select binding.* from public.eva_clinic_provider_bindings binding
  where binding.empresa_id=p_empresa_id and binding.product_id=p_product_id and binding.provider_key='MOBIMEDICAL'
   and private.eva_clinic_financial_binding_owned(binding)
  order by binding.updated_at,binding.id for update skip locked
 loop
  exit when jsonb_array_length(records)>=p_limit;
  actor:=null; holder_cpf:=null;
  select link.user_id into actor from public.eva_client_auth_links link join public.eva_identity_profiles identity on identity.user_id=link.user_id
   where link.empresa_id=b.empresa_id and link.client_id=b.client_id and link.status='ACTIVE' and identity.status='active'
    and private.eva_clinic_valid_cpf(identity.cpf_digits) and encode(extensions.digest(identity.cpf_digits,'sha256'),'hex')=b.provider_client_ref_hash;
  if actor is null then continue; end if;
  select * into ip from public.eva_identity_profiles where user_id=actor;
  -- An unresolved native provider mutation must first reconcile through its
  -- own receipt path. A newer queue version cannot blind-retry it.
  if exists(select 1 from private.eva_clinic_financial_syncs pending where pending.empresa_id=b.empresa_id and pending.product_id=b.product_id
   and pending.client_id=b.client_id and pending.status in ('CLAIMED','UNKNOWN')) then continue; end if;
  state:=private.eva_patient_plan_financial_state(b.empresa_id,b.product_id,b.client_id);
  if state->>'financialStatus' not in ('PAGANTE','ATRASADO','CANCELADO') or state->>'contractId' is null then continue; end if;
  if state->>'financialStatus'='PAGANTE' and (state->>'providerPlanId' not in ('203','204','206') or state->>'coverageUntil' is null) then continue; end if;
  select * into q from private.eva_clinic_financial_reconciliations where binding_id=b.id and status in ('READY','CLAIMED','UNKNOWN') for update;
  if q.id is null then
   if b.metadata->>'financialVersion'=state->>'version' then continue; end if;
   if exists(select 1 from private.eva_clinic_financial_reconciliations where binding_id=b.id and financial_version=state->>'version' and status='VERIFIED') then continue; end if;
   insert into private.eva_clinic_financial_reconciliations(binding_id,empresa_id,product_id,client_id,actor_user_id,provider_patient_id,cpf_sha256,config_sha256,financial_version,financial_state)
   values(b.id,b.empresa_id,b.product_id,b.client_id,actor,b.metadata->>'providerPatientId',b.provider_client_ref_hash,
    private.eva_clinic_trial_config_hash(b.empresa_id,b.product_id),state->>'version',state) returning * into q;
  end if;
  if q.provider_patient_id is distinct from b.metadata->>'providerPatientId' or q.cpf_sha256 is distinct from b.provider_client_ref_hash
   or q.config_sha256 is distinct from private.eva_clinic_trial_config_hash(b.empresa_id,b.product_id) then continue; end if;
  -- Missing holder identity is a prerequisite failure, not an attempted
  -- provider mutation. Keep READY until the dependency is verifiable.
  if q.financial_state->>'role'='dependent' then
   select identity.cpf_digits into holder_cpf from public.eva_finance_contracts contract
    join public.eva_client_auth_links link on link.empresa_id=contract.empresa_id and link.client_id=contract.source_lead_id and link.status='ACTIVE'
    join public.eva_identity_profiles identity on identity.user_id=link.user_id and identity.status='active'
    join public.eva_clinic_provider_bindings binding on binding.empresa_id=contract.empresa_id and binding.product_id=q.product_id and binding.client_id=contract.source_lead_id
     and binding.provider_key='MOBIMEDICAL' and private.eva_clinic_financial_binding_owned(binding)
    where contract.id=(q.financial_state->>'contractId')::uuid and contract.empresa_id=q.empresa_id;
   if not coalesce(private.eva_clinic_valid_cpf(holder_cpf),false) then continue; end if;
  end if;
  if q.status='CLAIMED' and q.updated_at>now()-interval '2 minutes' then continue; end if;
  if q.status='CLAIMED' then
   update private.eva_clinic_financial_reconciliations set status='UNKNOWN',updated_at=now() where id=q.id returning * into q;
  end if;
  if q.status='READY' then
   cmd:=gen_random_uuid(); payload:=jsonb_build_object('syncId',q.id,'bindingId',b.id,'financialVersion',q.financial_version,'allowCreate',false);
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
   values(cmd,q.empresa_id,q.product_id,'patient.clinic.financial.reconcile','clinic.patient',q.id,'clinic-financial-reconcile:'||q.id,
    payload,'EXECUTED','patient.plan.self','HIGH',true,'SYSTEM_RECONCILIATION',q.actor_user_id);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(q.empresa_id,q.product_id,'clinic.patient',q.id,'patient.clinic.financial.reconcile','SYSTEM_RECONCILIATION',payload,cmd,q.actor_user_id);
   update private.eva_clinic_financial_reconciliations set status='CLAIMED',dispatch_command_id=cmd,updated_at=now() where id=q.id returning * into q;
  end if;
  records:=records||jsonb_build_array(jsonb_build_object('syncId',q.id,'id',q.id,'empresaId',q.empresa_id,'productId',q.product_id,'clientId',q.client_id,
   'version',q.financial_version,'financialVersion',q.financial_version,'status',q.status,'financialStatus',q.financial_state->>'financialStatus',
   'providerPlanId',case when q.financial_state->>'financialStatus'='PAGANTE' then q.financial_state->'providerPlanId' else 'null'::jsonb end,
   'coverageUntil',case when q.financial_state->>'financialStatus'='PAGANTE' then q.financial_state->'coverageUntil' else 'null'::jsonb end,
   'cpf',ip.cpf_digits,'name',ip.display_name,'email',ip.email,'phone',ip.phone,'providerPatientId',q.provider_patient_id,
   'trialId',b.metadata->>'trialId','holderCpf',holder_cpf,'providerBaseUrl',cfg.base_url,'defaultAgentId',cfg.default_agent_id,'allowCreate',false));
 end loop;
 return jsonb_build_object('records',records,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer) to service_role;

create function public.eva_clinic_financial_sync_complete(p_sync_id uuid,p_status text,p_patient_id text,p_tag_id text,p_receipt_hash text,p_version text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare q private.eva_clinic_financial_reconciliations; b public.eva_clinic_provider_bindings; current_state jsonb;
 cmd uuid:=gen_random_uuid(); payload jsonb; final_status text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_status is null or p_status not in ('VERIFIED','UNKNOWN') then raise exception 'financial_sync_transition_denied' using errcode='22023'; end if;
 select * into q from private.eva_clinic_financial_reconciliations where id=p_sync_id;
 if q.id is null or p_version is distinct from q.financial_version then raise exception 'financial_sync_scope_denied' using errcode='42501'; end if;
 select * into b from public.eva_clinic_provider_bindings where id=q.binding_id for update;
 select * into q from private.eva_clinic_financial_reconciliations where id=p_sync_id for update;
 if not coalesce(private.eva_clinic_financial_binding_owned(b),false) or b.empresa_id is distinct from q.empresa_id or b.product_id is distinct from q.product_id
  or b.client_id is distinct from q.client_id or b.provider_client_ref_hash is distinct from q.cpf_sha256
  or b.metadata->>'providerPatientId' is distinct from q.provider_patient_id
  or q.config_sha256 is distinct from private.eva_clinic_trial_config_hash(q.empresa_id,q.product_id) then
  raise exception 'financial_sync_scope_denied' using errcode='42501'; end if;
 if not exists(select 1 from public.eva_commands c join public.eva_event_ledger e on e.causation_id=c.id
  where c.id=q.dispatch_command_id and c.empresa_id=q.empresa_id and c.product_id=q.product_id and c.aggregate_id=q.id
   and c.command_type='patient.clinic.financial.reconcile' and c.status='EXECUTED' and c.payload->>'financialVersion'=q.financial_version
   and e.empresa_id=c.empresa_id and e.product_id=c.product_id and e.aggregate_id=c.aggregate_id and e.payload=c.payload and e.event_type=c.command_type) then
  raise exception 'financial_sync_scope_denied' using errcode='42501'; end if;
 if q.status in ('VERIFIED','SUPERSEDED') then
  if p_status<>'VERIFIED' or p_patient_id is distinct from q.provider_patient_id or p_tag_id is distinct from q.tag_id or p_receipt_hash is distinct from q.receipt_hash then
   raise exception 'financial_sync_receipt_conflict' using errcode='23505'; end if;
  return jsonb_build_object('syncId',q.id,'status',q.status,'replayed',true,'externalEffects',false);
 end if;
 if q.status not in ('CLAIMED','UNKNOWN') then raise exception 'financial_sync_transition_denied' using errcode='22023'; end if;
 if p_status='UNKNOWN' then
  update private.eva_clinic_financial_reconciliations set status='UNKNOWN',updated_at=now() where id=q.id;
  return jsonb_build_object('syncId',q.id,'status','UNKNOWN','externalEffects',false);
 end if;
 if p_patient_id is distinct from q.provider_patient_id or coalesce(p_tag_id,'') !~ '^[1-9][0-9]{0,14}$'
  or coalesce(p_receipt_hash,'') !~ '^[0-9a-f]{64}$' then raise exception 'financial_sync_receipt_denied' using errcode='22023'; end if;
 current_state:=private.eva_patient_plan_financial_state(q.empresa_id,q.product_id,q.client_id);
 final_status:=case when current_state->>'version'=q.financial_version and current_state=q.financial_state then 'VERIFIED' else 'SUPERSEDED' end;
 payload:=jsonb_build_object('syncId',q.id,'financialVersion',q.financial_version,'providerPatientId',p_patient_id,'tagId',p_tag_id,'receiptHash',p_receipt_hash,'status',final_status);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values(cmd,q.empresa_id,q.product_id,'patient.clinic.financial.reconcile.receipt','clinic.patient',q.id,'clinic-financial-reconcile-receipt:'||q.id,
  payload,'EXECUTED','patient.plan.self','HIGH',false,'SYSTEM_RECONCILIATION',q.actor_user_id);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(q.empresa_id,q.product_id,'clinic.patient',q.id,'patient.clinic.financial.reconcile.receipt','SYSTEM_RECONCILIATION',payload,cmd,q.actor_user_id);
 update private.eva_clinic_financial_reconciliations set status=final_status,receipt_hash=p_receipt_hash,tag_id=p_tag_id,receipt_command_id=cmd,updated_at=now() where id=q.id;
 if final_status='VERIFIED' then
  update public.eva_clinic_provider_bindings set status=case when q.financial_state->>'financialStatus'='PAGANTE' then 'ACTIVE' else 'REVOKED' end,
   last_verified_at=now(),updated_at=now(),metadata=metadata||jsonb_build_object('financialVersion',q.financial_version,'financialStatus',q.financial_state->>'financialStatus',
    'financialReconciliationId',q.id,'receiptHash',p_receipt_hash,'tagId',p_tag_id) where id=b.id;
 end if;
 return jsonb_build_object('syncId',q.id,'status',final_status,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text) to service_role;
notify pgrst,'reload schema';
commit;
