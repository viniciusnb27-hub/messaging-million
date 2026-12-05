-- CANDIDATE COMPANION FOR DB2.
-- Adds idempotent dead-letter routing with atomic DLQ enqueue + original ACK.

create table if not exists private.eva_queue_dead_letter_ledger (
  id uuid primary key default gen_random_uuid(),
  source_queue text not null,
  source_msg_id bigint not null,
  target_queue text not null,
  empresa_id uuid,
  aggregate_id text,
  correlation_id text,
  job_type text,
  read_count integer not null,
  safe_error text not null,
  dlq_msg_id bigint,
  created_at timestamptz not null default now(),
  unique(source_queue,source_msg_id)
);

create or replace function private.eva_queue_dlq_name(p_queue_name text)
returns text
language sql
immutable
as $$
  select case
    when p_queue_name='eva_inbound' then 'eva_dlq_inbound'
    when p_queue_name='eva_ai' then 'eva_dlq_ai'
    when p_queue_name in ('eva_outbound_priority','eva_outbound_b2b','eva_outbound_mei','eva_followup','eva_reconcile') then 'eva_dlq_outbound'
    else null
  end;
$$;

create or replace function public.eva_queue_dead_letter(
  p_queue_name text,
  p_message_id bigint,
  p_read_count integer,
  p_message jsonb,
  p_safe_error text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare
  v_target text;
  v_existing private.eva_queue_dead_letter_ledger;
  v_dlq_id bigint;
  v_deleted boolean;
  v_dlq_message jsonb;
begin
  perform private.eva_queue_assert(p_queue_name);
  if p_read_count < 1 then raise exception 'Invalid read count' using errcode='22023'; end if;
  if nullif(trim(coalesce(p_safe_error,'')),'') is null then raise exception 'Safe error required' using errcode='22023'; end if;
  if not private.eva_queue_payload_safe(p_message) then raise exception 'Unsafe queue payload' using errcode='22023'; end if;

  select * into v_existing from private.eva_queue_dead_letter_ledger
  where source_queue=p_queue_name and source_msg_id=p_message_id;
  if found then
    return jsonb_build_object('id',v_existing.id,'targetQueue',v_existing.target_queue,'dlqMessageId',v_existing.dlq_msg_id,'alreadyMoved',true);
  end if;

  v_target:=private.eva_queue_dlq_name(p_queue_name);
  if v_target is null then raise exception 'Queue has no DLQ mapping' using errcode='22023'; end if;
  perform private.eva_queue_assert(v_target);

  v_dlq_message:=jsonb_build_object(
    'v',1,
    'job_type',p_message->>'job_type',
    'empresa_id',p_message->>'empresa_id',
    'aggregate_id',p_message->>'aggregate_id',
    'correlation_id',p_message->>'correlation_id',
    'created_at',coalesce(p_message->>'created_at',now()::text),
    'source_queue',p_queue_name,
    'source_msg_id',p_message_id,
    'read_count',p_read_count,
    'safe_error',left(trim(p_safe_error),500)
  );

  -- DLQ payload has extra operational keys and therefore bypasses the business-job payload validator by design.
  select * into v_dlq_id from pgmq.send(v_target,v_dlq_message,0) limit 1;
  select coalesce(bool_or(x),false) into v_deleted from pgmq.delete(p_queue_name,array[p_message_id]) x;
  if not v_deleted then raise exception 'Original queue message was not ACKed' using errcode='P0001'; end if;

  insert into private.eva_queue_dead_letter_ledger(
    source_queue,source_msg_id,target_queue,empresa_id,aggregate_id,correlation_id,job_type,read_count,safe_error,dlq_msg_id
  ) values (
    p_queue_name,p_message_id,v_target,nullif(p_message->>'empresa_id','')::uuid,p_message->>'aggregate_id',
    p_message->>'correlation_id',p_message->>'job_type',p_read_count,left(trim(p_safe_error),500),v_dlq_id
  ) returning * into v_existing;

  return jsonb_build_object('id',v_existing.id,'targetQueue',v_target,'dlqMessageId',v_dlq_id,'alreadyMoved',false);
end;
$$;

revoke all on function public.eva_queue_dead_letter(text,bigint,integer,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_queue_dead_letter(text,bigint,integer,jsonb,text) to service_role;
