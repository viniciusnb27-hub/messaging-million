-- CANDIDATE ONLY. PGMQ signatures verified against current Supabase Queue docs; DB Sol lane still tests exact installed extension locally.
create extension if not exists pgmq;

create table if not exists private.eva_queue_registry (
  queue_name text primary key,
  lane text not null,
  enabled boolean not null default true,
  visibility_timeout_seconds integer not null,
  read_batch_size integer not null,
  max_attempts integer not null,
  updated_at timestamptz not null default now(),
  check (visibility_timeout_seconds between 10 and 3600),
  check (read_batch_size between 1 and 500),
  check (max_attempts between 1 and 50)
);

do $$
declare q text;
begin
  foreach q in array array[
    'eva_inbound','eva_outbound_priority','eva_ai','eva_outbound_b2b','eva_outbound_mei',
    'eva_followup','eva_reconcile','eva_dlq_inbound','eva_dlq_outbound','eva_dlq_ai'
  ] loop
    if not exists(select 1 from pgmq.list_queues() where queue_name=q) then
      perform pgmq.create(q);
    end if;
  end loop;
end $$;

insert into private.eva_queue_registry(queue_name,lane,visibility_timeout_seconds,read_batch_size,max_attempts) values
('eva_inbound','inbound',60,25,8),
('eva_outbound_priority','priority',120,25,6),
('eva_ai','ai',180,10,6),
('eva_outbound_b2b','b2b',120,25,6),
('eva_outbound_mei','mei',120,25,6),
('eva_followup','followup',120,25,6),
('eva_reconcile','reconcile',300,10,10),
('eva_dlq_inbound','dlq',300,10,1),
('eva_dlq_outbound','dlq',300,10,1),
('eva_dlq_ai','dlq',300,10,1)
on conflict (queue_name) do update set
  lane=excluded.lane,
  visibility_timeout_seconds=excluded.visibility_timeout_seconds,
  read_batch_size=excluded.read_batch_size,
  max_attempts=excluded.max_attempts,
  updated_at=now();

create or replace function private.eva_queue_assert(p_queue_name text)
returns private.eva_queue_registry
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare v private.eva_queue_registry;
begin
  select * into v from private.eva_queue_registry where queue_name=p_queue_name and enabled;
  if not found then raise exception 'Queue not allowed: %',p_queue_name using errcode='22023'; end if;
  return v;
end;
$$;

create or replace function private.eva_queue_payload_safe(p_message jsonb)
returns boolean
language sql
immutable
as $$
  select jsonb_typeof(p_message)='object'
     and (p_message - array['v','job_type','empresa_id','aggregate_id','correlation_id','campaign_id','conversation_id','created_at']::text[])='{}'::jsonb
     and p_message ? 'v'
     and p_message ? 'job_type'
     and p_message ? 'empresa_id'
     and p_message ? 'aggregate_id'
     and p_message ? 'correlation_id'
     and p_message ? 'created_at';
$$;

create or replace function public.eva_queue_send(p_queue_name text,p_message jsonb,p_delay integer default 0)
returns bigint
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare v_id bigint;
begin
  perform private.eva_queue_assert(p_queue_name);
  if not private.eva_queue_payload_safe(p_message) then raise exception 'Unsafe queue payload' using errcode='22023'; end if;
  if p_delay < 0 or p_delay > 86400 then raise exception 'Invalid delay' using errcode='22023'; end if;
  select * into v_id from pgmq.send(p_queue_name,p_message,p_delay) limit 1;
  return v_id;
end;
$$;

create or replace function public.eva_queue_send_batch(p_queue_name text,p_messages jsonb[],p_delay integer default 0)
returns bigint[]
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare v_message jsonb; v_ids bigint[];
begin
  perform private.eva_queue_assert(p_queue_name);
  if coalesce(array_length(p_messages,1),0) < 1 or array_length(p_messages,1) > 500 then raise exception 'Invalid batch size' using errcode='22023'; end if;
  foreach v_message in array p_messages loop
    if not private.eva_queue_payload_safe(v_message) then raise exception 'Unsafe queue payload' using errcode='22023'; end if;
  end loop;
  select coalesce(array_agg(x),'{}'::bigint[]) into v_ids from pgmq.send_batch(p_queue_name,p_messages,p_delay) x;
  return v_ids;
end;
$$;

create or replace function public.eva_queue_read(p_queue_name text,p_vt integer default null,p_qty integer default null)
returns table(msg_id bigint,read_ct integer,enqueued_at timestamptz,vt timestamptz,message jsonb)
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare v_policy private.eva_queue_registry; v_vt integer; v_qty integer;
begin
  v_policy := private.eva_queue_assert(p_queue_name);
  v_vt := coalesce(p_vt,v_policy.visibility_timeout_seconds);
  v_qty := coalesce(p_qty,v_policy.read_batch_size);
  if v_vt < 10 or v_vt > 3600 or v_qty < 1 or v_qty > 500 then raise exception 'Invalid read policy' using errcode='22023'; end if;
  return query select r.msg_id,r.read_ct,r.enqueued_at,r.vt,r.message from pgmq.read(p_queue_name,v_vt,v_qty) r;
end;
$$;

create or replace function public.eva_queue_ack(p_queue_name text,p_message_ids bigint[])
returns bigint[]
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare v_ids bigint[];
begin
  perform private.eva_queue_assert(p_queue_name);
  select coalesce(array_agg(x),'{}'::bigint[]) into v_ids from pgmq.delete(p_queue_name,p_message_ids) x;
  return v_ids;
end;
$$;

create or replace function public.eva_queue_retry(p_queue_name text,p_message_id bigint,p_delay integer)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare v_record pgmq.message_record;
begin
  perform private.eva_queue_assert(p_queue_name);
  if p_delay < 0 or p_delay > 86400 then raise exception 'Invalid retry delay' using errcode='22023'; end if;
  select * into v_record from pgmq.set_vt(p_queue_name,p_message_id,p_delay);
  return to_jsonb(v_record);
end;
$$;

create or replace function public.eva_queue_metrics()
returns table(queue_name text,queue_length bigint,newest_msg_age_sec integer,oldest_msg_age_sec integer,total_messages bigint,scrape_time timestamptz)
language sql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
  select m.queue_name,m.queue_length,m.newest_msg_age_sec,m.oldest_msg_age_sec,m.total_messages,m.scrape_time
  from pgmq.metrics_all() m join private.eva_queue_registry r using(queue_name)
  where r.enabled;
$$;

revoke all on function public.eva_queue_send(text,jsonb,integer) from public,anon,authenticated;
revoke all on function public.eva_queue_send_batch(text,jsonb[],integer) from public,anon,authenticated;
revoke all on function public.eva_queue_read(text,integer,integer) from public,anon,authenticated;
revoke all on function public.eva_queue_ack(text,bigint[]) from public,anon,authenticated;
revoke all on function public.eva_queue_retry(text,bigint,integer) from public,anon,authenticated;
revoke all on function public.eva_queue_metrics() from public,anon,authenticated;
grant execute on function public.eva_queue_send(text,jsonb,integer) to service_role;
grant execute on function public.eva_queue_send_batch(text,jsonb[],integer) to service_role;
grant execute on function public.eva_queue_read(text,integer,integer) to service_role;
grant execute on function public.eva_queue_ack(text,bigint[]) to service_role;
grant execute on function public.eva_queue_retry(text,bigint,integer) to service_role;
grant execute on function public.eva_queue_metrics() to service_role;
