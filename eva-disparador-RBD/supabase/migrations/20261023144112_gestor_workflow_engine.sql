-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200028_workflow_engine.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.workflow_definitions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  vertical_template_code citext,
  code citext not null,
  name text not null,
  entity_type citext not null,
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);
create unique index if not exists workflow_definition_scope_unique
  on gestor.workflow_definitions(coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid), code);

create table if not exists gestor.workflow_versions (
  id uuid primary key default gen_random_uuid(),
  workflow_definition_id uuid not null references gestor.workflow_definitions(id) on delete cascade,
  version integer not null check (version > 0),
  initial_state_code citext not null,
  status text not null default 'DRAFT' check (status in ('DRAFT','ACTIVE','RETIRED')),
  definition_snapshot jsonb not null,
  checksum text not null,
  created_by uuid references gestor.profiles(id),
  approved_by uuid references gestor.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (workflow_definition_id, version)
);

create table if not exists gestor.workflow_states (
  id uuid primary key default gen_random_uuid(),
  workflow_version_id uuid not null references gestor.workflow_versions(id) on delete cascade,
  code citext not null,
  name text not null,
  terminal boolean not null default false,
  sort_order integer not null default 0,
  configuration jsonb not null default '{}'::jsonb,
  unique (workflow_version_id, code)
);

create table if not exists gestor.workflow_transitions (
  id uuid primary key default gen_random_uuid(),
  workflow_version_id uuid not null references gestor.workflow_versions(id) on delete cascade,
  code citext not null,
  name text not null,
  from_state_code citext not null,
  to_state_code citext not null,
  allowed_role_codes text[] not null default '{}',
  requirements jsonb not null default '[]'::jsonb,
  requires_approval boolean not null default false,
  sort_order integer not null default 0,
  unique (workflow_version_id, code)
);

create table if not exists gestor.workflow_transition_actions (
  id uuid primary key default gen_random_uuid(),
  workflow_transition_id uuid not null references gestor.workflow_transitions(id) on delete cascade,
  code citext not null,
  action_type text not null check (action_type in (
    'EMIT_EVENT','QUEUE_NOTIFICATION','CREATE_RECEIVABLES','ACTIVATE_AGREEMENT',
    'SUSPEND_AGREEMENT','PROVISION_BENEFIT','CALCULATE_COMMISSION','CREATE_TASK','CALL_INTEGRATION'
  )),
  configuration jsonb not null default '{}'::jsonb,
  sort_order integer not null default 0,
  unique (workflow_transition_id, code)
);

create table if not exists gestor.workflow_instances (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  workflow_version_id uuid not null references gestor.workflow_versions(id),
  entity_type citext not null,
  entity_id uuid not null,
  current_state_code citext not null,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','COMPLETED','CANCELLED','FAILED')),
  context_snapshot jsonb not null default '{}'::jsonb,
  lock_version integer not null default 1,
  started_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  updated_at timestamptz not null default timezone('utc', now()),
  unique (workflow_version_id, entity_type, entity_id)
);

create table if not exists gestor.workflow_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  workflow_instance_id uuid not null references gestor.workflow_instances(id),
  transition_id uuid references gestor.workflow_transitions(id),
  event_type text not null,
  previous_state_code citext,
  next_state_code citext,
  request_id text,
  actor_profile_id uuid references gestor.profiles(id),
  payload jsonb not null default '{}'::jsonb,
  occurred_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.workflow_action_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  workflow_event_id uuid not null references gestor.workflow_events(id),
  workflow_transition_action_id uuid not null references gestor.workflow_transition_actions(id),
  idempotency_key text not null unique,
  status text not null default 'PENDING' check (status in ('PENDING','PROCESSING','SUCCEEDED','RETRY','FAILED','CANCELLED')),
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default timezone('utc', now()),
  result jsonb,
  last_error text,
  started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create index if not exists workflow_action_runs_claim_idx
  on gestor.workflow_action_runs(status, next_attempt_at, created_at);

