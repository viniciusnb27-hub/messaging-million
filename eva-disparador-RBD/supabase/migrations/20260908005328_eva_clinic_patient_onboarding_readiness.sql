-- Informational preflight only. Session claim remains the final authority.
-- No identity, provider binding, patient, benefit, payment or session is created.
begin;

create or replace function public.eva_clinic_patient_readiness(
  p_empresa_id uuid, p_product_id uuid, p_beneficiary_client_id uuid default null
) returns jsonb language plpgsql stable security definer set search_path = pg_catalog
as $$
declare
  v_actor uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_client uuid;
  v_link boolean := false;
  v_identity boolean := false;
  v_verified boolean := false;
  v_config boolean := false;
  v_trial boolean := false;
  v_paid boolean := false;
  v_session text;
  v_status text;
begin
  if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor), false)
    or not coalesce(private.eva_can_access_single_eva_context(p_empresa_id, v_actor), false) then
    raise exception 'Clinical access denied' using errcode = '42501';
  end if;
  if not exists(select 1 from public.eva_products where id=p_product_id
    and code='MOBIMEDICAL' and status='active') then
    raise exception 'Clinical product unavailable' using errcode = '42501';
  end if;
  v_client := coalesce(p_beneficiary_client_id, private.eva_current_client_id(p_empresa_id,v_actor));
  if v_client is not null and not coalesce(private.eva_clinic_emergency_actor_allowed(
    p_empresa_id,p_product_id,v_client,v_actor),false) then
    raise exception 'Clinical access denied' using errcode = '42501';
  end if;
  if v_client is not null then
    select exists(select 1 from public.eva_client_auth_links where empresa_id=p_empresa_id
      and client_id=v_client and status='ACTIVE') into v_link;
    select exists(select 1 from public.eva_client_auth_links l
      join public.eva_identity_profiles i on i.user_id=l.user_id
      where l.empresa_id=p_empresa_id and l.client_id=v_client and l.status='ACTIVE'
        and i.status='active' and i.cpf_digits ~ '^[0-9]{11}$'
        and i.cpf_digits !~ '^([0-9])\1{10}$') into v_identity;
    v_verified := private.eva_clinic_document_for_scope(p_empresa_id,p_product_id,v_client) is not null;
    select not exists(select 1 from private.eva_clinic_emergency_sessions
      where empresa_id=p_empresa_id and product_id=p_product_id
        and beneficiary_client_id=v_client and access_kind='TRIAL') into v_trial;
    select status into v_session from private.eva_clinic_emergency_sessions
      where empresa_id=p_empresa_id and product_id=p_product_id
        and beneficiary_client_id=v_client and status in ('COMMIT_PENDING','ACTIVE','UNKNOWN')
      order by created_at desc limit 1;
    -- A recorded benefit is not a new payment or final eligibility assertion.
    select exists(select 1 from public.eva_clinic_entitlements e
      join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id
      where e.empresa_id=p_empresa_id and e.product_id=p_product_id and e.client_id=v_client
        and e.entitlement_type='PA' and e.status='ACTIVE' and e.valid_from<=now()
        and (e.valid_until is null or e.valid_until>=now())
        and (e.remaining_uses is null or e.remaining_uses>0)) into v_paid;
  end if;
  select exists(select 1 from public.eva_clinic_product_config c
    join public.agents a on a.id=c.default_agent_id and a.empresa_id=c.empresa_id
    where c.empresa_id=p_empresa_id and c.product_id=p_product_id
      and c.provider_key='MOBIMEDICAL' and c.enabled and c.effect_mode='ACTIVE'
      and c.base_url is not null) into v_config;
  v_status := case
    when not v_link then 'AUTH_LINK_REQUIRED'
    when not v_identity then 'IDENTITY_REQUIRED'
    when not v_verified then 'PROVIDER_VERIFICATION_REQUIRED'
    when not v_config then 'PROVIDER_NOT_READY'
    when v_session in ('COMMIT_PENDING','UNKNOWN') then 'RECONCILIATION_PENDING'
    when not v_trial and not v_paid and v_session is distinct from 'ACTIVE' then 'PAYMENT_REQUIRED'
    else 'READY_TO_REQUEST' end;
  return jsonb_build_object('status',v_status,'beneficiaryClientId',v_client,
    'authLinked',v_link,'identityPresent',v_identity,'providerVerified',v_verified,
    'providerConfigured',v_config,'trialAvailable',v_trial,'paidBenefitRecorded',v_paid,
    'sessionStatus',v_session,'canRequest',v_status='READY_TO_REQUEST',
    'eligibilityConfirmed',false,'externalEffects',false,'generatedAt',now());
end;
$$;
revoke all on function public.eva_clinic_patient_readiness(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_patient_readiness(uuid,uuid,uuid) to authenticated;

create or replace function public.eva_clinic_onboarding_summary(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_product uuid; v_links bigint; v_verified bigint; v_ready bigint;
begin
  if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false)
    or not coalesce(private.eva_can_access_single_eva_context(p_empresa_id,v_actor),false)
    or not coalesce(private.eva_has_capability(p_empresa_id,'org.manage',v_actor),false) then
    raise exception 'Clinic admin access denied' using errcode='42501';
  end if;
  select id into v_product from public.eva_products where code='MOBIMEDICAL' and status='active';
  select count(*) into v_links from public.eva_client_auth_links
    where empresa_id=p_empresa_id and status='ACTIVE';
  select count(*) into v_verified from public.eva_clinic_provider_bindings
    where empresa_id=p_empresa_id and product_id=v_product and provider_key='MOBIMEDICAL'
      and status='ACTIVE' and last_verified_at is not null;
  select count(*) into v_ready from public.eva_client_auth_links l
    where l.empresa_id=p_empresa_id and l.status='ACTIVE'
      and private.eva_clinic_document_for_scope(p_empresa_id,v_product,l.client_id) is not null;
  return jsonb_build_object('authLinkedClients',v_links,'verifiedProviderBindings',v_verified,
    'identityReadyClients',v_ready,'externalEffects',false,'generatedAt',now());
end;
$$;
revoke all on function public.eva_clinic_onboarding_summary(uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_onboarding_summary(uuid) to authenticated;
commit;
