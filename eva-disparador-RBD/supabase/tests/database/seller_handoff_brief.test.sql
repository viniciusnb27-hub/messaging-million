begin;

create extension if not exists pgtap with schema extensions;

select plan(5);

select has_function('public', 'eva_seller_handoff_briefs', array['uuid', 'uuid[]'], 'the seller has a handoff brief RPC');
select ok(
  has_function_privilege('authenticated', 'public.eva_seller_handoff_briefs(uuid,uuid[])', 'EXECUTE'),
  'signed-in sellers can read the brief'
);
select ok(
  not has_function_privilege('anon', 'public.eva_seller_handoff_briefs(uuid,uuid[])', 'EXECUTE'),
  'anonymous callers cannot read the brief'
);
select ok(
  position('private.eva_sales_proposal_actor_lead(p_empresa_id, v_lead_id)' in pg_get_functiondef('public.eva_seller_handoff_briefs(uuid,uuid[])'::regprocedure)) > 0,
  'each lead is authorized with the same rule as the proposal RPCs (own leads only)'
);
select ok(
  position('cpfMasked' in pg_get_functiondef('public.eva_seller_handoff_briefs(uuid,uuid[])'::regprocedure)) > 0
  and position('cnpjMasked' in pg_get_functiondef('public.eva_seller_handoff_briefs(uuid,uuid[])'::regprocedure)) > 0,
  'documents are masked in the brief'
);

select * from finish();

rollback;
