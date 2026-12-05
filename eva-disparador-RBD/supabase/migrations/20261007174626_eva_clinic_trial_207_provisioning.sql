-- First PA consent authorizes only LSX 207 provisioning. No payment or visit is
-- created here. Ambiguous provider writes can only be reconciled with reads.
begin;

create table private.eva_clinic_trial_provisionings (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 client_id uuid not null references public.crm_leads(id),
 actor_user_id uuid not null references auth.users(id),
 status text not null default 'READY' check(status in ('READY','CLAIMED','VERIFIED','UNKNOWN')),
 provider_plan_id integer not null default 207 check(provider_plan_id=207),
 cpf_sha256 text not null check(cpf_sha256 ~ '^[0-9a-f]{64}$'),
 provider_config_sha256 text not null check(provider_config_sha256 ~ '^[0-9a-f]{64}$'),
 -- Deliberately no FK: deleting an Auth session must still revoke access.
 native_session_id uuid not null,
 proof_hash text not null check(proof_hash ~ '^[0-9a-f]{64}$'),
 consent_command_id uuid not null references public.eva_commands(id),
 dispatch_command_id uuid references public.eva_commands(id),
 provider_patient_id text check(provider_patient_id ~ '^[1-9][0-9]{0,14}$'),
 degustacao_tag_id text check(degustacao_tag_id ~ '^[1-9][0-9]{0,14}$'),
 receipt_hash text check(receipt_hash ~ '^[0-9a-f]{64}$'),
 provider_command_id uuid references public.eva_commands(id),
 safe_error text,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(empresa_id,product_id,client_id),
 check(status='READY' or dispatch_command_id is not null),
 check(status <> 'VERIFIED' or (provider_patient_id is not null and degustacao_tag_id is not null
  and receipt_hash is not null and provider_command_id is not null))
);
alter table private.eva_clinic_trial_provisionings enable row level security;
revoke all on private.eva_clinic_trial_provisionings from public,anon,authenticated,service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
 values ('patient.clinic.trial.207.consent','CLINIC','TRIAL','CUSTOM','patient.plan.self','HIGH',false,false),
 ('patient.clinic.trial.207.provision','CLINIC','TRIAL','CUSTOM','patient.plan.self','HIGH',false,true),
 ('patient.clinic.trial.207.receipt','CLINIC','TRIAL','CUSTOM','patient.plan.self','HIGH',false,false)
 on conflict(command_type) do nothing;

