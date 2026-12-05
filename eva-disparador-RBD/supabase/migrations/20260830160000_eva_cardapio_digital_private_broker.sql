-- CARDAPIO_DIGITAL broker foundation.
--
-- This migration is deliberately private and additive.  It is not a billing,
-- sales, campaign, or public SSO surface.  The product remains planned and
-- commercially disabled until a separately governed launch decision exists.

begin;

create schema if not exists private;

-- Product-scoped entitlement.  No row is seeded: absence means disabled.
create table if not exists private.eva_product_broker_entitlements (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  access_status text not null default 'disabled'
    check (access_status in ('disabled', 'enabled', 'suspended')),
  source_ref text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, product_id)
);

create index if not exists eva_product_broker_entitlements_lookup_idx
  on private.eva_product_broker_entitlements (empresa_id, product_id, access_status);

-- The provisioning row represents only an internal application binding. It
-- does not create an offer, a charge, a commission, or an external effect.
create table if not exists private.eva_product_broker_provisions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  entitlement_id uuid not null references private.eva_product_broker_entitlements(id) on delete restrict,
  provision_status text not null default 'provisioned'
    check (provision_status in ('provisioned', 'suspended')),
  provisioned_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, product_id),
  unique (entitlement_id)
);

-- Idempotency receipts are private.  They intentionally retain no bearer
-- token and make repeat service calls deterministic.
create table if not exists private.eva_product_broker_idempotency (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  operation text not null check (operation in ('entitlement.upsert', 'provision')),
  idempotency_key text not null check (length(trim(idempotency_key)) between 1 and 256),
  response jsonb not null,
  created_at timestamptz not null default now(),
  unique (empresa_id, product_id, operation, idempotency_key)
);

-- Bearer handoff material is never persisted.  Only a SHA-256 hash is stored,
-- alongside expiry and consumption evidence.
create table if not exists private.eva_product_broker_handoffs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  provision_id uuid not null references private.eva_product_broker_provisions(id) on delete restrict,
  user_id uuid not null references auth.users(id) on delete restrict,
  redirect_uri text not null,
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null,
  used_at timestamptz,
  created_at timestamptz not null default now(),
  check (expires_at > created_at)
);

create index if not exists eva_product_broker_handoffs_consume_idx
  on private.eva_product_broker_handoffs (token_hash, expires_at)
  where used_at is null;

alter table private.eva_product_broker_entitlements enable row level security;
alter table private.eva_product_broker_provisions enable row level security;
alter table private.eva_product_broker_idempotency enable row level security;
alter table private.eva_product_broker_handoffs enable row level security;

revoke all on table private.eva_product_broker_entitlements from public, anon, authenticated, service_role;
revoke all on table private.eva_product_broker_provisions from public, anon, authenticated, service_role;
revoke all on table private.eva_product_broker_idempotency from public, anon, authenticated, service_role;
revoke all on table private.eva_product_broker_handoffs from public, anon, authenticated, service_role;

create or replace function private.eva_cardapio_broker_require_service()
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'CARDAPIO_DIGITAL broker requires service role' using errcode = '42501';
  end if;
end;
$$;

create or replace function private.eva_cardapio_broker_product_id()
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_product public.eva_products;
begin
  select * into v_product
  from public.eva_products
  where code = 'CARDAPIO_DIGITAL'
  for share;

  if not found then
    raise exception 'CARDAPIO_DIGITAL product is not registered' using errcode = '55000';
  end if;

  -- Commercial activation is not part of this broker.  A later launch must
  -- make an explicit, separately audited change to product configuration.
  if v_product.sales_enabled or v_product.billing_enabled or v_product.commission_enabled then
    raise exception 'CARDAPIO_DIGITAL commercial activation is outside broker scope' using errcode = '55000';
  end if;

  return v_product.id;
end;
$$;

