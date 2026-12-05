-- Finance governance is an explicit allow-list, not an admin role, profile name
-- or mutable browser permission. The allow-list starts empty on purpose: a
-- reviewed operator must insert the three verified profile UUIDs before finance
-- actions are enabled. This fails closed if identity data is incomplete.

create schema if not exists private;

create table if not exists private.eva_finance_governance_members (
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  user_id uuid not null references public.profiles(id) on delete restrict,
  governance_role text not null default 'c_level' check (governance_role = 'c_level'),
  active boolean not null default true,
  seeded_by text not null default 'migration',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, user_id)
);

revoke all on table private.eva_finance_governance_members from public, anon, authenticated;

create or replace function private.eva_finance_is_c_level(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from private.eva_finance_governance_members governance
    join public.crm_empresa_members membership
      on membership.empresa_id = governance.empresa_id
     and membership.user_id = governance.user_id
     and membership.active
    where governance.empresa_id = p_empresa_id
      and governance.user_id = (select auth.uid())
      and governance.governance_role = 'c_level'
      and governance.active
  );
$$;

revoke all on function private.eva_finance_is_c_level(uuid) from public;
grant execute on function private.eva_finance_is_c_level(uuid) to authenticated;

-- Finance management is C-Level only. Sellers and franchises use the separate
-- own-commission/own-wallet policies and cannot browse tenant financial data.
do $$
declare
  v_table text;
begin
  foreach v_table in array array[
    'eva_finance_settings', 'eva_finance_customers', 'eva_finance_offers',
    'eva_finance_contracts', 'eva_finance_installments', 'eva_finance_payments',
    'eva_finance_receivables', 'eva_finance_payables', 'eva_finance_commission_rules',
    'eva_finance_payouts', 'eva_finance_event_inbox', 'eva_finance_event_outbox',
    'eva_finance_audit_events', 'eva_finance_migration_runs',
    'eva_finance_legacy_tenant_mappings', 'eva_finance_import_exceptions',
    'eva_finance_tenant_legal_identities'
  ] loop
    execute format('drop policy if exists eva_finance_read on public.%I', v_table);
    execute format('drop policy if exists eva_finance_write on public.%I', v_table);
    -- Policy names are scoped to a table. Keeping them short avoids PostgreSQL's
    -- 63-character identifier truncation for the legacy mapping tables.
    execute format('drop policy if exists finance_c_level_read on public.%I', v_table);
    execute format('drop policy if exists finance_c_level_write on public.%I', v_table);
    execute format(
      'create policy finance_c_level_read on public.%I for select to authenticated using (private.eva_finance_is_c_level(empresa_id))',
      v_table
    );
    execute format(
      'create policy finance_c_level_write on public.%I for all to authenticated using (private.eva_finance_is_c_level(empresa_id)) with check (private.eva_finance_is_c_level(empresa_id))',
      v_table
    );
  end loop;
end;
$$;

drop policy if exists eva_finance_commissions_read on public.eva_finance_commissions;
create policy eva_finance_commissions_read on public.eva_finance_commissions
  for select to authenticated
  using (
    private.eva_finance_is_c_level(empresa_id)
    or private.eva_finance_can_view_own_commission(empresa_id, beneficiary_user_id)
  );

drop policy if exists eva_finance_franchise_programs_read on public.eva_finance_franchise_programs;
create policy eva_finance_franchise_programs_read on public.eva_finance_franchise_programs
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));

-- The finance lifecycle performs privileged writes through SECURITY DEFINER
-- routines. Keep their ACL explicit after the C-Level function is replaced.
revoke all on function public.eva_finance_release_wallet_entry(uuid, text) from public;
grant execute on function public.eva_finance_release_wallet_entry(uuid, text) to authenticated;
revoke all on function public.eva_finance_allocate_contract_sale(uuid, uuid, text, text) from public;
grant execute on function public.eva_finance_allocate_contract_sale(uuid, uuid, text, text) to authenticated;
revoke all on function public.eva_finance_allocate_contract_franchise_profit_share(uuid, uuid, bigint, text) from public;
grant execute on function public.eva_finance_allocate_contract_franchise_profit_share(uuid, uuid, bigint, text) to authenticated;
revoke all on function public.eva_finance_confirm_internal_payment(uuid, uuid, text, bigint, timestamptz, text) from public;
grant execute on function public.eva_finance_confirm_internal_payment(uuid, uuid, text, bigint, timestamptz, text) to authenticated;
revoke all on function public.eva_finance_reverse_internal_payment(uuid, text) from public;
grant execute on function public.eva_finance_reverse_internal_payment(uuid, text) to authenticated;

revoke all on function private.eva_finance_audit(uuid, text, text, uuid, text, jsonb, jsonb) from public;
revoke all on function private.eva_finance_validate_contract_scope() from public;
revoke all on function private.eva_finance_create_wallet_entry_from_commission() from public;

comment on table private.eva_finance_governance_members is
  'Explicit C-Level finance allow-list. Starts empty (fail closed); a reviewed UUID-only seed is required to enable finance governance.';
