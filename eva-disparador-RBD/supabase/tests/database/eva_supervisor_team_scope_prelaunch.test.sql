begin;
create extension if not exists pgtap with schema extensions;
select plan(71);

set local session_replication_role = replica;

insert into auth.users(
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('a1800000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'supervisor-scope@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1800000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'team-seller-one@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1800000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'team-seller-two@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1800000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'other-team-seller@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1800000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'supervisor-without-team@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1800000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'c-level-scope@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles(id, name, email, active) values
  ('a1800000-0000-0000-0000-000000000001', 'Scope Supervisor', 'supervisor-scope@example.test', true),
  ('a1800000-0000-0000-0000-000000000002', 'Scoped Seller One', 'team-seller-one@example.test', true),
  ('a1800000-0000-0000-0000-000000000003', 'Scoped Seller Two', 'team-seller-two@example.test', true),
  ('a1800000-0000-0000-0000-000000000004', 'Other Team Seller', 'other-team-seller@example.test', true),
  ('a1800000-0000-0000-0000-000000000005', 'Supervisor Without Team', 'supervisor-without-team@example.test', true),
  ('a1800000-0000-0000-0000-000000000006', 'Scope C-Level', 'c-level-scope@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas(id, name, slug, active) values
  ('a1800000-0000-0000-0000-000000000101', 'Supervisor Scope Company', 'supervisor-scope-company', true),
  ('a1800000-0000-0000-0000-000000000102', 'Other Tenant Company', 'other-tenant-company', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001', 'operator', true),
  ('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000002', 'seller', true),
  ('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000003', 'seller', true),
  ('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000004', 'seller', true),
  ('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000005', 'operator', true),
  ('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000006', 'operator', true),
  ('a1800000-0000-0000-0000-000000000102', 'a1800000-0000-0000-0000-000000000001', 'operator', true)
on conflict (empresa_id, user_id) do update set active = excluded.active;

insert into public.user_roles(user_id, role) values
  ('a1800000-0000-0000-0000-000000000001', 'supervisor'::public.app_role),
  ('a1800000-0000-0000-0000-000000000002', 'seller'::public.app_role),
  ('a1800000-0000-0000-0000-000000000003', 'seller'::public.app_role),
  ('a1800000-0000-0000-0000-000000000004', 'seller'::public.app_role),
  ('a1800000-0000-0000-0000-000000000005', 'supervisor'::public.app_role),
  ('a1800000-0000-0000-0000-000000000006', 'c_level'::public.app_role)
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'a1800000-0000-0000-0000-000000000006', true, 'a1800000-0000-0000-0000-000000000006', 'Customer360 scope fixture')
on conflict (singleton) do update set
  user_id = excluded.user_id,
  active = excluded.active,
  appointed_by = excluded.appointed_by,
  appointment_reason = excluded.appointment_reason;

insert into public.commercial_teams(
  id, empresa_id, name, supervisor_user_id, manager_user_id, franchise_user_id, active
) values
  ('a1800000-0000-0000-0000-000000000111', 'a1800000-0000-0000-0000-000000000101', 'Scoped Team One', 'a1800000-0000-0000-0000-000000000001', 'a1800000-0000-0000-0000-000000000002', null, true),
  ('a1800000-0000-0000-0000-000000000112', 'a1800000-0000-0000-0000-000000000101', 'Scoped Team Two', 'a1800000-0000-0000-0000-000000000001', null, 'a1800000-0000-0000-0000-000000000003', true),
  ('a1800000-0000-0000-0000-000000000113', 'a1800000-0000-0000-0000-000000000101', 'Other Team', 'a1800000-0000-0000-0000-000000000004', null, null, true)
on conflict (id) do update set
  active = excluded.active,
  manager_user_id = excluded.manager_user_id,
  franchise_user_id = excluded.franchise_user_id;

insert into public.commercial_team_members(team_id, seller_user_id, active) values
  ('a1800000-0000-0000-0000-000000000111', 'a1800000-0000-0000-0000-000000000002', true),
  ('a1800000-0000-0000-0000-000000000112', 'a1800000-0000-0000-0000-000000000003', true),
  ('a1800000-0000-0000-0000-000000000113', 'a1800000-0000-0000-0000-000000000004', true)
on conflict (team_id, seller_user_id) do update set active = excluded.active;

insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('a1800000-0000-0000-0000-000000000121', 'Supervisor Scope Pipeline', 'a1800000-0000-0000-0000-000000000001', 0, 'a1800000-0000-0000-0000-000000000101')
on conflict (id) do nothing;

insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('a1800000-0000-0000-0000-000000000122', 'a1800000-0000-0000-0000-000000000121', 'Scope Stage', 0, '#2563eb', 'a1800000-0000-0000-0000-000000000101')
on conflict (id) do nothing;

insert into public.crm_leads(
  id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, primary_email,
  notes, assigned_seller_id, lifecycle_status, value, next_action_at, updated_at
) values
  ('a1800000-0000-0000-0000-000000000131', 'a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000121', 'a1800000-0000-0000-0000-000000000122', 'Scoped Customer One', 'fixture-contact-131', 'fixture-131@example.test', 'fixture private note 131', 'a1800000-0000-0000-0000-000000000002', 'active', null, now() + interval '1 hour', now() - interval '2 minutes'),
  ('a1800000-0000-0000-0000-000000000132', 'a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000121', 'a1800000-0000-0000-0000-000000000122', 'Scoped Customer Two', 'fixture-contact-132', 'fixture-132@example.test', 'fixture private note 132', 'a1800000-0000-0000-0000-000000000003', 'active', null, now() + interval '2 hours', now() - interval '1 minute'),
  ('a1800000-0000-0000-0000-000000000133', 'a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000121', 'a1800000-0000-0000-0000-000000000122', 'Other Team Customer', 'fixture-contact-133', 'fixture-133@example.test', 'fixture private note 133', 'a1800000-0000-0000-0000-000000000004', 'active', null, now() + interval '3 hours', now()),
  ('a1800000-0000-0000-0000-000000000134', 'a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000121', 'a1800000-0000-0000-0000-000000000122', 'Scoped Converted Customer', 'fixture-contact-134', 'fixture-134@example.test', 'fixture private note 134', 'a1800000-0000-0000-0000-000000000002', 'converted', 1250.50, null, now())
on conflict (id) do nothing;

insert into public.eva_event_ledger(
  id, empresa_id, aggregate_type, aggregate_id, event_type, payload, occurred_at
) values (
  'a1800000-0000-0000-0000-000000000141',
  'a1800000-0000-0000-0000-000000000101',
  'CRM_LEAD',
  'a1800000-0000-0000-0000-000000000131',
  'CUSTOMER_SCOPE_FIXTURE',
  '{"restricted":"event payload must not leave the DTO"}'::jsonb,
  now()
)
on conflict (id) do nothing;

insert into public.eva_operational_records(
  id, empresa_id, domain, record_type, title, status, customer_id, amount_cents,
  metadata, updated_at
) values (
  'a1800000-0000-0000-0000-000000000142',
  'a1800000-0000-0000-0000-000000000101',
  'CRM',
  'CUSTOMER_SCOPE_FIXTURE',
  'raw fixture record title must not leave the DTO',
  'OPEN',
  'a1800000-0000-0000-0000-000000000131',
  12345,
  '{"restricted":"record metadata must not leave the DTO"}'::jsonb,
  now()
)
on conflict (id) do nothing;

insert into public.eva_action_items(
  id, empresa_id, source_domain, source_type, source_id, title, priority, status, due_at
) values
  ('a1800000-0000-0000-0000-000000000143', 'a1800000-0000-0000-0000-000000000101', 'CRM', 'LEAD', 'a1800000-0000-0000-0000-000000000131', 'Sensitive contact fixture-131@example.test must not leave proposals', 'HIGH', 'OPEN', now() + interval '30 minutes'),
  ('a1800000-0000-0000-0000-000000000144', 'a1800000-0000-0000-0000-000000000101', 'CRM', 'LEAD', 'a1800000-0000-0000-0000-000000000133', 'Other team action', 'HIGH', 'OPEN', now() + interval '30 minutes'),
  ('a1800000-0000-0000-0000-000000000145', 'a1800000-0000-0000-0000-000000000101', 'OTHER', 'NON_CRM', 'a1800000-0000-0000-0000-000000000199', 'Non-CRM action must never enter Customer360 proposals', 'HIGH', 'OPEN', now() + interval '30 minutes')
on conflict (id) do nothing;

insert into private.eva_capability_templates(template_key, capabilities, active) values
  ('supervision-scope-fixture', array['supervision.workspace.read'], true)
on conflict (template_key) do update set capabilities = excluded.capabilities, active = true;

insert into private.eva_org_units(id, empresa_id, unit_type, code, name, active) values
  ('a1800000-0000-0000-0000-000000000151', 'a1800000-0000-0000-0000-000000000101', 'department', 'supervision-scope-fixture', 'Supervision Scope Fixture', true)
on conflict (id) do update set active = true;

insert into private.eva_org_positions(
  id, empresa_id, unit_id, user_id, position_key, title, capability_template_key,
  is_primary, active_from, active
) values (
  'a1800000-0000-0000-0000-000000000152',
  'a1800000-0000-0000-0000-000000000101',
  'a1800000-0000-0000-0000-000000000151',
  'a1800000-0000-0000-0000-000000000005',
  'supervision-scope-fixture',
  'Supervision Scope Fixture',
  'supervision-scope-fixture',
  true,
  current_date,
  true
)
on conflict (id) do update set active = true, capability_template_key = excluded.capability_template_key;

insert into private.eva_user_capability_overrides(
  empresa_id, user_id, capability, effect, reason
) values (
  'a1800000-0000-0000-0000-000000000101',
  'a1800000-0000-0000-0000-000000000004',
  'supervision.team.read',
  'grant',
  'scope hardening fixture: untrusted grant must not create supervision'
)
on conflict (empresa_id, user_id, capability) do update
set effect = excluded.effect, reason = excluded.reason;

set local session_replication_role = origin;
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000001', true);

select has_function('private', 'eva_supervised_team_ids', array['uuid', 'uuid'], 'private team scope helper exists');
select has_function('private', 'eva_has_supervised_team', array['uuid', 'uuid'], 'private supervisor scope predicate exists');
select has_function('private', 'eva_can_read_customer360', array['uuid', 'uuid', 'uuid'], 'private Customer360 scope authority exists');
select has_function('public', 'eva_supervisor_customer_list', array['uuid', 'integer', 'timestamp with time zone'], 'scoped supervisor customer list exists');
select ok(not has_function_privilege('authenticated', 'private.eva_supervised_team_ids(uuid,uuid)', 'EXECUTE'), 'browser cannot call private team IDs helper');
select ok(not has_function_privilege('authenticated', 'private.eva_can_read_customer360(uuid,uuid,uuid)', 'EXECUTE'), 'browser cannot call private Customer360 scope authority');
select ok(not has_function_privilege('anon', 'public.eva_supervisor_customer_list(uuid,integer,timestamp with time zone)', 'EXECUTE'), 'anon cannot execute supervisor customer list');
select ok(has_function_privilege('authenticated', 'public.eva_supervisor_customer_list(uuid,integer,timestamp with time zone)', 'EXECUTE'), 'authenticated users can reach the guarded supervisor customer list');
select ok(not has_function_privilege('anon', 'public.eva_supervisor_commercial_summary(uuid,date)', 'EXECUTE'), 'anon cannot execute supervisor summary');
select ok(has_function_privilege('authenticated', 'public.eva_supervisor_commercial_summary(uuid,date)', 'EXECUTE'), 'authenticated users can reach the guarded supervisor summary');
select ok(not has_function_privilege('anon', 'public.eva_customer_360(uuid,uuid)', 'EXECUTE'), 'anon cannot execute Customer360');
select ok(not has_function_privilege('anon', 'public.eva_customer_360_current_moment(uuid,uuid)', 'EXECUTE'), 'anon cannot execute Customer360 Current Moment');
select ok(has_function_privilege('authenticated', 'public.eva_customer_360_current_moment(uuid,uuid)', 'EXECUTE'), 'authenticated callers reach the guarded Customer360 Current Moment');
select ok(not has_function_privilege('anon', 'public.eva_next_best_action_proposals(uuid,uuid,integer)', 'EXECUTE'), 'anon cannot execute Next Best Action');
select ok(has_function_privilege('authenticated', 'public.eva_next_best_action_proposals(uuid,uuid,integer)', 'EXECUTE'), 'authenticated callers reach guarded Next Best Action');
select ok(not has_function_privilege('anon', 'private.commercial_team_can_view(uuid)', 'EXECUTE'), 'anon cannot execute the team RLS predicate');
select ok(has_function_privilege('authenticated', 'private.commercial_team_can_view(uuid)', 'EXECUTE'), 'authenticated callers retain the team RLS predicate needed by policies');

select is(
  cardinality(private.eva_supervised_team_ids('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001')),
  2,
  'supervisor scope contains exactly both assigned active teams'
);
select is(
  cardinality(private.eva_supervised_team_ids('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000004')),
  0,
  'a seller recorded in supervisor_user_id does not obtain team scope without the supervisor role'
);
select ok(
  'supervision.workspace.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001'))
  and 'supervision.team.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001'))
  and 'supervision.results.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001')),
  'active supervisor with active teams receives only the prelaunch supervision reads'
);
select ok(
  (public.eva_my_runtime_context('a1800000-0000-0000-0000-000000000101')->'capabilities') ? 'supervision.workspace.read',
  'runtime context exposes the derived supervisor capability without an override'
);
select ok(
  not ('supervision.workspace.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000005'))),
  'supervisor role without an active team receives no supervision capability'
);
select ok(
  not ('supervision.workspace.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000005'))),
  'a capability template cannot grant supervision without active assigned team scope'
);
select ok(
  not ('supervision.team.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000004'))),
  'a capability override cannot turn a non-supervisor into a team supervisor'
);
select ok(
  not ('org.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001')))
  and not ('executive.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001')))
  and not ('finance.management.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001')))
  and not ('finance.dre.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001'))),
  'supervisor team scope never derives organization, executive, or finance capabilities'
);
select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000005', true);
select throws_ok(
  $$select public.eva_supervisor_commercial_summary('a1800000-0000-0000-0000-000000000101', date_trunc('month', current_date)::date)$$,
  '42501', 'Sem acesso supervisor',
  'authenticated supervisor without an active team cannot call the summary directly'
);
select throws_ok(
  $$select public.eva_supervisor_customer_list('a1800000-0000-0000-0000-000000000101', 100, null)$$,
  '42501', 'Sem acesso clientes da equipe',
  'authenticated supervisor without an active team cannot call the customer list directly'
);
select is(
  (select array_to_string(proconfig, ',') from pg_proc where oid = 'private.eva_supervised_team_ids(uuid,uuid)'::regprocedure),
  'search_path=pg_catalog, private',
  'private team scope helper uses only trusted schemas in its SECURITY DEFINER search path'
);
select is(
  (select array_to_string(proconfig, ',') from pg_proc where oid = 'public.eva_supervisor_commercial_summary(uuid,date)'::regprocedure),
  'search_path=pg_catalog, private',
  'supervisor summary uses only trusted schemas in its SECURITY DEFINER search path'
);
select is(
  (
    select count(*)
    from pg_proc
    where oid = any(array[
      'private.eva_supervised_team_ids(uuid,uuid)'::regprocedure,
      'private.eva_has_supervised_team(uuid,uuid)'::regprocedure,
      'private.commercial_team_can_view(uuid)'::regprocedure,
      'private.eva_effective_capabilities(uuid,uuid)'::regprocedure,
      'private.eva_can_read_customer360(uuid,uuid,uuid)'::regprocedure,
      'public.eva_supervisor_commercial_summary(uuid,date)'::regprocedure,
      'public.eva_supervisor_customer_list(uuid,integer,timestamp with time zone)'::regprocedure,
      'public.eva_customer_360(uuid,uuid)'::regprocedure,
      'public.eva_customer_360_current_moment(uuid,uuid)'::regprocedure,
      'public.eva_next_best_action_proposals(uuid,uuid,integer)'::regprocedure
    ])
      and array_to_string(proconfig, ',') = 'search_path=pg_catalog, private'
  ),
  10::bigint,
  'every Customer360 and supervisor-scope SECURITY DEFINER function resolves objects only through trusted schemas'
);
select ok(
  position(
    'eva_sales_commission_entitlements' in
      pg_get_functiondef('public.eva_supervisor_commercial_summary(uuid,date)'::regprocedure)
  ) = 0
  and position(
    'eva_sales_quotas' in
      pg_get_functiondef('public.eva_supervisor_commercial_summary(uuid,date)'::regprocedure)
  ) = 0,
  'supervisor summary has no commission or quota source dependency'
);
select ok(
  position('to_jsonb(' in pg_get_functiondef('public.eva_customer_360(uuid,uuid)'::regprocedure)) = 0,
  'Customer360 never serializes full database rows into the caller DTO'
);
select ok(
  position('to_jsonb(' in pg_get_functiondef('public.eva_customer_360_current_moment(uuid,uuid)'::regprocedure)) = 0,
  'Current Moment never serializes full database rows into the caller DTO'
);
select ok(
  position('to_jsonb(' in pg_get_functiondef('public.eva_next_best_action_proposals(uuid,uuid,integer)'::regprocedure)) = 0,
  'Next Best Action never serializes full database rows into the caller DTO'
);

