-- Synthetic test of the C-Level WhatsApp reply scope screen. No provider, message or
-- external effect; every row is fixture data and rolls back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8221000-0000-4000-8000-000000000001', 'scope-owner@example.invalid'),
  ('e8221000-0000-4000-8000-000000000002', 'scope-other@example.invalid');
insert into public.profiles(id, active) values
  ('e8221000-0000-4000-8000-000000000001', true),
  ('e8221000-0000-4000-8000-000000000002', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e8221000-0000-4000-8000-000000000001', 'c_level');
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8221000-0000-4000-8000-000000000001', 'Synthetic scope screen owner');
insert into public.crm_empresas(id, name, slug) values
  ('e8221000-0000-4000-8000-000000000010', 'Scope fixture', 'scope-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8221000-0000-4000-8000-000000000010', 'e8221000-0000-4000-8000-000000000001', 'admin', true),
  ('e8221000-0000-4000-8000-000000000010', 'e8221000-0000-4000-8000-000000000002', 'admin', true);
insert into public.pipelines(id, name, owner_id, empresa_id, product_key) values
  ('e8221000-0000-4000-8000-000000000015', 'Scope MobiMedical', 'e8221000-0000-4000-8000-000000000001',
   'e8221000-0000-4000-8000-000000000010', 'MOBIMEDICAL');
insert into public.agents(id, user_id, empresa_id, name, type, status, crm_pipeline_id) values
  ('e8221000-0000-4000-8000-000000000031', 'e8221000-0000-4000-8000-000000000001', 'e8221000-0000-4000-8000-000000000010',
   'Scope receptive', 'receptive', 'active', 'e8221000-0000-4000-8000-000000000015'),
  ('e8221000-0000-4000-8000-000000000032', 'e8221000-0000-4000-8000-000000000001', 'e8221000-0000-4000-8000-000000000010',
   'Scope prospecting', 'prospecting', 'active', 'e8221000-0000-4000-8000-000000000015');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('e8221000-0000-4000-8000-000000000020', 'e8221000-0000-4000-8000-000000000001', 'chip-scope', 'chipscope', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('e8221000-0000-4000-8000-000000000020', 'e8221000-0000-4000-8000-000000000010', 'MOBIMEDICAL');
insert into public.agent_devices(agent_id, device_id, lifecycle) values
  ('e8221000-0000-4000-8000-000000000031', 'e8221000-0000-4000-8000-000000000020', 'draining');
insert into private.eva_external_effect_controls(effect, mode, global_allowed)
values ('whatsapp_agent_reply', 'allowlist', false), ('whatsapp', 'allowlist', false)
on conflict (effect) do update set mode = excluded.mode, global_allowed = excluded.global_allowed;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason) values
  ('whatsapp_agent_reply', 'e8221000-0000-4000-8000-000000000010', 'Synthetic scope screen approval'),
  ('whatsapp', 'e8221000-0000-4000-8000-000000000010', 'Synthetic scope screen approval')
on conflict do nothing;
-- A campaign paused mid-sending (3 contacts out; 'running' would need the start
-- guard's allowlist first) and a draft campaign (one invalid number).
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, device_id, name, status, channel) values
  ('e8221000-0000-4000-8000-000000000050', 'e8221000-0000-4000-8000-000000000001', 'e8221000-0000-4000-8000-000000000010',
   'e8221000-0000-4000-8000-000000000032', 'e8221000-0000-4000-8000-000000000020', 'Scope sending', 'paused', 'whatsapp'),
  ('e8221000-0000-4000-8000-000000000051', 'e8221000-0000-4000-8000-000000000001', 'e8221000-0000-4000-8000-000000000010',
   'e8221000-0000-4000-8000-000000000032', 'e8221000-0000-4000-8000-000000000020', 'Scope draft', 'pending', 'whatsapp');
insert into public.blast_contacts(id, campaign_id, phone, status, sent_device_id)
select ('e8221000-0000-4000-8000-' || lpad((100 + n)::text, 12, '0'))::uuid,
  'e8221000-0000-4000-8000-000000000050', '5541988770' || lpad(n::text, 3, '0'),
  case when n <= 3 then 'sent' else 'pending' end::public.contact_status,
  case when n <= 3 then 'e8221000-0000-4000-8000-000000000020'::uuid end
from generate_series(1, 5) n;
insert into public.blast_contacts(id, campaign_id, phone, status) values
  ('e8221000-0000-4000-8000-000000000201', 'e8221000-0000-4000-8000-000000000051', '5541988771001', 'pending'),
  ('e8221000-0000-4000-8000-000000000202', 'e8221000-0000-4000-8000-000000000051', '5541988771002', 'pending'),
  ('e8221000-0000-4000-8000-000000000203', 'e8221000-0000-4000-8000-000000000051', '12', 'pending');

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.alert_codes() returns text[] language sql as $$
  select coalesce(array_agg(a->>'code' order by a->>'code'), '{}')
    from jsonb_array_elements(public.eva_whatsapp_reply_scope_overview('e8221000-0000-4000-8000-000000000010')->'alerts') a;
$$;

-- Grants: the screen RPCs are for signed-in users only; the service activation stays private.
select ok(not has_function_privilege('anon', 'public.eva_whatsapp_reply_scope_overview(uuid)', 'EXECUTE'), 'anon cannot read the overview');
select ok(has_function_privilege('authenticated', 'public.eva_whatsapp_receptive_scope_activate(uuid,uuid,uuid,timestamptz,text,text)', 'EXECUTE'), 'signed-in users reach the receptive activation');
select ok(not has_function_privilege('authenticated', 'private.eva_receptive_text_continuous_activate_for_actor(uuid,uuid,uuid,uuid,timestamptz,text,text)', 'EXECUTE'), 'the service activation stays private');

-- Someone who is not the C-Level owner is refused everywhere.
select pg_temp.act_as('e8221000-0000-4000-8000-000000000002');
select pg_temp.expect_error($q$select public.eva_whatsapp_reply_scope_overview('e8221000-0000-4000-8000-000000000010')$q$, 'whatsapp_scope_admin_c_level_required');
select pg_temp.expect_error($q$select public.eva_whatsapp_receptive_scope_activate('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000031','e8221000-0000-4000-8000-000000000020', now() + interval '90 days',
  'scope-test-not-owner-0001', 'Not the owner trying')$q$, 'whatsapp_scope_admin_c_level_required');
-- The GUC alone does not open the service activation.
select set_config('eva.whatsapp_scope_admin_actor', 'e8221000-0000-4000-8000-000000000002', true);
select pg_temp.expect_error($q$select private.eva_receptive_text_continuous_activate_for_actor('e8221000-0000-4000-8000-000000000002',
  'e8221000-0000-4000-8000-000000000010','e8221000-0000-4000-8000-000000000031','e8221000-0000-4000-8000-000000000020',
  now() + interval '90 days','scope-test-guc-only-0001','GUC without owner')$q$, 'c_level_required');
select set_config('eva.whatsapp_scope_admin_actor', '', true);

-- Owner: before activation the chip has no receptive agent answering.
select pg_temp.act_as('e8221000-0000-4000-8000-000000000001');
select ok('no_receptive_agent' = any(pg_temp.alert_codes()), 'alert: nobody answers spontaneous messages on the chip');

create temp table receipts(kind text, receipt jsonb);
insert into receipts select 'receptive', public.eva_whatsapp_receptive_scope_activate('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000031', 'e8221000-0000-4000-8000-000000000020', now() + interval '5 days',
  'scope-test-receptive-0001', 'Owner turns on chip reception');
select is((select lifecycle from public.agent_devices where agent_id = 'e8221000-0000-4000-8000-000000000031'),
  'active', 'activation puts the receptive agent back to active on the chip');
select is((select count(*)::integer from private.eva_whatsapp_agent_reply_scopes
  where route_kind = 'spontaneous_inbound' and active and scope_policy = 'fresh_inbound_continuous'
    and device_id = 'e8221000-0000-4000-8000-000000000020'), 1, 'one continuous receptive scope exists');
select is((select actor_user_id::text from public.eva_commands where command_type = 'whatsapp.receptive_text.continuous.activate'),
  'e8221000-0000-4000-8000-000000000001', 'the activation is audited with the owner as actor');
select is(current_setting('eva.whatsapp_scope_admin_actor', true), '', 'the actor marker is cleared after the call');
select ok(not ('no_receptive_agent' = any(pg_temp.alert_codes())) and not ('receptive_scope_missing' = any(pg_temp.alert_codes())),
  'after activation the chip has an agent and a scope');
select ok('receptive_scope_expiring' = any(pg_temp.alert_codes()), 'a scope ending in 5 days raises the renewal warning');

-- Renewal extends only forward.
select pg_temp.expect_error(format($q$select public.eva_whatsapp_reply_scope_renew('e8221000-0000-4000-8000-000000000010',%L,
  now() + interval '1 day','scope-test-renew-back-0001','Renew to an earlier date')$q$,
  (select receipt->>'scopeId' from receipts where kind = 'receptive')), 'renew_invalid_expiration');
insert into receipts select 'renew', public.eva_whatsapp_reply_scope_renew('e8221000-0000-4000-8000-000000000010',
  (select (receipt->>'scopeId')::uuid from receipts where kind = 'receptive'), now() + interval '120 days',
  'scope-test-renew-0001', 'Owner renews chip reception');
select ok((select expires_at > now() + interval '119 days' from private.eva_whatsapp_agent_reply_scopes
  where id = (select (receipt->>'scopeId')::uuid from receipts where kind = 'receptive')), 'renewal moves the expiry forward');
select ok(not ('receptive_scope_expiring' = any(pg_temp.alert_codes())), 'the renewal warning is gone');
select is((select count(*)::integer from public.eva_event_ledger where event_type = 'WHATSAPP_REPLY_SCOPE_RENEWED'), 1, 'renewal is in the ledger');

-- Campaign replies: contacts not yet sent or sent by the campaign chip, refreshed on a new authorization.
insert into receipts select 'reply1', public.eva_whatsapp_campaign_reply_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000050', now() + interval '3 days', 100, 'scope-test-reply-0001', 'Owner authorizes campaign replies');
select is((select (receipt->>'approvedContacts')::integer from receipts where kind = 'reply1'), 5, 'the 3 sent and 2 not yet sent contacts are approved');
insert into receipts select 'replay', public.eva_whatsapp_campaign_reply_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000050', (select (receipt->>'expiresAt')::timestamptz from receipts where kind = 'reply1'),
  100, 'scope-test-reply-0001', 'Owner authorizes campaign replies');