create or replace function private.eva_cardapio_broker_entitlement_get(
  p_empresa_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_product_id uuid;
  v_entitlement private.eva_product_broker_entitlements;
begin
  perform private.eva_cardapio_broker_require_service();
  v_product_id := private.eva_cardapio_broker_product_id();

  select * into v_entitlement
  from private.eva_product_broker_entitlements
  where empresa_id = p_empresa_id and product_id = v_product_id;

  return jsonb_build_object(
    'productCode', 'CARDAPIO_DIGITAL',
    'empresaId', p_empresa_id,
    'accessStatus', coalesce(v_entitlement.access_status, 'disabled'),
    'entitled', coalesce(v_entitlement.access_status = 'enabled', false),
    'externalEffects', false,
    'billingEnabled', false
  );
end;
$$;

create or replace function private.eva_cardapio_broker_entitlement_upsert(
  p_empresa_id uuid,
  p_access_status text,
  p_idempotency_key text,
  p_source_ref text default null,
  p_metadata jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_product_id uuid;
  v_existing jsonb;
  v_entitlement private.eva_product_broker_entitlements;
  v_response jsonb;
begin
  perform private.eva_cardapio_broker_require_service();
  if p_access_status not in ('disabled', 'enabled', 'suspended') then
    raise exception 'Invalid CARDAPIO_DIGITAL access status' using errcode = '22023';
  end if;
  if nullif(trim(coalesce(p_idempotency_key, '')), '') is null then
    raise exception 'Idempotency key is required' using errcode = '22023';
  end if;
  if not exists (select 1 from public.crm_empresas where id = p_empresa_id and active) then
    raise exception 'Active company is required' using errcode = '22023';
  end if;

  v_product_id := private.eva_cardapio_broker_product_id();
  select response into v_existing
  from private.eva_product_broker_idempotency
  where empresa_id = p_empresa_id and product_id = v_product_id
    and operation = 'entitlement.upsert' and idempotency_key = trim(p_idempotency_key);
  if found then
    return v_existing || jsonb_build_object('replayed', true);
  end if;

  insert into private.eva_product_broker_entitlements(
    empresa_id, product_id, access_status, source_ref, metadata
  ) values (
    p_empresa_id, v_product_id, p_access_status, nullif(trim(coalesce(p_source_ref, '')), ''),
    coalesce(p_metadata, '{}'::jsonb)
  )
  on conflict (empresa_id, product_id) do update set
    access_status = excluded.access_status,
    source_ref = excluded.source_ref,
    metadata = excluded.metadata,
    updated_at = now()
  returning * into v_entitlement;

  v_response := jsonb_build_object(
    'productCode', 'CARDAPIO_DIGITAL',
    'empresaId', p_empresa_id,
    'entitlementId', v_entitlement.id,
    'accessStatus', v_entitlement.access_status,
    'externalEffects', false,
    'billingEnabled', false,
    'replayed', false
  );

  insert into private.eva_product_broker_idempotency(
    empresa_id, product_id, operation, idempotency_key, response
  ) values (
    p_empresa_id, v_product_id, 'entitlement.upsert', trim(p_idempotency_key), v_response
  );

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, v_product_id, 'product.entitlement', v_entitlement.id,
    'product.entitlement.updated', 'SYSTEM_RECONCILIATION',
    jsonb_build_object('productCode', 'CARDAPIO_DIGITAL', 'accessStatus', v_entitlement.access_status,
      'billingEnabled', false, 'externalEffects', false), null
  );

  return v_response;
end;
$$;

create or replace function private.eva_cardapio_broker_provision(
  p_empresa_id uuid,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_product_id uuid;
  v_existing jsonb;
  v_entitlement private.eva_product_broker_entitlements;
  v_provision private.eva_product_broker_provisions;
  v_response jsonb;
begin
  perform private.eva_cardapio_broker_require_service();
  if nullif(trim(coalesce(p_idempotency_key, '')), '') is null then
    raise exception 'Idempotency key is required' using errcode = '22023';
  end if;
  v_product_id := private.eva_cardapio_broker_product_id();

  select response into v_existing
  from private.eva_product_broker_idempotency
  where empresa_id = p_empresa_id and product_id = v_product_id
    and operation = 'provision' and idempotency_key = trim(p_idempotency_key);
  if found then
    return v_existing || jsonb_build_object('replayed', true);
  end if;

  select * into v_entitlement
  from private.eva_product_broker_entitlements
  where empresa_id = p_empresa_id and product_id = v_product_id
  for update;
  if not found or v_entitlement.access_status <> 'enabled' then
    return jsonb_build_object(
      'productCode', 'CARDAPIO_DIGITAL', 'empresaId', p_empresa_id,
      'provisioned', false, 'reason', 'ENTITLEMENT_DISABLED',
      'externalEffects', false, 'billingEnabled', false, 'replayed', false
    );
  end if;

  insert into private.eva_product_broker_provisions(
    empresa_id, product_id, entitlement_id, provision_status
  ) values (
    p_empresa_id, v_product_id, v_entitlement.id, 'provisioned'
  )
  on conflict (empresa_id, product_id) do update set
    entitlement_id = excluded.entitlement_id,
    provision_status = 'provisioned',
    updated_at = now()
  returning * into v_provision;

  v_response := jsonb_build_object(
    'productCode', 'CARDAPIO_DIGITAL', 'empresaId', p_empresa_id,
    'provisionId', v_provision.id, 'provisioned', true,
    'externalEffects', false, 'billingEnabled', false, 'replayed', false
  );
  insert into private.eva_product_broker_idempotency(
    empresa_id, product_id, operation, idempotency_key, response
  ) values (
    p_empresa_id, v_product_id, 'provision', trim(p_idempotency_key), v_response
  );
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, v_product_id, 'product.provision', v_provision.id,
    'product.provisioned', 'SYSTEM_RECONCILIATION',
    jsonb_build_object('productCode', 'CARDAPIO_DIGITAL', 'externalEffects', false, 'billingEnabled', false), null
  );
  return v_response;
end;
$$;

create or replace function private.eva_cardapio_broker_issue_handoff(
  p_empresa_id uuid,
  p_user_id uuid,
  p_redirect_uri text,
  p_ttl_seconds integer default 90
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_product_id uuid;
  v_provision private.eva_product_broker_provisions;
  v_token text;
  v_handoff private.eva_product_broker_handoffs;
begin
  perform private.eva_cardapio_broker_require_service();
  v_product_id := private.eva_cardapio_broker_product_id();
  if p_ttl_seconds not between 30 and 300 then
    raise exception 'Handoff TTL must be between 30 and 300 seconds' using errcode = '22023';
  end if;
  if p_redirect_uri !~ '^https://[^/@?#]+(?:/[^?#]*)?(?:\?[^#]*)?$' then
    raise exception 'Handoff redirect URI must be HTTPS without credentials or fragment' using errcode = '22023';
  end if;
  if not private.eva_is_member(p_empresa_id, p_user_id) then
    raise exception 'Handoff user is not an active company member' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.eva_user_product_access a
    where a.empresa_id = p_empresa_id and a.user_id = p_user_id and a.product_id = v_product_id
      and a.access_status = 'enabled' and a.can_open and a.valid_from <= now()
      and (a.valid_until is null or a.valid_until > now())
  ) then
    raise exception 'Handoff user has no enabled product access' using errcode = '42501';
  end if;
  select * into v_provision
  from private.eva_product_broker_provisions
  where empresa_id = p_empresa_id and product_id = v_product_id and provision_status = 'provisioned';
  if not found then
    raise exception 'CARDAPIO_DIGITAL is not provisioned for this company' using errcode = '42501';
  end if;

  -- Raw token exists only in this response.  The ledger persists its SHA-256.
  v_token := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  insert into private.eva_product_broker_handoffs(
    empresa_id, product_id, provision_id, user_id, redirect_uri, token_hash, expires_at
  ) values (
    p_empresa_id, v_product_id, v_provision.id, p_user_id, p_redirect_uri,
    encode(extensions.digest(v_token, 'sha256'), 'hex'), now() + make_interval(secs => p_ttl_seconds)
  ) returning * into v_handoff;

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, v_product_id, 'product.handoff', v_handoff.id,
    'product.handoff.issued', 'SYSTEM_RECONCILIATION',
    jsonb_build_object('productCode', 'CARDAPIO_DIGITAL', 'expiresAt', v_handoff.expires_at,
      'externalEffects', false, 'billingEnabled', false), p_user_id
  );
  return jsonb_build_object(
    'handoffId', v_handoff.id, 'token', v_token, 'expiresAt', v_handoff.expires_at,
    'productCode', 'CARDAPIO_DIGITAL', 'externalEffects', false, 'billingEnabled', false
  );
