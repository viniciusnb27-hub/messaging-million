-- A message from someone who once received a campaign is a campaign reply only
-- while the campaign can still be answered: campaign not cancelled/revoked, its
-- agent actively bound to the chip and a live campaign reply scope. Otherwise it
-- goes to the chip's receptive agent, and an open conversation still tied to the
-- dead campaign moves to that agent with its history. A stuck campaign_reply job
-- is rerouted by the same resolver. All fixtures are synthetic and rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Colunas de campanha que existem em produção e não no histórico do repositório.
alter table public.conversations
  add column if not exists campaign_id uuid,
  add column if not exists blast_contact_id uuid;

insert into auth.users(id,email) values
 ('d7000000-0000-4000-8000-000000000001','stale-campaign-owner@example.invalid');
insert into public.profiles(id,name,active) values
 ('d7000000-0000-4000-8000-000000000001','Stale campaign owner',true)
on conflict (id) do update set active=true;
insert into public.crm_empresas(id,name,slug) values
 ('d7100000-0000-4000-8000-000000000001','Stale campaign fixture','stale-campaign-fixture');
insert into public.crm_empresa_members(empresa_id,user_id,role) values
 ('d7100000-0000-4000-8000-000000000001','d7000000-0000-4000-8000-000000000001','admin')
on conflict (empresa_id,user_id) do update set active=true;
insert into public.pipelines(id,name,owner_id,position,empresa_id,product_key) values
 ('d7150000-0000-4000-8000-000000000001','Stale campaign MobiMedical','d7000000-0000-4000-8000-000000000001',
  0,'d7100000-0000-4000-8000-000000000001','MOBIMEDICAL');
insert into public.devices(id,user_id,name,instance_name,provider,status) values
 ('d7300000-0000-4000-8000-000000000001','d7000000-0000-4000-8000-000000000001',
  'Stale campaign chip','stalecampaignchip1','uazapi','connected');
insert into public.device_empresa_assignments(device_id,empresa_id,product_key) values
 ('d7300000-0000-4000-8000-000000000001','d7100000-0000-4000-8000-000000000001','MOBIMEDICAL');
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_pipeline_id) values
 ('d7200000-0000-4000-8000-0000000000a1','d7000000-0000-4000-8000-000000000001',
  'd7100000-0000-4000-8000-000000000001','Prospecção antiga','prospecting','active',
  'd7150000-0000-4000-8000-000000000001'),
 ('d7200000-0000-4000-8000-0000000000a2','d7000000-0000-4000-8000-000000000001',
  'd7100000-0000-4000-8000-000000000001','SPIN receptivo','receptive','active',
  'd7150000-0000-4000-8000-000000000001');
insert into public.agent_devices(agent_id,device_id,lifecycle) values
 ('d7200000-0000-4000-8000-0000000000a1','d7300000-0000-4000-8000-000000000001','active'),
 ('d7200000-0000-4000-8000-0000000000a2','d7300000-0000-4000-8000-000000000001','active');
insert into public.blast_campaigns(id,agent_id,user_id,empresa_id,name,status,approval_status) values
 ('d7400000-0000-4000-8000-000000000001','d7200000-0000-4000-8000-0000000000a1',
  'd7000000-0000-4000-8000-000000000001','d7100000-0000-4000-8000-000000000001',
  'Campanha antiga','completed','approved');
insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id,sent_at) values
 ('d7500000-0000-4000-8000-000000000001','d7400000-0000-4000-8000-000000000001','5541988770001','sent',
  'd7300000-0000-4000-8000-000000000001',now()-interval '2 days'),
 ('d7500000-0000-4000-8000-000000000002','d7400000-0000-4000-8000-000000000001','5541988770002','sent',
  'd7300000-0000-4000-8000-000000000001',now()-interval '2 days'),
 ('d7500000-0000-4000-8000-000000000003','d7400000-0000-4000-8000-000000000001','5541988770003','replied',
  'd7300000-0000-4000-8000-000000000001',now()-interval '2 days'),
 ('d7500000-0000-4000-8000-000000000005','d7400000-0000-4000-8000-000000000001','5541988770005','sent',
  'd7300000-0000-4000-8000-000000000001',now()-interval '30 days');
insert into private.eva_whatsapp_agent_reply_scopes(id,empresa_id,device_id,agent_id,route_kind,campaign_id,
  active,starts_at,expires_at,max_attempts,reason) values
 ('d7600000-0000-4000-8000-000000000001','d7100000-0000-4000-8000-000000000001',
  'd7300000-0000-4000-8000-000000000001','d7200000-0000-4000-8000-0000000000a1','campaign_reply',
  'd7400000-0000-4000-8000-000000000001',true,now()-interval '1 day',now()+interval '1 day',10,
  'Synthetic stale campaign scope');

