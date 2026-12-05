begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final operation-scoped seller and supervisor RPCs.
-- Every browser operation id is revalidated against auth.uid() before data access.
create or replace function public.crm_register_manual_sale(
  p_empresa_id uuid,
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
declare
  v_sale_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sessao obrigatoria.' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.crm_empresas empresa on empresa.id = member.empresa_id
    where member.empresa_id = p_empresa_id
      and member.user_id = auth.uid()
      and member.active
      and empresa.active
      and member.role::text = 'seller'
  ) then
    raise exception 'Vendedor nao autorizado nesta operacao.' using errcode = '42501';
  end if;

  if coalesce(length(trim(p_customer_name)), 0) < 2
    or coalesce(length(trim(p_product_name)), 0) < 2
    or coalesce(p_gross_amount, 0) <= 0
  then
    raise exception 'Informe cliente, produto e valor valido.' using errcode = '22023';
  end if;

  if p_lead_id is not null and not exists (
    select 1
    from public.crm_leads lead
    where lead.id = p_lead_id
      and lead.empresa_id = p_empresa_id
      and lead.assigned_seller_id = auth.uid()
  ) then
    raise exception 'Lead nao autorizado nesta operacao.' using errcode = '42501';
  end if;

  insert into public.crm_manual_sales (
    empresa_id,
    seller_id,
    lead_id,
    customer_name,
    customer_phone,
    product_name,
    gross_amount,
    notes
  )
  values (
    p_empresa_id,
    auth.uid(),
    p_lead_id,
    trim(p_customer_name),
    nullif(trim(coalesce(p_customer_phone, '')), ''),
    trim(p_product_name),
    p_gross_amount,
    trim(coalesce(p_notes, ''))
  )
  returning id into v_sale_id;

  insert into public.crm_lead_audit_events (
    empresa_id,
    lead_id,
    actor_user_id,
    source,
    action,
    metadata
  )
  values (
    p_empresa_id,
    p_lead_id,
    auth.uid(),
    'seller_workspace',
    'manual_sale_submitted',
    jsonb_build_object('manual_sale_id', v_sale_id)
  );

  return v_sale_id;
end;
$$;

revoke all on function public.crm_register_manual_sale(
  uuid, text, text, text, numeric, text, uuid
) from public, anon;
grant execute on function public.crm_register_manual_sale(
  uuid, text, text, text, numeric, text, uuid
) to authenticated, service_role;

revoke execute on function public.crm_register_manual_sale(
  text, text, text, numeric, text, uuid
) from authenticated;
grant execute on function public.crm_register_manual_sale(
  text, text, text, numeric, text, uuid
) to service_role;

create or replace function public.crm_supervisor_team_status(p_empresa_id uuid)
returns table (
  seller_id uuid,
  seller_name text,
  seller_email text,
  group_name text,
  status text,
  last_seen_at timestamptz
)
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.uid() is null then
    raise exception 'Sessao obrigatoria.' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.crm_empresas empresa on empresa.id = member.empresa_id
    where member.empresa_id = p_empresa_id
      and member.user_id = auth.uid()
      and member.active
      and empresa.active
      and member.role::text in ('supervisor', 'sales_manager', 'franchise_manager')
  ) then
    raise exception 'Supervisor nao autorizado nesta operacao.' using errcode = '42501';
  end if;

  return query
  select
    group_member.seller_id,
    profile.name,
    profile.email,
    seller_group.name,
    coalesce(presence.status, 'offline'),
    presence.last_seen_at
  from public.seller_group_members group_member
  join public.seller_groups seller_group
    on seller_group.id = group_member.group_id
   and seller_group.empresa_id = p_empresa_id
   and seller_group.active
  join public.profiles profile on profile.id = group_member.seller_id
  left join public.seller_presence presence
    on presence.seller_id = group_member.seller_id
   and presence.empresa_id = p_empresa_id
  where group_member.active
    and private.crm_is_group_supervisor(auth.uid(), group_member.group_id)
  order by seller_group.name, profile.name;
end;
$$;

revoke all on function public.crm_supervisor_team_status(uuid) from public, anon;
grant execute on function public.crm_supervisor_team_status(uuid) to authenticated, service_role;

revoke execute on function public.crm_supervisor_team_status() from authenticated;
grant execute on function public.crm_supervisor_team_status() to service_role;

revoke execute on function public.crm_set_seller_presence(text) from authenticated;
grant execute on function public.crm_set_seller_presence(text) to service_role;

comment on function public.crm_register_manual_sale(uuid, text, text, text, numeric, text, uuid) is
  'Registers a manual seller sale only after validating the selected EVA operation.';
comment on function public.crm_supervisor_team_status(uuid) is
  'Returns seller presence only for groups supervised by auth.uid() in the selected EVA operation.';

commit;
