-- Native patient access: this never creates an Auth user, CRM lead, magic link
-- or provider account from browser input.  Supabase Auth and the canonical
-- finance customer/contract remain the identity and commercial authorities.
begin;

create table private.eva_clinic_native_patient_onboardings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  consent_version text not null check (length(consent_version) between 1 and 120),
  consented_at timestamptz not null,
  cpf_sha256 text not null check (cpf_sha256 ~ '^[0-9a-f]{64}$'),
  status text not null default 'READY_TO_PROVISION' check (status in ('READY_TO_PROVISION','CLAIMED','VERIFIED','UNKNOWN')),
  provider_receipt_ref text,
  provider_receipt_sha256 text,
  provider_client_ref_hash text,
  provider_command_id uuid references public.eva_commands(id) on delete restrict,
  safe_error text,
  idempotency_key text not null check (length(idempotency_key) between 1 and 255),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, actor_user_id, idempotency_key),
  unique (empresa_id, product_id, actor_user_id, client_id)
);
alter table private.eva_clinic_native_patient_onboardings enable row level security;
revoke all on private.eva_clinic_native_patient_onboardings from public, anon, authenticated, service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values ('clinic.patient.onboarding.native','CLINIC','PATIENT_ONBOARDING','CUSTOM','self','HIGH',false,false)
on conflict(command_type) do update set active=true;
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values ('clinic.patient.onboarding.provider-verified','CLINIC','PATIENT_ONBOARDING','CUSTOM','self','HIGH',false,true)
on conflict(command_type) do update set active=true;

create or replace function private.eva_clinic_valid_cpf(p_cpf text)
returns boolean language plpgsql immutable set search_path=pg_catalog as $$
declare v_sum integer:=0; v_check integer; v_i integer;
begin
 if p_cpf is null or p_cpf !~ '^[0-9]{11}$' then return false; end if;
 if p_cpf ~ '^([0-9])\1{10}$' then return false; end if;
 for v_i in 1..9 loop v_sum:=v_sum+(ascii(substr(p_cpf,v_i,1))-48)*(11-v_i); end loop;
 v_check:=11-(v_sum%11); if v_check>=10 then v_check:=0; end if;
 if v_check<>(ascii(substr(p_cpf,10,1))-48) then return false; end if;
 v_sum:=0; for v_i in 1..10 loop v_sum:=v_sum+(ascii(substr(p_cpf,v_i,1))-48)*(12-v_i); end loop;
 v_check:=11-(v_sum%11); if v_check>=10 then v_check:=0; end if;
 return v_check=(ascii(substr(p_cpf,11,1))-48);
end; $$;

