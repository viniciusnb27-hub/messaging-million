-- Device selection is an EVA inventory decision.  This adds a forward-only
-- lease around the existing destination/opt-out reservation; the legacy RPC
-- remains available until every worker has moved to this contract.
begin;

create table if not exists private.eva_whatsapp_device_dispatch_leases (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  campaign_id uuid not null references public.blast_campaigns(id) on delete restrict,
  delivery_id uuid not null references public.blast_contacts(id) on delete restrict,
  claim_token uuid not null,
  attempt_key uuid not null,
  device_id uuid not null references public.devices(id) on delete restrict,
  agent_id uuid not null references public.agents(id) on delete restrict,
  assignment_id uuid not null references public.device_empresa_assignments(id) on delete restrict,
  binding_daily_limit integer not null check (binding_daily_limit between 1 and 100000),
  capacity_day date not null,
  state text not null default 'reserved' check (state in ('reserved','confirmed','rejected','unknown')),
  capacity_released_at timestamptz,
  finalized_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (delivery_id, attempt_key),
  unique (attempt_key)
);
create index if not exists eva_whatsapp_device_dispatch_leases_open_device_idx
  on private.eva_whatsapp_device_dispatch_leases(device_id,created_at)
  where state in ('reserved','unknown');
create index if not exists eva_whatsapp_device_dispatch_leases_open_binding_idx
  on private.eva_whatsapp_device_dispatch_leases(agent_id,device_id,created_at)
  where state in ('reserved','unknown');
alter table private.eva_whatsapp_device_dispatch_leases enable row level security;
revoke all on private.eva_whatsapp_device_dispatch_leases from public, anon, authenticated, service_role;

create or replace function private.eva_block_open_device_dispatch_lease()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private as $$
begin
  if tg_table_name='agents' then
    if tg_op='UPDATE' and new.status is distinct from old.status and new.status::text<>'active'
       and exists(select 1 from private.eva_whatsapp_device_dispatch_leases l where l.agent_id=old.id and l.state in ('reserved','unknown')) then
      raise exception 'open whatsapp device dispatch lease blocks agent inactivation' using errcode='55000';
    end if;
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  if exists(select 1 from private.eva_whatsapp_device_dispatch_leases l
    where l.device_id in (old.device_id, case when tg_op='DELETE' then old.device_id else new.device_id end)
      and l.state in ('reserved','unknown')) then
    if tg_table_name='device_empresa_assignments' and tg_op='DELETE' then
      raise exception 'open whatsapp device dispatch lease blocks assignment release or rebind' using errcode='55000';
    end if;
    if tg_table_name='device_empresa_assignments' and tg_op='UPDATE'
       and (new.released_at is distinct from old.released_at or new.empresa_id is distinct from old.empresa_id or new.device_id is distinct from old.device_id) then
      raise exception 'open whatsapp device dispatch lease blocks assignment release or rebind' using errcode='55000';
    end if;
    if tg_table_name='agent_devices' and tg_op='DELETE' then
      raise exception 'open whatsapp device dispatch lease blocks binding drain, deletion or move' using errcode='55000';
    end if;
    if tg_table_name='agent_devices' and tg_op='UPDATE'
       and (new.lifecycle is distinct from old.lifecycle or new.agent_id is distinct from old.agent_id or new.device_id is distinct from old.device_id) then
      raise exception 'open whatsapp device dispatch lease blocks binding drain, deletion or move' using errcode='55000';
    end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
revoke all on function private.eva_block_open_device_dispatch_lease() from public,anon,authenticated,service_role;
drop trigger if exists eva_block_open_dispatch_lease_assignment on public.device_empresa_assignments;
create trigger eva_block_open_dispatch_lease_assignment before update or delete on public.device_empresa_assignments for each row execute function private.eva_block_open_device_dispatch_lease();
drop trigger if exists eva_block_open_dispatch_lease_binding on public.agent_devices;
create trigger eva_block_open_dispatch_lease_binding before update or delete on public.agent_devices for each row execute function private.eva_block_open_device_dispatch_lease();
drop trigger if exists eva_block_open_dispatch_lease_agent on public.agents;
create trigger eva_block_open_dispatch_lease_agent before update on public.agents for each row execute function private.eva_block_open_device_dispatch_lease();

