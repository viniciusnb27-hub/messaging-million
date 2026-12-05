begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Temporary compatibility for the currently active pre-cutover bundle.  A
-- legacy signature is allowed only when the caller has exactly one eligible
-- active operation; it must never select an arbitrary membership.
create or replace function private.eva_legacy_single_empresa(
  p_capability text,
  p_seller_only boolean default false
)
returns uuid
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresas uuid[];
begin
  if auth.uid() is null then
    raise exception 'authenticated operation required' using errcode = '42501';
  end if;

  select array_agg(member.empresa_id order by member.empresa_id)
    into v_empresas
  from public.crm_empresa_members member
  join public.crm_empresas empresa on empresa.id = member.empresa_id and empresa.active
  where member.user_id = auth.uid()
    and member.active
    and (
      (p_seller_only and member.role::text = 'seller')
      or (
        not p_seller_only
        and private.user_has_empresa_capability(auth.uid(), member.empresa_id, p_capability)
      )
    );

  if coalesce(cardinality(v_empresas), 0) <> 1 then
    raise exception 'exactly one authorized active operation is required'
      using errcode = '42501';
  end if;
  return v_empresas[1];
end;
$$;

revoke all on function private.eva_legacy_single_empresa(text, boolean)
  from public, anon, authenticated, service_role;

create or replace function public.crm_set_seller_presence(p_status text default 'online')
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  perform public.crm_set_seller_presence(
    private.eva_legacy_single_empresa('seller', true),
    p_status
  );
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
set search_path = pg_catalog, public, private
as $$
begin
  return public.crm_register_manual_sale(
    private.eva_legacy_single_empresa('seller', true),
    p_customer_name, p_customer_phone, p_product_name, p_gross_amount, p_notes, p_lead_id
  );
end;
$$;

create or replace function public.get_operational_report(p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  return public.get_operational_report(
    private.eva_legacy_single_empresa('reports:view', false),
    coalesce(p_filters, '{}'::jsonb)
  );
end;
$$;

create or replace function public.get_email_operational_report(p_filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  return public.get_email_operational_report(
    private.eva_legacy_single_empresa('reports:view', false),
    coalesce(p_filters, '{}'::jsonb)
  );
end;
$$;

revoke all on function public.crm_set_seller_presence(text),
  public.crm_register_manual_sale(text, text, text, numeric, text, uuid),
  public.get_operational_report(jsonb),
  public.get_email_operational_report(jsonb)
  from public, anon, service_role;
grant execute on function public.crm_set_seller_presence(text),
  public.crm_register_manual_sale(text, text, text, numeric, text, uuid),
  public.get_operational_report(jsonb),
  public.get_email_operational_report(jsonb)
  to authenticated;

commit;