select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000001', true);
select is(
  (public.eva_supervisor_commercial_summary('a1800000-0000-0000-0000-000000000101', date_trunc('month', current_date)::date)->>'teamCount')::integer,
  2,
  'supervisor summary aggregates the union of assigned teams'
);
select is(
  jsonb_array_length(public.eva_supervisor_customer_list('a1800000-0000-0000-0000-000000000101', 100, null)->'customers'),
  3,
  'supervisor customer list includes only sellers from assigned teams'
);
select is(
  (public.eva_supervisor_commercial_summary('a1800000-0000-0000-0000-000000000101', date_trunc('month', current_date)::date)->>'actualCents')::bigint,
  125050::bigint,
  'supervisor production derives only from converted CRM lead value in the selected month'
);
select is(
  (public.eva_supervisor_customer_list('a1800000-0000-0000-0000-000000000101', 100, null)->>'externalEffects')::boolean,
  false,
  'supervisor customer list is explicitly read-only with external effects off'
);
select ok(
  not exists (
    select 1
    from jsonb_array_elements(
      public.eva_supervisor_customer_list('a1800000-0000-0000-0000-000000000101', 100, null)->'customers'
    ) customer
    where customer ?| array['contactNumber', 'contact_number', 'primaryEmail', 'primary_email', 'notes', 'value']
  ),
  'supervisor customer list omits direct contact, note, and raw value fields'
);
select is(
  public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')->'customer'->>'id',
  'a1800000-0000-0000-0000-000000000131',
  'supervisor can read a customer assigned to a seller in the active team scope'
);
select is(
  (
    select array_agg(key order by key)
    from jsonb_object_keys(
      public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')->'customer'
    ) key
  ),
  array['id', 'lifecycleStatus', 'name', 'nextActionAt', 'opportunityValueCents', 'sellerUserId', 'updatedAt']::text[],
  'Customer360 customer DTO is exactly the approved minimized whitelist'
);
select ok(
  not (
    public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')->'customer'
      ?| array['contactNumber', 'contact_number', 'primaryEmail', 'primary_email', 'notes']
  )
  and not (
    public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')->'timeline'->0
      ? 'payload'
  )
  and not (
    public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')->'relatedRecords'->0
      ?| array['metadata', 'amountCents', 'amount_cents']
  )
  and not (
    public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')
      ? 'aliases'
  ),
  'Customer360 excludes raw lead, event, record, and alias payloads'
);
select is(
  public.eva_customer_360_current_moment('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')->>'mode',
  'SHADOW_READ_ONLY',
  'Current Moment permits a customer in the active supervised team scope'
);
select throws_ok(
  $$select public.eva_customer_360_current_moment('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000133')$$,
  '42501', 'Customer360 Current Moment access denied',
  'Current Moment denies a customer from another team'
);
select throws_ok(
  $$select public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000199')$$,
  '42501', 'Customer360 access denied',
  'Customer360 does not disclose whether a customer identifier exists outside the caller scope'
);
select throws_ok(
  $$select public.eva_customer_360_current_moment('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000199')$$,
  '42501', 'Customer360 Current Moment access denied',
  'Current Moment does not disclose whether a customer identifier exists outside the caller scope'
);
select ok(
  position(
    'fixture private note 131' in
      public.eva_customer_360_current_moment('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')::text
  ) = 0,
  'Current Moment DTO excludes raw CRM note content'
);
select is(
  (public.eva_next_best_action_proposals('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131', 50)->>'externalEffects')::boolean,
  false,
  'Next Best Action permits an active supervised customer while remaining read-only'
);
select throws_ok(
  $$select public.eva_next_best_action_proposals('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000133', 50)$$,
  '42501', 'Next Best Action access denied',
  'Next Best Action denies a customer from another team'
);
select ok(
  position(
    'fixture-131@example.test' in
      public.eva_next_best_action_proposals('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131', 50)::text
  ) = 0,
  'Next Best Action never serializes a free-text action title into its proposal DTO'
);
select ok(
  position(
    'fixture private note 131' in
      public.eva_next_best_action_proposals('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131', 50)::text
  ) = 0,
  'Next Best Action DTO excludes raw CRM note content'
);
select ok(
  not exists (
    select 1
    from jsonb_array_elements(
      public.eva_next_best_action_proposals('a1800000-0000-0000-0000-000000000101', null, 50)->'proposals'
    ) proposal
    where proposal->>'customerId' = 'a1800000-0000-0000-0000-000000000133'
  ),
  'unfiltered Next Best Action remains limited to the active supervised teams'
);
select throws_ok(
  $$select public.eva_next_best_action_proposals('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000199', 50)$$,
  '42501', 'Next Best Action access denied',
  'Next Best Action does not disclose whether a customer identifier exists outside the caller scope'
);
select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000006', true);
select ok(
  not exists (
    select 1
    from jsonb_array_elements(
      public.eva_next_best_action_proposals('a1800000-0000-0000-0000-000000000101', null, 50)->'proposals'
    ) proposal
    where proposal->>'proposalId' = 'action-item:a1800000-0000-0000-0000-000000000145'
  ),
  'C-Level Next Best Action also applies Customer360 scope and excludes non-CRM action items'
);
select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000001', true);
select throws_ok(
  $$select public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000133')$$,
  '42501', 'Customer360 access denied',
  'supervisor cannot read a customer assigned to another team'
);
select throws_ok(
  $$select public.eva_supervisor_customer_list('a1800000-0000-0000-0000-000000000102', 100, null)$$,
  '42501', 'Sem acesso clientes da equipe',
  'supervisor cannot read another tenant without an assigned active team'
);

