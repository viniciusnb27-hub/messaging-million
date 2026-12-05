-- A deliberately narrow, C-Level-only, nominal PIX test command.
-- It stores no customer name, CPF, telephone number or provider payload.  It
-- is intentionally independent from commercial receivables and clinical
-- entitlements: a paid test charge is never a sale or an access grant.
begin;

create table private.eva_asaas_nominal_pix_requests (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  idempotency_key uuid not null,
  cpf_fingerprint text not null check (cpf_fingerprint ~ '^[0-9a-f]{64}$'),
  amount_cents integer not null check (amount_cents = 500),
  due_date date not null,
  external_reference text not null unique check (length(external_reference) between 1 and 160),
  provider_customer_id text,
  provider_payment_id text unique,
  status text not null check (status in ('RESERVED', 'DISPATCHING', 'CREATED', 'UNKNOWN', 'FAILED')),
  error_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (actor_user_id, idempotency_key),
  unique (empresa_id, actor_user_id, due_date)
);

alter table private.eva_asaas_nominal_pix_requests enable row level security;
revoke all on table private.eva_asaas_nominal_pix_requests from public, anon, authenticated, service_role;

create or replace function private.eva_asaas_nominal_pix_actor_can_govern(p_actor_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_actor_user_id is not null
    and private.eva_is_c_level_owner(p_actor_user_id)
    and exists (
      select 1 from public.crm_empresa_members membership
      where membership.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
        and membership.user_id = p_actor_user_id
        and membership.active
        and membership.role = 'admin'
        and coalesce(membership.permissions, '{}'::jsonb)
          @> '{"financialGovernance": true}'::jsonb
    );
$$;
revoke all on function private.eva_asaas_nominal_pix_actor_can_govern(uuid) from public, anon, authenticated;

create or replace function public.eva_asaas_nominal_pix_claim(
  p_actor_user_id uuid,
  p_idempotency_key uuid,
  p_cpf_fingerprint text,
  p_amount_cents integer,
  p_due_date date
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_request private.eva_asaas_nominal_pix_requests;
  v_empresa_id constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid;
begin
  if auth.role() is distinct from 'service_role'
     or p_actor_user_id is null
     or not private.eva_asaas_nominal_pix_actor_can_govern(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_idempotency_key is null
     or p_cpf_fingerprint !~ '^[0-9a-f]{64}$'
     or p_amount_cents <> 500
     or p_due_date not between current_date and current_date + 2 then
    raise exception 'invalid_nominal_pix_request' using errcode = '22023';
  end if;

  insert into private.eva_asaas_nominal_pix_requests(
    empresa_id, actor_user_id, idempotency_key, cpf_fingerprint, amount_cents,
    due_date, external_reference, status
  ) values (
    v_empresa_id, p_actor_user_id, p_idempotency_key, p_cpf_fingerprint,
    p_amount_cents, p_due_date, 'eva_nominal_pix:' || p_idempotency_key::text,
    'RESERVED'
  ) on conflict do nothing;

  select * into v_request
  from private.eva_asaas_nominal_pix_requests
  where actor_user_id = p_actor_user_id and idempotency_key = p_idempotency_key
  for update;

  if not found
     or v_request.empresa_id <> v_empresa_id
     or v_request.cpf_fingerprint <> p_cpf_fingerprint
     or v_request.amount_cents <> p_amount_cents
     or v_request.due_date <> p_due_date then
    if exists (
      select 1 from private.eva_asaas_nominal_pix_requests prior
      where prior.empresa_id = v_empresa_id
        and prior.actor_user_id = p_actor_user_id
        and prior.due_date = p_due_date
    ) then
      raise exception 'nominal_pix_daily_limit' using errcode = '55000';
    end if;
    raise exception 'nominal_pix_idempotency_conflict' using errcode = '23505';
  end if;

  if v_request.status = 'CREATED' then
    return jsonb_build_object('outcome', 'created', 'request_id', v_request.id,
      'external_reference', v_request.external_reference,
      'provider_payment_id', v_request.provider_payment_id);
  end if;
  if v_request.status = 'FAILED' then
    return jsonb_build_object('outcome', 'failed', 'request_id', v_request.id,
      'external_reference', v_request.external_reference,
      'error_code', v_request.error_code);
  end if;
  if v_request.status = 'DISPATCHING' and v_request.updated_at > now() - interval '2 minutes' then
    return jsonb_build_object('outcome', 'in_progress', 'request_id', v_request.id,
      'external_reference', v_request.external_reference);
  end if;
  if v_request.status = 'UNKNOWN' then
    return jsonb_build_object('outcome', 'unknown', 'request_id', v_request.id,
      'external_reference', v_request.external_reference);
  end if;
  if v_request.status = 'DISPATCHING' then
    update private.eva_asaas_nominal_pix_requests
    set status = 'UNKNOWN', error_code = 'provider_outcome_unknown', updated_at = now()
    where id = v_request.id;
    return jsonb_build_object('outcome', 'unknown', 'request_id', v_request.id,
      'external_reference', v_request.external_reference);
  end if;

  update private.eva_asaas_nominal_pix_requests
  set status = 'DISPATCHING', error_code = null, updated_at = now()
  where id = v_request.id;
  return jsonb_build_object('outcome', 'claimed', 'request_id', v_request.id,
    'external_reference', v_request.external_reference);
end;
$$;

create or replace function public.eva_asaas_nominal_pix_finish(
  p_actor_user_id uuid,
  p_idempotency_key uuid,
  p_status text,
  p_provider_customer_id text default null,
  p_provider_payment_id text default null,
  p_error_code text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_request private.eva_asaas_nominal_pix_requests;
begin
  if auth.role() is distinct from 'service_role'
     or p_actor_user_id is null
     or not private.eva_asaas_nominal_pix_actor_can_govern(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_status not in ('CREATED', 'UNKNOWN', 'FAILED')
     or (p_status = 'CREATED' and (coalesce(p_provider_customer_id, '') = '' or coalesce(p_provider_payment_id, '') = ''))
     or (p_status <> 'CREATED' and (p_provider_customer_id is not null or p_provider_payment_id is not null))
     or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$') then
    raise exception 'invalid_nominal_pix_completion' using errcode = '22023';
  end if;

  update private.eva_asaas_nominal_pix_requests
  set status = p_status,
      provider_customer_id = case when p_status = 'CREATED' then p_provider_customer_id else provider_customer_id end,
      provider_payment_id = case when p_status = 'CREATED' then p_provider_payment_id else provider_payment_id end,
      error_code = p_error_code,
      updated_at = now()
  where actor_user_id = p_actor_user_id and idempotency_key = p_idempotency_key
    and empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
    and (
      status = 'DISPATCHING'
      or (status = 'UNKNOWN' and p_status = 'CREATED')
    )
  returning * into v_request;
  if not found then raise exception 'nominal_pix_request_not_found' using errcode = 'P0002'; end if;
  return jsonb_build_object('request_id', v_request.id, 'status', v_request.status,
    'external_reference', v_request.external_reference,
    'provider_payment_id', v_request.provider_payment_id);
end;
$$;

revoke all on function public.eva_asaas_nominal_pix_claim(uuid, uuid, text, integer, date) from public, anon, authenticated;
revoke all on function public.eva_asaas_nominal_pix_finish(uuid, uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_asaas_nominal_pix_claim(uuid, uuid, text, integer, date) to service_role;
grant execute on function public.eva_asaas_nominal_pix_finish(uuid, uuid, text, text, text, text) to service_role;

comment on table private.eva_asaas_nominal_pix_requests is
  'C-Level nominal PIX test idempotency record. Never stores customer PII or grants financial/clinical entitlement.';
commit;
