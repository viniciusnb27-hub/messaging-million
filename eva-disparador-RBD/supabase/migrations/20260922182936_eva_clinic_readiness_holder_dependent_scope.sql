-- A holder's authenticated CLIENT link authorizes their active household
-- relationship. A dependent does not need a second login just to be selected
-- by that holder. Keep the readiness scope identical to the health snapshot
-- scope; never use company membership as a patient-family authorization path.
begin;

create or replace function public.eva_clinic_patient_readiness(
  p_empresa_id uuid,
  p_product_id uuid,
  p_beneficiary_client_id uuid default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_actor_client uuid;
  v_beneficiary uuid;
  v_access_role text := 'HOLDER';
  v_link boolean := false;
  v_identity boolean := false;
  v_verified boolean := false;
  v_config boolean := false;
  v_trial boolean := false;
  v_paid boolean := false;
  v_session text;
  v_status text;
  v_member boolean := false;
begin
  if v_actor is null
    or not coalesce(private.eva_profile_is_active(v_actor), false)
    or not exists (
      select 1
      from public.crm_empresas empresa
      where empresa.id = p_empresa_id and empresa.active
    )
    or not exists (
      select 1
      from public.eva_products product
      where product.id = p_product_id
        and product.code = 'MOBIMEDICAL'
        and product.status = 'active'
    ) then
    raise exception 'Clinical access denied' using errcode = '42501';
  end if;

  v_actor_client := private.eva_current_client_id(p_empresa_id, v_actor);
  v_member := coalesce(private.eva_can_access_single_eva_context(p_empresa_id, v_actor), false);
  -- Keep the prior tenant-entry gate: an active profile with neither a
  -- canonical patient link nor an authorized company context cannot probe a
  -- tenant's readiness state. Membership never makes authLinked true.
  if v_actor_client is null and not v_member then
    raise exception 'Clinical access denied' using errcode = '42501';
  end if;
  if exists (
    select 1
    from public.eva_client_relationships relationship
    where relationship.empresa_id = p_empresa_id
      and relationship.product_id = p_product_id
      and relationship.beneficiary_client_id = v_actor_client
      and relationship.responsible_client_id <> v_actor_client
      and relationship.relationship_type in ('DEPENDENT', 'BENEFICIARY', 'GUARDIAN')
      and relationship.status = 'ACTIVE'
      and relationship.valid_from <= now()
      and (relationship.valid_until is null or relationship.valid_until >= now())
  ) then
    v_access_role := 'DEPENDENT';
  end if;

  if private.eva_has_capability(p_empresa_id, 'org.manage', v_actor)
    and p_beneficiary_client_id is not null then
    v_beneficiary := p_beneficiary_client_id;
  else
    v_beneficiary := coalesce(p_beneficiary_client_id, v_actor_client);
    -- No selected beneficiary and no link is a neutral onboarding state. A
    -- supplied beneficiary, however, must pass the same exact-self or active
    -- household-entitlement predicate used by the health snapshot.
    if v_beneficiary is not null
      and (
        not exists (
          select 1
          from public.crm_leads lead
          where lead.empresa_id = p_empresa_id and lead.id = v_beneficiary
        )
        or (
          not private.eva_clinic_exact_self_actor(p_empresa_id, v_beneficiary, v_actor)
          and not private.eva_can_operate_beneficiary(
            p_empresa_id, p_product_id, v_beneficiary, v_actor
          )
        )
      ) then
      raise exception 'Clinical access denied' using errcode = '42501';
    end if;
  end if;

  -- A dependent may only inspect their own readiness, even if a malformed
  -- relationship graph or a privileged context would otherwise suggest a
  -- different beneficiary.
  if v_access_role = 'DEPENDENT' and v_beneficiary is distinct from v_actor_client then
    raise exception 'Clinical access denied' using errcode = '42501';
  end if;

  select exists (
    select 1
    from public.eva_client_auth_links link
    where link.empresa_id = p_empresa_id
      and link.client_id = v_actor_client
      and link.user_id = v_actor
      and link.status = 'ACTIVE'
  ) into v_link;
  select exists (
    select 1
    from public.eva_identity_profiles identity
    where identity.user_id = v_actor
      and identity.status = 'active'
      and private.eva_clinic_valid_cpf(identity.cpf_digits)
  ) into v_identity;
  v_verified := private.eva_clinic_document_for_scope(
    p_empresa_id, p_product_id, v_beneficiary
  ) is not null;
  select not exists (
    select 1
    from private.eva_clinic_emergency_sessions session
    where session.empresa_id = p_empresa_id
      and session.product_id = p_product_id
      and session.beneficiary_client_id = v_beneficiary
      and session.access_kind = 'TRIAL'
  ) into v_trial;
  select session.status into v_session
  from private.eva_clinic_emergency_sessions session
  where session.empresa_id = p_empresa_id
    and session.product_id = p_product_id
    and session.beneficiary_client_id = v_beneficiary
    and session.status in ('COMMIT_PENDING', 'ACTIVE', 'UNKNOWN')
  order by session.created_at desc
  limit 1;
  select exists (
    select 1
    from public.eva_clinic_entitlements entitlement
    join private.eva_clinic_received_entitlements receipt
      on receipt.entitlement_id = entitlement.id
    where entitlement.empresa_id = p_empresa_id
      and entitlement.product_id = p_product_id
      and entitlement.client_id = v_beneficiary
      and entitlement.entitlement_type = 'PA'
      and entitlement.status = 'ACTIVE'
      and entitlement.valid_from <= now()
      and (entitlement.valid_until is null or entitlement.valid_until >= now())
      and (entitlement.remaining_uses is null or entitlement.remaining_uses > 0)
  ) into v_paid;
  select exists (
    select 1
    from public.eva_clinic_product_config config
    join public.agents agent
      on agent.id = config.default_agent_id and agent.empresa_id = config.empresa_id
    where config.empresa_id = p_empresa_id
      and config.product_id = p_product_id
      and config.provider_key = 'MOBIMEDICAL'
      and config.enabled
      and config.effect_mode = 'ACTIVE'
      and config.base_url is not null
  ) into v_config;

  v_status := case
    when not v_link then 'AUTH_LINK_REQUIRED'
    when not v_identity then 'IDENTITY_REQUIRED'
    when not v_verified then 'PROVIDER_VERIFICATION_REQUIRED'
    when not v_config then 'PROVIDER_NOT_READY'
    when v_session in ('COMMIT_PENDING', 'UNKNOWN') then 'RECONCILIATION_PENDING'
    when not v_trial and not v_paid and v_session is distinct from 'ACTIVE' then 'PAYMENT_REQUIRED'
    else 'READY_TO_REQUEST'
  end;

  return jsonb_build_object(
    'status', v_status,
    'beneficiaryClientId', v_beneficiary,
    'authLinked', v_link,
    'identityPresent', v_identity,
    'providerVerified', v_verified,
    'providerConfigured', v_config,
    'trialAvailable', v_trial,
    'paidBenefitRecorded', v_paid,
    'sessionStatus', v_session,
    'canRequest', v_status = 'READY_TO_REQUEST',
    'eligibilityConfirmed', false,
    'externalEffects', false,
    'generatedAt', now()
  );
end;
$$;

revoke all on function public.eva_clinic_patient_readiness(uuid, uuid, uuid)
  from public, anon;
grant execute on function public.eva_clinic_patient_readiness(uuid, uuid, uuid)
  to authenticated;

commit;