create or replace function public.eva_reserve_authorized_whatsapp_device_dispatch(
  p_empresa_id uuid,p_campaign_id uuid,p_delivery_id uuid,p_claim_token uuid,p_destination text,p_attempt_key uuid,p_device_id uuid
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare c public.blast_campaigns; d public.blast_contacts; a public.agents; b public.agent_devices; x public.device_empresa_assignments; v jsonb; cap jsonb; l private.eva_whatsapp_device_dispatch_leases;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_empresa_id is null or p_campaign_id is null or p_delivery_id is null or p_claim_token is null or p_attempt_key is null or p_device_id is null then return jsonb_build_object('allowed',false,'reason','invalid_dispatch_request'); end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases where attempt_key=p_attempt_key for update;
  if found then
    return jsonb_build_object('allowed',false,'reason','previous_delivery_'||l.state,'leaseId',l.id);
  end if;
  select campaign.* into c from public.blast_campaigns campaign where campaign.id=p_campaign_id and campaign.empresa_id=p_empresa_id for update;
  if not found or c.agent_id is null or not private.eva_can_access_single_eva_context(p_empresa_id,c.user_id)
     or not private.eva_command_actor_is_clevel(c.user_id) then return jsonb_build_object('allowed',false,'reason','dispatch_not_authorized'); end if;
  -- The initial attempt-key lookup is only an optimistic fast path.  Recheck
  -- after the campaign lock serializes two workers claiming the same attempt.
  select * into l from private.eva_whatsapp_device_dispatch_leases where attempt_key=p_attempt_key for update;
  if found then
    return jsonb_build_object('allowed',false,'reason','previous_delivery_'||l.state,'leaseId',l.id);
  end if;
  select contact.* into d from public.blast_contacts contact where contact.id=p_delivery_id and contact.campaign_id=c.id and contact.status='processing' and contact.claim_token=p_claim_token for update;
  if not found then return jsonb_build_object('allowed',false,'reason','dispatch_not_authorized'); end if;
  -- A new UUID is not permission to retry a provider attempt.  Any unresolved
  -- or confirmed lease for this delivery is a durable no-resend boundary.
  select * into l from private.eva_whatsapp_device_dispatch_leases
    where delivery_id=p_delivery_id and state in ('reserved','unknown','confirmed')
    order by created_at desc for update limit 1;
  if found then return jsonb_build_object('allowed',false,'reason','previous_delivery_'||l.state,'leaseId',l.id); end if;
  select * into a from public.agents where id=c.agent_id and empresa_id=p_empresa_id and status='active' for update;
  select * into b from public.agent_devices where agent_id=c.agent_id and device_id=p_device_id and lifecycle='active' for update;
  select * into x from public.device_empresa_assignments where device_id=p_device_id and empresa_id=p_empresa_id and released_at is null for update;
  if not found or a.id is null or b.device_id is null or b.daily_limit is null or b.daily_limit<1
     or not exists(select 1 from public.devices z where z.id=p_device_id and z.status='connected' and (z.circuit_open_until is null or z.circuit_open_until<=now())) then return jsonb_build_object('allowed',false,'reason','device_not_dispatchable'); end if;
  -- Capacity failure must roll back the delegated destination reservation.
  -- A PL/pgSQL exception block is a savepoint, so no allowlist slot is spent.
  begin
    v:=public.eva_reserve_authorized_whatsapp_dispatch(p_empresa_id,p_campaign_id,p_delivery_id,p_claim_token,p_destination,p_attempt_key);
    if coalesce((v->>'allowed')::boolean,false) is not true then return v; end if;
    cap:=public.eva_reserve_device_send_capacity(p_device_id,b.daily_limit);
    if coalesce((cap->>'reserved')::boolean,false) is not true then raise exception 'device_daily_capacity_exhausted' using errcode='P0001'; end if;
  insert into private.eva_whatsapp_device_dispatch_leases(empresa_id,campaign_id,delivery_id,claim_token,attempt_key,device_id,agent_id,assignment_id,binding_daily_limit,capacity_day)
    values(p_empresa_id,p_campaign_id,p_delivery_id,p_claim_token,p_attempt_key,p_device_id,c.agent_id,x.id,b.daily_limit,(cap->>'day')::date) returning * into l;
  exception when sqlstate 'P0001' then
    return jsonb_build_object('allowed',false,'reason','device_daily_capacity_exhausted');
  end;
  return jsonb_build_object('allowed',true,'reason','authorized','leaseId',l.id,'deviceId',p_device_id);
end $$;

create or replace function public.eva_finalize_authorized_whatsapp_device_dispatch(p_attempt_key uuid,p_outcome text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare l private.eva_whatsapp_device_dispatch_leases;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_attempt_key is null or p_outcome is null or p_outcome not in ('confirmed','rejected','unknown') then raise exception 'invalid_dispatch_finalizer' using errcode='22023'; end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases where attempt_key=p_attempt_key for update;
  if not found then return jsonb_build_object('finalized',false,'reason','lease_not_found'); end if;
  if l.state in ('confirmed','rejected') then
    if l.state=p_outcome then return jsonb_build_object('finalized',true,'idempotent',true,'state',l.state); end if;
    return jsonb_build_object('finalized',false,'reason','finalizer_conflict','state',l.state);
  end if;
  -- UNKNOWN is durable and blocks movement, but an explicit later provider
  -- reconciliation may resolve it exactly once to confirmed or rejected.
  if l.state='unknown' and p_outcome='unknown' then return jsonb_build_object('finalized',true,'idempotent',true,'state','unknown'); end if;
  if p_outcome='rejected' then
    -- Reconciliation may occur tomorrow; release exactly the day originally
    -- reserved, never the current São Paulo day.
    update public.device_daily_usage set sent_count=greatest(0,sent_count-1)
      where device_id=l.device_id and day=l.capacity_day;
    update private.eva_whatsapp_device_dispatch_leases set state='rejected',capacity_released_at=now(),finalized_at=now(),updated_at=now() where id=l.id;
  elsif p_outcome='confirmed' then
    update private.eva_whatsapp_device_dispatch_leases set state='confirmed',finalized_at=now(),updated_at=now() where id=l.id;
  else
    update private.eva_whatsapp_device_dispatch_leases set state='unknown',finalized_at=now(),updated_at=now() where id=l.id;
  end if;
  return jsonb_build_object('finalized',true,'idempotent',false,'state',p_outcome);
end $$;
revoke all on function public.eva_reserve_authorized_whatsapp_device_dispatch(uuid,uuid,uuid,uuid,text,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_reserve_authorized_whatsapp_device_dispatch(uuid,uuid,uuid,uuid,text,uuid,uuid) to service_role;
revoke all on function public.eva_finalize_authorized_whatsapp_device_dispatch(uuid,text) from public,anon,authenticated;
grant execute on function public.eva_finalize_authorized_whatsapp_device_dispatch(uuid,text) to service_role;
commit;