select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000002', true);
select is(
  public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')->'customer'->>'id',
  'a1800000-0000-0000-0000-000000000131',
  'seller retains access to own customer'
);
select throws_ok(
  $$select public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000132')$$,
  '42501', 'Customer360 access denied',
  'seller cannot read another seller customer through Customer360'
);

select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000002', true);
set local role authenticated;
select ok(
  exists (
    select 1
    from public.commercial_teams team
    where team.id = 'a1800000-0000-0000-0000-000000000111'
  ),
  'an active manager can read the assigned team through the RLS policy'
);
reset role;
update public.crm_empresa_members
set active = false
where empresa_id = 'a1800000-0000-0000-0000-000000000101'
  and user_id = 'a1800000-0000-0000-0000-000000000002';
set local role authenticated;
select ok(
  not exists (
    select 1
    from public.commercial_teams team
    where team.id = 'a1800000-0000-0000-0000-000000000111'
  ),
  'an inactive manager membership no longer bypasses the team RLS policy'
);
reset role;
update public.crm_empresa_members
set active = true
where empresa_id = 'a1800000-0000-0000-0000-000000000101'
  and user_id = 'a1800000-0000-0000-0000-000000000002';

select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000003', true);
set local role authenticated;
select ok(
  exists (
    select 1
    from public.commercial_teams team
    where team.id = 'a1800000-0000-0000-0000-000000000112'
  ),
  'an active franchise assignment can read the assigned team through the RLS policy'
);
reset role;
update public.crm_empresa_members
set active = false
where empresa_id = 'a1800000-0000-0000-0000-000000000101'
  and user_id = 'a1800000-0000-0000-0000-000000000003';
