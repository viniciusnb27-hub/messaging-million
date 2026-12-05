begin;

create extension if not exists pgtap with schema extensions;
select plan(24);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'c7700000-0000-4000-8000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'sg-cnpj-owner@example.test',
  'not-used',
  now(),
  '{"provider":"email"}',
  '{}'::jsonb,
  now(),
  now()
)
on conflict (id) do nothing;

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'c7700000-0000-4000-8000-000000000002',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'sg-cnpj-non-owner@example.test',
  'not-used',
  now(),
  '{"provider":"email"}',
  '{}'::jsonb,
  now(),
  now()
)
on conflict (id) do nothing;

insert into public.user_roles (user_id, role) values
  ('c7700000-0000-4000-8000-000000000001', 'c_level'),
  ('c7700000-0000-4000-8000-000000000002', 'c_level')
on conflict do nothing;

insert into private.eva_c_level_owner(
  singleton, user_id, active, appointed_by, appointment_reason
) values (
  true,
  'c7700000-0000-4000-8000-000000000001',
  true,
  'c7700000-0000-4000-8000-000000000001',
  'pgTAP CNPJ lookup fixture'
)
on conflict (singleton) do update
  set user_id = excluded.user_id,
      active = true,
      appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason,
      revoked_at = null,
      revoked_by = null,
      revocation_reason = null;

insert into public.crm_empresas (id, name, slug, active)
values (
  'c7700000-0000-4000-8000-000000000010',
  'SG CNPJ lookup fixture',
  'sg-cnpj-lookup-fixture',
  true
)
on conflict (id) do update set active = true;

select set_config(
  'request.jwt.claims',
  '{"sub":"c7700000-0000-4000-8000-000000000001","role":"authenticated"}',
  true
);
set local role authenticated;

select lives_ok(
  $$select public.admin_set_sg_company_lookup_link(
    'eva-flow',
    'c7700000-0000-4000-8000-000000000020',
    'c7700000-0000-4000-8000-000000000010',
    true,
    'Enable the initial lookup path'
  )$$,
  'the audited owner can enable an active EVA empresa mapping'
);
reset role;

set local role service_role;
select is(
  public.sg_resolve_company_lookup_link('eva-flow', 'c7700000-0000-4000-8000-000000000020')->>'empresa_id',
  'c7700000-0000-4000-8000-000000000010',
  'the exact tenant and organization resolve to the active empresa'
);
select is(
  public.sg_resolve_company_lookup_link('other-tenant', 'c7700000-0000-4000-8000-000000000020'),
  null::jsonb,
  'a different tenant cannot resolve the mapping'
);
select is(
  public.sg_resolve_company_lookup_link('eva-flow', 'c7700000-0000-4000-8000-000000000021'),
  null::jsonb,
  'a different organization cannot resolve the mapping'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"c7700000-0000-4000-8000-000000000002","role":"authenticated"}',
  true
);
set local role authenticated;
select throws_ok(
  $$select public.admin_set_sg_company_lookup_link(
    'eva-flow',
    'c7700000-0000-4000-8000-000000000020',
    'c7700000-0000-4000-8000-000000000010',
    false,
    'Non-owner disable attempt'
  )$$,
  '42501',
  'sg_company_lookup_admin_required',
  'a different C-Level user cannot alter the owner-controlled mapping'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"c7700000-0000-4000-8000-000000000001","role":"authenticated"}',
  true
);
set local role authenticated;
select lives_ok(
  $$select public.admin_set_sg_company_lookup_link(
    'eva-flow',
    'c7700000-0000-4000-8000-000000000020',
    'c7700000-0000-4000-8000-000000000010',
    false,
    'Disable the active lookup path'
  )$$,
  'the mapping can be disabled with an audit reason'
);
reset role;

set local role service_role;
select is(
  public.sg_resolve_company_lookup_link('eva-flow', 'c7700000-0000-4000-8000-000000000020'),
  null::jsonb,
  'a disabled link is not resolved'
);
reset role;

set local role authenticated;
select lives_ok(
  $$select public.admin_set_sg_company_lookup_link(
    'eva-flow',
    'c7700000-0000-4000-8000-000000000020',
    'c7700000-0000-4000-8000-000000000010',
    true,
    'Re-enable the active lookup path'
  )$$,
  'an active company link can be re-enabled'
);
reset role;

update public.crm_empresas
set active = false
where id = 'c7700000-0000-4000-8000-000000000010';

set local role service_role;
select is(
  public.sg_resolve_company_lookup_link('eva-flow', 'c7700000-0000-4000-8000-000000000020'),
  null::jsonb,
  'an inactive EVA empresa is denied even while its stored link is enabled'
);
reset role;

set local role authenticated;
select throws_ok(
  $$select public.admin_set_sg_company_lookup_link(
    'eva-flow',
    'c7700000-0000-4000-8000-000000000020',
    'c7700000-0000-4000-8000-000000000010',
    true,
    'Enable an inactive company'
  )$$,
  '23503',
  'sg_company_lookup_eva_empresa_inactive',
  'an inactive EVA empresa cannot be newly enabled'
);
select lives_ok(
  $$select public.admin_set_sg_company_lookup_link(
    'eva-flow',
    'c7700000-0000-4000-8000-000000000020',
    'c7700000-0000-4000-8000-000000000010',
    false,
    'Disable the inactive company mapping'
  )$$,
  'an existing inactive company link can be disabled'
);
reset role;

set local role service_role;
select is(
  public.sg_resolve_company_lookup_link('eva-flow', 'c7700000-0000-4000-8000-000000000020'),
  null::jsonb,
  'the disabled inactive mapping remains unavailable'
);
reset role;

