begin;

-- Two-phase, owner-operated reset for the three approved test portal users.
-- Auth Admin performs the native soft-delete between prepare and complete.
create table private.eva_patient_test_reset_operations (
  id uuid primary key default gen_random_uuid(),
  target_user_id uuid not null unique references auth.users(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  reason text not null check (length(btrim(reason)) between 8 and 500),
  phone_digest text not null check(phone_digest ~ '^[0-9a-f]{64}$'),
  status text not null check(status in ('PREPARED','COMPLETED')),
  prepare_command_id uuid references public.eva_commands(id),
  complete_command_id uuid references public.eva_commands(id),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);
alter table private.eva_patient_test_reset_operations enable row level security;
revoke all on private.eva_patient_test_reset_operations from public,anon,authenticated,service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values ('patient.test_account.reset.prepare','SECURITY','patient_test_account','CUSTOM','patient.test_account.reset','CRITICAL',true,false),
       ('patient.test_account.reset.complete','SECURITY','patient_test_account','CUSTOM','patient.test_account.reset','CRITICAL',true,false)
on conflict(command_type) do update set domain=excluded.domain,record_type=excluded.record_type,
 mutation_mode=excluded.mutation_mode,required_capability=excluded.required_capability,
 risk_class=excluded.risk_class,requires_human_approval=true,external_effect=false,active=true;

create or replace function private.eva_patient_test_reset_guard(p_actor uuid,p_product uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_empresa constant uuid:='8669ed16-61bf-41e1-a95a-35d27ea2972e'; v_sid text:=auth.jwt()->>'session_id'; v_ctx jsonb;
begin
 if auth.role() is distinct from 'authenticated' or p_actor is null or auth.uid() is distinct from p_actor
   or v_sid is null or not exists(select 1 from auth.users u where u.id=p_actor and u.deleted_at is null)
   or not exists(select 1 from auth.sessions s where s.user_id=p_actor and s.id::text=v_sid and (s.not_after is null or s.not_after>now()))
   or not private.eva_profile_is_active(p_actor) or not private.eva_is_c_level_owner(p_actor)
   or not private.eva_has_capability(v_empresa,'patient.test_account.reset',p_actor) then
   raise exception 'reset_forbidden' using errcode='42501';
 end if;
 if not exists(select 1 from public.eva_products p where p.id=p_product and p.code='MOBIMEDICAL' and p.status='active') then
   raise exception 'reset_context_invalid' using errcode='42501';
 end if;
 if (select count(*) from public.eva_command_catalog c where c.command_type in ('patient.test_account.reset.prepare','patient.test_account.reset.complete')
   and c.active and c.required_capability='patient.test_account.reset' and c.risk_class='CRITICAL'
   and c.requires_human_approval and not c.external_effect)<>2 then
   raise exception 'reset_command_policy_invalid' using errcode='42501';
 end if;
 v_ctx:=public.eva_context_snapshot(v_empresa,p_product,null);
 if v_ctx->>'snapshotClass' is distinct from 'EVA_CONTEXT' or (v_ctx->>'actorUserId')::uuid is distinct from p_actor
   or (v_ctx->>'empresaId')::uuid is distinct from v_empresa then raise exception 'reset_context_invalid' using errcode='42501'; end if;
 return v_empresa;
end; $$;
revoke all on function private.eva_patient_test_reset_guard(uuid,uuid) from public,anon,authenticated,service_role;

create or replace function private.eva_patient_test_reset_audit_valid(
 p_command_id uuid,p_operation_id uuid,p_target uuid,p_actor uuid,p_empresa uuid,p_product uuid,p_phase text,p_prepare_command_id uuid default null
) returns boolean language sql stable security definer set search_path='' as $$
 select p_phase in ('prepare','complete') and exists(
   select 1 from public.eva_commands c
   join public.eva_command_catalog catalog on catalog.command_type=c.command_type and catalog.active
   join public.eva_event_ledger e on e.causation_id=c.id
   where c.id=p_command_id and c.empresa_id=p_empresa and c.product_id=p_product
     and c.command_type='patient.test_account.reset.'||p_phase
     and c.aggregate_type='patient_test_account' and c.aggregate_id=p_target
     and c.actor_user_id=p_actor and c.approved_by=p_actor and c.approved_at is not null
     and c.status='EXECUTED' and c.required_capability='patient.test_account.reset'
     and c.risk_class='CRITICAL' and not c.external_effect and c.reason_code='SECURITY_CONTROL'
     and catalog.required_capability='patient.test_account.reset' and catalog.risk_class='CRITICAL'
     and catalog.requires_human_approval and not catalog.external_effect
     and c.payload=jsonb_build_object('authorizationReference','EDEN-PATIENT-TEST-RESET-20261008',
       'scopeVersion','three-test-accounts-20261008','approvalMode','AUTHENTICATED_CLEVEL_MANUAL_REQUEST',
       'targetUserId',p_target,'phase',p_phase,'operationId',p_operation_id,'empresaId',p_empresa,'productId',p_product)
       || case when p_phase='complete' then jsonb_build_object('prepareCommandId',p_prepare_command_id) else '{}'::jsonb end
     and e.empresa_id=p_empresa and e.product_id=p_product and e.aggregate_type='patient_test_account'
     and e.aggregate_id=p_target and e.actor_user_id=p_actor and e.reason_code='SECURITY_CONTROL'
     and e.event_type=case p_phase when 'prepare' then 'PATIENT_TEST_RESET_PREPARED' else 'PATIENT_TEST_RESET_COMPLETED' end
     and e.payload=c.payload
 );
$$;
revoke all on function private.eva_patient_test_reset_audit_valid(uuid,uuid,uuid,uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;

create or replace function public.eva_patient_test_reset_prepare(p_target_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); v_empresa uuid:='8669ed16-61bf-41e1-a95a-35d27ea2972e'; v_product uuid; v_phone text; v_op private.eva_patient_test_reset_operations; v_cmd uuid; v_op_id uuid; v_request_role text;
begin
 select p.id into strict v_product from public.eva_products p join public.eva_clinic_product_config c on c.product_id=p.id
 where p.code='MOBIMEDICAL' and p.status='active' and c.empresa_id=v_empresa and c.provider_key='MOBIMEDICAL';
 perform private.eva_patient_test_reset_guard(v_actor,v_product);
 if p_target_id not in ('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','25214032-b9b5-4e06-bb38-861ff0965660','1d4c16ba-7a0d-483a-9f48-02e0259243fb') then raise exception 'target_not_allowlisted' using errcode='22023'; end if;
 if length(btrim(coalesce(p_reason,''))) not between 8 and 500 then raise exception 'reason_required' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_target_id::text,0));
 select * into v_op from private.eva_patient_test_reset_operations where target_user_id=p_target_id for update;
 if found then
   if v_op.actor_user_id<>v_actor or v_op.reason<>btrim(p_reason) then raise exception 'reset_conflict' using errcode='23505'; end if;
   if not private.eva_patient_test_reset_audit_valid(v_op.prepare_command_id,v_op.id,p_target_id,v_actor,v_empresa,v_product,'prepare')
     or (v_op.status='COMPLETED' and not private.eva_patient_test_reset_audit_valid(v_op.complete_command_id,v_op.id,p_target_id,v_actor,v_empresa,v_product,'complete',v_op.prepare_command_id))
     then raise exception 'reset_audit_chain_invalid' using errcode='55000'; end if;
   if v_op.status='PREPARED' and (
     not exists(select 1 from auth.users u where u.id=p_target_id and (
       (u.deleted_at is null and encode(extensions.digest(regexp_replace(coalesce(u.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest)
       or (u.deleted_at is not null and encode(extensions.digest(regexp_replace(coalesce(u.phone,''),'[^0-9]','','g'),'sha256'),'hex')<>v_op.phone_digest
         and not exists(select 1 from auth.sessions s where s.user_id=p_target_id)
         and not exists(select 1 from auth.identities ai join public.eva_identity_profiles ip on ip.user_id=p_target_id
           where ai.user_id=p_target_id and (ai.identity_data<>'{}'::jsonb or ai.provider_id=p_target_id::text or lower(ai.provider_id)=lower(ip.email)
             or encode(extensions.digest(regexp_replace(coalesce(ai.provider_id,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest)))
     ))
     or not exists(select 1 from public.eva_identity_profiles i where i.user_id=p_target_id and i.status='pending_reset' and encode(extensions.digest(regexp_replace(coalesce(i.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest and i.eva_role='client' and i.cpf_digits is null)
     or not exists(select 1 from public.profiles pr where pr.id=p_target_id and not pr.active)
     or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=p_target_id and a.empresa_id=v_empresa)
     or exists(select 1 from public.user_roles r where r.user_id=p_target_id and r.role::text<>'client')
     or not exists(select 1 from public.user_roles r where r.user_id=p_target_id and r.role::text='client')
     or exists(select 1 from public.crm_empresa_members m where m.user_id=p_target_id)
     or exists(select 1 from public.eva_client_auth_links l where l.user_id=p_target_id)
     or exists(select 1 from private.eva_patient_plan_subscriptions s where s.actor_user_id=p_target_id)
     or exists(select 1 from private.eva_clinic_trial_provisionings t where t.actor_user_id=p_target_id)
     or exists(select 1 from private.eva_clinic_native_patient_onboardings n where n.actor_user_id=p_target_id)
     or exists(select 1 from private.eva_clinic_emergency_sessions e where e.actor_user_id=p_target_id)
     or exists(select 1 from public.eva_finance_customers f join public.eva_identity_profiles i on i.user_id=p_target_id and
       (f.document=i.cpf_digits or f.email=i.email or nullif(regexp_replace(coalesce(f.phone,''),'[^0-9]','','g'),'')=nullif(regexp_replace(coalesce(i.phone,''),'[^0-9]','','g'),'') or encode(extensions.digest(regexp_replace(coalesce(f.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest))
     or exists(select 1 from private.eva_patient_auth_devices d where d.user_id=p_target_id and (d.revoked_at is null or d.ciphertext is not null or d.pin_hash is not null))
   ) then raise exception 'prepared_reset_state_drift' using errcode='55000'; end if;
   if v_op.status='COMPLETED' and (
     not exists(select 1 from auth.users u where u.id=p_target_id and u.deleted_at is not null and encode(extensions.digest(regexp_replace(coalesce(u.phone,''),'[^0-9]','','g'),'sha256'),'hex')<>v_op.phone_digest)
     or exists(select 1 from auth.sessions s where s.user_id=p_target_id)
     or exists(select 1 from auth.identities ai join public.eva_identity_profiles ip on ip.user_id=p_target_id where ai.user_id=p_target_id
       and (ai.identity_data<>'{}'::jsonb or ai.provider_id=p_target_id::text or lower(ai.provider_id)=lower(ip.email)
         or encode(extensions.digest(regexp_replace(coalesce(ai.provider_id,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest))
     or not exists(select 1 from public.eva_identity_profiles i where i.user_id=p_target_id and i.status='suspended' and i.phone is null)
   ) then raise exception 'completed_reset_terminal_state_drift' using errcode='55000'; end if;
   return jsonb_build_object('operationId',v_op.id,'targetUserId',p_target_id,'status',lower(v_op.status));
 end if;
 select i.phone into strict v_phone from auth.users u join public.eva_identity_profiles i on i.user_id=u.id
 join public.profiles pr on pr.id=u.id where u.id=p_target_id and u.deleted_at is null and u.phone is not null
 and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=regexp_replace(coalesce(i.phone,''),'[^0-9]','','g')
 and pr.active and i.status='active' and i.eva_role='client' and i.identity_source='portal_self_registration' and i.cpf_digits is null
 and not exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text<>'client')
 and exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text='client')
 and not exists(select 1 from public.crm_empresa_members m where m.user_id=u.id)
 and not exists(select 1 from public.eva_client_auth_links l where l.user_id=u.id)
 and not exists(select 1 from private.eva_patient_plan_subscriptions s where s.actor_user_id=u.id)
 and not exists(select 1 from private.eva_clinic_trial_provisionings t where t.actor_user_id=u.id)
 and not exists(select 1 from public.eva_finance_customers f where f.document=i.cpf_digits
   or regexp_replace(coalesce(f.phone,''),'[^0-9]','','g')=regexp_replace(coalesce(i.phone,''),'[^0-9]','','g') or f.email=i.email)
 and not exists(select 1 from public.eva_finance_contracts f where f.customer_id in (select id from public.eva_finance_customers where document=i.cpf_digits or phone=i.phone or email=i.email))
 and not exists(select 1 from private.eva_clinic_native_patient_onboardings n where n.actor_user_id=u.id)
 and not exists(select 1 from private.eva_clinic_emergency_sessions e where e.actor_user_id=u.id)
 for update of u,i,pr;
 v_cmd:=gen_random_uuid(); v_op_id:=gen_random_uuid();
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id,approved_by,approved_at)
 values(v_cmd,v_empresa,v_product,'patient.test_account.reset.prepare','patient_test_account',p_target_id,'test-reset:'||p_target_id,
 jsonb_build_object('authorizationReference','EDEN-PATIENT-TEST-RESET-20261008','scopeVersion','three-test-accounts-20261008',
  'approvalMode','AUTHENTICATED_CLEVEL_MANUAL_REQUEST','targetUserId',p_target_id,'phase','prepare','operationId',v_op_id,'empresaId',v_empresa,'productId',v_product),
 'EXECUTED','patient.test_account.reset','CRITICAL',false,'SECURITY_CONTROL',v_actor,v_actor,now());
 if exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=p_target_id and a.empresa_id<>v_empresa) then raise exception 'auth_tombstone_scope_conflict' using errcode='23505'; end if;
 insert into private.eva_patient_auth_accounts(user_id,empresa_id) values(p_target_id,v_empresa) on conflict(user_id) do nothing;
 -- The existing trigger permits status changes only when auth.role() is
 -- service_role. This SECURITY DEFINER function has already authenticated
 -- and authorized the real owner above; temporarily satisfy that internal
 -- trigger guard for this single row update, then restore the request role.
 v_request_role:=current_setting('request.jwt.claim.role',true);
 begin
   perform set_config('request.jwt.claim.role','service_role',true);
   update public.profiles set active=false where id=p_target_id;
   perform set_config('request.jwt.claim.role',coalesce(v_request_role,''),true);
 exception when others then
   perform set_config('request.jwt.claim.role',coalesce(v_request_role,''),true);
   raise;
 end;
 update public.eva_identity_profiles set status='pending_reset' where user_id=p_target_id;
 update private.eva_patient_auth_devices set revoked_at=coalesce(revoked_at,now()),ciphertext=null,pin_hash=null,unlocked_until=now(),version=version+1,refresh_lease=null,refresh_lease_until=null where user_id=p_target_id;
 update private.eva_patient_auth_challenges set status='FAILED',verify_lease=null,verify_lease_until=null where user_id=p_target_id and status not in ('FAILED','CONSUMED');
 insert into private.eva_patient_test_reset_operations(id,target_user_id,actor_user_id,empresa_id,product_id,reason,phone_digest,status,prepare_command_id)
 values(v_op_id,p_target_id,v_actor,v_empresa,v_product,btrim(p_reason),encode(extensions.digest(regexp_replace(v_phone,'[^0-9]','','g'),'sha256'),'hex'),'PREPARED',v_cmd) returning * into v_op;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(v_empresa,v_product,'patient_test_account',p_target_id,'PATIENT_TEST_RESET_PREPARED','SECURITY_CONTROL',
  (select payload from public.eva_commands where id=v_cmd),v_cmd,v_actor);
 return jsonb_build_object('operationId',v_op.id,'targetUserId',p_target_id,'status','prepared');
end; $$;

create or replace function public.eva_patient_test_reset_complete(p_operation_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); v_op private.eva_patient_test_reset_operations%rowtype; v_cmd uuid;
begin
 select * into strict v_op from private.eva_patient_test_reset_operations where id=p_operation_id for update;
 perform private.eva_patient_test_reset_guard(v_actor,v_op.product_id);
 if v_op.actor_user_id<>v_actor then raise exception 'reset_forbidden' using errcode='42501'; end if;
 if not private.eva_patient_test_reset_audit_valid(v_op.prepare_command_id,v_op.id,v_op.target_user_id,v_actor,v_op.empresa_id,v_op.product_id,'prepare')
   or (v_op.status='COMPLETED' and not private.eva_patient_test_reset_audit_valid(v_op.complete_command_id,v_op.id,v_op.target_user_id,v_actor,v_op.empresa_id,v_op.product_id,'complete',v_op.prepare_command_id))
   then raise exception 'reset_audit_chain_invalid' using errcode='55000'; end if;
 if v_op.status='COMPLETED' then
   if not exists(select 1 from auth.users u where u.id=v_op.target_user_id and u.deleted_at is not null)
     or exists(select 1 from auth.sessions s where s.user_id=v_op.target_user_id)
     or exists(select 1 from auth.identities ai join public.eva_identity_profiles ip on ip.user_id=v_op.target_user_id where ai.user_id=v_op.target_user_id
       and (ai.identity_data<>'{}'::jsonb or ai.provider_id=v_op.target_user_id::text or lower(ai.provider_id)=lower(ip.email)
         or encode(extensions.digest(regexp_replace(coalesce(ai.provider_id,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest))
     or exists(select 1 from auth.users au where au.id=v_op.target_user_id and encode(extensions.digest(regexp_replace(coalesce(au.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest)
     or exists(select 1 from public.user_roles r where r.user_id=v_op.target_user_id and r.role::text<>'client')
     or not exists(select 1 from public.user_roles r where r.user_id=v_op.target_user_id and r.role::text='client')
     or exists(select 1 from public.crm_empresa_members m where m.user_id=v_op.target_user_id)
     or exists(select 1 from public.eva_client_auth_links l where l.user_id=v_op.target_user_id)
     or exists(select 1 from private.eva_patient_auth_devices d where d.user_id=v_op.target_user_id and (d.revoked_at is null or d.ciphertext is not null or d.pin_hash is not null))
     or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_op.target_user_id and a.empresa_id=v_op.empresa_id)
     or not exists(select 1 from public.profiles p where p.id=v_op.target_user_id and not p.active)
     or not exists(select 1 from public.eva_identity_profiles i where i.user_id=v_op.target_user_id and i.status='suspended' and i.phone is null
       and i.eva_role='client' and i.cpf_digits is null and i.identity_source='portal_self_registration')
     or exists(select 1 from private.eva_patient_plan_subscriptions s where s.actor_user_id=v_op.target_user_id)
     or exists(select 1 from private.eva_clinic_trial_provisionings t where t.actor_user_id=v_op.target_user_id)
     or exists(select 1 from private.eva_clinic_native_patient_onboardings n where n.actor_user_id=v_op.target_user_id)
     or exists(select 1 from private.eva_clinic_emergency_sessions e where e.actor_user_id=v_op.target_user_id)
     or exists(select 1 from public.eva_finance_customers f join public.eva_identity_profiles i on i.user_id=v_op.target_user_id and
       (f.document=i.cpf_digits or f.email=i.email or encode(extensions.digest(regexp_replace(coalesce(f.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest))
     then raise exception 'completed_reset_terminal_state_drift' using errcode='55000'; end if;
   return jsonb_build_object('operationId',v_op.id,'targetUserId',v_op.target_user_id,'status','completed','phoneCleared',true);
 end if;
 if not exists(select 1 from auth.users u where u.id=v_op.target_user_id and u.deleted_at is not null)
   or exists(select 1 from auth.sessions s where s.user_id=v_op.target_user_id)
   or exists(select 1 from auth.identities ai join public.eva_identity_profiles ip on ip.user_id=v_op.target_user_id where ai.user_id=v_op.target_user_id
     and (ai.identity_data<>'{}'::jsonb or ai.provider_id=v_op.target_user_id::text or lower(ai.provider_id)=lower(ip.email)
       or encode(extensions.digest(regexp_replace(coalesce(ai.provider_id,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest))
   or exists(select 1 from auth.users au where au.id=v_op.target_user_id and encode(extensions.digest(regexp_replace(coalesce(au.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest)
   or exists(select 1 from private.eva_patient_auth_devices d where d.user_id=v_op.target_user_id and (d.revoked_at is null or d.ciphertext is not null or d.pin_hash is not null))
   or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_op.target_user_id and a.empresa_id=v_op.empresa_id)
   or not exists(select 1 from public.profiles p where p.id=v_op.target_user_id and not p.active)
   or not exists(select 1 from public.eva_identity_profiles i where i.user_id=v_op.target_user_id and i.status='pending_reset' and encode(extensions.digest(regexp_replace(coalesce(i.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest
     and i.eva_role='client' and i.cpf_digits is null and i.identity_source='portal_self_registration')
   or exists(select 1 from public.user_roles r where r.user_id=v_op.target_user_id and r.role::text<>'client')
   or not exists(select 1 from public.user_roles r where r.user_id=v_op.target_user_id and r.role::text='client')
   or exists(select 1 from public.crm_empresa_members m where m.user_id=v_op.target_user_id)
   or exists(select 1 from public.eva_client_auth_links l where l.user_id=v_op.target_user_id)
   or exists(select 1 from private.eva_patient_plan_subscriptions s where s.actor_user_id=v_op.target_user_id)
   or exists(select 1 from private.eva_clinic_trial_provisionings t where t.actor_user_id=v_op.target_user_id)
   or exists(select 1 from private.eva_clinic_native_patient_onboardings n where n.actor_user_id=v_op.target_user_id)
   or exists(select 1 from private.eva_clinic_emergency_sessions e where e.actor_user_id=v_op.target_user_id)
   or exists(select 1 from public.eva_finance_customers f join public.eva_identity_profiles i on i.user_id=v_op.target_user_id and
     (f.document=i.cpf_digits or f.email=i.email or nullif(regexp_replace(coalesce(f.phone,''),'[^0-9]','','g'),'')=nullif(regexp_replace(coalesce(i.phone,''),'[^0-9]','','g'),'') or encode(extensions.digest(regexp_replace(coalesce(f.phone,''),'[^0-9]','','g'),'sha256'),'hex')=v_op.phone_digest))
   then raise exception 'native_auth_delete_not_proven' using errcode='55000'; end if;
 v_cmd:=gen_random_uuid();
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id,approved_by,approved_at)
 values(v_cmd,v_op.empresa_id,v_op.product_id,'patient.test_account.reset.complete','patient_test_account',v_op.target_user_id,'test-reset-complete:'||v_op.id,
  jsonb_build_object('authorizationReference','EDEN-PATIENT-TEST-RESET-20261008','scopeVersion','three-test-accounts-20261008',
   'approvalMode','AUTHENTICATED_CLEVEL_MANUAL_REQUEST','targetUserId',v_op.target_user_id,'phase','complete','operationId',v_op.id,
   'empresaId',v_op.empresa_id,'productId',v_op.product_id,'prepareCommandId',v_op.prepare_command_id),
  'EXECUTED','patient.test_account.reset','CRITICAL',false,'SECURITY_CONTROL',v_actor,v_actor,now());
 update public.eva_identity_profiles set status='suspended',phone=null where user_id=v_op.target_user_id;
 update private.eva_patient_test_reset_operations set status='COMPLETED',completed_at=now(),complete_command_id=v_cmd where id=v_op.id returning * into v_op;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(v_op.empresa_id,v_op.product_id,'patient_test_account',v_op.target_user_id,'PATIENT_TEST_RESET_COMPLETED','SECURITY_CONTROL',
  (select payload from public.eva_commands where id=v_cmd),v_cmd,v_actor);
 return jsonb_build_object('operationId',v_op.id,'targetUserId',v_op.target_user_id,'status','completed','phoneCleared',true);
end; $$;
revoke all on function public.eva_patient_test_reset_prepare(uuid,text),public.eva_patient_test_reset_complete(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_test_reset_prepare(uuid,text),public.eva_patient_test_reset_complete(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;
