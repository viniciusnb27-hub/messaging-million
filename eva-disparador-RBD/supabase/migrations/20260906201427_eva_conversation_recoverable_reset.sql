-- Recoverable, tenant-scoped history reset. No data is archived by migration.
-- Messages, leads, contracts, finance and historical receipts remain intact.
begin;
alter table public.conversations add column if not exists archived_at timestamptz;
alter table public.conversations add constraint conversations_archive_closed_check
  check (archived_at is null or (status = 'closed' and agent_paused and not is_waiting_reply));
drop index public.conversations_agent_device_empresa_contact_key;
create unique index conversations_agent_device_empresa_contact_key
  on public.conversations(agent_id, device_id, empresa_id, contact_number)
  where contact_number is not null and archived_at is null;

create policy conversation_operational_archive_visibility on public.conversations
  as restrictive for all to authenticated
  using (archived_at is null) with check (archived_at is null);
create policy message_operational_archive_visibility on public.messages
  as restrictive for all to authenticated
  using (exists (select 1 from public.conversations c where c.id=conversation_id and c.archived_at is null))
  with check (exists (select 1 from public.conversations c where c.id=conversation_id and c.archived_at is null));

create table private.eva_conversation_reset_items (
  batch_id uuid not null references public.eva_commands(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  previous_state jsonb not null,
  message_count bigint not null,
  primary key(batch_id, conversation_id)
);
alter table private.eva_conversation_reset_items enable row level security;
revoke all on private.eva_conversation_reset_items from public,anon,authenticated;
grant all on private.eva_conversation_reset_items to service_role;

insert into public.eva_reason_codes(code,domain,title,risk_class) values
 ('CONVERSATION_HISTORY_RESET','CRM','Reinício recuperável do histórico autorizado','HIGH'),
 ('CONVERSATION_HISTORY_RESTORE','CRM','Recuperação do histórico autorizada','HIGH')
on conflict(code) do nothing;
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,
 required_capability,risk_class,requires_human_approval,external_effect) values
 ('conversation.history.reset','CRM','conversation_history','COMPLETE_ACTION','*','HIGH',true,false),
 ('conversation.history.restore','CRM','conversation_history','COMPLETE_ACTION','*','HIGH',true,false)
on conflict(command_type) do nothing;

create or replace function private.eva_reject_archived_message_insert()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare v_archived_at timestamptz;
begin
 select archived_at into v_archived_at from public.conversations where id=new.conversation_id for key share;
 if v_archived_at is not null then
   raise exception 'conversation_history_archived' using errcode='55000';
 end if;
 return new;
end; $$;
revoke all on function private.eva_reject_archived_message_insert() from public,anon,authenticated;
create trigger eva_archived_message_insert_guard before insert on public.messages
 for each row execute function private.eva_reject_archived_message_insert();
-- Enqueue is a separate transaction from message persistence. Reject late jobs
-- even when their original message was stored immediately before the reset.
create trigger eva_archived_agent_job_insert_guard before insert on public.agent_message_jobs
 for each row execute function private.eva_reject_archived_message_insert();
create trigger eva_archived_voice_job_insert_guard before insert on private.eva_voice_transcription_jobs
 for each row execute function private.eva_reject_archived_message_insert();