create or replace function gestor_private.apply_workflow_transition(
  target_instance_id uuid,
  transition_code text,
  target_actor_profile_id uuid,
  target_request_id text,
  target_payload jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_instance gestor.workflow_instances%rowtype;
  v_transition gestor.workflow_transitions%rowtype;
  v_event_id uuid;
  v_action record;
  v_action_count integer := 0;
begin
  select * into v_instance
  from gestor.workflow_instances
  where id = target_instance_id
  for update;
  if not found then raise exception 'workflow instance not found'; end if;
  if v_instance.status <> 'ACTIVE' then raise exception 'workflow instance is not active'; end if;

  select * into v_transition
  from gestor.workflow_transitions
  where workflow_version_id = v_instance.workflow_version_id
    and code = transition_code;
  if not found then raise exception 'workflow transition not found'; end if;
  if v_transition.from_state_code <> v_instance.current_state_code then
    raise exception 'invalid workflow transition from %', v_instance.current_state_code;
  end if;

  insert into gestor.workflow_events (
    organization_id, workflow_instance_id, transition_id, event_type,
    previous_state_code, next_state_code, request_id, actor_profile_id, payload
  ) values (
    v_instance.organization_id, v_instance.id, v_transition.id, 'TRANSITION_APPLIED',
    v_instance.current_state_code, v_transition.to_state_code,
    target_request_id, target_actor_profile_id, target_payload
  ) returning id into v_event_id;

  update gestor.workflow_instances
  set current_state_code = v_transition.to_state_code,
      lock_version = lock_version + 1,
      context_snapshot = context_snapshot || target_payload,
      status = case
        when exists (
          select 1 from gestor.workflow_states ws
          where ws.workflow_version_id = v_instance.workflow_version_id
            and ws.code = v_transition.to_state_code and ws.terminal
        ) then 'COMPLETED'
        else status
      end,
      completed_at = case
        when exists (
          select 1 from gestor.workflow_states ws
          where ws.workflow_version_id = v_instance.workflow_version_id
            and ws.code = v_transition.to_state_code and ws.terminal
        ) then timezone('utc', now())
        else completed_at
      end,
      updated_at = timezone('utc', now())
  where id = v_instance.id;

  for v_action in
    select * from gestor.workflow_transition_actions
    where workflow_transition_id = v_transition.id
    order by sort_order, code
  loop
    insert into gestor.workflow_action_runs (
      organization_id, workflow_event_id, workflow_transition_action_id,
      idempotency_key, status
    ) values (
      v_instance.organization_id, v_event_id, v_action.id,
      'workflow:' || v_event_id::text || ':' || v_action.code, 'PENDING'
    ) on conflict (idempotency_key) do nothing;
    if found then v_action_count := v_action_count + 1; end if;
  end loop;

  return jsonb_build_object(
    'instanceId', v_instance.id,
    'eventId', v_event_id,
    'previousState', v_transition.from_state_code,
    'nextState', v_transition.to_state_code,
    'actionsQueued', v_action_count
  );
end;
$$;

create trigger workflow_definitions_touch_updated_at
before update on gestor.workflow_definitions
for each row execute function gestor_private.touch_updated_at();
create trigger workflow_instances_touch_updated_at
before update on gestor.workflow_instances
for each row execute function gestor_private.touch_updated_at();

alter table gestor.workflow_definitions enable row level security;
alter table gestor.workflow_versions enable row level security;
alter table gestor.workflow_states enable row level security;
alter table gestor.workflow_transitions enable row level security;
alter table gestor.workflow_transition_actions enable row level security;
alter table gestor.workflow_instances enable row level security;
alter table gestor.workflow_events enable row level security;
alter table gestor.workflow_action_runs enable row level security;

create policy workflow_definitions_read on gestor.workflow_definitions for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy workflow_definitions_write on gestor.workflow_definitions for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')));

create policy workflow_instances_read on gestor.workflow_instances for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy workflow_instances_write on gestor.workflow_instances for all to authenticated
using (gestor_private.is_active_member(organization_id)) with check (gestor_private.is_active_member(organization_id));
create policy workflow_events_read on gestor.workflow_events for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy workflow_action_runs_read on gestor.workflow_action_runs for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

-- Definition children are readable when their global/tenant parent is readable.
create policy workflow_versions_read on gestor.workflow_versions for select to authenticated
using (exists (select 1 from gestor.workflow_definitions d where d.id=workflow_definition_id and (d.organization_id is null or gestor_private.is_active_member(d.organization_id) or gestor_private.is_platform_member(null))));
create policy workflow_states_read on gestor.workflow_states for select to authenticated
using (exists (select 1 from gestor.workflow_versions v join gestor.workflow_definitions d on d.id=v.workflow_definition_id where v.id=workflow_version_id and (d.organization_id is null or gestor_private.is_active_member(d.organization_id) or gestor_private.is_platform_member(null))));
create policy workflow_transitions_read on gestor.workflow_transitions for select to authenticated
using (exists (select 1 from gestor.workflow_versions v join gestor.workflow_definitions d on d.id=v.workflow_definition_id where v.id=workflow_version_id and (d.organization_id is null or gestor_private.is_active_member(d.organization_id) or gestor_private.is_platform_member(null))));
create policy workflow_actions_read on gestor.workflow_transition_actions for select to authenticated
using (exists (select 1 from gestor.workflow_transitions t join gestor.workflow_versions v on v.id=t.workflow_version_id join gestor.workflow_definitions d on d.id=v.workflow_definition_id where t.id=workflow_transition_id and (d.organization_id is null or gestor_private.is_active_member(d.organization_id) or gestor_private.is_platform_member(null))));

revoke all on function gestor_private.apply_workflow_transition(uuid, text, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function gestor_private.apply_workflow_transition(uuid, text, uuid, text, jsonb) to service_role;

commit;

reset search_path;