select ok((select (receipt->>'replayed')::boolean from receipts where kind = 'replay'), 'the same key replays without a new scope');
insert into public.blast_contacts(id, campaign_id, phone, status) values
  ('e8221000-0000-4000-8000-000000000106', 'e8221000-0000-4000-8000-000000000050', '5541988770006', 'pending');
insert into receipts select 'reply2', public.eva_whatsapp_campaign_reply_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000050', now() + interval '3 days', 100, 'scope-test-reply-0002', 'Owner refreshes campaign replies');
select is((select (receipt->>'approvedContacts')::integer from receipts where kind = 'reply2'), 6, 'a new authorization includes contacts added later');
select is((select count(*)::integer from private.eva_whatsapp_agent_reply_scopes
  where route_kind = 'campaign_reply' and active), 1, 'only the newest campaign scope stays active');
select pg_temp.expect_error($q$select public.eva_whatsapp_campaign_reply_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000050', now() + interval '8 days', 100, 'scope-test-reply-0003', 'Too long authorization')$q$,
  'invalid_expiration');
insert into receipts select 'reply-draft', public.eva_whatsapp_campaign_reply_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000051', now() + interval '1 day', 100, 'scope-test-reply-0004', 'Draft campaign replies');
select is((select (receipt->>'approvedContacts')::integer from receipts where kind = 'reply-draft'), 2,
  'replies can be authorized before the start; the invalid number is left out');

