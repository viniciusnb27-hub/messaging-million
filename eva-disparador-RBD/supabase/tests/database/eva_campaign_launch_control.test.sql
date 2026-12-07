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

-- Extensão oficial: o channel legado permanece whatsapp e a escolha do provedor é separada.
select is((select channel || ':' || dispatch_channel from public.blast_campaigns
  where id = 'e8241000-0000-4000-8000-000000000050'), 'whatsapp:uazapi',
  'campanha legada conserva channel e recebe dispatch_channel uazapi');
select pg_temp.act_as_maintenance();
insert into public.agents(id, user_id, empresa_id, name, type, status, crm_pipeline_id)
values ('e8241000-0000-4000-8000-000000000033', 'e8241000-0000-4000-8000-000000000001',
  'e8241000-0000-4000-8000-000000000010', 'Oficial sem abertura livre', 'prospecting', 'active',
  'e8241000-0000-4000-8000-000000000015');
delete from public.agent_config where agent_id = 'e8241000-0000-4000-8000-000000000033';
insert into public.devices(id, user_id, name, instance_name, provider, status)
values ('e8241000-0000-4000-8000-000000000024', 'e8241000-0000-4000-8000-000000000001',
  'Oficial sem sessão QR', '109876543224', 'meta_cloud', 'disconnected');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key)
values ('e8241000-0000-4000-8000-000000000024', 'e8241000-0000-4000-8000-000000000010', 'MOBIMEDICAL');
insert into private.eva_whatsapp_official_numbers(device_id, empresa_id, phone_number_id, waba_id, purposes, bm_key)
values ('e8241000-0000-4000-8000-000000000024', 'e8241000-0000-4000-8000-000000000010',
  '109876543224', '209876543224', array['disparo', 'atendimento'], 'fixture');
insert into private.eva_whatsapp_official_templates(id, empresa_id, waba_id, name, language,
  category, status, body_preview, variables_count)
values ('e8241000-0000-4000-8000-000000000070', 'e8241000-0000-4000-8000-000000000010',
  '209876543224', 'piloto_oficial', 'pt_BR', 'MARKETING', 'APPROVED', 'Olá, mensagem sintética.', 0);
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status,
  dispatch_channel, official_template_id, official_device_ids, queue_kernel_enabled,
  interval_seconds, approval_status, send_window_start, send_window_end, send_weekdays)
values ('e8241000-0000-4000-8000-000000000051', 'e8241000-0000-4000-8000-000000000001',
  'e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000033',
  'Piloto oficial', 'pending', 'meta_official', 'e8241000-0000-4000-8000-000000000070',
  array['e8241000-0000-4000-8000-000000000024']::uuid[], false, 180, 'draft',
  '00:00', '23:59', array[1,2,3,4,5,6,7]::smallint[]);
insert into public.blast_contacts(id, campaign_id, phone, status)
values ('e8241000-0000-4000-8000-000000000201', 'e8241000-0000-4000-8000-000000000051',
  '5541988760201', 'pending');

create function pg_temp.official_preview() returns jsonb language sql as $$
  select public.eva_campaign_launch_preview('e8241000-0000-4000-8000-000000000051');
$$;
create function pg_temp.official_block_codes() returns text[] language sql as $$
  select coalesce(array_agg(c->>'code' order by c->>'code'), '{}')
    from jsonb_array_elements(pg_temp.official_preview()->'checks') c where c->>'level' = 'block';
$$;
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select is((select channel || ':' || dispatch_channel from public.blast_campaigns
  where id = 'e8241000-0000-4000-8000-000000000051'), 'whatsapp:meta_official',
  'canal oficial não sobrescreve channel whatsapp');
select ok('official_disabled' = any(pg_temp.official_block_codes()), 'flag oficial desligada bloqueia');
select ok(not (array['no_message', 'no_connected_chip'] && pg_temp.official_block_codes()),
  'template oficial dispensa abertura livre e sessão QR');
select is(pg_temp.official_preview()->'messages'->>0, 'Olá, mensagem sintética.',
  'a prévia oficial mostra o corpo aprovado');
