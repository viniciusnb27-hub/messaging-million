-- Michael remains Marketing, Communication & Commercial manager.  This grants
-- tenant-scoped financial *reporting* only: it deliberately does not make him
-- a Finance V11 governor, approver, payer or Command Bus actor.
--
-- `finance.reporting.read` is a new, read-only capability.  Do not reuse a
-- legacy finance `*.read` capability here: several historical Command Bus
-- catalog entries used those names for UPSERT commands.
begin;

insert into private.eva_capability_templates(template_key, capabilities, active)
values (
  'mcc_manager_finance_reporting_readonly',
  array[
    'sales.workspace.read', 'goals.read', 'goals.manage', 'campaign.read', 'campaign.manage',
    'finance.reporting.read'
  ],
  true
)
on conflict (template_key) do update
set capabilities = excluded.capabilities,
    active = true,
    updated_at = now();

-- Rebind only the reviewed, active MobiMedical position.  Fail closed if the
-- production identity fixture has drifted instead of broadening mcc_manager.
do $$
declare
  v_position_id uuid;
  v_matches integer;
begin
  select count(*) into v_matches
  from private.eva_org_positions position
  join public.profiles profile on profile.id = position.user_id
  join public.crm_empresas empresa on empresa.id = position.empresa_id
  where lower(profile.email) = 'michaeldiascoach@gmail.com'
    and empresa.slug = 'mobimedical-67043320000108'
    and position.position_key = 'mcc_manager'
    and position.active
    and position.active_from <= current_date
    and (position.active_until is null or position.active_until >= current_date);

  if v_matches > 1 then
    raise exception 'Expected at most one active Michael MobiMedical mcc_manager position, found %', v_matches
      using errcode = '23514';
  end if;

  if v_matches = 0 then
    raise notice 'No active Michael MobiMedical mcc_manager position was found; no finance-reporting authority was granted';
    return;
  end if;

  select position.id into v_position_id
  from private.eva_org_positions position
  join public.profiles profile on profile.id = position.user_id
  join public.crm_empresas empresa on empresa.id = position.empresa_id
  where lower(profile.email) = 'michaeldiascoach@gmail.com'
    and empresa.slug = 'mobimedical-67043320000108'
    and position.position_key = 'mcc_manager'
    and position.active
    and position.active_from <= current_date
    and (position.active_until is null or position.active_until >= current_date);

  update private.eva_org_positions
     set capability_template_key = 'mcc_manager_finance_reporting_readonly'
   where id = v_position_id;
end;
$$;

-- Keep the legacy overload because existing Finance V11 reporting RPCs use it.
-- The reporting capability may satisfy only a finite list of read checks; it
-- cannot satisfy any manage, approval, payout, closing or Command Bus gate.
create or replace function private.eva_has_capability(
  p_empresa_id uuid,
  p_user_id uuid,
  p_capability text
) returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and private.eva_is_member(p_empresa_id, p_user_id)
    and (
      '*' = any(private.eva_effective_capabilities(p_empresa_id, p_user_id))
      or p_capability = any(private.eva_effective_capabilities(p_empresa_id, p_user_id))
      or (
        p_capability = any(array[
          'finance.management.read', 'finance.dre.read', 'finance.centers.read',
          'finance.units.read', 'finance.receivables.read', 'finance.debt.read',
          'finance.cash.read', 'finance.budget.read', 'finance.planning.read',
          'bi.finance.read'
        ]::text[])
        and 'finance.reporting.read' = any(private.eva_effective_capabilities(p_empresa_id, p_user_id))
      )
    );
$$;

revoke all on function private.eva_has_capability(uuid, uuid, text) from public, anon, authenticated;

