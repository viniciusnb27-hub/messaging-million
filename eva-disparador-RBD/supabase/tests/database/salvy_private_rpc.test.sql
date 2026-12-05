-- Salvy Edge RPCs over the private schema (20261020230000). Synthetic data only,
-- rolled back.
begin;

create extension if not exists pgtap with schema extensions;

select plan(30);

-- Permissions: only service_role executes; definer with an empty search_path.
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_inventory_sync_begin(text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_inventory_sync_begin(text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_inventory_sync_begin(text,text)', 'EXECUTE'),
  'inventory sync begin is service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_inventory_sync_finish(uuid,jsonb,text[],integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_inventory_sync_finish(uuid,jsonb,text[],integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_inventory_sync_finish(uuid,jsonb,text[],integer)', 'EXECUTE'),
  'inventory sync finish is service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_webhook_record_sms(text,text,text,boolean,jsonb,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_webhook_record_sms(text,text,text,boolean,jsonb,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_webhook_record_sms(text,text,text,boolean,jsonb,text)', 'EXECUTE'),
  'webhook recording is service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_provision_request_state(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_provision_request_state(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_provision_request_state(uuid)', 'EXECUTE'),
  'provisioning request state is service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_reconnect_candidates(integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_reconnect_candidates(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_reconnect_candidates(integer)', 'EXECUTE'),
  'reconnect candidates are service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_reconnect_lease(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_reconnect_lease(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_reconnect_lease(uuid,uuid)', 'EXECUTE'),
  'reconnect lease is service_role only'
);
select ok(
  has_function_privilege('service_role', 'public.eva_salvy_reconnect_finish(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_salvy_reconnect_finish(uuid,uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_salvy_reconnect_finish(uuid,uuid,text)', 'EXECUTE'),
  'reconnect finish is service_role only'
);
select is(
  (
    select count(*)::integer
    from pg_proc proc
    where proc.pronamespace = 'public'::regnamespace
      and proc.proname in (
        'eva_salvy_inventory_sync_begin', 'eva_salvy_inventory_sync_finish',
        'eva_salvy_webhook_record_sms', 'eva_salvy_provision_request_state',
        'eva_salvy_reconnect_candidates', 'eva_salvy_reconnect_lease', 'eva_salvy_reconnect_finish'
      )
      and proc.prosecdef
      and proc.proconfig @> array['search_path=""']
  ),
  7,
  'every RPC is SECURITY DEFINER with an empty search_path'
);

set local role authenticated;
select throws_ok(
  $$ select public.eva_salvy_inventory_sync_begin(repeat('a', 64), 'operator') $$,
  '42501',
  null,
  'a browser session cannot open an inventory run'
);
select throws_ok(
  $$ select public.eva_salvy_webhook_record_sms('evt', 'sms.received', 'acc', true, '{}'::jsonb, null) $$,
  '42501',
  null,
  'a browser session cannot record a Salvy SMS'
);
reset role;

-- Inventory sync semantics.
set local role service_role;
create temporary table salvy_rpc_fixture (key text primary key, value jsonb) on commit drop;
insert into salvy_rpc_fixture
values ('run1', public.eva_salvy_inventory_sync_begin(repeat('a', 64), 'operator'));

select is(
  (select value->>'duplicateSnapshot' from salvy_rpc_fixture where key = 'run1'),
  'false',
  'a new snapshot opens a running run'
);
select is(
  public.eva_salvy_inventory_sync_begin(repeat('a', 64), 'scheduler')->>'runId',
  (select value->>'runId' from salvy_rpc_fixture where key = 'run1'),
  'the same snapshot returns the existing run (idempotent by source and sha256)'
);

