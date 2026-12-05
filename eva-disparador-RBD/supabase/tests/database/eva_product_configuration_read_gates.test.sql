begin;

create extension if not exists pgtap with schema extensions;

select plan(15);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'a1600000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'product-config-reader@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
), (
  'a1600000-0000-0000-0000-000000000002',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'product-config-member@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values (
  'a1600000-0000-0000-0000-000000000001',
  'Product Config Reader', 'product-config-reader@example.test', true
), (
  'a1600000-0000-0000-0000-000000000002',
  'Product Config Member', 'product-config-member@example.test', true
) on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('a2600000-0000-0000-0000-000000000001', 'Product Config A', 'product-config-a', true),
  ('a2600000-0000-0000-0000-000000000002', 'Product Config B', 'product-config-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values (
  'a2600000-0000-0000-0000-000000000001',
  'a1600000-0000-0000-0000-000000000001',
  'admin', '{}'::jsonb, true
), (
  'a2600000-0000-0000-0000-000000000001',
  'a1600000-0000-0000-0000-000000000002',
  'operator', '{}'::jsonb, true
) on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role)
values ('a1600000-0000-0000-0000-000000000001', 'admin')
on conflict do nothing;

insert into private.eva_user_capability_overrides (
  empresa_id, user_id, capability, effect, scope, reason
) values
  ('a2600000-0000-0000-0000-000000000001', 'a1600000-0000-0000-0000-000000000001', 'integrations.read', 'grant', '{}'::jsonb, 'pgTAP'),
  ('a2600000-0000-0000-0000-000000000001', 'a1600000-0000-0000-0000-000000000001', 'orchestration.read', 'grant', '{}'::jsonb, 'pgTAP'),
  ('a2600000-0000-0000-0000-000000000001', 'a1600000-0000-0000-0000-000000000002', 'integrations.read', 'grant', '{}'::jsonb, 'pgTAP')
on conflict (empresa_id, user_id, capability) do update set effect = 'grant';

select has_table('private', 'eva_product_configuration_read_audit', 'private read audit exists');
select has_function(
  'public', 'eva_product_configuration_authorize_read', array['uuid', 'text'],
  'authoritative product configuration read gate exists'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.integrations_center'),
  false, 'integrations center defaults off'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.orchestration_center'),
  false, 'orchestra center defaults off'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_product_configuration_authorize_read(uuid,text)', 'EXECUTE'),
  'authenticated receives only the guarded read entrypoint'
);
select ok(
  not has_function_privilege('anon', 'public.eva_product_configuration_authorize_read(uuid,text)', 'EXECUTE'),
  'anon cannot call the read gate'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_product_configuration_read_audit', 'SELECT'),
  'browser cannot read private audit rows'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"a1600000-0000-0000-0000-000000000001","role":"authenticated"}', true
);
set local role authenticated;
select throws_ok(
  $$select public.eva_product_configuration_authorize_read('a2600000-0000-0000-0000-000000000001', 'integrations')$$,
  '42501', 'eva_product_configuration_disabled', '[HIGH_RISK:product_not_tenant_partner_no_tenant_grant] direct read fails while flag is off'
);
reset role;

insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled, config, updated_by)
values
  (
    'a2600000-0000-0000-0000-000000000001', 'eva.integrations_center', true, '{}'::jsonb,
    'a1600000-0000-0000-0000-000000000001'
  ),
  (
    'a2600000-0000-0000-0000-000000000001', 'eva.orchestration_center', true, '{}'::jsonb,
    'a1600000-0000-0000-0000-000000000001'
  )
on conflict (empresa_id, flag_key) do update set enabled = true;

set local role authenticated;
select is(
  public.eva_product_configuration_authorize_read('a2600000-0000-0000-0000-000000000001', 'integrations'),
  true, 'authorized tenant read succeeds only after explicit flag enablement'
);

select is(
  public.eva_product_configuration_authorize_read('a2600000-0000-0000-0000-000000000001', 'orchestra'),
  true, 'orchestra requires and accepts its own capability and flag'
);
reset role;

select is(
  (select count(*)::integer from private.eva_product_configuration_read_audit
    where empresa_id = 'a2600000-0000-0000-0000-000000000001' and surface = 'integrations'),
  1, 'authorized read is audited exactly once'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"a1600000-0000-0000-0000-000000000002","role":"authenticated"}', true
);
set local role authenticated;
select throws_ok(
  $$select public.eva_product_configuration_authorize_read('a2600000-0000-0000-0000-000000000001', 'integrations')$$,
  '42501', 'eva_product_configuration_access_denied',
  'member with capability but without executive role remains denied'
);
reset role;

select set_config(
  'request.jwt.claims',
  '{"sub":"a1600000-0000-0000-0000-000000000001","role":"authenticated"}', true
);

set local role authenticated;
select throws_ok(
  $$select public.eva_product_configuration_authorize_read('a2600000-0000-0000-0000-000000000002', 'integrations')$$,
  '42501', 'eva_product_configuration_access_denied', '[HIGH_RISK:product_not_tenant_partner_no_tenant_grant] cross-tenant read fails closed'
);
select throws_ok(
  $$select public.eva_product_configuration_authorize_read('a2600000-0000-0000-0000-000000000001', 'unknown')$$,
  '22023', 'eva_product_configuration_surface_invalid', 'unknown surfaces fail closed'
);
reset role;

select ok(
  (select proconfig @> array['search_path=""']
     from pg_proc procedure
     join pg_namespace namespace on namespace.oid = procedure.pronamespace
    where namespace.nspname = 'public'
      and procedure.proname = 'eva_product_configuration_authorize_read'),
  '[HIGH_RISK:security_definer_revoke_default] security definer gate pins an empty search path'
);

select * from finish();
rollback;