create or replace function public.eva_conversation_history_reset_for_actor(
 p_actor_user_id uuid,p_empresa_id uuid,p_expected_conversations integer,p_expected_messages integer,
 p_idempotency_key text,p_reason text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 v_command public.eva_commands;
 v_ids uuid[];
 v_count integer;
 v_messages integer;
 v_jobs integer;
 v_voice_jobs integer;
 v_payload jsonb;
 v_result jsonb;
begin
 if coalesce(auth.role(),'')<>'service_role' or p_actor_user_id is null
  or not coalesce(private.eva_is_c_level_owner(p_actor_user_id),false)
  or not coalesce('*'=any(private.eva_effective_capabilities(p_empresa_id,p_actor_user_id)),false) then
  raise exception 'history_reset_c_level_service_required' using errcode='42501'; end if;
 if p_empresa_id is null or p_expected_conversations is null or p_expected_messages is null
  or p_expected_conversations not between 1 and 10000 or p_expected_messages not between 0 and 1000000
  or char_length(btrim(coalesce(p_idempotency_key,''))) not between 16 and 200
  or char_length(btrim(coalesce(p_reason,''))) not between 8 and 240 then
  raise exception 'history_reset_invalid_request' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended('voice.continuous:'||p_empresa_id::text,0));
 v_payload:=jsonb_build_object('actorUserId',p_actor_user_id,'expectedConversations',p_expected_conversations,
  'expectedMessages',p_expected_messages,'reason',btrim(p_reason));
 select * into v_command from public.eva_commands where empresa_id=p_empresa_id
  and command_type='conversation.history.reset' and idempotency_key=btrim(p_idempotency_key) for update;
 if found then
  if v_command.payload is distinct from v_payload or v_command.status<>'EXECUTED' then
   raise exception 'history_reset_idempotency_conflict' using errcode='22023'; end if;
  return v_command.result||jsonb_build_object('replayed',true);
 end if;
 perform 1 from public.crm_empresas where id=p_empresa_id and active for share;
 if not found then raise exception 'history_reset_company_inactive' using errcode='42501'; end if;
 perform 1 from public.conversations where empresa_id=p_empresa_id and archived_at is null order by id for update;
 select array_agg(id order by id),count(*) into v_ids,v_count from public.conversations
  where empresa_id=p_empresa_id and archived_at is null;
 select count(*) into v_messages from public.messages where conversation_id=any(v_ids);
 if v_count<>p_expected_conversations or v_messages<>p_expected_messages then
  raise exception 'history_reset_snapshot_changed' using errcode='55000'; end if;
 perform 1 from public.agent_message_jobs where conversation_id=any(v_ids) order by id for update;
 perform 1 from private.eva_voice_transcription_jobs where conversation_id=any(v_ids) order by id for update;
 perform 1 from public.message_delivery_outbox where conversation_id=any(v_ids) order by id for update;
 if exists(select 1 from public.agent_message_jobs where conversation_id=any(v_ids) and status='processing')
  or exists(select 1 from private.eva_voice_transcription_jobs where conversation_id=any(v_ids) and state='processing')
  or exists(select 1 from public.message_delivery_outbox where conversation_id=any(v_ids)
    and status in ('pending','sending','delivery_unknown')) then
  raise exception 'history_reset_inflight_delivery_requires_reconciliation' using errcode='55000'; end if;
 -- A history reset is never authorization to run a campaign.
 if exists(select 1 from public.blast_campaigns where empresa_id=p_empresa_id and status='running') then
  raise exception 'history_reset_campaigns_must_be_paused' using errcode='55000'; end if;
 insert into public.eva_commands(empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,
  payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id,approved_by,approved_at)
 values(p_empresa_id,'conversation.history.reset','conversation_history',p_empresa_id,btrim(p_idempotency_key),
  v_payload,'EXECUTING','*','HIGH',false,false,'CONVERSATION_HISTORY_RESET',p_actor_user_id,p_actor_user_id,now())
 returning * into v_command;
 insert into private.eva_conversation_reset_items(batch_id,conversation_id,previous_state,message_count)
 select v_command.id,c.id,jsonb_build_object('status',c.status,'agentPaused',c.agent_paused,
   'pausedBy',c.paused_by,'isWaitingReply',c.is_waiting_reply),
   (select count(*) from public.messages m where m.conversation_id=c.id)
 from public.conversations c where c.id=any(v_ids);
 update public.conversations set archived_at=v_command.created_at,status='closed',agent_paused=true,
   paused_by='human',is_waiting_reply=false where id=any(v_ids);
 update public.agent_message_jobs set status='cancelled',claimed_at=null,claim_token=null,
   error_category='history_reset_archived',safe_error='Histórico arquivado por reinício recuperável autorizado.',updated_at=now()
   where conversation_id=any(v_ids) and status in ('pending','failed');
 get diagnostics v_jobs=row_count;
 update private.eva_voice_transcription_jobs set state='skipped',claimed_at=null,claim_token=null,
   last_error_category='history_reset_archived',last_safe_error='Histórico arquivado por reinício recuperável autorizado.',
   updated_at=now(),processed_at=now() where conversation_id=any(v_ids) and state in ('captured','retryable');
 get diagnostics v_voice_jobs=row_count;
 v_result:=jsonb_build_object('commandId',v_command.id,'status','EXECUTED','archivedConversations',v_count,
  'preservedMessages',v_messages,'cancelledPendingAgentJobs',v_jobs,'skippedPendingVoiceJobs',v_voice_jobs,
  'cutoffAt',v_command.created_at,'recoverable',true,'leadsChanged',false,'financeChanged',false,
  'campaignsChanged',false,'externalEffects',false,'replayed',false);
 update public.eva_commands set status='EXECUTED',result=v_result,updated_at=now() where id=v_command.id;
 insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(p_empresa_id,'conversation_history',v_command.id,'CONVERSATION_HISTORY_RESET',
  'CONVERSATION_HISTORY_RESET',v_result,p_actor_user_id);
 return v_result;
