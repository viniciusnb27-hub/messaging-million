-- The patient portal receives an explicit, server-derived access role.  The
-- browser must never infer holder rights from relationship records, because a
-- dependent's own record can be edited or become stale independently.
begin;

create or replace function public.eva_client_health_snapshot(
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
  v_user uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_actor_client uuid;
  v_beneficiary uuid;
  v_access_role text := 'HOLDER';
  v_relationships jsonb;
  v_entitlements jsonb;
  v_requests jsonb;
  v_appointments jsonb;
begin
  if v_user is null
    or not private.eva_profile_is_active(v_user)
    or not exists (
      select 1 from public.crm_empresas empresa
      where empresa.id = p_empresa_id and empresa.active
    )
    or not exists (
      select 1 from public.eva_products product
      where product.id = p_product_id
        and product.code = 'MOBIMEDICAL'
        and product.status = 'active'
    ) then
    raise exception 'Clinical scope unavailable' using errcode = '42501';
  end if;

  v_actor_client := private.eva_current_client_id(p_empresa_id, v_user);
  if v_actor_client is null then
    raise exception 'Beneficiary access denied' using errcode = '42501';
  end if;

  if exists (
    select 1 from public.eva_client_relationships relationship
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

  if private.eva_has_capability(p_empresa_id, 'org.manage', v_user)
    and p_beneficiary_client_id is not null then
    v_beneficiary := p_beneficiary_client_id;
  else
    v_beneficiary := coalesce(p_beneficiary_client_id, v_actor_client);
    if v_beneficiary is null
      or not exists (
        select 1 from public.crm_leads lead
        where lead.empresa_id = p_empresa_id and lead.id = v_beneficiary
      )
      or (
        not private.eva_clinic_exact_self_actor(p_empresa_id, v_beneficiary, v_user)
        and not private.eva_can_operate_beneficiary(
          p_empresa_id, p_product_id, v_beneficiary, v_user
        )
      ) then
      raise exception 'Beneficiary access denied' using errcode = '42501';
    end if;
  end if;

  -- A dependent can only read their own care journey.  This prevents an
  -- arbitrary beneficiary parameter from becoming a family-navigation API.
  if v_access_role = 'DEPENDENT' and v_beneficiary <> v_actor_client then
    raise exception 'Beneficiary access denied' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', relationship.id,
    'responsible_client_id', relationship.responsible_client_id,
    'beneficiary_client_id', relationship.beneficiary_client_id,
    'relationship_type', relationship.relationship_type,
    'status', relationship.status,
    'valid_from', relationship.valid_from,
    'valid_until', relationship.valid_until
  ) order by relationship.created_at), '[]'::jsonb)
  into v_relationships
  from public.eva_client_relationships relationship
  where v_access_role = 'HOLDER'
    and relationship.empresa_id = p_empresa_id
    and relationship.product_id = p_product_id
    and relationship.responsible_client_id = v_actor_client
    and relationship.status = 'ACTIVE';

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', entitlement.id,
    'entitlement_type', entitlement.entitlement_type,
    'status', entitlement.status,
    'remaining_uses', entitlement.remaining_uses,
    'valid_from', entitlement.valid_from,
    'valid_until', entitlement.valid_until
  ) order by entitlement.valid_until nulls last), '[]'::jsonb)
  into v_entitlements
  from public.eva_clinic_entitlements entitlement
  where entitlement.empresa_id = p_empresa_id
    and entitlement.product_id = p_product_id
    and entitlement.client_id = v_beneficiary;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', request.id,
    'requested_specialty', request.requested_specialty,
    'requested_date', request.requested_date,
    'requested_time', request.requested_time,
    'requested_doctor', request.requested_doctor,
    'status', request.status,
    'appointment_id', request.appointment_id
  ) order by request.created_at desc), '[]'::jsonb)
  into v_requests
  from (
    select * from public.eva_clinic_appointment_requests
    where empresa_id = p_empresa_id
      and product_id = p_product_id
      and beneficiary_client_id = v_beneficiary
    order by created_at desc
    limit 50
  ) request;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', appointment.id,
    'start_time', appointment.start_time,
    'end_time', appointment.end_time,
    'status', appointment.status,
    'specialty_name', appointment.specialty_name,
    'clinic_name', appointment.clinic_name
  ) order by appointment.start_time desc), '[]'::jsonb)
  into v_appointments
  from public.appointments appointment
  join public.eva_clinic_appointment_requests request on request.appointment_id = appointment.id
  where request.empresa_id = p_empresa_id
    and request.product_id = p_product_id
    and request.beneficiary_client_id = v_beneficiary;

  return jsonb_build_object(
    'snapshotClass', 'EVA_CLIENT_HEALTH',
    'empresaId', p_empresa_id,
    'productId', p_product_id,
    'accessRole', v_access_role,
    'canViewPayments', v_access_role = 'HOLDER',
    'responsibleClientId', case when v_access_role = 'HOLDER' then v_actor_client else v_beneficiary end,
    'beneficiaryClientId', v_beneficiary,
    'relationships', v_relationships,
    'entitlements', v_entitlements,
    'appointmentRequests', v_requests,
    'appointments', v_appointments,
    'clinicalDataBoundary', 'MINIMUM_OPERATIONAL_ONLY',
    'externalEffects', false,
    'generatedAt', now()
  );
end;
$$;

revoke all on function public.eva_client_health_snapshot(uuid, uuid, uuid) from public, anon;
grant execute on function public.eva_client_health_snapshot(uuid, uuid, uuid) to authenticated;

-- Preserve the receipt-backed payment projection, but put its role gate ahead
-- of it.  Renaming is intentional: it avoids duplicating the financial query
-- while making direct RPC access fail closed for dependents as well as the UI.
alter function public.eva_client_payment_snapshot(uuid, uuid)
  rename to eva_client_payment_snapshot_holder_projection;

revoke all on function public.eva_client_payment_snapshot_holder_projection(uuid, uuid)
  from public, anon, authenticated, service_role;

create function public.eva_client_payment_snapshot(
  p_empresa_id uuid,
  p_product_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_actor_client uuid;
begin
  if v_user is null or not private.eva_profile_is_active(v_user) then
    raise exception 'Patient payment access denied' using errcode = '42501';
  end if;

  v_actor_client := private.eva_current_client_id(p_empresa_id, v_user);
  if v_actor_client is null
    or exists (
      select 1 from public.eva_client_relationships relationship
      where relationship.empresa_id = p_empresa_id
        and relationship.product_id = p_product_id
        and relationship.beneficiary_client_id = v_actor_client
        and relationship.responsible_client_id <> v_actor_client
        and relationship.relationship_type in ('DEPENDENT', 'BENEFICIARY', 'GUARDIAN')
        and relationship.status = 'ACTIVE'
        and relationship.valid_from <= now()
        and (relationship.valid_until is null or relationship.valid_until >= now())
    ) then
    raise exception 'Patient payment access denied' using errcode = '42501';
  end if;

  return public.eva_client_payment_snapshot_holder_projection(p_empresa_id, p_product_id);
end;
$$;

revoke all on function public.eva_client_payment_snapshot(uuid, uuid)
  from public, anon, service_role;
grant execute on function public.eva_client_payment_snapshot(uuid, uuid) to authenticated;

commit;
