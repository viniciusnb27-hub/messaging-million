-- Included inside the synthetic transaction in eva-voice-continuous-activation.sql.
-- The schema-only fixture omits original baseline ACLs; restore only the
-- read grants used by the existing conversation RLS policies for this test.
grant select on public.agents,public.devices,public.user_roles,public.conversations,public.messages to authenticated;
-- The conversation tenant policy resolves an active profile and active company
-- membership in addition to the existing agent/device ownership fixture.
insert into public.profiles(id,name,email,active) values
 ('10000000-0000-4000-8000-000000000001','Voice fixture owner','voice-owner@example.invalid',true),
 ('10000000-0000-4000-8000-000000000002','Voice fixture nonowner','voice-nonowner@example.invalid',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','admin',true);
update public.conversations set contact_number='5511999990001' where id='50000000-0000-4000-8000-000000000001';
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('30000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000002','Other company fixture','receptive','active');
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number) values
 ('50000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000004',
 '40000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','5511999990002');
insert into public.blast_campaigns(id,agent_id,user_id,empresa_id,name,status) values
 ('70000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001','Preserved paused campaign','paused');
insert into public.blast_contacts(id,campaign_id,phone,status,sent_device_id,sent_at) values
 ('80000000-0000-4000-8000-000000000001','70000000-0000-4000-8000-000000000001','5511999990001','sent',
 '40000000-0000-4000-8000-000000000003',now()-interval '2 days');
-- This inbound has no job before archival, so a late enqueue would otherwise
-- be valid and runnable unless the archive guards reject it.
insert into public.messages(id,conversation_id,role,content) values
 ('60000000-0000-4000-8000-000000000003','50000000-0000-4000-8000-000000000001','user','Synthetic late enqueue candidate');
create function pg_temp.reset_history(p_count integer default 1,p_actor uuid default '10000000-0000-4000-8000-000000000001')
returns jsonb language sql as $$ select public.eva_conversation_history_reset_for_actor(p_actor,
 '20000000-0000-4000-8000-000000000001',p_count,3,'history-reset-fixture-0001','Synthetic approved recoverable reset'); $$;
select pg_temp.expect_error($q$select pg_temp.reset_history(1,'10000000-0000-4000-8000-000000000002')$q$,'c_level_service_required');
select pg_temp.expect_error($q$select pg_temp.reset_history(2)$q$,'snapshot_changed');
update public.agent_message_jobs set status='processing' where incoming_message_id='60000000-0000-4000-8000-000000000002';
select pg_temp.expect_error($q$select pg_temp.reset_history()$q$,'inflight_delivery_requires_reconciliation');
update public.agent_message_jobs set status='pending' where incoming_message_id='60000000-0000-4000-8000-000000000002';
create temp table reset_receipt as select pg_temp.reset_history() as receipt;
select pg_temp.reset_history()->>'replayed' as reset_replay;
do $$ begin
 if (select count(*) from public.conversations where empresa_id='20000000-0000-4000-8000-000000000001' and archived_at is null)<>0
 or (select count(*) from public.messages)<>3
 or (select count(*) from private.eva_conversation_reset_items)<>1
 or (select count(*) from public.conversations where empresa_id='20000000-0000-4000-8000-000000000002' and archived_at is null)<>1 then
   raise exception 'Reset lost data, failed isolation or did not archive'; end if;
 if exists(select 1 from public.agent_message_jobs where status in ('pending','processing')) then
   raise exception 'Old pending jobs remain runnable'; end if;
 if (select status from public.blast_campaigns where id='70000000-0000-4000-8000-000000000001')<>'paused'
 or (select count(*) from public.blast_contacts)<>1 then raise exception 'Campaign data changed'; end if;
 -- Since 20260909103000 the fallback is the receptive agent of the chip's
 -- product; this fixture assigns no product, so no agent is chosen at all.
 if (select route_reason from public.resolve_inbound_route('40000000-0000-4000-8000-000000000003','+55 (11) 99999-0001'))<>'inactive_conversation_no_product_agent' then
   raise exception 'Archived history or old campaign reused: %',
    (select route_reason from public.resolve_inbound_route('40000000-0000-4000-8000-000000000003','+55 (11) 99999-0001')); end if;
