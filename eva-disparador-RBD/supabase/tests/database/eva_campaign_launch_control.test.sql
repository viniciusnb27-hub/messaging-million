-- Synthetic test of the owner's campaign approval and launch flow. No provider, message or
-- external effect is reached; every row is fixture data and rolls back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8241000-0000-4000-8000-000000000001', 'launch-owner@example.invalid'),
  ('e8241000-0000-4000-8000-000000000002', 'launch-member@example.invalid'),
  ('e8241000-0000-4000-8000-000000000003', 'launch-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8241000-0000-4000-8000-000000000001', true),
  ('e8241000-0000-4000-8000-000000000002', true),
  ('e8241000-0000-4000-8000-000000000003', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e8241000-0000-4000-8000-000000000001', 'c_level');
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8241000-0000-4000-8000-000000000001', 'Synthetic launch owner');
insert into public.crm_empresas(id, name, slug) values
  ('e8241000-0000-4000-8000-000000000010', 'Launch fixture', 'launch-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000001', 'admin', true),
  ('e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000002', 'admin', true);
-- The member reads integrations (sees the preview) but is not the owner.
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000002', 'integrations.read', 'grant',
   'Synthetic integrations reader');
insert into public.pipelines(id, name, owner_id, empresa_id, product_key) values
  ('e8241000-0000-4000-8000-000000000015', 'Launch MobiMedical', 'e8241000-0000-4000-8000-000000000001',
   'e8241000-0000-4000-8000-000000000010', 'MOBIMEDICAL');
insert into public.agents(id, user_id, empresa_id, name, type, status, crm_pipeline_id) values
  ('e8241000-0000-4000-8000-000000000031', 'e8241000-0000-4000-8000-000000000001', 'e8241000-0000-4000-8000-000000000010',
   'Launch receptive', 'receptive', 'active', 'e8241000-0000-4000-8000-000000000015'),
  ('e8241000-0000-4000-8000-000000000032', 'e8241000-0000-4000-8000-000000000001', 'e8241000-0000-4000-8000-000000000010',
   'Launch prospecting', 'prospecting', 'active', 'e8241000-0000-4000-8000-000000000015');
delete from public.agent_config where agent_id = 'e8241000-0000-4000-8000-000000000032';
insert into public.agent_config(agent_id, first_prospecting_message)
values ('e8241000-0000-4000-8000-000000000032', 'Oi {{nome_contato}}, aqui é da MobiMedical.');
-- Two chips on the air and one off the air, all bound to the campaign agent.
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('e8241000-0000-4000-8000-000000000021', 'e8241000-0000-4000-8000-000000000001', 'chip-a', 'chipa', 'uazapi', 'connected'),
  ('e8241000-0000-4000-8000-000000000022', 'e8241000-0000-4000-8000-000000000001', 'chip-b', 'chipb', 'uazapi', 'connected'),
  ('e8241000-0000-4000-8000-000000000023', 'e8241000-0000-4000-8000-000000000001', 'chip-c', 'chipc', 'uazapi', 'disconnected');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('e8241000-0000-4000-8000-000000000021', 'e8241000-0000-4000-8000-000000000010', 'MOBIMEDICAL'),
  ('e8241000-0000-4000-8000-000000000022', 'e8241000-0000-4000-8000-000000000010', 'MOBIMEDICAL'),
  ('e8241000-0000-4000-8000-000000000023', 'e8241000-0000-4000-8000-000000000010', 'MOBIMEDICAL');
insert into public.agent_devices(agent_id, device_id, lifecycle) values
  ('e8241000-0000-4000-8000-000000000032', 'e8241000-0000-4000-8000-000000000021', 'active'),
  ('e8241000-0000-4000-8000-000000000032', 'e8241000-0000-4000-8000-000000000022', 'active'),
  ('e8241000-0000-4000-8000-000000000032', 'e8241000-0000-4000-8000-000000000023', 'active'),
  ('e8241000-0000-4000-8000-000000000031', 'e8241000-0000-4000-8000-000000000021', 'draining'),
  ('e8241000-0000-4000-8000-000000000031', 'e8241000-0000-4000-8000-000000000022', 'draining');
insert into private.eva_external_effect_controls(effect, mode, global_allowed)
values ('whatsapp_agent_reply', 'allowlist', false), ('whatsapp', 'allowlist', false)
on conflict (effect) do update set mode = excluded.mode, global_allowed = excluded.global_allowed;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, device_id, name, status, channel,
  interval_seconds, approval_status, send_window_start, send_window_end, send_weekdays)
