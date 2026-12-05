begin;

create extension if not exists pgtap with schema extensions;

select plan(14);

select has_table('public', 'conversation_insight_runs', 'runs table exists');
select has_table('public', 'conversation_insights', 'insights table exists');
select has_table('public', 'conversation_insight_suggestions', 'suggestions table exists');
select ok(
  (select bool_and(relrowsecurity) from pg_class
    where oid in ('public.conversation_insight_runs'::regclass, 'public.conversation_insights'::regclass,
                  'public.conversation_insight_suggestions'::regclass)),
  'RLS is on for the three tables'
);
select ok(
  (select count(*) from pg_policies
    where schemaname = 'public' and tablename in
      ('conversation_insight_runs', 'conversation_insights', 'conversation_insight_suggestions')) >= 9,
  'each table has policies'
);
select ok(
  not has_table_privilege('anon', 'public.conversation_insights', 'SELECT'),
  'anon cannot read insights'
);
select ok(
  not has_table_privilege('authenticated', 'public.conversation_insights', 'INSERT'),
  'authenticated cannot write insights'
);
select ok(
  not has_table_privilege('authenticated', 'public.conversation_insight_suggestions', 'INSERT'),
  'authenticated cannot create suggestions'
);
select ok(
  has_column_privilege('authenticated', 'public.conversation_insight_suggestions', 'status', 'UPDATE')
  and not has_column_privilege('authenticated', 'public.conversation_insight_suggestions', 'suggestion', 'UPDATE'),
  'the owner can only decide, not rewrite a suggestion'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.conversation_insights'),
  false,
  'the flag starts off'
);
select is(public.eva_conversation_insights_enabled(), false, 'the flag reader reports off');
select ok(
  not has_function_privilege('authenticated', 'public.eva_conversation_insights_enabled()', 'EXECUTE')
  and not has_function_privilege('authenticated',
    'public.eva_conversation_insights_sample(uuid,timestamptz,integer)', 'EXECUTE'),
  'the RPCs are service_role only'
);
select ok(
  not (select prosecdef from pg_proc
    where oid = 'public.eva_conversation_insights_sample(uuid,timestamptz,integer)'::regprocedure),
  'the sampler is SECURITY INVOKER'
);
select is(
  (select count(*)::int from public.eva_conversation_insights_sample(gen_random_uuid(), now(), 10)),
  0,
  'sampling an empty company returns nothing'
);

select * from finish();
rollback;