end; $$;
select pg_temp.expect_error($q$update public.conversations set status='active',agent_paused=false where id='50000000-0000-4000-8000-000000000001'$q$,'conversations_archive_closed_check');
select pg_temp.expect_error($q$insert into public.messages(conversation_id,role,content) values('50000000-0000-4000-8000-000000000001','user','Must not append to archive')$q$,'conversation_history_archived');
select pg_temp.expect_error($q$insert into public.agent_message_jobs(incoming_message_id,conversation_id,agent_id,device_id,route_kind) values
 ('60000000-0000-4000-8000-000000000003','50000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000003','spontaneous_inbound')$q$,'conversation_history_archived');
select pg_temp.expect_error($q$insert into private.eva_voice_transcription_jobs(empresa_id,device_id,idempotency_key_hash,mime_type,byte_length,incoming_message_id,conversation_id,agent_id) values
 ('20000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000003',repeat('a',64),'audio/ogg',1,
  '60000000-0000-4000-8000-000000000003','50000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001')$q$,'conversation_history_archived');
do $$ begin
 if has_function_privilege('anon','public.eva_conversation_history_reset_for_actor(uuid,uuid,integer,integer,text,text)','EXECUTE')
 or has_function_privilege('authenticated','public.eva_conversation_history_reset_for_actor(uuid,uuid,integer,integer,text,text)','EXECUTE')
 or has_function_privilege('anon','public.eva_conversation_history_restore_for_actor(uuid,uuid,text,text)','EXECUTE')
 or has_function_privilege('authenticated','public.eva_conversation_history_restore_for_actor(uuid,uuid,text,text)','EXECUTE') then
  raise exception 'History reset or restore is publicly executable'; end if;
end; $$;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;
do $$ begin
 if exists(select 1 from public.conversations where id='50000000-0000-4000-8000-000000000001')
 or exists(select 1 from public.messages where conversation_id='50000000-0000-4000-8000-000000000001')
 or public.eva_conversation_human_send_allowed('50000000-0000-4000-8000-000000000001') then
   raise exception 'Archived data remains visible or sendable by authenticated user'; end if;
end; $$;
reset role;
select set_config('request.jwt.claim.role','service_role',true);
select pg_temp.expect_error($q$select public.eva_conversation_history_restore_for_actor('10000000-0000-4000-8000-000000000002',
 (select (receipt->>'commandId')::uuid from reset_receipt),'history-restore-nonowner-0001','Synthetic denied restore')$q$,'history_restore_c_level_service_required');
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number) values
 ('50000000-0000-4000-8000-000000000003','30000000-0000-4000-8000-000000000001',
 '40000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','5511999990001');
select pg_temp.expect_error($q$select public.eva_conversation_history_restore_for_actor('10000000-0000-4000-8000-000000000001',
 (select (receipt->>'commandId')::uuid from reset_receipt),'history-restore-fixture-0001','Synthetic approved restore')$q$,'new_conversation_conflict');
delete from public.conversations where id='50000000-0000-4000-8000-000000000003';
select public.eva_conversation_history_restore_for_actor('10000000-0000-4000-8000-000000000001',
 (select (receipt->>'commandId')::uuid from reset_receipt),'history-restore-fixture-0001','Synthetic approved restore');
select public.eva_conversation_history_restore_for_actor('10000000-0000-4000-8000-000000000001',
 (select (receipt->>'commandId')::uuid from reset_receipt),'history-restore-fixture-0001','Synthetic approved restore')->>'replayed' as restore_replay;
do $$ begin
 if (select count(*) from public.conversations where empresa_id='20000000-0000-4000-8000-000000000001' and archived_at is null)<>1
 or (select count(*) from public.messages)<>3
 or exists(select 1 from public.agent_message_jobs where status in ('pending','processing'))
 or (select status from public.agent_message_jobs where incoming_message_id='60000000-0000-4000-8000-000000000002')<>'cancelled' then
  raise exception 'Restore lost data or rearmed an old job'; end if;
 if (select count(*) from public.eva_commands where command_type='conversation.history.reset')<>1
 or (select count(*) from public.eva_commands where command_type='conversation.history.restore')<>1 then
  raise exception 'Reset/restore receipt duplicated'; end if;
end; $$;
select 'CONVERSATION_RECOVERABLE_RESET_SQL_PASS' as result;
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;
do $$ begin
 if (select count(*) from public.conversations where id='50000000-0000-4000-8000-000000000001')<>1
 or (select count(*) from public.messages where conversation_id='50000000-0000-4000-8000-000000000001')<>3 then
  raise exception 'Restored history is not visible to its authorized owner'; end if;
end; $$;
reset role;
