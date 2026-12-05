begin;

-- A pending separate-principal decision can clear the global phone/password
-- cutover blocker only for its exact roleless native candidate. Keep every
-- other pre-existing blocker visible and fail closed on stale or ambiguous
-- binding state.
create function private.eva_patient_auth_cutover_pending_bind_exception(p_user uuid)
returns boolean
language sql stable security definer set search_path='' as $$
  select coalesce((
    select
      u.phone_confirmed_at is not null
      and coalesce(u.encrypted_password,'')<>''
      and not exists(select 1 from public.user_roles r where r.user_id=u.id)
      and private.eva_patient_principal_candidate_clean(b.patient_auth_user_id,b.reviewed_registration_ids)
      and private.eva_patient_principal_target_valid(
        b.canonical_identity_user_id,b.patient_auth_user_id,b.empresa_id,b.client_id,b.product_id)
      and private.eva_patient_principal_fingerprint(
        b.canonical_identity_user_id,b.patient_auth_user_id,b.empresa_id,b.client_id)=b.decision_fingerprint
      and coalesce(private.eva_is_member(b.empresa_id,b.created_by),false)
      and coalesce(private.eva_has_capability(b.empresa_id,'org.manage',b.created_by),false)
      and ('org.manage'=any(private.eva_effective_capabilities(b.empresa_id,b.created_by))
        or '*'=any(private.eva_effective_capabilities(b.empresa_id,b.created_by))
        or coalesce(private.eva_is_active_single_owner(b.created_by),false))
      and coalesce(private.eva_command_actor_is_clevel(b.created_by),false)
      and exists(select 1 from public.profiles p join auth.users actor on actor.id=p.id
        where p.id=b.created_by and p.active and actor.deleted_at is null
          and not coalesce(actor.is_anonymous,false)
          and (actor.banned_until is null or actor.banned_until<=now()))
      and exists(select 1 from public.eva_command_catalog catalog
        where catalog.command_type='patient.principal.bind' and catalog.active
          and catalog.requires_human_approval and not catalog.external_effect
          and catalog.required_capability='org.manage' and catalog.risk_class='HIGH')
      and exists(select 1 from public.eva_commands cmd
        where cmd.id=b.decision_command_id and cmd.empresa_id=b.empresa_id and cmd.product_id=b.product_id
          and cmd.aggregate_type='PATIENT_PRINCIPAL' and cmd.aggregate_id=b.id
          and cmd.status='EXECUTED' and cmd.command_type='patient.principal.bind'
          and cmd.actor_user_id=b.created_by and cmd.reason_code='CLEVEL_DECISION'
          and cmd.result->>'status'='PENDING' and cmd.result->>'bindingId'=b.id::text
          and cmd.payload->>'canonicalUserId'=b.canonical_identity_user_id::text
          and cmd.payload->>'patientUserId'=b.patient_auth_user_id::text
          and cmd.payload->>'clientId'=b.client_id::text
          and cmd.payload->>'fingerprint'=b.decision_fingerprint
          and cmd.payload->'reviewedRegistrationIds'=to_jsonb(b.reviewed_registration_ids)
          and cmd.payload->>'reasonHash' ~ '^[0-9a-f]{64}$'
          and cmd.payload->>'samePersonConfirmed'='true'
          and ((b.created_by<>b.canonical_identity_user_id
              and b.created_by<>b.patient_auth_user_id
              and cmd.payload->>'approvalMode'='INDEPENDENT_CLEVEL')
            or (b.created_by=b.canonical_identity_user_id
              and b.created_by<>b.patient_auth_user_id
              and cmd.payload->>'approvalMode'='SELF_PATIENT_BINDING'
              and cmd.payload->>'policyVersion'='patient-self-binding-v1'
              and cmd.payload->>'selfApprovalReasonHash' ~ '^[0-9a-f]{64}$'
              and exists(select 1 from private.eva_patient_principal_policy policy
                where policy.policy_key='patient.principal.bind.self_approval'
                  and policy.version='patient-self-binding-v1' and policy.enabled))))
      and (select count(*) from auth.users blocker
        where blocker.phone_confirmed_at is not null and coalesce(blocker.encrypted_password,'')<>''
          and (not exists(select 1 from public.user_roles role_row
              where role_row.user_id=blocker.id and role_row.role::text='client')
            or exists(select 1 from public.user_roles role_row
              where role_row.user_id=blocker.id and role_row.role::text<>'client')))=1
    from auth.users u
    join private.eva_patient_principal_bindings b
      on b.patient_auth_user_id=u.id and b.status='PENDING'
    where u.id=p_user
      and (select count(*) from private.eva_patient_principal_bindings exact_binding
        where exact_binding.patient_auth_user_id=u.id and exact_binding.status='PENDING')=1
      and not exists(select 1 from private.eva_patient_principal_bindings competing
        where competing.id<>b.id
          and (competing.canonical_identity_user_id=b.canonical_identity_user_id
            or competing.patient_auth_user_id=b.patient_auth_user_id
            or competing.client_id=b.client_id))
  ),false);
