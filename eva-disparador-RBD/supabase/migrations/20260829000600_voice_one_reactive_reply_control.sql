-- Narrow C-Level control for one text reply following a controlled voice test.
-- It never changes the global external-effect mode or allowlist.  The existing
-- whatsapp_agent_reply policy must already permit the tenant before a job can
-- be claimed, and this function creates exactly one additional reply scope.

begin;

create table if not exists private.eva_voice_reactive_reply_test_authorizations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  agent_id uuid not null references public.agents(id) on delete restrict,
  reply_scope_id uuid not null references private.eva_whatsapp_agent_reply_scopes(id) on delete restrict,
  phone_hash text not null check (phone_hash ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null,
  created_by uuid not null references auth.users(id) on delete restrict,
  reason text not null check (char_length(btrim(reason)) between 8 and 240),
  created_at timestamptz not null default now(),
  check (expires_at > created_at),
  unique (reply_scope_id)
);

alter table private.eva_voice_reactive_reply_test_authorizations enable row level security;
revoke all on table private.eva_voice_reactive_reply_test_authorizations from public, anon, authenticated;
grant all on table private.eva_voice_reactive_reply_test_authorizations to service_role;

create index if not exists eva_voice_reactive_reply_test_authorizations_active_idx
  on private.eva_voice_reactive_reply_test_authorizations (empresa_id, device_id, expires_at desc);

