begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Asaas production receivables may be enabled only after a server-side connection check.
alter table public.eva_finance_gateway_provider_catalog
  drop constraint if exists eva_finance_gateway_provider_catal_external_calls_enabled_check,
  drop constraint if exists eva_finance_gateway_provider_catalog_lifecycle_state_check;
alter table public.eva_finance_gateway_provider_catalog
  add constraint eva_finance_gateway_provider_catalog_lifecycle_state_check
    check (lifecycle_state in ('disabled', 'sandbox', 'pending', 'homologation', 'active_receivables')),
  add constraint eva_finance_gateway_provider_catalog_external_calls_enabled_check
    check (provider_key = 'asaas' or external_calls_enabled = false);

alter table public.eva_finance_gateway_configs
  drop constraint if exists eva_finance_gateway_configs_external_calls_enabled_check,
  drop constraint if exists eva_finance_gateway_configs_lifecycle_state_check;
alter table public.eva_finance_gateway_configs
  add constraint eva_finance_gateway_configs_lifecycle_state_check
    check (lifecycle_state in ('disabled', 'sandbox', 'pending', 'homologation', 'active_receivables')),
  add constraint eva_finance_gateway_configs_asaas_receivables_only_check
    check (
      external_calls_enabled = false
      or (provider_key = 'asaas' and lifecycle_state = 'active_receivables')
    );

create or replace function public.eva_finance_asaas_runtime_secret()
returns text
language sql
stable
security definer
set search_path = pg_catalog, vault
as $$
  select decrypted_secret
  from vault.decrypted_secrets
  where name = 'eva_asaas_api_key'
  limit 1
$$;

revoke all on function public.eva_finance_asaas_runtime_secret() from public, anon, authenticated;
grant execute on function public.eva_finance_asaas_runtime_secret() to service_role;

create or replace function public.eva_finance_activate_asaas_receivables(
  p_empresa_id uuid,
  p_connection_verified_at timestamptz default now()
)
returns public.eva_finance_gateway_configs
language plpgsql
security definer
set search_path = pg_catalog, public, private, vault
as $$
declare
  v_config public.eva_finance_gateway_configs;
begin
  if p_empresa_id is null or not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'financial governance required' using errcode = '42501';
  end if;

  if not exists (
    select 1 from vault.secrets where name = 'eva_asaas_api_key'
  ) then
    raise exception 'asaas credential is not configured' using errcode = '22023';
  end if;

  insert into public.eva_finance_gateway_configs (
    empresa_id, provider_key, lifecycle_state, external_calls_enabled,
    configuration_metadata, created_by, updated_by
  ) values (
    p_empresa_id, 'asaas', 'active_receivables', true,
    jsonb_build_object(
      'credential_status', 'vault_registered',
      'webhook_state', 'not_registered',
      'receivables_enabled', true,
      'payouts_mode', 'c_level_manual_approval',
      'connection_verified_at', p_connection_verified_at
    ),
    auth.uid(), auth.uid()
  )
  on conflict (empresa_id, provider_key) do update
    set lifecycle_state = 'active_receivables',
        external_calls_enabled = true,
        configuration_metadata = public.eva_finance_gateway_configs.configuration_metadata
          || jsonb_build_object(
            'credential_status', 'vault_registered',
            'webhook_state', 'not_registered',
            'receivables_enabled', true,
            'payouts_mode', 'c_level_manual_approval',
            'connection_verified_at', p_connection_verified_at
          ),
        updated_by = auth.uid(),
        updated_at = now()
  returning * into v_config;

  insert into public.eva_finance_gateway_audit_events (
    empresa_id, gateway_config_id, actor_user_id, event_type, details
  ) values (
    p_empresa_id, v_config.id, auth.uid(), 'asaas.receivables.activated',
    jsonb_build_object('payouts_mode', 'c_level_manual_approval', 'connection_verified_at', p_connection_verified_at)
  );

  return v_config;
end;
$$;

revoke all on function public.eva_finance_activate_asaas_receivables(uuid, timestamptz) from public, anon;
grant execute on function public.eva_finance_activate_asaas_receivables(uuid, timestamptz) to authenticated;

comment on function public.eva_finance_asaas_runtime_secret() is
  'Server-only access to the encrypted Asaas key; executable only by service_role.';
comment on function public.eva_finance_activate_asaas_receivables(uuid, timestamptz) is
  'C-Level-only activation for Asaas receivables. It cannot activate any outgoing payment flow.';

commit;
