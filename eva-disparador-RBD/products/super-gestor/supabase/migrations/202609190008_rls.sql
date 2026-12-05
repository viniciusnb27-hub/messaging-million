begin;

grant usage on schema app to authenticated, service_role;
grant execute on function app.is_active_member(uuid) to authenticated, service_role;
grant execute on function app.has_permission(uuid, text) to authenticated, service_role;
grant execute on function app.next_number(uuid, text) to service_role;
grant execute on function app.claim_inbox_events(text, integer) to service_role;
grant execute on function app.claim_outbox_events(text, integer) to service_role;
grant execute on function app.enqueue_outbox(uuid, text, text, text, uuid, uuid, jsonb) to service_role;

alter table public.organizations enable row level security;
alter table public.profiles enable row level security;
alter table public.permissions enable row level security;
alter table public.roles enable row level security;
alter table public.organization_memberships enable row level security;
alter table public.role_permissions enable row level security;
alter table public.membership_roles enable row level security;

create policy organizations_member_read
on public.organizations for select
to authenticated
using (app.is_active_member(id));

create policy profiles_self_read
on public.profiles for select
to authenticated
using (id = auth.uid());

create policy profiles_self_update
on public.profiles for update
to authenticated
using (id = auth.uid())
with check (id = auth.uid());

create policy permissions_authenticated_read
on public.permissions for select
to authenticated
using (true);

create policy memberships_member_read
on public.organization_memberships for select
to authenticated
using (app.is_active_member(organization_id));

create policy roles_member_read
on public.roles for select
to authenticated
using (organization_id is null or app.is_active_member(organization_id));

create policy role_permissions_member_read
on public.role_permissions for select
to authenticated
using (
  exists (
    select 1
    from public.roles r
    where r.id = role_id
      and (r.organization_id is null or app.is_active_member(r.organization_id))
  )
);

create policy membership_roles_member_read
on public.membership_roles for select
to authenticated
using (
  exists (
    select 1
    from public.organization_memberships m
    where m.id = membership_id
      and app.is_active_member(m.organization_id)
  )
);

do $$
declare
  table_record record;
begin
  for table_record in
    select table_schema, table_name
    from information_schema.columns
    where table_schema = 'public'
      and column_name = 'organization_id'
      and table_name not in (
        'organizations',
        'organization_memberships',
        'roles',
        'audit_logs',
        'payment_transactions',
        'signature_events'
      )
  loop
    execute format('alter table %I.%I enable row level security', table_record.table_schema, table_record.table_name);

    execute format(
      'create policy %I_member_read on %I.%I for select to authenticated using (app.is_active_member(organization_id))',
      table_record.table_name,
      table_record.table_schema,
      table_record.table_name
    );

    execute format(
      'create policy %I_member_insert on %I.%I for insert to authenticated with check (app.is_active_member(organization_id))',
      table_record.table_name,
      table_record.table_schema,
      table_record.table_name
    );

    execute format(
      'create policy %I_member_update on %I.%I for update to authenticated using (app.is_active_member(organization_id)) with check (app.is_active_member(organization_id))',
      table_record.table_name,
      table_record.table_schema,
      table_record.table_name
    );
  end loop;
end;
$$;

alter table public.audit_logs enable row level security;
create policy audit_logs_authorized_read
on public.audit_logs for select
to authenticated
using (
  organization_id is not null
  and app.has_permission(organization_id, 'audit.read')
);

alter table public.payment_transactions enable row level security;
create policy payment_transactions_finance_read
on public.payment_transactions for select
to authenticated
using (app.has_permission(organization_id, 'finance.read'));

alter table public.signature_events enable row level security;
create policy signature_events_contract_read
on public.signature_events for select
to authenticated
using (app.has_permission(organization_id, 'contracts.read'));

-- Tabelas financeiras recebem restrição adicional para escrita direta.
drop policy if exists charges_member_insert on public.charges;
drop policy if exists charges_member_update on public.charges;
drop policy if exists refunds_member_insert on public.refunds;
drop policy if exists refunds_member_update on public.refunds;
drop policy if exists commission_entries_member_insert on public.commission_entries;
drop policy if exists commission_entries_member_update on public.commission_entries;
drop policy if exists charge_split_allocations_member_insert on public.charge_split_allocations;
drop policy if exists charge_split_allocations_member_update on public.charge_split_allocations;

create policy charges_finance_insert
on public.charges for insert
to authenticated
with check (app.has_permission(organization_id, 'finance.write'));

create policy charges_finance_update
on public.charges for update
to authenticated
using (app.has_permission(organization_id, 'finance.write'))
with check (app.has_permission(organization_id, 'finance.write'));

create policy refunds_finance_insert
on public.refunds for insert
to authenticated
with check (app.has_permission(organization_id, 'finance.write'));

create policy refunds_finance_update
on public.refunds for update
to authenticated
using (app.has_permission(organization_id, 'finance.write'))
with check (app.has_permission(organization_id, 'finance.write'));

create policy commission_entries_finance_insert
on public.commission_entries for insert
to authenticated
with check (app.has_permission(organization_id, 'commission.write'));

create policy commission_entries_finance_update
on public.commission_entries for update
to authenticated
using (app.has_permission(organization_id, 'commission.write'))
with check (app.has_permission(organization_id, 'commission.write'));

create policy split_allocations_finance_insert
on public.charge_split_allocations for insert
to authenticated
with check (app.has_permission(organization_id, 'finance.write'));

create policy split_allocations_finance_update
on public.charge_split_allocations for update
to authenticated
using (app.has_permission(organization_id, 'finance.write'))
with check (app.has_permission(organization_id, 'finance.write'));

-- Sem políticas para anon: onboarding público passa exclusivamente por Edge Function.
commit;