select is((pg_temp.official_preview()->>'sendingChips')::integer, 1, 'a prévia usa o número oficial escolhido');
select ok('reply_scope_missing' = any(pg_temp.official_block_codes()),
  'o ramo oficial mantém a exigência de escopo de resposta');
select ok('allowlist_incomplete' = any(pg_temp.official_block_codes()),
  'o ramo oficial mantém a autorização do destinatário');

select pg_temp.act_as_maintenance();
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e8241000-0000-4000-8000-000000000010', 'eva.disparo_oficial', true),
       ('e8241000-0000-4000-8000-000000000010', 'eva.whatsapp_cloud', true)
on conflict (empresa_id, flag_key) do update set enabled = excluded.enabled;
update private.eva_whatsapp_official_templates set variables_count = 1
 where id = 'e8241000-0000-4000-8000-000000000070';
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select ok('official_variables_invalid' = any(pg_temp.official_block_codes()),
  'a quantidade de variáveis precisa coincidir com o template');
select pg_temp.act_as_maintenance();
update private.eva_whatsapp_official_templates set variables_count = 0, status = 'PAUSED'
 where id = 'e8241000-0000-4000-8000-000000000070';
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select ok('official_template_invalid' = any(pg_temp.official_block_codes()),
  'template suspenso impede o lançamento');
select pg_temp.act_as_maintenance();
update private.eva_whatsapp_official_templates set status = 'APPROVED'
 where id = 'e8241000-0000-4000-8000-000000000070';
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
-- Limite conhecido do fluxo atual: autorizar atendimento oficial pela UI ainda requer
-- estender a elegibilidade do helper receptivo, que só aceita uazapi conectado.
select throws_ok($q$select public.eva_whatsapp_receptive_scope_activate(
  'e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000031',
  'e8241000-0000-4000-8000-000000000024', now() + interval '90 days',
  'launch-test-official-receptive-0001', 'Autoriza atendimento do piloto oficial')$q$,
  '42501', 'receptive_text_activation_device_not_eligible',
  'a autorização receptiva ainda recusa meta_cloud e permanece bloqueio do piloto');
-- Fixture exclusiva deste teste para exercitar os ramos seguintes, não é instrução de setup
-- e não substitui a autorização da UI. Tudo é desfeito no rollback ao fim do arquivo.
select pg_temp.act_as_maintenance();
insert into public.agent_devices(agent_id, device_id, lifecycle)
values ('e8241000-0000-4000-8000-000000000031', 'e8241000-0000-4000-8000-000000000024', 'active');
insert into private.eva_whatsapp_agent_reply_scopes(
  empresa_id, device_id, agent_id, route_kind, active, starts_at, expires_at,
  max_attempts, used_attempts, reason, scope_policy)
values ('e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000024',
  'e8241000-0000-4000-8000-000000000031', 'spontaneous_inbound', true, now(),
  now() + interval '90 days', 1, 0, 'Escopo sintético para testar launch', 'fresh_inbound_continuous');
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select lives_ok($q$select public.eva_whatsapp_campaign_allowlist_authorize(
  'e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000051',
  now() + interval '2 days', 1, 'launch-test-official-allow-0001',
  'Autoriza destinatário sintético do piloto oficial')$q$, 'dono autoriza o destinatário oficial');
select is(pg_temp.official_block_codes(), '{}'::text[], 'campanha oficial válida passa pelos controles comuns');

select pg_temp.act_as('e8241000-0000-4000-8000-000000000002');
select pg_temp.expect_error($q$select public.eva_campaign_launch(
  'e8241000-0000-4000-8000-000000000051', 3, 'Membro tenta lançar oficial')$q$,
  'whatsapp_scope_admin_c_level_required');
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select lives_ok($q$select public.eva_campaign_launch('e8241000-0000-4000-8000-000000000051',
  (pg_temp.official_preview()->'optOut'->>'total')::integer, 'Piloto oficial aprovado pelo dono')$q$,
  'a mesma RPC lança a campanha oficial sem remover validações de dono e opt-out');
select is((select status::text from public.blast_campaigns
  where id = 'e8241000-0000-4000-8000-000000000051'), 'running', 'campanha oficial inicia');

