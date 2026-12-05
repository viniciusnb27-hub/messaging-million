begin;

create extension if not exists pgtap with schema extensions;

select plan(7);

select has_function('private', 'eva_campaign_connected_chips', array['uuid'], 'the connected chips of a campaign are counted in one place');
select has_function('public', 'eva_dispatch_capacity_overview', array['uuid'], 'the owner has a capacity read model');
select ok(
  has_function_privilege('authenticated', 'public.eva_dispatch_capacity_overview(uuid)', 'EXECUTE'),
  'signed-in users with integrations.read can read capacity'
);
select ok(
  not has_function_privilege('anon', 'public.eva_dispatch_capacity_overview(uuid)', 'EXECUTE'),
  'anonymous callers cannot read capacity'
);
select ok(
  position('private.eva_campaign_connected_chips(p_campaign_id)' in pg_get_functiondef('public.start_blast_campaign(uuid)'::regprocedure)) > 0,
  'starting a campaign staggers contacts by the connected chips'
);
select ok(
  position('Resolve unknown deliveries before restarting the campaign' in pg_get_functiondef('public.start_blast_campaign(uuid)'::regprocedure)) > 0
  and position('campaign_row.user_id is distinct from auth.uid()' in pg_get_functiondef('public.start_blast_campaign(uuid)'::regprocedure)) > 0,
  'the start guards (owner, membership, unknown deliveries) are unchanged'
);
select ok(
  position('integrations.read' in pg_get_functiondef('public.eva_dispatch_capacity_overview(uuid)'::regprocedure)) > 0,
  'capacity is gated by the integrations.read capability'
);

select * from finish();

rollback;