-- A narrow self-service context: no customer identity, document, provider URL,
-- entitlement or membership is disclosed.  A verified Auth email is the only
-- selector; no CPF is accepted and no tenant can be enumerated.
create or replace function public.eva_clinic_native_patient_onboarding_context()
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,public,private,auth
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_email text;
begin
 if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false) then
   raise exception 'Native patient authentication denied' using errcode='42501';
 end if;
 select lower(btrim(email)) into v_email from auth.users where id=auth.uid() and email_confirmed_at is not null;
 if v_email is null then raise exception 'Verified email required' using errcode='42501'; end if;
 return jsonb_build_object('contexts',coalesce((
   select jsonb_agg(jsonb_build_object('empresaId',c.empresa_id,'productId',(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid,
     'contractId',c.id,'onboardingId',n.id,'consentVersion',nullif(cfg.metadata->>'nativePatientConsentVersion',''),
     'consentDocumentUrl',case when cfg.metadata->>'nativePatientConsentDocumentUrl'
       ~ '^https://[^/@?#]+(/[^?#]*)?$' then cfg.metadata->>'nativePatientConsentDocumentUrl' else null end,
     'status',coalesce(n.status,'NOT_REGISTERED')) order by c.created_at desc)
   from public.eva_finance_contracts c
   join public.eva_finance_customers f on f.id=c.customer_id and f.empresa_id=c.empresa_id and lower(btrim(f.email))=v_email
   join public.eva_products p on p.id=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid and p.code='MOBIMEDICAL' and p.status='active'
   left join public.eva_clinic_product_config cfg on cfg.empresa_id=c.empresa_id and cfg.product_id=p.id and cfg.provider_key='MOBIMEDICAL'
   left join private.eva_clinic_native_patient_onboardings n on n.empresa_id=c.empresa_id and n.product_id=p.id and n.actor_user_id=v_actor and n.contract_id=c.id
   where c.source_lead_id=f.source_lead_id and c.commercial_snapshot ? 'preparationCommandId'
 ),'[]'::jsonb),'externalEffects',false);
end;
$$;

create or replace function public.eva_clinic_native_patient_onboarding_register(
 p_actor_user_id uuid,p_empresa_id uuid,p_product_id uuid,p_contract_id uuid,p_consent_version text,
 p_consented_at timestamptz,p_cpf_digits text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,auth
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(p_actor_user_id); v_email text; v_customer public.eva_finance_customers;
 v_contract public.eva_finance_contracts; v_client uuid; v_config public.eva_clinic_product_config; v_identity public.eva_identity_profiles;
 v_link public.eva_client_auth_links; v_row private.eva_clinic_native_patient_onboardings; v_hash text; v_command uuid:=gen_random_uuid(); v_link_found boolean:=false; v_identity_found boolean:=false;
begin
 if auth.role() is distinct from 'service_role' or v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false) then
   raise exception 'Native patient authentication denied' using errcode='42501'; end if;
 if p_consent_version is null or length(btrim(p_consent_version)) not between 1 and 120 or p_consented_at is null
   or p_consented_at>now()+interval '5 minutes' or p_consented_at<now()-interval '24 hours'
   or p_idempotency_key is null or length(btrim(p_idempotency_key)) not between 1 and 255
   or not private.eva_clinic_valid_cpf(p_cpf_digits) then
   raise exception 'Native patient onboarding input invalid' using errcode='22023'; end if;
 select lower(btrim(email)) into v_email from auth.users where id=p_actor_user_id and email_confirmed_at is not null;
 if v_email is null then raise exception 'Verified email required' using errcode='42501'; end if;
 select c.* into v_contract from public.eva_finance_contracts c join public.eva_finance_customers f on f.id=c.customer_id and f.empresa_id=c.empresa_id
 where c.id=p_contract_id and c.empresa_id=p_empresa_id and c.source_lead_id=f.source_lead_id and lower(btrim(f.email))=v_email
   and c.commercial_snapshot ? 'preparationCommandId'
   and (c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid=p_product_id
   and exists(select 1 from public.eva_products p where p.id=p_product_id and p.code='MOBIMEDICAL' and p.status='active')
 for update;
 if not found then raise exception 'Native patient commercial identity denied' using errcode='42501'; end if;
 select * into v_customer from public.eva_finance_customers where id=v_contract.customer_id and empresa_id=p_empresa_id for share;
 if v_customer.person_kind<>'person' or v_customer.document is distinct from p_cpf_digits then raise exception 'Native patient identity mismatch' using errcode='42501'; end if;
 v_client:=v_contract.source_lead_id;
 select * into v_config from public.eva_clinic_product_config where empresa_id=p_empresa_id and product_id=p_product_id and provider_key='MOBIMEDICAL' for share;
 if not found or nullif(v_config.metadata->>'nativePatientConsentVersion','') is distinct from btrim(p_consent_version)
   or coalesce(v_config.metadata->>'nativePatientConsentDocumentUrl','') !~ '^https://[^/@?#]+(/[^?#]*)?$' then
   raise exception 'Native patient consent version unavailable' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(hashtextextended('clinic.native.onboarding:'||p_empresa_id::text||':'||v_actor::text,0));
 select * into v_row from private.eva_clinic_native_patient_onboardings where empresa_id=p_empresa_id and actor_user_id=v_actor and idempotency_key=btrim(p_idempotency_key) for update;
 if found then
   if v_row.product_id is distinct from p_product_id or v_row.contract_id is distinct from p_contract_id or v_row.consent_version is distinct from btrim(p_consent_version) or v_row.consented_at is distinct from p_consented_at or v_row.cpf_sha256 is distinct from encode(sha256(convert_to(p_cpf_digits,'UTF8')),'hex') then raise exception 'Native patient idempotency conflict' using errcode='23505'; end if;
   return jsonb_build_object('onboardingId',v_row.id,'status',v_row.status,'authLinked',true,'identityRecorded',true,'providerVerified',v_row.status='VERIFIED','replayed',true,'externalEffects',false);
 end if;
 select * into v_link from public.eva_client_auth_links where empresa_id=p_empresa_id and (client_id=v_client or user_id=v_actor) for update;
 v_link_found:=found;
 if v_link_found and (v_link.client_id is distinct from v_client or v_link.user_id is distinct from v_actor) then raise exception 'Native patient auth link reassignment denied' using errcode='42501'; end if;
 select * into v_identity from public.eva_identity_profiles where user_id=v_actor for update;
 v_identity_found:=found;
 if v_link_found and v_link.status is distinct from 'ACTIVE' then raise exception 'Native patient auth link reactivation denied' using errcode='42501'; end if;
 if v_identity_found and (v_identity.status is distinct from 'active' or v_identity.cpf_digits is not null and v_identity.cpf_digits is distinct from p_cpf_digits) then raise exception 'Native patient identity reactivation denied' using errcode='42501'; end if;
 if not v_identity_found then insert into public.eva_identity_profiles(user_id,email,cpf_digits,status,identity_source) values(v_actor,v_email,p_cpf_digits,'active','native_clinic_onboarding');
 else update public.eva_identity_profiles set cpf_digits=coalesce(cpf_digits,p_cpf_digits),email=v_email where user_id=v_actor; end if;
 if not v_link_found then insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by) values(p_empresa_id,v_client,v_actor,'ACTIVE',v_actor); end if;
 v_hash:=encode(sha256(convert_to(p_cpf_digits,'UTF8')),'hex');
 insert into private.eva_clinic_native_patient_onboardings(empresa_id,product_id,actor_user_id,client_id,contract_id,consent_version,consented_at,cpf_sha256,idempotency_key)
 values(p_empresa_id,p_product_id,v_actor,v_client,v_contract.id,btrim(p_consent_version),p_consented_at,v_hash,btrim(p_idempotency_key)) returning * into v_row;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at)
 values(v_command,p_empresa_id,p_product_id,'clinic.patient.onboarding.native','clinic.patient_onboarding',v_row.id,btrim(p_idempotency_key),jsonb_build_object('consentVersion',v_row.consent_version,'consentAt',v_row.consented_at,'clientId',v_client,'consentDocumentUrl',v_config.metadata->>'nativePatientConsentDocumentUrl'),'EXECUTED','self','HIGH',false,false,'CLINIC_OPERATION',jsonb_build_object('onboardingId',v_row.id,'status',v_row.status,'externalEffects',false),v_actor,v_actor,now());
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(p_empresa_id,p_product_id,'clinic.patient_onboarding',v_row.id,'clinic.patient.onboarding.registered','CLINIC_OPERATION',jsonb_build_object('consentVersion',v_row.consent_version,'authLinked',true,'identityRecorded',true,'externalEffects',false),v_command,v_actor);
 return jsonb_build_object('onboardingId',v_row.id,'status',v_row.status,'authLinked',true,'identityRecorded',true,'providerVerified',false,'externalEffects',false);
