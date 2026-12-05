begin;

create extension if not exists pgtap with schema extensions;

select plan(16);

select has_table('private', 'eva_chip_provisioning_budgets', 'the owner budget and kill switch live in a private table');
select has_table('private', 'eva_chip_pipeline_runs', 'each chip in the pipeline has a private durable run');
select col_default_is('private', 'eva_chip_provisioning_budgets', 'enabled', 'false', 'the budget starts disabled: nothing runs until the owner enables it');
select ok(
  not has_table_privilege('authenticated', 'private.eva_chip_provisioning_budgets', 'SELECT'),
  'authenticated clients cannot read the budget directly'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_chip_pipeline_runs', 'UPDATE'),
  'authenticated clients cannot change a run directly'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_chip_budget_set(uuid,uuid,boolean,integer,bigint,bigint,integer,text)', 'EXECUTE'),
  'the owner sets the budget through the governed RPC'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_chip_pipeline_plan(uuid,integer,text,uuid,text,text)', 'EXECUTE'),
  'the owner plans chips through the governed RPC'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_chip_pipeline_claim_step(uuid)', 'EXECUTE'),
  'the browser cannot claim a pipeline step'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_chip_pipeline_attach_agent(uuid)', 'EXECUTE'),
  'the browser cannot attach a chip to an agent rotation'
);
select ok(
  has_function_privilege('service_role', 'public.eva_chip_pipeline_record_step(uuid,text,jsonb,text)', 'EXECUTE'),
  'only the server records step outcomes'
);
select ok(
  -- Desde 20261026800100: dono ou Diretoria (c_level + admin) via eva_chip_can_manage.
  position('eva_chip_can_manage' in pg_get_functiondef('private.eva_chip_pipeline_require_owner(uuid)'::regprocedure)) > 0
  and position('integrations.salvy.manage' in pg_get_functiondef('private.eva_chip_can_manage(uuid,uuid)'::regprocedure)) > 0
  and position('eva_is_c_level_owner' in pg_get_functiondef('private.eva_is_chip_director(uuid)'::regprocedure)) > 0,
  'owner RPCs require the active C-Level owner with the Salvy capability'
);
select ok(
  position('Chip budget is not enabled' in pg_get_functiondef('public.eva_chip_pipeline_plan(uuid,integer,text,uuid,text,text)'::regprocedure)) > 0
  and position('Chip budget exceeded' in pg_get_functiondef('public.eva_chip_pipeline_plan(uuid,integer,text,uuid,text,text)'::regprocedure)) > 0
  and position('Chip budget cost exceeded' in pg_get_functiondef('public.eva_chip_pipeline_plan(uuid,integer,text,uuid,text,text)'::regprocedure)) > 0,
  'planning refuses without an enabled budget and above the number or cost cap'
);
select ok(
  position('Chip budget disabled (kill switch)' in pg_get_functiondef('public.eva_chip_pipeline_claim_step(uuid)'::regprocedure)) > 0,
  'every step re-checks the kill switch before anything happens'
);
select ok(
  position('Chip budget disabled (kill switch)' in pg_get_functiondef('public.eva_chip_pipeline_attach_agent(uuid)'::regprocedure)) > 0,
  'attaching a chip to the rotation also honours the kill switch'
);
select ok(
  position('Invalid chip step transition' in pg_get_functiondef('public.eva_chip_pipeline_record_step(uuid,text,jsonb,text)'::regprocedure)) > 0,
  'steps only move forward'
);
select ok(
  position('save_agent_device_pool' in pg_get_functiondef('public.eva_chip_pipeline_attach_agent(uuid)'::regprocedure)) = 0,
  'a new chip joins the rotation without replacing the agent pool'
);

select * from finish();

rollback;
