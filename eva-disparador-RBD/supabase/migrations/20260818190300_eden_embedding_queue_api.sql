begin;

create or replace function private.eva_eden_enqueue_embedding_internal(p_chunk_id uuid)
returns bigint
language plpgsql
volatile
security definer
set search_path = 'pg_catalog', 'public', 'private', 'pgmq'
as $$
declare
  v_msg_id bigint;
begin
  if not exists (
    select 1
    from public.fruto_knowledge_chunks chunk
    where chunk.id = p_chunk_id
      and coalesce(chunk.metadata ->> 'knowledge_scope', '') = 'EDEN'
  ) then
    raise exception 'eden_chunk_not_found';
  end if;

  select sent.msg_id
  into v_msg_id
  from pgmq.send(
    'eden_embeddings',
    jsonb_build_object('chunk_id', p_chunk_id, 'queued_at', now())
  ) as sent(msg_id)
  limit 1;

  update public.fruto_knowledge_chunks
  set embedding_status = 'QUEUED', updated_at = now()
  where id = p_chunk_id;

  return v_msg_id;
end;
$$;

create or replace function private.eva_eden_read_embedding_jobs_internal(p_limit integer default 20)
returns table(msg_id bigint, read_ct integer, enqueued_at timestamptz, message jsonb)
language sql
volatile
security definer
set search_path = 'pg_catalog', 'private', 'pgmq'
as $$
  select job.msg_id, job.read_ct, job.enqueued_at, job.message
  from pgmq.read('eden_embeddings', 90, greatest(1, least(coalesce(p_limit, 20), 50))) job;
$$;

create or replace function private.eva_eden_archive_embedding_job_internal(p_msg_id bigint)
returns boolean
language sql
volatile
security definer
set search_path = 'pg_catalog', 'private', 'pgmq'
as $$
  select pgmq.archive('eden_embeddings', p_msg_id);
$$;

create or replace function private.eva_eden_retry_embedding_job_internal(p_msg_id bigint, p_delay_seconds integer default 120)
returns boolean
language sql
volatile
security definer
set search_path = 'pg_catalog', 'private', 'pgmq'
as $$
  select exists (
    select 1
    from pgmq.set_vt(
      'eden_embeddings',
      p_msg_id,
      greatest(30, least(coalesce(p_delay_seconds, 120), 3600))
    )
  );
$$;

revoke all on function private.eva_eden_enqueue_embedding_internal(uuid) from public, anon, authenticated;
revoke all on function private.eva_eden_read_embedding_jobs_internal(integer) from public, anon, authenticated;
revoke all on function private.eva_eden_archive_embedding_job_internal(bigint) from public, anon, authenticated;
revoke all on function private.eva_eden_retry_embedding_job_internal(bigint, integer) from public, anon, authenticated;
grant execute on function private.eva_eden_enqueue_embedding_internal(uuid) to service_role;
grant execute on function private.eva_eden_read_embedding_jobs_internal(integer) to service_role;
grant execute on function private.eva_eden_archive_embedding_job_internal(bigint) to service_role;
grant execute on function private.eva_eden_retry_embedding_job_internal(bigint, integer) to service_role;

create or replace function public.eva_eden_enqueue_embedding(p_chunk_id uuid)
returns bigint
language sql
volatile
security invoker
set search_path = 'pg_catalog', 'public', 'private'
as $$
  select private.eva_eden_enqueue_embedding_internal(p_chunk_id);
$$;

create or replace function public.eva_eden_read_embedding_jobs(p_limit integer default 20)
returns table(msg_id bigint, read_ct integer, enqueued_at timestamptz, message jsonb)
language sql
volatile
security invoker
set search_path = 'pg_catalog', 'public', 'private'
as $$
  select * from private.eva_eden_read_embedding_jobs_internal(p_limit);
$$;

create or replace function public.eva_eden_archive_embedding_job(p_msg_id bigint)
returns boolean
language sql
volatile
security invoker
set search_path = 'pg_catalog', 'public', 'private'
as $$
  select private.eva_eden_archive_embedding_job_internal(p_msg_id);
$$;

create or replace function public.eva_eden_retry_embedding_job(p_msg_id bigint, p_delay_seconds integer default 120)
returns boolean
language sql
volatile
security invoker
set search_path = 'pg_catalog', 'public', 'private'
as $$
  select private.eva_eden_retry_embedding_job_internal(p_msg_id, p_delay_seconds);
$$;

revoke all on function public.eva_eden_enqueue_embedding(uuid) from public, anon, authenticated;
revoke all on function public.eva_eden_read_embedding_jobs(integer) from public, anon, authenticated;
revoke all on function public.eva_eden_archive_embedding_job(bigint) from public, anon, authenticated;
revoke all on function public.eva_eden_retry_embedding_job(bigint, integer) from public, anon, authenticated;

grant execute on function public.eva_eden_enqueue_embedding(uuid) to service_role;
grant execute on function public.eva_eden_read_embedding_jobs(integer) to service_role;
grant execute on function public.eva_eden_archive_embedding_job(bigint) to service_role;
grant execute on function public.eva_eden_retry_embedding_job(bigint, integer) to service_role;

commit;