create or replace function private.eva_voice_authorize_one_reactive_reply_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_phone_hash text,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_receptive_agent_id uuid;
  v_receptive_count integer;
  v_conversation_id uuid;
  v_conversation_count integer;
  v_scope_id uuid;
  v_authorization_id uuid;
  v_expires_at timestamptz;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null or not private.eva_is_c_level_owner(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_device_id is null
    or p_phone_hash !~ '^[0-9a-f]{64}$'
    or p_ttl_seconds not between 60 and 900
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'invalid_voice_reactive_reply_scope' using errcode = '22023';
  end if;
  if not exists (
    select 1
    from public.crm_empresas empresa
    join public.device_empresa_assignments assignment on assignment.empresa_id = empresa.id
    where empresa.id = p_empresa_id
      and empresa.active
      and assignment.device_id = p_device_id
      and assignment.released_at is null
  ) then
    raise exception 'voice_reactive_reply_device_empresa_mismatch' using errcode = '42501';
  end if;

  -- Do not silently activate the tenant-level provider gate.  The narrow
  -- scope is necessary but not sufficient for a WhatsApp effect.
  if not private.eva_external_effect_allowed_internal('whatsapp_agent_reply', p_empresa_id) then
    raise exception 'voice_reactive_reply_external_effect_disabled' using errcode = '55000';
  end if;

  select count(*), (array_agg(binding.agent_id order by binding.agent_id))[1]
    into v_receptive_count, v_receptive_agent_id
  from public.agent_devices binding
  join public.agents agent on agent.id = binding.agent_id
  where binding.device_id = p_device_id
    and binding.lifecycle = 'active'
    and agent.empresa_id = p_empresa_id
    and agent.type = 'receptive'
    and agent.status = 'active';
  if v_receptive_count = 0 then
    select count(*), (array_agg(agent.id order by agent.id))[1]
      into v_receptive_count, v_receptive_agent_id
    from public.agents agent
    where agent.empresa_id = p_empresa_id
      and agent.type = 'receptive'
      and agent.status = 'active';
  end if;
  if v_receptive_count <> 1 then
    raise exception 'voice_reactive_reply_receptive_agent_ambiguous' using errcode = '55000';
  end if;

  -- A raw phone number never enters this control plane.  Exact hash matching
  -- ensures the already-created test conversation, not a fallback route, is
  -- the only one that can be reassigned.
  select count(*), (array_agg(conversation.id order by conversation.id))[1]
    into v_conversation_count, v_conversation_id
  from public.conversations conversation
  where conversation.device_id = p_device_id
    and conversation.status = 'active'
    and conversation.campaign_id is null
    and conversation.blast_contact_id is null
    and encode(
      extensions.digest(
        private.eva_canonical_blast_contact_phone_strict(conversation.contact_number),
        'sha256'
      ),
      'hex'
    ) = p_phone_hash;
  if v_conversation_count <> 1 then
    raise exception 'voice_reactive_reply_conversation_ambiguous' using errcode = '55000';
  end if;

  perform 1 from public.devices where id = p_device_id for update;
  perform 1 from public.conversations where id = v_conversation_id for update;
  -- The dual-agent binding trigger permits exactly one active receptive agent
  -- alongside an existing prospecting binding for the same tenant/device.
  if not exists (
    select 1 from public.agent_devices binding
    where binding.agent_id = v_receptive_agent_id and binding.device_id = p_device_id
      and binding.lifecycle = 'active'
  ) then
    insert into public.agent_devices (agent_id, device_id, weight, daily_limit, lifecycle, updated_at)
    values (v_receptive_agent_id, p_device_id, 1, 200, 'active', now())
    on conflict (agent_id, device_id) do update
      set lifecycle = 'active', updated_at = excluded.updated_at;
  end if;
  if exists (
    select 1
    from private.eva_whatsapp_agent_reply_scopes scope
    where scope.empresa_id = p_empresa_id
      and scope.device_id = p_device_id
      and scope.agent_id = v_receptive_agent_id
      and scope.route_kind = 'spontaneous_inbound'
      and scope.active
  ) then
    raise exception 'voice_reactive_reply_scope_already_active' using errcode = '55000';
  end if;

  v_expires_at := now() + make_interval(secs => p_ttl_seconds);
  update private.eva_whatsapp_agent_reply_scopes
     set active = false
   where empresa_id = p_empresa_id
     and device_id = p_device_id
     and agent_id = v_receptive_agent_id
     and route_kind = 'spontaneous_inbound'
     and active
     and expires_at <= now();

  -- Re-route only the resolved test conversation and clear campaign lineage,
  -- so the regular spontaneous/receptive safety invariant applies.
  update public.conversations
     set agent_id = v_receptive_agent_id,
         campaign_id = null,
         blast_contact_id = null,
         agent_paused = false,
         status = 'active'
   where id = v_conversation_id
     and device_id = p_device_id;
  if not found then
    raise exception 'voice_reactive_reply_conversation_changed' using errcode = '55000';
  end if;

  update public.agent_message_jobs
     set status = 'cancelled',
         claimed_at = null,
         claim_token = null,
         safe_error = 'Substituído por canário reativo de voz autorizado.',
         error_category = 'voice_test_rerouted',
         updated_at = now()
   where conversation_id = v_conversation_id
     and status in ('pending', 'failed');

  insert into private.eva_whatsapp_agent_reply_scopes (
    empresa_id, device_id, agent_id, route_kind, campaign_id, active,
    starts_at, expires_at, max_attempts, used_attempts, reason
  ) values (
    p_empresa_id, p_device_id, v_receptive_agent_id, 'spontaneous_inbound', null, true,
    now(), v_expires_at, 1, 0, btrim(p_reason)
  ) returning id into v_scope_id;

  insert into private.eva_voice_reactive_reply_test_authorizations (
    empresa_id, device_id, conversation_id, agent_id, reply_scope_id,
    phone_hash, expires_at, created_by, reason
  ) values (
    p_empresa_id, p_device_id, v_conversation_id, v_receptive_agent_id, v_scope_id,
    p_phone_hash, v_expires_at, p_actor_user_id, btrim(p_reason)
  ) returning id into v_authorization_id;

  return v_authorization_id;
end;
$$;

revoke all on function private.eva_voice_authorize_one_reactive_reply_for_actor(uuid, uuid, uuid, text, integer, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_authorize_one_reactive_reply_for_actor(uuid, uuid, uuid, text, integer, text)
  to service_role;

-- The Edge Function uses the Data API and cannot address the private schema.
-- This public name is still sealed to service_role and contains no browser
-- callable authorization path.
create or replace function public.eva_voice_authorize_one_reactive_reply_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_phone_hash text,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return private.eva_voice_authorize_one_reactive_reply_for_actor(
    p_actor_user_id, p_empresa_id, p_device_id, p_phone_hash, p_ttl_seconds, p_reason
  );
end;
$$;

revoke all on function public.eva_voice_authorize_one_reactive_reply_for_actor(uuid, uuid, uuid, text, integer, text)
  from public, anon, authenticated;
grant execute on function public.eva_voice_authorize_one_reactive_reply_for_actor(uuid, uuid, uuid, text, integer, text)
  to service_role;

commit;
