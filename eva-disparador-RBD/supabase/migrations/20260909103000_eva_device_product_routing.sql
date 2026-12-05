begin;

-- A device has one operational product context.  NULL is deliberately
-- fail-closed for legacy inventory until an EVA operator classifies it.
alter table public.device_empresa_assignments
  add column if not exists product_key text;

alter table public.device_empresa_assignments
  drop constraint if exists device_empresa_assignments_product_key_check;
alter table public.device_empresa_assignments
  add constraint device_empresa_assignments_product_key_check
  check (product_key is null or product_key in ('MOBIMEDICAL', 'FREEMOBI', 'PRECIFICAKM', 'ERP_CLINIC'));

-- Carry forward only an unambiguous, already-active routing context.  Devices
-- without one remain NULL and consequently fail closed until explicitly
-- classified by a C-Level operator through eva_set_device_product.
with inferred as (
  select assignment.id, min(pipeline.product_key) as product_key
  from public.device_empresa_assignments assignment
  join public.agent_devices binding
    on binding.device_id = assignment.device_id
   and binding.lifecycle = 'active'
  join public.agents agent
    on agent.id = binding.agent_id
   and agent.empresa_id = assignment.empresa_id
   and agent.status = 'active'
  join public.pipelines pipeline
    on pipeline.id = agent.crm_pipeline_id
   and pipeline.empresa_id = assignment.empresa_id
   and pipeline.archived_at is null
   and pipeline.product_key in ('MOBIMEDICAL', 'FREEMOBI', 'PRECIFICAKM', 'ERP_CLINIC')
  where assignment.released_at is null
    and assignment.product_key is null
  group by assignment.id
  having count(distinct pipeline.product_key) = 1
)
update public.device_empresa_assignments assignment
set product_key = inferred.product_key,
    updated_at = now()
from inferred
where assignment.id = inferred.id;

create index if not exists device_empresa_assignments_active_product_idx
  on public.device_empresa_assignments (empresa_id, product_key, device_id)
  where released_at is null and product_key is not null;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values (
  'DEVICE_PRODUCT_ASSIGNED',
  'DEVICE',
  'Atribuição governada de produto ao dispositivo',
  'HIGH'
)
on conflict (code) do update set active = true;

create or replace function public.eva_set_device_product(
  p_device_id uuid,
  p_empresa_id uuid,
  p_product_key text
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_assignment public.device_empresa_assignments;
  v_product_key text := upper(trim(coalesce(p_product_key, '')));
begin
  if p_device_id is null or p_empresa_id is null
     or v_product_key not in ('MOBIMEDICAL', 'FREEMOBI', 'PRECIFICAKM', 'ERP_CLINIC') then
    raise exception 'A valid device, operation and product are required' using errcode = '22023';
  end if;
  if v_actor is null
     or not private.eva_is_member(p_empresa_id, v_actor)
     or not private.eva_is_c_level_owner(v_actor) then
    raise exception 'C-Level operation scope required for device product assignment' using errcode = '42501';
  end if;
  if exists (
    select 1 from private.eva_whatsapp_device_dispatch_leases lease
    where lease.device_id = p_device_id and lease.state in ('reserved', 'unknown')
  ) then
    raise exception 'Device has an unresolved dispatch lease' using errcode = '55000';
  end if;
  select * into v_assignment
  from public.device_empresa_assignments
  where device_id = p_device_id and empresa_id = p_empresa_id and released_at is null
  for update;
  if not found then
    raise exception 'Active device assignment not found' using errcode = '22023';
  end if;
  update public.device_empresa_assignments
  set product_key = v_product_key, updated_at = now()
  where id = v_assignment.id;
  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, 'device', p_device_id, 'device.product.assigned', 'DEVICE_PRODUCT_ASSIGNED',
    jsonb_build_object('assignmentId', v_assignment.id, 'productKey', v_product_key, 'externalEffects', false), v_actor
  );
  return jsonb_build_object('deviceId', p_device_id, 'empresaId', p_empresa_id, 'productKey', v_product_key, 'externalEffects', false);
