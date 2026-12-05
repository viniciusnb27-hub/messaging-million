begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final never infers an operation from the first membership. These legacy
-- overloads remain only for migration compatibility and fail closed. Official
-- seller flows must call the empresa-bound overloads.
create or replace function public.crm_set_seller_presence(
  p_status text default 'online'
)
returns void
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  perform p_status;
  raise exception 'Legacy seller presence RPC retired; empresa_id is required'
    using errcode = '0A000';
end;
$$;

create or replace function public.crm_register_manual_sale(
  p_customer_name text,
  p_customer_phone text,
  p_product_name text,
  p_gross_amount numeric,
  p_notes text default '',
  p_lead_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  perform p_customer_name, p_customer_phone, p_product_name,
    p_gross_amount, p_notes, p_lead_id;
  raise exception 'Legacy manual sale RPC retired; empresa_id is required'
    using errcode = '0A000';
end;
$$;

revoke all on function public.crm_set_seller_presence(text)
  from public, anon, authenticated;
revoke all on function public.crm_register_manual_sale(text, text, text, numeric, text, uuid)
  from public, anon, authenticated;
grant execute on function public.crm_set_seller_presence(text),
  public.crm_register_manual_sale(text, text, text, numeric, text, uuid)
  to service_role;

commit;
