begin;

create extension if not exists pgtap with schema extensions;

select plan(18);

select has_function(
  'public',
  'save_agent_device_pool',
  array['uuid', 'jsonb'],
  'dual-type device pool command is installed'
);
select has_function(
  'public',
  'resolve_inbound_route',
  array['uuid', 'text'],
  'dual-type inbound resolver is installed'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"92800000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '92800000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'dual-route-owner@example.test', 'not-used-in-tests',
  now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
);
-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles (id, name, active)
values ('92800000-0000-0000-0000-000000000001', 'Dual route owner', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug)
values ('92800000-0000-0000-0000-000000000010', 'Dual Route Test', 'dual-route-test');

insert into public.crm_empresa_members (empresa_id, user_id, role)
values (
  '92800000-0000-0000-0000-000000000010',
  '92800000-0000-0000-0000-000000000001',
  'admin'
);

insert into public.pipelines (id, name, owner_id, position, empresa_id, product_key)
values (
  '92800000-0000-0000-0000-000000000015',
  'Dual Route MobiMedical',
  '92800000-0000-0000-0000-000000000001',
  0,
  '92800000-0000-0000-0000-000000000010',
  'MOBIMEDICAL'
);

insert into public.devices (id, user_id, name, instance_name, provider, status)
values (
  '92800000-0000-0000-0000-000000000020',
  '92800000-0000-0000-0000-000000000001',
  'Dual route device', 'dual-route-device', 'uazapi', 'connected'
);

insert into public.device_empresa_assignments (device_id, empresa_id, assigned_by, product_key)
values (
  '92800000-0000-0000-0000-000000000020',
  '92800000-0000-0000-0000-000000000010',
  '92800000-0000-0000-0000-000000000001',
  'MOBIMEDICAL'
);