values ('e8241000-0000-4000-8000-000000000050', 'e8241000-0000-4000-8000-000000000001',
  'e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000032',
  'e8241000-0000-4000-8000-000000000021', 'Piloto launch', 'pending', 'whatsapp', 180, 'draft',
  '00:00', '23:59', array[1,2,3,4,5,6,7]::smallint[]);
insert into public.blast_contacts(id, campaign_id, phone, status)
select ('e8241000-0000-4000-8000-' || lpad((100 + n)::text, 12, '0'))::uuid,
  'e8241000-0000-4000-8000-000000000050', '5541988760' || lpad(n::text, 3, '0'), 'pending'
from generate_series(1, 4) n;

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
create function pg_temp.act_as_maintenance() returns void language sql as $$
  select set_config('request.jwt.claims', '', true);
  select set_config('request.jwt.claim.sub', '', true);
  select set_config('request.jwt.claim.role', '', true);
$$;
create function pg_temp.preview() returns jsonb language sql as $$
  select public.eva_campaign_launch_preview('e8241000-0000-4000-8000-000000000050');
$$;
create function pg_temp.block_codes() returns text[] language sql as $$
  select coalesce(array_agg(c->>'code' order by c->>'code'), '{}')
    from jsonb_array_elements(pg_temp.preview()->'checks') c where c->>'level' = 'block';
$$;

-- Grants: signed-in users reach the three screen RPCs; the helpers and the table stay private.
select ok(not has_function_privilege('anon', 'public.eva_campaign_launch_preview(uuid)', 'EXECUTE'), 'anon cannot read the preview');
select ok(not has_function_privilege('anon', 'public.eva_campaign_launch(uuid,integer,text)', 'EXECUTE'), 'anon cannot launch');
select ok(has_function_privilege('authenticated', 'public.eva_campaign_launch(uuid,integer,text)', 'EXECUTE'), 'signed-in users reach the launch RPC');
select ok(has_function_privilege('authenticated', 'public.eva_campaign_live(uuid)', 'EXECUTE'), 'signed-in users reach the live panel');
select ok(not has_function_privilege('authenticated', 'private.eva_campaign_launch_state(uuid)', 'EXECUTE'), 'the state helper stays private');
select ok(not has_table_privilege('authenticated', 'private.eva_campaign_launches', 'SELECT'), 'the launch journal stays private');
select ok((select relrowsecurity from pg_class where oid = 'private.eva_campaign_launches'::regclass), 'the launch journal has RLS on');

-- Someone outside the company is refused.
select pg_temp.act_as('e8241000-0000-4000-8000-000000000003');
select pg_temp.expect_error($q$select public.eva_campaign_launch_preview('e8241000-0000-4000-8000-000000000050')$q$, 'campaign_launch_access_denied');
select pg_temp.expect_error($q$select public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')$q$, 'campaign_launch_access_denied');

-- Owner, before anything is authorized: flags off, no reply scope, chip C off the air.
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select ok((pg_temp.preview()->>'ownerCanLaunch')::boolean, 'the C-Level owner can launch');
select is((pg_temp.preview()->>'sendingChips')::integer, 2, 'two chips send; the disconnected one is left out');
select is((pg_temp.preview()->>'paceSeconds')::integer, 90, '180 s per chip over two chips = one message every 90 s');
select is((pg_temp.preview()->'contacts'->>'pending')::integer, 4, 'four contacts are pending');
select is(pg_temp.preview()->'messages'->>0, 'Oi {{nome_contato}}, aqui é da MobiMedical.', 'the message the agent will send is shown');
select ok((pg_temp.preview()->>'blocked')::boolean, 'the campaign is blocked');
select ok(array['reply_effect_disabled', 'reply_scope_missing', 'whatsapp_effect_disabled'] <@ pg_temp.block_codes(),
  'blocked by the effect controls and by the missing reply scopes');
select ok(exists (select 1 from jsonb_array_elements(pg_temp.preview()->'checks') c
  where c->>'code' = 'chip_offline' and c->>'deviceId' = 'e8241000-0000-4000-8000-000000000023'),
  'the offline chip is pointed out for a QR reconnect');
select pg_temp.expect_error($q$select public.eva_campaign_launch('e8241000-0000-4000-8000-000000000050', 0, 'Piloto aprovado')$q$,
  'campaign_launch_blocked');
select is((select status::text from public.blast_campaigns where id = 'e8241000-0000-4000-8000-000000000050'), 'pending',
  'a blocked launch changes nothing');

-- The owner turns the effects on for this company (fixture) and authorizes reception on chip A.
select pg_temp.act_as_maintenance();
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason) values
  ('whatsapp_agent_reply', 'e8241000-0000-4000-8000-000000000010', 'Synthetic launch approval'),
  ('whatsapp', 'e8241000-0000-4000-8000-000000000010', 'Synthetic launch approval')