create or replace function private.eva_finance_can_view_reports(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_finance_is_c_level(p_empresa_id)
      or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.management.read')
      or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.reporting.read');
$$;

revoke all on function private.eva_finance_can_view_reports(uuid) from public, anon, authenticated;
grant execute on function private.eva_finance_can_view_reports(uuid) to authenticated;

-- Finance V11 ledger: SELECT becomes reporting-scoped; every write policy is
-- intentionally left as the explicit C-Level allow-list.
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
    execute format('drop policy if exists finance_c_level_read on public.%I', v_table);
    execute format('drop policy if exists finance_c_level_or_reporting_read on public.%I', v_table);
    execute format(
      'create policy finance_c_level_or_reporting_read on public.%I for select to authenticated using (private.eva_finance_can_view_reports(empresa_id))',
      v_table
    );
  end loop;
end;
$$;

drop policy if exists eva_finance_wallet_entries_c_level_read on public.eva_finance_wallet_entries;
create policy eva_finance_wallet_entries_c_level_or_reporting_read on public.eva_finance_wallet_entries
  for select to authenticated using (private.eva_finance_can_view_reports(empresa_id));

drop policy if exists eva_finance_commissions_read on public.eva_finance_commissions;
create policy eva_finance_commissions_read on public.eva_finance_commissions
  for select to authenticated
  using (private.eva_finance_can_view_reports(empresa_id) or private.eva_finance_can_view_own_commission(empresa_id, beneficiary_user_id));

drop policy if exists eva_finance_franchise_programs_read on public.eva_finance_franchise_programs;
create policy eva_finance_franchise_programs_read on public.eva_finance_franchise_programs
  for select to authenticated using (private.eva_finance_can_view_reports(empresa_id));

drop policy if exists eva_finance_contract_items_c_level_read on public.eva_finance_contract_items;
create policy eva_finance_contract_items_c_level_or_reporting_read on public.eva_finance_contract_items
  for select to authenticated using (private.eva_finance_can_view_reports(empresa_id));

drop policy if exists eva_finance_sales_allocations_c_level_read on public.eva_finance_sales_allocations;
create policy eva_finance_sales_allocations_c_level_or_reporting_read on public.eva_finance_sales_allocations
  for select to authenticated using (private.eva_finance_can_view_reports(empresa_id));

-- Corporate finance control read models are reports too; their mutation
-- policies remain untouched and still require their original manage gates.
drop policy if exists eva_finance_period_controls_read on public.eva_finance_period_controls;
create policy eva_finance_period_controls_read on public.eva_finance_period_controls
  for select to authenticated using (private.eva_finance_can_view_reports(empresa_id));
drop policy if exists eva_intercompany_controls_read on public.eva_intercompany_controls;
create policy eva_intercompany_controls_read on public.eva_intercompany_controls
  for select to authenticated using (private.eva_finance_can_view_reports(empresa_id));

create or replace function public.eva_finance_can_read_approval(
  p_empresa_id uuid,
  p_requested_by uuid
) returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_is_member(p_empresa_id, auth.uid())
    and (
      p_requested_by = auth.uid()
      or private.eva_finance_can_view_reports(p_empresa_id)
    );
$$;

revoke all on function public.eva_finance_can_read_approval(uuid, uuid) from public, anon;
grant execute on function public.eva_finance_can_read_approval(uuid, uuid) to authenticated;

-- The financial-intelligence model is read-only for the reporting persona.
create or replace function private.eva_financial_can_read(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_finance_can_view_reports(p_empresa_id)
      or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.planning.read');
$$;

revoke all on function private.eva_financial_can_read(uuid) from public, anon, authenticated;
grant execute on function private.eva_financial_can_read(uuid) to authenticated;

-- Fix legacy read-capability collisions in the Command Bus before any report
-- capability is introduced.  All four remain internal-only mutations.
update public.eva_command_catalog
set required_capability = 'finance.management.manage'
where command_type in (
  'operations.billing.upsert', 'finance.collection.upsert', 'finance.treasury-control.upsert'
);

update public.eva_command_catalog
set required_capability = 'finance.planning.manage'
where command_type = 'finance.planning-note.upsert';

do $$
begin
  if exists (
    select 1 from public.eva_command_catalog
    where required_capability = 'finance.reporting.read'
  ) then
    raise exception 'finance.reporting.read must never authorize a Command Bus command'
      using errcode = '23514';
  end if;
end;
$$;

comment on function private.eva_finance_can_view_reports(uuid) is
  'Tenant-scoped Finance V11 read-only reporting gate. It grants no write, approval, payout, payment, reconciliation or Command Bus authority.';

commit;