end;
$$;

create or replace function private.eva_cardapio_broker_consume_handoff(
  p_token text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_handoff private.eva_product_broker_handoffs;
begin
  perform private.eva_cardapio_broker_require_service();
  if nullif(trim(coalesce(p_token, '')), '') is null then
    raise exception 'Handoff token is required' using errcode = '22023';
  end if;
  select * into v_handoff
  from private.eva_product_broker_handoffs
  where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
  for update;
  if not found or v_handoff.used_at is not null or v_handoff.expires_at <= now() then
    raise exception 'Handoff token is invalid, expired, or already consumed' using errcode = '42501';
  end if;
  update private.eva_product_broker_handoffs
  set used_at = now()
  where id = v_handoff.id;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id
  ) values (
    v_handoff.empresa_id, v_handoff.product_id, 'product.handoff', v_handoff.id,
    'product.handoff.consumed', 'SYSTEM_RECONCILIATION',
    jsonb_build_object('productCode', 'CARDAPIO_DIGITAL', 'externalEffects', false, 'billingEnabled', false),
    v_handoff.user_id
  );
  return jsonb_build_object(
    'empresaId', v_handoff.empresa_id, 'userId', v_handoff.user_id,
    'productCode', 'CARDAPIO_DIGITAL', 'provisionId', v_handoff.provision_id,
    'redirectUri', v_handoff.redirect_uri, 'externalEffects', false, 'billingEnabled', false
  );
