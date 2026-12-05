begin;

create extension if not exists pgtap with schema extensions;

select plan(38);

-- Structure and grants ------------------------------------------------------
select has_table('private', 'eva_automind_enrollments', 'the Automind state of each chip is a private table');
select ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_automind_enrollments'::regclass),
  'row level security is on for the Automind enrollments'
);
select ok(
  exists (select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_automind_enrollments'),
  'the Automind enrollments table has an explicit policy'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_automind_enrollments', 'SELECT'),
  'authenticated clients cannot read the Automind enrollments directly'
);
select hasnt_column('private', 'eva_automind_enrollments', 'token', 'the chip token is never stored with the enrollment');
select col_default_is('private', 'eva_chip_provisioning_budgets', 'automind_required_days', '7',
  'a chip stays 7 days in Automind by default');
select ok(
  has_function_privilege('authenticated', 'public.eva_automind_enroll_begin(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_automind_enroll_begin(uuid,uuid,uuid)', 'EXECUTE'),
  'only a signed-in owner begins an enrollment'
);
select ok(
  has_function_privilege('service_role', 'public.eva_automind_finish(uuid,uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_automind_finish(uuid,uuid,text,text)', 'EXECUTE'),
  'only the server records what Automind answered'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_automind_due_removals(integer)', 'EXECUTE'),
  'the browser cannot list automatic removals'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_chip_pipeline_assign_after_warmup(uuid)', 'EXECUTE'),
  'the browser cannot put a chip in the sales rotation'
);
select ok(
  not has_function_privilege('service_role', 'public.eva_warmup_claim_next(integer)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_warmup_record_sent(uuid,integer,text,text,text,integer)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_warmup_plan_day(uuid,date)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_warmup_session_set_script(uuid,jsonb)', 'EXECUTE'),
  'the internal chip-to-chip engine cannot run any more, not even as service role'
);
select ok(
  position('eva_chip_pipeline_require_owner' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0
  and position('Warm-up disabled (kill switch)' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0,
  'enrolling needs the active C-Level owner and the chip budget switched on'
);
select ok(
  position('agent_devices' in pg_get_functiondef('public.eva_chip_pipeline_attach_agent(uuid)'::regprocedure)) = 0
  and position('Chip budget disabled (kill switch)' in pg_get_functiondef('public.eva_chip_pipeline_attach_agent(uuid)'::regprocedure)) > 0,
  'warming no longer puts the chip in the sales rotation and still honours the kill switch'
);

-- Fixtures ------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"a7000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'a7000000-0000-4000-8000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'automind-owner@example.test', 'not-used-in-tests',
  now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.crm_empresas (id, name, slug)
values ('a7000000-0000-4000-8000-000000000010', 'Automind Test', 'automind-test');
insert into public.eva_products (id, code, name, status, launch_mode)
values ('a7000000-0000-4000-8000-000000000020', 'AUTOMIND-PROOF', 'Automind proof product', 'active', 'internal')
on conflict (id) do update set status = 'active';
insert into private.eva_chip_provisioning_budgets (empresa_id, product_id, enabled, reason, set_by)
values ('a7000000-0000-4000-8000-000000000010', 'a7000000-0000-4000-8000-000000000020', true,
        'pgTAP fixture', 'a7000000-0000-4000-8000-000000000001');
insert into public.devices (id, user_id, name, instance_name, status, provider, phone_number)
values ('a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000001',
        'Chip Automind', 'automind-chip', 'connected', 'uazapi', '5541999990001');
insert into public.device_empresa_assignments (device_id, empresa_id)
values ('a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000010');
insert into private.eva_warmup_pool_members (empresa_id, device_id, persona_name, reason, enrolled_by)
values ('a7000000-0000-4000-8000-000000000010', 'a7000000-0000-4000-8000-000000000030', 'Ana',
        'pgTAP fixture', 'a7000000-0000-4000-8000-000000000001');
-- This chip was bought through Salvy (a pipeline run points at it), so the chip
-- budget (kill switch) governs it.
insert into private.eva_chip_pipeline_runs (empresa_id, product_id, budget_id, area_code, display_name, daily_limit,
  status, device_id, created_by)
select 'a7000000-0000-4000-8000-000000000010', 'a7000000-0000-4000-8000-000000000020', b.id, '41', 'Chip Salvy', 20,
       'warming', 'a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000001'
  from private.eva_chip_provisioning_budgets b where b.empresa_id = 'a7000000-0000-4000-8000-000000000010';
-- Automind confirmed this chip 2 days ago (attempt key ...0040).
insert into private.eva_automind_enrollments (
  empresa_id, device_id, instance_name, status, last_operation, attempt_key, enrolled_at, created_by
) values (
  'a7000000-0000-4000-8000-000000000010', 'a7000000-0000-4000-8000-000000000030', 'automind-chip',
  'enrolled', 'enroll', 'a7000000-0000-4000-8000-000000000040', now() - interval '2 days',
  'a7000000-0000-4000-8000-000000000001'
);

-- Readiness -----------------------------------------------------------------
select is((private.eva_automind_state('a7000000-0000-4000-8000-000000000030')->>'daysInWarmup')::integer, 2,
  'days in warm-up count from the Automind confirmation');
select is((private.eva_automind_state('a7000000-0000-4000-8000-000000000030')->>'ready')::boolean, false,
  'a chip is not ready before the required days');
update private.eva_chip_provisioning_budgets set automind_required_days = 2
 where empresa_id = 'a7000000-0000-4000-8000-000000000010';
select is((private.eva_automind_state('a7000000-0000-4000-8000-000000000030')->>'ready')::boolean, true,
  'the required days are configurable per company');
select is((private.eva_automind_state('a7000000-0000-4000-8000-000000000030')->>'score')::integer, 100,
  'a connected healthy chip with the days done scores 100');
update private.eva_chip_provisioning_budgets set automind_required_days = 7
 where empresa_id = 'a7000000-0000-4000-8000-000000000010';

-- Service role paths --------------------------------------------------------
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(public.eva_automind_due_removals(20), '[]'::jsonb,
  'nothing is removed while the budget is on, the chip is in the pool and the days are not done');
select is(
  public.eva_warmup_observe_inbound('a7000000-0000-4000-8000-000000000030', '5511988887777')->>'source',
  'automind',
  'a message from an Automind chip never becomes a lead'
);

reset role;
update private.eva_chip_provisioning_budgets set enabled = false
 where empresa_id = 'a7000000-0000-4000-8000-000000000010';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(public.eva_automind_due_removals(20)->0->>'trigger', 'kill_switch',
  'switching the chip budget off lists the chip for automatic removal');
select throws_ok(
  $$ select public.eva_automind_remove_begin('a7000000-0000-4000-8000-000000000010',
       'a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000041', 'manual') $$,
  '42501', null,
  'a manual removal needs the owner, not the service role'
);
select is(
  (public.eva_automind_remove_begin('a7000000-0000-4000-8000-000000000010',
     'a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000041', 'kill_switch')->>'allowed')::boolean,
  true,
  'the server begins the automatic removal of a confirmed chip'
);
select is(
  (public.eva_automind_remove_begin('a7000000-0000-4000-8000-000000000010',
     'a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000042', 'kill_switch')->>'allowed')::boolean,
  false,
  'a second removal while one is in flight does not call Automind again'
);
select throws_ok(
  $$ select public.eva_automind_finish('a7000000-0000-4000-8000-000000000030',
       'a7000000-0000-4000-8000-000000000042', 'removed', null) $$,
  '23514', null,
  'only the attempt that began can be finished'
);
select is(
  public.eva_automind_finish('a7000000-0000-4000-8000-000000000030',
    'a7000000-0000-4000-8000-000000000041', 'unknown', 'Raul Upstream Timeout!')->>'status',
  'unknown',
  'a timeout leaves the chip in the unknown state'
);
select is(
  (select error_code from private.eva_automind_enrollments where device_id = 'a7000000-0000-4000-8000-000000000030'),
  'raul_upstream_timeout',
  'the stored error code is sanitized'
);
select is(public.eva_automind_due_removals(20), '[]'::jsonb,
  'an unknown chip is never retried automatically');
select is(
  (public.eva_automind_remove_begin('a7000000-0000-4000-8000-000000000010',
     'a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000043', 'kill_switch')->>'allowed')::boolean,
  false,
  'automatic removal does not touch an unknown chip'
);
-- The ledger is not readable by service_role directly; assert as the test owner.
reset role;
select is(
  (select count(*)::integer from public.eva_event_ledger
    where aggregate_type = 'automind_enrollment' and payload->>'deviceId' = 'a7000000-0000-4000-8000-000000000030'),
  2,
  'the removal request and its outcome are in the ledger'
);

-- Own chip (no Salvy request): the budget does not govern it --------------------
-- The owner's own chip is in the pool and confirmed in Automind, the budget is off.
insert into public.devices (id, user_id, name, instance_name, status, provider, phone_number)
values ('a7000000-0000-4000-8000-000000000031', 'a7000000-0000-4000-8000-000000000001',
        'Chip proprio', 'automind-own', 'connected', 'uazapi', '5541999990002');
insert into public.device_empresa_assignments (device_id, empresa_id)
values ('a7000000-0000-4000-8000-000000000031', 'a7000000-0000-4000-8000-000000000010');
insert into private.eva_warmup_pool_members (empresa_id, device_id, persona_name, reason, enrolled_by)
values ('a7000000-0000-4000-8000-000000000010', 'a7000000-0000-4000-8000-000000000031', 'Bia',
        'pgTAP fixture', 'a7000000-0000-4000-8000-000000000001');
insert into private.eva_automind_enrollments (
  empresa_id, device_id, instance_name, status, last_operation, attempt_key, enrolled_at, created_by
) values (
  'a7000000-0000-4000-8000-000000000010', 'a7000000-0000-4000-8000-000000000031', 'automind-own',
  'enrolled', 'enroll', 'a7000000-0000-4000-8000-000000000050', now() - interval '1 day',
  'a7000000-0000-4000-8000-000000000001'
);
select is(private.eva_chip_is_salvy('a7000000-0000-4000-8000-000000000030'), true,
  'a chip with a Salvy pipeline run is a Salvy chip');
select is(private.eva_chip_is_salvy('a7000000-0000-4000-8000-000000000031'), false,
  'a chip with no Salvy request is the owner''s own chip');
select ok(
  not has_function_privilege('authenticated', 'private.eva_chip_is_salvy(uuid)', 'EXECUTE'),
  'the Salvy-chip test is not callable from the browser'
);
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_automind_due_removals(20), '[]'::jsonb,
  'with the budget off, an own chip confirmed in Automind is not listed for removal');
reset role;
select ok(
  position('eva_chip_is_salvy' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0
  and position('eva_chip_pipeline_require_owner' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0
  and position('device_empresa_assignments' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0
  and position('agent_devices' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0
  and position('on conflict (device_id) do update' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0,
  'enrolling an own chip keeps the C-Level owner, the company, the rotation check and idempotency'
);
select ok(
  position('Warm-up disabled (kill switch)' in pg_get_functiondef('public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure)) > 0,
  'the budget kill switch still blocks a Salvy chip'
);
select ok(
  position('salvyChip' in pg_get_functiondef('public.eva_warmup_overview(uuid)'::regprocedure)) > 0,
  'the overview tells the screen which chips are Salvy chips'
);
-- A Salvy chip with the budget off is still removed automatically (chip 30 is
-- unknown by now, so put it back to confirmed).
update private.eva_automind_enrollments set status = 'enrolled'
 where device_id = 'a7000000-0000-4000-8000-000000000030';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_automind_due_removals(20)->0->>'deviceId', 'a7000000-0000-4000-8000-000000000030',
  'with the budget off, only the Salvy chip is listed for removal');
reset role;

-- Owner-only RPCs refuse a signed-in user who is not the C-Level owner.
reset role;
set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"a7000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select throws_ok(
  $$ select public.eva_automind_enroll_begin('a7000000-0000-4000-8000-000000000010',
       'a7000000-0000-4000-8000-000000000030', 'a7000000-0000-4000-8000-000000000044') $$,
  '42501', null,
  'a user who is not the active C-Level owner cannot enroll a chip'
);

reset role;
select * from finish();

rollback;
