begin;

create extension if not exists pgtap with schema extensions;

select plan(12);

select has_table('public', 'conversation_outcomes', 'conversation outcomes table exists');
select ok(
  (select relrowsecurity from pg_class where oid = 'public.conversation_outcomes'::regclass),
  'conversation_outcomes has RLS on'
);
select ok(
  not has_table_privilege('anon', 'public.conversation_outcomes', 'SELECT'),
  'anon cannot read outcomes'
);
select ok(
  not has_table_privilege('authenticated', 'public.conversation_outcomes', 'INSERT'),
  'authenticated cannot write outcomes'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_conversation_outcomes_sync(timestamptz,integer)', 'EXECUTE'),
  'the sync is service_role only'
);
select ok(
  not (select prosecdef from pg_proc where oid = 'public.eva_conversation_outcomes_sync(timestamptz,integer)'::regprocedure),
  'the sync is SECURITY INVOKER'
);
select has_column('public', 'messages', 'agent_id', 'messages record the agent');
select has_column('public', 'messages', 'campaign_id', 'messages record the campaign');

-- retention never queues commercial history for review
insert into public.profiles(id) select id from auth.users limit 1 on conflict do nothing;
do $$
declare v_user uuid; v_id uuid;
begin
  select id into v_user from public.profiles limit 1;
  if v_user is null then return; end if;
  insert into private.retention_candidates(owner_user_id, source_table, source_id, source_recorded_at, eligible_at)
  values (v_user, 'messages', gen_random_uuid(), now() - interval '2 years', now() - interval '1 year')
  returning id into v_id;
  perform set_config('t.cand', v_id::text, true);
end $$;
select is(
  (select status from private.retention_candidates where id = nullif(current_setting('t.cand', true), '')::uuid),
  case when nullif(current_setting('t.cand', true), '') is null then null else 'skipped' end,
  'a message retention candidate is born skipped'
);

select ok(
  exists (select 1 from pg_trigger where tgname = 'messages_block_history_delete' and tgenabled <> 'D'),
  'direct delete guard exists on messages'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.history.block_hard_delete'),
  false,
  'the delete guard flag starts off'
);
select ok(
  exists (select 1 from pg_trigger where tgname = 'messages_fill_agent'),
  'agent attribution trigger exists'
);

select * from finish();

rollback;
