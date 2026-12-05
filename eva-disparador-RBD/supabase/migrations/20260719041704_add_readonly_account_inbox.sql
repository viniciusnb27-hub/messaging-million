begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is function definitions and grants.

-- Read-only Inbox data for a temporary, audited CRM account-access session.
-- Every query checks the acting user, expiry and company selected at access start.

create or replace function private.crm_account_access_conversations(p_session_id uuid)
returns table (
  id uuid, agent_id uuid, device_id uuid, contact_number text, contact_name text,
  status text, agent_paused boolean, last_message_at timestamptz,
  agent_name text, device_name text
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select conversation.id, conversation.agent_id, conversation.device_id,
    conversation.contact_number, conversation.contact_name, conversation.status::text,
    conversation.agent_paused, conversation.last_message_at, agent.name, device.name
  from private.crm_account_access_sessions access
  join public.agents agent on agent.user_id = access.target_user_id and agent.empresa_id = access.empresa_id
  join public.conversations conversation on conversation.agent_id = agent.id
  left join public.devices device on device.id = conversation.device_id
  where access.id = p_session_id and access.actor_user_id = auth.uid()
    and access.ended_at is null and access.expires_at > now()
  order by conversation.last_message_at desc nulls last;
$$;

create or replace function private.crm_account_access_messages(p_session_id uuid, p_conversation_id uuid)
returns table (
  id uuid, conversation_id uuid, role text, content text, media_url text, media_type text, created_at timestamptz
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select message.id, message.conversation_id, message.role::text, message.content,
    message.media_url, message.media_type, message.created_at
  from private.crm_account_access_sessions access
  join public.agents agent on agent.user_id = access.target_user_id and agent.empresa_id = access.empresa_id
  join public.conversations conversation on conversation.agent_id = agent.id
  join public.messages message on message.conversation_id = conversation.id
  where access.id = p_session_id and access.actor_user_id = auth.uid()
    and access.ended_at is null and access.expires_at > now()
    and conversation.id = p_conversation_id
  order by message.created_at asc;
$$;

create or replace function public.crm_account_access_conversations(p_session_id uuid)
returns table (
  id uuid, agent_id uuid, device_id uuid, contact_number text, contact_name text,
  status text, agent_paused boolean, last_message_at timestamptz,
  agent_name text, device_name text
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_account_access_conversations(p_session_id); $$;

create or replace function public.crm_account_access_messages(p_session_id uuid, p_conversation_id uuid)
returns table (
  id uuid, conversation_id uuid, role text, content text, media_url text, media_type text, created_at timestamptz
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_account_access_messages(p_session_id, p_conversation_id); $$;

revoke all on function public.crm_account_access_conversations(uuid) from public, anon;
revoke all on function public.crm_account_access_messages(uuid, uuid) from public, anon;
grant execute on function public.crm_account_access_conversations(uuid) to authenticated;
grant execute on function public.crm_account_access_messages(uuid, uuid) to authenticated;

commit;