end;
$$;

create or replace function public.eva_clinic_native_patient_onboarding_claim(p_onboarding_id uuid,p_actor_user_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(p_actor_user_id); v_row private.eva_clinic_native_patient_onboardings; v_cfg public.eva_clinic_product_config;
begin
 if auth.role() is distinct from 'service_role' or v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false) then raise exception 'Native patient service denied' using errcode='42501'; end if;
 select * into v_row from private.eva_clinic_native_patient_onboardings where id=p_onboarding_id and actor_user_id=v_actor for update;
 if not found then raise exception 'Native patient onboarding denied' using errcode='42501'; end if;
 if v_row.status='VERIFIED' then return jsonb_build_object('outcome','REPLAYED','onboardingId',v_row.id,'externalEffects',false); end if;
 if v_row.status='UNKNOWN' then return jsonb_build_object('outcome','UNKNOWN','onboardingId',v_row.id,'blindRetryAllowed',false,'externalEffects',false); end if;
 if v_row.status='CLAIMED' then return jsonb_build_object('outcome','IN_PROGRESS','onboardingId',v_row.id,'blindRetryAllowed',false,'externalEffects',false); end if;
 if not exists(select 1 from public.eva_client_auth_links where empresa_id=v_row.empresa_id and client_id=v_row.client_id and user_id=v_actor and status='ACTIVE') then
   raise exception 'Native patient auth link unavailable' using errcode='42501';
 end if;
 if not exists(select 1 from public.eva_identity_profiles where user_id=v_actor and status='active')
   or not exists(select 1 from public.eva_products where id=v_row.product_id and code='MOBIMEDICAL' and status='active') then
   raise exception 'Native patient identity or product unavailable' using errcode='42501';
 end if;
 select * into v_cfg from public.eva_clinic_product_config where empresa_id=v_row.empresa_id and product_id=v_row.product_id and provider_key='MOBIMEDICAL' for share;
 if not found or not v_cfg.enabled or v_cfg.effect_mode<>'ACTIVE' or v_cfg.default_agent_id is null or v_cfg.base_url is null
   or not exists(select 1 from public.agents a where a.id=v_cfg.default_agent_id and a.empresa_id=v_row.empresa_id and a.status='active') then return jsonb_build_object('outcome','NOT_READY','onboardingId',v_row.id,'externalEffects',false); end if;
 if not exists(select 1 from public.eva_clinic_entitlements e
   join public.eva_finance_installments i on i.contract_id=v_row.contract_id
   join public.eva_finance_payments pay on pay.installment_id=i.id and pay.status='confirmed' and pay.provider='asaas' and pay.empresa_id=v_row.empresa_id
   join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id=e.id and receipt.payment_id=pay.id
   join private.eva_finance_asaas_event_inbox inbox on inbox.id=receipt.inbox_id and inbox.empresa_id=v_row.empresa_id
     and inbox.status='PROCESSED' and inbox.normalized_event->>'eventType'='PAYMENT_RECEIVED'
     and inbox.normalized_event->>'category'='RECEIVED' and inbox.normalized_event->>'paymentId'=pay.provider_payment_id
     and pay.raw_event_id=inbox.event_id
   where e.empresa_id=v_row.empresa_id and e.product_id=v_row.product_id and e.client_id=v_row.client_id
     and e.entitlement_type='PA' and e.status='ACTIVE' and e.valid_from<=now()
     and (e.valid_until is null or e.valid_until>=now())) then
   return jsonb_build_object('outcome','NOT_READY','reason','PAID_ENTITLEMENT_REQUIRED','onboardingId',v_row.id,'externalEffects',false);
 end if;
 update private.eva_clinic_native_patient_onboardings set status='CLAIMED',updated_at=now() where id=v_row.id;
 return jsonb_build_object('outcome','CLAIMED','onboardingId',v_row.id,'empresaId',v_row.empresa_id,'productId',v_row.product_id,'clientId',v_row.client_id,'defaultAgentId',v_cfg.default_agent_id,'externalEffects',false);
