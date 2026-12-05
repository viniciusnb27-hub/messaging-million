begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Keep the lifecycle RPC under the caller's RLS context. The campaign and
-- company tables already carry tenant policies; contacts receive equivalent
-- write policies below.
alter function public.record_cofre_campaign_state(
  text, uuid, text, text, text, text, text, jsonb
) security invoker;

grant insert, update on public.crm_company_product_contacts to authenticated;

create policy crm_company_product_contacts_member_insert
  on public.crm_company_product_contacts
  for insert to authenticated
  with check (private.crm_can_access_empresa(empresa_id));

create policy crm_company_product_contacts_member_update
  on public.crm_company_product_contacts
  for update to authenticated
  using (private.crm_can_access_empresa(empresa_id))
  with check (private.crm_can_access_empresa(empresa_id));

-- Reservations are a backend-only coordination table. An explicit deny
-- policy documents that browser roles cannot read or mutate it and keeps the
-- RLS posture visible to database advisors.
create policy crm_campaign_recipient_reservations_browser_deny
  on public.crm_campaign_recipient_reservations
  for all to anon, authenticated
  using (false)
  with check (false);

create index if not exists crm_campaign_reservations_snapshot_idx
  on public.crm_campaign_recipient_reservations (snapshot_id);
create index if not exists crm_campaign_reservations_snapshot_recipient_idx
  on public.crm_campaign_recipient_reservations (snapshot_recipient_id);
create index if not exists crm_campaign_reservations_reserved_by_idx
  on public.crm_campaign_recipient_reservations (reserved_by)
  where reserved_by is not null;
create index if not exists crm_company_product_contacts_company_ref_idx
  on public.crm_company_product_contacts (company_ref_id);
create index if not exists crm_company_product_contacts_actor_idx
  on public.crm_company_product_contacts (last_actor_user_id)
  where last_actor_user_id is not null;

commit;
