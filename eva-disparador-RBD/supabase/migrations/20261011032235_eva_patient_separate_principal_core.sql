-- A separate patient principal never becomes an alias in global identity resolution.
-- The C-Level decision is pending; only a fresh native OTP transaction activates it.
begin;

create table private.eva_patient_principal_bindings (
 id uuid primary key default gen_random_uuid(),
 canonical_identity_user_id uuid not null unique references public.eva_identity_profiles(user_id),
 patient_auth_user_id uuid not null unique references auth.users(id),
 empresa_id uuid not null references public.crm_empresas(id),
 client_id uuid not null unique references public.crm_leads(id),
 product_id uuid not null references public.eva_products(id),
 status text not null default 'PENDING' check(status in ('PENDING','ACTIVE','SUSPENDED','REVOKED')),
 decision_command_id uuid not null unique references public.eva_commands(id),
 decision_fingerprint text not null check(decision_fingerprint ~ '^[0-9a-f]{64}$'),
 reviewed_registration_ids uuid[] not null,
 registration_challenge_id text references private.eva_patient_auth_challenges(token_hash),
 native_session_id uuid,
 phone_verified_at timestamptz,
 created_by uuid not null references auth.users(id),
 reason_code text not null references public.eva_reason_codes(code),
 created_at timestamptz not null default clock_timestamp(),
 updated_at timestamptz not null default clock_timestamp(),
 revoked_by uuid references auth.users(id),
 revoked_at timestamptz,
 check(canonical_identity_user_id<>patient_auth_user_id),
 check(status<>'ACTIVE' or (native_session_id is not null and phone_verified_at is not null and registration_challenge_id is not null))
);
create table private.eva_patient_principal_reservations (
 token_hash text primary key references private.eva_patient_auth_challenges(token_hash),
 binding_id uuid not null references private.eva_patient_principal_bindings(id),
 purpose text not null default 'PATIENT_SEPARATE_PRINCIPAL_BINDING'
   check(purpose='PATIENT_SEPARATE_PRINCIPAL_BINDING'),
 patient_auth_user_id uuid not null references auth.users(id),
 empresa_id uuid not null references public.crm_empresas(id),
 phone_hash text not null check(phone_hash ~ '^[0-9a-f]{64}$'),
 status text not null default 'PENDING' check(status in ('PENDING','COMPLETED','EXPIRED','REVOKED')),
 native_session_id uuid unique,
 completion_lease uuid,
 created_at timestamptz not null default clock_timestamp(),
 expires_at timestamptz not null default clock_timestamp()+interval '10 minutes',
 completed_at timestamptz
);
create unique index eva_patient_principal_one_reservation on private.eva_patient_principal_reservations(binding_id) where status='PENDING';
alter table private.eva_patient_principal_bindings enable row level security;
alter table private.eva_patient_principal_reservations enable row level security;
revoke all on private.eva_patient_principal_bindings,private.eva_patient_principal_reservations from public,anon,authenticated,service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.principal.bind','PATIENT','PRINCIPAL_BINDING','CUSTOM','org.manage','HIGH',true,false)
on conflict(command_type) do nothing;

-- Product-owner approved exception: the C-Level may approve only the separate
-- patient binding of their own canonical identity. No global approval rule changes.
create table private.eva_patient_principal_policy (
 policy_key text primary key check(policy_key='patient.principal.bind.self_approval'),
 version text not null check(version='patient-self-binding-v1'),
 enabled boolean not null default true
);
insert into private.eva_patient_principal_policy(policy_key,version,enabled)
 values('patient.principal.bind.self_approval','patient-self-binding-v1',true);
alter table private.eva_patient_principal_policy enable row level security;
revoke all on private.eva_patient_principal_policy from public,anon,authenticated,service_role;

create function private.eva_patient_principal_classified(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from private.eva_patient_principal_bindings where patient_auth_user_id=p_user)
 or exists(select 1 from public.eva_identity_profiles where user_id=p_user and identity_source='patient_separate_principal');
$$;
revoke all on function private.eva_patient_principal_classified(uuid) from public,anon,authenticated,service_role;

-- Accept the two stored Brazilian forms only: national 10/11 digits or the
-- same number prefixed by country code 55. Never compare arbitrary suffixes.
create function private.eva_patient_principal_phone(p_phone text)
returns text language sql immutable set search_path='' as $$
 select case when digits ~ '^[0-9]{10,11}$' then '55'||digits
   when digits ~ '^55[0-9]{10,11}$' then digits else null end
 from (select regexp_replace(coalesce(p_phone,''),'[^0-9]','','g') digits) value;
$$;
revoke all on function private.eva_patient_principal_phone(text) from public,anon,authenticated,service_role;

