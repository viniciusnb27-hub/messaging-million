-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200026_customer_360.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.customer_accounts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  account_kind text not null check (account_kind in ('PERSON','LEGAL_ENTITY','HOUSEHOLD')),
  household_id uuid references gestor.households(id),
  counterparty_id uuid references gestor.counterparties(id),
  display_name text not null,
  identifier_last4 text,
  primary_contact_masked text,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','INACTIVE','BLOCKED','MERGED','CLOSED')),
  financial_status text not null default 'CURRENT' check (financial_status in (
    'CURRENT','DUE_SOON','OVERDUE','NEGOTIATING','SUSPENDED','WRITTEN_OFF'
  )),
  risk_level text not null default 'UNASSESSED' check (risk_level in ('UNASSESSED','LOW','MEDIUM','HIGH','CRITICAL')),
  owner_seller_id uuid references gestor.sellers(id),
  merged_into_id uuid references gestor.customer_accounts(id),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, household_id),
  unique (organization_id, counterparty_id),
  check (
    (account_kind = 'HOUSEHOLD' and household_id is not null and counterparty_id is null)
    or (account_kind in ('PERSON','LEGAL_ENTITY') and counterparty_id is not null and household_id is null)
  )
);

create index if not exists customer_accounts_search_idx
  on gestor.customer_accounts using gin (to_tsvector('portuguese', display_name));
create index if not exists customer_accounts_financial_idx
  on gestor.customer_accounts(organization_id, financial_status, risk_level);

create table if not exists gestor.customer_account_members (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  customer_account_id uuid not null references gestor.customer_accounts(id) on delete cascade,
  person_id uuid references gestor.people(id),
  counterparty_id uuid references gestor.counterparties(id),
  role text not null,
  relationship text,
  is_primary boolean not null default false,
  starts_at date not null default current_date,
  ends_at date,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  check (person_id is not null or counterparty_id is not null)
);

create table if not exists gestor.customer_relationships (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  from_account_id uuid not null references gestor.customer_accounts(id),
  to_account_id uuid not null references gestor.customer_accounts(id),
  relationship_type text not null check (relationship_type in (
    'FAMILY_MEMBER','LEGAL_REPRESENTATIVE','FINANCIAL_RESPONSIBLE','GUARANTOR',
    'DRIVER','EMPLOYER','PARTNER','OTHER'
  )),
  starts_at date not null default current_date,
  ends_at date,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (from_account_id, to_account_id, relationship_type),
  check (from_account_id <> to_account_id)
);