-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('92800000-0000-0000-0000-000000000010', '92800000-0000-0000-0000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents (id, user_id, name, type, status, empresa_id, crm_pipeline_id)
values
  ('92800000-0000-0000-0000-000000000031', '92800000-0000-0000-0000-000000000001', 'Dual prospecting', 'prospecting', 'active', '92800000-0000-0000-0000-000000000010', '92800000-0000-0000-0000-000000000015'),
  ('92800000-0000-0000-0000-000000000032', '92800000-0000-0000-0000-000000000001', 'Dual receptive', 'receptive', 'active', '92800000-0000-0000-0000-000000000010', '92800000-0000-0000-0000-000000000015'),
  ('92800000-0000-0000-0000-000000000033', '92800000-0000-0000-0000-000000000001', 'Second prospecting', 'prospecting', 'active', '92800000-0000-0000-0000-000000000010', '92800000-0000-0000-0000-000000000015');

select lives_ok(
  $$select public.save_agent_device_pool(
    '92800000-0000-0000-0000-000000000031',
    '[{"device_id":"92800000-0000-0000-0000-000000000020","weight":1,"daily_limit":200}]'::jsonb
  )$$,
  'active prospecting binding is accepted'
);
select lives_ok(
  $$select public.save_agent_device_pool(
    '92800000-0000-0000-0000-000000000032',
    '[{"device_id":"92800000-0000-0000-0000-000000000020","weight":1,"daily_limit":200}]'::jsonb
  )$$,
  'active receptive binding shares the same device and empresa'
);
select is(
  (
    select count(*)::integer
      from public.agent_devices
     where device_id = '92800000-0000-0000-0000-000000000020'
       and lifecycle = 'active'
  ),
  2,
  'one active binding per agent type is retained'
);
select throws_ok(
  $$select public.save_agent_device_pool(
    '92800000-0000-0000-0000-000000000033',
    '[{"device_id":"92800000-0000-0000-0000-000000000020","weight":1,"daily_limit":200}]'::jsonb
  )$$,
  'Device already belongs to another active agent',
  'a second active prospecting binding remains rejected'
);
select throws_ok(
  $$insert into public.agent_devices(agent_id, device_id, lifecycle)
    values ('92800000-0000-0000-0000-000000000033', '92800000-0000-0000-0000-000000000020', 'active')$$,
  '23505',
  'active_agent_device_type_binding_conflict',
  'direct writes cannot create a second active binding for the same agent type'
);

insert into public.crm_empresas (id, name, slug)
values ('92800000-0000-0000-0000-000000000011', 'Other Dual Route Test', 'other-dual-route-test');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('92800000-0000-0000-0000-000000000011', '92800000-0000-0000-0000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents (id, user_id, name, type, status, empresa_id)
values (
  '92800000-0000-0000-0000-000000000034',
  '92800000-0000-0000-0000-000000000001',
  'Cross empresa receptive', 'receptive', 'active', '92800000-0000-0000-0000-000000000011'
);
select throws_ok(
  $$insert into public.agent_devices(agent_id, device_id, lifecycle)
    values ('92800000-0000-0000-0000-000000000034', '92800000-0000-0000-0000-000000000020', 'active')$$,
  -- Production trigger assert_agent_device_tenant_integrity fires first and
  -- rejects the cross-tenant binding with its own fail-closed error.
  '23514',
  'agent_device_cross_tenant_or_unassigned',
  'direct writes cannot bind a device to an agent from another empresa'
);

select is(
  (
    select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
      from public.resolve_inbound_route('92800000-0000-0000-0000-000000000020', '5511999991000')
  ),
  jsonb_build_object(
    'agent_id', '92800000-0000-0000-0000-000000000032'::uuid,
    'reason', 'spontaneous_receptive_product_fallback',
    'conflict', false
  ),
  'spontaneous inbound selects the active receptive agent, never the prospecting agent'
);

update public.device_empresa_assignments
   set product_key = 'FREEMOBI'
 where device_id = '92800000-0000-0000-0000-000000000020'
   and released_at is null;

select is(
  (
    select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
      from public.resolve_inbound_route('92800000-0000-0000-0000-000000000020', '5511999991000')
  ),
  jsonb_build_object(
    'agent_id', null,
    'reason', 'inactive_conversation_no_product_agent',
    'conflict', false
  ),
  'a receptive binding for a different product cannot receive spontaneous inbound'
);

update public.device_empresa_assignments
   set product_key = 'MOBIMEDICAL'
 where device_id = '92800000-0000-0000-0000-000000000020'
   and released_at is null;

select is(
  (
    select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
      from public.resolve_inbound_route('92800000-0000-0000-0000-000000000020', '551199991000')
  ),
  jsonb_build_object(
    'agent_id', null,
    'reason', 'invalid_inbound_phone',
    'conflict', false
  ),
  'ambiguous 12-digit Brazilian input never gains a ninth digit or a route'
);

update public.agent_devices
   set lifecycle = 'draining'
 where agent_id = '92800000-0000-0000-0000-000000000032'
   and device_id = '92800000-0000-0000-0000-000000000020';

select is(
  (
    select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
      from public.resolve_inbound_route('92800000-0000-0000-0000-000000000020', '5511999991000')
  ),
  jsonb_build_object(
    'agent_id', null,
    'reason', 'inactive_conversation_no_product_agent',
    'conflict', false
  ),
  'a draining receptive binding cannot absorb spontaneous inbound as a product-qualified agent'
);

update public.agent_devices
   set lifecycle = 'active'
 where agent_id = '92800000-0000-0000-0000-000000000032'
   and device_id = '92800000-0000-0000-0000-000000000020';

insert into public.blast_campaigns (
  id, agent_id, user_id, name, status, total_contacts, interval_seconds,
  approval_status, send_window_start, send_window_end, send_weekdays,
  send_timezone, empresa_id
) values (
  '92800000-0000-0000-0000-000000000040',
  '92800000-0000-0000-0000-000000000031',
  '92800000-0000-0000-0000-000000000001',
  'Dual route campaign', 'pending', 1, 5,
  'approved', time '00:00:00', time '23:59:59.999999',
  array[1,2,3,4,5,6,7]::smallint[], 'UTC', '92800000-0000-0000-0000-000000000010'
);
insert into public.blast_contacts (id, campaign_id, phone, status, sent_device_id, sent_at)
values (
  '92800000-0000-0000-0000-000000000041',
  '92800000-0000-0000-0000-000000000040',
  '5511999992000', 'sent', '92800000-0000-0000-0000-000000000020', now()
);
-- A campaign reply also needs a live campaign reply scope
-- (20261024260000_eva_inbound_campaign_reply_eligibility).
insert into private.eva_whatsapp_agent_reply_scopes (
  empresa_id, device_id, agent_id, route_kind, campaign_id, active, expires_at, max_attempts, reason
) values (
  '92800000-0000-0000-0000-000000000010', '92800000-0000-0000-0000-000000000020',
  '92800000-0000-0000-0000-000000000031', 'campaign_reply', '92800000-0000-0000-0000-000000000040',
  true, now() + interval '1 day', 10, 'Synthetic dual route campaign scope'
);

select is(
  (
    select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
      from public.resolve_inbound_route('92800000-0000-0000-0000-000000000020', '5511999992000')
  ),
  jsonb_build_object(
    'agent_id', '92800000-0000-0000-0000-000000000031'::uuid,
    'reason', 'blast',
    'conflict', false
  ),
  'proven campaign contact retains prospecting precedence over the receptive fallback'
);

insert into public.conversations (id, agent_id, device_id, contact_number, status, empresa_id)
values (
  '92800000-0000-0000-0000-000000000050',
  '92800000-0000-0000-0000-000000000031',
  '92800000-0000-0000-0000-000000000020',
  '5511999993000', 'active', '92800000-0000-0000-0000-000000000010'
);

select is(
  (
    select jsonb_build_object('conversation_id', conversation_id, 'agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
      from public.resolve_inbound_route('92800000-0000-0000-0000-000000000020', '5511999993000')
  ),
  jsonb_build_object(
    'conversation_id', '92800000-0000-0000-0000-000000000050'::uuid,
    'agent_id', '92800000-0000-0000-0000-000000000031'::uuid,
    'reason', 'conversation',
    'conflict', false
  ),
  'active conversation retains precedence over every fallback'
);

-- 20261118100000_eva_chips_venda_compartilhados: com a flag ligada para a empresa, vários
-- agentes de prospecção dividem o chip; receptivo continua único (fallback de entrada).
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('92800000-0000-0000-0000-000000000010', 'eva.chips_venda_compartilhados', true);

select lives_ok(
  $$select public.save_agent_device_pool(
    '92800000-0000-0000-0000-000000000033',
    '[{"device_id":"92800000-0000-0000-0000-000000000020","weight":1,"daily_limit":200}]'::jsonb
  )$$,
  'shared sales chips: a second active prospecting binding is accepted with the flag on'
);
select is(
  (
    select count(*)::integer
      from public.agent_devices binding
      join public.agents agent on agent.id = binding.agent_id
     where binding.device_id = '92800000-0000-0000-0000-000000000020'
       and binding.lifecycle = 'active'
       and agent.type = 'prospecting'
  ),
  2,
  'shared sales chips: both prospecting agents are active on the same chip'
);

insert into public.agents (id, user_id, name, type, status, empresa_id, crm_pipeline_id)
values ('92800000-0000-0000-0000-000000000035', '92800000-0000-0000-0000-000000000001', 'Second receptive', 'receptive', 'active', '92800000-0000-0000-0000-000000000010', '92800000-0000-0000-0000-000000000015');
select throws_ok(
  $$insert into public.agent_devices(agent_id, device_id, lifecycle)
    values ('92800000-0000-0000-0000-000000000035', '92800000-0000-0000-0000-000000000020', 'active')$$,
  '23505',
  'active_agent_device_type_binding_conflict',
  'shared sales chips: a second active receptive binding remains rejected with the flag on'
);
select is(
  (
    select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
      from public.resolve_inbound_route('92800000-0000-0000-0000-000000000020', '5511999994000')
  ),
  jsonb_build_object(
    'agent_id', '92800000-0000-0000-0000-000000000032'::uuid,
    'reason', 'spontaneous_receptive_product_fallback',
    'conflict', false
  ),
  'shared sales chips: two prospecting agents never turn spontaneous inbound into a conflict'
);

select * from finish();
rollback;
