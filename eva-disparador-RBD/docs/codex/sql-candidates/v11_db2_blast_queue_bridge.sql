-- CANDIDATE COMPANION FOR DB2.
-- Bridges the existing blast business ledger to PGMQ without changing contact_status enum.
-- Preserves current campaign cadence: at most one in-flight blast contact per campaign.
-- Campaigns opt in individually; legacy and V11 execution must never consume the same campaign.

alter table public.blast_contacts add column if not exists queued_at timestamptz;
alter table public.blast_contacts add column if not exists queue_message_id bigint;
alter table public.blast_contacts add column if not exists queue_lane text;

alter table public.blast_campaigns add column if not exists dispatch_lane text not null default 'b2b';
alter table public.blast_campaigns add column if not exists queue_kernel_enabled boolean not null default false;

do $$
begin
  if not exists(select 1 from pg_constraint where conname='blast_campaigns_dispatch_lane_check') then
    alter table public.blast_campaigns
      add constraint blast_campaigns_dispatch_lane_check check(dispatch_lane in ('b2b','mei'));
  end if;
end $$;

create index if not exists blast_contacts_queue_planner_idx
  on public.blast_contacts(campaign_id,status,queued_at,next_attempt_at,id)
  where status in ('pending','processing');
create index if not exists blast_contacts_queue_message_idx
  on public.blast_contacts(queue_lane,queue_message_id)
  where queue_message_id is not null;
create index if not exists blast_campaigns_queue_kernel_idx
  on public.blast_campaigns(status,queue_kernel_enabled,started_at,created_at)
  where queue_kernel_enabled;

create or replace function public.eva_queue_set_campaign_kernel(p_campaign_id uuid,p_enabled boolean,p_reason text)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_campaign public.blast_campaigns; v_role text:=coalesce(auth.role(),'');
begin
  if v_role<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Reason required' using errcode='22023'; end if;
  select * into v_campaign from public.blast_campaigns where id=p_campaign_id for update;
  if not found then raise exception 'Campaign not found' using errcode='22023'; end if;
  if p_enabled and not private.eva_external_effect_allowed_internal('whatsapp',v_campaign.empresa_id) then
    raise exception 'External effect is disabled for campaign tenant' using errcode='42501';
  end if;
  update public.blast_campaigns set queue_kernel_enabled=p_enabled where id=p_campaign_id;
  return jsonb_build_object('campaignId',p_campaign_id,'queueKernelEnabled',p_enabled,'reason',trim(p_reason));
end;
$$;

create or replace function public.eva_queue_enqueue_next_blast_contact(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private,pgmq
as $$
declare
  v_campaign public.blast_campaigns;
  v_contact public.blast_contacts;
  v_queue_name text;
  v_queue_id bigint;
  v_message jsonb;
begin
  select * into v_campaign from public.blast_campaigns where id=p_campaign_id for share;
  if not found or v_campaign.status<>'running' then return jsonb_build_object('queued',0,'reason','campaign_not_running'); end if;
  if not v_campaign.queue_kernel_enabled then return jsonb_build_object('queued',0,'reason','campaign_not_opted_in'); end if;
  if not private.eva_external_effect_allowed_internal('whatsapp',v_campaign.empresa_id) then return jsonb_build_object('queued',0,'reason','external_effect_disabled'); end if;
  if not public.blast_send_window_open(v_campaign.send_timezone,v_campaign.send_window_start,v_campaign.send_window_end,v_campaign.send_weekdays,now()) then return jsonb_build_object('queued',0,'reason','send_window_closed'); end if;

  -- Preserve the legacy one-contact-per-campaign cadence. A PGMQ message is durable,
  -- so do not enqueue a second contact while one is already in transport.
  if exists(
    select 1 from public.blast_contacts c
    where c.campaign_id=v_campaign.id and c.queue_message_id is not null
      and c.status in ('pending','processing')
  ) then
    return jsonb_build_object('queued',0,'reason','campaign_has_inflight_job');
  end if;

  select c.* into v_contact
  from public.blast_contacts c
  where c.campaign_id=v_campaign.id
    and c.queued_at is null
    and (
      (c.status='pending' and coalesce(c.next_attempt_at,now())<=now())
      or (c.status='processing' and c.claimed_at<now()-interval '10 minutes')
    )
    and (
      not v_campaign.warmup_enabled
      or (
        c.warmup_state='ready'
        and c.warmup_simulated_at is not null
        and c.warmup_added_at<=now()-interval '24 hours'
        and (v_campaign.warmup_mode='single' or c.dispatch_released_at is not null)
      )
    )
  order by coalesce(c.next_attempt_at,c.claimed_at,v_campaign.created_at),c.id
  for update skip locked
  limit 1;

  if not found then return jsonb_build_object('queued',0,'reason','no_eligible_contact'); end if;
  if v_contact.status='processing' then
    update public.blast_contacts
    set status='pending',claimed_at=null,claim_token=null,error_message=null
    where id=v_contact.id;
  end if;

  v_queue_name:=case v_campaign.dispatch_lane when 'mei' then 'eva_outbound_mei' else 'eva_outbound_b2b' end;
  v_message:=jsonb_build_object(
    'v',1,
    'job_type','blast_contact',
    'empresa_id',v_campaign.empresa_id::text,
    'aggregate_id',v_contact.id::text,
    'correlation_id',gen_random_uuid()::text,
    'campaign_id',v_campaign.id::text,
    'created_at',now()::text
  );
  v_queue_id:=public.eva_queue_send(v_queue_name,v_message,0);
  update public.blast_contacts
  set queued_at=now(),queue_message_id=v_queue_id,queue_lane=v_queue_name
  where id=v_contact.id;
  return jsonb_build_object('queued',1,'queue',v_queue_name,'campaignId',v_campaign.id,'contactId',v_contact.id,'queueMessageId',v_queue_id);
end;
$$;

create or replace function public.eva_queue_plan_running_blasts(p_campaign_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_campaign record; v_result jsonb; v_total integer:=0; v_campaigns integer:=0; v_results jsonb:='[]'::jsonb;
begin
  if p_campaign_limit not between 1 and 500 then raise exception 'Invalid planner policy' using errcode='22023'; end if;
  for v_campaign in
    select id from public.blast_campaigns
    where status='running' and queue_kernel_enabled
    order by started_at nulls first,created_at
    limit p_campaign_limit
  loop
    v_result:=public.eva_queue_enqueue_next_blast_contact(v_campaign.id);
    v_total:=v_total+coalesce((v_result->>'queued')::integer,0);
    v_campaigns:=v_campaigns+1;
    v_results:=v_results||jsonb_build_array(v_result);
  end loop;
  return jsonb_build_object('campaignsChecked',v_campaigns,'contactsQueued',v_total,'results',v_results);
end;
$$;

revoke all on function public.eva_queue_set_campaign_kernel(uuid,boolean,text) from public,anon,authenticated;
revoke all on function public.eva_queue_enqueue_next_blast_contact(uuid) from public,anon,authenticated;
revoke all on function public.eva_queue_plan_running_blasts(integer) from public,anon,authenticated;
grant execute on function public.eva_queue_set_campaign_kernel(uuid,boolean,text) to service_role;
grant execute on function public.eva_queue_enqueue_next_blast_contact(uuid) to service_role;
grant execute on function public.eva_queue_plan_running_blasts(integer) to service_role;
