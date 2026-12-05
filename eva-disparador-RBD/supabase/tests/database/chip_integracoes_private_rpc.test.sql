-- Private-schema read RPCs of chip-pipeline and the integration panels
-- (20261020230100). Synthetic data only, rolled back.
begin;

create extension if not exists pgtap with schema extensions;

select plan(10);

select ok(
  has_function_privilege('service_role', 'public.eva_chip_pipeline_inventory_phone(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_chip_pipeline_inventory_phone(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_chip_pipeline_inventory_phone(uuid)', 'EXECUTE'),
  'chip pipeline phone lookup is service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_integration_private_webhook_receipts(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_integration_private_webhook_receipts(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_integration_private_webhook_receipts(uuid)', 'EXECUTE'),
  'webhook receipts are service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_public_data_runtime_rows(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_public_data_runtime_rows(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_public_data_runtime_rows(uuid)', 'EXECUTE'),
  'public data runtime rows are service_role only'
);
select is(
  (
    select count(*)::integer
    from pg_proc proc
    where proc.pronamespace = 'public'::regnamespace
      and proc.proname in (
        'eva_chip_pipeline_inventory_phone',
        'eva_integration_private_webhook_receipts', 'eva_public_data_runtime_rows'
      )
      and proc.prosecdef
      and proc.proconfig @> array['search_path=""']
  ),
  3,
  'every RPC is SECURITY DEFINER with an empty search_path'
);

set local role authenticated;
select throws_ok(
  $$ select public.eva_integration_private_webhook_receipts(gen_random_uuid()) $$,
  '42501',
  null,
  'a browser session cannot read the webhook receipts'
);
reset role;

insert into private.eva_salvy_inventory_items (id, provider_resource_id, e164, provider_status, lifecycle_status)
values ('c41a0000-0000-4000-8000-000000000021', 'chip-rpc-acc', '+5511900000021', 'active', 'active');
insert into private.eva_salvy_webhook_inbox (provider_event_id, event_type, received_at) values
  ('chip-rpc-evt-old', 'sms.received', '2026-10-18T10:00:00Z'),
  ('chip-rpc-evt-new', 'sms.received', '2026-10-19T10:00:00Z');

set local role service_role;
select is(
  public.eva_chip_pipeline_inventory_phone('c41a0000-0000-4000-8000-000000000021'),
  '+5511900000021',
  'the pipeline reads the Salvy number of its inventory item'
);
select is(
  public.eva_chip_pipeline_inventory_phone(gen_random_uuid()),
  null::text,
  'an unknown inventory item has no phone hint'
);
select is(
  public.eva_integration_private_webhook_receipts('c41a0000-0000-4000-8000-000000000002')->'salvy',
  jsonb_build_object('at', '2026-10-19T10:00:00Z'::timestamptz, 'available', true),
  'the newest Salvy webhook receipt time is reported'
);
select is(
  public.eva_integration_private_webhook_receipts('c41a0000-0000-4000-8000-000000000003')->'asaas',
  '{"at": null, "available": true}'::jsonb,
  'a readable source without receipts is available with no time'
);
select is(
  public.eva_public_data_runtime_rows('c41a0000-0000-4000-8000-000000000003'),
  '{"provenance": [], "cache": []}'::jsonb,
  'an operation without public data has empty receipts and cache'
);
reset role;

select * from finish();

rollback;
