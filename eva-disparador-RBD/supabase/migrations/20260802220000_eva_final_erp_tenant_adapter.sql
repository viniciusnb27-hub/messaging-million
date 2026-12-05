begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed:
-- - INSERT into private.crm_erp_company_config that copied the legacy
--   public.crm_erp_server_config ERP/Cofre credentials to the single company
--   found in public.crm_erp_integrations (production secrets tied to a real
--   tenant).
-- - INSERT ... ON CONFLICT DO UPDATE into public.erp_company_adapters that
--   enabled the legacy ERP adapter for that same company (row tied to a real
--   tenant).

create schema if not exists private;

create table if not exists private.crm_erp_company_config (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  config_key text not null check (
    config_key in (
      'ERP_API_URL',
      'ERP_CRM_API_KEY',
      'ERP_CRM_WEBHOOK_SECRET',
      'ERP_TENANT_ID',
      'COFRE_CRM_API_BASE_URL',
      'COFRE_CRM_API_TOKEN'
    )
  ),
  config_value text not null check (length(btrim(config_value)) between 1 and 4096),
  active boolean not null default true,
  rotated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, config_key)
);

alter table private.crm_erp_company_config enable row level security;
alter table private.crm_erp_company_config force row level security;
revoke all on table private.crm_erp_company_config from public, anon, authenticated;
grant select, insert, update, delete on table private.crm_erp_company_config to service_role;

create table if not exists public.erp_company_adapters (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  provider text not null default 'paglog' check (provider in ('paglog', 'native', 'custom')),
  enabled boolean not null default false,
  status text not null default 'configuration_required'
    check (status in ('configuration_required', 'ready', 'degraded', 'disabled')),
  external_tenant_id uuid,
  last_health_at timestamptz,
  last_health_status text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.erp_company_adapters enable row level security;
revoke all on table public.erp_company_adapters from public, anon;
grant select on table public.erp_company_adapters to authenticated;
grant all on table public.erp_company_adapters to service_role;

drop policy if exists erp_company_adapters_member_read on public.erp_company_adapters;
create policy erp_company_adapters_member_read
  on public.erp_company_adapters
  for select
  to authenticated
  using (private.crm_can_access_empresa(empresa_id));

create or replace function public.get_crm_erp_company_config(
  p_empresa_id uuid,
  requested_key text
)
returns text
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  result text;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden';
  end if;
  if p_empresa_id is null or requested_key is null then
    raise exception 'invalid_config_request';
  end if;

  select config.config_value
    into result
  from private.crm_erp_company_config config
  join public.erp_company_adapters adapter
    on adapter.empresa_id = config.empresa_id
  where config.empresa_id = p_empresa_id
    and config.config_key = requested_key
    and config.active
    and adapter.enabled
    and adapter.status in ('ready', 'degraded');

  return coalesce(result, '');
end;
$$;

revoke all on function public.get_crm_erp_company_config(uuid, text)
  from public, anon, authenticated;
grant execute on function public.get_crm_erp_company_config(uuid, text)
  to service_role;

alter table public.erp_integration_outbox
  add column if not exists dead_lettered_at timestamptz,
  add column if not exists replayed_at timestamptz,
  add column if not exists replayed_by uuid references auth.users(id) on delete set null;

alter table public.erp_integration_outbox
  drop constraint if exists erp_integration_outbox_idempotency_key_key;
drop index if exists public.erp_integration_outbox_idempotency_key_key;
create unique index if not exists erp_integration_outbox_empresa_idempotency_key
  on public.erp_integration_outbox (empresa_id, idempotency_key);

create index if not exists erp_integration_outbox_dead_letter_idx
  on public.erp_integration_outbox (empresa_id, dead_lettered_at desc)
  where status = 'dead_letter';

create or replace function public.claim_erp_integration_outbox(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.erp_integration_outbox
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100 or p_worker_id is null then
    raise exception 'invalid_claim_request';
  end if;

  return query
  with eligible as (
    select outbox.id
    from public.erp_integration_outbox outbox
    join public.erp_company_adapters adapter
      on adapter.empresa_id = outbox.empresa_id
     and adapter.enabled
     and adapter.status in ('ready', 'degraded')
    where outbox.attempts < 10
      and (
        (outbox.status in ('pending', 'failed') and outbox.next_attempt_at <= now())
        or (
          outbox.status = 'processing'
          and (outbox.claimed_at is null or outbox.claimed_at < now() - interval '10 minutes')
        )
      )
    order by outbox.created_at
    for update of outbox skip locked
    limit p_limit
  ),
  claimed as (
    update public.erp_integration_outbox outbox
    set status = 'processing',
        attempts = outbox.attempts + 1,
        claimed_at = now(),
        claim_token = p_worker_id,
        updated_at = now(),
        last_error = case
          when outbox.status = 'processing'
            then coalesce(outbox.last_error, 'worker_claim_recovered')
          else outbox.last_error
        end
    from eligible
    where outbox.id = eligible.id
    returning outbox.*
  )
  select * from claimed;
end;
$$;

revoke all on function public.claim_erp_integration_outbox(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_erp_integration_outbox(integer, uuid)
  to service_role;

create or replace function public.requeue_erp_integration_outbox(
  p_empresa_id uuid,
  p_outbox_id uuid
)
returns public.erp_integration_outbox
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  result public.erp_integration_outbox;
begin
  if auth.uid() is null or not private.crm_can_manage_empresa(p_empresa_id) then
    raise exception 'forbidden';
  end if;

  update public.erp_integration_outbox outbox
  set status = 'pending',
      attempts = 0,
      next_attempt_at = now(),
      last_error = null,
      claimed_at = null,
      claim_token = null,
      dead_lettered_at = null,
      replayed_at = now(),
      replayed_by = auth.uid(),
      updated_at = now()
  where outbox.id = p_outbox_id
    and outbox.empresa_id = p_empresa_id
    and outbox.status in ('failed', 'dead_letter')
  returning outbox.* into result;

  if result.id is null then
    raise exception 'outbox_not_replayable';
  end if;

  return result;
end;
$$;

revoke all on function public.requeue_erp_integration_outbox(uuid, uuid)
  from public, anon;
grant execute on function public.requeue_erp_integration_outbox(uuid, uuid)
  to authenticated, service_role;

commit;
