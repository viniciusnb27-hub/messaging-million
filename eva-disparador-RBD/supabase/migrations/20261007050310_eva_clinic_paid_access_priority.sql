-- Paid PA coverage takes priority over the one-time trial.
-- Forward-only: reuse the canonical receipt, beneficiary, claim and session ledger.
-- No patient, benefit, payment or provider activation is created by this migration.
begin;

-- Shared by preflight and atomic claim. A bare entitlement/relationship is not
-- payment evidence. Keep this helper private and executable only by its owner.
create or replace function private.eva_clinic_received_pa_entitlement_ids(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid
) returns setof uuid language sql stable security definer
set search_path=pg_catalog,public,private as $$
  select ent.id from public.eva_clinic_entitlements ent
    join private.eva_clinic_received_entitlements ce on ce.entitlement_id=ent.id
    join public.eva_finance_payments pay on pay.id=ce.payment_id
    join private.eva_finance_asaas_event_inbox inbox on inbox.id=ce.inbox_id
    where ent.empresa_id=p_empresa_id and ent.product_id=p_product_id and ent.client_id=p_beneficiary_client_id
      and ent.entitlement_type='PA' and ent.status='ACTIVE' and ent.valid_from<=now()
      and (ent.valid_until is null or ent.valid_until>=now()) and (ent.remaining_uses is null or ent.remaining_uses>0)
      and pay.empresa_id=p_empresa_id and pay.provider='asaas' and pay.status='confirmed'
      and inbox.empresa_id=p_empresa_id and inbox.normalized_event->>'eventType'='PAYMENT_RECEIVED'
      and inbox.normalized_event->>'paymentStatus'='RECEIVED'
      and inbox.normalized_event->>'paymentId'=pay.provider_payment_id
      and pay.raw_event_id=inbox.event_id
      and case when inbox.normalized_event->>'grossAmountCents' ~ '^[0-9]+$'
        then (inbox.normalized_event->>'grossAmountCents')::numeric=pay.amount_cents
        else false end
      and not exists(select 1 from private.eva_finance_asaas_event_inbox reversal
        where reversal.empresa_id=p_empresa_id and reversal.account_ref=inbox.account_ref
          and reversal.normalized_event->>'paymentId'=pay.provider_payment_id
          and reversal.normalized_event->>'category'='REVIEW_REQUIRED');
$$;
revoke all on function private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function public.eva_clinic_emergency_session_claim(
  p_actor_user_id uuid,p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_idempotency_key uuid
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private as $$
declare
  c public.eva_clinic_product_config;
  s private.eva_clinic_emergency_sessions;
  e public.eva_clinic_entitlements;
  v_cpf text; v_kind text; v_scope text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_idempotency_key is null or not coalesce(private.eva_clinic_emergency_actor_allowed(
    p_empresa_id,p_product_id,p_beneficiary_client_id,p_actor_user_id),false) then
    raise exception 'Clinical access denied' using errcode='42501';
  end if;
  select * into c from public.eva_clinic_product_config where empresa_id=p_empresa_id
    and product_id=p_product_id and provider_key='MOBIMEDICAL' for share;
  if c.id is null or c.enabled is not true or c.effect_mode is distinct from 'ACTIVE'
    or not exists(select 1 from public.agents a where a.id=c.default_agent_id and a.empresa_id=p_empresa_id) then
    return jsonb_build_object('outcome','DENIED','reason','clinic_provider_not_ready');
  end if;
  -- Only the beneficiary's own canonical Auth link supplies a document. No payer fallback.
  v_cpf:=private.eva_clinic_document_for_scope(p_empresa_id,p_product_id,p_beneficiary_client_id);
  if v_cpf is null then
    return jsonb_build_object('outcome','DENIED','reason','clinic_identity_not_ready');
  end if;
  v_scope:=p_empresa_id::text||':'||p_product_id::text||':'||p_beneficiary_client_id::text;
  perform pg_advisory_xact_lock(hashtextextended(v_scope,0));
  select * into s from private.eva_clinic_emergency_sessions
    where empresa_id=p_empresa_id and idempotency_key=p_idempotency_key;
  if found and (s.product_id<>p_product_id or s.beneficiary_client_id<>p_beneficiary_client_id) then
    raise exception 'Clinical idempotency conflict' using errcode='23505';
  end if;
  if found and s.status='FINISHED' then
    return jsonb_build_object('outcome','DENIED','reason','clinic_request_finished');
  end if;
  select * into s from private.eva_clinic_emergency_sessions where empresa_id=p_empresa_id
    and product_id=p_product_id and beneficiary_client_id=p_beneficiary_client_id
    and status in ('COMMIT_PENDING','ACTIVE','UNKNOWN') for update;
  if found then
    if s.status='ACTIVE' then
      return jsonb_build_object('outcome','ACTIVE','attemptId',s.id,
        'consultationCode',s.consultation_code,'sessionUrl',s.magic_link,'reused',true);
    end if;
    return jsonb_build_object('outcome',case when s.status='UNKNOWN' then 'UNKNOWN' else 'IN_PROGRESS' end,
      'reason','clinic_reconciliation_pending');
  end if;
  -- The paid receipt belongs to the selected beneficiary, not merely the payer.
  -- Lock its quota before deciding whether the still-unused trial is needed.
  select ent.* into e from public.eva_clinic_entitlements ent
    where ent.id in (
      select private.eva_clinic_received_pa_entitlement_ids(
        p_empresa_id,p_product_id,p_beneficiary_client_id)
    )
    -- Recheck the row predicates after a concurrent quota/status update while
    -- waiting for its lock; helper membership alone is snapshot-based.
    and ent.status='ACTIVE' and ent.valid_from<=now()
    and (ent.valid_until is null or ent.valid_until>=now())
    and (ent.remaining_uses is null or ent.remaining_uses>0)
    order by ent.valid_until nulls last,ent.id limit 1 for update of ent;
  if found then
    v_kind:='PAID';
    if e.remaining_uses is not null then
      update public.eva_clinic_entitlements set remaining_uses=remaining_uses-1,updated_at=now() where id=e.id;
    end if;
  elsif not exists(select 1 from private.eva_clinic_emergency_sessions where empresa_id=p_empresa_id
    and product_id=p_product_id and beneficiary_client_id=p_beneficiary_client_id and access_kind='TRIAL') then
    v_kind:='TRIAL';
  else
    return jsonb_build_object('outcome','DENIED','reason','clinic_payment_received_required');
  end if;
  insert into private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id,
    actor_user_id,idempotency_key,status,access_kind,entitlement_id)
    values(p_empresa_id,p_product_id,p_beneficiary_client_id,p_actor_user_id,p_idempotency_key,
      'COMMIT_PENDING',v_kind,e.id) returning * into s;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,actor_user_id) values(p_empresa_id,p_product_id,'clinic.emergency_session',s.id,
    'clinic.emergency_session.claimed','CLINIC_OPERATION',jsonb_build_object('accessKind',v_kind),p_actor_user_id);
  return jsonb_build_object('outcome','CLAIMED','attemptId',s.id,'patientCpf',v_cpf);
end;
$$;
revoke all on function public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)
  from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid) to service_role;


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
    select 1 from private.eva_clinic_received_pa_entitlement_ids(
      p_empresa_id, p_product_id, v_beneficiary
    )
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
