-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261018200000_mobipedidos_eva_provisioning.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- WS-4: EVA -> MobiPedidos provisioning and SSO identity bridge.
--
-- Supersedes the local-only cookie-session migrations
-- 20260830142558_mobipedidos_product_sso_sessions_local.sql and
-- 20260830152710_mobipedidos_product_session_validate_local.sql (never applied
-- remotely). The product session is now a normal Supabase Auth session created
-- server-side by `product-sso-consume`; see ROUND1-CONTRACT.md sections 6 and 7.
--
-- Every function here is `security definer set search_path = ''` and executable
-- only by service_role. No browser role can provision, resolve or link.

begin;

-- 1. Retire the cookie-session boundary ------------------------------------

drop function if exists pedidos.mobipedidos_validate_product_session(text);
drop function if exists pedidos.mobipedidos_consume_eva_handoff(uuid, text, text, timestamptz, text, text);
drop table if exists pedidos_private.mobipedidos_product_sso_sessions;
-- The old mapping was keyed by (tenant_id, subject) and had no restaurant or
-- role. It only ever held local test data, so it is recreated with its new key.
drop table if exists pedidos_private.mobipedidos_eva_subject_mappings;

-- 2. Identity mapping: EVA subject -> restaurant role -> Supabase Auth user --

create table pedidos_private.mobipedidos_eva_subject_mappings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id) on delete cascade,
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  eva_subject_id text not null check (length(trim(eva_subject_id)) between 1 and 255),
  role pedidos.membership_role not null default 'merchant_admin',
  auth_user_id uuid,
  source_request_id uuid,
  linked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, eva_subject_id)
);

create index mobipedidos_eva_subject_mappings_subject_idx
  on pedidos_private.mobipedidos_eva_subject_mappings (eva_subject_id);
create index mobipedidos_eva_subject_mappings_auth_user_idx
  on pedidos_private.mobipedidos_eva_subject_mappings (auth_user_id)
  where auth_user_id is not null;

alter table pedidos_private.mobipedidos_eva_subject_mappings enable row level security;
revoke all on table pedidos_private.mobipedidos_eva_subject_mappings from public, anon, authenticated;

-- Stored receipt for idempotent replays of EVA commands.
alter table pedidos_private.integration_inbox add column if not exists receipt jsonb;

create index if not exists eva_installations_customer_idx
  on pedidos.eva_installations (eva_customer_id);

-- 3. Fake EVA handoffs (homologation only) ----------------------------------
-- Issued by the `eva-control-plane` edge in MOBIPEDIDOS_EVA_MODE=fake and
-- consumed once by `product-sso-consume` in the same mode. Only the SHA-256
-- of the opaque token is stored.

create table pedidos_private.mobipedidos_fake_eva_handoffs (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  eva_customer_id text not null check (length(trim(eva_customer_id)) between 1 and 255),
  eva_subject_id text not null check (length(trim(eva_subject_id)) between 1 and 255),
  expires_at timestamptz not null,
  consumed_at timestamptz,
  created_at timestamptz not null default now(),
  check (expires_at > created_at)
);

alter table pedidos_private.mobipedidos_fake_eva_handoffs enable row level security;
revoke all on table pedidos_private.mobipedidos_fake_eva_handoffs from public, anon, authenticated;

-- 4. Slug helpers ------------------------------------------------------------

