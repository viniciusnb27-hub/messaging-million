-- Applying this migration enables no replies. An audited owner command is required.
begin;

alter table private.eva_whatsapp_agent_reply_scopes add column if not exists approved_contact_ids uuid[];
alter table private.eva_whatsapp_agent_reply_scopes add column if not exists approved_destination_hashes jsonb;

-- Preserve older scopes. New campaign activations cannot acquire contacts added later.
create or replace function private.eva_campaign_reply_reservation_contact_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog
as $$
declare v_contacts uuid[]; v_destinations jsonb;
begin
  select approved_contact_ids, approved_destination_hashes into v_contacts, v_destinations from private.eva_whatsapp_agent_reply_scopes
    where id = new.scope_id for share;
  if v_contacts is not null and not exists (
    select 1 from public.conversations where id = new.conversation_id
      and blast_contact_id = any(v_contacts)
      and v_destinations->>blast_contact_id::text = new.destination_hash
  ) then raise exception 'campaign_reply_contact_not_authorized' using errcode = '42501'; end if;
  return new;
end;
$$;
revoke all on function private.eva_campaign_reply_reservation_contact_guard() from public, anon, authenticated;
create trigger eva_campaign_reply_reservation_contact_guard
before insert on private.eva_whatsapp_agent_reply_scope_reservations
for each row execute function private.eva_campaign_reply_reservation_contact_guard();

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('CAMPAIGN_REPLY_ACTIVATION', 'INTEGRATIONS', 'Respostas comerciais reativas autorizadas', 'HIGH')
on conflict (code) do nothing;

insert into public.eva_command_catalog(command_type, domain, record_type, mutation_mode,
  required_capability, risk_class, requires_human_approval, external_effect)
values ('campaign.reply.activate', 'INTEGRATIONS', 'blast_campaign', 'COMPLETE_ACTION',
  '*', 'HIGH', true, true)
on conflict (command_type) do nothing;