end;
$$;

create or replace function public.eva_clinic_native_patient_onboarding_complete(p_onboarding_id uuid,p_status text,p_provider_receipt_ref text,p_receipt_sha256 text,p_provider_client_ref_hash text,p_safe_error text default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
declare v_row private.eva_clinic_native_patient_onboardings; v_binding public.eva_clinic_provider_bindings; v_command uuid:=gen_random_uuid();
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Native patient service denied' using errcode='42501'; end if;
 select * into v_row from private.eva_clinic_native_patient_onboardings where id=p_onboarding_id for update;
 if not found or v_row.status not in ('CLAIMED','VERIFIED','UNKNOWN') then raise exception 'Native patient completion denied' using errcode='42501'; end if;
 if v_row.status='VERIFIED' then
   if p_status is distinct from 'VERIFIED' or p_provider_receipt_ref is distinct from v_row.provider_receipt_ref
      or p_receipt_sha256 is distinct from v_row.provider_receipt_sha256 or p_provider_client_ref_hash is distinct from v_row.provider_client_ref_hash then
     raise exception 'Verified provider receipt conflict' using errcode='23505';
   end if;
   return jsonb_build_object('onboardingId',v_row.id,'status','VERIFIED','replayed',true,'externalEffects',true);
 end if;
 -- UNKNOWN may be reconciled by an authenticated provider GET receipt; it
 -- never permits a new provisioning POST and remains idempotent otherwise.
 if not coalesce(private.eva_profile_is_active(v_row.actor_user_id),false)
   or not exists(select 1 from public.eva_products where id=v_row.product_id and code='MOBIMEDICAL' and status='active')
   or not exists(select 1 from public.eva_client_auth_links where empresa_id=v_row.empresa_id and client_id=v_row.client_id and user_id=v_row.actor_user_id and status='ACTIVE')
   or not exists(select 1 from public.eva_identity_profiles where user_id=v_row.actor_user_id and status='active') then
   update private.eva_clinic_native_patient_onboardings set status='UNKNOWN',safe_error='identity_or_auth_link_revoked',updated_at=now() where id=v_row.id;
   return jsonb_build_object('onboardingId',v_row.id,'status','UNKNOWN','blindRetryAllowed',false,'externalEffects',false);
 end if;
 if p_status is not distinct from 'UNKNOWN' then update private.eva_clinic_native_patient_onboardings set status='UNKNOWN',safe_error=left(coalesce(nullif(btrim(p_safe_error),''),'provider_outcome_unknown'),180),updated_at=now() where id=v_row.id; return jsonb_build_object('onboardingId',v_row.id,'status','UNKNOWN','blindRetryAllowed',false,'externalEffects',false); end if;
 if not exists(select 1 from public.eva_clinic_entitlements e
   join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id
   join public.eva_finance_payments pay on pay.id=r.payment_id and pay.empresa_id=v_row.empresa_id and pay.status='confirmed' and pay.provider='asaas'
   join private.eva_finance_asaas_event_inbox inbox on inbox.id=r.inbox_id and inbox.empresa_id=v_row.empresa_id
     and inbox.status='PROCESSED' and inbox.normalized_event->>'eventType'='PAYMENT_RECEIVED'
     and inbox.normalized_event->>'category'='RECEIVED' and inbox.normalized_event->>'paymentId'=pay.provider_payment_id
     and pay.raw_event_id=inbox.event_id
   join public.eva_finance_installments i on i.id=pay.installment_id and i.contract_id=v_row.contract_id
   where e.empresa_id=v_row.empresa_id and e.product_id=v_row.product_id and e.client_id=v_row.client_id
     and e.entitlement_type='PA' and e.status='ACTIVE' and e.valid_from<=now() and e.valid_until>=now()
     and (e.remaining_uses is null or e.remaining_uses>0)) then
   update private.eva_clinic_native_patient_onboardings set status='UNKNOWN',safe_error='paid_benefit_unavailable',updated_at=now() where id=v_row.id;
   return jsonb_build_object('onboardingId',v_row.id,'status','UNKNOWN','blindRetryAllowed',false,'externalEffects',false);
 end if;
 if p_status is distinct from 'VERIFIED' or nullif(btrim(p_provider_receipt_ref),'') is null or length(p_provider_receipt_ref)>180 or p_receipt_sha256 is null or p_receipt_sha256 !~ '^[0-9a-f]{64}$' or p_provider_client_ref_hash is distinct from v_row.cpf_sha256 then raise exception 'Verified provider receipt required' using errcode='22023'; end if;
 select * into v_binding from public.eva_clinic_provider_bindings where empresa_id=v_row.empresa_id and product_id=v_row.product_id and client_id=v_row.client_id and provider_key='MOBIMEDICAL' for update;
 if found and (v_binding.status is distinct from 'ACTIVE' or v_binding.provider_client_ref_hash is distinct from v_row.cpf_sha256) then
   raise exception 'Provider binding reactivation or reassignment denied' using errcode='42501';
 end if;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at)
 values(v_command,v_row.empresa_id,v_row.product_id,'clinic.patient.onboarding.provider-verified','clinic.patient_onboarding',v_row.id,'provider-verified:'||v_row.id::text,jsonb_build_object('receiptSha256',p_receipt_sha256),'EXECUTED','self','HIGH',true,false,'SYSTEM_RECONCILIATION',jsonb_build_object('onboardingId',v_row.id,'status','VERIFIED','externalEffects',true),v_row.actor_user_id,v_row.actor_user_id,now());
 insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
 values(v_row.empresa_id,v_row.product_id,v_row.client_id,'MOBIMEDICAL',v_row.cpf_sha256,'ACTIVE',now(),jsonb_build_object('identityHashScheme','sha256-cpf-digits-v1','onboardingId',v_row.id,'receiptSha256',p_receipt_sha256))
 on conflict(empresa_id,product_id,client_id,provider_key) do update set last_verified_at=excluded.last_verified_at,metadata=public.eva_clinic_provider_bindings.metadata||excluded.metadata,updated_at=now() returning * into v_binding;
 update private.eva_clinic_native_patient_onboardings set status='VERIFIED',provider_receipt_ref=btrim(p_provider_receipt_ref),provider_receipt_sha256=p_receipt_sha256,provider_client_ref_hash=p_provider_client_ref_hash,provider_command_id=v_command,safe_error=null,updated_at=now() where id=v_row.id;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(v_row.empresa_id,v_row.product_id,'clinic.patient_onboarding',v_row.id,'clinic.patient.onboarding.provider_verified','SYSTEM_RECONCILIATION',jsonb_build_object('providerKey','MOBIMEDICAL','receiptSha256',p_receipt_sha256,'externalEffects',true),v_command,v_row.actor_user_id);
 return jsonb_build_object('onboardingId',v_row.id,'status','VERIFIED','providerVerified',true,'externalEffects',true);
