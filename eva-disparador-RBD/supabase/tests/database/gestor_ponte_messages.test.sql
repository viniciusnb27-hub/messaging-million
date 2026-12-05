-- GestorFlow -> EVA no mesmo banco: portado do PR 575 (cruzeiro/eva-ponte).
begin;

create extension if not exists pgtap with schema extensions;
select plan(49);

-- Synthetic fixtures only: invented names, example.test addresses and a
-- fictitious phone number.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('c7800000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'sg-msg-owner@example.test', 'not-used', now(),
   '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c7800000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'sg-msg-non-owner@example.test', 'not-used', now(),
   '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.user_roles (user_id, role) values
  ('c7800000-0000-4000-8000-000000000001', 'c_level'),
  ('c7800000-0000-4000-8000-000000000002', 'c_level')
on conflict do nothing;

insert into private.eva_c_level_owner(
  singleton, user_id, active, appointed_by, appointment_reason
) values (
  true, 'c7800000-0000-4000-8000-000000000001', true,
  'c7800000-0000-4000-8000-000000000001', 'pgTAP Super Gestor messages fixture'
)
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true, appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason, revoked_at = null,
      revoked_by = null, revocation_reason = null;

insert into public.crm_empresas (id, name, slug, active) values
  ('c7800000-0000-4000-8000-000000000010', 'SG messages fixture', 'sg-messages-fixture', true),
  ('c7800000-0000-4000-8000-000000000011', 'SG messages other empresa', 'sg-messages-other', true)
on conflict (id) do update set active = true;

insert into public.devices (id, user_id, name, instance_name, provider, status) values
  ('c7800000-0000-4000-8000-000000000030', 'c7800000-0000-4000-8000-000000000001',
   'SG fixture device', 'sg-fixture-device', 'uazapi', 'connected'),
  ('c7800000-0000-4000-8000-000000000031', 'c7800000-0000-4000-8000-000000000001',
   'Other empresa device', 'sg-other-device', 'uazapi', 'connected');

insert into public.device_empresa_assignments (device_id, empresa_id) values
  ('c7800000-0000-4000-8000-000000000030', 'c7800000-0000-4000-8000-000000000010'),
  ('c7800000-0000-4000-8000-000000000031', 'c7800000-0000-4000-8000-000000000011');

update private.eva_external_effect_controls set mode = 'allowlist' where effect in ('whatsapp', 'email');
insert into private.eva_external_effect_empresa_allowlist (effect, empresa_id, reason) values
  ('whatsapp', 'c7800000-0000-4000-8000-000000000010', 'pgTAP fixture'),
  ('email', 'c7800000-0000-4000-8000-000000000010', 'pgTAP fixture')
on conflict do nothing;

-- 1-4: owner-only configuration and sender ownership.
select set_config('request.jwt.claims',
  '{"sub":"c7800000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.admin_set_sg_message_link('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020',
    'c7800000-0000-4000-8000-000000000010', 'Empresa Ficticia',
    'c7800000-0000-4000-8000-000000000030', true, 'avisos@example.test', null, true, true,
    'Non owner attempt')$$,
  '42501', null,
  'a different C-Level user cannot configure a partner sender'
);
reset role;

select set_config('request.jwt.claims',
  '{"sub":"c7800000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.admin_set_sg_message_link('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020',
    'c7800000-0000-4000-8000-000000000010', 'Empresa Ficticia',
    'c7800000-0000-4000-8000-000000000031', true, null, null, false, true,
    'Device of another empresa')$$,
  '23503', null,
  'a WhatsApp device assigned to another empresa cannot be used as sender'
);
select throws_ok(
  $$select public.admin_set_sg_message_link('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020',
    'c7800000-0000-4000-8000-000000000010', 'Empresa Ficticia',
    null, false, null, null, true, true, 'Email enabled without sender')$$,
  '22023', null,
  'e-mail cannot be enabled without a sender address'
);
select lives_ok(
  $$select public.admin_set_sg_message_link('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020',
    'c7800000-0000-4000-8000-000000000010', 'Empresa Ficticia',
    'c7800000-0000-4000-8000-000000000030', true, 'Avisos@Example.test', null, true, true,
    'Initial partner sender setup')$$,
  'the audited owner links the partner to its own device and e-mail sender'
);
reset role;