-- Allowlist: hashes for valid numbers, the invalid one is counted and skipped.
insert into receipts select 'allow', public.eva_whatsapp_campaign_allowlist_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000051', now() + interval '2 days', 1, 'scope-test-allow-0001', 'Owner authorizes campaign numbers');
select is((select (receipt->>'authorizedDestinations')::integer from receipts where kind = 'allow'), 2, 'two valid numbers are authorized');
select is((select (receipt->>'invalidDestinations')::integer from receipts where kind = 'allow'), 1, 'the invalid number is reported');
select is((select count(*)::integer from private.eva_whatsapp_destination_allowlist
  where campaign_id = 'e8221000-0000-4000-8000-000000000051' and destination_hash ~ '^[0-9a-f]{64}$'), 2, 'only hashes are stored');
update private.eva_whatsapp_destination_allowlist set used_attempts = 1 where campaign_id = 'e8221000-0000-4000-8000-000000000051';
select lives_ok($q$select public.eva_whatsapp_campaign_allowlist_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000051', now() + interval '6 days', 2, 'scope-test-allow-0002', 'Owner renews campaign numbers')$q$,
  'the owner renews the allowlist');
select is((select count(*)::integer from private.eva_whatsapp_destination_allowlist
  where campaign_id = 'e8221000-0000-4000-8000-000000000051' and used_attempts = 1 and max_attempts = 2
    and expires_at > now() + interval '5 days'), 2, 'renewal keeps used attempts and raises the limit');
select pg_temp.expect_error($q$select public.eva_whatsapp_campaign_allowlist_authorize('e8221000-0000-4000-8000-000000000010',
  'e8221000-0000-4000-8000-000000000050', now() + interval '1 day', 11, 'scope-test-allow-0003', 'Too many attempts')$q$,
  'invalid_request');
select is((select count(*)::integer from public.eva_commands where command_type in
  ('whatsapp.campaign_reply.authorize', 'whatsapp.campaign_allowlist.authorize')), 5, 'every authorization is a command');

-- Nothing here starts a campaign or touches a provider.
select is((select status::text from public.blast_campaigns where id = 'e8221000-0000-4000-8000-000000000051'), 'pending', 'the draft campaign is not started');

select * from finish();
rollback;