create function pg_temp.route(p_phone text) returns text language sql as $$
 select concat_ws('|', r.conversation_id::text, r.agent_id::text, r.route_reason)
   from public.resolve_inbound_route('d7300000-0000-4000-8000-000000000001', p_phone) r $$;
create function pg_temp.expire_scope() returns void language sql as $$
 update private.eva_whatsapp_agent_reply_scopes
    set starts_at = now()-interval '40 days', expires_at = now()-interval '30 days'
  where id = 'd7600000-0000-4000-8000-000000000001' $$;
create function pg_temp.renew_scope() returns void language sql as $$
 update private.eva_whatsapp_agent_reply_scopes
    set starts_at = now()-interval '1 day', expires_at = now()+interval '1 day'
  where id = 'd7600000-0000-4000-8000-000000000001' $$;

-- ── 1. New message, no open conversation ─────────────────────────────────────────────────
select extensions.is(pg_temp.route('5541988770001'),
 'd7200000-0000-4000-8000-0000000000a1|blast',
 'campaign in force, bound agent and live scope: campaign reply');

select pg_temp.expire_scope();
select extensions.is(pg_temp.route('5541988770001'),
 'd7200000-0000-4000-8000-0000000000a2|spontaneous_receptive_product_fallback',
 'expired reply scope: the chip''s receptive agent answers');
select pg_temp.renew_scope();

update private.eva_whatsapp_agent_reply_scopes set active = false
 where id = 'd7600000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.route('5541988770001'),
 'd7200000-0000-4000-8000-0000000000a2|spontaneous_receptive_product_fallback',
 'inactive reply scope: the chip''s receptive agent answers');
update private.eva_whatsapp_agent_reply_scopes set active = true
 where id = 'd7600000-0000-4000-8000-000000000001';

update private.eva_whatsapp_agent_reply_scopes set used_attempts = max_attempts
 where id = 'd7600000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.route('5541988770001'),
 'd7200000-0000-4000-8000-0000000000a2|spontaneous_receptive_product_fallback',
 'exhausted reply scope: the chip''s receptive agent answers');
update private.eva_whatsapp_agent_reply_scopes set used_attempts = 0
 where id = 'd7600000-0000-4000-8000-000000000001';

update public.agent_devices set lifecycle = 'draining'
 where agent_id = 'd7200000-0000-4000-8000-0000000000a1';
select extensions.is(pg_temp.route('5541988770001'),
 'd7200000-0000-4000-8000-0000000000a2|spontaneous_receptive_product_fallback',
 'campaign agent draining on the chip: the receptive agent answers');
update public.agent_devices set lifecycle = 'active'
 where agent_id = 'd7200000-0000-4000-8000-0000000000a1';

-- public.campaign_status has no 'cancelled'/'draft' label (repo and production); a
-- campaign is stopped by revoking approval, covered below.
-- Approval workflow triggers (write guard + reviewer authorization) are outside this
-- routing test; switch them off only around the two synthetic approval flips.
alter table public.blast_campaigns disable trigger user;
update public.blast_campaigns set approval_status = 'revoked' where id = 'd7400000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.route('5541988770001'),
 'd7200000-0000-4000-8000-0000000000a2|spontaneous_receptive_product_fallback',
 'revoked campaign: the receptive agent answers');
update public.blast_campaigns set approval_status = 'approved' where id = 'd7400000-0000-4000-8000-000000000001';
alter table public.blast_campaigns enable trigger user;

select extensions.is(pg_temp.route('5541988770001'),
 'd7200000-0000-4000-8000-0000000000a1|blast',
 'restored campaign, binding and scope route back to the campaign');

-- 20261026190700: the send must be recent (7 days), even with a live scope.
select extensions.is(pg_temp.route('5541988770005'),
 'd7200000-0000-4000-8000-0000000000a2|spontaneous_receptive_product_fallback',
 'a campaign sent 30 days ago: the chip''s receptive agent answers');

-- ── 2. Open conversation still tied to the campaign, with a stuck job ───────────────────
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status,campaign_id,blast_contact_id) values
 ('d7700000-0000-4000-8000-000000000002','d7200000-0000-4000-8000-0000000000a1',
  'd7300000-0000-4000-8000-000000000001','d7100000-0000-4000-8000-000000000001','5541988770002','active',
  'd7400000-0000-4000-8000-000000000001','d7500000-0000-4000-8000-000000000002');
insert into public.messages(id,conversation_id,role,content) values
 ('d7800000-0000-4000-8000-000000000002','d7700000-0000-4000-8000-000000000002','user','Oi');