end;
$$;
revoke all on function public.eva_set_device_product(uuid, uuid, text) from public, anon;
grant execute on function public.eva_set_device_product(uuid, uuid, text) to authenticated;

-- Campaign dispatch must use a device whose explicit product matches the
-- campaign agent's active CRM pipeline product.  This applies at the final
-- reservation boundary, after all legacy worker/UI filtering.
create or replace function public.eva_reserve_authorized_whatsapp_device_dispatch(
  p_empresa_id uuid,p_campaign_id uuid,p_delivery_id uuid,p_claim_token uuid,p_destination text,p_attempt_key uuid,p_device_id uuid
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare c public.blast_campaigns; d public.blast_contacts; a public.agents; b public.agent_devices; x public.device_empresa_assignments; v jsonb; cap jsonb; l private.eva_whatsapp_device_dispatch_leases; v_campaign_product text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_empresa_id is null or p_campaign_id is null or p_delivery_id is null or p_claim_token is null or p_attempt_key is null or p_device_id is null then return jsonb_build_object('allowed',false,'reason','invalid_dispatch_request'); end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases where attempt_key=p_attempt_key for update;
  if found then return jsonb_build_object('allowed',false,'reason','previous_delivery_'||l.state,'leaseId',l.id); end if;
  select campaign.* into c from public.blast_campaigns campaign where campaign.id=p_campaign_id and campaign.empresa_id=p_empresa_id for update;
  if not found or c.agent_id is null or not private.eva_can_access_single_eva_context(p_empresa_id,c.user_id) or not private.eva_command_actor_is_clevel(c.user_id) then return jsonb_build_object('allowed',false,'reason','dispatch_not_authorized'); end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases where attempt_key=p_attempt_key for update;
  if found then return jsonb_build_object('allowed',false,'reason','previous_delivery_'||l.state,'leaseId',l.id); end if;
  select contact.* into d from public.blast_contacts contact where contact.id=p_delivery_id and contact.campaign_id=c.id and contact.status='processing' and contact.claim_token=p_claim_token for update;
  if not found then return jsonb_build_object('allowed',false,'reason','dispatch_not_authorized'); end if;
  select * into l from private.eva_whatsapp_device_dispatch_leases where delivery_id=p_delivery_id and state in ('reserved','unknown','confirmed') order by created_at desc for update limit 1;
  if found then return jsonb_build_object('allowed',false,'reason','previous_delivery_'||l.state,'leaseId',l.id); end if;
  select * into a from public.agents where id=c.agent_id and empresa_id=p_empresa_id and status='active' for update;
  select pipeline.product_key into v_campaign_product from public.pipelines pipeline where pipeline.id=a.crm_pipeline_id and pipeline.empresa_id=p_empresa_id and pipeline.archived_at is null;
  select * into b from public.agent_devices where agent_id=c.agent_id and device_id=p_device_id and lifecycle='active' for update;
  select * into x from public.device_empresa_assignments where device_id=p_device_id and empresa_id=p_empresa_id and released_at is null for update;
  if v_campaign_product is null or x.product_key is distinct from v_campaign_product then return jsonb_build_object('allowed',false,'reason','device_product_mismatch'); end if;
  if not found or a.id is null or b.device_id is null or b.daily_limit is null or b.daily_limit<1 or not exists(select 1 from public.devices z where z.id=p_device_id and z.status='connected' and (z.circuit_open_until is null or z.circuit_open_until<=now())) then return jsonb_build_object('allowed',false,'reason','device_not_dispatchable'); end if;
  begin
    v:=public.eva_reserve_authorized_whatsapp_dispatch(p_empresa_id,p_campaign_id,p_delivery_id,p_claim_token,p_destination,p_attempt_key);
    if coalesce((v->>'allowed')::boolean,false) is not true then return v; end if;
    cap:=public.eva_reserve_device_send_capacity(p_device_id,b.daily_limit);
    if coalesce((cap->>'reserved')::boolean,false) is not true then raise exception 'device_daily_capacity_exhausted' using errcode='P0001'; end if;
    insert into private.eva_whatsapp_device_dispatch_leases(empresa_id,campaign_id,delivery_id,claim_token,attempt_key,device_id,agent_id,assignment_id,binding_daily_limit,capacity_day)
    values(p_empresa_id,p_campaign_id,p_delivery_id,p_claim_token,p_attempt_key,p_device_id,c.agent_id,x.id,b.daily_limit,(cap->>'day')::date) returning * into l;
  exception when sqlstate 'P0001' then return jsonb_build_object('allowed',false,'reason','device_daily_capacity_exhausted'); end;
  return jsonb_build_object('allowed',true,'reason','authorized','leaseId',l.id,'deviceId',p_device_id);
end $$;
revoke all on function public.eva_reserve_authorized_whatsapp_device_dispatch(uuid,uuid,uuid,uuid,text,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_reserve_authorized_whatsapp_device_dispatch(uuid,uuid,uuid,uuid,text,uuid,uuid) to service_role;

-- New inbound messages use only the receptive agent whose pipeline product is
-- the product explicitly assigned to the receiving chip. Existing device-bound
-- conversations remain stable so an in-flight care/support conversation is not
-- silently reassigned.
create or replace function public.resolve_inbound_route(p_device_id uuid,p_phone text)
returns table(conversation_id uuid,agent_id uuid,route_reason text,routing_conflict boolean)
language plpgsql stable security definer set search_path=pg_catalog,public,private as $$
declare canonical_phone text; fallback_count integer; fallback_agent_id uuid;
begin
 canonical_phone:=regexp_replace(coalesce(p_phone,''),'\D','','g');
 if canonical_phone !~ '^55[1-9][0-9]9[0-9]{8}$' then return query select null::uuid,null::uuid,'invalid_inbound_phone'::text,false; return; end if;
 return query select c.id,c.agent_id,'conversation'::text,false from public.conversations c join public.agents a on a.id=c.agent_id and a.status='active' where c.device_id=p_device_id and c.archived_at is null and regexp_replace(c.contact_number,'\D','','g')=canonical_phone and c.status in ('active','paused','transferred') order by c.is_waiting_reply desc,c.last_message_at desc nulls last limit 1;
 if found then return; end if;
 return query select null::uuid,campaign.agent_id,'blast'::text,false from public.blast_contacts contact join public.blast_campaigns campaign on campaign.id=contact.campaign_id join public.agents agent on agent.id=campaign.agent_id and agent.status='active' where contact.sent_device_id=p_device_id and contact.status in ('sent','replied','delivery_unknown') and regexp_replace(contact.phone,'\D','','g')=canonical_phone order by contact.sent_at desc nulls last,contact.last_attempt_at desc nulls last limit 1;
 if found then return; end if;
 select count(*),(array_agg(binding.agent_id order by binding.created_at))[1] into fallback_count,fallback_agent_id from public.agent_devices binding join public.agents agent on agent.id=binding.agent_id join public.device_empresa_assignments assignment on assignment.device_id=binding.device_id and assignment.empresa_id=agent.empresa_id and assignment.released_at is null join public.pipelines pipeline on pipeline.id=agent.crm_pipeline_id and pipeline.empresa_id=agent.empresa_id and pipeline.archived_at is null where binding.device_id=p_device_id and binding.lifecycle='active' and agent.status='active' and agent.type='receptive' and assignment.product_key is not null and assignment.product_key=pipeline.product_key;
 if fallback_count=1 then return query select null::uuid,fallback_agent_id,'spontaneous_receptive_product_fallback'::text,false;
 elsif fallback_count>1 then return query select null::uuid,null::uuid,'conflict'::text,true;
 else return query select null::uuid,null::uuid,'inactive_conversation_no_product_agent'::text,false; end if;
end $$;
revoke all on function public.resolve_inbound_route(uuid,text) from public,anon,authenticated;
grant execute on function public.resolve_inbound_route(uuid,text) to service_role;

commit;