-- This check takes the stored native proof explicitly, so service-role calls
-- cannot exploit the general session helper's auth.uid() IS NULL exception.
create function private.eva_clinic_trial_context_ok(p_user uuid,p_empresa uuid,p_product uuid,p_client uuid,p_cpf_hash text,p_session uuid,p_proof_hash text)
returns boolean language sql stable security definer set search_path='' as $$
 select coalesce(private.eva_patient_plan_actor(p_user),false)
 and exists(select 1 from private.eva_patient_auth_accounts a
  join private.eva_patient_auth_devices d on d.user_id=a.user_id
  join auth.sessions s on s.id=d.native_session_id and s.user_id=d.user_id
  where a.user_id=p_user and a.empresa_id=p_empresa and d.native_session_id=p_session and d.proof_hash=p_proof_hash
   and d.revoked_at is null and d.expires_at>now() and d.unlocked_until>now() and (s.not_after is null or s.not_after>now()))
 and exists(select 1 from private.eva_patient_self_registration_consents c
  join private.eva_patient_self_registration_challenges ch on ch.id=c.challenge_id
  where c.user_id=p_user and c.completed_at is not null and ch.status='COMPLETED' and ch.bound_user_id=p_user
   and ch.route_empresa_id=p_empresa and ch.completed_at is not null)
 and exists(select 1 from public.eva_identity_profiles ip where ip.user_id=p_user and ip.status='active'
  and private.eva_clinic_valid_cpf(ip.cpf_digits) and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=p_cpf_hash)
 and (p_client is null or exists(select 1 from public.eva_client_auth_links l join public.crm_leads cl on cl.id=l.client_id and cl.empresa_id=l.empresa_id
  where l.user_id=p_user and l.empresa_id=p_empresa and l.client_id=p_client and l.status='ACTIVE'))
 and exists(select 1 from public.eva_clinic_product_config c
  join public.crm_empresas e on e.id=c.empresa_id and e.active
  join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
  join public.agents a on a.id=c.default_agent_id and a.empresa_id=c.empresa_id
  where c.empresa_id=p_empresa and c.product_id=p_product and c.provider_key='MOBIMEDICAL'
   and c.enabled and c.effect_mode='ACTIVE' and nullif(btrim(c.base_url),'') is not null)
 and not exists(select 1 from public.eva_client_relationships r where r.empresa_id=p_empresa and r.product_id=p_product
  and r.beneficiary_client_id=p_client and r.responsible_client_id<>p_client and r.status='ACTIVE'
  and r.relationship_type in ('DEPENDENT','BENEFICIARY','GUARDIAN')
  and r.valid_from<=now() and (r.valid_until is null or r.valid_until>=now()))
 -- Prior paid lifecycle cannot become a fresh degustacao after arrears/cancellation.
 and not exists(select 1 from public.eva_finance_contracts fc left join public.eva_finance_offers o on o.id=fc.offer_id
  where fc.empresa_id=p_empresa and fc.source_lead_id=p_client and (o.sale_product_id=p_product or fc.commercial_snapshot ? 'patientPlan')
   and (fc.status<>'draft' or fc.cancelled_at is not null));
$$;
revoke all on function private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text) from public,anon,authenticated,service_role;