-- 5-12: sender resolution.
set local role service_role;
select is(
  public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'device_id',
  'c7800000-0000-4000-8000-000000000030',
  'WhatsApp resolves to the partner device'
);
select is(
  public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'configured',
  'true',
  'WhatsApp sender is configured'
);
select is(
  public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'email_from_address',
  'avisos@example.test',
  'e-mail sender is stored lower-case'
);
select is(
  public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP') ? 'api_token',
  false,
  'sender resolution never returns device credentials'
);
select is(
  public.sg_resolve_message_sender('celomar-patrimonio', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP'),
  null::jsonb,
  'a different tenant is not linked'
);
select is(
  public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000099', 'EMAIL'),
  null::jsonb,
  'a different organization is not linked'
);
reset role;

delete from private.eva_external_effect_empresa_allowlist
where effect = 'email' and empresa_id = 'c7800000-0000-4000-8000-000000000010';
set local role service_role;
select is(
  public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'reason',
  'external_effect_disabled',
  'EVA external-effect switch still blocks the empresa e-mail'
);
reset role;
insert into private.eva_external_effect_empresa_allowlist (effect, empresa_id, reason)
values ('email', 'c7800000-0000-4000-8000-000000000010', 'pgTAP fixture');

update public.device_empresa_assignments set released_at = now()
where device_id = 'c7800000-0000-4000-8000-000000000030';
set local role service_role;
select is(
  public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'reason',
  'whatsapp_device_not_assigned',
  'a released device is no longer a usable sender'
);
reset role;
update public.device_empresa_assignments set released_at = null
where device_id = 'c7800000-0000-4000-8000-000000000030';

-- 13-14: replay guard.
set local role service_role;
select is(
  public.sg_consume_message_nonce('c7800000-0000-4000-8000-0000000000a1', now()),
  true,
  'a fresh nonce is accepted once'
);
select is(
  public.sg_consume_message_nonce('c7800000-0000-4000-8000-0000000000a1', now()),
  false,
  'a reused nonce is rejected'
);

-- WhatsApp destination guard: same release rule as every EVA WhatsApp send.
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0100',
    'WHATSAPP', 'TRANSACTIONAL', '(11) 98888-0001', repeat('f', 64)
  )->>'outcome',
  'DESTINATION_NOT_ALLOWED',
  'allowlist mode: an unlisted WhatsApp destination is refused even with the empresa allowed'
);
reset role;
select is(
  (select status || ':' || error_code || ':' || attempt_count from private.sg_message_deliveries
   where idempotency_key = 'notification:0100'),
  'REJECTED:whatsapp_destination_not_allowed:0',
  'the refusal is recorded without a send attempt'
);
update private.eva_external_effect_controls set mode = 'enabled', global_allowed = false
where effect = 'whatsapp';
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0101',
    'WHATSAPP', 'TRANSACTIONAL', '11988880001', repeat('f', 64)
  )->>'outcome',
  'DESTINATION_NOT_ALLOWED',
  'enabled mode without the global release does not open WhatsApp to any number'
);
reset role;
update private.eva_external_effect_controls set mode = 'allowlist' where effect = 'whatsapp';

select set_config('request.jwt.claims',
  '{"sub":"c7800000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.admin_set_sg_message_destination('luto-cruzeiro',
    'c7800000-0000-4000-8000-000000000020', '11988880001', true, 2, 24, 'Non owner attempt')$$,
  '42501', null,
  'only the audited owner can allow a test destination'
);
reset role;
select set_config('request.jwt.claims',
  '{"sub":"c7800000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.admin_set_sg_message_destination('luto-cruzeiro',
    'c7800000-0000-4000-8000-000000000020', '(11) 98888-0001', true, 2, 24,
    'Controlled test destination')$$,
  'the owner allows one test destination with an attempt cap'
);
reset role;
select is(
  (select count(*)::int from private.sg_message_destination_allowlist
   where destination_hash = encode(extensions.digest('5511988880001', 'sha256'), 'hex')
     and max_attempts = 2 and used_attempts = 0),
  1,
  'the allowed destination is stored only as its canonical fingerprint'
);
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0100',
    'WHATSAPP', 'TRANSACTIONAL', '11988880001', repeat('f', 64)
  )->>'outcome',
  'RETRY',
  'after the owner allows it, the refused key can be retried'
);

