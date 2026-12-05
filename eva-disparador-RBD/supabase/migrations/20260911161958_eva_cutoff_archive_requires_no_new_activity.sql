-- A customer can answer an older conversation after the operational cutoff.
-- The cutoff archive must never hide that live thread merely because
-- conversations.last_message_at tracks only inbound activity.
do $$
declare
  v_definition text;
  v_predicate text := 'coalesce(last_message_at, created_at) < p_cutoff_at';
  v_replacement text := E'coalesce(last_message_at, created_at) < p_cutoff_at\n     and not exists (\n       select 1 from public.messages cutoff_message\n        where cutoff_message.conversation_id = conversations.id\n          and cutoff_message.created_at >= p_cutoff_at\n     )';
begin
  select pg_get_functiondef(
    'public.eva_conversation_history_cutoff_archive_for_actor(uuid,uuid,timestamptz,integer,integer,text,text)'::regprocedure
  ) into v_definition;
  if regexp_count(v_definition, 'coalesce\(last_message_at, created_at\) < p_cutoff_at') <> 2 then
    raise exception 'history_cutoff_archive_definition_unexpected';
  end if;
  execute replace(v_definition, v_predicate, v_replacement);
end;
$$;
