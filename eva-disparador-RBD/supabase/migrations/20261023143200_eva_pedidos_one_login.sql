-- MobiPedidos na EVA (banco único), login único.
--
-- As migrations anteriores desta faixa copiam o MobiPedidos v2 como ele é
-- (schemas pedidos / pedidos_private). Esta troca o caminho de login: o
-- usuário do restaurante é o próprio usuário da EVA (mesmo Supabase Auth),
-- então o SSO EVA -> MobiPedidos, o handoff fake e o mapeamento de sujeito
-- deixam de existir.
--
--   * mobipedidos_apply_eva_provision: o admin da loja vira membership direto
--     (user_id = perfil EVA ativo), em vez de esperar o primeiro SSO.
--   * mobipedidos_list_team: nome vem de public.profiles; "gerido pela EVA" =
--     dono da loja.
--   * mobipedidos_change_member_role: sem o mapeamento de sujeito.
--   * Removidos: link_auth_user, resolve_sso_context, issue/consume do
--     handoff fake e as tabelas de mapeamento e de handoff fake.
--
-- Nada é aplicado em produção sem o dono pedir. Rollback: forward-fix.

begin;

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

    -- Store admin: the EVA user itself (one login, same Supabase Auth). It
    -- must be an active EVA profile; memberships keep the EVA profile id that
    -- pedidos_private.current_user_id() resolves at login.
    if not coalesce(private.eva_profile_is_active(v_admin_subject::uuid), false) then
      raise exception using errcode = 'P0001', message = 'MP-PROV-422-ADMIN';
    end if;
    insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role, status)
    values (v_tenant_id, v_restaurant_id, v_admin_subject::uuid, 'merchant_owner', 'active')
    on conflict (user_id, restaurant_id) do update
    set role = 'merchant_owner', status = 'active', version = pedidos.memberships.version + 1
    where pedidos.memberships.role <> 'merchant_owner' or pedidos.memberships.status <> 'active';

    select m.id into v_membership_id
    from pedidos.memberships m
    where m.restaurant_id = v_restaurant_id and m.user_id = v_admin_subject::uuid;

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

create or replace function pedidos.mobipedidos_list_team(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid;
  v_can_manage boolean;
  v_members jsonb;
begin
  v_uid := pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'TEAM');
  v_can_manage := pedidos_private.has_restaurant_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);

  select coalesce(jsonb_agg(jsonb_build_object(
    'membership_id', m.id,
    'role', m.role,
    'status', m.status,
    'version', m.version,
    'display_name', nullif(btrim(p.name), ''),
    -- The store owner is managed by EVA (provisioning); the rest locally.
    'eva_managed', m.role = 'merchant_owner',
    'is_self', m.user_id = v_uid,
    'created_at', m.created_at,
    'updated_at', m.updated_at
  ) order by
    (m.status = 'active') desc,
    array_position(array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'cashier', 'kitchen', 'courier', 'viewer']::pedidos.membership_role[], m.role),
    m.created_at, m.id), '[]'::jsonb)
  into v_members
  from pedidos.memberships m
  left join public.profiles p on p.id = m.user_id
  where m.restaurant_id = p_restaurant_id;

  return jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'can_manage', v_can_manage,
    'assignable_roles', case when v_can_manage
      then '["manager", "operator", "kitchen", "cashier", "courier", "viewer"]'::jsonb
      else '[]'::jsonb end,
    'members', v_members
  );
end;
$$;

create or replace function pedidos.mobipedidos_change_member_role(
  p_membership_id uuid,
  p_expected_version integer,
  p_role pedidos.membership_role
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid;
  v_target pedidos.memberships%rowtype;
  v_after pedidos.memberships%rowtype;
begin
  if p_membership_id is null or p_expected_version is null or p_role is null then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-400-PAYLOAD';
  end if;
  select m.* into v_target from pedidos.memberships m where m.id = p_membership_id;
  v_uid := pedidos_private.mobipedidos_require_role(
    v_target.restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[], 'TEAM');

  if p_role not in ('manager', 'operator', 'kitchen', 'cashier', 'courier', 'viewer') then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-422-ROLE';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('mobipedidos-team:' || v_target.restaurant_id::text, 0));
  select m.* into v_target from pedidos.memberships m where m.id = p_membership_id for update;

  if v_target.role = 'merchant_owner' then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-OWNER_MANAGED';
  end if;
  if v_target.status <> 'active' then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-INACTIVE';
  end if;
  if v_target.version <> p_expected_version then
    raise exception using errcode = 'P0001', message = 'MP-TEAM-409-VERSION_CONFLICT';
  end if;
  if v_target.role = p_role then
    return jsonb_build_object('membership_id', v_target.id, 'role', v_target.role,
      'status', v_target.status, 'version', v_target.version, 'changed', false);
  end if;
  if v_target.role = 'merchant_admin' then
    perform pedidos_private.mobipedidos_assert_admin_remains(v_target.restaurant_id, v_target.id);
  end if;

  update pedidos.memberships set role = p_role, version = version + 1
  where id = v_target.id
  returning * into v_after;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_target.tenant_id, v_target.restaurant_id, v_uid, 'team.member.role', 'membership', v_target.id,
    jsonb_build_object('role', v_target.role, 'version', v_target.version),
    jsonb_build_object('role', v_after.role, 'version', v_after.version)
  );

  return jsonb_build_object('membership_id', v_after.id, 'role', v_after.role,
    'status', v_after.status, 'version', v_after.version, 'changed', true);
end;
$$;

drop function if exists pedidos.mobipedidos_link_auth_user(text, uuid, uuid, pedidos.membership_role);
drop function if exists pedidos.mobipedidos_resolve_sso_context(text, text);
drop function if exists pedidos.mobipedidos_issue_fake_eva_handoff(text, text, text, integer);
drop function if exists pedidos.mobipedidos_consume_fake_eva_handoff(text);
drop table if exists pedidos_private.mobipedidos_fake_eva_handoffs;
drop table if exists pedidos_private.mobipedidos_eva_subject_mappings;

revoke all on function pedidos.mobipedidos_apply_eva_provision(jsonb) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_apply_eva_provision(jsonb) to service_role;

commit;