$$;
revoke all on function private.eva_patient_auth_cutover_pending_bind_exception(uuid)
  from public,anon,authenticated,service_role;

-- Patch only the two exact global guard predicates in the original function
-- body reached through the registered-principal wrappers. The migration
-- aborts if upstream source drift changes either predicate or its occurrence.
do $$
declare
  v_signature regprocedure:='private.eva_patient_auth_command_pre_verified_identity(text,jsonb)'::regprocedure;
  v_definition text;
  v_patched_definition text;
  v_guard text:= $guard$and (not exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text='client') or exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text<>'client'))$guard$;
  v_replacement text;
  v_activation_lock text:= $activation_lock$perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:activation',0));$activation_lock$;
  v_ordered_locks text:= $ordered_locks$perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:activation',0));$ordered_locks$;
  v_hits integer;
begin
  if v_signature is null then raise exception 'patient_auth_cutover_source_missing'; end if;
  v_definition:=pg_get_functiondef(v_signature);
  v_hits:=(length(v_definition)-length(replace(v_definition,v_guard,'')))/length(v_guard);
  if v_hits<>2 then raise exception 'patient_auth_cutover_source_drift'; end if;
  v_replacement:=v_guard||' and not private.eva_patient_auth_cutover_pending_bind_exception(u.id)';
  v_patched_definition:=replace(v_definition,v_guard,v_replacement);
  v_hits:=(length(v_patched_definition)-length(replace(v_patched_definition,
    'and not private.eva_patient_auth_cutover_pending_bind_exception(u.id)','')))
    /length('and not private.eva_patient_auth_cutover_pending_bind_exception(u.id)');
  if v_hits<>2 then raise exception 'patient_auth_cutover_preflight_patch_incomplete'; end if;
  -- Serialize cutover against patient binding changes. Bind confirmation takes
  -- patient-auth:global first; preserving that order prevents activation from
  -- validating a stale binding snapshot.
  v_hits:=(length(v_patched_definition)-length(replace(v_patched_definition,v_activation_lock,'')))/length(v_activation_lock);
  if v_hits<>1 then raise exception 'patient_auth_cutover_activation_lock_source_drift'; end if;
  v_patched_definition:=replace(v_patched_definition,v_activation_lock,v_ordered_locks);
  -- Both the preflight count and the activate_cutover existence guard are in
  -- this body; require the same helper in both before installing the copy.
  execute v_patched_definition;
end;
$$;

comment on function private.eva_patient_auth_cutover_pending_bind_exception(uuid) is
  'True only for the sole global phone/password blocker with one current, exact, clean, authorized PENDING patient.principal.bind decision; does not activate or assign roles.';

-- Resolve the self-only target from the authenticated canonical identity.
-- Raw identifiers stay inside this revoked helper and the existing governed
-- confirmation command; the browser receives no CPF, UUID, or full phone.
create function private.eva_patient_principal_self_candidate(p_empresa uuid)
returns table(canonical_user uuid,patient_user uuid,client_id uuid,product_id uuid,
  reviewed_ids uuid[],expired_registration_count integer,phone_digits text,fingerprint text)
language plpgsql stable security definer set search_path='' as $$
declare
  v_canonical uuid:=auth.uid();
  v_identity_count integer;
  v_client_count integer;
  v_candidate_count integer;
  v_client uuid;
  v_product uuid;
  v_patient uuid;
  v_reviewed uuid[];
  v_expired integer;
  v_phone text;