create table if not exists gestor.customer_tags (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  name text not null,
  color text,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table if not exists gestor.customer_tag_assignments (
  customer_account_id uuid not null references gestor.customer_accounts(id) on delete cascade,
  tag_id uuid not null references gestor.customer_tags(id) on delete cascade,
  assigned_by uuid references gestor.profiles(id),
  assigned_at timestamptz not null default timezone('utc', now()),
  primary key (customer_account_id, tag_id)
);

create table if not exists gestor.customer_notes (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  customer_account_id uuid not null references gestor.customer_accounts(id),
  note_type text not null default 'GENERAL' check (note_type in ('GENERAL','FINANCIAL','COMMERCIAL','SERVICE','LEGAL')),
  content text not null,
  visibility text not null default 'INTERNAL' check (visibility in ('INTERNAL','MANAGEMENT','FINANCE','PRIVATE')),
  pinned boolean not null default false,
  created_by uuid not null references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.customer_tasks (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  customer_account_id uuid not null references gestor.customer_accounts(id),
  title text not null,
  description text,
  task_type text not null default 'FOLLOW_UP',
  status text not null default 'OPEN' check (status in ('OPEN','IN_PROGRESS','COMPLETED','CANCELLED','OVERDUE')),
  priority text not null default 'NORMAL' check (priority in ('LOW','NORMAL','HIGH','URGENT')),
  assigned_to uuid references gestor.profiles(id),
  due_at timestamptz,
  completed_at timestamptz,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.customer_timeline_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  customer_account_id uuid not null references gestor.customer_accounts(id),
  event_type text not null,
  title text not null,
  description text,
  source text not null,
  actor_profile_id uuid references gestor.profiles(id),
  related_entity_type text,
  related_entity_id uuid,
  occurred_at timestamptz not null default timezone('utc', now()),
  metadata jsonb not null default '{}'::jsonb
);

create index if not exists customer_timeline_events_idx
  on gestor.customer_timeline_events(customer_account_id, occurred_at desc);

create table if not exists gestor.customer_merge_candidates (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  left_account_id uuid not null references gestor.customer_accounts(id),
  right_account_id uuid not null references gestor.customer_accounts(id),
  score integer not null check (score between 0 and 200),
  reasons jsonb not null default '[]'::jsonb,
  status text not null default 'PENDING' check (status in ('PENDING','APPROVED','REJECTED','MERGED','EXPIRED')),
  reviewed_by uuid references gestor.profiles(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (left_account_id, right_account_id),
  check (left_account_id <> right_account_id)
);

create table if not exists gestor.customer_merge_operations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  source_account_id uuid not null references gestor.customer_accounts(id),
  target_account_id uuid not null references gestor.customer_accounts(id),
  reason text not null,
  snapshot jsonb not null,
  performed_by uuid not null references gestor.profiles(id),
  performed_at timestamptz not null default timezone('utc', now()),
  check (source_account_id <> target_account_id)
);

alter table gestor.orders add column if not exists customer_account_id uuid references gestor.customer_accounts(id);
alter table gestor.contracts add column if not exists customer_account_id uuid references gestor.customer_accounts(id);
alter table gestor.invoices add column if not exists customer_account_id uuid references gestor.customer_accounts(id);
alter table gestor.subscriptions add column if not exists customer_account_id uuid references gestor.customer_accounts(id);
alter table gestor.asset_agreements add column if not exists customer_account_id uuid references gestor.customer_accounts(id);
alter table gestor.billing_agreements add column if not exists customer_account_id uuid references gestor.customer_accounts(id);

create or replace function gestor_private.rebuild_customer_accounts(target_organization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_households integer := 0;
  v_counterparties integer := 0;
begin
  insert into gestor.customer_accounts (
    organization_id, account_kind, household_id, display_name, status, owner_seller_id
  )
  select h.organization_id, 'HOUSEHOLD', h.id, h.display_name, h.status,
         null
  from gestor.households h
  where h.organization_id = target_organization_id
  on conflict (organization_id, household_id) do update
  set display_name = excluded.display_name,
      status = excluded.status,
      updated_at = timezone('utc', now());
  get diagnostics v_households = row_count;

  insert into gestor.customer_accounts (
    organization_id, account_kind, counterparty_id, display_name,
    identifier_last4, primary_contact_masked, status
  )
  select c.organization_id,
         case when c.party_type = 'PERSON' then 'PERSON' else 'LEGAL_ENTITY' end,
         c.id, c.display_name, c.identifier_last4, c.billing_contact_masked, c.status
  from gestor.counterparties c
  where c.organization_id = target_organization_id
  on conflict (organization_id, counterparty_id) do update
  set display_name = excluded.display_name,
      identifier_last4 = excluded.identifier_last4,
      primary_contact_masked = excluded.primary_contact_masked,
      status = excluded.status,
      updated_at = timezone('utc', now());
  get diagnostics v_counterparties = row_count;

  update gestor.orders o
  set customer_account_id = ca.id
  from gestor.customer_accounts ca
  where o.organization_id = target_organization_id
    and o.customer_account_id is null
    and ca.organization_id = o.organization_id
    and ca.household_id = o.household_id;

  update gestor.contracts c
  set customer_account_id = ca.id
  from gestor.customer_accounts ca
  where c.organization_id = target_organization_id
    and c.customer_account_id is null
    and ca.organization_id = c.organization_id
    and ca.household_id = c.household_id;

  update gestor.invoices i
  set customer_account_id = ca.id
  from gestor.customer_accounts ca
  where i.organization_id = target_organization_id
    and i.customer_account_id is null
    and ca.organization_id = i.organization_id
    and ca.household_id = i.household_id;

  update gestor.asset_agreements a
  set customer_account_id = ca.id
  from gestor.customer_accounts ca
  where a.organization_id = target_organization_id
    and a.customer_account_id is null
    and ca.organization_id = a.organization_id
    and ca.counterparty_id = a.counterparty_id;

  update gestor.billing_agreements b
  set customer_account_id = ca.id
  from gestor.customer_accounts ca
  where b.organization_id = target_organization_id
    and b.customer_account_id is null
    and ca.organization_id = b.organization_id
    and (
      (b.household_id is not null and ca.household_id = b.household_id)
      or (b.counterparty_id is not null and ca.counterparty_id = b.counterparty_id)
    );

  return jsonb_build_object('households', v_households, 'counterparties', v_counterparties);
end;
$$;

create or replace view gestor.app_customer_360_directory
with (security_invoker = true)
as
select
  ca.id,
  ca.organization_id,
  ca.account_kind,
  ca.display_name,
  ca.identifier_last4,
  ca.primary_contact_masked,
  ca.status,
  ca.financial_status,
  ca.risk_level,
  ca.owner_seller_id,
  coalesce(stats.contract_count, 0)::integer as contract_count,
  coalesce(stats.subscription_count, 0)::integer as subscription_count,
  coalesce(stats.asset_agreement_count, 0)::integer as asset_agreement_count,
  coalesce(stats.open_invoice_count, 0)::integer as open_invoice_count,
  coalesce(stats.outstanding_cents, 0)::bigint as outstanding_cents,
  coalesce(tasks.open_task_count, 0)::integer as open_task_count,
  last_event.last_event_at
from gestor.customer_accounts ca
left join lateral (
  select
    (select count(*) from gestor.contracts c where c.customer_account_id = ca.id)::integer as contract_count,
    (select count(*) from gestor.subscriptions s where s.customer_account_id = ca.id)::integer as subscription_count,
    (select count(*) from gestor.asset_agreements a where a.customer_account_id = ca.id)::integer as asset_agreement_count,
    (select count(*) from gestor.invoices i where i.customer_account_id = ca.id and i.status in ('OPEN','PARTIALLY_PAID','OVERDUE'))::integer as open_invoice_count,
    (select coalesce(sum(i.balance_cents),0) from gestor.invoices i where i.customer_account_id = ca.id and i.status in ('OPEN','PARTIALLY_PAID','OVERDUE'))::bigint as outstanding_cents
) stats on true
left join lateral (
  select count(*)::integer as open_task_count
  from gestor.customer_tasks t
  where t.customer_account_id = ca.id and t.status in ('OPEN','IN_PROGRESS','OVERDUE')
) tasks on true
left join lateral (
  select max(e.occurred_at) as last_event_at
  from gestor.customer_timeline_events e
  where e.customer_account_id = ca.id
) last_event on true;

create or replace function gestor_private.search_customer_360(
  target_organization_id uuid,
  search_term text,
  result_limit integer default 50
)
returns setof gestor.app_customer_360_directory
language sql
stable
security invoker
set search_path = gestor, gestor_private, extensions
as $$
  select *
  from gestor.app_customer_360_directory d
  where d.organization_id = target_organization_id
    and (
      d.display_name ilike '%' || search_term || '%'
      or d.identifier_last4 = regexp_replace(search_term, '\\D', '', 'g')
      or d.primary_contact_masked ilike '%' || search_term || '%'
    )
  order by d.display_name
  limit greatest(1, least(result_limit, 100));
$$;

create trigger customer_accounts_touch_updated_at
before update on gestor.customer_accounts
for each row execute function gestor_private.touch_updated_at();
create trigger customer_notes_touch_updated_at
before update on gestor.customer_notes
for each row execute function gestor_private.touch_updated_at();
create trigger customer_tasks_touch_updated_at
before update on gestor.customer_tasks
for each row execute function gestor_private.touch_updated_at();

alter table gestor.customer_accounts enable row level security;
alter table gestor.customer_account_members enable row level security;
alter table gestor.customer_relationships enable row level security;
alter table gestor.customer_tags enable row level security;
alter table gestor.customer_tag_assignments enable row level security;
alter table gestor.customer_notes enable row level security;
alter table gestor.customer_tasks enable row level security;
alter table gestor.customer_timeline_events enable row level security;
alter table gestor.customer_merge_candidates enable row level security;
alter table gestor.customer_merge_operations enable row level security;

do $$
declare t text;
begin
  foreach t in array array[
    'customer_accounts','customer_account_members','customer_relationships','customer_tags',
    'customer_notes','customer_tasks','customer_timeline_events','customer_merge_candidates','customer_merge_operations'
  ] loop
    execute format(
      'create policy %I_member_read on gestor.%I for select to authenticated using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null))', t, t
    );
    execute format(
      'create policy %I_customer_write on gestor.%I for all to authenticated using (gestor_private.has_permission(organization_id, ''customers.write'') or gestor_private.has_permission(organization_id, ''admin.full'')) with check (gestor_private.has_permission(organization_id, ''customers.write'') or gestor_private.has_permission(organization_id, ''admin.full''))', t, t
    );
  end loop;
end;
$$;

create policy customer_tag_assignments_read
on gestor.customer_tag_assignments for select to authenticated
using (
  exists (
    select 1 from gestor.customer_accounts ca
    where ca.id = customer_account_id
      and (gestor_private.is_active_member(ca.organization_id) or gestor_private.is_platform_member(null))
  )
);
create policy customer_tag_assignments_write
on gestor.customer_tag_assignments for all to authenticated
using (
  exists (
    select 1 from gestor.customer_accounts ca
    where ca.id = customer_account_id and gestor_private.has_permission(ca.organization_id, 'customers.write')
  )
)
with check (
  exists (
    select 1 from gestor.customer_accounts ca
    where ca.id = customer_account_id and gestor_private.has_permission(ca.organization_id, 'customers.write')
  )
);

revoke all on function gestor_private.rebuild_customer_accounts(uuid) from public, anon, authenticated;
grant execute on function gestor_private.rebuild_customer_accounts(uuid) to service_role;
grant select on gestor.app_customer_360_directory to authenticated;
grant execute on function gestor_private.search_customer_360(uuid, text, integer) to authenticated;

commit;

reset search_path;
