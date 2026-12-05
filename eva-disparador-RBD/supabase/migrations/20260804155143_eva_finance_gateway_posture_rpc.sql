begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Controlled, tenant-scoped gateway posture management.
-- This deliberately supports only non-secret preparation metadata. It never
-- creates credentials, turns on delivery, or grants the browser direct writes.

create or replace function private.eva_finance_gateway_metadata_is_safe(p_metadata jsonb)
returns boolean
language sql
immutable
set search_path = pg_catalog
as $$
  select jsonb_typeof(coalesce(p_metadata, '{}'::jsonb)) = 'object'
    and not exists (
      select 1
        from jsonb_each(coalesce(p_metadata, '{}'::jsonb)) as entry(key, value)
       where entry.key not in ('credential_status', 'webhook_state', 'test_mode', 'reconciliation_mode')
          or (entry.key = 'credential_status' and entry.value not in ('"not_stored"'::jsonb, '"vault_required"'::jsonb))
          or (entry.key = 'webhook_state' and entry.value not in ('"disabled"'::jsonb, '"not_registered"'::jsonb))
          or (entry.key = 'test_mode' and jsonb_typeof(entry.value) <> 'boolean')
          or (entry.key = 'reconciliation_mode' and entry.value not in ('"manual"'::jsonb, '"manual_import"'::jsonb))
    );
$$;

revoke all on function private.eva_finance_gateway_metadata_is_safe(jsonb) from public, anon, authenticated;

create or replace function public.set_eva_finance_gateway_posture(
  p_empresa_id uuid,
  p_provider_key text,
  p_lifecycle_state text,
  p_metadata jsonb default '{}'::jsonb
)
returns public.eva_finance_gateway_configs
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_config public.eva_finance_gateway_configs;
begin
  if p_empresa_id is null
     or p_provider_key not in ('asaas', 'mercado_pago', 'c6')
     or p_lifecycle_state not in ('disabled', 'sandbox', 'pending', 'homologation')
     or not private.eva_finance_gateway_metadata_is_safe(p_metadata) then
    raise exception 'invalid gateway posture payload' using errcode = '22023';
  end if;

  if not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'financial governance required' using errcode = '42501';
  end if;

  insert into public.eva_finance_gateway_configs (
    empresa_id, provider_key, lifecycle_state, external_calls_enabled,
    configuration_metadata, created_by, updated_by
  ) values (
    p_empresa_id, p_provider_key, p_lifecycle_state, false,
    coalesce(p_metadata, '{}'::jsonb), auth.uid(), auth.uid()
  )
  on conflict (empresa_id, provider_key) do update
    set lifecycle_state = excluded.lifecycle_state,
        external_calls_enabled = false,
        configuration_metadata = excluded.configuration_metadata,
        updated_by = auth.uid(),
        updated_at = now()
  returning * into v_config;

  return v_config;
end;
$$;

revoke all on function public.set_eva_finance_gateway_posture(uuid, text, text, jsonb) from public, anon;
grant execute on function public.set_eva_finance_gateway_posture(uuid, text, text, jsonb) to authenticated, service_role;

comment on function public.set_eva_finance_gateway_posture(uuid, text, text, jsonb) is
  'C-Level-only tenant posture update. It accepts a strict non-secret metadata allowlist and forces all external calls off.';

commit;