set local role authenticated;
select ok(
  not exists (
    select 1
    from public.commercial_teams team
    where team.id = 'a1800000-0000-0000-0000-000000000112'
  ),
  'an inactive franchise membership no longer bypasses the team RLS policy'
);
reset role;
update public.crm_empresa_members
set active = true
where empresa_id = 'a1800000-0000-0000-0000-000000000101'
  and user_id = 'a1800000-0000-0000-0000-000000000003';

select set_config('request.jwt.claim.sub', 'a1800000-0000-0000-0000-000000000001', true);
update public.commercial_teams
set active = false
where id in ('a1800000-0000-0000-0000-000000000111', 'a1800000-0000-0000-0000-000000000112');
select ok(
  not ('supervision.results.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001'))),
  'deactivating all assigned teams removes supervisor reads on the next capability calculation'
);
select throws_ok(
  $$select public.eva_supervisor_commercial_summary('a1800000-0000-0000-0000-000000000101', date_trunc('month', current_date)::date)$$,
  '42501', 'Sem acesso supervisor',
  'direct supervisor summary URL-equivalent call fails closed after team deactivation'
);
select throws_ok(
  $$select public.eva_supervisor_customer_list('a1800000-0000-0000-0000-000000000101', 100, null)$$,
  '42501', 'Sem acesso clientes da equipe',
  'team deactivation blocks the supervisor customer list'
);
select throws_ok(
  $$select public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')$$,
  '42501', 'Customer360 access denied',
  'team deactivation blocks Customer360 for the former supervised customer'
);
update public.commercial_teams
set active = true
where id in ('a1800000-0000-0000-0000-000000000111', 'a1800000-0000-0000-0000-000000000112');
update public.crm_empresa_members
set active = false
where empresa_id = 'a1800000-0000-0000-0000-000000000101'
  and user_id = 'a1800000-0000-0000-0000-000000000001';
select ok(
  not private.commercial_team_can_view('a1800000-0000-0000-0000-000000000111'),
  'stale supervisor assignment cannot bypass inactive company membership through team RLS helper'
);
select ok(
  not ('supervision.workspace.read' = any(private.eva_effective_capabilities('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000001'))),
  'inactive company membership removes supervisor capability even while team rows stay active'
);
select throws_ok(
  $$select public.eva_supervisor_commercial_summary('a1800000-0000-0000-0000-000000000101', date_trunc('month', current_date)::date)$$,
  '42501', 'Sem acesso supervisor',
  'inactive company membership blocks the supervisor summary'
);
select throws_ok(
  $$select public.eva_supervisor_customer_list('a1800000-0000-0000-0000-000000000101', 100, null)$$,
  '42501', 'Sem acesso clientes da equipe',
  'inactive company membership blocks the supervisor customer list'
);
select throws_ok(
  $$select public.eva_customer_360('a1800000-0000-0000-0000-000000000101', 'a1800000-0000-0000-0000-000000000131')$$,
  '42501', 'Customer360 access denied',
  'inactive company membership blocks Customer360 for the former supervised customer'
);

select * from finish();
rollback;