-- Shared, read-only scope validation. No CRM, Auth, entitlement or finance writes.
create function private.eva_patient_principal_target_valid(p_canonical uuid,p_patient uuid,p_empresa uuid,p_client uuid,p_product uuid,p_check_reconciliation boolean default true)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.eva_identity_profiles i
 join public.profiles pr on pr.id=i.user_id and pr.active
 join auth.users u on u.id=p_patient and u.id<>i.user_id
 join public.crm_leads l on l.id=p_client and l.empresa_id=p_empresa
 join public.crm_empresas e on e.id=l.empresa_id and e.active
 join public.eva_clinic_product_config cfg on cfg.empresa_id=e.id and cfg.product_id=p_product and cfg.provider_key='MOBIMEDICAL'
 join public.eva_products product on product.id=cfg.product_id and product.code='MOBIMEDICAL' and product.status='active'
 where i.user_id=p_canonical and i.status='active' and private.eva_clinic_valid_cpf(i.cpf_digits)
 and (select count(*) from public.eva_identity_profiles ip where ip.cpf_digits=i.cpf_digits)=1
 and u.phone_confirmed_at is not null and u.deleted_at is null and not coalesce(u.is_anonymous,false)
 and (u.banned_until is null or u.banned_until<=now())
 and private.eva_patient_principal_phone(u.phone) is not null
 and private.eva_patient_principal_phone(u.phone)=private.eva_patient_principal_phone(i.phone)
 and private.eva_patient_principal_phone(u.phone)=private.eva_patient_principal_phone(l.contact_number)
 and not exists(select 1 from auth.users other where other.id<>u.id and private.eva_patient_principal_phone(other.phone)=private.eva_patient_principal_phone(u.phone))
 and l.lifecycle_status<>'archived' and (l.routed_product_id is null or l.routed_product_id=p_product)
 and exists(select 1 from public.eva_client_auth_links a where a.user_id=i.user_id and a.empresa_id=p_empresa and a.client_id=p_client and a.status='ACTIVE')
 and not exists(select 1 from public.eva_client_auth_links a where
   (a.user_id=i.user_id or (a.empresa_id=p_empresa and a.client_id=p_client))
   and (a.user_id<>i.user_id or a.empresa_id<>p_empresa or a.client_id<>p_client or a.status<>'ACTIVE'))
 and (not p_check_reconciliation or (not exists(select 1 from public.eva_clinic_provider_bindings b where b.empresa_id=p_empresa and b.client_id=p_client and b.provider_key='MOBIMEDICAL'
   and (b.product_id<>p_product or b.status<>'ACTIVE' or b.last_verified_at is null
    or b.metadata->>'identityHashScheme' is distinct from 'sha256-cpf-digits-v1'
    or b.provider_client_ref_hash is distinct from encode(sha256(convert_to(i.cpf_digits,'UTF8')),'hex')))
 and not exists(select 1 from public.eva_finance_customers f where f.empresa_id=p_empresa and f.source_lead_id=p_client
   and (f.person_kind<>'person' or regexp_replace(coalesce(f.document,''),'[^0-9]','','g')<>i.cpf_digits))
 and not exists(select 1 from public.eva_finance_contracts fc join public.eva_finance_customers f on f.id=fc.customer_id
   where fc.empresa_id=p_empresa and fc.source_lead_id=p_client
   and (f.empresa_id<>p_empresa or f.person_kind<>'person' or regexp_replace(coalesce(f.document,''),'[^0-9]','','g')<>i.cpf_digits)))));
$$;
revoke all on function private.eva_patient_principal_target_valid(uuid,uuid,uuid,uuid,uuid,boolean) from public,anon,authenticated,service_role;

create function private.eva_patient_principal_scope(p_user uuid,p_empresa uuid default null)
returns table(canonical_identity_user_id uuid,empresa_id uuid,client_id uuid,product_id uuid,cpf_digits text)
language sql stable security definer set search_path='' as $$
 select b.canonical_identity_user_id,b.empresa_id,b.client_id,b.product_id,i.cpf_digits
 from private.eva_patient_principal_bindings b
 join public.eva_identity_profiles i on i.user_id=b.canonical_identity_user_id
 join public.eva_identity_profiles patient on patient.user_id=b.patient_auth_user_id
 join public.profiles p on p.id=b.patient_auth_user_id and p.active and p.central_user_id is null
 join auth.users u on u.id=b.patient_auth_user_id
 where b.patient_auth_user_id=p_user and b.status='ACTIVE' and (p_empresa is null or b.empresa_id=p_empresa)
 and patient.status='active' and patient.eva_role='client' and patient.identity_source='patient_separate_principal'
 and patient.cpf_digits is null and patient.cnpj_digits is null and patient.legacy_central_user_id is null
 and regexp_replace(coalesce(patient.phone,''),'[^0-9]','','g')=regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')
 and exists(select 1 from public.user_roles r where r.user_id=p_user and r.role::text='client')
 and not exists(select 1 from public.user_roles r where r.user_id=p_user and r.role::text<>'client')
 and not exists(select 1 from public.crm_empresa_members m where m.user_id=p_user)
 and not exists(select 1 from public.profiles other where other.central_user_id=p_user)
 and not exists(select 1 from public.eva_identity_profiles other where other.legacy_central_user_id=p_user)
 and not exists(select 1 from public.eva_client_auth_links a where a.user_id=p_user)
 and exists(select 1 from private.eva_patient_principal_reservations r where r.token_hash=b.registration_challenge_id
   and r.binding_id=b.id and r.status='COMPLETED' and r.patient_auth_user_id=p_user and r.empresa_id=b.empresa_id
   and r.native_session_id=b.native_session_id and r.completed_at=b.phone_verified_at
   and r.phone_hash=encode(sha256(convert_to(regexp_replace(u.phone,'[^0-9]','','g'),'UTF8')),'hex'))
 and private.eva_patient_principal_target_valid(b.canonical_identity_user_id,p_user,b.empresa_id,b.client_id,b.product_id,false);
$$;
revoke all on function private.eva_patient_principal_scope(uuid,uuid) from public,anon,authenticated,service_role;

