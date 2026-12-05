begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the INSERT ... ON CONFLICT into private.crm_campaign_sync_workload_key
-- that stored the production workload key hash. That value is credential
-- material for the production VPS bridge; a replay must not carry it, and the
-- table is expected to be seeded out of band in each environment.

-- Server-only key for the CRM bridge to process the private campaign outbox.
-- The raw key lives only in the VPS environment. This database stores its hash.
create table if not exists private.crm_campaign_sync_workload_key (
  singleton boolean primary key default true check (singleton),
  key_hash text not null,
  rotated_at timestamptz not null default now()
);

alter table private.crm_campaign_sync_workload_key enable row level security;
revoke all on table private.crm_campaign_sync_workload_key from public, anon, authenticated;
grant select on table private.crm_campaign_sync_workload_key to service_role;

create or replace function private.crm_verify_campaign_sync_workload_key(p_workload_key text)
returns void
language plpgsql
security definer
set search_path = private, extensions
as $$
begin
  if coalesce(length(p_workload_key), 0) < 32
     or not exists (
       select 1
       from private.crm_campaign_sync_workload_key
       where singleton
         and key_hash = encode(extensions.digest(p_workload_key, 'sha256'), 'hex')
     ) then
    raise exception 'campaign sync workload key rejected' using errcode = '42501';
  end if;
end;
$$;

revoke all on function private.crm_verify_campaign_sync_workload_key(text) from public, anon, authenticated;

drop function if exists public.crm_claim_campaign_lead_sync_outbox(integer);
drop function if exists public.crm_complete_campaign_lead_sync_outbox(uuid, boolean, text);

create or replace function public.crm_claim_campaign_lead_sync_outbox(
  p_limit integer default 100,
  p_workload_key text default null
)
returns table (
  outbox_id uuid, idempotency_key text, source_system text, source_lead_id bigint,
  source_cnpj_digits text, person_type text, phone_hash text, empresa_id uuid,
  client_company_name text, campaign_id uuid, campaign_name text, offered_product text,
  event_type text, response_text text, qualification jsonb, occurred_at timestamptz
)
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
begin
  perform private.crm_verify_campaign_sync_workload_key(p_workload_key);
  return query
  with picked as (
    select outbox.id
    from private.crm_campaign_lead_sync_outbox outbox
    where outbox.status in ('pending', 'failed') and outbox.next_attempt_at <= now()
    order by outbox.created_at
    for update skip locked
    limit least(greatest(coalesce(p_limit, 100), 1), 250)
  ), claimed as (
    update private.crm_campaign_lead_sync_outbox outbox
    set status = 'processing', attempts = attempts + 1, updated_at = now()
    from picked where outbox.id = picked.id
    returning outbox.id, outbox.journey_id
  )
  select claimed.id, journey.idempotency_key, journey.source_system, journey.source_lead_id,
    journey.source_cnpj_digits, journey.person_type, journey.phone_hash, journey.empresa_id,
    empresa.name, journey.campaign_id, campaign.name, journey.offered_product, journey.event_type,
    journey.response_text, journey.qualification, journey.occurred_at
  from claimed
  join public.crm_campaign_lead_journey journey on journey.id = claimed.journey_id
  join public.blast_campaigns campaign on campaign.id = journey.campaign_id
  left join public.crm_empresas empresa on empresa.id = journey.empresa_id;
end;
$$;

create or replace function public.crm_complete_campaign_lead_sync_outbox(
  p_outbox_id uuid,
  p_delivered boolean,
  p_error text default null,
  p_workload_key text default null
)
returns boolean
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
begin
  perform private.crm_verify_campaign_sync_workload_key(p_workload_key);
  update private.crm_campaign_lead_sync_outbox
  set status = case when p_delivered then 'delivered' else 'failed' end,
      delivered_at = case when p_delivered then now() else null end,
      last_error = case when p_delivered then null else left(coalesce(p_error, 'Falha de integracao'), 500) end,
      next_attempt_at = case when p_delivered then now() else now() + make_interval(secs => least(3600, 30 * (2 ^ least(attempts, 6))::integer)) end,
      updated_at = now()
  where id = p_outbox_id and status = 'processing';
  return found;
end;
$$;

revoke all on function public.crm_claim_campaign_lead_sync_outbox(integer, text) from public;
revoke all on function public.crm_complete_campaign_lead_sync_outbox(uuid, boolean, text, text) from public;
grant execute on function public.crm_claim_campaign_lead_sync_outbox(integer, text) to anon, authenticated, service_role;
grant execute on function public.crm_complete_campaign_lead_sync_outbox(uuid, boolean, text, text) to anon, authenticated, service_role;

commit;
