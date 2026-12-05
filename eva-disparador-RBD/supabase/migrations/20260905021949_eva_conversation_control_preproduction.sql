-- Preserve the governed takeover/return path, but reject direct control DML
-- when the optional per-transaction marker or JWT role is absent.
begin;

create or replace function private.eva_guard_conversation_control_write()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if (new.agent_paused is distinct from old.agent_paused
      or new.paused_by is distinct from old.paused_by)
    and auth.role() is distinct from 'service_role'
    and current_setting('app.eva_conversation_control_write', true) is distinct from 'on' then
    raise exception 'Conversation control must use governed command' using errcode = '42501';
  end if;
  return new;
end;
$$;

commit;