-- Historical rows must be reconciled by exact user ownership, never by count,
-- matching phone alone or mutable user_metadata. Auth app_metadata is server-owned.
create function private.eva_patient_principal_candidate_clean(p_user uuid,p_reviewed uuid[],p_token text default null)
returns boolean language sql stable security definer set search_path='' as $$
 select coalesce(cardinality(p_reviewed)>0,false)
 and cardinality(p_reviewed)=(select count(distinct x) from unnest(p_reviewed) x)
 and exists(select 1 from auth.users u where u.id=p_user
  and u.raw_app_meta_data->>'eva_patient_native_registration'='true'
  and exists(select 1 from private.eva_patient_registration_native n where n.user_id=u.id
    and n.challenge_id::text=u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'))
 and (select array_agg(x order by x) from unnest(p_reviewed) x) is not distinct from
   (select array_agg(n.challenge_id order by n.challenge_id) from private.eva_patient_registration_native n where n.user_id=p_user)
 and not exists(select 1 from private.eva_patient_registration_native n
   join private.eva_patient_self_registration_challenges c on c.id=n.challenge_id
   where n.user_id=p_user and (n.status<>'EXPIRED' or c.status<>'EXPIRED' or n.expires_at>now() or c.expires_at>now()))
 and not exists(select 1 from private.eva_patient_self_registration_challenges c where c.bound_user_id=p_user)
 and not exists(select 1 from private.eva_patient_self_registration_challenges c
   join auth.users u on u.id=p_user
   where private.eva_patient_principal_phone(c.phone)=private.eva_patient_principal_phone(u.phone)
   and (c.status not in ('EXPIRED','REJECTED','REVOKED')
     or not exists(select 1 from private.eva_patient_registration_native n where n.challenge_id=c.id and n.user_id=p_user)))
 and not exists(select 1 from public.profiles where id=p_user or central_user_id=p_user)
 and not exists(select 1 from public.eva_identity_profiles where user_id=p_user or legacy_central_user_id=p_user)
 and not exists(select 1 from public.user_roles where user_id=p_user)
 and not exists(select 1 from public.crm_empresa_members where user_id=p_user)
 and not exists(select 1 from private.eva_patient_auth_accounts where user_id=p_user)
 and not exists(select 1 from public.eva_client_auth_links where user_id=p_user)
 and not exists(select 1 from private.eva_patient_auth_challenges where user_id=p_user and expires_at>now()
   and status not in ('FAILED','CONSUMED') and token_hash is distinct from p_token);
$$;
revoke all on function private.eva_patient_principal_candidate_clean(uuid,uuid[],text) from public,anon,authenticated,service_role;

create function private.eva_patient_principal_fingerprint(p_canonical uuid,p_patient uuid,p_empresa uuid,p_client uuid)
returns text language sql stable security definer set search_path='' as $$
 select encode(sha256(convert_to(jsonb_build_object(
 'identity',(select to_jsonb(i) from public.eva_identity_profiles i where i.user_id=p_canonical),
 'candidate',(select jsonb_build_object('id',u.id,'phone',u.phone,'confirmed',u.phone_confirmed_at,'ban',u.banned_until,'metadata',u.raw_app_meta_data) from auth.users u where u.id=p_patient),
 'client',(select to_jsonb(l) from public.crm_leads l where l.id=p_client and l.empresa_id=p_empresa),
 'config',(select jsonb_agg(to_jsonb(c) order by c.product_id) from public.eva_clinic_product_config c where c.empresa_id=p_empresa),
 'links',(select jsonb_agg(to_jsonb(a) order by a.id) from public.eva_client_auth_links a where a.user_id=p_canonical or a.client_id=p_client),
 'providers',(select jsonb_agg(to_jsonb(b) order by b.id) from public.eva_clinic_provider_bindings b where b.empresa_id=p_empresa and b.client_id=p_client),
 'financeCustomers',(select jsonb_agg(to_jsonb(f) order by f.id) from public.eva_finance_customers f where f.empresa_id=p_empresa and f.source_lead_id=p_client),
 'financeContracts',(select jsonb_agg(to_jsonb(f) order by f.id) from public.eva_finance_contracts f where f.empresa_id=p_empresa and f.source_lead_id=p_client),
 'historicalReservations',(select jsonb_agg(to_jsonb(n) order by n.challenge_id) from private.eva_patient_registration_native n where n.user_id=p_patient),
 'historicalChallenges',(select jsonb_agg(to_jsonb(c) order by c.id) from private.eva_patient_self_registration_challenges c
   join private.eva_patient_registration_native n on n.challenge_id=c.id where n.user_id=p_patient)
 )::text,'UTF8')),'hex');
$$;
revoke all on function private.eva_patient_principal_fingerprint(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_principal_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; v_actor uuid:=auth.uid(); v_count integer;
begin
 if v_actor is null
 or not exists(select 1 from public.profiles where id=v_actor and active)
 or not exists(select 1 from auth.users where id=v_actor and deleted_at is null
   and (banned_until is null or banned_until<=now()) and not coalesce(is_anonymous,false))
 or not coalesce(private.eva_is_member(p_empresa,v_actor),false)
 or not coalesce(private.eva_has_capability(p_empresa,'org.manage',v_actor),false)
 or not coalesce(private.eva_command_actor_is_clevel(v_actor),false) then
  raise exception 'patient_principal_access_denied' using errcode='42501';
 end if;
 select count(*),(array_agg(cfg.product_id))[1] into v_count,v_product
 from public.eva_clinic_product_config cfg join public.crm_empresas e on e.id=cfg.empresa_id and e.active
 join public.eva_products p on p.id=cfg.product_id and p.code='MOBIMEDICAL' and p.status='active'
 where cfg.empresa_id=p_empresa and cfg.provider_key='MOBIMEDICAL';
 if v_count<>1 then raise exception 'patient_principal_access_denied' using errcode='42501'; end if;
 if not exists(select 1 from public.eva_command_catalog where command_type='patient.principal.bind' and domain='PATIENT'
   and record_type='PRINCIPAL_BINDING' and mutation_mode='CUSTOM' and required_capability='org.manage'
   and risk_class='HIGH' and requires_human_approval and not external_effect and active) then
  raise exception 'patient_principal_access_denied' using errcode='42501';
 end if;
 return v_product;
end; $$;
revoke all on function private.eva_patient_principal_assert(uuid) from public,anon,authenticated,service_role;

create function public.eva_patient_principal_preview(p_empresa uuid,p_canonical uuid,p_patient uuid,p_client uuid,p_reviewed_registration_ids uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; v_allowed boolean;
begin
 v_product:=private.eva_patient_principal_assert(p_empresa);
 if auth.uid()=p_patient or (auth.uid()=p_canonical and not exists(select 1 from private.eva_patient_principal_policy where enabled)) then
  raise exception 'patient_principal_independent_review_required' using errcode='42501'; end if;
 v_allowed:=private.eva_patient_principal_target_valid(p_canonical,p_patient,p_empresa,p_client,v_product)
 and private.eva_patient_principal_candidate_clean(p_patient,p_reviewed_registration_ids)
 and not exists(select 1 from private.eva_patient_principal_bindings where canonical_identity_user_id=p_canonical or patient_auth_user_id=p_patient or client_id=p_client);
 return jsonb_build_object('available',coalesce(v_allowed,false),'empresaId',p_empresa,'clientId',p_client,
 'candidateMasked','***'||right(p_patient::text,4),'blockers',case when v_allowed then '[]'::jsonb else '["REVIEW_REQUIRED"]'::jsonb end,
 'fingerprint',case when v_allowed then private.eva_patient_principal_fingerprint(p_canonical,p_patient,p_empresa,p_client) end,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_principal_preview(uuid,uuid,uuid,uuid,uuid[]) from public,anon,service_role;
grant execute on function public.eva_patient_principal_preview(uuid,uuid,uuid,uuid,uuid[]) to authenticated;

create function public.eva_patient_principal_confirm(p_empresa uuid,p_canonical uuid,p_patient uuid,p_client uuid,
 p_reviewed_registration_ids uuid[],p_expected_fingerprint text,p_same_person_confirmed boolean,p_reason text,p_idempotency_key uuid,
 p_self_approval boolean default false,p_self_approval_reason text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid; v_actor uuid:=auth.uid(); v_binding uuid:=gen_random_uuid(); v_command uuid:=gen_random_uuid();
 v_payload jsonb; v_receipt jsonb; c public.eva_commands;
begin
 v_product:=private.eva_patient_principal_assert(p_empresa);
 if v_actor=p_patient or (v_actor=p_canonical and (p_self_approval is distinct from true
   or length(btrim(coalesce(p_self_approval_reason,''))) not between 15 and 500
   or not exists(select 1 from private.eva_patient_principal_policy where enabled)))
   or (v_actor<>p_canonical and p_self_approval is distinct from false) then
  raise exception 'patient_principal_self_approval_denied' using errcode='42501'; end if;
 if p_same_person_confirmed is distinct from true or p_idempotency_key is null
 or p_canonical is null or p_patient is null or p_client is null
 or coalesce(p_expected_fingerprint,'') !~ '^[0-9a-f]{64}$'
 or length(btrim(coalesce(p_reason,''))) not between 15 and 500 then
  raise exception 'patient_principal_confirmation_required' using errcode='22023';
 end if;
 perform pg_advisory_xact_lock(hashtextextended('patient-auth:global',0));
 perform pg_advisory_xact_lock(hashtextextended('patient-principal-command:'||p_idempotency_key,0));
 perform pg_advisory_xact_lock(hashtextextended('patient-plan-client:'||p_canonical,0));
 perform pg_advisory_xact_lock(hashtextextended('clinic-reconcile-client:'||p_empresa||':'||p_client,0));
 v_payload:=jsonb_build_object('canonicalUserId',p_canonical,'patientUserId',p_patient,'clientId',p_client,
  'reviewedRegistrationIds',p_reviewed_registration_ids,'fingerprint',p_expected_fingerprint,
  'samePersonConfirmed',true,'reasonHash',encode(sha256(convert_to(btrim(p_reason),'UTF8')),'hex'),
  'approvalMode',case when p_self_approval then 'SELF_PATIENT_BINDING' else 'INDEPENDENT_CLEVEL' end,
  'policyVersion',case when p_self_approval then 'patient-self-binding-v1' else null end,
  'selfApprovalReasonHash',case when p_self_approval then encode(sha256(convert_to(btrim(p_self_approval_reason),'UTF8')),'hex') else null end);
 select * into c from public.eva_commands where empresa_id=p_empresa and command_type='patient.principal.bind'
 and idempotency_key='patient-principal:'||p_idempotency_key for update;
 if found then
  if c.actor_user_id is distinct from v_actor or c.payload is distinct from v_payload or c.status<>'EXECUTED' then
   raise exception 'patient_principal_replay_denied' using errcode='42501';
  end if;
  return c.result;
 end if;
 perform 1 from public.eva_identity_profiles where user_id=p_canonical for update;
 perform 1 from auth.users where id in(p_canonical,p_patient) order by id for update;
 perform 1 from public.crm_leads where id=p_client for update;
 perform 1 from private.eva_patient_registration_native where user_id=p_patient for update;
 if not private.eva_patient_principal_target_valid(p_canonical,p_patient,p_empresa,p_client,v_product)
 or not private.eva_patient_principal_candidate_clean(p_patient,p_reviewed_registration_ids)
 or exists(select 1 from private.eva_patient_principal_bindings where canonical_identity_user_id=p_canonical or patient_auth_user_id=p_patient or client_id=p_client) then
  raise exception 'patient_principal_review_required' using errcode='42501';
 end if;
 if private.eva_patient_principal_fingerprint(p_canonical,p_patient,p_empresa,p_client) is distinct from p_expected_fingerprint then
  raise exception 'patient_principal_preview_stale' using errcode='40001';
 end if;
 v_receipt:=jsonb_build_object('status','PENDING','bindingId',v_binding,'commandId',v_command,'externalEffects',false,
  'approvalMode',v_payload->>'approvalMode','policyVersion',v_payload->>'policyVersion','selfApprovalReasonHash',v_payload->>'selfApprovalReasonHash');
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
 required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
 values(v_command,p_empresa,v_product,'patient.principal.bind','PATIENT_PRINCIPAL',v_binding,'patient-principal:'||p_idempotency_key,
 v_payload,'EXECUTED','org.manage','HIGH',false,'CLEVEL_DECISION',v_actor,v_receipt);
 insert into private.eva_patient_principal_bindings(id,canonical_identity_user_id,patient_auth_user_id,empresa_id,client_id,product_id,
 decision_command_id,decision_fingerprint,reviewed_registration_ids,created_by,reason_code)
 values(v_binding,p_canonical,p_patient,p_empresa,p_client,v_product,v_command,p_expected_fingerprint,p_reviewed_registration_ids,v_actor,'CLEVEL_DECISION');
 perform private.eva_emit_event_for_command(v_command,v_receipt);
 return v_receipt;
end; $$;
revoke all on function public.eva_patient_principal_confirm(uuid,uuid,uuid,uuid,uuid[],text,boolean,text,uuid,boolean,text) from public,anon,service_role;
grant execute on function public.eva_patient_principal_confirm(uuid,uuid,uuid,uuid,uuid[],text,boolean,text,uuid,boolean,text) to authenticated;

-- Existing BFF transport continues using request/verify. Intercept only an
-- exact pending binding or its dedicated reservation; all other flows delegate.
alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_separate_principal;
revoke all on function private.eva_patient_auth_command_pre_separate_principal(text,jsonb) from public,anon,authenticated,service_role;
create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 b private.eva_patient_principal_bindings;
 r private.eva_patient_principal_reservations;
 n private.eva_patient_auth_challenges;
 v_hash text:=p_payload->>'token_hash'; v_identifier text:=regexp_replace(coalesce(p_payload->>'identifier',''),'[^0-9]','','g');
 v_phone text; v_user uuid; v_lease uuid; v_outbox uuid; v_route record; v_now timestamptz;
 v_session uuid; v_result jsonb; v_purpose boolean:=false; v_command uuid;
begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'patient_auth_denied' using errcode='42501'; end if;
 -- Legacy signup must not recover/rebind a user reserved for this purpose.
 if p_action='registration_reserve' and exists(select 1 from auth.users u
   where private.eva_patient_principal_classified(u.id)
   and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=regexp_replace(coalesce(p_payload->>'phone',''),'[^0-9]','','g')) then return '{}'::jsonb; end if;
 if p_action like 'registration_%' and exists(select 1 from private.eva_patient_registration_native e
   where e.token_hash=v_hash and private.eva_patient_principal_classified(e.user_id)) then return '{}'::jsonb; end if;

 if p_action='request' then
  select binding.* into b from private.eva_patient_principal_bindings binding
   join public.eva_identity_profiles i on i.user_id=binding.canonical_identity_user_id
   where i.cpf_digits=v_identifier and binding.status='PENDING';
  if not found then return private.eva_patient_auth_command_pre_separate_principal(p_action,p_payload); end if;
  v_purpose:=true;
 elsif p_action='hook_claim' then
  select binding.* into b from private.eva_patient_principal_bindings binding where binding.patient_auth_user_id::text=p_payload->>'user_id';
  if not found or b.status='ACTIVE' then return private.eva_patient_auth_command_pre_separate_principal(p_action,p_payload); end if;
  if b.status<>'PENDING' then return '{}'::jsonb; end if;
  v_purpose:=true;
 elsif p_action='hook_finish' then
  select reservation.* into r from private.eva_patient_principal_reservations reservation
   join private.eva_patient_auth_hook_receipts h on h.challenge_hash=reservation.token_hash
   where h.hook_id_hash=p_payload->>'hook_id_hash';
  if not found then return private.eva_patient_auth_command_pre_separate_principal(p_action,p_payload); end if;
  v_hash:=r.token_hash; v_purpose:=true;
 else
  select * into r from private.eva_patient_principal_reservations where token_hash=v_hash;
  if not found then return private.eva_patient_auth_command_pre_separate_principal(p_action,p_payload); end if;
  if p_action not in ('request_fail','verify_reserve','verify_fail','verify_complete') then return '{}'::jsonb; end if;
  v_purpose:=true;
 end if;
 if not v_purpose or not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then return '{}'::jsonb; end if;
 perform pg_advisory_xact_lock(hashtextextended('patient-auth:global',0));
 if b.id is null then select * into b from private.eva_patient_principal_bindings where id=r.binding_id for update;
 else select * into b from private.eva_patient_principal_bindings where id=b.id for update; end if;
 if p_action='verify_complete' and b.status='ACTIVE' and r.status='COMPLETED' then
  -- Exact server-side completion retries return the original success without
  -- replaying OTP or writing another profile, command, device or association.
  if r.native_session_id::text=p_payload->>'native_session_id' and r.completion_lease::text=p_payload->>'lease'
   and b.patient_auth_user_id::text=p_payload->>'user_id'
   and exists(select 1 from private.eva_patient_principal_scope(b.patient_auth_user_id,b.empresa_id) s where s.cpf_digits=p_payload->>'cpf_digits')
   and exists(select 1 from private.eva_patient_auth_challenges challenge where challenge.token_hash=v_hash
     and challenge.status='CONSUMED' and challenge.browser_hash=p_payload->>'browser_hash')
   and exists(select 1 from private.eva_patient_auth_devices d join auth.sessions native on native.id=d.native_session_id and native.user_id=d.user_id
    where d.token_hash=p_payload->>'device_hash' and d.user_id=b.patient_auth_user_id and d.native_session_id=r.native_session_id
     and d.proof_hash=p_payload->>'proof_hash' and d.ciphertext=p_payload->>'ciphertext'
     and d.revoked_at is null and d.expires_at>now() and d.unlocked_until>now() and (native.not_after is null or native.not_after>now())) then
   return jsonb_build_object('completed',true,'replayed',true,'unlocked_until',(select unlocked_until from private.eva_patient_auth_devices where token_hash=p_payload->>'device_hash'));
  end if;
  return '{}'::jsonb;
 end if;
 if b.status<>'PENDING' then return '{}'::jsonb; end if;
 -- Locks keep Auth, canonical identity and CLIENT stable through activation.
 -- Existing reconciliation rows are locked below; newly inserted provider or
 -- finance rows are still governed by each clinical/financial command's own
 -- eligibility gate. This identity command neither authorizes their effects
 -- nor claims serializable exclusion of those independent writers.
 perform 1 from auth.users where id in(b.canonical_identity_user_id,b.patient_auth_user_id) order by id for update;
 perform 1 from public.eva_identity_profiles where user_id=b.canonical_identity_user_id for update;
 perform 1 from public.crm_leads where id=b.client_id for update;
 perform 1 from public.eva_client_auth_links where user_id=b.canonical_identity_user_id or client_id=b.client_id for share;
 perform 1 from public.eva_clinic_provider_bindings where empresa_id=b.empresa_id and client_id=b.client_id for share;
 perform 1 from public.eva_finance_contracts where empresa_id=b.empresa_id and source_lead_id=b.client_id for share;
 perform 1 from public.eva_finance_customers where (empresa_id=b.empresa_id and source_lead_id=b.client_id)
   or id in(select customer_id from public.eva_finance_contracts where empresa_id=b.empresa_id and source_lead_id=b.client_id) for share;
 if not private.eva_patient_principal_target_valid(b.canonical_identity_user_id,b.patient_auth_user_id,b.empresa_id,b.client_id,b.product_id)
 or not coalesce(private.eva_is_member(b.empresa_id,b.created_by),false)
 or not coalesce(private.eva_has_capability(b.empresa_id,'org.manage',b.created_by),false)
 or not ('org.manage'=any(private.eva_effective_capabilities(b.empresa_id,b.created_by))
   or '*'=any(private.eva_effective_capabilities(b.empresa_id,b.created_by))
   or coalesce(private.eva_is_active_single_owner(b.created_by),false))
 or not coalesce(private.eva_command_actor_is_clevel(b.created_by),false)
 or not exists(select 1 from public.profiles p join auth.users u on u.id=p.id where p.id=b.created_by and p.active
   and not coalesce(u.is_anonymous,false) and (u.banned_until is null or u.banned_until<=now()))
 or not exists(select 1 from public.eva_command_catalog where command_type='patient.principal.bind' and active
   and requires_human_approval and not external_effect and required_capability='org.manage' and risk_class='HIGH')
 or private.eva_patient_principal_fingerprint(b.canonical_identity_user_id,b.patient_auth_user_id,b.empresa_id,b.client_id) is distinct from b.decision_fingerprint
 or not exists(select 1 from public.eva_commands cmd where cmd.id=b.decision_command_id and cmd.status='EXECUTED'
   and cmd.command_type='patient.principal.bind' and cmd.actor_user_id=b.created_by
   and cmd.result->>'status'='PENDING' and cmd.result->>'bindingId'=b.id::text
   and cmd.payload->>'samePersonConfirmed'='true'
   and ((b.created_by<>b.canonical_identity_user_id and b.created_by<>b.patient_auth_user_id and cmd.payload->>'approvalMode'='INDEPENDENT_CLEVEL')
     or (b.created_by=b.canonical_identity_user_id and b.created_by<>b.patient_auth_user_id
      and cmd.payload->>'approvalMode'='SELF_PATIENT_BINDING' and cmd.payload->>'policyVersion'='patient-self-binding-v1'
      and cmd.payload->>'selfApprovalReasonHash' ~ '^[0-9a-f]{64}$'
      and exists(select 1 from private.eva_patient_principal_policy where enabled)))) then return '{}'::jsonb; end if;
 select regexp_replace(u.phone,'[^0-9]','','g') into v_phone from auth.users u where u.id=b.patient_auth_user_id;
 if p_action='request' then
  if coalesce(v_hash,'') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'browser_hash','') !~ '^[0-9a-f]{64}$'
   or coalesce(p_payload->>'identifier_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'ip_hash','') !~ '^[0-9a-f]{64}$'
   or not private.eva_clinic_valid_cpf(v_identifier) then return '{}'::jsonb; end if;
  update private.eva_patient_principal_reservations set status='EXPIRED' where binding_id=b.id and status='PENDING' and expires_at<=now();
  if exists(select 1 from private.eva_patient_principal_reservations where binding_id=b.id and status='PENDING')
   or not private.eva_patient_principal_candidate_clean(b.patient_auth_user_id,b.reviewed_registration_ids)
   or (select count(*) from private.eva_patient_auth_challenges where user_id=b.patient_auth_user_id and created_at>now()-interval '1 hour')>=3
   or (select count(*) from private.eva_patient_auth_challenges where browser_hash=p_payload->>'browser_hash' and created_at>now()-interval '1 hour')>=5
   or (select count(*) from private.eva_patient_auth_challenges where ip_hash=p_payload->>'ip_hash' and created_at>now()-interval '1 hour')>=20 then return '{}'::jsonb; end if;
  select route.* into v_route from private.eva_patient_self_registration_active_route() route
   join public.eva_clinic_product_config cfg on cfg.empresa_id=route.empresa_id and cfg.provider_key='MOBIMEDICAL'
   where route.empresa_id=b.empresa_id and cfg.metadata->>'patientRegistrationDeviceId'=route.device_id::text
     and cfg.metadata->>'patientRegistrationAgentId'=route.agent_id::text;
  if v_route.device_id is null then return '{}'::jsonb; end if;
  insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash)
   values(v_hash,b.patient_auth_user_id,b.empresa_id,p_payload->>'identifier_hash',p_payload->>'browser_hash',p_payload->>'ip_hash');
  insert into private.eva_patient_principal_reservations(token_hash,binding_id,patient_auth_user_id,empresa_id,phone_hash)
   values(v_hash,b.id,b.patient_auth_user_id,b.empresa_id,encode(sha256(convert_to(v_phone,'UTF8')),'hex'));
  return jsonb_build_object('phone','+'||v_phone);
 end if;
 if p_action='hook_claim' then
  select * into r from private.eva_patient_principal_reservations where binding_id=b.id and status='PENDING' for update;
  if not found then return '{}'::jsonb; end if;
  v_hash:=r.token_hash;
 else select * into r from private.eva_patient_principal_reservations where token_hash=v_hash for update; end if;
 select * into n from private.eva_patient_auth_challenges where token_hash=v_hash for update;
 if r.status<>'PENDING' or r.expires_at<=now() or n.expires_at<=now()
  or r.purpose<>'PATIENT_SEPARATE_PRINCIPAL_BINDING' or r.binding_id<>b.id
  or r.patient_auth_user_id<>b.patient_auth_user_id or n.user_id is distinct from b.patient_auth_user_id
  or r.empresa_id<>b.empresa_id or n.empresa_id is distinct from b.empresa_id
  or r.phone_hash<>encode(sha256(convert_to(v_phone,'UTF8')),'hex')
  or not private.eva_patient_principal_candidate_clean(b.patient_auth_user_id,b.reviewed_registration_ids,v_hash) then return '{}'::jsonb; end if;
 if p_action='hook_claim' then
  if coalesce(p_payload->>'hook_id_hash','') !~ '^[0-9a-f]{64}$' or n.status<>'REQUESTED' or n.created_at<=now()-interval '30 seconds'
   or regexp_replace(coalesce(p_payload->>'phone',''),'[^0-9]','','g')<>v_phone
   or exists(select 1 from private.eva_patient_auth_hook_receipts where hook_id_hash=p_payload->>'hook_id_hash') then return '{}'::jsonb; end if;
  select route.* into v_route from private.eva_patient_self_registration_active_route() route
   join public.eva_clinic_product_config cfg on cfg.empresa_id=route.empresa_id and cfg.provider_key='MOBIMEDICAL'
   where route.empresa_id=b.empresa_id and cfg.metadata->>'patientRegistrationDeviceId'=route.device_id::text
     and cfg.metadata->>'patientRegistrationAgentId'=route.agent_id::text;
  if v_route.device_id is null then return '{}'::jsonb; end if;
  insert into public.message_delivery_outbox(conversation_id,device_id,source,idempotency_key,content,status,attempt_count,last_attempt_at)
   values(null,v_route.device_id,'clinic_first_access_otp','patient-separate-principal:'||v_hash,'Código de acesso ao Portal MobiMedical','sending',1,now()) returning id into v_outbox;
  insert into private.eva_patient_auth_hook_receipts(hook_id_hash,challenge_hash,outbox_id) values(p_payload->>'hook_id_hash',v_hash,v_outbox);
  update private.eva_patient_auth_challenges set status='SENDING' where token_hash=v_hash;
  return jsonb_build_object('device_id',v_route.device_id,'instance_name',v_route.instance_name,'api_url',v_route.api_url,'outbox_id',v_outbox);
 end if;
 if p_action='hook_finish' then
  if n.status<>'SENDING' then return '{}'::jsonb; end if;
  select outbox_id into v_outbox from private.eva_patient_auth_hook_receipts where hook_id_hash=p_payload->>'hook_id_hash' and challenge_hash=v_hash;
  update public.message_delivery_outbox set status=case when p_payload->>'confirmed'='true' then 'sent' else 'delivery_unknown' end,
   provider_message_id=case when p_payload->>'confirmed'='true' then p_payload->>'message_id' end,
   sent_at=case when p_payload->>'confirmed'='true' then now() end,updated_at=now()
   where id=v_outbox and status='sending' and idempotency_key='patient-separate-principal:'||v_hash;
  if not found then return '{}'::jsonb; end if;
  update private.eva_patient_auth_challenges set status=case when p_payload->>'confirmed'='true' then 'SENT' else 'FAILED' end where token_hash=v_hash;
  return jsonb_build_object('completed',true);
 end if;
 if n.browser_hash is distinct from p_payload->>'browser_hash' then return '{}'::jsonb; end if;
 if p_action='request_fail' then
  if n.status='REQUESTED' then update private.eva_patient_auth_challenges set status='FAILED' where token_hash=v_hash; end if;
  return '{}'::jsonb;
 end if;
 if p_action='verify_reserve' then
  -- Delivery ambiguity is isolated to this exact reservation + receipt. It is
  -- not proof: only native Auth verifyOtp and the new OTP session can complete.
  if n.status not in ('SENT','VERIFYING') and not (n.status='FAILED' and exists(
   select 1 from private.eva_patient_auth_hook_receipts h join public.message_delivery_outbox o on o.id=h.outbox_id
   where h.challenge_hash=v_hash and o.idempotency_key='patient-separate-principal:'||v_hash and o.status='delivery_unknown')) then return '{}'::jsonb; end if;
  if n.attempts>=5 or (n.status='VERIFYING' and n.verify_lease_until>now()) then return '{}'::jsonb; end if;
  v_lease:=gen_random_uuid();
  update private.eva_patient_auth_challenges set status='VERIFYING',attempts=attempts+1,verify_lease=v_lease,verify_lease_until=now()+interval '30 seconds' where token_hash=v_hash;
  return jsonb_build_object('phone','+'||v_phone,'user_id',b.patient_auth_user_id,'lease',v_lease);
 end if;
 if n.status<>'VERIFYING' or n.verify_lease::text is distinct from p_payload->>'lease' or n.verify_lease_until<=now() then return '{}'::jsonb; end if;
 if p_action='verify_fail' then
  update private.eva_patient_auth_challenges set status='SENT',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
  return '{}'::jsonb;
 end if;
 if p_action='verify_complete' then
  v_session:=(p_payload->>'native_session_id')::uuid;
  if r.expires_at<=clock_timestamp() or n.expires_at<=clock_timestamp() or n.verify_lease_until<=clock_timestamp()
   or b.patient_auth_user_id::text is distinct from p_payload->>'user_id'
   or not exists(select 1 from public.eva_identity_profiles i where i.user_id=b.canonical_identity_user_id and i.cpf_digits=p_payload->>'cpf_digits')
   or not exists(select 1 from auth.sessions s join auth.mfa_amr_claims amr on amr.session_id=s.id
     where s.id=v_session and s.user_id=b.patient_auth_user_id and s.created_at>=r.created_at
      and (s.not_after is null or s.not_after>now()) and amr.authentication_method='otp' and amr.created_at>=r.created_at)
   or coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'proof_hash','') !~ '^[0-9a-f]{64}$'
   or coalesce(p_payload->>'ciphertext','') not like 'v1.%' or length(p_payload->>'ciphertext')>12000 then return '{}'::jsonb; end if;
  v_now:=clock_timestamp();
  insert into public.profiles(id,name,email,active)
   select b.patient_auth_user_id,coalesce(nullif(i.display_name,''),'Paciente'),null,true from public.eva_identity_profiles i where i.user_id=b.canonical_identity_user_id;
  insert into public.user_roles(user_id,role) values(b.patient_auth_user_id,'client'::public.app_role);
  insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,login_name,eva_role,status,identity_source)
   select b.patient_auth_user_id,coalesce(nullif(i.display_name,''),'Paciente'),null,v_phone,null,null,'client','active','patient_separate_principal'
   from public.eva_identity_profiles i where i.user_id=b.canonical_identity_user_id;
  update private.eva_patient_principal_reservations set status='COMPLETED',native_session_id=v_session,completion_lease=n.verify_lease,completed_at=v_now where token_hash=v_hash;
  update private.eva_patient_principal_bindings set status='ACTIVE',registration_challenge_id=v_hash,native_session_id=v_session,phone_verified_at=v_now,updated_at=v_now where id=b.id;
  if not exists(select 1 from private.eva_patient_principal_scope(b.patient_auth_user_id,b.empresa_id)) then raise exception 'patient_principal_activation_failed'; end if;
  insert into private.eva_patient_auth_accounts(user_id,empresa_id) values(b.patient_auth_user_id,b.empresa_id);
  insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext)
   values(p_payload->>'device_hash',b.patient_auth_user_id,v_session,p_payload->>'proof_hash',p_payload->>'ciphertext');
  update private.eva_patient_auth_challenges set status='CONSUMED',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
  v_command:=gen_random_uuid();
  v_result:=jsonb_build_object('status','ACTIVE','bindingId',b.id,'decisionCommandId',b.decision_command_id,'nativeSessionId',v_session,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
   required_capability,risk_class,external_effect,reason_code,actor_user_id,approved_by,approved_at,result)
   values(v_command,b.empresa_id,b.product_id,'patient.principal.bind','PATIENT_PRINCIPAL',b.id,'patient-principal-active:'||b.id,
   jsonb_build_object('action','ACTIVATE','decisionCommandId',b.decision_command_id,'purpose',r.purpose),'EXECUTED',
   'org.manage','HIGH',false,'CLEVEL_DECISION',b.patient_auth_user_id,b.created_by,b.created_at,v_result);
  perform private.eva_emit_event_for_command(v_command,v_result);
  return jsonb_build_object('completed',true,'unlocked_until',now()+interval '15 minutes');
 end if;
 return '{}'::jsonb;
end; $$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;
create or replace function public.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language sql security definer set search_path='' as $$ select private.eva_patient_auth_command(p_action,p_payload); $$;
revoke all on function public.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_auth_command(text,jsonb) to service_role;

-- Revocation invalidates patient proofs immediately without touching the admin.
create function public.eva_patient_principal_revoke(p_binding uuid,p_reason text,p_idempotency_key uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare b private.eva_patient_principal_bindings; v_actor uuid:=auth.uid(); c public.eva_commands;
 v_payload jsonb; v_receipt jsonb; v_command uuid:=gen_random_uuid();
begin
 select * into b from private.eva_patient_principal_bindings where id=p_binding;
 if not found then raise exception 'patient_principal_access_denied' using errcode='42501'; end if;
 perform private.eva_patient_principal_assert(b.empresa_id);
 if p_idempotency_key is null or length(btrim(coalesce(p_reason,''))) not between 15 and 500 then raise exception 'patient_principal_reason_required' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended('patient-auth:global',0));
 select * into b from private.eva_patient_principal_bindings where id=p_binding for update;
 v_payload:=jsonb_build_object('action','REVOKE','bindingId',b.id,'decisionCommandId',b.decision_command_id,
  'reasonHash',encode(sha256(convert_to(btrim(p_reason),'UTF8')),'hex'));
 select * into c from public.eva_commands where empresa_id=b.empresa_id and command_type='patient.principal.bind'
  and idempotency_key='patient-principal-revoke:'||p_idempotency_key for update;
 if found then
  if c.actor_user_id is distinct from v_actor or c.payload is distinct from v_payload then raise exception 'patient_principal_replay_denied' using errcode='42501'; end if;
  return c.result;
 end if;
 if b.status='REVOKED' then raise exception 'patient_principal_already_revoked' using errcode='42501'; end if;
 update private.eva_patient_principal_bindings set status='REVOKED',revoked_at=clock_timestamp(),revoked_by=v_actor,updated_at=clock_timestamp() where id=b.id;
 update private.eva_patient_principal_reservations set status='REVOKED' where binding_id=b.id and status='PENDING';
 update private.eva_patient_auth_challenges set status='FAILED',verify_lease=null,verify_lease_until=null where user_id=b.patient_auth_user_id and status<>'CONSUMED';
 update private.eva_patient_auth_devices set revoked_at=clock_timestamp(),ciphertext=null,pin_hash=null,unlocked_until=now(),version=version+1 where user_id=b.patient_auth_user_id and revoked_at is null;
 -- Session authority belongs to Auth; deleting only this patient session set
 -- makes previously issued JWTs fail the existing live-session check.
 delete from auth.sessions where user_id=b.patient_auth_user_id;
 v_receipt:=jsonb_build_object('status','REVOKED','bindingId',b.id,'commandId',v_command,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
  values(v_command,b.empresa_id,b.product_id,'patient.principal.bind','PATIENT_PRINCIPAL',b.id,'patient-principal-revoke:'||p_idempotency_key,
  v_payload,'EXECUTED','org.manage','HIGH',false,'CLEVEL_DECISION',v_actor,v_receipt);
 perform private.eva_emit_event_for_command(v_command,v_receipt);
 return v_receipt;
end; $$;
revoke all on function public.eva_patient_principal_revoke(uuid,text,uuid) from public,anon,service_role;
grant execute on function public.eva_patient_principal_revoke(uuid,text,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