create function private.eva_clinic_trial_native_session_ok(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select coalesce(p_user=auth.uid(),false)
 and coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','') ~ '^[0-9a-f]{64}$'
 and exists(select 1 from private.eva_patient_auth_devices d join auth.sessions s on s.id=d.native_session_id and s.user_id=d.user_id
  where d.user_id=p_user and d.native_session_id::text=auth.jwt()->>'session_id'
   and d.proof_hash=encode(extensions.digest(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','sha256'),'hex')
   and d.revoked_at is null and d.expires_at>now() and d.unlocked_until>now() and (s.not_after is null or s.not_after>now()));
$$;
revoke all on function private.eva_clinic_trial_native_session_ok(uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_trial_config_hash(p_empresa uuid,p_product uuid)
returns text language sql stable security definer set search_path='' as $$
 select encode(extensions.digest(jsonb_build_object('empresaId',c.empresa_id,'productId',c.product_id,
  'providerKey',c.provider_key,'baseUrl',c.base_url,'defaultAgentId',c.default_agent_id,
  'enabled',c.enabled,'effectMode',c.effect_mode,'providerPlanId',207)::text,'sha256'),'hex')
 from public.eva_clinic_product_config c where c.empresa_id=p_empresa and c.product_id=p_product and c.provider_key='MOBIMEDICAL';
$$;
revoke all on function private.eva_clinic_trial_config_hash(uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_trial_receipt_context_ok(t private.eva_clinic_trial_provisionings)
returns boolean language sql stable security definer set search_path='' as $$
 select private.eva_clinic_trial_context_ok(t.actor_user_id,t.empresa_id,t.product_id,t.client_id,t.cpf_sha256,t.native_session_id,t.proof_hash)
 and t.provider_config_sha256=private.eva_clinic_trial_config_hash(t.empresa_id,t.product_id)
 and exists(select 1 from public.eva_commands c join public.eva_event_ledger e on e.causation_id=c.id
  where c.id=t.consent_command_id and c.empresa_id=t.empresa_id and c.product_id=t.product_id and c.actor_user_id=t.actor_user_id
   and c.command_type='patient.clinic.trial.207.consent' and c.aggregate_id=t.id and c.status='EXECUTED'
   and c.payload=jsonb_build_object('consentVersion','patient-clinic-trial-207-v1','accepted',true,'clientId',t.client_id,'providerPlanId',207)
   and e.empresa_id=t.empresa_id and e.product_id=t.product_id and e.aggregate_id=t.id
   and e.event_type='patient.clinic.trial.207.consent' and e.payload=c.payload)
 and (t.status='READY' or exists(select 1 from public.eva_commands c join public.eva_event_ledger e on e.causation_id=c.id
  where c.id=t.dispatch_command_id and c.empresa_id=t.empresa_id and c.product_id=t.product_id and c.actor_user_id=t.actor_user_id
   and c.command_type='patient.clinic.trial.207.provision' and c.aggregate_id=t.id and c.status='EXECUTED' and c.external_effect
   and c.idempotency_key='trial-provision:'||t.id
   and c.payload=jsonb_build_object('trialId',t.id,'clientId',t.client_id,'providerPlanId',207,'status','CLAIMED',
    'consentCommandId',t.consent_command_id,'cpfSha256',t.cpf_sha256,'providerConfigSha256',t.provider_config_sha256,'externalEffects',true)
   and e.empresa_id=t.empresa_id and e.product_id=t.product_id and e.aggregate_id=t.id
   and e.event_type='patient.clinic.trial.207.provision' and e.payload=c.payload));
$$;
revoke all on function private.eva_clinic_trial_receipt_context_ok(private.eva_clinic_trial_provisionings) from public,anon,authenticated,service_role;

create function private.eva_clinic_trial_summary(t private.eva_clinic_trial_provisionings)
returns jsonb language sql immutable set search_path='' as $$
 select jsonb_build_object('trialId',t.id,'status',t.status,'empresaId',t.empresa_id,'productId',t.product_id,'clientId',t.client_id,'providerPlanId',207,'externalEffects',false);
$$;
revoke all on function private.eva_clinic_trial_summary(private.eva_clinic_trial_provisionings) from public,anon,authenticated,service_role;

create function public.eva_patient_clinic_trial_prepare(p_consent_accepted boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; t private.eva_clinic_trial_provisionings; cmd uuid:=gen_random_uuid();
 trial uuid:=gen_random_uuid(); h text; sid uuid; ph text; payload jsonb;
begin
 if p_consent_accepted is distinct from true or not private.eva_clinic_trial_native_session_ok(uid)
  or not coalesce(private.eva_patient_plan_actor(uid),false) then raise exception 'patient_clinic_trial_denied' using errcode='42501'; end if;
 sid:=(auth.jwt()->>'session_id')::uuid;
 ph:=encode(extensions.digest(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','sha256'),'hex');
 scope:=private.eva_patient_plan_scope(uid,true);
 select encode(extensions.digest(ip.cpf_digits,'sha256'),'hex') into h from public.eva_identity_profiles ip where ip.user_id=uid;
 if not private.eva_clinic_trial_context_ok(uid,(scope->>'empresaId')::uuid,(scope->>'productId')::uuid,(scope->>'clientId')::uuid,h,sid,ph)
 then raise exception 'patient_clinic_trial_denied' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended((scope->>'empresaId')||':'||(scope->>'productId')||':'||(scope->>'clientId'),0));
 select * into t from private.eva_clinic_trial_provisionings where empresa_id=(scope->>'empresaId')::uuid
  and product_id=(scope->>'productId')::uuid and client_id=(scope->>'clientId')::uuid for update;
 if found then
  if t.actor_user_id is distinct from uid or t.cpf_sha256 is distinct from h
   or t.provider_config_sha256 is distinct from private.eva_clinic_trial_config_hash(t.empresa_id,t.product_id)
  then raise exception 'trial_scope_denied' using errcode='42501'; end if;
  -- A freshly unlocked session may resume this same consent, never create another dispatch.
  update private.eva_clinic_trial_provisionings set native_session_id=sid,proof_hash=ph where id=t.id returning * into t;
  return private.eva_clinic_trial_summary(t)||jsonb_build_object('replayed',true,'status',case when t.status='CLAIMED' then 'IN_PROGRESS' else t.status end);
 end if;
 if exists(select 1 from private.eva_clinic_received_pa_entitlement_ids((scope->>'empresaId')::uuid,(scope->>'productId')::uuid,(scope->>'clientId')::uuid))
  or exists(select 1 from private.eva_clinic_emergency_sessions where empresa_id=(scope->>'empresaId')::uuid and product_id=(scope->>'productId')::uuid
   and beneficiary_client_id=(scope->>'clientId')::uuid and access_kind='TRIAL')
  or exists(select 1 from public.eva_clinic_provider_bindings where empresa_id=(scope->>'empresaId')::uuid and product_id=(scope->>'productId')::uuid
   and client_id=(scope->>'clientId')::uuid and provider_key='MOBIMEDICAL')
 then raise exception 'patient_clinic_trial_unavailable' using errcode='42501'; end if;
 payload:=jsonb_build_object('consentVersion','patient-clinic-trial-207-v1','accepted',true,'clientId',(scope->>'clientId')::uuid,'providerPlanId',207);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
 values(cmd,(scope->>'empresaId')::uuid,(scope->>'productId')::uuid,'patient.clinic.trial.207.consent','clinic.trial',trial,
  'patient-clinic-trial-207:'||uid,payload,'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',uid,jsonb_build_object('trialId',trial,'externalEffects',false));
 insert into private.eva_clinic_trial_provisionings(id,empresa_id,product_id,client_id,actor_user_id,cpf_sha256,native_session_id,proof_hash,consent_command_id,provider_config_sha256)
 values(trial,(scope->>'empresaId')::uuid,(scope->>'productId')::uuid,(scope->>'clientId')::uuid,uid,h,sid,ph,cmd,
  private.eva_clinic_trial_config_hash((scope->>'empresaId')::uuid,(scope->>'productId')::uuid)) returning * into t;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(t.empresa_id,t.product_id,'clinic.trial',t.id,'patient.clinic.trial.207.consent','CLINIC_OPERATION',payload,cmd,uid);
 return private.eva_clinic_trial_summary(t);
end; $$;
revoke all on function public.eva_patient_clinic_trial_prepare(boolean) from public,anon,service_role;
grant execute on function public.eva_patient_clinic_trial_prepare(boolean) to authenticated;

create function public.eva_patient_clinic_trial_status(p_trial_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare t private.eva_clinic_trial_provisionings;
begin
 select * into t from private.eva_clinic_trial_provisionings where id=p_trial_id and actor_user_id=auth.uid();
 if not found or not private.eva_clinic_trial_native_session_ok(auth.uid())
  or t.native_session_id::text is distinct from auth.jwt()->>'session_id'
  or not private.eva_clinic_trial_receipt_context_ok(t) then raise exception 'trial_scope_denied' using errcode='42501'; end if;
 return private.eva_clinic_trial_summary(t);
end; $$;
revoke all on function public.eva_patient_clinic_trial_status(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_clinic_trial_status(uuid) to authenticated;

create function public.eva_patient_clinic_trial_eligibility()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); s jsonb; h text; ok boolean:=false;
begin
 if private.eva_clinic_trial_native_session_ok(uid) and coalesce(private.eva_patient_plan_actor(uid),false) then
  s:=private.eva_patient_plan_scope(uid,false);
  select encode(extensions.digest(ip.cpf_digits,'sha256'),'hex') into h from public.eva_identity_profiles ip where ip.user_id=uid;
  ok:=private.eva_clinic_trial_context_ok(uid,(s->>'empresaId')::uuid,(s->>'productId')::uuid,(s->>'clientId')::uuid,h,
   (auth.jwt()->>'session_id')::uuid,encode(extensions.digest(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','sha256'),'hex'))
   and not exists(select 1 from private.eva_clinic_received_pa_entitlement_ids((s->>'empresaId')::uuid,(s->>'productId')::uuid,(s->>'clientId')::uuid))
   and not exists(select 1 from private.eva_clinic_emergency_sessions x where x.empresa_id=(s->>'empresaId')::uuid and x.product_id=(s->>'productId')::uuid and x.beneficiary_client_id=(s->>'clientId')::uuid and x.access_kind='TRIAL');
 end if;
 return jsonb_build_object('eligible',coalesce(ok,false),'trialAvailable',coalesce(ok,false),'providerPlanId',207,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_clinic_trial_eligibility() from public,anon,service_role;
grant execute on function public.eva_patient_clinic_trial_eligibility() to authenticated;

create function public.eva_clinic_trial_provisioning_claim(p_trial_id uuid,p_actor_user_id uuid,p_reconcile boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.eva_clinic_trial_provisionings; ip public.eva_identity_profiles; r jsonb; cfg public.eva_clinic_product_config;
 dispatch uuid:=gen_random_uuid(); payload jsonb;
begin
 if auth.role() is distinct from 'service_role' or p_actor_user_id is null or p_reconcile is null then raise exception 'trial_service_required' using errcode='42501'; end if;
 select * into t from private.eva_clinic_trial_provisionings where id=p_trial_id and actor_user_id=p_actor_user_id;
 if not found then raise exception 'trial_scope_denied' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(t.empresa_id::text||':'||t.product_id::text||':'||t.client_id::text,0));
 select * into t from private.eva_clinic_trial_provisionings where id=p_trial_id and actor_user_id=p_actor_user_id for update;
 if not found or not private.eva_clinic_trial_receipt_context_ok(t) then raise exception 'trial_scope_denied' using errcode='42501'; end if;
 r:=private.eva_clinic_trial_summary(t);
 if t.status='CLAIMED' then return r||jsonb_build_object('status','IN_PROGRESS'); end if;
 if t.status='VERIFIED' and not p_reconcile then return r; end if;
 if t.status='UNKNOWN' and not p_reconcile then return r; end if;
 if p_reconcile and t.status not in ('UNKNOWN','VERIFIED') then raise exception 'trial_reconcile_invalid' using errcode='22023'; end if;
 if exists(select 1 from private.eva_clinic_received_pa_entitlement_ids(t.empresa_id,t.product_id,t.client_id))
  or exists(select 1 from private.eva_clinic_emergency_sessions where empresa_id=t.empresa_id and product_id=t.product_id and beneficiary_client_id=t.client_id and access_kind='TRIAL')
 then raise exception 'patient_clinic_trial_unavailable' using errcode='42501'; end if;
 if t.status='READY' then
  if exists(select 1 from public.eva_clinic_provider_bindings where empresa_id=t.empresa_id and product_id=t.product_id and client_id=t.client_id and provider_key='MOBIMEDICAL')
  then raise exception 'trial_binding_conflict' using errcode='23505'; end if;
  -- This executed command records acquisition of the single external attempt,
  -- not provider success. Only a separate VERIFIED receipt proves the latter.
  payload:=jsonb_build_object('trialId',t.id,'clientId',t.client_id,'providerPlanId',207,'status','CLAIMED',
   'consentCommandId',t.consent_command_id,'cpfSha256',t.cpf_sha256,'providerConfigSha256',t.provider_config_sha256,'externalEffects',true);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
   required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
  values(dispatch,t.empresa_id,t.product_id,'patient.clinic.trial.207.provision','clinic.trial',t.id,'trial-provision:'||t.id,
   payload,'EXECUTED','patient.plan.self','HIGH',true,'CLINIC_OPERATION',t.actor_user_id,payload);
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(t.empresa_id,t.product_id,'clinic.trial',t.id,'patient.clinic.trial.207.provision','CLINIC_OPERATION',payload,dispatch,t.actor_user_id);
  update private.eva_clinic_trial_provisionings set status='CLAIMED',dispatch_command_id=dispatch,updated_at=now() where id=t.id returning * into t;
 end if;
 select * into ip from public.eva_identity_profiles where user_id=t.actor_user_id;
 select * into cfg from public.eva_clinic_product_config where empresa_id=t.empresa_id and product_id=t.product_id and provider_key='MOBIMEDICAL';
 return private.eva_clinic_trial_summary(t)||jsonb_build_object('cpf',ip.cpf_digits,'name',ip.display_name,'email',ip.email,'phone',ip.phone,
  'providerBaseUrl',cfg.base_url,'defaultAgentId',cfg.default_agent_id);
end; $$;
revoke all on function public.eva_clinic_trial_provisioning_claim(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.eva_clinic_trial_provisioning_claim(uuid,uuid,boolean) to service_role;

create function public.eva_clinic_trial_provisioning_complete(p_trial_id uuid,p_actor_user_id uuid,p_status text,p_provider_patient_id text,p_degustacao_tag_id text,p_receipt_hash text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.eva_clinic_trial_provisionings; b public.eva_clinic_provider_bindings; cmd uuid:=gen_random_uuid(); payload jsonb;
begin
 if auth.role() is distinct from 'service_role' or p_actor_user_id is null or coalesce(p_status,'') not in ('VERIFIED','UNKNOWN')
 then raise exception 'trial_complete_denied' using errcode='42501'; end if;
 select * into t from private.eva_clinic_trial_provisionings where id=p_trial_id and actor_user_id=p_actor_user_id;
 if not found then raise exception 'trial_scope_denied' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(t.empresa_id::text||':'||t.product_id::text||':'||t.client_id::text,0));
 select * into t from private.eva_clinic_trial_provisionings where id=p_trial_id and actor_user_id=p_actor_user_id for update;
 if not found or not private.eva_clinic_trial_receipt_context_ok(t) then raise exception 'trial_scope_denied' using errcode='42501'; end if;
 if p_status='VERIFIED' and (coalesce(p_provider_patient_id,'') !~ '^[1-9][0-9]{0,14}$'
  or coalesce(p_degustacao_tag_id,'') !~ '^[1-9][0-9]{0,14}$' or coalesce(p_receipt_hash,'') !~ '^[0-9a-f]{64}$')
 then raise exception 'trial_complete_invalid' using errcode='22023'; end if;
 if t.status='VERIFIED' then
  if p_status is distinct from 'VERIFIED' or p_provider_patient_id is distinct from t.provider_patient_id
   or p_degustacao_tag_id is distinct from t.degustacao_tag_id or p_receipt_hash is distinct from t.receipt_hash
  then raise exception 'trial_receipt_conflict' using errcode='23505'; end if;
  return private.eva_clinic_trial_summary(t)||jsonb_build_object('replayed',true);
 end if;
 if t.status not in ('CLAIMED','UNKNOWN') then raise exception 'trial_complete_invalid' using errcode='22023'; end if;
 if t.status='UNKNOWN' and p_status='UNKNOWN' then return private.eva_clinic_trial_summary(t)||jsonb_build_object('replayed',true); end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(t.empresa_id::text||':'||t.product_id::text||':'||t.client_id::text,0));
 if p_status='VERIFIED' then
  if exists(select 1 from private.eva_clinic_received_pa_entitlement_ids(t.empresa_id,t.product_id,t.client_id))
  then raise exception 'trial_binding_conflict' using errcode='23505'; end if;
  -- A pre-existing binding belongs to its original workflow, including paid
  -- plans. Never overwrite its reference hash, status, or plan metadata.
  insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
   values(t.empresa_id,t.product_id,t.client_id,'MOBIMEDICAL',t.cpf_sha256,'ACTIVE',now(),
    jsonb_build_object('identityHashScheme','sha256-cpf-digits-v1','trialId',t.id,'providerPlanId',207,
     'providerPatientId',p_provider_patient_id,'receiptHash',p_receipt_hash,'degustacaoTagId',p_degustacao_tag_id))
   on conflict(empresa_id,product_id,client_id,provider_key) do nothing returning * into b;
  if b.id is null then raise exception 'trial_binding_conflict' using errcode='23505'; end if;
 end if;
 payload:=jsonb_build_object('trialId',t.id,'clientId',t.client_id,'providerPlanId',207,'status',p_status,'dispatchCommandId',t.dispatch_command_id,
  'receiptHash',case when p_status='VERIFIED' then p_receipt_hash end,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
 values(cmd,t.empresa_id,t.product_id,'patient.clinic.trial.207.receipt','clinic.trial',t.id,'trial-receipt:'||t.id||':'||p_status,
  payload,'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',t.actor_user_id,payload);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(t.empresa_id,t.product_id,'clinic.trial',t.id,'patient.clinic.trial.207.receipt','CLINIC_OPERATION',payload,cmd,t.actor_user_id);
 update private.eva_clinic_trial_provisionings set status=p_status,provider_command_id=cmd,
  provider_patient_id=case when p_status='VERIFIED' then p_provider_patient_id end,
  degustacao_tag_id=case when p_status='VERIFIED' then p_degustacao_tag_id end,
  receipt_hash=case when p_status='VERIFIED' then p_receipt_hash end,
  safe_error=case when p_status='UNKNOWN' then 'provider_reconciliation_required' end,updated_at=now() where id=t.id returning * into t;
 return private.eva_clinic_trial_summary(t);
end; $$;
revoke all on function public.eva_clinic_trial_provisioning_complete(uuid,uuid,text,text,text,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_trial_provisioning_complete(uuid,uuid,text,text,text,text) to service_role;

-- Remove the old entry point from the exposed schema and revoke its original
-- service grant; only the guarded wrapper may call it as function owner.
alter function public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid) set schema private;
alter function private.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid) rename to eva_clinic_emergency_session_claim_paid_legacy;
revoke all on function private.eva_clinic_emergency_session_claim_paid_legacy(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function public.eva_clinic_emergency_session_claim(p_actor_user_id uuid,p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_idempotency_key uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.eva_clinic_trial_provisionings;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_idempotency_key is null or not coalesce(private.eva_clinic_emergency_actor_allowed(p_empresa_id,p_product_id,p_beneficiary_client_id,p_actor_user_id),false)
 then raise exception 'Clinical access denied' using errcode='42501'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_empresa_id::text||':'||p_product_id::text||':'||p_beneficiary_client_id::text,0));
 if not exists(select 1 from private.eva_clinic_received_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id))
  and not exists(select 1 from private.eva_clinic_emergency_sessions where empresa_id=p_empresa_id and product_id=p_product_id
   and beneficiary_client_id=p_beneficiary_client_id and status in ('COMMIT_PENDING','ACTIVE','UNKNOWN')) then
  select * into t from private.eva_clinic_trial_provisionings where empresa_id=p_empresa_id and product_id=p_product_id
   and client_id=p_beneficiary_client_id and actor_user_id=p_actor_user_id and status='VERIFIED' for share;
  if not found or not private.eva_clinic_trial_receipt_context_ok(t)
   or not exists(select 1 from public.eva_clinic_provider_bindings b where b.empresa_id=t.empresa_id and b.product_id=t.product_id
    and b.client_id=t.client_id and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE' and b.provider_client_ref_hash=t.cpf_sha256
    and b.metadata->>'trialId'=t.id::text and b.metadata->>'receiptHash'=t.receipt_hash
    and b.metadata->>'providerPlanId'='207' and b.metadata->>'identityHashScheme'='sha256-cpf-digits-v1')
  then return jsonb_build_object('outcome','DENIED','reason','clinic_trial_provider_verification_required'); end if;
 end if;
 return private.eva_clinic_emergency_session_claim_paid_legacy(p_actor_user_id,p_empresa_id,p_product_id,p_beneficiary_client_id,p_idempotency_key);
end; $$;
revoke all on function public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid) to service_role;

-- Publish the additive RPC signatures to the existing Data API schema cache.
notify pgrst, 'reload schema';
commit;