end;
$$;

-- Stable service-to-service contract for the Edge broker.  The public schema
-- is required for RPC routing, but these functions are not public: execution
-- is granted only to service_role and every call delegates to the private,
-- product-specific implementation above.
create or replace function public.eva_product_control_entitlement_get(
  p_product_code text,
  p_tenant_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if p_product_code <> 'CARDAPIO_DIGITAL' then
    raise exception 'Unsupported product code' using errcode = '22023';
  end if;
  return private.eva_cardapio_broker_entitlement_get(p_tenant_id);
end;
$$;

create or replace function public.eva_product_control_provision(
  p_product_code text,
  p_tenant_id uuid,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if p_product_code <> 'CARDAPIO_DIGITAL' then
    raise exception 'Unsupported product code' using errcode = '22023';
  end if;
  return private.eva_cardapio_broker_provision(p_tenant_id, p_idempotency_key);
end;
$$;

create or replace function public.eva_product_control_handoff_issue(
  p_product_code text,
  p_tenant_id uuid,
  p_subject_id uuid,
  p_redirect_uri text,
  p_ttl_seconds integer default 90
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if p_product_code <> 'CARDAPIO_DIGITAL' then
    raise exception 'Unsupported product code' using errcode = '22023';
  end if;
  return private.eva_cardapio_broker_issue_handoff(
    p_tenant_id, p_subject_id, p_redirect_uri, p_ttl_seconds
  );
end;
$$;

create or replace function public.eva_product_control_handoff_consume(
  p_product_code text,
  p_token text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if p_product_code <> 'CARDAPIO_DIGITAL' then
    raise exception 'Unsupported product code' using errcode = '22023';
  end if;
  return private.eva_cardapio_broker_consume_handoff(p_token);
end;
$$;

grant usage on schema private to service_role;

revoke all on function private.eva_cardapio_broker_require_service() from public, anon, authenticated;
revoke all on function private.eva_cardapio_broker_product_id() from public, anon, authenticated;
revoke all on function private.eva_cardapio_broker_entitlement_get(uuid) from public, anon, authenticated;
revoke all on function private.eva_cardapio_broker_entitlement_upsert(uuid, text, text, text, jsonb) from public, anon, authenticated;
revoke all on function private.eva_cardapio_broker_provision(uuid, text) from public, anon, authenticated;
revoke all on function private.eva_cardapio_broker_issue_handoff(uuid, uuid, text, integer) from public, anon, authenticated;
revoke all on function private.eva_cardapio_broker_consume_handoff(text) from public, anon, authenticated;
revoke all on function public.eva_product_control_entitlement_get(text, uuid) from public, anon, authenticated;
revoke all on function public.eva_product_control_provision(text, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_product_control_handoff_issue(text, uuid, uuid, text, integer) from public, anon, authenticated;
revoke all on function public.eva_product_control_handoff_consume(text, text) from public, anon, authenticated;

grant execute on function private.eva_cardapio_broker_entitlement_get(uuid) to service_role;
grant execute on function private.eva_cardapio_broker_entitlement_upsert(uuid, text, text, text, jsonb) to service_role;
grant execute on function private.eva_cardapio_broker_provision(uuid, text) to service_role;
grant execute on function private.eva_cardapio_broker_issue_handoff(uuid, uuid, text, integer) to service_role;
grant execute on function private.eva_cardapio_broker_consume_handoff(text) to service_role;
grant execute on function public.eva_product_control_entitlement_get(text, uuid) to service_role;
grant execute on function public.eva_product_control_provision(text, uuid, text) to service_role;
grant execute on function public.eva_product_control_handoff_issue(text, uuid, uuid, text, integer) to service_role;
grant execute on function public.eva_product_control_handoff_consume(text, text) to service_role;

comment on table private.eva_product_broker_entitlements is
  'Private CARDAPIO_DIGITAL entitlement authority. Absence/default is disabled; no billing authority.';
comment on table private.eva_product_broker_handoffs is
  'Private single-use handoff receipt ledger. Bearer tokens are SHA-256 hashed before persistence.';

commit;