on conflict do nothing;
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select lives_ok($q$select public.eva_whatsapp_receptive_scope_activate('e8241000-0000-4000-8000-000000000010',
  'e8241000-0000-4000-8000-000000000031', 'e8241000-0000-4000-8000-000000000021', now() + interval '90 days',
  'launch-test-receptive-a-0001', 'Owner turns on chip A reception')$q$, 'reception on chip A is authorized');
select ok(exists (select 1 from jsonb_array_elements(pg_temp.preview()->'checks') c
  where c->>'code' = 'reply_scope_missing' and c->>'deviceId' = 'e8241000-0000-4000-8000-000000000022')
  and not exists (select 1 from jsonb_array_elements(pg_temp.preview()->'checks') c
  where c->>'code' = 'reply_scope_missing' and c->>'deviceId' = 'e8241000-0000-4000-8000-000000000021'),
  'only chip B still lacks a reply scope');
select ok('allowlist_incomplete' = any(pg_temp.block_codes()), 'in allowlist mode the numbers must be authorized first');

select lives_ok($q$select public.eva_whatsapp_receptive_scope_activate('e8241000-0000-4000-8000-000000000010',
  'e8241000-0000-4000-8000-000000000031', 'e8241000-0000-4000-8000-000000000022', now() + interval '90 days',
  'launch-test-receptive-b-0001', 'Owner turns on chip B reception')$q$, 'reception on chip B is authorized');
select lives_ok($q$select public.eva_whatsapp_campaign_allowlist_authorize('e8241000-0000-4000-8000-000000000010',
  'e8241000-0000-4000-8000-000000000050', now() + interval '2 days', 1, 'launch-test-allow-0001',
  'Owner authorizes pilot numbers')$q$, 'the pilot numbers are authorized');
select is(pg_temp.block_codes(), '{}'::text[], 'nothing blocks the launch any more');
select is((pg_temp.preview()->'chips'->0->'replyScope'->>'kind'), 'receptive', 'chip A is answered by the receptive scope');

-- A member without the owner role sees the preview but cannot launch.
select pg_temp.act_as('e8241000-0000-4000-8000-000000000002');
select ok(not (pg_temp.preview()->>'ownerCanLaunch')::boolean, 'a member is told only the owner launches');
select pg_temp.expect_error($q$select public.eva_campaign_launch('e8241000-0000-4000-8000-000000000050', 0, 'Member tries')$q$,
  'whatsapp_scope_admin_c_level_required');

-- An opt-out lands while the owner reviews: the launch with the old number is blocked.
select pg_temp.act_as_maintenance();
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('e8241000-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test',
  private.eva_whatsapp_destination_hash('5541977770001'));
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select is((pg_temp.preview()->'optOut'->>'total')::integer, 1, 'the preview shows the company opt-out count');
select pg_temp.expect_error($q$select public.eva_campaign_launch('e8241000-0000-4000-8000-000000000050', 0, 'Piloto aprovado')$q$,
  'optout_rising');
select pg_temp.expect_error($q$select public.eva_campaign_launch('e8241000-0000-4000-8000-000000000050', 1, 'x')$q$,
  'campaign_launch_invalid_request');

-- Launch with the number the owner just reviewed.
create temp table receipts(kind text, receipt jsonb);
insert into receipts select 'launch', public.eva_campaign_launch('e8241000-0000-4000-8000-000000000050', 1, 'Piloto aprovado pelo dono');
select is((select status::text from public.blast_campaigns where id = 'e8241000-0000-4000-8000-000000000050'), 'running',
  'the approved campaign is running');
select is((select receipt->>'paceSeconds' from receipts where kind = 'launch'), '90', 'the launch keeps the 90 s pace');
select is((select receipt->>'optoutLimit' from receipts where kind = 'launch'), '2', 'auto-pause after 2 opt-outs');
select is((select extract(epoch from max(next_attempt_at) - min(next_attempt_at))::integer from public.blast_contacts
  where campaign_id = 'e8241000-0000-4000-8000-000000000050'), 270, 'four contacts are staggered 90 s apart');
