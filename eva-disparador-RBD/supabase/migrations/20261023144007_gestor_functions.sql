-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190007_functions.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace function gestor_private.is_active_member(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = gestor, auth, extensions
as $$
  select exists (
    select 1
    from gestor.organization_memberships m
    where m.organization_id = target_organization_id
      and m.profile_id = auth.uid()
      and m.status = 'ACTIVE'
  );
$$;

create or replace function gestor_private.has_permission(
  target_organization_id uuid,
  permission_code text
)
returns boolean
language sql
stable
security definer
set search_path = gestor, auth, extensions
as $$
  select exists (
    select 1
    from gestor.organization_memberships m
    join gestor.membership_roles mr on mr.membership_id = m.id
    join gestor.role_permissions rp on rp.role_id = mr.role_id
    join gestor.permissions p on p.id = rp.permission_id
    where m.organization_id = target_organization_id
      and m.profile_id = auth.uid()
      and m.status = 'ACTIVE'
      and p.code = permission_code
  );
$$;

create or replace function gestor_private.next_number(
  target_organization_id uuid,
  target_sequence_code text
)
returns text
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare
  seq gestor.number_sequences%rowtype;
begin
  insert into gestor.number_sequences (
    organization_id,
    sequence_code,
    prefix,
    current_value,
    padding
  )
  values (
    target_organization_id,
    target_sequence_code,
    upper(left(target_sequence_code, 3)) || '-',
    0,
    6
  )
  on conflict (organization_id, sequence_code) do nothing;

  update gestor.number_sequences
  set current_value = current_value + 1,
      updated_at = timezone('utc', now())
  where organization_id = target_organization_id
    and sequence_code = target_sequence_code
  returning * into seq;

  return seq.prefix || lpad(seq.current_value::text, seq.padding, '0');
end;
$$;

create or replace function gestor_private.claim_inbox_events(
  worker_name text,
  batch_size integer default 20
)
returns setof gestor.integration_inbox
language plpgsql
security definer
set search_path = gestor, extensions
as $$
begin
  return query
  with candidates as (
    select i.id
    from gestor.integration_inbox i
    where i.status in ('RECEIVED', 'RETRY')
      and coalesce(i.next_attempt_at, i.received_at) <= timezone('utc', now())
    order by i.received_at
    for update skip locked
    limit greatest(1, least(batch_size, 100))
  )
  update gestor.integration_inbox i
  set status = 'PROCESSING',
      attempts = i.attempts + 1,
      locked_at = timezone('utc', now()),
      locked_by = worker_name
  from candidates c
  where i.id = c.id
  returning i.*;
end;
$$;

create or replace function gestor_private.claim_outbox_events(
  worker_name text,
  batch_size integer default 20
)
returns setof gestor.integration_outbox
language plpgsql
security definer
set search_path = gestor, extensions
as $$
begin
  return query
  with candidates as (
    select o.id
    from gestor.integration_outbox o
    where o.status in ('PENDING', 'RETRY')
      and o.next_attempt_at <= timezone('utc', now())
    order by o.created_at
    for update skip locked
    limit greatest(1, least(batch_size, 100))
  )
  update gestor.integration_outbox o
  set status = 'PROCESSING',
      attempts = o.attempts + 1,
      locked_at = timezone('utc', now()),
      locked_by = worker_name
  from candidates c
  where o.id = c.id
  returning o.*;
end;
$$;

create or replace function gestor_private.enqueue_outbox(
  target_organization_id uuid,
  destination_name text,
  target_event_type text,
  target_aggregate_type text,
  target_aggregate_id uuid,
  target_correlation_id uuid,
  target_payload jsonb
)
returns uuid
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare
  created_id uuid;
begin
  insert into gestor.integration_outbox (
    organization_id,
    destination,
    event_type,
    aggregate_type,
    aggregate_id,
    correlation_id,
    payload
  )
  values (
    target_organization_id,
    destination_name,
    target_event_type,
    target_aggregate_type,
    target_aggregate_id,
    target_correlation_id,
    target_payload
  )
  returning id into created_id;

  return created_id;
end;
$$;

create or replace function gestor_private.audit_row_change()
returns trigger
language plpgsql
security definer
set search_path = gestor, auth, extensions
as $$
declare
  org_id uuid;
  row_id text;
begin
  org_id := coalesce((to_jsonb(new)->>'organization_id')::uuid, (to_jsonb(old)->>'organization_id')::uuid);
  row_id := coalesce(to_jsonb(new)->>'id', to_jsonb(old)->>'id');

  insert into gestor.audit_logs (
    organization_id,
    actor_profile_id,
    request_id,
    source,
    table_name,
    record_id,
    operation,
    old_data,
    new_data
  )
  values (
    org_id,
    auth.uid(),
    current_setting('request.headers', true)::jsonb->>'x-request-id',
    coalesce(current_setting('gestor_private.audit_source', true), 'DATABASE'),
    tg_table_name,
    row_id,
    tg_op,
    case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) else null end,
    case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) else null end
  );

  return coalesce(new, old);
exception
  when others then
    -- Auditoria nunca deve quebrar a transação por ausência de contexto HTTP.
    insert into gestor.audit_logs (
      organization_id,
      actor_profile_id,
      source,
      table_name,
      record_id,
      operation,
      old_data,
      new_data,
      metadata
    )
    values (
      org_id,
      auth.uid(),
      'DATABASE',
      tg_table_name,
      row_id,
      tg_op,
      case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) else null end,
      case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) else null end,
      jsonb_build_object('context_error', sqlerrm)
    );
    return coalesce(new, old);
end;
$$;

do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'people',
    'households',
    'products',
    'product_versions',
    'offers',
    'sales_intents',
    'proposals',
    'orders',
    'contracts',
    'subscriptions',
    'assistance_requests',
    'invoices',
    'charges',
    'refunds',
    'split_rules',
    'charge_split_allocations',
    'commission_rules',
    'commission_entries',
    'integration_connections'
  ]
  loop
    execute format(
      'create trigger %I_audit after insert or update or delete on gestor.%I for each row execute function gestor_private.audit_row_change()',
      table_name,
      table_name
    );
  end loop;
end;
$$;

commit;

reset search_path;
