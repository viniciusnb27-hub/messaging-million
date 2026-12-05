begin;
-- The final cold reservation uses the company lock and a shared chip lock. When disabled,
-- the original device limit and chip-pool path are retained.
-- SECURITY DEFINER (justificativa): reservado por workers de disparo para atomicidade da cota; EXECUTE restrito a service_role.
create or replace function public.eva_reserve_device_send_capacity(p_device_id uuid, p_daily_limit integer)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
  v_count integer;
  v_limit integer := p_daily_limit;
  v_empresa_id uuid;
  v_ramp jsonb;
  v_ramp_enabled boolean := false;
begin
  if p_daily_limit is null or p_daily_limit < 1 or p_daily_limit > 100000 then
    raise exception 'Invalid daily limit' using errcode = '22023';
  end if;
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last limit 1;

  if v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.daily_dispatch_ramp') then
    v_ramp_enabled := true;
    perform pg_advisory_xact_lock(hashtextextended(
      'eva.daily_dispatch_ramp_lock' || ':' || p_device_id::text || ':' || v_day::text, 0));
    v_ramp := private.eva_daily_dispatch_ramp_reserve_company(v_empresa_id, now());
    if coalesce((v_ramp->>'allowed')::boolean, false) is not true then
      return jsonb_build_object('reserved', false, 'day', v_day,
        'limit', least(p_daily_limit, 140), 'reason', v_ramp->>'reason');
    end if;
    v_limit := least(p_daily_limit, 140);
  end if;

  if not private.eva_chip_pool_allows(p_device_id, 'blast') then
    return jsonb_build_object('reserved', false, 'day', v_day, 'limit', v_limit,
      'reason', case when v_empresa_id is not null
        and private.eva_chips_flag(v_empresa_id, 'eva.daily_dispatch_ramp')
        then 'daily_ramp_chip_capacity_exhausted' else 'chip_pool_blast_quota' end);
  end if;
  insert into public.device_daily_usage(device_id, day, sent_count)
  values (p_device_id, v_day, 1)
  on conflict (device_id, day) do update
    set sent_count = public.device_daily_usage.sent_count + 1
    where public.device_daily_usage.sent_count < v_limit
  returning sent_count into v_count;
  if v_count is null then
    if not v_ramp_enabled then
      -- Keep the legacy response shape byte-for-byte compatible while the ramp is off.
      return jsonb_build_object('reserved', false, 'day', v_day, 'limit', v_limit);
    end if;
    return jsonb_build_object('reserved', false, 'day', v_day, 'limit', v_limit,
      'reason', 'daily_ramp_chip_capacity_exhausted');
  end if;
  return jsonb_build_object('reserved', true, 'day', v_day, 'sentCount', v_count, 'limit', v_limit);
end;
$$;
revoke all on function public.eva_reserve_device_send_capacity(uuid, integer) from public, anon, authenticated;
grant execute on function public.eva_reserve_device_send_capacity(uuid, integer) to service_role;