insert into public.agent_message_jobs(id,incoming_message_id,conversation_id,agent_id,device_id,route_kind,campaign_id) values
 ('d7900000-0000-4000-8000-000000000002','d7800000-0000-4000-8000-000000000002',
  'd7700000-0000-4000-8000-000000000002','d7200000-0000-4000-8000-0000000000a1',
  'd7300000-0000-4000-8000-000000000001','campaign_reply','d7400000-0000-4000-8000-000000000001');

select extensions.is(pg_temp.route('5541988770002'),
 'd7700000-0000-4000-8000-000000000002|d7200000-0000-4000-8000-0000000000a1|conversation',
 'a conversation whose campaign is still in force keeps the campaign agent');
select extensions.throws_ok(
 $$select private.eva_reroute_stale_campaign_reply_job('d7900000-0000-4000-8000-000000000002')$$,
 '55000', 'campaign_reply_still_eligible',
 'a job whose campaign is still in force is not rerouted');

select pg_temp.expire_scope();
select extensions.is(
 private.eva_reroute_stale_campaign_reply_job('d7900000-0000-4000-8000-000000000002')->>'toAgentId',
 'd7200000-0000-4000-8000-0000000000a2',
 'a stuck campaign_reply job of a dead campaign goes to the receptive agent');
select extensions.is(
 (select concat_ws('|', status, agent_id::text, route_kind, coalesce(campaign_id::text, 'none'))
    from public.agent_message_jobs where id = 'd7900000-0000-4000-8000-000000000002'),
 'pending|d7200000-0000-4000-8000-0000000000a2|spontaneous_inbound|none',
 'the rerouted job waits as spontaneous_inbound of the receptive agent');
select extensions.is(
 (select concat_ws('|', agent_id::text, coalesce(campaign_id::text, 'none'), coalesce(blast_contact_id::text, 'none'))
    from public.conversations where id = 'd7700000-0000-4000-8000-000000000002'),
 'd7200000-0000-4000-8000-0000000000a2|none|none',
 'the same conversation moves to the receptive agent without the campaign link');
select extensions.is(
 (select count(*)::int from public.messages where conversation_id = 'd7700000-0000-4000-8000-000000000002'),
 1, 'the conversation history stays in place');
select extensions.throws_ok(
 $$select private.eva_reroute_stale_campaign_reply_job('d7900000-0000-4000-8000-000000000002')$$,
 '55000', 'agent_message_job_not_reroutable',
 'a rerouted job cannot be rerouted twice');
select extensions.is(pg_temp.route('5541988770002'),
 'd7700000-0000-4000-8000-000000000002|d7200000-0000-4000-8000-0000000000a2|conversation',
 'the next message stays with the receptive agent in the same conversation');

-- ── 3. The resolver itself moves an open conversation of a dead campaign ────────────────
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status,campaign_id,blast_contact_id) values
 ('d7700000-0000-4000-8000-000000000003','d7200000-0000-4000-8000-0000000000a1',
  'd7300000-0000-4000-8000-000000000001','d7100000-0000-4000-8000-000000000001','5541988770003','active',
  'd7400000-0000-4000-8000-000000000001','d7500000-0000-4000-8000-000000000003');
select extensions.is(pg_temp.route('5541988770003'),
 'd7700000-0000-4000-8000-000000000003|d7200000-0000-4000-8000-0000000000a2|stale_campaign_reply_rehomed',
 'an open conversation of a dead campaign is handed to the receptive agent');
select extensions.is(
 (select agent_id::text || '|' || coalesce(campaign_id::text, 'none')
    from public.conversations where id = 'd7700000-0000-4000-8000-000000000003'),
 'd7200000-0000-4000-8000-0000000000a2|none',
 'the handed-over conversation no longer carries the campaign');

-- ── 4. A prospecting conversation without campaign link keeps its agent ─────────────────
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status) values
 ('d7700000-0000-4000-8000-000000000004','d7200000-0000-4000-8000-0000000000a1',
  'd7300000-0000-4000-8000-000000000001','d7100000-0000-4000-8000-000000000001','5541988770004','active');
select extensions.is(pg_temp.route('5541988770004'),
 'd7700000-0000-4000-8000-000000000004|d7200000-0000-4000-8000-0000000000a1|conversation',
 'a prospecting conversation without campaign link keeps its agent');

-- ── 5. Privileges ────────────────────────────────────────────────────────────────────────
select extensions.ok(
 not has_function_privilege('anon','private.eva_reroute_stale_campaign_reply_job(uuid)','EXECUTE')
 and not has_function_privilege('authenticated','private.eva_reroute_stale_campaign_reply_job(uuid)','EXECUTE')
 and not has_function_privilege('authenticated','private.eva_campaign_reply_route_eligible(uuid,uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','private.eva_inbound_rehome_stale_campaign_conversation(uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.resolve_inbound_route(uuid,text)','EXECUTE'),
 'the new routines stay closed to anon and authenticated');

select * from extensions.finish();
rollback;
