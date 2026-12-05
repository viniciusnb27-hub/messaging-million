-- Resolve the self-binding tenant from the authenticated C-Level's unique
-- authorized MobiMedical configuration, never from the browser's selected company.
begin;

create or replace function private.eva_patient_principal_self_scope()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_count integer;
  v_empresa uuid;
begin
  if v_actor is null or coalesce(auth.jwt()->>'role','') <> 'authenticated' then
    return null;
  end if;

  select count(*), (array_agg(cfg.empresa_id order by cfg.id))[1]
    into v_count, v_empresa
    from public.eva_clinic_product_config cfg
    join public.crm_empresas e on e.id = cfg.empresa_id and e.active
    join public.eva_products p on p.id = cfg.product_id
      and p.code = 'MOBIMEDICAL' and p.status = 'active'
    where cfg.provider_key = 'MOBIMEDICAL'
      and private.eva_is_member(cfg.empresa_id, v_actor)
      and private.eva_has_capability(cfg.empresa_id, 'org.manage', v_actor)
      and private.eva_command_actor_is_clevel(v_actor);

  -- Fail closed if there is no authorized scope or more than one eligible
  -- MobiMedical configuration. Never fall back to a browser-selected tenant.
  if v_count <> 1 then
    return null;
  end if;

  return v_empresa;
end;
$function$;

revoke all on function private.eva_patient_principal_self_scope()
  from public, anon, authenticated, service_role;
comment on function private.eva_patient_principal_self_scope() is
  'Resolves exactly one active MobiMedical company scope authorized for the signed-in C-Level. Client-selected company IDs are not trusted.';

create or replace function public.eva_patient_principal_self_preview(p_empresa uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v record;
  v_empresa uuid;
begin
  if auth.uid() is null or coalesce(auth.jwt()->>'role','') <> 'authenticated' then
    raise exception 'patient_principal_access_denied' using errcode = '42501';
  end if;

  -- p_empresa is retained for RPC compatibility but is deliberately ignored.
  v_empresa := private.eva_patient_principal_self_scope();
  if v_empresa is null then
    return jsonb_build_object('available', false, 'externalEffects', false);
  end if;

  select * into v from private.eva_patient_principal_self_candidate(v_empresa);
  if not found then
    return jsonb_build_object('available', false, 'externalEffects', false);
  end if;

  return jsonb_build_object(
    'available', true,
    'maskedPhoneSuffix', '***' || right(v.phone_digits, 4),
    'reviewedExpiredRegistrationCount', v.expired_registration_count,
    'fingerprint', v.fingerprint,
    'externalEffects', false
  );
end;
$function$;

create or replace function public.eva_patient_principal_self_confirm(
  p_empresa uuid,
  p_expected_fingerprint text,
  p_same_person_confirmed boolean,
  p_reason text,
  p_self_approval_reason text,
  p_idempotency_key uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v record;
  v_empresa uuid;
  v_receipt jsonb;
begin
  if auth.uid() is null or coalesce(auth.jwt()->>'role','') <> 'authenticated' then
    raise exception 'patient_principal_access_denied' using errcode = '42501';
  end if;

  if p_same_person_confirmed is distinct from true
    or p_idempotency_key is null
    or coalesce(p_expected_fingerprint, '') !~ '^[0-9a-f]{64}$'
    or length(btrim(coalesce(p_reason, ''))) not between 15 and 500
    or length(btrim(coalesce(p_self_approval_reason, ''))) not between 15 and 500 then
    raise exception 'patient_principal_confirmation_required' using errcode = '22023';
  end if;

  -- p_empresa is retained for RPC compatibility but is deliberately ignored.
  v_empresa := private.eva_patient_principal_self_scope();
  if v_empresa is null then
    raise exception 'patient_principal_review_required' using errcode = '42501';
  end if;

  select * into v from private.eva_patient_principal_self_candidate(v_empresa);
  if not found then
    raise exception 'patient_principal_review_required' using errcode = '42501';
  end if;
  if v.fingerprint is distinct from p_expected_fingerprint then
    raise exception 'patient_principal_preview_stale' using errcode = '40001';
  end if;

  v_receipt := public.eva_patient_principal_confirm(
    v_empresa,
    auth.uid(),
    v.patient_user,
    v.client_id,
    v.reviewed_ids,
    p_expected_fingerprint,
    true,
    p_reason,
    p_idempotency_key,
    true,
    p_self_approval_reason
  );
  if v_receipt->>'status' <> 'PENDING' or v_receipt->>'externalEffects' <> 'false' then
    raise exception 'patient_principal_confirmation_failed';
  end if;

  return jsonb_build_object(
    'status', 'PENDING',
    'externalEffects', false,
    'approvalMode', 'SELF_PATIENT_BINDING'
  );
end;
$function$;

commit;