create or replace function pedidos_private.mobipedidos_slugify(p_value text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_slug text;
begin
  v_slug := translate(
    lower(coalesce(p_value, '')),
    'áàâãäåéèêëíìîïóòôõöúùûüçñý',
    'aaaaaaeeeeiiiiooooouuuucny'
  );
  v_slug := regexp_replace(v_slug, '[^a-z0-9]+', '-', 'g');
  v_slug := btrim(v_slug, '-');
  v_slug := btrim(left(v_slug, 48), '-');
  if length(v_slug) < 2 then
    v_slug := 'loja';
  end if;
  return v_slug;
end;
$$;

create or replace function pedidos_private.mobipedidos_unique_slug(p_base text, p_table text)
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_base text := pedidos_private.mobipedidos_slugify(p_base);
  v_candidate text := v_base;
  v_suffix integer := 1;
  v_taken boolean;
begin
  if p_table not in ('restaurants', 'tenants') then
    raise exception using errcode = 'P0001', message = 'MP-PROV-500-SLUG';
  end if;
  loop
    if p_table = 'restaurants' then
      select exists (select 1 from pedidos.restaurants r where r.slug = v_candidate) into v_taken;
    else
      select exists (select 1 from pedidos.tenants t where t.slug = v_candidate) into v_taken;
    end if;
    exit when not v_taken;
    v_suffix := v_suffix + 1;
    if v_suffix > 200 then
      v_candidate := v_base || '-' || substr(md5(gen_random_uuid()::text), 1, 8);
    else
      v_candidate := v_base || '-' || v_suffix::text;
    end if;
  end loop;
  return v_candidate;
end;
$$;

revoke all on function pedidos_private.mobipedidos_slugify(text) from public, anon, authenticated;
revoke all on function pedidos_private.mobipedidos_unique_slug(text, text) from public, anon, authenticated;

-- 5. Provisioning command (contract section 6) -------------------------------

create or replace function pedidos_private.mobipedidos_is_uuid(p_value text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', false);
$$;

revoke all on function pedidos_private.mobipedidos_is_uuid(text) from public, anon, authenticated;

create or replace function pedidos_private.mobipedidos_iso_now()
returns text
language sql
stable
set search_path = ''
as $$
  select to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"');
$$;

revoke all on function pedidos_private.mobipedidos_iso_now() from public, anon, authenticated;

create or replace function pedidos.mobipedidos_apply_eva_provision(p_event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c_allowed_keys constant text[] := array[
    'request_id', 'idempotency_key', 'customer_id', 'customer_unit_id', 'subscription_id',
    'offer_code', 'legal_name', 'display_name', 'cnpj', 'admin', 'action', 'slug', 'valid_until'
  ];
  v_action text;
  v_request_id uuid;
  v_customer_id text;
  v_unit_id text;
  v_subscription_id text;
  v_display_name text;
  v_legal_name text;
  v_slug_hint text;
  v_valid_until timestamptz;
  v_admin_subject text;
  v_hash text;
  v_inbox pedidos_private.integration_inbox%rowtype;
  v_inserted integer;
  v_installation pedidos.eva_installations%rowtype;
  v_tenant_id uuid;
  v_restaurant_id uuid;
  v_store_slug text;
  v_membership_id uuid;
  v_status text;
  v_entitlement_status text;
  v_receipt jsonb;
begin
  -- Shape validation (mirrors eva.mobipedidos.provision.request.v1).
  if p_event is null or jsonb_typeof(p_event) <> 'object'
    or exists (select 1 from jsonb_object_keys(p_event) k where k <> all (c_allowed_keys)) then
    raise exception using errcode = 'P0001', message = 'MP-PROV-400-PAYLOAD';
  end if;

  v_action := coalesce(p_event->>'action', 'provision');
  if (p_event ? 'action' and jsonb_typeof(p_event->'action') <> 'string')
    or v_action not in ('provision', 'suspend', 'revoke') then
    raise exception using errcode = 'P0001', message = 'MP-PROV-400-PAYLOAD';
  end if;

  if jsonb_typeof(p_event->'request_id') is distinct from 'string'
    or not pedidos_private.mobipedidos_is_uuid(p_event->>'request_id')
    or jsonb_typeof(p_event->'idempotency_key') is distinct from 'string'
    or length(p_event->>'idempotency_key') not between 12 and 200
    or jsonb_typeof(p_event->'customer_id') is distinct from 'string'
    or not pedidos_private.mobipedidos_is_uuid(p_event->>'customer_id')
    or jsonb_typeof(p_event->'customer_unit_id') is distinct from 'string'
    or not pedidos_private.mobipedidos_is_uuid(p_event->>'customer_unit_id')
    or jsonb_typeof(p_event->'subscription_id') is distinct from 'string'
    or not pedidos_private.mobipedidos_is_uuid(p_event->>'subscription_id')
    or (p_event->>'offer_code') is distinct from 'MOBIPEDIDOS_LIVRE_2026' then
    raise exception using errcode = 'P0001', message = 'MP-PROV-400-PAYLOAD';
  end if;

  -- Optional fields are validated whenever present; provision requires them.
  if (p_event ? 'display_name' or v_action = 'provision')
    and (jsonb_typeof(p_event->'display_name') is distinct from 'string'
      or length(btrim(p_event->>'display_name')) not between 2 and 120) then
    raise exception using errcode = 'P0001', message = 'MP-PROV-400-PAYLOAD';
  end if;
  if (p_event ? 'admin' or v_action = 'provision')
    and (jsonb_typeof(p_event->'admin') is distinct from 'object'
      or exists (select 1 from jsonb_object_keys(p_event->'admin') k where k not in ('eva_user_id', 'name', 'email'))
      or jsonb_typeof(p_event->'admin'->'eva_user_id') is distinct from 'string'
      or not pedidos_private.mobipedidos_is_uuid(p_event->'admin'->>'eva_user_id')
      or jsonb_typeof(p_event->'admin'->'name') is distinct from 'string'
      or length(btrim(p_event->'admin'->>'name')) not between 2 and 120
      or jsonb_typeof(p_event->'admin'->'email') is distinct from 'string'
      or length(p_event->'admin'->>'email') > 320
      or (p_event->'admin'->>'email') !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$') then
    raise exception using errcode = 'P0001', message = 'MP-PROV-400-PAYLOAD';
  end if;
  if (p_event ? 'legal_name' and jsonb_typeof(p_event->'legal_name') not in ('string', 'null'))
    or length(p_event->>'legal_name') > 200
    or (p_event ? 'cnpj' and jsonb_typeof(p_event->'cnpj') not in ('string', 'null'))
    or (p_event->>'cnpj') !~ '^[0-9]{14}$'
    or (p_event ? 'slug' and jsonb_typeof(p_event->'slug') not in ('string', 'null'))
    or (p_event->>'slug') !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'
    or length(p_event->>'slug') not between 2 and 48
    or (p_event ? 'valid_until' and jsonb_typeof(p_event->'valid_until') not in ('string', 'null')) then
    raise exception using errcode = 'P0001', message = 'MP-PROV-400-PAYLOAD';
  end if;

  if p_event->>'valid_until' is not null then
    begin
      v_valid_until := (p_event->>'valid_until')::timestamptz;
    exception when others then
      raise exception using errcode = 'P0001', message = 'MP-PROV-400-PAYLOAD';
    end;
  end if;

  v_request_id := (p_event->>'request_id')::uuid;
  v_customer_id := lower(p_event->>'customer_id');
  v_unit_id := lower(p_event->>'customer_unit_id');
  v_subscription_id := lower(p_event->>'subscription_id');
  v_display_name := btrim(p_event->>'display_name');
  v_legal_name := nullif(btrim(coalesce(p_event->>'legal_name', '')), '');
  v_slug_hint := p_event->>'slug';
  v_admin_subject := lower(p_event->'admin'->>'eva_user_id');

  -- Idempotency (contract: integration_inbox, source 'eva', event_id = request_id).
  v_hash := encode(extensions.digest(p_event::text, 'sha256'), 'hex');
  insert into pedidos_private.integration_inbox (source, event_id, event_type, payload_hash, payload, status)
  values ('eva', v_request_id, 'mobipedidos.provision.' || v_action, v_hash,
          -- The admin e-mail is validated but never persisted by MobiPedidos.
          p_event #- '{admin,email}', 'received')
  on conflict (source, event_id) do nothing;
  get diagnostics v_inserted = row_count;

  if v_inserted = 0 then
    select * into v_inbox from pedidos_private.integration_inbox i
    where i.source = 'eva' and i.event_id = v_request_id
    for update;
    if v_inbox.payload_hash is distinct from v_hash then
      raise exception using errcode = 'P0001', message = 'MP-PROV-409-IDEMPOTENCY';
    end if;
    if v_inbox.receipt is not null then
      return v_inbox.receipt;
    end if;
    -- A received row without receipt cannot be observed after commit because
    -- the receipt is written in this same transaction; treat it as a conflict.
    raise exception using errcode = 'P0001', message = 'MP-PROV-409-IDEMPOTENCY';
  end if;

  -- Serialise commands for the same EVA unit across different request ids.
  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-eva-unit:' || v_unit_id, 0));

  if exists (
    select 1 from pedidos.eva_installations i
    where i.eva_unit_id = v_unit_id and i.eva_customer_id <> v_customer_id
  ) then
    raise exception using errcode = 'P0001', message = 'MP-PROV-409-UNIT_CONFLICT';
  end if;

  select * into v_installation from pedidos.eva_installations i
  where i.eva_customer_id = v_customer_id and i.eva_unit_id = v_unit_id
  for update;

  if v_action = 'provision' then
    if found then
      v_status := 'already_provisioned';
      v_tenant_id := v_installation.tenant_id;
      v_restaurant_id := v_installation.restaurant_id;
      update pedidos.eva_installations
      set status = 'active',
          metadata = metadata || jsonb_build_object(
            'offer_code', p_event->>'offer_code',
            'subscription_id', v_subscription_id,
            'last_request_id', v_request_id::text)
      where id = v_installation.id;
      update pedidos.restaurants set status = 'active', is_active = true
      where id = v_restaurant_id and (status <> 'active' or not is_active);
    else
      v_status := 'provisioned';
      -- EVA customer_id <-> tenant_id: reuse the tenant of any unit of the same customer.
      select i.tenant_id into v_tenant_id from pedidos.eva_installations i
      where i.eva_customer_id = v_customer_id
      order by i.created_at
      limit 1;
      if v_tenant_id is null then
        insert into pedidos.tenants (name, slug)
        values (left(coalesce(v_legal_name, v_display_name), 160),
                pedidos_private.mobipedidos_unique_slug(coalesce(v_legal_name, v_display_name), 'tenants'))
        returning id into v_tenant_id;
      end if;

      insert into pedidos.restaurants (tenant_id, name, slug)
      values (v_tenant_id, v_display_name,
              pedidos_private.mobipedidos_unique_slug(coalesce(v_slug_hint, v_display_name), 'restaurants'))
      returning id into v_restaurant_id;

      insert into pedidos.eva_installations (tenant_id, restaurant_id, eva_customer_id, eva_unit_id, status, metadata)
      values (v_tenant_id, v_restaurant_id, v_customer_id, v_unit_id, 'active', jsonb_strip_nulls(jsonb_build_object(
        'offer_code', p_event->>'offer_code',
        'subscription_id', v_subscription_id,
        'idempotency_key', p_event->>'idempotency_key',
        'legal_name', v_legal_name,
        'cnpj', p_event->>'cnpj',
        'first_request_id', v_request_id::text,
        'last_request_id', v_request_id::text)));
    end if;

    -- Default store configuration (only when missing; never overwrites merchant edits).
    insert into pedidos.store_settings (restaurant_id, config)
    values (v_restaurant_id, jsonb_build_object(
      'payment_methods', jsonb_build_array('cash', 'pix', 'credit_card', 'debit_card'),
      'delivery_enabled', true,
      'pickup_enabled', true,
      'test_mode', false))
    on conflict (restaurant_id) do nothing;

    -- Default hours: every day 10:00-23:00 in the restaurant time zone.
    insert into pedidos.business_hours (restaurant_id, day_of_week, opens_at, closes_at, is_closed)
    select v_restaurant_id, d::smallint, time '10:00', time '23:00', false
    from generate_series(0, 6) d
    on conflict (restaurant_id, day_of_week) do nothing;

    insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status, valid_until)
    values (v_tenant_id, v_restaurant_id, v_subscription_id, 'MOBIPEDIDOS', 'active', v_valid_until)
    on conflict (restaurant_id) do update
    set subscription_id = excluded.subscription_id,
        product_code = 'MOBIPEDIDOS',
        status = 'active',
        valid_until = excluded.valid_until,
        source_version = pedidos.entitlement_cache.source_version + 1;

    -- Pending store admin. Linked to a Supabase Auth user on first SSO.
    insert into pedidos_private.mobipedidos_eva_subject_mappings (tenant_id, restaurant_id, eva_subject_id, role, source_request_id)
    values (v_tenant_id, v_restaurant_id, v_admin_subject, 'merchant_owner', v_request_id)
    on conflict (restaurant_id, eva_subject_id) do update
    set role = 'merchant_owner', source_request_id = excluded.source_request_id, updated_at = now();

    select m.id into v_membership_id
    from pedidos_private.mobipedidos_eva_subject_mappings s
    join pedidos.memberships m on m.user_id = s.auth_user_id and m.restaurant_id = s.restaurant_id
    where s.restaurant_id = v_restaurant_id and s.eva_subject_id = v_admin_subject;

    v_entitlement_status := 'active';
  else
    if not found then
      raise exception using errcode = 'P0001', message = 'MP-PROV-404-INSTALLATION';
    end if;
    v_tenant_id := v_installation.tenant_id;
    v_restaurant_id := v_installation.restaurant_id;
    v_status := case v_action when 'suspend' then 'suspended' else 'revoked' end;
    v_entitlement_status := case v_action when 'suspend' then 'suspended' else 'cancelled' end;

    update pedidos.eva_installations
    set status = v_status,
        metadata = metadata || jsonb_build_object('last_request_id', v_request_id::text)
    where id = v_installation.id;

    update pedidos.entitlement_cache
    set status = v_entitlement_status,
        source_version = source_version + 1,
        valid_until = coalesce(v_valid_until, valid_until)
    where restaurant_id = v_restaurant_id;

    if v_action = 'revoke' then
      -- Revocation ends operator access immediately (RLS checks active memberships).
      -- Data is preserved; a later provision + SSO login restores access.
      update pedidos.memberships set status = 'revoked'
      where restaurant_id = v_restaurant_id and status <> 'revoked';
    end if;
  end if;

  select r.slug into v_store_slug from pedidos.restaurants r where r.id = v_restaurant_id;

  v_receipt := jsonb_build_object(
    'request_id', v_request_id,
    'action', v_action,
    'status', v_status,
    'tenant_id', v_tenant_id,
    'restaurant_id', v_restaurant_id,
    'store_slug', v_store_slug,
    'membership_id', v_membership_id,
    'entitlement_status', v_entitlement_status,
    'error_code', null,
    'retry_after_seconds', null,
    'occurred_at', pedidos_private.mobipedidos_iso_now()
  );

  update pedidos_private.integration_inbox
  set status = 'processed', processed_at = now(), receipt = v_receipt
  where source = 'eva' and event_id = v_request_id;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, action, entity_type, entity_id, after_data, request_id)
  values (v_tenant_id, v_restaurant_id, 'eva.' || v_action, 'restaurant', v_restaurant_id,
          jsonb_build_object('status', v_status, 'entitlement_status', v_entitlement_status), v_request_id::text);

  return v_receipt;
end;
$$;

revoke all on function pedidos.mobipedidos_apply_eva_provision(jsonb) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_apply_eva_provision(jsonb) to service_role;

-- 6. SSO helpers (contract section 7) ----------------------------------------

create or replace function pedidos.mobipedidos_resolve_sso_context(
  p_eva_customer_id text,
  p_eva_subject text
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_customer text := lower(btrim(coalesce(p_eva_customer_id, '')));
  v_subject text := lower(btrim(coalesce(p_eva_subject, '')));
  v_restaurant_id uuid;
  v_tenant_id uuid;
  v_slug text;
  v_installation_status text;
  v_restaurant_active boolean;
  v_entitlement_status text;
  v_valid_until timestamptz;
  v_role pedidos.membership_role;
  v_auth_user_id uuid;
begin
  if length(v_customer) not between 1 and 255 or length(v_subject) not between 1 and 255 then
    raise exception using errcode = 'P0001', message = 'MP-SSO-400-PAYLOAD';
  end if;

  -- Prefer a unit where this subject already has a mapping, then the oldest unit.
  select i.restaurant_id, i.tenant_id, r.slug, i.status, (r.is_active and r.status = 'active'),
         e.status, e.valid_until, s.role, s.auth_user_id
  into v_restaurant_id, v_tenant_id, v_slug, v_installation_status, v_restaurant_active,
       v_entitlement_status, v_valid_until, v_role, v_auth_user_id
  from pedidos.eva_installations i
  join pedidos.restaurants r on r.id = i.restaurant_id
  left join pedidos.entitlement_cache e on e.restaurant_id = i.restaurant_id
  left join pedidos_private.mobipedidos_eva_subject_mappings s
    on s.restaurant_id = i.restaurant_id and s.eva_subject_id = v_subject
  where i.eva_customer_id = v_customer
  order by (s.id is null), i.created_at
  limit 1;

  if v_restaurant_id is null then
    return jsonb_build_object('entitlement_status', 'not_provisioned');
  end if;

  if v_installation_status <> 'active' or not v_restaurant_active then
    v_entitlement_status := coalesce(nullif(v_installation_status, 'active'), 'suspended');
  elsif v_entitlement_status = 'active' and v_valid_until is not null and v_valid_until <= now() then
    v_entitlement_status := 'expired';
  end if;

  return jsonb_build_object(
    'tenant_id', v_tenant_id,
    'restaurant_id', v_restaurant_id,
    'restaurant_slug', v_slug,
    'role', coalesce(v_role, 'merchant_admin'::pedidos.membership_role),
    'auth_user_id', v_auth_user_id,
    'entitlement_status', coalesce(v_entitlement_status, 'not_provisioned')
  );
end;
$$;

revoke all on function pedidos.mobipedidos_resolve_sso_context(text, text) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_resolve_sso_context(text, text) to service_role;

create or replace function pedidos.mobipedidos_link_auth_user(
  p_eva_subject text,
  p_restaurant_id uuid,
  p_auth_user_id uuid,
  p_role pedidos.membership_role default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_subject text := lower(btrim(coalesce(p_eva_subject, '')));
  v_tenant_id uuid;
  v_mapping pedidos_private.mobipedidos_eva_subject_mappings%rowtype;
  v_membership_id uuid;
begin
  if length(v_subject) not between 1 and 255 or p_restaurant_id is null or p_auth_user_id is null then
    raise exception using errcode = 'P0001', message = 'MP-SSO-400-PAYLOAD';
  end if;

  -- Defence in depth: never link an identity to a store without an active entitlement.
  select r.tenant_id into v_tenant_id
  from pedidos.restaurants r
  join pedidos.eva_installations i on i.restaurant_id = r.id and i.status = 'active'
  join pedidos.entitlement_cache e on e.restaurant_id = r.id and e.status = 'active'
    and (e.valid_until is null or e.valid_until > now())
  where r.id = p_restaurant_id and r.is_active and r.status = 'active';
  if v_tenant_id is null then
    raise exception using errcode = 'P0001', message = 'MP-SSO-403-ENTITLEMENT';
  end if;

  insert into pedidos_private.mobipedidos_eva_subject_mappings (tenant_id, restaurant_id, eva_subject_id, role)
  values (v_tenant_id, p_restaurant_id, v_subject, coalesce(p_role, 'merchant_admin'::pedidos.membership_role))
  on conflict (restaurant_id, eva_subject_id) do nothing;

  select * into v_mapping from pedidos_private.mobipedidos_eva_subject_mappings s
  where s.restaurant_id = p_restaurant_id and s.eva_subject_id = v_subject
  for update;

  -- The subject was re-created in Auth: retire the stale user's membership.
  if v_mapping.auth_user_id is not null and v_mapping.auth_user_id <> p_auth_user_id then
    update pedidos.memberships set status = 'revoked'
    where user_id = v_mapping.auth_user_id and restaurant_id = p_restaurant_id;
  end if;

  update pedidos_private.mobipedidos_eva_subject_mappings
  set auth_user_id = p_auth_user_id,
      linked_at = coalesce(linked_at, now()),
      updated_at = now()
  where id = v_mapping.id;

  -- The mapping role is authoritative for EVA-managed identities.
  insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role, status)
  values (v_tenant_id, p_restaurant_id, p_auth_user_id, v_mapping.role, 'active')
  on conflict (user_id, restaurant_id) do update
  set status = 'active', role = excluded.role, tenant_id = excluded.tenant_id
  returning id into v_membership_id;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data)
  values (v_tenant_id, p_restaurant_id, p_auth_user_id, 'eva.sso.link', 'membership', v_membership_id,
          jsonb_build_object('role', v_mapping.role));

  return jsonb_build_object(
    'membership_id', v_membership_id,
    'tenant_id', v_tenant_id,
    'restaurant_id', p_restaurant_id,
    'role', v_mapping.role
  );
end;
$$;

revoke all on function pedidos.mobipedidos_link_auth_user(text, uuid, uuid, pedidos.membership_role) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_link_auth_user(text, uuid, uuid, pedidos.membership_role) to service_role;

-- 7. Fake handoff issue/consume (homologation only) ---------------------------

create or replace function pedidos.mobipedidos_issue_fake_eva_handoff(
  p_eva_customer_id text,
  p_eva_subject text,
  p_token_hash text,
  p_ttl_seconds integer default 120
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_expires_at timestamptz;
begin
  if length(btrim(coalesce(p_eva_customer_id, ''))) not between 1 and 255
    or length(btrim(coalesce(p_eva_subject, ''))) not between 1 and 255
    or coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$'
    or p_ttl_seconds is null or p_ttl_seconds not between 30 and 600 then
    raise exception using errcode = 'P0001', message = 'MP-SSO-400-PAYLOAD';
  end if;
  v_expires_at := now() + make_interval(secs => p_ttl_seconds);
  insert into pedidos_private.mobipedidos_fake_eva_handoffs (token_hash, eva_customer_id, eva_subject_id, expires_at)
  values (p_token_hash, lower(btrim(p_eva_customer_id)), lower(btrim(p_eva_subject)), v_expires_at);
  -- Opportunistic cleanup of old fake handoffs.
  delete from pedidos_private.mobipedidos_fake_eva_handoffs where expires_at < now() - interval '1 day';
  return jsonb_build_object('expires_at', v_expires_at);
end;
$$;

revoke all on function pedidos.mobipedidos_issue_fake_eva_handoff(text, text, text, integer) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_issue_fake_eva_handoff(text, text, text, integer) to service_role;

create or replace function pedidos.mobipedidos_consume_fake_eva_handoff(p_token_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_customer text;
  v_subject text;
begin
  if coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception using errcode = 'P0001', message = 'MP-SSO-401-HANDOFF';
  end if;
  update pedidos_private.mobipedidos_fake_eva_handoffs
  set consumed_at = now()
  where token_hash = p_token_hash and consumed_at is null and expires_at > now()
  returning eva_customer_id, eva_subject_id into v_customer, v_subject;
  if v_customer is null then
    raise exception using errcode = 'P0001', message = 'MP-SSO-401-HANDOFF';
  end if;
  return jsonb_build_object('empresaId', v_customer, 'userId', v_subject);
end;
$$;

revoke all on function pedidos.mobipedidos_consume_fake_eva_handoff(text) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_consume_fake_eva_handoff(text) to service_role;

commit;