end; $$;
revoke all on function public.eva_conversation_history_reset_for_actor(uuid,uuid,integer,integer,text,text)
 from public,anon,authenticated;
grant execute on function public.eva_conversation_history_reset_for_actor(uuid,uuid,integer,integer,text,text) to service_role;

create or replace function public.eva_conversation_history_restore_for_actor(
 p_actor_user_id uuid,p_batch_id uuid,p_idempotency_key text,p_reason text
) returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare
 v_batch public.eva_commands;
 v_command public.eva_commands;
 v_payload jsonb;
 v_result jsonb;
 v_count integer;
begin
 if coalesce(auth.role(),'')<>'service_role' or p_actor_user_id is null
  or not coalesce(private.eva_is_c_level_owner(p_actor_user_id),false) then
  raise exception 'history_restore_c_level_service_required' using errcode='42501'; end if;
 select * into v_batch from public.eva_commands where id=p_batch_id
  and command_type='conversation.history.reset' and status='EXECUTED';
 if not found or not coalesce('*'=any(private.eva_effective_capabilities(v_batch.empresa_id,p_actor_user_id)),false) then
  raise exception 'history_restore_batch_not_allowed' using errcode='42501'; end if;
 if char_length(btrim(coalesce(p_idempotency_key,''))) not between 16 and 200
  or char_length(btrim(coalesce(p_reason,''))) not between 8 and 240 then
  raise exception 'history_restore_invalid_request' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended('voice.continuous:'||v_batch.empresa_id::text,0));
 v_payload:=jsonb_build_object('batchId',p_batch_id,'actorUserId',p_actor_user_id,'reason',btrim(p_reason));
 select * into v_command from public.eva_commands where empresa_id=v_batch.empresa_id
  and command_type='conversation.history.restore' and idempotency_key=btrim(p_idempotency_key) for update;
 if found then
  if v_command.payload is distinct from v_payload or v_command.status<>'EXECUTED' then
   raise exception 'history_restore_idempotency_conflict' using errcode='22023'; end if;
  return v_command.result||jsonb_build_object('replayed',true);
 end if;
 perform 1 from public.conversations c join private.eva_conversation_reset_items i on i.conversation_id=c.id
  where i.batch_id=p_batch_id order by c.id for update of c;
 if exists(select 1 from private.eva_conversation_reset_items i join public.conversations c on c.id=i.conversation_id
   where i.batch_id=p_batch_id and (c.empresa_id<>v_batch.empresa_id or c.archived_at is distinct from v_batch.created_at)) then
  raise exception 'history_restore_archive_changed' using errcode='55000'; end if;
 if exists(select 1 from private.eva_conversation_reset_items i join public.conversations old on old.id=i.conversation_id
  join public.conversations current on current.agent_id=old.agent_id and current.device_id=old.device_id
    and current.empresa_id=old.empresa_id and current.contact_number=old.contact_number and current.archived_at is null
  where i.batch_id=p_batch_id) then
  raise exception 'history_restore_new_conversation_conflict' using errcode='55000'; end if;
 update public.conversations c set archived_at=null,status=(i.previous_state->>'status')::public.conversation_status,
   agent_paused=(i.previous_state->>'agentPaused')::boolean,paused_by=(i.previous_state->>'pausedBy')::public.pause_origin,
   is_waiting_reply=(i.previous_state->>'isWaitingReply')::boolean
 from private.eva_conversation_reset_items i where i.batch_id=p_batch_id and c.id=i.conversation_id;
 get diagnostics v_count=row_count;
 insert into public.eva_commands(empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id,approved_by,approved_at)
 values(v_batch.empresa_id,'conversation.history.restore','conversation_history',p_batch_id,btrim(p_idempotency_key),
  v_payload,'EXECUTED','*','HIGH',false,false,'CONVERSATION_HISTORY_RESTORE',p_actor_user_id,p_actor_user_id,now()) returning * into v_command;
 v_result:=jsonb_build_object('commandId',v_command.id,'status','EXECUTED','restoredConversations',v_count,
   'oldJobsRearmed',false,'externalEffects',false,'replayed',false);
 update public.eva_commands set result=v_result where id=v_command.id;
 insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(v_batch.empresa_id,'conversation_history',v_command.id,'CONVERSATION_HISTORY_RESTORED',
  'CONVERSATION_HISTORY_RESTORE',v_result,p_actor_user_id);
 return v_result;
