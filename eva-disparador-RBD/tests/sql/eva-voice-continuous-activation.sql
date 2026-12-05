-- Run against an isolated, empty full-schema fixture, never a real-data lab.
-- All synthetic rows are rolled back. Existing dispatch/tenancy triggers stay on.
\set ON_ERROR_STOP on
begin;
insert into auth.users(id, email) values
 ('10000000-0000-4000-8000-000000000001','voice-owner@example.invalid'),
 ('10000000-0000-4000-8000-000000000002','voice-nonowner@example.invalid');
insert into public.user_roles(user_id,role) values ('10000000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values (true,'10000000-0000-4000-8000-000000000001','Synthetic isolated test owner');
insert into public.crm_empresas(id,name,slug) values
 ('20000000-0000-4000-8000-000000000001','Voice fixture','voice-fixture'),
 ('20000000-0000-4000-8000-000000000002','Other fixture','voice-other');
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('30000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','Receptive fixture','receptive','active'),
 ('30000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','Prospecting fixture','prospecting','active'),
 ('30000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','Other receptive','receptive','active');
insert into public.devices(id,user_id,name,instance_name,provider,status) select
 ('40000000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid,
 '10000000-0000-4000-8000-000000000001','Voice fixture '||n,'voicefixture'||n,
 'uazapi',case when n=5 then 'disconnected' else 'connected' end::public.device_status
 from generate_series(1,5) n;
insert into public.device_empresa_assignments(device_id,empresa_id)
select id,case when instance_name='voicefixture4' then '20000000-0000-4000-8000-000000000002'::uuid
 else '20000000-0000-4000-8000-000000000001'::uuid end from public.devices;
insert into private.eva_external_effect_controls(effect,mode,global_allowed) values
 ('whatsapp_agent_reply','allowlist',false),('whatsapp','allowlist',false),('email','disabled',false)
 on conflict(effect) do update set mode=excluded.mode,global_allowed=excluded.global_allowed;
insert into private.eva_external_effect_empresa_allowlist(effect,empresa_id,reason)
values ('whatsapp_agent_reply','20000000-0000-4000-8000-000000000001','Synthetic test approval');
insert into private.eva_feature_flag_defaults(flag_key,enabled,config) values
 ('eva.voice_transcription',false,'{}'),('eva.voice_reply',false,'{}') on conflict(flag_key) do nothing;
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled,config) values
 ('20000000-0000-4000-8000-000000000001','eva.voice_transcription',true,'{}'),
 ('20000000-0000-4000-8000-000000000001','eva.voice_reply',true,
 '{"mode":"mirror_inbound","voice_id":"fixture-approved-voice","device_ids":["40000000-0000-4000-8000-000000000001"],"max_text_chars":1200}');
insert into public.agent_devices(agent_id,device_id,weight,daily_limit,lifecycle) values
 ('30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001',2,17,'active'),
 ('30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000003',3,25,'draining'),
 ('30000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000003',4,31,'active');
insert into private.eva_whatsapp_agent_reply_scopes(empresa_id,device_id,agent_id,route_kind,
 active,starts_at,expires_at,max_attempts,used_attempts,reason) values
 ('20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001','spontaneous_inbound',true,now(),now()+interval '20 days',1000,51,'Existing scope preserved');
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number) values
 ('50000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',
 '40000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','5500000000001');
insert into public.messages(id,conversation_id,role,content) values
 ('60000000-0000-4000-8000-000000000001','50000000-0000-4000-8000-000000000001','user','Synthetic old inbound'),
 ('60000000-0000-4000-8000-000000000002','50000000-0000-4000-8000-000000000001','user','Synthetic fresh inbound');
insert into public.agent_message_jobs(incoming_message_id,conversation_id,agent_id,device_id,route_kind,created_at)
select id,conversation_id,'30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000003',
 'spontaneous_inbound',case when id='60000000-0000-4000-8000-000000000001' then now()-interval '3 days' else now() end
from public.messages where conversation_id='50000000-0000-4000-8000-000000000001';

create function pg_temp.activate(p_devices uuid[],p_key text default 'voice-test-positive-0001',
 p_actor uuid default '10000000-0000-4000-8000-000000000001',
 p_agent uuid default '30000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select public.eva_voice_continuous_activate_for_actor(p_actor,
 '20000000-0000-4000-8000-000000000001',p_agent,p_devices,
 transaction_timestamp()+interval '30 days',p_key,'Synthetic approved voice activation'); $$;
create function pg_temp.expect_error(p_sql text,p_message text) returns void language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%'||p_message||'%' then raise; end if;
    return;
  end;
  raise exception 'Expected denial did not occur: %',p_message;
