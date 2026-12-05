-- PA attempts and one-time trial are private operational records, not a second patient registry.
-- No remote provider calls; activation remains separately gated.
begin;

create table private.eva_clinic_emergency_sessions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  product_id uuid not null references public.eva_products(id),
  beneficiary_client_id uuid not null,
  actor_user_id uuid not null references auth.users(id),
  idempotency_key uuid not null,
  status text not null check(status in ('COMMIT_PENDING','ACTIVE','UNKNOWN','FINISHED')),
  access_kind text not null check(access_kind in ('TRIAL','PAID')),
  entitlement_id uuid references public.eva_clinic_entitlements(id),
  consultation_code text,
  magic_link text,
  safe_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,idempotency_key),
  -- crm_leads.id is the canonical global lead key. Tenant scope is enforced by
  -- eva_clinic_emergency_actor_allowed on every claim; do not assume a
  -- composite unique key exists on legacy crm_leads.
  foreign key(beneficiary_client_id) references public.crm_leads(id),
  check(status <> 'ACTIVE' or (consultation_code is not null and magic_link is not null))
);
create unique index eva_clinic_emergency_one_open
  on private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id)
  where status in ('COMMIT_PENDING','ACTIVE','UNKNOWN');
create unique index eva_clinic_emergency_one_trial
  on private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id)
  where access_kind='TRIAL';
alter table private.eva_clinic_emergency_sessions enable row level security;
revoke all on private.eva_clinic_emergency_sessions from public,anon,authenticated,service_role;

-- Only a future canonical payment-posting transaction may insert this correlation.
-- Merely receiving a webhook or granting an administrative entitlement is insufficient.
create table private.eva_clinic_received_entitlements (
  entitlement_id uuid primary key references public.eva_clinic_entitlements(id),
  payment_id uuid not null references public.eva_finance_payments(id),
  inbox_id uuid not null references private.eva_finance_asaas_event_inbox(id),
  created_at timestamptz not null default now(),
  unique(payment_id,entitlement_id)
);
alter table private.eva_clinic_received_entitlements enable row level security;
revoke all on private.eva_clinic_received_entitlements from public,anon,authenticated,service_role;

create or replace function private.eva_clinic_emergency_actor_allowed(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_actor_user_id uuid
) returns boolean language sql stable security definer
set search_path=pg_catalog,public,private as $$
  select p_actor_user_id is not null
    and exists(select 1 from public.crm_leads l where l.empresa_id=p_empresa_id and l.id=p_beneficiary_client_id)
    -- Use the actor-scoped overload; the (uuid,text,uuid) helper bypasses on service JWT.
    and (private.eva_has_capability(p_empresa_id,'org.manage',p_actor_user_id)
      or private.eva_client_relationship_active(p_empresa_id,p_product_id,
        private.eva_current_client_id(p_empresa_id,p_actor_user_id),p_beneficiary_client_id));
