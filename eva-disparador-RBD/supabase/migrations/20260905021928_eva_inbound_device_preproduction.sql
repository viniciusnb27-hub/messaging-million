-- Scope provider ids to the device that owns their conversation. This replaces
-- the historical global Evolution id uniqueness without changing message roles.
begin;

-- Conversations retain history when a device is removed (`device_id` is SET
-- NULL), so the derived message reference must preserve that same lifecycle.
alter table public.messages
  add column if not exists source_device_id uuid references public.devices(id) on delete set null;

update public.messages message
set source_device_id = conversation.device_id
from public.conversations conversation
where conversation.id = message.conversation_id
  and message.source_device_id is distinct from conversation.device_id;

create or replace function private.eva_sync_message_source_device()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_device_id uuid;
begin
  select device_id into v_device_id
  from public.conversations
  where id = new.conversation_id
  for share;
  if not found then raise exception 'Message conversation does not exist' using errcode = '23503'; end if;
  new.source_device_id := v_device_id;
  return new;
end;
$$;

revoke all on function private.eva_sync_message_source_device() from public, anon, authenticated;
drop trigger if exists eva_sync_message_source_device on public.messages;
create trigger eva_sync_message_source_device
before insert or update of conversation_id, source_device_id on public.messages
for each row execute function private.eva_sync_message_source_device();

create or replace function private.eva_sync_conversation_message_source_device()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  update public.messages
  set source_device_id = new.device_id
  where conversation_id = new.id and source_device_id is distinct from new.device_id;
  return new;
end;
$$;

revoke all on function private.eva_sync_conversation_message_source_device() from public, anon, authenticated;
drop trigger if exists eva_sync_conversation_message_source_device on public.conversations;
create trigger eva_sync_conversation_message_source_device
after update of device_id on public.conversations
for each row when (old.device_id is distinct from new.device_id)
execute function private.eva_sync_conversation_message_source_device();

drop index if exists public.idx_messages_evolution_id;
create unique index if not exists idx_messages_device_role_evolution_id
  on public.messages (source_device_id, role, evolution_message_id)
  where source_device_id is not null and evolution_message_id is not null;

commit;
