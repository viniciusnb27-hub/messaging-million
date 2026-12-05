begin;

create extension if not exists pgtap with schema extensions;

select plan(24);

select has_function(
  'public',
  'claim_blast_contacts',
  array['uuid', 'integer', 'uuid'],
  'claim_blast_contacts is installed'
);
select has_function(
  'public',
  'save_agent_device_pool',
  array['uuid', 'jsonb'],
  'save_agent_device_pool is installed'
);
select has_function(
  'public',
  'resolve_inbound_route',
  array['uuid', 'text'],
  'resolve_inbound_route is installed'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '10000000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'queue-owner@example.test',
  'not-used-in-tests',
  now(),
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  now(),
  now()
) on conflict (id) do nothing;

-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles (id, name, active)
values ('10000000-0000-0000-0000-000000000001', 'Queue owner', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role)
select id, '10000000-0000-0000-0000-000000000001', 'admin'
from public.crm_empresas
where slug = 'yatta-comercial'
on conflict (empresa_id, user_id) do nothing;

-- External effects are fail-closed by default. This fixture explicitly allows only
-- the test tenant inside the transaction; rollback restores the disabled state.
update private.eva_external_effect_controls
set mode='allowlist', global_allowed=false, updated_reason='pgTAP fixture'
where effect='whatsapp';

insert into private.eva_external_effect_empresa_allowlist(effect,empresa_id,reason)
select 'whatsapp',id,'pgTAP fixture'
from public.crm_empresas
where slug='yatta-comercial' and active
on conflict(effect,empresa_id) do update set reason=excluded.reason;

insert into public.devices (id, user_id, name, instance_name, status)
values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'Device antigo', 'old-device', 'connected'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', 'Device novo', 'new-device', 'connected');

-- Production binds agents only to devices assigned to the agent's company
-- (trigger assert_agent_device_tenant_integrity).
insert into public.device_empresa_assignments (device_id, empresa_id)
select device_id, empresa.id
from public.crm_empresas empresa
cross join (values
  ('20000000-0000-0000-0000-000000000001'::uuid),
  ('20000000-0000-0000-0000-000000000002'::uuid)
) as device(device_id)
where empresa.slug = 'yatta-comercial';

insert into public.agents (id, user_id, name, status)
values (
  '30000000-0000-0000-0000-000000000001',
  '10000000-0000-0000-0000-000000000001',
  'Agente de teste',
  'active'
);

