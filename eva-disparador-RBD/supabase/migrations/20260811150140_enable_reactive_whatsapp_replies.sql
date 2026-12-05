-- Bulk WhatsApp remains disabled. This control is only for inbound replies by receptive agents.
alter table private.eva_external_effect_controls
  drop constraint if exists eva_external_effect_controls_effect_check;

alter table private.eva_external_effect_controls
  add constraint eva_external_effect_controls_effect_check
  check (effect in ('whatsapp', 'whatsapp_agent_reply', 'email', 'erp', 'salvy'));

insert into private.eva_external_effect_controls (
  effect,
  mode,
  global_allowed,
  updated_reason
)
values (
  'whatsapp_agent_reply',
  'disabled',
  false,
  'Reactive WhatsApp replies are disabled by default'
)
on conflict (effect) do nothing;

create or replace function private.eva_external_effect_allowed_internal(
  p_effect text,
  p_empresa_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_mode text;
  v_global_allowed boolean;
begin
  if p_effect not in ('whatsapp', 'whatsapp_agent_reply', 'email', 'erp', 'salvy') then
    raise exception using errcode = '22023', message = 'invalid_external_effect';
  end if;

  select control.mode, control.global_allowed
    into v_mode, v_global_allowed
    from private.eva_external_effect_controls as control
   where control.effect = p_effect;
  if not found then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;

  if p_empresa_id is null then
    return v_mode = 'enabled' and v_global_allowed;
  end if;
  if not exists (
    select 1
      from public.crm_empresas as empresa
     where empresa.id = p_empresa_id
       and empresa.active
  ) then
    return false;
  end if;
  if v_mode = 'enabled' then
    return true;
  end if;
  return v_mode = 'allowlist' and exists (
    select 1
      from private.eva_external_effect_empresa_allowlist as allowlist
     where allowlist.effect = p_effect
       and allowlist.empresa_id = p_empresa_id
  );
end;
$$;

create or replace function public.eva_external_effect_mode(p_effect text)
returns text
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_mode text;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  if p_effect not in ('whatsapp', 'whatsapp_agent_reply', 'email', 'erp', 'salvy') then
    raise exception using errcode = '22023', message = 'invalid_external_effect';
  end if;
  select control.mode into v_mode
    from private.eva_external_effect_controls as control
   where control.effect = p_effect;
  if v_mode is null then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;
  return v_mode;
end;
$$;

revoke all on function private.eva_external_effect_allowed_internal(text, uuid)
  from public, anon, authenticated, service_role;

alter table public.agent_message_jobs
  drop constraint if exists agent_message_jobs_status_check;

alter table public.agent_message_jobs
  add constraint agent_message_jobs_status_check
  check (status in ('pending', 'processing', 'succeeded', 'failed', 'cancelled'));

create or replace function public.claim_agent_message_jobs(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.agent_message_jobs
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  if p_limit < 1 or p_limit > 25 then
    raise exception 'Invalid claim limit';
  end if;

  return query
  with candidates as (
    select job.id
      from public.agent_message_jobs as job
      join public.agents as agent
        on agent.id = job.agent_id
       and agent.type = 'receptive'
       and agent.status = 'active'
      join public.conversations as conversation
        on conversation.id = job.conversation_id
       and conversation.agent_id = job.agent_id
       and conversation.device_id = job.device_id
       and conversation.agent_paused = false
       and conversation.status = 'active'
      join public.device_empresa_assignments as assignment
        on assignment.device_id = job.device_id
       and assignment.released_at is null
     where (
       (
         job.status in ('pending', 'failed')
         and job.attempt_count < 5
         and job.next_attempt_at <= now()
       )
       or (
         job.status = 'processing'
         and job.claimed_at < now() - interval '10 minutes'
       )
     )
       and private.eva_external_effect_allowed_internal(
         'whatsapp_agent_reply',
         assignment.empresa_id
       )
     order by job.next_attempt_at, job.id
     for update of job skip locked
     limit p_limit
  )
  update public.agent_message_jobs as job
     set status = 'processing',
         claimed_at = now(),
         claim_token = p_worker_id,
         attempt_count = job.attempt_count + 1,
         safe_error = null,
         error_category = null,
         updated_at = now()
    from candidates
   where job.id = candidates.id
  returning job.*;
end;
$$;

revoke all on function public.claim_agent_message_jobs(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_agent_message_jobs(integer, uuid)
  to service_role;

create or replace function public.set_receptive_agent_reply_state(
  p_agent_id uuid,
  p_paused boolean
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_agent public.agents;
begin
  select agent.*
    into v_agent
    from public.agents as agent
   where agent.id = p_agent_id
     and (
       agent.user_id = (select auth.uid())
       or exists (
         select 1
           from public.agent_devices as binding
          where binding.agent_id = agent.id
            and private.user_can_access_device((select auth.uid()), binding.device_id)
       )
     )
   for update;

  if v_agent.id is null then
    raise exception using errcode = '42501', message = 'agent_access_denied';
  end if;
  if v_agent.type <> 'receptive' then
    raise exception using errcode = '22023', message = 'receptive_agent_required';
  end if;

  update public.agents
     set status = case when p_paused then 'paused' else 'active' end
   where id = v_agent.id;

  if p_paused then
    update public.agent_message_jobs
       set status = 'cancelled',
           claimed_at = null,
           claim_token = null,
           safe_error = 'Respostas automaticas pausadas.',
           error_category = 'agent_paused',
           updated_at = now()
     where agent_id = v_agent.id
       and status in ('pending', 'failed');
  end if;
end;
$$;

revoke all on function public.set_receptive_agent_reply_state(uuid, boolean)
  from public, anon;
grant execute on function public.set_receptive_agent_reply_state(uuid, boolean)
  to authenticated;