-- 15-24: delivery lifecycle and idempotency.
create temporary table sg_first on commit drop as
select public.sg_begin_message_delivery(
  (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
  'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020',
  'c7800000-0000-4000-8000-0000000000b1', 'notification:0001', 'WHATSAPP', 'TRANSACTIONAL',
  '(11) 98888-0001', repeat('a', 64)
) as result;
select is((select result->>'outcome' from sg_first), 'NEW', 'the first attempt opens a SENDING delivery');
select throws_ok(
  $$select public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'celomar-patrimonio', 'c7800000-0000-4000-8000-000000000020',
    null, 'notification:0001', 'WHATSAPP', 'TRANSACTIONAL', '11988880001', repeat('a', 64))$$,
  '42501', null,
  'a link id cannot be used with another tenant'
);
reset role;
select is(
  (select action || ':' || reason from private.sg_message_link_events
   where organization_id = 'c7800000-0000-4000-8000-000000000020' order by created_at limit 1),
  'CREATED:Initial partner sender setup',
  'the owner configuration is audited with its reason'
);
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0001',
    'WHATSAPP', 'TRANSACTIONAL', '5511988880001', repeat('a', 64)
  )->>'outcome',
  'IN_FLIGHT',
  'a concurrent retry while sending does not send twice'
);
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0001',
    'WHATSAPP', 'TRANSACTIONAL', '5511988880002', repeat('a', 64)
  )->>'outcome',
  'CONFLICT',
  'the same key with another destination is a conflict'
);
select is(
  public.sg_finish_message_delivery((select (result->>'delivery_id')::uuid from sg_first), 'SENT', 'UAZAPI', 'provider-msg-1', null, false),
  true,
  'the provider confirmation closes the delivery'
);
select is(
  public.sg_finish_message_delivery((select (result->>'delivery_id')::uuid from sg_first), 'FAILED', 'UAZAPI', null, 'late_failure', false),
  false,
  'a closed delivery cannot be overwritten'
);
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0001',
    'WHATSAPP', 'TRANSACTIONAL', '11988880001', repeat('a', 64)
  )->>'provider_message_id',
  'provider-msg-1',
  'a retry after success returns the stored provider id without resending'
);
reset role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0102',
    'WHATSAPP', 'TRANSACTIONAL', '11988880001', repeat('7', 64)
  )->>'outcome',
  'DESTINATION_NOT_ALLOWED',
  'the attempt cap of an allowed destination is enforced'
);
reset role;
update private.eva_external_effect_controls set mode = 'enabled', global_allowed = true
where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = true where singleton;
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0103',
    'WHATSAPP', 'TRANSACTIONAL', '11966660009', repeat('8', 64)
  )->>'outcome',
  'NEW',
  'with EVA WhatsApp globally released, no per-destination allowlist is needed'
);
reset role;
update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;
update private.sg_message_deliveries set updated_at = now() - interval '5 minutes'
where idempotency_key = 'notification:0100';
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0100',
    'WHATSAPP', 'TRANSACTIONAL', '11988880001', repeat('f', 64)
  )->>'outcome',
  'DELIVERY_UNKNOWN',
  'a stale WhatsApp attempt is never resent'
);
reset role;
select is(
  (select destination_last4 || ':' || (destination_hash = encode(extensions.digest('5511988880001', 'sha256'), 'hex'))::text
   from private.sg_message_deliveries where idempotency_key = 'notification:0001'),
  '0001:true',
  'the receipt keeps only the canonical fingerprint and last four digits'
);
select is(
  (select count(*)::int from information_schema.columns
   where table_schema = 'private' and table_name = 'sg_message_deliveries'
     and column_name in ('destination', 'body_text', 'text', 'access_code', 'code')),
  0,
  'the receipt schema has no raw destination, text or code column'
);

-- Failed attempts can be retried with a fresh opt-out check.
set local role service_role;
create temporary table sg_second on commit drop as
select public.sg_begin_message_delivery(
  (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'link_id')::uuid,
  'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0002',
  'EMAIL', 'COLLECTION', 'Cliente.Ficticio@Example.test', repeat('b', 64)
) as result;
select is(
  public.sg_finish_message_delivery((select (result->>'delivery_id')::uuid from sg_second), 'FAILED', 'RESEND', null, 'provider_unavailable', false),
  true,
  'a retryable failure is recorded'
);
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0002',
    'EMAIL', 'COLLECTION', 'cliente.ficticio@example.test', repeat('b', 64)
  )->>'outcome',
  'RETRY',
  'a failed delivery can be retried with the same key'
);
select is(
  public.sg_finish_message_delivery((select (result->>'delivery_id')::uuid from sg_second), 'FAILED', 'RESEND', null, 'provider_unavailable', false),
  true,
  'the retry failure is recorded again'
);

-- Stale and uncertain e-mail attempts follow the provider deduplication window.
create temporary table sg_mail on commit drop as
select public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0200',
    'EMAIL', 'COLLECTION', 'outro.cliente@example.test', repeat('9', 64)
  ) as result;