insert into salvy_rpc_fixture
select 'finish1', public.eva_salvy_inventory_sync_finish(
  (select (value->>'runId')::uuid from salvy_rpc_fixture where key = 'run1'),
  '[
    {"providerResourceId":"salvy-rpc-acc-1","e164":"+5511900000001","providerStatus":"active","lifecycleStatus":"active","name":"Um","costCenter":null,"employeeId":null,"customFields":{}},
    {"providerResourceId":"salvy-rpc-acc-1","e164":"+5511900000001","providerStatus":"active","lifecycleStatus":"active","name":"Um","costCenter":null,"employeeId":null,"customFields":{}},
    {"providerResourceId":"salvy-rpc-acc-2","e164":"+5511900000002","providerStatus":"pending","lifecycleStatus":"activation_pending","name":"Dois","costCenter":"MobiMedical","employeeId":"e-2","customFields":{"unit":"online"}}
  ]'::jsonb,
  array['salvy-rpc-acc-1'],
  0
);
select is(
  (select value - 'runId' from salvy_rpc_fixture where key = 'finish1'),
  '{"status":"partial","received":3,"created":2,"updated":1,"conflicts":1,"notSeen":0}'::jsonb,
  'a snapshot with duplicates is partial, counts like the Edge loop did and marks nothing not seen'
);
select throws_ok(
  format(
    $$ select public.eva_salvy_inventory_sync_finish(%L::uuid, '[]'::jsonb, '{}'::text[], 0) $$,
    (select value->>'runId' from salvy_rpc_fixture where key = 'run1')
  ),
  'P0002',
  'salvy_inventory_run_not_running',
  'a closed run cannot be finished twice'
);
reset role;

select is(
  (
    select row(lifecycle_status, quarantine_reason)::text
    from private.eva_salvy_inventory_items
    where provider_account_ref = 'salvy-primary' and provider_resource_id = 'salvy-rpc-acc-1'
  ),
  '(quarantined,duplicate_provider_resource_id)',
  'a duplicated provider id is quarantined'
);
select is(
  (
    select row(unchanged_count, safe_error_code, status)::text
    from private.eva_salvy_inventory_sync_runs
    where id = (select (value->>'runId')::uuid from salvy_rpc_fixture where key = 'run1')
  ),
  '(0,duplicate_provider_resource_id,partial)',
  'the run keeps unchanged count and safe error code'
);

set local role service_role;
insert into salvy_rpc_fixture
values ('run2', public.eva_salvy_inventory_sync_begin(repeat('b', 64), 'scheduler'));
insert into salvy_rpc_fixture
select 'finish2', public.eva_salvy_inventory_sync_finish(
  (select (value->>'runId')::uuid from salvy_rpc_fixture where key = 'run2'),
  '[{"providerResourceId":"salvy-rpc-acc-2","e164":"+5511900000002","providerStatus":"active","lifecycleStatus":"active","name":"Dois","costCenter":"MobiMedical","employeeId":"e-2","customFields":{"unit":"online"}}]'::jsonb,
  '{}'::text[],
  0
);
select is(
  (select value - 'runId' from salvy_rpc_fixture where key = 'finish2'),
  '{"status":"completed","received":1,"created":0,"updated":1,"conflicts":0,"notSeen":1}'::jsonb,
  'a complete snapshot counts the status change and marks the missing number not seen'
);
select is(
  public.eva_salvy_inventory_sync_begin(repeat('b', 64), 'scheduler') - 'runId',
  '{"duplicateSnapshot":true,"status":"completed","received":1,"created":0,"updated":1,"conflicts":0,"notSeen":1}'::jsonb,
  'a repeated snapshot returns the stored counters'
);
reset role;

select is(
  (
    select row(lifecycle_status, missing_full_sync_count)::text
    from private.eva_salvy_inventory_items
    where provider_resource_id = 'salvy-rpc-acc-1'
  ),
  '(not_seen,1)',
  'the number missing from a complete snapshot is not_seen'
);

-- Webhook semantics.
set local role service_role;
select is(
  public.eva_salvy_webhook_record_sms('salvy-rpc-evt-1', 'sms.received', 'salvy-rpc-unknown', true, '{"event":"sms.received"}'::jsonb, repeat('c', 64)),
  '{"outcome":"unknown_inventory_item"}'::jsonb,
  'an SMS for an unknown number is ignored'
);
select is(
  public.eva_salvy_webhook_record_sms('salvy-rpc-evt-1', 'sms.received', 'salvy-rpc-unknown', true, '{}'::jsonb, repeat('c', 64)),
  '{"outcome":"duplicate"}'::jsonb,
  'the same provider event id is a duplicate'
);
select is(
  public.eva_salvy_webhook_record_sms('salvy-rpc-evt-2', 'sms.received', 'salvy-rpc-acc-2', true, '{}'::jsonb, repeat('d', 64)),
  '{"outcome":"activation_session_not_found_or_expired"}'::jsonb,
  'an SMS without an open activation is ignored'
);
reset role;

select is(
  (
    select row(status, safe_error_code, processed_at is not null)::text
    from private.eva_salvy_webhook_inbox
    where provider_event_id = 'salvy-rpc-evt-2'
  ),
  '(ignored,activation_session_not_found_or_expired,t)',
  'the inbox records why the SMS was ignored'
);

