-- An unknown provider receipt is not permission to hide the customer thread.
-- Archive the other historical conversations, but retain the one requiring a
-- delivery reconciliation in the operational CRM.
do $$
declare
  v_definition text;
  v_predicate text := 'coalesce(last_message_at, created_at) < p_cutoff_at';
  v_replacement text := E'coalesce(last_message_at, created_at) < p_cutoff_at\n     and not exists (\n       select 1 from public.message_delivery_outbox cutoff_outbox\n        where cutoff_outbox.conversation_id = conversations.id\n          and cutoff_outbox.status in (''pending'', ''sending'', ''delivery_unknown'')\n     )';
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
