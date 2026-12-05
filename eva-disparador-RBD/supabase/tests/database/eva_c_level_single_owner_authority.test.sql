begin;

create extension if not exists pgtap with schema extensions;
select plan(22);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('c2600000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'owner-c-level@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c2600000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'second-c-level@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c2600000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'admin-operator@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('c2600000-0000-0000-0000-000000000001', 'Owner C-Level', 'owner-c-level@example.test', true),
  ('c2600000-0000-0000-0000-000000000002', 'Second C-Level', 'second-c-level@example.test', true),
  ('c2600000-0000-0000-0000-000000000003', 'Operational Admin', 'admin-operator@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('c2600000-0000-0000-0000-000000000010', 'Owner authority fixture', 'owner-authority-fixture', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('c2600000-0000-0000-0000-000000000010', 'c2600000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('c2600000-0000-0000-0000-000000000010', 'c2600000-0000-0000-0000-000000000002', 'admin', '{}'::jsonb, true),
  ('c2600000-0000-0000-0000-000000000010', 'c2600000-0000-0000-0000-000000000003', 'admin', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('c2600000-0000-0000-0000-000000000001', 'c_level'),
  ('c2600000-0000-0000-0000-000000000002', 'c_level'),
  ('c2600000-0000-0000-0000-000000000003', 'admin')
on conflict do nothing;

insert into private.eva_org_units (id, empresa_id, unit_type, code, name, active)
values (
  'c2600000-0000-0000-0000-000000000020',
  'c2600000-0000-0000-0000-000000000010',
  'company',
  'owner-authority-fixture',
  'Owner authority fixture',
  true
)
on conflict (id) do update set active = true;

insert into private.eva_org_positions (
  empresa_id, unit_id, user_id, position_key, title, capability_template_key, is_primary, active
) values (
  'c2600000-0000-0000-0000-000000000010',
  'c2600000-0000-0000-0000-000000000020',
  'c2600000-0000-0000-0000-000000000002',
  'ceo',
  'Legacy CEO template fixture',
  'ceo_full',
  true,
  true
);

insert into private.eva_user_capability_overrides (
  empresa_id, user_id, capability, effect, reason
) values (
  'c2600000-0000-0000-0000-000000000010',
  'c2600000-0000-0000-0000-000000000002',
  '*',
  'grant',
  'Legacy wildcard override fixture'
)
on conflict (empresa_id, user_id, capability) do update
  set effect = excluded.effect,
      reason = excluded.reason;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c2600000-0000-0000-0000-000000000001', true, 'c2600000-0000-0000-0000-000000000001', 'pgTAP owner fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id,
      active = true,
      appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason,
      revoked_at = null,
      revoked_by = null,
      revocation_reason = null;

select set_config('request.jwt.claims', '{"sub":"c2600000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  public.eva_my_runtime_context('c2600000-0000-0000-0000-000000000010')->>'ownerCLevel',
  'true',
  'appointed owner receives the server-derived C-Level decision'
);
select ok(
  (public.eva_my_runtime_context('c2600000-0000-0000-0000-000000000010')->'capabilities') ? '*',
  'appointed owner alone receives the wildcard capability'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c2600000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  public.eva_my_runtime_context('c2600000-0000-0000-0000-000000000010')->>'ownerCLevel',
  'false',
  'second C-Level role is not promoted to owner authority'
);
select ok(
  not ((public.eva_my_runtime_context('c2600000-0000-0000-0000-000000000010')->'capabilities') ? '*'),
  'second C-Level cannot obtain a wildcard from ceo_full or a direct legacy override'
);
reset role;

select throws_ok(
  $$update private.eva_c_level_owner set active = false where singleton$$,
  '23514',
  'C-Level owner must be replaced atomically, never revoked in place',
  'owner authority cannot be left inactive'
);
select throws_ok(
  $$delete from public.user_roles where user_id = 'c2600000-0000-0000-0000-000000000001' and role::text = 'c_level'$$,
  '23514',
  'Replace the audited C-Level owner before removing its c_level role',
  'the audited owner cannot lose c_level without an atomic replacement'
);

select set_config('request.jwt.claims', '{"sub":"c2600000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(
  public.eva_my_runtime_context('c2600000-0000-0000-0000-000000000010')->>'ownerCLevel',
  'false',
  'operational admin is not promoted to owner authority'
);
select ok(
  not ((public.eva_my_runtime_context('c2600000-0000-0000-0000-000000000010')->'capabilities') ? '*'),
  'operational admin cannot obtain the wildcard capability'
);
reset role;

select has_table('private', 'eva_c_level_owner', 'single owner authority table exists');
select col_is_pk('private', 'eva_c_level_owner', 'singleton', 'owner table has one physical row');
select has_table('private', 'eva_c_level_owner_audit', 'owner audit ledger exists');
select has_function(
  'private',
  'eva_is_c_level_owner',
  array['uuid'],
  'owner helper exists'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_c_level_owner', 'select,insert,update,delete'),
  'browser has no direct owner table access'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_c_level_owner_audit', 'select,insert,update,delete'),
  'browser has no direct owner audit access'
);
select ok(
  not has_function_privilege('authenticated', 'private.eva_is_c_level_owner(uuid)', 'execute'),
  'browser cannot call the owner helper directly'
);
select ok(
  position('private.eva_is_c_level_owner(p_user_id)' in pg_get_functiondef('private.eva_command_actor_is_clevel(uuid)'::regprocedure)) > 0,
  'legacy C-Level command helper resolves only the audited owner'
);
select ok(
  position($$capability <> '*'$$ in pg_get_functiondef('private.eva_effective_capabilities(uuid,uuid)'::regprocedure)) > 0,
  'legacy template and override wildcards are filtered centrally'
);
select ok(
  position($$select '*' where private.eva_is_c_level_owner(p_user_id)$$ in pg_get_functiondef('private.eva_effective_capabilities(uuid,uuid)'::regprocedure)) > 0,
  'only the audited owner can receive a wildcard capability'
);
select ok(
  position($$'ownerCLevel',v_owner_c_level$$ in pg_get_functiondef('public.eva_my_runtime_context(uuid)'::regprocedure)) > 0,
  'runtime context exposes the server-derived owner decision'
);
select ok(
  position('private.eva_is_c_level_owner(auth.uid())' in pg_get_functiondef('private.eva_eden_can_read(uuid)'::regprocedure)) > 0,
  'Eden access requires the same owner authority'
);
select ok(
  not exists (
    select 1
    from private.eva_c_level_owner owner
    join public.user_roles role_assignment on role_assignment.user_id = owner.user_id
    where owner.active and role_assignment.role::text <> 'c_level'
  ),
  'an active owner must retain the C-Level role'
);
select ok(
  position('related_owner_user_id' in pg_get_functiondef('private.eva_c_level_owner_audit_event()'::regprocedure)) > 0,
  'owner replacement audit links the outgoing and incoming owners'
);

select * from finish();
rollback;
