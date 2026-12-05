begin;

create extension if not exists pgtap with schema extensions;

select plan(22);

select is(
  (select count(*)::int from private.eva_feature_flag_defaults
    where flag_key in ('eva.referral_request', 'eva.satisfaction_survey', 'eva.conversation_outcomes_events')
      and enabled = false),
  3,
  'the three new flags start off'
);

select ok(
  (select bool_and(relrowsecurity) from pg_class
    where oid in ('private.eva_postconsult_touches'::regclass, 'private.eva_referral_links'::regclass,
                  'private.eva_referrals'::regclass, 'public.eva_satisfaction_responses'::regclass)),
  'RLS is on for the new tables'
);
select ok(not has_table_privilege('anon', 'public.eva_satisfaction_responses', 'SELECT'),
  'anon cannot read satisfaction answers');
select ok(not has_table_privilege('authenticated', 'public.eva_satisfaction_responses', 'INSERT')
  and not has_table_privilege('authenticated', 'public.eva_satisfaction_responses', 'UPDATE'),
  'authenticated cannot write satisfaction answers');

select ok(
  not has_function_privilege('authenticated', 'public.eva_referral_link_get(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_referral_resolve_pending(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_postconsult_candidates(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_postconsult_claim(text,text,uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_postconsult_finish(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_conversation_outcomes_tick(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_conversation_insights_targets(integer,integer,integer)', 'EXECUTE'),
  'sending, claiming and scheduler RPCs are service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_postconsult_candidates(integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_referral_link_get(uuid)', 'EXECUTE'),
  'service_role can run the engine RPCs'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_referral_report(uuid,date,date)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_satisfaction_summary(uuid,date,date)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_crm_lead_satisfaction(uuid[])', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_conversation_insights_weekly_report(uuid,integer)', 'EXECUTE'),
  'the read RPCs are open to authenticated (RLS or an internal member check decides)'
);
select ok(
  not (select prosecdef from pg_proc where oid = 'public.eva_crm_lead_satisfaction(uuid[])'::regprocedure)
  and not (select prosecdef from pg_proc where oid = 'public.eva_satisfaction_summary(uuid,date,date)'::regprocedure)
  and not (select prosecdef from pg_proc where oid = 'public.eva_conversation_insights_weekly_report(uuid,integer)'::regprocedure),
  'the satisfaction and report reads are SECURITY INVOKER'
);

-- Sem sessão de service_role, as RPCs de envio recusam.
select throws_ok(
  $$select * from public.eva_postconsult_candidates(5)$$, '42501', null, 'candidates refuse a non service_role caller');
select throws_ok(
  $$select public.eva_referral_link_get(gen_random_uuid())$$, '42501', null, 'link_get refuses a non service_role caller');
select throws_ok(
  $$select public.eva_referral_report(null, current_date, current_date)$$, '22023', null, 'referral report validates input');
select throws_ok(
  $$select public.eva_satisfaction_summary(gen_random_uuid(), current_date, current_date - 1)$$, '22023', null,
  'satisfaction summary validates input');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;

select is((select count(*)::int from public.eva_postconsult_candidates(10)), 0,
  'no candidates while the flags are off');
select is(public.eva_referral_link_get(gen_random_uuid())->>'code', 'lead_unavailable',
  'link_get on a missing lead is a clean refusal');
select is(public.eva_conversation_outcomes_tick(10), 0, 'outcomes tick is a no-op while the flag is off');
select is((select count(*)::int from public.eva_conversation_insights_targets(7, 4, 3)), 0,
  'no insight targets without outcomes');

reset role;

-- Janela e regex: a resposta numérica só vale como nota quando é só a nota.
select is(
  (regexp_match('9 - ótimo atendimento',
    '^(?:nota\s*[:=-]?\s*)?(10|[0-9])(?:\s*/\s*10)?\s*(?:[-,.:!;]+\s*([\s\S]*))?$', 'i'))[1], '9',
  'score "9 - texto" is parsed');
select is(
  (regexp_match('10', '^(?:nota\s*[:=-]?\s*)?(10|[0-9])(?:\s*/\s*10)?\s*(?:[-,.:!;]+\s*([\s\S]*))?$', 'i'))[1], '10',
  'score 10 is parsed');
select is(
  regexp_match('7 dias', '^(?:nota\s*[:=-]?\s*)?(10|[0-9])(?:\s*/\s*10)?\s*(?:[-,.:!;]+\s*([\s\S]*))?$', 'i'),
  null::text[], 'a sentence that starts with a number is not a score');

select has_trigger('public', 'messages', 'eva_referral_claim', 'referral claim trigger exists');
select has_trigger('public', 'messages', 'eva_satisfaction_capture', 'satisfaction capture trigger exists');
select has_trigger('public', 'eva_finance_payments', 'eva_conv_outcome_on_payment_insert',
  'payment outcome trigger exists');

select * from finish();
rollback;