create or replace function private.eva_campaign_reply_activate_for_actor(
  p_actor_user_id uuid, p_empresa_id uuid, p_campaign_id uuid,
  p_device_id uuid, p_agent_id uuid, p_expires_at timestamptz,
  p_max_attempts integer, p_expected_contact_count integer,
  p_idempotency_key text, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog
as $$
declare
  v_command public.eva_commands;
  v_payload jsonb;
  v_result jsonb;
  v_scope_id uuid;
  v_contact_count integer;
  v_contact_ids jsonb;
  v_contact_uuids uuid[];
  v_destination_hashes jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null
    or not coalesce(private.eva_profile_is_active(p_actor_user_id), false)
    or not coalesce(private.eva_is_c_level_owner(p_actor_user_id), false)
    or not coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, p_actor_user_id)), false) then
    raise exception 'campaign_reply_owner_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_campaign_id is null or p_device_id is null or p_agent_id is null
    or p_expires_at is null or p_max_attempts is null or p_max_attempts not between 1 and 70
    or p_expected_contact_count is null or p_expected_contact_count not between 1 and 7
    or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'campaign_reply_invalid_request' using errcode = '22023';
  end if;
  v_payload := jsonb_build_object('actorUserId', p_actor_user_id, 'campaignId', p_campaign_id,
    'deviceId', p_device_id, 'agentId', p_agent_id, 'expiresAt', p_expires_at,
    'maxAttempts', p_max_attempts, 'expectedContactCount', p_expected_contact_count,
    'reason', btrim(p_reason), 'routeKind', 'campaign_reply');
  perform pg_advisory_xact_lock(hashtextextended('campaign.reply:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
    where empresa_id = p_empresa_id and command_type = 'campaign.reply.activate'
      and idempotency_key = btrim(p_idempotency_key) for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'campaign_reply_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;
  if p_expires_at <= now() or p_expires_at > now() + interval '24 hours' then
    raise exception 'campaign_reply_invalid_expiration' using errcode = '22023';
  end if;
  perform 1 from public.crm_empresas where id = p_empresa_id and active for share;
  if not found then raise exception 'campaign_reply_company_inactive' using errcode = '42501'; end if;
  perform 1 from public.blast_campaigns
    where id = p_campaign_id and empresa_id = p_empresa_id and agent_id = p_agent_id
      and device_id = p_device_id and status = 'completed' and channel = 'whatsapp' for update;
  if not found then raise exception 'campaign_reply_campaign_not_eligible' using errcode = '42501'; end if;
  perform 1 from public.agents where id = p_agent_id and empresa_id = p_empresa_id
    and type = 'prospecting' and status = 'active' for share;
  if not found then raise exception 'campaign_reply_agent_not_eligible' using errcode = '42501'; end if;
  perform 1 from public.devices where id = p_device_id and status = 'connected'
    and lower(coalesce(provider, '')) = 'uazapi' for share;
  if not found then raise exception 'campaign_reply_device_not_eligible' using errcode = '42501'; end if;
  perform 1 from public.device_empresa_assignments where device_id = p_device_id
    and empresa_id = p_empresa_id and released_at is null for share;
  if not found then raise exception 'campaign_reply_assignment_missing' using errcode = '42501'; end if;
  if not coalesce(private.eva_external_effect_allowed_internal('whatsapp_agent_reply', p_empresa_id), false) then
    raise exception 'campaign_reply_effect_disabled' using errcode = '55000';
  end if;
  perform 1 from public.blast_contacts where campaign_id = p_campaign_id order by id for share;
  select count(*), jsonb_agg(id order by id), array_agg(id order by id),
    jsonb_object_agg(id::text, encode(extensions.digest(private.eva_canonical_blast_contact_phone_strict(phone), 'sha256'), 'hex'))
    into v_contact_count, v_contact_ids, v_contact_uuids, v_destination_hashes
    from public.blast_contacts where campaign_id = p_campaign_id;
  if v_contact_count <> p_expected_contact_count or exists (
    select 1 from public.blast_contacts where campaign_id = p_campaign_id
      and (sent_device_id is distinct from p_device_id or status not in ('sent', 'replied'))
  ) then raise exception 'campaign_reply_contact_scope_mismatch' using errcode = '55000'; end if;
  -- Never replace or replenish an earlier scope, including expired scopes.
  if exists (select 1 from private.eva_whatsapp_agent_reply_scopes
    where empresa_id = p_empresa_id and campaign_id = p_campaign_id
      and device_id = p_device_id and agent_id = p_agent_id and route_kind = 'campaign_reply') then
    raise exception 'campaign_reply_existing_scope_requires_review' using errcode = '55000';
  end if;
  insert into private.eva_whatsapp_agent_reply_scopes(empresa_id, device_id, agent_id,
    route_kind, campaign_id, conversation_id, active, starts_at, expires_at,
    max_attempts, used_attempts, reason, approved_contact_ids, approved_destination_hashes)
  values (p_empresa_id, p_device_id, p_agent_id, 'campaign_reply', p_campaign_id, null,
    true, now(), p_expires_at, p_max_attempts, 0, btrim(p_reason), v_contact_uuids, v_destination_hashes) returning id into v_scope_id;
  insert into public.eva_commands(empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect,
    dry_run, reason_code, actor_user_id, approved_by, approved_at)
  values (p_empresa_id, 'campaign.reply.activate', 'blast_campaign', p_campaign_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', '*', 'HIGH', true, false,
    'CAMPAIGN_REPLY_ACTIVATION', p_actor_user_id, p_actor_user_id, now()) returning * into v_command;
  v_result := jsonb_build_object('commandId', v_command.id, 'status', 'EXECUTED',
    'scopeId', v_scope_id, 'campaignId', p_campaign_id, 'deviceId', p_device_id,
    'agentId', p_agent_id, 'contactIds', v_contact_ids, 'expiresAt', p_expires_at,
    'maxAttempts', p_max_attempts, 'usedAttempts', 0, 'replayed', false,
    'historyChanged', false, 'providerNetworkAttempted', false);
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_REPLY_ACTIVATED',
    'CAMPAIGN_REPLY_ACTIVATION', v_result, p_actor_user_id);
  return v_result;
end;
$$;
revoke all on function private.eva_campaign_reply_activate_for_actor(uuid,uuid,uuid,uuid,uuid,timestamptz,integer,integer,text,text)
  from public, anon, authenticated;
grant execute on function private.eva_campaign_reply_activate_for_actor(uuid,uuid,uuid,uuid,uuid,timestamptz,integer,integer,text,text) to service_role;

create or replace function public.eva_campaign_reply_activate_for_actor(
  p_actor_user_id uuid, p_empresa_id uuid, p_campaign_id uuid,
  p_device_id uuid, p_agent_id uuid, p_expires_at timestamptz,
  p_max_attempts integer, p_expected_contact_count integer,
  p_idempotency_key text, p_reason text
) returns jsonb language sql security definer set search_path = pg_catalog
as $$ select private.eva_campaign_reply_activate_for_actor(p_actor_user_id, p_empresa_id,
  p_campaign_id, p_device_id, p_agent_id, p_expires_at, p_max_attempts,
  p_expected_contact_count, p_idempotency_key, p_reason); $$;
revoke all on function public.eva_campaign_reply_activate_for_actor(uuid,uuid,uuid,uuid,uuid,timestamptz,integer,integer,text,text)
  from public, anon, authenticated;
grant execute on function public.eva_campaign_reply_activate_for_actor(uuid,uuid,uuid,uuid,uuid,timestamptz,integer,integer,text,text) to service_role;
commit;