end; $$;
revoke all on function public.eva_conversation_history_restore_for_actor(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.eva_conversation_history_restore_for_actor(uuid,uuid,text,text) to service_role;

create or replace function public.eva_conversation_human_send_allowed(p_conversation_id uuid)
returns boolean language sql security definer set search_path=pg_catalog,public,private as $$
 select exists(select 1 from public.conversations c where c.id=p_conversation_id and c.archived_at is null
  and c.agent_paused is true and c.device_id is not null
  and private.user_can_access_device((select auth.uid()),c.device_id));
$$;

create or replace function public.resolve_inbound_route(p_device_id uuid,p_phone text)
returns table(conversation_id uuid,agent_id uuid,route_reason text,routing_conflict boolean)
language plpgsql stable security definer set search_path=pg_catalog,public,private as $$
declare canonical_phone text; fallback_count integer; fallback_agent_id uuid;
begin
 canonical_phone:=regexp_replace(coalesce(p_phone,''),'\D','','g');
 if canonical_phone !~ '^55[1-9][0-9]9[0-9]{8}$' then
  return query select null::uuid,null::uuid,'invalid_inbound_phone'::text,false; return; end if;
 return query select c.id,c.agent_id,'conversation'::text,false from public.conversations c
  join public.agents a on a.id=c.agent_id and a.status='active'
  where c.device_id=p_device_id and c.archived_at is null
   and regexp_replace(c.contact_number,'\D','','g')=canonical_phone and c.status in ('active','paused','transferred')
  order by c.is_waiting_reply desc,c.last_message_at desc nulls last limit 1;
 if found then return; end if;
 return query select null::uuid,campaign.agent_id,'blast'::text,false from public.blast_contacts contact
  join public.blast_campaigns campaign on campaign.id=contact.campaign_id
  join public.agents agent on agent.id=campaign.agent_id and agent.status='active'
  where contact.sent_device_id=p_device_id and contact.status in ('sent','replied','delivery_unknown')
   and regexp_replace(contact.phone,'\D','','g')=canonical_phone
   and not exists(select 1 from public.eva_commands reset_command
     where reset_command.empresa_id=campaign.empresa_id and reset_command.command_type='conversation.history.reset'
      and reset_command.status='EXECUTED'
      and coalesce(contact.sent_at,contact.last_attempt_at,'-infinity'::timestamptz)<=reset_command.created_at)
  order by contact.sent_at desc nulls last,contact.last_attempt_at desc nulls last limit 1;
 if found then return; end if;
 select count(*),(array_agg(binding.agent_id order by binding.created_at))[1] into fallback_count,fallback_agent_id
  from public.agent_devices binding join public.agents agent on agent.id=binding.agent_id
  join public.device_empresa_assignments assignment on assignment.device_id=binding.device_id
   and assignment.empresa_id=agent.empresa_id and assignment.released_at is null
  where binding.device_id=p_device_id and binding.lifecycle='active' and agent.status='active' and agent.type='receptive';
 if fallback_count=1 then return query select null::uuid,fallback_agent_id,'spontaneous_receptive_fallback'::text,false;
 elsif fallback_count>1 then return query select null::uuid,null::uuid,'conflict'::text,true;
 else return query select null::uuid,null::uuid,'inactive_conversation_no_active_agent'::text,false; end if;
end; $$;
commit;