begin
  if v_canonical is null then return; end if;
  v_product:=private.eva_patient_principal_assert(p_empresa);
  select count(*) into v_identity_count from public.eva_identity_profiles i
    where i.user_id=v_canonical and i.status='active';
  if v_identity_count<>1 then return; end if;
  select count(*),(array_agg(l.id order by l.id))[1] into v_client_count,v_client
    from public.eva_client_auth_links link
    join public.crm_leads l on l.id=link.client_id and l.empresa_id=link.empresa_id
    where link.user_id=v_canonical and link.empresa_id=p_empresa and link.status='ACTIVE';
  if v_client_count<>1 then return; end if;
  select private.eva_patient_principal_phone(i.phone) into v_phone
    from public.eva_identity_profiles i where i.user_id=v_canonical and i.status='active';
  if v_phone is null then return; end if;
  select count(*),(array_agg(u.id order by u.id))[1] into v_candidate_count,v_patient
    from auth.users u
    where u.id<>v_canonical
      and private.eva_patient_principal_phone(u.phone)=v_phone;
  if v_candidate_count<>1 then return; end if;
  if not exists(select 1 from auth.users u where u.id=v_patient
    and u.raw_app_meta_data->>'eva_patient_native_registration'='true'
    and exists(select 1 from private.eva_patient_registration_native n
      where n.user_id=u.id
        and n.challenge_id::text=u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id')) then
    return;
  end if;
  select array_agg(n.challenge_id order by n.challenge_id),count(*)::integer
    into v_reviewed,v_expired
    from private.eva_patient_registration_native n
    join private.eva_patient_self_registration_challenges c on c.id=n.challenge_id
    where n.user_id=v_patient and n.status='EXPIRED' and c.status='EXPIRED'
      and n.expires_at<=now() and c.expires_at<=now();
  if not private.eva_patient_principal_target_valid(v_canonical,v_patient,p_empresa,v_client,v_product)
    or not private.eva_patient_principal_candidate_clean(v_patient,v_reviewed) then return; end if;
  return query select v_canonical,v_patient,v_client,v_product,v_reviewed,coalesce(v_expired,0),v_phone,
    private.eva_patient_principal_fingerprint(v_canonical,v_patient,p_empresa,v_client);
end;
$$;
revoke all on function private.eva_patient_principal_self_candidate(uuid) from public,anon,authenticated,service_role;

create function public.eva_patient_principal_self_preview(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v record;
begin
  if auth.uid() is null or coalesce(auth.jwt()->>'role','')<>'authenticated' then
    raise exception 'patient_principal_access_denied' using errcode='42501';
  end if;
  select * into v from private.eva_patient_principal_self_candidate(p_empresa);
  if not found then
    return jsonb_build_object('available',false,'externalEffects',false);
  end if;
  return jsonb_build_object('available',true,'maskedPhoneSuffix','***'||right(v.phone_digits,4),
    'reviewedExpiredRegistrationCount',v.expired_registration_count,'fingerprint',v.fingerprint,
    'externalEffects',false);
end;
$$;
revoke all on function public.eva_patient_principal_self_preview(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_principal_self_preview(uuid) to authenticated;

create function public.eva_patient_principal_self_confirm(p_empresa uuid,p_expected_fingerprint text,
  p_same_person_confirmed boolean,p_reason text,p_self_approval_reason text,p_idempotency_key uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v record; v_receipt jsonb;
begin
  if auth.uid() is null or coalesce(auth.jwt()->>'role','')<>'authenticated' then
    raise exception 'patient_principal_access_denied' using errcode='42501';
  end if;
  if p_same_person_confirmed is distinct from true or p_idempotency_key is null
    or coalesce(p_expected_fingerprint,'') !~ '^[0-9a-f]{64}$'
    or length(btrim(coalesce(p_reason,''))) not between 15 and 500
    or length(btrim(coalesce(p_self_approval_reason,''))) not between 15 and 500 then
    raise exception 'patient_principal_confirmation_required' using errcode='22023';
  end if;
  select * into v from private.eva_patient_principal_self_candidate(p_empresa);
  if not found then raise exception 'patient_principal_review_required' using errcode='42501'; end if;
  if v.fingerprint is distinct from p_expected_fingerprint then
    raise exception 'patient_principal_preview_stale' using errcode='40001';
  end if;
  v_receipt:=public.eva_patient_principal_confirm(p_empresa,auth.uid(),v.patient_user,v.client_id,
    v.reviewed_ids,p_expected_fingerprint,true,p_reason,p_idempotency_key,true,p_self_approval_reason);
  if v_receipt->>'status'<>'PENDING' or v_receipt->>'externalEffects'<>'false' then
    raise exception 'patient_principal_confirmation_failed';
  end if;
  return jsonb_build_object('status','PENDING','externalEffects',false,'approvalMode','SELF_PATIENT_BINDING');
end;
$$;
revoke all on function public.eva_patient_principal_self_confirm(uuid,text,boolean,text,text,uuid) from public,anon,service_role;
grant execute on function public.eva_patient_principal_self_confirm(uuid,text,boolean,text,text,uuid) to authenticated;

notify pgrst,'reload schema';
commit;
