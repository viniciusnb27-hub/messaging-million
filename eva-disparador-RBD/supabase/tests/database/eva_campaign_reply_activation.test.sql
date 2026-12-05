-- Only an isolated empty full-schema fixture; all data is synthetic and rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
-- Production's legacy conversation lineage predates the replayable migration
-- baseline. Reproduce that established contract only inside this rolled-back
-- fixture; never rely on manual preparation of a persistent local database.
alter table public.conversations
  add column if not exists campaign_id uuid references public.blast_campaigns(id),
  add column if not exists blast_contact_id uuid references public.blast_contacts(id);
insert into auth.users(id,email) values
 ('10000000-0000-4000-8000-000000000001','campaign-owner@example.invalid'),
 ('10000000-0000-4000-8000-000000000002','campaign-other@example.invalid');
insert into public.profiles(id,active) values ('10000000-0000-4000-8000-000000000001',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('10000000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values (true,'10000000-0000-4000-8000-000000000001','Synthetic isolated campaign owner');
insert into public.crm_empresas(id,name,slug) values
 ('20000000-0000-4000-8000-000000000001','Campaign fixture','campaign-fixture');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('30000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001','Campaign agent','prospecting','active');
insert into public.devices(id,user_id,name,instance_name,provider,status) values
 ('40000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001',
 'Campaign device','campaignfixture','uazapi','connected');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001');
insert into private.eva_external_effect_controls(effect,mode,global_allowed)
values ('whatsapp_agent_reply','allowlist',false)
on conflict(effect) do update set mode=excluded.mode,global_allowed=excluded.global_allowed;
insert into private.eva_external_effect_empresa_allowlist(effect,empresa_id,reason)
values ('whatsapp_agent_reply','20000000-0000-4000-8000-000000000001','Synthetic campaign approval');
insert into public.blast_campaigns(id,user_id,empresa_id,agent_id,device_id,name,status,channel) values
 ('50000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',
 '40000000-0000-4000-8000-000000000001','Synthetic completed campaign','completed','whatsapp');
insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id)
select ('60000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
 '50000000-0000-4000-8000-000000000001','551199900000'||n,'sent',
 '40000000-0000-4000-8000-000000000001' from generate_series(1,7) n;
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,campaign_id,blast_contact_id) values
 ('70000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',
 '40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',
 '5511999000001','50000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000001');
insert into public.messages(id,conversation_id,role,content,created_at) values
 ('80000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001',
 'user','Synthetic inbound before activation',now()-interval '10 minutes');
select public.enqueue_agent_message_job('80000000-0000-4000-8000-000000000001',
 '70000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',
 '40000000-0000-4000-8000-000000000001');
create temp table campaign_before as select to_jsonb(c) row from public.conversations c;
create temp table message_before as select to_jsonb(m) row from public.messages m;
create temp table jobs_before as select to_jsonb(j) row from public.agent_message_jobs j;
create function pg_temp.activate(p_key text default 'campaign-test-positive-0001',
 p_actor uuid default '10000000-0000-4000-8000-000000000001',p_attempts integer default 70,
 p_ttl interval default interval '24 hours',p_count integer default 7) returns jsonb language sql as $$
 select public.eva_campaign_reply_activate_for_actor(p_actor,'20000000-0000-4000-8000-000000000001',
 '50000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001',transaction_timestamp()+p_ttl,p_attempts,p_count,
 p_key,'Synthetic approved reactive campaign'); $$;
create function pg_temp.expect_error(p_sql text,p_message text) returns text language plpgsql as $$
begin
 begin execute p_sql;
 exception when others then
  if sqlerrm not like '%'||p_message||'%' then raise; end if;
  return extensions.pass('Denied: ' || p_message);
 end;
 raise exception 'Expected denial did not occur: %',p_message;
end; $$;
select set_config('request.jwt.claim.role','anon',true);
select pg_temp.expect_error('select pg_temp.activate()','service_role_required');
select set_config('request.jwt.claim.role','service_role',true);
select pg_temp.expect_error($q$select pg_temp.activate(p_actor=>'10000000-0000-4000-8000-000000000002')$q$,'owner_required');
select pg_temp.expect_error($q$select pg_temp.activate(p_attempts=>71)$q$,'invalid_request');
select pg_temp.expect_error($q$select pg_temp.activate(p_ttl=>interval '25 hours')$q$,'invalid_expiration');
select pg_temp.expect_error($q$select pg_temp.activate(p_count=>6)$q$,'contact_scope_mismatch');
update public.profiles set active=false where id='10000000-0000-4000-8000-000000000001';
select pg_temp.expect_error('select pg_temp.activate()','owner_required');
update public.profiles set active=true where id='10000000-0000-4000-8000-000000000001';
update public.agents set status='inactive' where id='30000000-0000-4000-8000-000000000001';
select pg_temp.expect_error('select pg_temp.activate()','agent_not_eligible');
update public.agents set status='active' where id='30000000-0000-4000-8000-000000000001';
update public.devices set status='disconnected' where id='40000000-0000-4000-8000-000000000001';
select pg_temp.expect_error('select pg_temp.activate()','device_not_eligible');
update public.devices set status='connected' where id='40000000-0000-4000-8000-000000000001';
update public.blast_campaigns set status='paused' where id='50000000-0000-4000-8000-000000000001';
select pg_temp.expect_error('select pg_temp.activate()','campaign_not_eligible');
update public.blast_campaigns set status='completed' where id='50000000-0000-4000-8000-000000000001';
update private.eva_external_effect_controls set mode='disabled' where effect='whatsapp_agent_reply';
select pg_temp.expect_error('select pg_temp.activate()','effect_disabled');
update private.eva_external_effect_controls set mode='allowlist' where effect='whatsapp_agent_reply';
create temp table receipts as select pg_temp.activate() receipt;
update private.eva_whatsapp_agent_reply_scopes set used_attempts=3;
insert into receipts select pg_temp.activate();
select pg_temp.expect_error($q$select pg_temp.activate(p_attempts=>69)$q$,'idempotency_conflict');
select pg_temp.expect_error($q$select pg_temp.activate(p_key=>'campaign-' || 'second-key-0001')$q$,'existing_scope_requires_review');
do $$ begin
 if (select count(*) from public.eva_commands where command_type='campaign.reply.activate')<>1
 or (select count(*) from public.eva_event_ledger where event_type='CAMPAIGN_REPLY_ACTIVATED')<>1
 or (select count(*) from receipts where (receipt->>'replayed')::boolean)<>1
 or (select used_attempts from private.eva_whatsapp_agent_reply_scopes)<>3 then
  raise exception 'Replay changed budget or audit'; end if;
 if exists((select to_jsonb(c) from public.conversations c except select row from campaign_before)
 union all (select to_jsonb(m) from public.messages m except select row from message_before)
 union all (select to_jsonb(j) from public.agent_message_jobs j except select row from jobs_before)) then
  raise exception 'Activation modified history or pending job'; end if;
 if has_function_privilege('anon','public.eva_campaign_reply_activate_for_actor(uuid,uuid,uuid,uuid,uuid,timestamptz,integer,integer,text,text)','EXECUTE')
 or has_function_privilege('authenticated','public.eva_campaign_reply_activate_for_actor(uuid,uuid,uuid,uuid,uuid,timestamptz,integer,integer,text,text)','EXECUTE') then
  raise exception 'Unprivileged execute exposed'; end if;
 if (select count(*) from public.claim_agent_message_jobs(1,gen_random_uuid()))<>1 then
  raise exception 'Fresh existing inbound was not claimable'; end if;
end; $$;
insert into private.eva_whatsapp_agent_reply_scope_reservations(
 scope_id,idempotency_key,conversation_id,device_id,agent_id,destination_hash)
select id,'campaign-valid-contact-test','70000000-0000-4000-8000-000000000001',device_id,agent_id,
 approved_destination_hashes->>'60000000-0000-4000-8000-000000000001'
from private.eva_whatsapp_agent_reply_scopes;
-- A later contact cannot use the original campaign authorization.
insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id) values
 ('60000000-0000-4000-8000-000000000008','50000000-0000-4000-8000-000000000001',
 '5511999000008','sent','40000000-0000-4000-8000-000000000001');
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,campaign_id,blast_contact_id) values
 ('70000000-0000-4000-8000-000000000008','30000000-0000-4000-8000-000000000001',
 '40000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',
 '5511999000008','50000000-0000-4000-8000-000000000001','60000000-0000-4000-8000-000000000008');
select pg_temp.expect_error($q$insert into private.eva_whatsapp_agent_reply_scope_reservations(
 scope_id,idempotency_key,conversation_id,device_id,agent_id,destination_hash)
 select id,'campaign-extra-contact-test','70000000-0000-4000-8000-000000000008',device_id,agent_id,repeat('0',64)
 from private.eva_whatsapp_agent_reply_scopes$q$,'contact_not_authorized');
select pg_temp.expect_error($q$insert into private.eva_whatsapp_agent_reply_scope_reservations(
 scope_id,idempotency_key,conversation_id,device_id,agent_id,destination_hash)
 select id,'campaign-phone-change-test','70000000-0000-4000-8000-000000000001',device_id,agent_id,repeat('0',64)
 from private.eva_whatsapp_agent_reply_scopes$q$,'contact_not_authorized');
select extensions.pass('Activation preserves history, receipts, budget and claims fresh existing inbound');
select * from extensions.finish();
rollback;