insert into public.agent_devices (agent_id, device_id, lifecycle)
values ('30000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'active');

insert into public.conversations (id, agent_id, device_id, contact_number, status)
values (
  '40000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000001',
  '20000000-0000-0000-0000-000000000001',
  '5541999999999',
  'active'
);

select lives_ok(
  $$select public.save_agent_device_pool(
    '30000000-0000-0000-0000-000000000001',
    '[{"device_id":"20000000-0000-0000-0000-000000000002","weight":1,"daily_limit":200}]'::jsonb
  )$$,
  'device pool changes atomically'
);

select is(
  (select lifecycle from public.agent_devices where agent_id = '30000000-0000-0000-0000-000000000001' and device_id = '20000000-0000-0000-0000-000000000001'),
  'draining',
  'old device remains draining while it owns an open conversation'
);
select is(
  (select lifecycle from public.agent_devices where agent_id = '30000000-0000-0000-0000-000000000001' and device_id = '20000000-0000-0000-0000-000000000002'),
  'active',
  'new device is active'
);

insert into public.blast_campaigns (
  id, agent_id, user_id, name, status, total_contacts, interval_seconds, approval_status,
  send_window_start, send_window_end, send_weekdays, send_timezone, empresa_id
)
select
  '50000000-0000-0000-0000-000000000001',
  '30000000-0000-0000-0000-000000000001',
  '10000000-0000-0000-0000-000000000001',
  'Campanha de teste',
  'pending',
  2,
  5,
  'approved',
  time '00:00:00',
  time '23:59:59.999999',
  array[1,2,3,4,5,6,7]::smallint[],
  'UTC',
  id
from public.crm_empresas
where slug = 'yatta-comercial';

insert into public.blast_contacts (id, campaign_id, phone, status, next_attempt_at)
values
  ('60000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000001', '5541888888888', 'pending', now() - interval '1 minute'),
  ('60000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000001', '5541777777777', 'pending', now() + interval '1 hour');

insert into private.eva_whatsapp_destination_allowlist (
  empresa_id,
  campaign_id,
  destination_hash,
  expires_at,
  reason
)
select
  campaign.empresa_id,
  campaign.id,
  private.eva_whatsapp_destination_hash(contact.phone),
  now() + interval '1 hour',
  'pgTAP destination fixture'
from public.blast_campaigns campaign
join public.blast_contacts contact on contact.campaign_id = campaign.id
where campaign.id = '50000000-0000-0000-0000-000000000001';

update public.blast_campaigns
set status = 'running'
where id = '50000000-0000-0000-0000-000000000001';

create temporary table first_claim as
select * from public.claim_blast_contacts(
  '50000000-0000-0000-0000-000000000001',
  10,
  '70000000-0000-0000-0000-000000000001'
);

select is((select count(*)::integer from first_claim), 1, 'only one due contact is claimed');
select is(
  (select status::text from public.blast_contacts where id = '60000000-0000-0000-0000-000000000001'),
  'processing',
  'claimed contact moves to processing'
);
select is(
  (select attempt_count from public.blast_contacts where id = '60000000-0000-0000-0000-000000000001'),
  1,
  'claim increments attempt count exactly once'
);
select is(
  (
    select count(*)::integer
    from public.claim_blast_contacts(
      '50000000-0000-0000-0000-000000000001',
      10,
      '70000000-0000-0000-0000-000000000002'
    )
  ),
  0,
  'an active lease cannot be claimed twice'
);

update public.blast_contacts
set claimed_at = now() - interval '11 minutes'
where id = '60000000-0000-0000-0000-000000000001';

select is(
  (
    select count(*)::integer
    from public.claim_blast_contacts(
      '50000000-0000-0000-0000-000000000001',
      10,
      '70000000-0000-0000-0000-000000000002'
    )
  ),
  1,
  'an expired lease is reclaimable'
);
select is(
  (select attempt_count from public.blast_contacts where id = '60000000-0000-0000-0000-000000000001'),
  2,
  'reclaim records a second attempt'
);

update public.blast_contacts
set status = 'delivery_unknown'
where id = '60000000-0000-0000-0000-000000000002';

select throws_ok(
  $$select public.start_blast_campaign('50000000-0000-0000-0000-000000000001')$$,
  'Resolve unknown deliveries before restarting the campaign',
  'campaign cannot restart while an unknown delivery exists'
);

update public.blast_contacts
set status = 'pending'
where id = '60000000-0000-0000-0000-000000000002';

do $$
begin
  perform public.control_blast_campaign(
    '50000000-0000-0000-0000-000000000001',
    'cancel'
  );
end;
$$;
select is(
  (select status::text from public.blast_contacts where id = '60000000-0000-0000-0000-000000000001'),
  'processing',
  'cancel leaves an in-flight claim untouched'
);
select is(
  (select status::text from public.blast_campaigns where id = '50000000-0000-0000-0000-000000000001'),
  'paused',
  'campaign waits for in-flight work before completing cancellation'
);
update public.blast_contacts
set status = 'delivery_unknown', claimed_at = null, claim_token = null
where id = '60000000-0000-0000-0000-000000000001';
select throws_ok(
  $$select public.resolve_blast_contact('60000000-0000-0000-0000-000000000001', 'retry')$$,
  '22023',
  'Unknown delivery requires provider reconciliation; only cancellation is allowed',
  'a cancelled in-flight delivery cannot be retried automatically'
);
select is(
  (select status::text from public.blast_contacts where id = '60000000-0000-0000-0000-000000000001'),
  'delivery_unknown',
  'denied retry preserves the ambiguous delivery state'
);
select is(
  (select status::text from public.blast_contacts where id = '60000000-0000-0000-0000-000000000002'),
  'cancelled',
  'cancel prevents every pending contact from starting'
);

select is(
  public.enqueue_inbound_routing_conflict(
    '20000000-0000-0000-0000-000000000001',
    'provider-message-1',
    'old-device',
    '5541999999999',
    'Contato de teste',
    'Mensagem de teste',
    null,
    null::public.media_type
  ),
  public.enqueue_inbound_routing_conflict(
    '20000000-0000-0000-0000-000000000001',
    'provider-message-1',
    'old-device',
    '5541999999999',
    'Contato de teste',
    'Mensagem de teste',
    null,
    null::public.media_type
  ),
  'routing conflicts are persisted idempotently'
);

set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);
select is(
  (select count(*)::integer from public.blast_campaigns where id = '50000000-0000-0000-0000-000000000001'),
  0,
  'RLS hides another tenant campaign'
);
select is(
  (select count(*)::integer from public.agent_message_jobs),
  0,
  'RLS does not expose agent jobs across tenants'
);
select throws_ok(
  $$select public.start_blast_campaign('50000000-0000-0000-0000-000000000001')$$,
  'Campaign not found',
  'SECURITY DEFINER campaign start enforces tenant ownership'
);
select throws_ok(
  $$select public.control_blast_campaign('50000000-0000-0000-0000-000000000001', 'pause')$$,
  'Campaign not found',
  'SECURITY DEFINER campaign control enforces tenant ownership'
);
select throws_ok(
  $$select public.resolve_blast_contact('60000000-0000-0000-0000-000000000001', 'cancel')$$,
  'Contact not found',
  'SECURITY DEFINER delivery resolution enforces tenant ownership'
);

reset role;
select * from finish();
rollback;