end; $$;
select set_config('request.jwt.claim.role','anon',true);
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000001']::uuid[])$q$,'service_role_required');
select set_config('request.jwt.claim.role','service_role',true);
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000001']::uuid[],'nonowner-test-00001','10000000-0000-4000-8000-000000000002')$q$,'c_level_required');
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000004']::uuid[])$q$,'device_not_eligible');
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000005']::uuid[])$q$,'device_not_eligible');
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001']::uuid[])$q$,'duplicate_device');
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000001']::uuid[],'prospecting-test-00001','10000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000002')$q$,'active_receptive_agent_required');
update public.agents set status='inactive' where id='30000000-0000-4000-8000-000000000001';
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000001']::uuid[])$q$,'active_receptive_agent_required');
update public.agents set status='active' where id='30000000-0000-4000-8000-000000000001';
update public.devices set provider='evolution' where id='40000000-0000-4000-8000-000000000002';
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000002']::uuid[])$q$,'device_not_eligible');
update public.devices set provider='uazapi' where id='40000000-0000-4000-8000-000000000002';
insert into public.agent_devices(agent_id,device_id,weight,daily_limit,lifecycle)
values ('30000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000002',1,20,'active');
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000002']::uuid[])$q$,'binding_conflict');
update public.agent_devices set lifecycle='draining' where agent_id='30000000-0000-4000-8000-000000000003';
update private.eva_external_effect_controls set mode='disabled' where effect='whatsapp_agent_reply';
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000001']::uuid[])$q$,'reply_effect_disabled');
update private.eva_external_effect_controls set mode='allowlist' where effect='whatsapp_agent_reply';
update private.eva_whatsapp_agent_reply_scopes set used_attempts=1000;
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000001']::uuid[])$q$,'existing_scope_requires_review');
update private.eva_whatsapp_agent_reply_scopes set used_attempts=51;

create temp table voice_receipts as select pg_temp.activate(array[
 '40000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000002',
 '40000000-0000-4000-8000-000000000003']::uuid[]) as receipt;
insert into voice_receipts select pg_temp.activate(array[
 '40000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000002',
 '40000000-0000-4000-8000-000000000001']::uuid[]);
select pg_temp.expect_error($q$select pg_temp.activate(array['40000000-0000-4000-8000-000000000001']::uuid[])$q$,'idempotency_conflict');
do $$ begin
 if (select count(*) from public.eva_commands)<>1
 or (select count(*) from public.eva_event_ledger where event_type='VOICE_CONTINUOUS_ACTIVATED')<>1
 or (select count(*) from private.eva_whatsapp_agent_reply_scopes)<>3
 or (select count(*) from voice_receipts where (receipt->>'replayed')::boolean)<>1 then
   raise exception 'Replay duplicated command, scope or event'; end if;
 if (select used_attempts from private.eva_whatsapp_agent_reply_scopes where device_id='40000000-0000-4000-8000-000000000001')<>51 then
   raise exception 'Scope budget reset'; end if;
 if (select count(*) from public.agent_devices where agent_id='30000000-0000-4000-8000-000000000001' and lifecycle='active')<>3 then
   raise exception 'Bindings not active'; end if;
 if not exists(select 1 from public.agent_devices where agent_id='30000000-0000-4000-8000-000000000001'
   and device_id='40000000-0000-4000-8000-000000000003' and weight=3 and daily_limit=25)
 or not exists(select 1 from public.agent_devices where agent_id='30000000-0000-4000-8000-000000000002'
   and lifecycle='active' and weight=4 and daily_limit=31) then raise exception 'Existing limits or prospecting changed'; end if;
 if exists(select 1 from private.eva_external_effect_controls where global_allowed)
 or (select mode from private.eva_external_effect_controls where effect='email')<>'disabled' then
   raise exception 'Unapproved global effect'; end if;
 if (select config->>'max_text_chars' from private.eva_feature_flag_overrides where flag_key='eva.voice_reply')<>'600'
 or not (public.eva_voice_reply_resolve('20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000002')->>'enabled')::boolean then
   raise exception 'Economical voice configuration missing'; end if;
 if has_function_privilege('anon','public.eva_voice_continuous_activate_for_actor(uuid,uuid,uuid,uuid[],timestamptz,text,text)','EXECUTE')
 or has_function_privilege('authenticated','public.eva_voice_continuous_activate_for_actor(uuid,uuid,uuid,uuid[],timestamptz,text,text)','EXECUTE') then
   raise exception 'Public activation exposure'; end if;
 if (select status from public.agent_message_jobs where incoming_message_id='60000000-0000-4000-8000-000000000001')<>'cancelled'
 or (select status from public.agent_message_jobs where incoming_message_id='60000000-0000-4000-8000-000000000002')<>'pending'
 or (select jsonb_array_length(result->'staleInboundJobsCancelled') from public.eva_commands)<>1 then
   raise exception 'Stale job scope or audit incorrect'; end if;
end; $$;
set local role service_role;
select public.eva_voice_continuous_activate_for_actor(
 '10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001',array[
 '40000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000003']::uuid[],
 transaction_timestamp()+interval '30 days','voice-test-positive-0001','Synthetic approved voice activation')->>'replayed' as service_replay;
reset role;
select 'VOICE_CONTINUOUS_ACTIVATION_SQL_PASS' as result;
\ir eva-conversation-recoverable-reset.sql
rollback;
