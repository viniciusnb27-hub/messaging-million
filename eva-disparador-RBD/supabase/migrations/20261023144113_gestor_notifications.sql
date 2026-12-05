-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200029_notifications.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.notification_templates (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  vertical_template_code citext,
  code citext not null,
  name text not null,
  event_type text,
  channel text not null check (channel in ('WHATSAPP','EMAIL','SMS','IN_APP')),
  locale text not null default 'pt-BR',
  subject_template text,
  body_text_template text not null,
  body_html_template text,
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);
create unique index if not exists notification_template_scope_unique
  on gestor.notification_templates(coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid), code, channel, locale);

create table if not exists gestor.notification_preferences (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  customer_account_id uuid references gestor.customer_accounts(id),
  person_id uuid references gestor.people(id),
  counterparty_id uuid references gestor.counterparties(id),
  channel text not null check (channel in ('WHATSAPP','EMAIL','SMS','IN_APP')),
  category text not null default 'TRANSACTIONAL',
  enabled boolean not null default true,
  quiet_hours jsonb not null default '{}'::jsonb,
  consent_reference text,
  updated_at timestamptz not null default timezone('utc', now()),
  check (customer_account_id is not null or person_id is not null or counterparty_id is not null)
);

create table if not exists gestor.notification_messages (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  template_id uuid references gestor.notification_templates(id),
  idempotency_key text not null,
  event_type text,
  aggregate_type text,
  aggregate_id uuid,
  customer_account_id uuid references gestor.customer_accounts(id),
  channel text not null check (channel in ('WHATSAPP','EMAIL','SMS','IN_APP')),
  provider text,
  destination_ciphertext text,
  destination_hash text,
  destination_masked text not null,
  subject text,
  body_text text not null,
  body_html text,
  status text not null default 'QUEUED' check (status in (
    'QUEUED','PROCESSING','SENT','DELIVERED','FAILED','CANCELLED','SUPPRESSED'
  )),
  scheduled_at timestamptz not null default timezone('utc', now()),
  sent_at timestamptz,
  delivered_at timestamptz,
  external_id text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, idempotency_key)
);

create index if not exists notification_messages_claim_idx
  on gestor.notification_messages(status, scheduled_at, created_at);

create table if not exists gestor.notification_attempts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  notification_message_id uuid not null references gestor.notification_messages(id) on delete cascade,
  attempt_number integer not null check (attempt_number > 0),
  provider text not null,
  request_payload jsonb,
  response_payload jsonb,
  status text not null check (status in ('SENT','DELIVERED','RETRY','FAILED')),
  error_code text,
  error_message text,
  attempted_at timestamptz not null default timezone('utc', now()),
  unique (notification_message_id, attempt_number)
);

create table if not exists gestor.in_app_notifications (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  profile_id uuid not null references gestor.profiles(id),
  notification_message_id uuid references gestor.notification_messages(id),
  title text not null,
  body text not null,
  link_url text,
  severity text not null default 'INFO' check (severity in ('INFO','SUCCESS','WARNING','ERROR')),
  read_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create or replace function gestor_private.queue_notification(
  target_organization_id uuid,
  target_template_code text,
  target_channel text,
  target_destination_ciphertext text,
  target_destination_hash text,
  target_destination_masked text,
  target_idempotency_key text,
  target_body_text text,
  target_subject text default null,
  target_body_html text default null,
  target_customer_account_id uuid default null,
  target_metadata jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_template_id uuid;
  v_message_id uuid;
begin
  select id into v_template_id
  from gestor.notification_templates
  where code = target_template_code
    and channel = target_channel
    and status = 'ACTIVE'
    and (organization_id = target_organization_id or organization_id is null)
  order by organization_id nulls last
  limit 1;

  insert into gestor.notification_messages (
    organization_id, template_id, idempotency_key, customer_account_id,
    channel, destination_ciphertext, destination_hash, destination_masked,
    subject, body_text, body_html, metadata
  ) values (
    target_organization_id, v_template_id, target_idempotency_key, target_customer_account_id,
    target_channel, target_destination_ciphertext, target_destination_hash, target_destination_masked,
    target_subject, target_body_text, target_body_html, target_metadata
  ) on conflict (organization_id, idempotency_key) do update
  set idempotency_key = excluded.idempotency_key
  returning id into v_message_id;

  return v_message_id;
end;
$$;

create trigger notification_templates_touch_updated_at
before update on gestor.notification_templates
for each row execute function gestor_private.touch_updated_at();
create trigger notification_messages_touch_updated_at
before update on gestor.notification_messages
for each row execute function gestor_private.touch_updated_at();

alter table gestor.notification_templates enable row level security;
alter table gestor.notification_preferences enable row level security;
alter table gestor.notification_messages enable row level security;
alter table gestor.notification_attempts enable row level security;
alter table gestor.in_app_notifications enable row level security;

create policy notification_templates_read on gestor.notification_templates for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy notification_templates_write on gestor.notification_templates for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')));

create policy notification_preferences_member on gestor.notification_preferences for all to authenticated
using (gestor_private.is_active_member(organization_id)) with check (gestor_private.is_active_member(organization_id));
create policy notification_messages_read on gestor.notification_messages for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy notification_attempts_read on gestor.notification_attempts for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy in_app_notifications_own on gestor.in_app_notifications for select to authenticated
using (profile_id = (select auth.uid()));

revoke all on function gestor_private.queue_notification(uuid, text, text, text, text, text, text, text, text, text, uuid, jsonb) from public, anon, authenticated;
grant execute on function gestor_private.queue_notification(uuid, text, text, text, text, text, text, text, text, text, uuid, jsonb) to service_role;

commit;

reset search_path;
