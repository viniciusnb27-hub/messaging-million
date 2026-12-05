-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610010002_property_lease_bundle.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Coordinates optional property/counterparty creation and lease setup in one
-- transaction. Existing guarded commands retain their validation and permission
-- checks; any failure rolls back every step.
create or replace function gestor.command_create_property_lease_bundle(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, auth, extensions, pg_temp
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_scope text := 'asset:create_property_lease_bundle';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_request jsonb;
  v_property jsonb := coalesce(input->'property', '{}'::jsonb);
  v_counterparty jsonb := coalesce(input->'counterparty', '{}'::jsonb);
  v_lease jsonb := coalesce(input->'lease', '{}'::jsonb);
  v_property_mode text;
  v_counterparty_mode text;
  v_property_result jsonb;
  v_counterparty_result jsonb;
  v_lease_result jsonb;
  v_asset_id uuid;
  v_counterparty_id uuid;
  v_child_key text;
  v_response jsonb;
begin
  if target_org_id is null then raise exception 'organizationId is required'; end if;
  if v_key is null or length(v_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  if jsonb_typeof(v_property) <> 'object'
     or jsonb_typeof(v_counterparty) <> 'object'
     or jsonb_typeof(v_lease) <> 'object' then
    raise exception 'property, counterparty, and lease must be objects';
  end if;

  -- Encryption uses a random nonce. Exclude ciphertexts from the retry hash;
  -- deterministic identifier/contact hashes still bind the request contents.
  v_request := jsonb_set(
    input,
    '{counterparty}',
    v_counterparty - 'encryptedPrivateData'
      - 'billingContactCiphertext'
      - 'billingEmailCiphertext',
    true
  );
  v_request := jsonb_set(
    v_request,
    '{property}',
    v_property - 'encryptedRegistryData',
    true
  );

  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, v_request);
  if v_cached is not null then return v_cached; end if;

  v_property_mode := upper(coalesce(
    nullif(input->>'propertyMode', ''),
    nullif(v_property->>'mode', ''),
    case when nullif(v_property->>'assetId', '') is not null then 'EXISTING' else 'NEW' end
  ));
  if v_property_mode = 'NEW' then
    v_child_key := encode(extensions.digest(
      target_org_id::text || ':' || v_scope || ':' || v_key || ':property', 'sha256'
    ), 'hex');
    v_property_result := gestor.command_create_property(
      (v_property - 'mode' - 'assetId') || jsonb_build_object(
        'organizationId', target_org_id,
        'idempotencyKey', v_child_key
      )
    );
    v_asset_id := (v_property_result->>'assetId')::uuid;
  elsif v_property_mode = 'EXISTING' then
    v_asset_id := nullif(v_property->>'assetId', '')::uuid;
    if v_asset_id is null or not exists (
      select 1 from gestor.business_assets a
      where a.id = v_asset_id
        and a.organization_id = target_org_id
        and a.asset_type = 'PROPERTY'
    ) then
      raise exception 'property not found';
    end if;
    v_property_result := jsonb_build_object(
      'assetId', v_asset_id,
      'assetType', 'PROPERTY',
      'reused', true
    );
  else
    raise exception 'invalid property mode';
  end if;

  v_counterparty_mode := upper(coalesce(
    nullif(input->>'counterpartyMode', ''),
    nullif(v_counterparty->>'mode', ''),
    case when nullif(v_counterparty->>'counterpartyId', '') is not null then 'EXISTING' else 'NEW' end
  ));
  if v_counterparty_mode = 'NEW' then
    v_child_key := encode(extensions.digest(
      target_org_id::text || ':' || v_scope || ':' || v_key || ':counterparty', 'sha256'
    ), 'hex');
    v_counterparty_result := gestor.command_upsert_counterparty(
      (v_counterparty - 'mode' - 'counterpartyId') || jsonb_build_object(
        'organizationId', target_org_id,
        'idempotencyKey', v_child_key
      )
    );
    v_counterparty_id := (v_counterparty_result->>'counterpartyId')::uuid;
  elsif v_counterparty_mode = 'EXISTING' then
    v_counterparty_id := nullif(v_counterparty->>'counterpartyId', '')::uuid;
    if v_counterparty_id is null or not exists (
      select 1 from gestor.counterparties cp
      where cp.id = v_counterparty_id
        and cp.organization_id = target_org_id
        and cp.status = 'ACTIVE'
    ) then
      raise exception 'active counterparty not found';
    end if;
    v_counterparty_result := jsonb_build_object(
      'counterpartyId', v_counterparty_id,
      'reused', true
    );
  else
    raise exception 'invalid counterparty mode';
  end if;

  v_child_key := encode(extensions.digest(
    target_org_id::text || ':' || v_scope || ':' || v_key || ':lease', 'sha256'
  ), 'hex');
  v_lease_result := gestor.command_create_property_lease(
    (v_lease - 'assetId' - 'counterpartyId') || jsonb_build_object(
      'organizationId', target_org_id,
      'idempotencyKey', v_child_key,
      'assetId', v_asset_id,
      'counterpartyId', v_counterparty_id
    )
  );

  v_response := jsonb_build_object(
    'property', v_property_result,
    'counterparty', v_counterparty_result,
    'lease', v_lease_result
  );
  perform gestor_private.save_idempotent_response(
    target_org_id, v_scope, v_key, v_request, v_response
  );
  return v_response;
end;
$$;

revoke all on function gestor.command_create_property_lease_bundle(jsonb) from public, anon;
grant execute on function gestor.command_create_property_lease_bundle(jsonb) to authenticated, service_role;

commit;

reset search_path;
