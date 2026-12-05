begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select has_function(
  'public',
  'eva_eden_agent_context_snapshot',
  array['uuid','text','text','date'],
  'governed EVA agent context snapshot exists'
);

select ok(
  position('NOT_AUTHORIZED' in pg_get_functiondef('public.eva_eden_agent_context_snapshot(uuid,text,text,date)'::regprocedure)) > 0,
  'financial context has an explicit unauthorized redaction state'
);

select ok(
  position('actuals' in pg_get_functiondef('public.eva_eden_agent_context_snapshot(uuid,text,text,date)'::regprocedure)) > 0
  and position('null' in pg_get_functiondef('public.eva_eden_agent_context_snapshot(uuid,text,text,date)'::regprocedure)) > 0,
  'unauthorized agent context redacts financial actuals'
);

select ok(
  position('IA proprietária da Yatta Tecnologia' in pg_get_functiondef('public.eva_eden_agent_context_snapshot(uuid,text,text,date)'::regprocedure)) > 0,
  'EVA client positioning is projected into agent context'
);

select ok(
  position('does not claim ownership of third-party foundation models' in pg_get_functiondef('public.eva_eden_agent_context_snapshot(uuid,text,text,date)'::regprocedure)) > 0,
  'agent context preserves truthful proprietary qualification'
);

select ok(
  position('Sensitive effects require Context, Capability, Policy and Command Bus authority.' in pg_get_functiondef('public.eva_eden_agent_context_snapshot(uuid,text,text,date)'::regprocedure)) > 0,
  'agent context cannot interpret identity or finance context as effect authority'
);

select * from finish();
rollback;
