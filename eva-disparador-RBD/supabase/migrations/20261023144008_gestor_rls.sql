-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190008_rls.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

grant usage on schema gestor_private to authenticated, service_role;
grant execute on function gestor_private.is_active_member(uuid) to authenticated, service_role;
grant execute on function gestor_private.has_permission(uuid, text) to authenticated, service_role;
grant execute on function gestor_private.next_number(uuid, text) to service_role;
grant execute on function gestor_private.claim_inbox_events(text, integer) to service_role;
grant execute on function gestor_private.claim_outbox_events(text, integer) to service_role;
grant execute on function gestor_private.enqueue_outbox(uuid, text, text, text, uuid, uuid, jsonb) to service_role;

alter table gestor.organizations enable row level security;
alter table gestor.profiles enable row level security;
alter table gestor.permissions enable row level security;
alter table gestor.roles enable row level security;
alter table gestor.organization_memberships enable row level security;
alter table gestor.role_permissions enable row level security;
alter table gestor.membership_roles enable row level security;

create policy organizations_member_read
on gestor.organizations for select
to authenticated
using (gestor_private.is_active_member(id));

create policy profiles_self_read
on gestor.profiles for select
to authenticated
using (id = auth.uid());

create policy profiles_self_update
on gestor.profiles for update
to authenticated
using (id = auth.uid())
with check (id = auth.uid());

create policy permissions_authenticated_read
on gestor.permissions for select
to authenticated
using (true);

create policy memberships_member_read
on gestor.organization_memberships for select
to authenticated
using (gestor_private.is_active_member(organization_id));

create policy roles_member_read
on gestor.roles for select
to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id));

create policy role_permissions_member_read
on gestor.role_permissions for select
to authenticated
using (
  exists (
    select 1
    from gestor.roles r
    where r.id = role_id
      and (r.organization_id is null or gestor_private.is_active_member(r.organization_id))
  )
);

create policy membership_roles_member_read
on gestor.membership_roles for select
to authenticated
using (
  exists (
    select 1
    from gestor.organization_memberships m
    where m.id = membership_id
      and gestor_private.is_active_member(m.organization_id)
  )
);

do $$
declare
  table_record record;
begin
  for table_record in
    select table_schema, table_name
    from information_schema.columns
    where table_schema = 'gestor'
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
      'create policy %I_member_read on %I.%I for select to authenticated using (gestor_private.is_active_member(organization_id))',
      table_record.table_name,
      table_record.table_schema,
      table_record.table_name
    );

    execute format(
      'create policy %I_member_insert on %I.%I for insert to authenticated with check (gestor_private.is_active_member(organization_id))',
      table_record.table_name,
      table_record.table_schema,
      table_record.table_name
    );

    execute format(
      'create policy %I_member_update on %I.%I for update to authenticated using (gestor_private.is_active_member(organization_id)) with check (gestor_private.is_active_member(organization_id))',
      table_record.table_name,
      table_record.table_schema,
      table_record.table_name
    );
  end loop;
end;
$$;

alter table gestor.audit_logs enable row level security;
create policy audit_logs_authorized_read
on gestor.audit_logs for select
to authenticated
using (
  organization_id is not null
  and gestor_private.has_permission(organization_id, 'audit.read')
);

alter table gestor.payment_transactions enable row level security;
create policy payment_transactions_finance_read
on gestor.payment_transactions for select
to authenticated
using (gestor_private.has_permission(organization_id, 'finance.read'));

alter table gestor.signature_events enable row level security;
create policy signature_events_contract_read
on gestor.signature_events for select
to authenticated
using (gestor_private.has_permission(organization_id, 'contracts.read'));

-- Tabelas financeiras recebem restrição adicional para escrita direta.
drop policy if exists charges_member_insert on gestor.charges;
drop policy if exists charges_member_update on gestor.charges;
drop policy if exists refunds_member_insert on gestor.refunds;
drop policy if exists refunds_member_update on gestor.refunds;
drop policy if exists commission_entries_member_insert on gestor.commission_entries;
drop policy if exists commission_entries_member_update on gestor.commission_entries;
drop policy if exists charge_split_allocations_member_insert on gestor.charge_split_allocations;
drop policy if exists charge_split_allocations_member_update on gestor.charge_split_allocations;

create policy charges_finance_insert
on gestor.charges for insert
to authenticated
with check (gestor_private.has_permission(organization_id, 'finance.write'));

create policy charges_finance_update
on gestor.charges for update
to authenticated
using (gestor_private.has_permission(organization_id, 'finance.write'))
with check (gestor_private.has_permission(organization_id, 'finance.write'));

create policy refunds_finance_insert
on gestor.refunds for insert
to authenticated
with check (gestor_private.has_permission(organization_id, 'finance.write'));

create policy refunds_finance_update
on gestor.refunds for update
to authenticated
using (gestor_private.has_permission(organization_id, 'finance.write'))
with check (gestor_private.has_permission(organization_id, 'finance.write'));

create policy commission_entries_finance_insert
on gestor.commission_entries for insert
to authenticated
with check (gestor_private.has_permission(organization_id, 'commission.write'));

create policy commission_entries_finance_update
on gestor.commission_entries for update
to authenticated
using (gestor_private.has_permission(organization_id, 'commission.write'))
with check (gestor_private.has_permission(organization_id, 'commission.write'));

create policy split_allocations_finance_insert
on gestor.charge_split_allocations for insert
to authenticated
with check (gestor_private.has_permission(organization_id, 'finance.write'));

create policy split_allocations_finance_update
on gestor.charge_split_allocations for update
to authenticated
using (gestor_private.has_permission(organization_id, 'finance.write'))
with check (gestor_private.has_permission(organization_id, 'finance.write'));

-- Sem políticas para anon: onboarding público passa exclusivamente por Edge Function.
commit;

reset search_path;