insert into auth.users (id, email)
values ('5a170000-0000-4000-8000-000000000001', 'salvy-rpc@example.invalid');
insert into public.crm_empresas (id, name, slug)
values ('5a170000-0000-4000-8000-000000000002', 'Salvy RPC fixture', 'salvy-rpc-fixture');
insert into public.eva_products (id, code, name, status)
values ('5a170000-0000-4000-8000-000000000003', 'SALVY_RPC_FIXTURE', 'Salvy RPC fixture', 'active');
insert into public.devices (id, user_id, name, instance_name, provider, status)
values (
  '5a170000-0000-4000-8000-000000000004', '5a170000-0000-4000-8000-000000000001',
  'Salvy RPC device', 'salvyrpcfixture', 'uazapi', 'disconnected'
);
insert into private.eva_salvy_number_allocations (
  id, inventory_item_id, empresa_id, product_id, device_id, allocation_status, idempotency_key, reason
)
select
  '5a170000-0000-4000-8000-000000000005', item.id, '5a170000-0000-4000-8000-000000000002',
  '5a170000-0000-4000-8000-000000000003', '5a170000-0000-4000-8000-000000000004',
  'active', 'salvy-rpc-fixture', 'Synthetic allocation'
from private.eva_salvy_inventory_items item
where item.provider_resource_id = 'salvy-rpc-acc-2';
insert into private.eva_salvy_activation_sessions (
  id, inventory_item_id, allocation_id, empresa_id, product_id, device_id, target_provider, status
)
select
  '5a170000-0000-4000-8000-000000000006', item.id, '5a170000-0000-4000-8000-000000000005',
  '5a170000-0000-4000-8000-000000000002', '5a170000-0000-4000-8000-000000000003',
  '5a170000-0000-4000-8000-000000000004', 'uazapi', 'sms_requested'
from private.eva_salvy_inventory_items item
where item.provider_resource_id = 'salvy-rpc-acc-2';

set local role service_role;
select is(
  public.eva_salvy_webhook_record_sms('salvy-rpc-evt-3', 'sms.received', 'salvy-rpc-acc-2', false, '{}'::jsonb, repeat('e', 64)),
  '{"outcome":"sms_received"}'::jsonb,
  'an SMS for an open activation moves it to sms_received'
);
reset role;

select is(
  (
    select row(session.status, session.sms_provider_event_id, session.last_error_code, inbox.status)::text
    from private.eva_salvy_activation_sessions session
    join private.eva_salvy_webhook_inbox inbox on inbox.provider_event_id = session.sms_provider_event_id
    where session.id = '5a170000-0000-4000-8000-000000000006'
  ),
  '(sms_received,salvy-rpc-evt-3,sms_without_whatsapp_code,processed)',
  'the activation and the inbox row are updated together'
);

-- Provisioning and reconnect semantics.
set local role service_role;
select is(
  public.eva_salvy_provision_request_state('5a170000-0000-4000-8000-0000000000ff'),
  null::jsonb,
  'an unknown provisioning request reads as null'
);
select is(
  (
    select row(candidate.inventory_e164, candidate.inventory_lifecycle_status, candidate.salvy_tenant_enabled)::text
    from public.eva_salvy_reconnect_candidates(50) candidate
    where candidate.id = '5a170000-0000-4000-8000-000000000005'
  ),
  '(+5511900000002,active,f)',
  'an active allocation is a candidate with its inventory and a closed tenant control'
);
select is(
  array[
    public.eva_salvy_reconnect_lease('5a170000-0000-4000-8000-000000000005', '5a170000-0000-4000-8000-000000000004'),
    public.eva_salvy_reconnect_lease('5a170000-0000-4000-8000-000000000005', '5a170000-0000-4000-8000-000000000004')
  ],
  array[true, false],
  'only one running reconnect lease per device'
);
select is(
  public.eva_salvy_reconnect_finish('5a170000-0000-4000-8000-000000000005', '5a170000-0000-4000-8000-000000000004', 'requires_operator'),
  1,
  'finishing closes the running attempt'
);
select throws_ok(
  $$ select public.eva_salvy_reconnect_finish(gen_random_uuid(), gen_random_uuid(), 'running') $$,
  '22023',
  'salvy_reconnect_result_invalid',
  'only succeeded or requires_operator close an attempt'
);
reset role;

select * from finish();

rollback;