-- Preserve a specific, safe denial reason while rolling back prior reservations in this RPC.
-- SECURITY DEFINER (justificativa): worker valida tenant, campanha e claim antes de reservar atomicamente; EXECUTE restrito a service_role.
create or replace function public.eva_reserve_authorized_whatsapp_device_dispatch(
  p_empresa_id uuid, p_campaign_id uuid, p_delivery_id uuid, p_claim_token uuid,
  p_destination text, p_attempt_key uuid, p_device_id uuid
) returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  c public.blast_campaigns;
  d public.blast_contacts;
  a public.agents;
  b public.agent_devices;
  x public.device_empresa_assignments;
  v jsonb;
  cap jsonb;
  l private.eva_whatsapp_device_dispatch_leases;
  v_campaign_product text;
  v_reason text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  if p_empresa_id is null or p_campaign_id is null or p_delivery_id is null or p_claim_token is null or p_attempt_key is null or p_device_id is null then
    return jsonb_build_object('allowed', false, 'reason', 'invalid_dispatch_request');
  end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases where attempt_key=p_attempt_key for update;
  if found then return jsonb_build_object('allowed', false, 'reason', 'previous_delivery_' || l.state, 'leaseId', l.id); end if;
  select campaign.* into c from public.blast_campaigns campaign
   where campaign.id = p_campaign_id and campaign.empresa_id = p_empresa_id for update;
  if not found or c.agent_id is null or not private.eva_can_access_single_eva_context(p_empresa_id, c.user_id)
     or not private.eva_command_actor_is_clevel(c.user_id) then
    return jsonb_build_object('allowed', false, 'reason', 'dispatch_not_authorized');
  end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases where attempt_key=p_attempt_key for update;
  if found then return jsonb_build_object('allowed', false, 'reason', 'previous_delivery_' || l.state, 'leaseId', l.id); end if;
  select contact.* into d from public.blast_contacts contact
   where contact.id = p_delivery_id and contact.campaign_id = c.id
     and contact.status = 'processing' and contact.claim_token = p_claim_token for update;
  if not found then return jsonb_build_object('allowed', false, 'reason', 'dispatch_not_authorized'); end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases
   where delivery_id = p_delivery_id and state in ('reserved','unknown','confirmed')
   order by created_at desc for update limit 1;
  if found then return jsonb_build_object('allowed', false, 'reason', 'previous_delivery_' || l.state, 'leaseId', l.id); end if;
  select * into a from public.agents where id = c.agent_id and empresa_id = p_empresa_id and status = 'active' for update;
  select pipeline.product_key into v_campaign_product from public.pipelines pipeline
   where pipeline.id = a.crm_pipeline_id and pipeline.empresa_id = p_empresa_id and pipeline.archived_at is null;
  select * into b from public.agent_devices where agent_id = c.agent_id and device_id = p_device_id and lifecycle = 'active' for update;
  select * into x from public.device_empresa_assignments
   where device_id = p_device_id and empresa_id = p_empresa_id and released_at is null for update;
  if v_campaign_product is null or x.product_key is distinct from v_campaign_product then
    return jsonb_build_object('allowed', false, 'reason', 'device_product_mismatch');
  end if;
  if not found or a.id is null or b.device_id is null or b.daily_limit is null or b.daily_limit<1
     or not exists (select 1 from public.devices z where z.id = p_device_id and z.status = 'connected'
       and (z.circuit_open_until is null or z.circuit_open_until <= now())) then
    return jsonb_build_object('allowed', false, 'reason', 'device_not_dispatchable');
  end if;
  begin
    v := public.eva_reserve_authorized_whatsapp_dispatch(
      p_empresa_id, p_campaign_id, p_delivery_id, p_claim_token, p_destination, p_attempt_key);
    if coalesce((v->>'allowed')::boolean, false) is not true then return v; end if;
    cap := public.eva_reserve_device_send_capacity(p_device_id, b.daily_limit);
    if coalesce((cap->>'reserved')::boolean, false) is not true then
      raise exception '%', coalesce(cap->>'reason', 'device_daily_capacity_exhausted') using errcode = 'P0001';
    end if;
    insert into private.eva_whatsapp_device_dispatch_leases
      (empresa_id, campaign_id, delivery_id, claim_token, attempt_key, device_id, agent_id,
       assignment_id, binding_daily_limit, capacity_day)
    values (p_empresa_id, p_campaign_id, p_delivery_id, p_claim_token, p_attempt_key, p_device_id,
      c.agent_id, x.id, b.daily_limit, (cap->>'day')::date)
    returning * into l;
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_reason = message_text;
    if not private.eva_chips_flag(p_empresa_id, 'eva.daily_dispatch_ramp') then
      v_reason := 'device_daily_capacity_exhausted';
    elsif v_reason not in ('device_daily_capacity_exhausted', 'daily_ramp_priority_queue',
      'daily_ramp_limit', 'daily_ramp_chip_capacity_exhausted', 'chip_pool_blast_quota') then
      v_reason := 'device_daily_capacity_exhausted';
    end if;
    return jsonb_build_object('allowed', false, 'reason', v_reason);
  end;
  return jsonb_build_object('allowed', true, 'reason', 'authorized', 'leaseId', l.id, 'deviceId', p_device_id);
end;
$$;
revoke all on function public.eva_reserve_authorized_whatsapp_device_dispatch(uuid, uuid, uuid, uuid, text, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_reserve_authorized_whatsapp_device_dispatch(uuid, uuid, uuid, uuid, text, uuid, uuid)
  to service_role;

notify pgrst, 'reload schema';
commit;