select is(
  (select action
   from private.sg_company_lookup_link_events
   where reason = 'Disable the inactive company mapping'
   order by created_at desc, id desc
   limit 1),
  'DISABLED',
  'disabling records an explicit DISABLED audit event'
);
select is(
  (select actor_user_id
   from private.sg_company_lookup_link_events
   where reason = 'Disable the inactive company mapping'
   order by created_at desc, id desc
   limit 1),
  'c7700000-0000-4000-8000-000000000001'::uuid,
  'the C-Level actor remains attached to the audit event'
);
select is(
  (select reason
   from private.sg_company_lookup_link_events
   where reason = 'Disable the inactive company mapping'
   order by created_at desc, id desc
   limit 1),
  'Disable the inactive company mapping',
  'the operator reason is preserved'
);
select ok(
  coalesce((
    select link.created_by = 'c7700000-0000-4000-8000-000000000001'::uuid
       and link.updated_by = 'c7700000-0000-4000-8000-000000000001'::uuid
       and link.empresa_id = 'c7700000-0000-4000-8000-000000000010'::uuid
       and not link.enabled
    from private.sg_company_lookup_links as link
    where link.tenant_slug = 'eva-flow'
      and link.organization_id = 'c7700000-0000-4000-8000-000000000020'
  ), false)
  and coalesce((
    select event.previous_empresa_id = 'c7700000-0000-4000-8000-000000000010'::uuid
       and event.next_empresa_id = 'c7700000-0000-4000-8000-000000000010'::uuid
       and not event.enabled
    from private.sg_company_lookup_link_events as event
    where event.reason = 'Disable the inactive company mapping'
    order by event.created_at desc, event.id desc
    limit 1
  ), false),
  'the existing mapping and its before/after IDs are preserved while disabling'
);

set local role service_role;
select lives_ok(
  $$select public.sg_record_company_lookup_audit(
    'c7700000-0000-4000-8000-000000000098',
    'eva-flow',
    'c7700000-0000-4000-8000-000000000020',
    'eva-flow/system',
    'hmac:test-fingerprint',
    '0000',
    (select id from private.sg_company_lookup_links
     where tenant_slug = 'eva-flow'
       and organization_id = 'c7700000-0000-4000-8000-000000000020'),
    'c7700000-0000-4000-8000-000000000010',
    'DENIED',
    '{"errorCode":"company_lookup_not_enabled"}'::jsonb
  )$$,
  'service role can record a minimized lookup audit receipt'
);
reset role;

select is(
  (select cnpj_fingerprint
   from private.sg_company_lookup_audit
   where request_id = 'c7700000-0000-4000-8000-000000000098'),
  'hmac:test-fingerprint',
  'lookup audit stores only the request fingerprint'
);
select is(
  (select cnpj_last4
   from private.sg_company_lookup_audit
   where request_id = 'c7700000-0000-4000-8000-000000000098'),
  '0000',
  'lookup audit retains only the last four characters'
);
select ok(
  not exists (
    select 1
    from pg_attribute
    where attrelid = 'private.sg_company_lookup_audit'::regclass
      and attname in ('cnpj', 'raw_cnpj', 'cnpj_value')
      and not attisdropped
  ),
  'lookup audit schema has no raw CNPJ column'
);
select ok(
  has_function_privilege('service_role', 'public.sg_consume_company_lookup_nonce(uuid,timestamptz)', 'execute')
  and has_function_privilege('service_role', 'public.sg_resolve_company_lookup_link(text,uuid)', 'execute')
  and has_function_privilege('service_role', 'public.sg_record_company_lookup_audit(uuid,text,uuid,text,text,text,uuid,uuid,text,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.sg_consume_company_lookup_nonce(uuid,timestamptz)', 'execute')
  and not has_function_privilege('authenticated', 'public.sg_resolve_company_lookup_link(text,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.sg_record_company_lookup_audit(uuid,text,uuid,text,text,text,uuid,uuid,text,jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.sg_resolve_company_lookup_link(text,uuid)', 'execute'),
  'the signed path uses only narrow service-role RPC grants'
);

set local role service_role;
select is(
  public.sg_consume_company_lookup_nonce(
    'c7700000-0000-4000-8000-000000000099',
    '2026-10-01T00:00:00Z'
  ),
  true,
  'the replay guard accepts a nonce once'
);
select is(
  public.sg_consume_company_lookup_nonce(
    'c7700000-0000-4000-8000-000000000099',
    '2026-10-01T00:00:00Z'
  ),
  false,
  'the replay guard rejects a reused nonce'
);
reset role;

select ok(
  not has_schema_privilege('anon', 'private', 'USAGE')
  and not has_schema_privilege('authenticated', 'private', 'USAGE')
  and not has_table_privilege('anon', 'private.sg_company_lookup_links', 'select,insert,update,delete')
  and not has_table_privilege('authenticated', 'private.sg_company_lookup_links', 'select,insert,update,delete')
  and not has_table_privilege('anon', 'private.sg_company_lookup_link_events', 'select,insert,update,delete')
  and not has_table_privilege('authenticated', 'private.sg_company_lookup_link_events', 'select,insert,update,delete')
  and not has_table_privilege('anon', 'private.sg_company_lookup_nonces', 'select,insert,update,delete')
  and not has_table_privilege('authenticated', 'private.sg_company_lookup_nonces', 'select,insert,update,delete')
  and not has_table_privilege('anon', 'private.sg_company_lookup_audit', 'select,insert,update,delete')
  and not has_table_privilege('authenticated', 'private.sg_company_lookup_audit', 'select,insert,update,delete'),
  'private mappings, nonces, events and audit remain inaccessible to browser roles'
);

select * from finish();
rollback;