-- O mesmo agente sem abertura nem chips segue bloqueado no ramo legado.
select pg_temp.act_as_maintenance();
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status)
values ('e8241000-0000-4000-8000-000000000052', 'e8241000-0000-4000-8000-000000000001',
  'e8241000-0000-4000-8000-000000000010', 'e8241000-0000-4000-8000-000000000033',
  'Legado sem chips', 'pending');
select ok(array['no_message', 'no_connected_chip'] <@ (
  select array_agg(c->>'code') from jsonb_array_elements(
    private.eva_campaign_launch_state('e8241000-0000-4000-8000-000000000052')->'checks') c
  where c->>'level' = 'block'), 'canal legado preserva exigência de abertura e chip conectado');

-- Aceite do MM: claim, recibo e teto proativo formam uma única gravação idempotente.
select ok(not has_function_privilege('authenticated',
  'public.eva_blast_official_record_queued(uuid,uuid,uuid,uuid,boolean)', 'execute'),
  'navegador não grava aceite nem consumo de teto');
select pg_temp.act_as('e8241000-0000-4000-8000-000000000001');
select throws_ok($q$select public.eva_blast_official_record_queued(
  'e8241000-0000-4000-8000-000000000201', 'e8241000-0000-4000-8000-000000000080',
  'e8241000-0000-4000-8000-000000000090', 'e8241000-0000-4000-8000-000000000024')$q$,
  '42501', 'service_role_required', 'mesmo dono não se passa pelo worker');
select pg_temp.act_as_maintenance();
update public.blast_contacts set status = 'processing', claimed_at = now(),
  claim_token = 'e8241000-0000-4000-8000-000000000080'
 where id = 'e8241000-0000-4000-8000-000000000201';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true);
select is(public.eva_blast_official_record_queued(
  'e8241000-0000-4000-8000-000000000201', 'e8241000-0000-4000-8000-000000000081',
  'e8241000-0000-4000-8000-000000000090', 'e8241000-0000-4000-8000-000000000024'), false,
  'worker que perdeu o claim não grava o aceite');
select throws_ok($q$select public.eva_blast_official_record_queued(
  'e8241000-0000-4000-8000-000000000201', 'e8241000-0000-4000-8000-000000000080',
  'e8241000-0000-4000-8000-000000000090', 'e8241000-0000-4000-8000-000000000021')$q$,
  '42501', 'official_number_empresa_mismatch', 'recibo exige número oficial da empresa');
select is(public.eva_blast_official_record_queued(
  'e8241000-0000-4000-8000-000000000201', 'e8241000-0000-4000-8000-000000000080',
  'e8241000-0000-4000-8000-000000000090', 'e8241000-0000-4000-8000-000000000024', true), true,
  'worker certo grava recibo e consumo proativo');
select is(public.eva_blast_official_record_status(
  'e8241000-0000-4000-8000-000000000090', 'delivered'), 1, 'recibo pode avançar antes da repetição');
select is(public.eva_blast_official_record_queued(
  'e8241000-0000-4000-8000-000000000201', 'e8241000-0000-4000-8000-000000000080',
  'e8241000-0000-4000-8000-000000000090', 'e8241000-0000-4000-8000-000000000024', true), true,
  'repetição do mesmo aceite é idempotente');
select is((select official_status from public.blast_contacts
  where id = 'e8241000-0000-4000-8000-000000000201'), 'delivered', 'repetição não regride a entrega para queued');
select is((select count(*)::integer from private.eva_contact_proactive_log
  where empresa_id = 'e8241000-0000-4000-8000-000000000010' and channel = 'whatsapp' and source = 'blast'
    and destination_hash = private.eva_contact_destination_hash('whatsapp', '5541988760201') and would_block),
  1, 'aceite repetido consome o teto exatamente uma vez');
select throws_ok($q$select public.eva_blast_official_record_queued(
  'e8241000-0000-4000-8000-000000000201', 'e8241000-0000-4000-8000-000000000080',
  'e8241000-0000-4000-8000-000000000091', 'e8241000-0000-4000-8000-000000000024')$q$,
  '22023', 'official_receipt_conflict', 'outro messageId não substitui o recibo já gravado');

select * from finish();
rollback;
