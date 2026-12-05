begin;

-- Edge Functions use the public Data API surface. Keep the reservation
-- implementation private and expose only a service-role adapter.
create or replace function public.eva_reserve_whatsapp_agent_reply_scope(
  p_device_id uuid,
  p_agent_id uuid,
  p_conversation_id uuid,
  p_route_kind text,
  p_idempotency_key text,
  p_destination text
)
returns boolean
language sql
security invoker
set search_path = ''
as $$
  select private.eva_reserve_whatsapp_agent_reply_scope(
    p_device_id,
    p_agent_id,
    p_conversation_id,
    p_route_kind,
    p_idempotency_key,
    p_destination
  );
$$;

revoke all on function public.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text)
  to service_role;

commit;
