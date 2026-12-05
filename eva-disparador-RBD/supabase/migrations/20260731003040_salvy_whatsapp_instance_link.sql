begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- A Salvy number is an account asset. The WhatsApp session remains a device,
-- but an active number may be linked to only one device at a time.
alter table public.salvy_numbers
  add column if not exists linked_device_id uuid references public.devices(id) on delete set null,
  add column if not exists linked_at timestamptz,
  add column if not exists linked_by uuid references auth.users(id) on delete set null;

create unique index if not exists salvy_numbers_linked_device_unique
  on public.salvy_numbers (linked_device_id)
  where linked_device_id is not null;

alter table public.channel_activation_sessions
  add column if not exists whatsapp_provider text check (whatsapp_provider in ('evolution', 'uazapi', 'zapi')),
  add column if not exists whatsapp_device_id uuid references public.devices(id) on delete set null;

create index if not exists channel_activation_sessions_device_idx
  on public.channel_activation_sessions (whatsapp_device_id, created_at desc)
  where whatsapp_device_id is not null;

commit;