select is((select count(*)::integer from private.eva_campaign_launches
  where campaign_id = 'e8241000-0000-4000-8000-000000000050' and actor_user_id = 'e8241000-0000-4000-8000-000000000001'
    and sending_chips = 2 and jsonb_array_length(chips) = 2), 1, 'the launch is journaled with the two chips');
select is((select count(*)::integer from public.eva_event_ledger where event_type = 'CAMPAIGN_LAUNCH_APPROVED'
  and aggregate_id = 'e8241000-0000-4000-8000-000000000050'), 1, 'the approval is in the ledger');
insert into receipts select 'replay', public.eva_campaign_launch('e8241000-0000-4000-8000-000000000050', 1, 'Piloto aprovado pelo dono');
select ok((select (receipt->>'replayed')::boolean from receipts where kind = 'replay'), 'a double click replays the same launch');
select is((select count(*)::integer from private.eva_campaign_launches
  where campaign_id = 'e8241000-0000-4000-8000-000000000050'), 1, 'no second journal row');

-- Live panel: two sent by chip A, one of them replied.
select pg_temp.act_as_maintenance();
update public.blast_contacts set status = 'sent', sent_at = now(), sent_device_id = 'e8241000-0000-4000-8000-000000000021'
 where id in ('e8241000-0000-4000-8000-000000000101', 'e8241000-0000-4000-8000-000000000102');
update public.blast_contacts set status = 'replied' where id = 'e8241000-0000-4000-8000-000000000102';
update public.blast_contacts set status = 'error', sent_device_id = 'e8241000-0000-4000-8000-000000000022'
 where id = 'e8241000-0000-4000-8000-000000000103';
select pg_temp.act_as('e8241000-0000-4000-8000-000000000002');
select is((public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')->'totals'->>'sent')::integer, 2, 'live: two sent');
select is((public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')->'totals'->>'replied')::integer, 1, 'live: one reply');
select is((public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')->'totals'->>'failed')::integer, 1, 'live: one failure');
select is((select (c->>'sent')::integer from jsonb_array_elements(public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')->'chips') c
  where c->>'deviceId' = 'e8241000-0000-4000-8000-000000000021'), 2, 'live: chip A sent two');
select is((select (c->>'failed')::integer from jsonb_array_elements(public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')->'chips') c
  where c->>'deviceId' = 'e8241000-0000-4000-8000-000000000022'), 1, 'live: chip B failed one');
select is((public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')->'totals'->>'optOut')::integer, 0,
  'the opt-out before the launch is not counted against the campaign');

-- Opt-outs during sending: the first one is tolerated, the second pauses the campaign.
select pg_temp.act_as_maintenance();
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('e8241000-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test',
  private.eva_whatsapp_destination_hash('5541988760001'));
select is((select status::text from public.blast_campaigns where id = 'e8241000-0000-4000-8000-000000000050'), 'running',
  'one opt-out keeps the campaign running');
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('e8241000-0000-4000-8000-000000000010', 'all', 'Pediu para sair', 'test',
  private.eva_whatsapp_destination_hash('5541988760002'));
select is((select status::text || ':' || pause_code from public.blast_campaigns where id = 'e8241000-0000-4000-8000-000000000050'),
  'paused:optout_spike', 'the second opt-out pauses the campaign');
select is((select count(*)::integer from public.eva_event_ledger where event_type = 'CAMPAIGN_PAUSED_FOR_OPTOUT'), 1,
  'the automatic pause is in the ledger');
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select is((public.eva_campaign_live('e8241000-0000-4000-8000-000000000050')->'totals'->>'optOut')::integer, 2, 'live: two opt-outs');
select ok(exists (select 1 from jsonb_array_elements(pg_temp.preview()->'checks') c where c->>'code' = 'paused_for_optout'),
  'the preview explains the automatic pause');
select ok(not ('campaign_status_invalid' = any(pg_temp.block_codes())), 'a paused campaign can be reviewed and launched again');

-- An opt-out for a company without launched campaigns is recorded normally.
select pg_temp.act_as_maintenance();
select lives_ok($q$insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
  values ('e8241000-0000-4000-8000-000000000010', 'email', 'Pediu para sair', 'test', 'abc')$q$,
  'other channels are not affected by the guard');

select * from finish();
rollback;