end;
$$;

-- Delivers the minimum provider enrollment document only to the server-side
-- adapter after a claim. It is intentionally not callable by browser roles.
create or replace function public.eva_clinic_native_patient_onboarding_document(p_onboarding_id uuid,p_actor_user_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(p_actor_user_id); v_row private.eva_clinic_native_patient_onboardings; v_customer public.eva_finance_customers; v_identity public.eva_identity_profiles;
begin
 if auth.role() is distinct from 'service_role' or v_actor is null then raise exception 'Native patient service denied' using errcode='42501'; end if;
 select * into v_row from private.eva_clinic_native_patient_onboardings where id=p_onboarding_id and actor_user_id=v_actor and status in ('READY_TO_PROVISION','CLAIMED','UNKNOWN');
 if not found then raise exception 'Native patient document denied' using errcode='42501'; end if;
 select * into v_customer from public.eva_finance_customers where id=(select customer_id from public.eva_finance_contracts where id=v_row.contract_id) and empresa_id=v_row.empresa_id;
 select * into v_identity from public.eva_identity_profiles where user_id=v_actor and status='active';
 if not found or v_customer.id is null or v_identity.cpf_digits is distinct from v_customer.document then raise exception 'Native patient identity unavailable' using errcode='42501'; end if;
 return jsonb_build_object('cpf',v_identity.cpf_digits,'name',v_customer.legal_name,'email',v_customer.email,'phone',v_customer.phone);
end;
$$;

-- GET-only reconciliation context.  It never transitions state or authorizes a
-- second provider POST; the adapter may use it solely to match an existing
-- provider record by exact CPF outside the browser boundary.
create or replace function public.eva_clinic_native_patient_onboarding_reconcile_context(p_onboarding_id uuid,p_actor_user_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(p_actor_user_id); v_row private.eva_clinic_native_patient_onboardings; v_cfg public.eva_clinic_product_config;
begin
 if auth.role() is distinct from 'service_role' or v_actor is null or not private.eva_profile_is_active(v_actor) then raise exception 'Native patient service denied' using errcode='42501'; end if;
 select * into v_row from private.eva_clinic_native_patient_onboardings where id=p_onboarding_id and actor_user_id=v_actor and status in ('READY_TO_PROVISION','UNKNOWN','CLAIMED') for share;
 if not found or not exists(select 1 from public.eva_client_auth_links where empresa_id=v_row.empresa_id and client_id=v_row.client_id and user_id=v_actor and status='ACTIVE') or not exists(select 1 from public.eva_identity_profiles where user_id=v_actor and status='active') or not exists(select 1 from public.eva_products where id=v_row.product_id and code='MOBIMEDICAL' and status='active') then raise exception 'Native patient reconciliation denied' using errcode='42501'; end if;
 select * into v_cfg from public.eva_clinic_product_config where empresa_id=v_row.empresa_id and product_id=v_row.product_id and provider_key='MOBIMEDICAL' and enabled and effect_mode='ACTIVE' for share;
 if not found or v_cfg.default_agent_id is null or v_cfg.base_url is null
   or not exists(select 1 from public.agents a where a.id=v_cfg.default_agent_id and a.empresa_id=v_row.empresa_id and a.status='active')
   or not exists(select 1 from public.eva_clinic_entitlements e
     join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id
     join public.eva_finance_payments pay on pay.id=r.payment_id and pay.empresa_id=v_row.empresa_id and pay.status='confirmed' and pay.provider='asaas'
     join private.eva_finance_asaas_event_inbox inbox on inbox.id=r.inbox_id and inbox.empresa_id=v_row.empresa_id
       and inbox.status='PROCESSED' and inbox.normalized_event->>'eventType'='PAYMENT_RECEIVED'
       and inbox.normalized_event->>'category'='RECEIVED' and inbox.normalized_event->>'paymentId'=pay.provider_payment_id
       and pay.raw_event_id=inbox.event_id
     join public.eva_finance_installments i on i.id=pay.installment_id and i.contract_id=v_row.contract_id
     where e.empresa_id=v_row.empresa_id and e.product_id=v_row.product_id and e.client_id=v_row.client_id and e.entitlement_type='PA'
       and e.status='ACTIVE' and e.valid_from<=now() and e.valid_until>=now() and (e.remaining_uses is null or e.remaining_uses>0))
   then return jsonb_build_object('outcome','NOT_READY','externalEffects',false); end if;
 return jsonb_build_object('outcome','GET_RECONCILE_ONLY','status',v_row.status,'onboardingId',v_row.id,'empresaId',v_row.empresa_id,'productId',v_row.product_id,'clientId',v_row.client_id,'defaultAgentId',v_cfg.default_agent_id,'externalEffects',false);
end; $$;

-- Patient access is narrower than company membership: an active canonical
-- Auth↔CLIENT link may read only that patient's MobiMedical readiness.  This
-- does not grant operations, CRM, team, or another beneficiary scope.
create or replace function public.eva_clinic_patient_readiness(p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path=pg_catalog,public,private
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_client uuid; v_link boolean:=false; v_identity boolean:=false; v_verified boolean:=false; v_config boolean:=false; v_trial boolean:=false; v_paid boolean:=false; v_session text; v_status text; v_member boolean:=false;
begin
 if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false) then raise exception 'Clinical access denied' using errcode='42501'; end if;
 if not exists(select 1 from public.crm_empresas where id=p_empresa_id and active) then raise exception 'Clinical access denied' using errcode='42501'; end if;
 if not exists(select 1 from public.eva_products where id=p_product_id and code='MOBIMEDICAL' and status='active') then raise exception 'Clinical access denied' using errcode='42501'; end if;
 v_client:=private.eva_current_client_id(p_empresa_id,v_actor); v_member:=coalesce(private.eva_can_access_single_eva_context(p_empresa_id,v_actor),false);
 if not v_member and v_client is null then raise exception 'Clinical access denied' using errcode='42501'; end if;
 v_client:=coalesce(p_beneficiary_client_id,v_client);
 if not v_member and (v_client is null or v_client is distinct from private.eva_current_client_id(p_empresa_id,v_actor)) then raise exception 'Clinical access denied' using errcode='42501'; end if;
 if v_member and v_client is not null and not coalesce(private.eva_clinic_emergency_actor_allowed(p_empresa_id,p_product_id,v_client,v_actor),false) then raise exception 'Clinical access denied' using errcode='42501'; end if;
 select exists(select 1 from public.eva_client_auth_links where empresa_id=p_empresa_id and client_id=v_client and user_id=v_actor and status='ACTIVE') into v_link;
 select exists(select 1 from public.eva_identity_profiles i where i.user_id=v_actor and i.status='active' and private.eva_clinic_valid_cpf(i.cpf_digits)) into v_identity;
 v_verified:=private.eva_clinic_document_for_scope(p_empresa_id,p_product_id,v_client) is not null;
 select not exists(select 1 from private.eva_clinic_emergency_sessions where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=v_client and access_kind='TRIAL') into v_trial;
 select status into v_session from private.eva_clinic_emergency_sessions where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=v_client and status in ('COMMIT_PENDING','ACTIVE','UNKNOWN') order by created_at desc limit 1;
 select exists(select 1 from public.eva_clinic_entitlements e join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id where e.empresa_id=p_empresa_id and e.product_id=p_product_id and e.client_id=v_client and e.entitlement_type='PA' and e.status='ACTIVE' and e.valid_from<=now() and (e.valid_until is null or e.valid_until>=now()) and (e.remaining_uses is null or e.remaining_uses>0)) into v_paid;
 select exists(select 1 from public.eva_clinic_product_config c join public.agents a on a.id=c.default_agent_id and a.empresa_id=c.empresa_id where c.empresa_id=p_empresa_id and c.product_id=p_product_id and c.provider_key='MOBIMEDICAL' and c.enabled and c.effect_mode='ACTIVE' and c.base_url is not null) into v_config;
 v_status:=case when not v_link then 'AUTH_LINK_REQUIRED' when not v_identity then 'IDENTITY_REQUIRED' when not v_verified then 'PROVIDER_VERIFICATION_REQUIRED' when not v_config then 'PROVIDER_NOT_READY' when v_session in ('COMMIT_PENDING','UNKNOWN') then 'RECONCILIATION_PENDING' when not v_trial and not v_paid and v_session is distinct from 'ACTIVE' then 'PAYMENT_REQUIRED' else 'READY_TO_REQUEST' end;
 return jsonb_build_object('status',v_status,'beneficiaryClientId',v_client,'authLinked',v_link,'identityPresent',v_identity,'providerVerified',v_verified,'providerConfigured',v_config,'trialAvailable',v_trial,'paidBenefitRecorded',v_paid,'sessionStatus',v_session,'canRequest',v_status='READY_TO_REQUEST','eligibilityConfirmed',false,'externalEffects',false,'generatedAt',now());
end;
$$;

revoke all on function public.eva_clinic_native_patient_onboarding_context() from public,anon;
grant execute on function public.eva_clinic_native_patient_onboarding_context() to authenticated;
revoke all on function public.eva_clinic_native_patient_onboarding_register(uuid,uuid,uuid,uuid,text,timestamptz,text,text) from public,anon,authenticated;
revoke all on function public.eva_clinic_native_patient_onboarding_claim(uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_clinic_native_patient_onboarding_complete(uuid,text,text,text,text,text) from public,anon,authenticated;
revoke all on function public.eva_clinic_native_patient_onboarding_document(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_native_patient_onboarding_register(uuid,uuid,uuid,uuid,text,timestamptz,text,text) to service_role;
grant execute on function public.eva_clinic_native_patient_onboarding_claim(uuid,uuid) to service_role;
grant execute on function public.eva_clinic_native_patient_onboarding_complete(uuid,text,text,text,text,text) to service_role;
grant execute on function public.eva_clinic_native_patient_onboarding_document(uuid,uuid) to service_role;
revoke all on function public.eva_clinic_native_patient_onboarding_reconcile_context(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_native_patient_onboarding_reconcile_context(uuid,uuid) to service_role;
commit;