reset role;
update private.sg_message_deliveries set updated_at = now() - interval '5 minutes'
where idempotency_key = 'notification:0200';
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0200',
    'EMAIL', 'COLLECTION', 'outro.cliente@example.test', repeat('9', 64)
  )->>'outcome',
  'RETRY',
  'a stale e-mail attempt inside the Resend idempotency window is retried'
);
select is(
  public.sg_finish_message_delivery((select (result->>'delivery_id')::uuid from sg_mail), 'FAILED', 'RESEND', null, 'provider_timeout', true),
  true,
  'the retried e-mail failure is recorded'
);
reset role;
select is(
  (select outcome_uncertain from private.sg_message_deliveries where idempotency_key = 'notification:0200'),
  true,
  'the e-mail attempt is marked uncertain'
);
update private.sg_message_deliveries set created_at = now() - interval '25 hours'
where idempotency_key = 'notification:0200';
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0200',
    'EMAIL', 'COLLECTION', 'outro.cliente@example.test', repeat('9', 64)
  )->>'outcome',
  'DELIVERY_UNKNOWN',
  'an uncertain e-mail is not resent after the idempotency window'
);

-- 27-31: opt-out (partner list and EVA suppressions).
select is(
  public.sg_record_message_optout('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020',
    'EMAIL', 'cliente.ficticio@example.test', 'Pediu para sair', 'pgtap')->>'recorded',
  'true',
  'a partner opt-out is recorded'
);
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0002',
    'EMAIL', 'COLLECTION', 'cliente.ficticio@example.test', repeat('b', 64)
  )->>'outcome',
  'SUPPRESSED',
  'a retry after opt-out is suppressed'
);
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'EMAIL')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0003',
    'EMAIL', 'ACCESS_CODE', 'cliente.ficticio@example.test', repeat('c', 64)
  )->>'outcome',
  'SUPPRESSED',
  'a new message to an opted-out destination is suppressed'
);
reset role;

insert into public.crm_contact_suppressions (empresa_id, channel, reason, source, active, destination_hash)
values ('c7800000-0000-4000-8000-000000000010', 'all', 'Synthetic EVA opt-out', 'pgTAP', true,
        encode(extensions.digest('5511977770003', 'sha256'), 'hex'));
set local role service_role;
select is(
  public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0004',
    'WHATSAPP', 'TRANSACTIONAL', '551177770003', repeat('d', 64)
  )->>'outcome',
  'SUPPRESSED',
  'an EVA suppression for the canonical number (ninth digit restored) is honored'
);
select throws_ok(
  $$select public.sg_begin_message_delivery(
    (public.sg_resolve_message_sender('luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', 'WHATSAPP')->>'link_id')::uuid,
    'luto-cruzeiro', 'c7800000-0000-4000-8000-000000000020', null, 'notification:0005',
    'WHATSAPP', 'TRANSACTIONAL', '123', repeat('e', 64))$$,
  '22023', null,
  'an invalid destination is refused'
);
reset role;

-- 32-34: grants and browser isolation.
select is(
  has_function_privilege('authenticated', 'public.sg_begin_message_delivery(uuid, text, uuid, uuid, text, text, text, text, text)', 'execute')
  or has_function_privilege('anon', 'public.sg_resolve_message_sender(text, uuid, text)', 'execute')
  or has_function_privilege('authenticated', 'public.sg_consume_message_nonce(uuid, timestamptz)', 'execute')
  or has_function_privilege('anon', 'public.sg_record_message_optout(text, uuid, text, text, text, text)', 'execute')
  or has_function_privilege('anon', 'public.admin_set_sg_message_destination(text, uuid, text, boolean, integer, integer, text)', 'execute')
  or has_function_privilege('authenticated', 'public.sg_finish_message_delivery(uuid, text, text, text, text, boolean)', 'execute'),
  false,
  'browser roles cannot call the signed-path RPCs'
);
select is(
  has_table_privilege('authenticated', 'private.sg_message_deliveries', 'select')
  or has_table_privilege('anon', 'private.sg_message_links', 'select')
  or has_table_privilege('authenticated', 'private.sg_message_optouts', 'select')
  or has_table_privilege('authenticated', 'private.sg_message_destination_allowlist', 'select'),
  false,
  'private message tables remain inaccessible to browser roles'
);
select is(
  (select count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'private' and c.relname like 'sg_message_%' and c.relkind = 'r' and c.relrowsecurity),
  6,
  'row level security is enabled on every new table'
);

select * from finish();
rollback;
