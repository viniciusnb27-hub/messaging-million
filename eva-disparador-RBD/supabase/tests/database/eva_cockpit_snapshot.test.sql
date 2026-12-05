begin;

create extension if not exists pgtap with schema extensions;

select plan(7);

select has_function('public', 'eva_cockpit_snapshot', array['uuid', 'date', 'date', 'uuid', 'text', 'text'], 'the cockpit snapshot RPC exists');
select is(
  (select prosecdef from pg_proc where oid = 'public.eva_cockpit_snapshot(uuid,date,date,uuid,text,text)'::regprocedure),
  false,
  'the cockpit snapshot is SECURITY INVOKER so RLS applies'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_cockpit_snapshot(uuid,date,date,uuid,text,text)', 'EXECUTE'),
  'authenticated users can open the cockpit'
);
select ok(
  not has_function_privilege('anon', 'public.eva_cockpit_snapshot(uuid,date,date,uuid,text,text)', 'EXECUTE'),
  'anonymous clients cannot call the cockpit'
);

-- Executa a função: plpgsql só resolve as colunas na chamada, e a 20261025170000
-- passou no CI lendo crm_leads.source_campaign_id, que não existe.
select lives_ok(
  $$select public.eva_cockpit_snapshot(gen_random_uuid())$$,
  'the cockpit snapshot runs end to end'
);
select is(
  (select array_agg(k order by k) from jsonb_object_keys(public.eva_cockpit_snapshot(gen_random_uuid())) k),
  array['ai_cost','campaigns','chips','delinquency','filters','funnel','generated_at','pending_approvals','recurring','sales'],
  'the cockpit snapshot returns every section'
);
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-4000-8000-0000000000c0"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_cockpit_snapshot(gen_random_uuid())$$,
  'an authenticated caller runs the cockpit under its own RLS'
);
reset role;

select * from finish();
rollback;