$$;
revoke all on function private.eva_clinic_emergency_actor_allowed(uuid,uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function public.eva_clinic_emergency_session_authorize(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid
) returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,public,private as $$
declare c public.eva_clinic_product_config;
begin
  if not coalesce(private.eva_clinic_emergency_actor_allowed(
    p_empresa_id,p_product_id,p_beneficiary_client_id,auth.uid()),false) then
    raise exception 'Clinical access denied' using errcode='42501';
  end if;
  select * into c from public.eva_clinic_product_config where empresa_id=p_empresa_id
    and product_id=p_product_id and provider_key='MOBIMEDICAL';
  return jsonb_build_object('scope',jsonb_build_object('empresaId',p_empresa_id,
    'productId',p_product_id,'beneficiaryClientId',p_beneficiary_client_id),
    'provider',jsonb_build_object('enabled',coalesce(c.enabled,false),
      'configured',c.default_agent_id is not null and c.base_url is not null,
      'effectMode',coalesce(c.effect_mode,'OFF'),'defaultAgentId',c.default_agent_id),
    'externalEffects',false);
end;
$$;
revoke all on function public.eva_clinic_emergency_session_authorize(uuid,uuid,uuid)
  from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_authorize(uuid,uuid,uuid) to authenticated;

create or replace function private.eva_clinic_document_for_scope(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid
) returns text language sql stable security definer
set search_path=pg_catalog,public,private as $$
  select ip.cpf_digits from public.eva_client_auth_links al
    join public.eva_identity_profiles ip on ip.user_id=al.user_id
    join public.eva_clinic_provider_bindings b on b.empresa_id=al.empresa_id and b.client_id=al.client_id
    where al.empresa_id=p_empresa_id and al.client_id=p_beneficiary_client_id
      and al.status='ACTIVE' and ip.status='active'
      and ip.cpf_digits ~ '^[0-9]{11}$' and ip.cpf_digits !~ '^([0-9])\1{10}$'
      and b.product_id=p_product_id and b.provider_key='MOBIMEDICAL'
      and b.status='ACTIVE' and b.last_verified_at is not null
      and b.metadata->>'identityHashScheme'='sha256-cpf-digits-v1'
      and b.provider_client_ref_hash=encode(sha256(convert_to(ip.cpf_digits,'UTF8')),'hex');
$$;
revoke all on function private.eva_clinic_document_for_scope(uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function public.eva_clinic_patient_document(p_actor_user_id uuid,p_request_id uuid)
returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,public,private as $$
declare r public.eva_clinic_appointment_requests; v_cpf text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select * into r from public.eva_clinic_appointment_requests where id=p_request_id;
  if not found or p_actor_user_id is null or not coalesce(private.eva_clinic_emergency_actor_allowed(
    r.empresa_id,r.product_id,r.beneficiary_client_id,p_actor_user_id),false)
    or not coalesce(private.eva_has_capability(r.empresa_id,'org.manage',p_actor_user_id)
      or private.eva_client_has_entitlement(r.empresa_id,r.product_id,r.beneficiary_client_id,null),false) then
    raise exception 'Clinical access denied' using errcode='42501';
  end if;
  v_cpf:=private.eva_clinic_document_for_scope(r.empresa_id,r.product_id,r.beneficiary_client_id);
  if v_cpf is null then raise exception 'Clinical identity not ready' using errcode='42501'; end if;
  return jsonb_build_object('patientCpf',v_cpf);
end;
$$;
revoke all on function public.eva_clinic_patient_document(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_patient_document(uuid,uuid) to service_role;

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
  if not exists(select 1 from private.eva_clinic_emergency_sessions where empresa_id=p_empresa_id
    and product_id=p_product_id and beneficiary_client_id=p_beneficiary_client_id and access_kind='TRIAL') then
    v_kind:='TRIAL';
  else
    select ent.* into e from public.eva_clinic_entitlements ent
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
        and (inbox.normalized_event->>'grossAmountCents')::numeric=pay.amount_cents
        and not exists(select 1 from private.eva_finance_asaas_event_inbox reversal
          where reversal.empresa_id=p_empresa_id and reversal.account_ref=inbox.account_ref
            and reversal.normalized_event->>'paymentId'=pay.provider_payment_id
            and reversal.normalized_event->>'category'='REVIEW_REQUIRED')
      order by ent.valid_until nulls last,ent.id limit 1 for update of ent;
    if not found then return jsonb_build_object('outcome','DENIED','reason','clinic_payment_received_required'); end if;
    v_kind:='PAID';
    if e.remaining_uses is not null then
      update public.eva_clinic_entitlements set remaining_uses=remaining_uses-1,updated_at=now() where id=e.id;
    end if;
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

create or replace function public.eva_clinic_emergency_session_complete(
  p_attempt_id uuid,p_status text,p_consultation_code text default null,
  p_magic_link text default null,p_safe_error text default null
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private as $$
declare s private.eva_clinic_emergency_sessions; v_base text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_status is null or p_status not in ('ACTIVE','UNKNOWN') then
    raise exception 'Invalid clinical completion' using errcode='22023';
  end if;
  select * into s from private.eva_clinic_emergency_sessions where id=p_attempt_id for update;
  if not found then raise exception 'Clinical attempt missing' using errcode='22023'; end if;
  if s.status=p_status then
    if p_status='ACTIVE' and (s.consultation_code is distinct from p_consultation_code or s.magic_link is distinct from p_magic_link) then
      raise exception 'Clinical completion conflict' using errcode='23505';
    end if;
  elsif s.status<>'COMMIT_PENDING' then
    raise exception 'Clinical completion conflict' using errcode='23505';
  else
    if p_status='ACTIVE' then
      select base_url into v_base from public.eva_clinic_product_config where empresa_id=s.empresa_id
        and product_id=s.product_id and provider_key='MOBIMEDICAL';
      if p_consultation_code is null or length(p_consultation_code) not between 1 and 180
        or p_consultation_code ~ '[[:space:][:cntrl:]]' or p_magic_link is null
        or length(p_magic_link)>4096 or p_magic_link !~ '^https://'
        or p_magic_link ~ '[[:space:][:cntrl:]#@]' or v_base is null
        or lower(regexp_replace(split_part(p_magic_link,'/',3),'\\.$',''))
          <> lower(regexp_replace(split_part(v_base,'/',3),'\\.$','')) then
        raise exception 'Invalid clinical session' using errcode='22023';
      end if;
    end if;
    update private.eva_clinic_emergency_sessions set status=p_status,
      consultation_code=case when p_status='ACTIVE' then p_consultation_code else null end,
      magic_link=case when p_status='ACTIVE' then p_magic_link else null end,
      safe_error=case when p_status='UNKNOWN' then 'clinic_outcome_unknown' else null end,updated_at=now()
      where id=s.id returning * into s;
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,
      reason_code,payload,actor_user_id) values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,
      'clinic.emergency_session.completed','SYSTEM_RECONCILIATION',jsonb_build_object('status',s.status),s.actor_user_id);
  end if;
  return jsonb_build_object('status',s.status,'attemptId',s.id,
    'consultationCode',s.consultation_code,'sessionUrl',s.magic_link);
end;
$$;
revoke all on function public.eva_clinic_emergency_session_complete(uuid,text,text,text,text)
  from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_complete(uuid,text,text,text,text) to service_role;

commit;
