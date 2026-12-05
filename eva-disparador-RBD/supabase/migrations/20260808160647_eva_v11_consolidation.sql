-- EVA V11 DB5 consolidation
-- Generated with Supabase CLI; candidate source: docs/codex/sql-candidates/v11_db5_consolidation.sql

-- EVA V11 CONSOLIDATION CANDIDATE
-- Additive/idempotent hardening after the four CLI-generated V11 foundation migrations.
-- No feature is enabled by this migration and no external payment/message is initiated.

create schema if not exists private;

-- -----------------------------------------------------------------------------
-- 1. V11 authorization: legacy admin does NOT imply V11 wildcard.
-- -----------------------------------------------------------------------------
create or replace function private.eva_effective_capabilities(p_empresa_id uuid,p_user_id uuid)
returns text[]
language sql
security definer
set search_path=pg_catalog,public,private
as $$
with role_caps(capability) as (
  select 'sales.workspace.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller'))
  union all select 'sales.claim' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'goals.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller','franchise_manager','c_level'))
  union all select 'franchise.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.finance.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.bi.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'executive.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'org.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'finance.management.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'finance.dre.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
  union all select 'bi.executive.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='c_level')
), template_caps(capability) as (
  select unnest(t.capabilities)
  from private.eva_org_positions p
  join private.eva_capability_templates t on t.template_key=p.capability_template_key and t.active
  where p.empresa_id=p_empresa_id and p.user_id=p_user_id and p.active
    and p.active_from<=current_date and (p.active_until is null or p.active_until>=current_date)
), grants as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='grant'
), denies as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='deny'
), all_caps as (
  select capability from role_caps
  union select capability from template_caps
  union select capability from grants
)
select coalesce(
  array_agg(distinct capability order by capability)
    filter(where capability not in(select capability from denies)),
  '{}'::text[]
)
from all_caps;
$$;

comment on function private.eva_effective_capabilities(uuid,uuid) is
'V11 scoped authorization. Legacy admin does not imply V11 wildcard; full access comes from explicit ceo_full or capability override.';

-- -----------------------------------------------------------------------------
-- 2. Scoped feature flags and audit.
-- -----------------------------------------------------------------------------
create table if not exists private.eva_feature_flag_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  flag_key text not null,
  previous_value jsonb,
  new_value jsonb not null,
  reason text not null,
  actor_user_id uuid references auth.users(id),
  actor_role text not null,
  created_at timestamptz not null default now()
);

create or replace function public.eva_admin_set_feature_flag(
  p_empresa_id uuid,
  p_flag_key text,
  p_enabled boolean,
  p_allowed_user_ids uuid[] default null,
  p_allowed_position_keys text[] default null,
  p_allowed_business_unit_ids uuid[] default null,
  p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_role text:=coalesce(auth.role(),'');
  v_previous jsonb;
  v_config jsonb;
  v_new jsonb;
begin
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Motivo obrigatorio' using errcode='22023'; end if;
  if not exists(select 1 from private.eva_feature_flag_defaults where flag_key=p_flag_key) then raise exception 'Feature flag desconhecida' using errcode='22023'; end if;
  if v_role<>'service_role' and (v_user is null or '*'<>all(private.eva_effective_capabilities(p_empresa_id,v_user))) then
    raise exception 'Sem permissao para feature flags' using errcode='42501';
  end if;
  select to_jsonb(o) into v_previous from private.eva_feature_flag_overrides o where o.empresa_id=p_empresa_id and o.flag_key=p_flag_key;
  v_config:=jsonb_strip_nulls(jsonb_build_object(
    'allowed_user_ids',case when p_allowed_user_ids is null then null else to_jsonb(p_allowed_user_ids) end,
    'allowed_position_keys',case when p_allowed_position_keys is null then null else to_jsonb(p_allowed_position_keys) end,
    'allowed_business_unit_ids',case when p_allowed_business_unit_ids is null then null else to_jsonb(p_allowed_business_unit_ids) end
  ));
  v_new:=jsonb_build_object('enabled',p_enabled,'config',v_config);
  insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled,config,updated_by,updated_at)
  values(p_empresa_id,p_flag_key,p_enabled,v_config,v_user,now())
  on conflict(empresa_id,flag_key) do update
    set enabled=excluded.enabled,config=excluded.config,updated_by=excluded.updated_by,updated_at=now();
  insert into private.eva_feature_flag_audit(empresa_id,flag_key,previous_value,new_value,reason,actor_user_id,actor_role)
  values(p_empresa_id,p_flag_key,v_previous,v_new,trim(p_reason),v_user,v_role);
  return v_new;
end;
$$;

create or replace function public.eva_admin_feature_flag_status(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_role text:=coalesce(auth.role(),''); v_rows jsonb;
begin
  if v_role<>'service_role' and (v_user is null or '*'<>all(private.eva_effective_capabilities(p_empresa_id,v_user))) then
    raise exception 'Sem permissao para feature flags' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'flagKey',d.flag_key,'defaultEnabled',d.enabled,'enabled',coalesce(o.enabled,d.enabled),
    'config',coalesce(o.config,d.config),'updatedAt',o.updated_at,'updatedBy',o.updated_by
  ) order by d.flag_key),'[]'::jsonb) into v_rows
  from private.eva_feature_flag_defaults d
  left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id;
  return jsonb_build_object('empresaId',p_empresa_id,'flags',v_rows);
end;
$$;

create or replace function public.eva_my_runtime_context(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_roles text[]; v_positions text[]; v_caps text[]; v_units uuid[]; v_flags jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not exists(
    select 1 from public.crm_empresa_members m
    join public.crm_empresas e on e.id=m.empresa_id
    where m.empresa_id=p_empresa_id and m.user_id=v_user and m.active and e.active
  ) then raise exception 'Operacao nao autorizada' using errcode='42501'; end if;
  select coalesce(array_agg(role::text order by role::text),'{}') into v_roles from public.user_roles where user_id=v_user;
  select coalesce(array_agg(distinct position_key order by position_key),'{}') into v_positions
  from private.eva_org_positions
  where empresa_id=p_empresa_id and user_id=v_user and active and active_from<=current_date and (active_until is null or active_until>=current_date);
  v_caps:=private.eva_effective_capabilities(p_empresa_id,v_user);
  select coalesce(array_agg(distinct u.id order by u.id),'{}'::uuid[]) into v_units
  from private.eva_business_units u
  where u.empresa_id=p_empresa_id and u.active and (
    '*'=any(v_caps) or 'franchise.read.all'=any(v_caps) or 'finance.units.read'=any(v_caps)
    or u.franchise_owner_user_id=v_user or u.supervisor_user_id=v_user
    or exists(select 1 from public.commercial_team_members tm where tm.team_id=u.source_commercial_team_id and tm.seller_user_id=v_user and tm.active)
  );
  select coalesce(jsonb_object_agg(d.flag_key,
    case
      when not coalesce(o.enabled,d.enabled) then false
      when o.empresa_id is null then d.enabled
      when jsonb_array_length(coalesce(o.config->'allowed_user_ids','[]'::jsonb))=0
       and jsonb_array_length(coalesce(o.config->'allowed_position_keys','[]'::jsonb))=0
       and jsonb_array_length(coalesce(o.config->'allowed_business_unit_ids','[]'::jsonb))=0 then true
      when (o.config->'allowed_user_ids') ? v_user::text then true
      when exists(select 1 from unnest(v_positions) p where (o.config->'allowed_position_keys') ? p) then true
      when exists(select 1 from unnest(v_units) u where (o.config->'allowed_business_unit_ids') ? u::text) then true
      else false
    end
  ),'{}'::jsonb) into v_flags
  from private.eva_feature_flag_defaults d
  left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id;
  return jsonb_build_object(
    'userId',v_user,'empresaId',p_empresa_id,'roles',v_roles,'positionKeys',v_positions,
    'capabilities',v_caps,'businessUnitIds',v_units,
    'primaryBusinessUnitId',case when cardinality(v_units)>0 then v_units[1] else null end,
    'featureFlags',v_flags
  );
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. Queue/dispatch hardening.
-- -----------------------------------------------------------------------------
alter table public.blast_contacts add column if not exists queued_at timestamptz;
alter table public.blast_contacts add column if not exists queue_message_id bigint;
alter table public.blast_contacts add column if not exists queue_lane text;
alter table public.blast_campaigns add column if not exists dispatch_lane text not null default 'b2b';
alter table public.blast_campaigns add column if not exists queue_kernel_enabled boolean not null default false;

do $$ begin
  if not exists(select 1 from pg_constraint where conname='blast_campaigns_dispatch_lane_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_dispatch_lane_check check(dispatch_lane in ('b2b','mei'));
  end if;
end $$;

create index if not exists blast_contacts_queue_planner_idx
  on public.blast_contacts(campaign_id,status,queued_at,next_attempt_at,id)
  where status in ('pending','processing');
create index if not exists blast_contacts_queue_message_idx
  on public.blast_contacts(queue_lane,queue_message_id) where queue_message_id is not null;
create index if not exists blast_campaigns_queue_kernel_idx
  on public.blast_campaigns(status,queue_kernel_enabled,started_at,created_at) where queue_kernel_enabled;

create table if not exists private.eva_delivery_effect_locks (
  effect_type text not null,
  aggregate_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id),
  status text not null check(status in ('started','confirmed','rejected','unknown')),
  attempt_key uuid not null,
  provider_message_id text,
  safe_error text,
  started_at timestamptz not null default now(),
  resolved_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key(effect_type,aggregate_id)
);
create index if not exists eva_delivery_effect_locks_status_idx on private.eva_delivery_effect_locks(status,updated_at);

create or replace function public.eva_external_effect_begin(p_effect_type text,p_aggregate_id uuid,p_empresa_id uuid,p_attempt_key uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v private.eva_delivery_effect_locks;
begin
  if p_attempt_key is null or p_aggregate_id is null or nullif(trim(coalesce(p_effect_type,'')),'') is null then raise exception 'Invalid effect lock' using errcode='22023'; end if;
  select * into v from private.eva_delivery_effect_locks where effect_type=p_effect_type and aggregate_id=p_aggregate_id for update;
  if not found then
    insert into private.eva_delivery_effect_locks(effect_type,aggregate_id,empresa_id,status,attempt_key)
    values(p_effect_type,p_aggregate_id,p_empresa_id,'started',p_attempt_key) returning * into v;
    return jsonb_build_object('allowed',true,'status',v.status,'attemptKey',v.attempt_key);
  end if;
  if v.empresa_id<>p_empresa_id then raise exception 'Cross-tenant effect lock' using errcode='42501'; end if;
  if v.status='rejected' then
    update private.eva_delivery_effect_locks
    set status='started',attempt_key=p_attempt_key,provider_message_id=null,safe_error=null,started_at=now(),resolved_at=null,updated_at=now()
    where effect_type=p_effect_type and aggregate_id=p_aggregate_id returning * into v;
    return jsonb_build_object('allowed',true,'status',v.status,'attemptKey',v.attempt_key);
  end if;
  return jsonb_build_object('allowed',false,'status',v.status,'attemptKey',v.attempt_key,'providerMessageId',v.provider_message_id,'safeError',v.safe_error,'startedAt',v.started_at);
end; $$;

create or replace function public.eva_external_effect_finish(p_effect_type text,p_aggregate_id uuid,p_attempt_key uuid,p_status text,p_provider_message_id text default null,p_safe_error text default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v private.eva_delivery_effect_locks;
begin
  if p_status not in ('confirmed','rejected','unknown') then raise exception 'Invalid effect outcome' using errcode='22023'; end if;
  update private.eva_delivery_effect_locks
  set status=p_status,provider_message_id=p_provider_message_id,safe_error=left(p_safe_error,500),resolved_at=now(),updated_at=now()
  where effect_type=p_effect_type and aggregate_id=p_aggregate_id and attempt_key=p_attempt_key and status='started'
  returning * into v;
  if not found then
    select * into v from private.eva_delivery_effect_locks where effect_type=p_effect_type and aggregate_id=p_aggregate_id;
    if not found then raise exception 'Effect lock missing' using errcode='22023'; end if;
  end if;
  return jsonb_build_object('status',v.status,'providerMessageId',v.provider_message_id,'safeError',v.safe_error,'attemptKey',v.attempt_key,'startedAt',v.started_at,'resolvedAt',v.resolved_at);
end; $$;

create or replace function public.eva_external_effect_status(p_effect_type text,p_aggregate_id uuid,p_empresa_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v private.eva_delivery_effect_locks;
begin
  select * into v from private.eva_delivery_effect_locks where effect_type=p_effect_type and aggregate_id=p_aggregate_id and empresa_id=p_empresa_id;
  if not found then return null; end if;
  return jsonb_build_object('status',v.status,'attemptKey',v.attempt_key,'providerMessageId',v.provider_message_id,'safeError',v.safe_error,'startedAt',v.started_at,'resolvedAt',v.resolved_at,'updatedAt',v.updated_at);
end; $$;

create or replace function public.eva_reserve_device_send_capacity(p_device_id uuid,p_daily_limit integer)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare v_day date:=(now() at time zone 'America/Sao_Paulo')::date; v_count integer;
begin
  if p_daily_limit is null or p_daily_limit<1 or p_daily_limit>100000 then raise exception 'Invalid daily limit' using errcode='22023'; end if;
  insert into public.device_daily_usage(device_id,day,sent_count)
  values(p_device_id,v_day,1)
  on conflict(device_id,day) do update set sent_count=public.device_daily_usage.sent_count+1
  where public.device_daily_usage.sent_count<p_daily_limit
  returning sent_count into v_count;
  if v_count is null then return jsonb_build_object('reserved',false,'day',v_day,'limit',p_daily_limit); end if;
  return jsonb_build_object('reserved',true,'day',v_day,'sentCount',v_count,'limit',p_daily_limit);
end; $$;

create or replace function public.eva_release_device_send_capacity(p_device_id uuid)
returns integer language plpgsql security definer set search_path=pg_catalog,public as $$
declare v_day date:=(now() at time zone 'America/Sao_Paulo')::date; v_count integer;
begin
  update public.device_daily_usage set sent_count=greatest(0,sent_count-1)
  where device_id=p_device_id and day=v_day returning sent_count into v_count;
  return coalesce(v_count,0);
end; $$;

create or replace function public.eva_queue_set_campaign_kernel(p_campaign_id uuid,p_enabled boolean,p_reason text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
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
end; $$;

create or replace function public.eva_queue_enqueue_next_blast_contact(p_campaign_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private,pgmq as $$
declare v_campaign public.blast_campaigns; v_contact public.blast_contacts; v_queue_name text; v_queue_id bigint; v_message jsonb;
begin
  select * into v_campaign from public.blast_campaigns where id=p_campaign_id for share;
  if not found or v_campaign.status<>'running' then return jsonb_build_object('queued',0,'reason','campaign_not_running'); end if;
  if not v_campaign.queue_kernel_enabled then return jsonb_build_object('queued',0,'reason','campaign_not_opted_in'); end if;
  if not private.eva_external_effect_allowed_internal('whatsapp',v_campaign.empresa_id) then return jsonb_build_object('queued',0,'reason','external_effect_disabled'); end if;
  if not public.blast_send_window_open(v_campaign.send_timezone,v_campaign.send_window_start,v_campaign.send_window_end,v_campaign.send_weekdays,now()) then return jsonb_build_object('queued',0,'reason','send_window_closed'); end if;
  if exists(select 1 from public.blast_contacts c where c.campaign_id=v_campaign.id and c.queue_message_id is not null and c.status in ('pending','processing')) then
    return jsonb_build_object('queued',0,'reason','campaign_has_inflight_job');
  end if;
  select c.* into v_contact
  from public.blast_contacts c
  where c.campaign_id=v_campaign.id and c.queued_at is null
    and ((c.status='pending' and coalesce(c.next_attempt_at,now())<=now()) or (c.status='processing' and c.claimed_at<now()-interval '10 minutes'))
    and (not v_campaign.warmup_enabled or (c.warmup_state='ready' and c.warmup_simulated_at is not null and c.warmup_added_at<=now()-interval '24 hours' and (v_campaign.warmup_mode='single' or c.dispatch_released_at is not null)))
  order by coalesce(c.next_attempt_at,c.claimed_at,v_campaign.created_at),c.id for update skip locked limit 1;
  if not found then return jsonb_build_object('queued',0,'reason','no_eligible_contact'); end if;
  if v_contact.status='processing' then update public.blast_contacts set status='pending',claimed_at=null,claim_token=null,error_message=null where id=v_contact.id; end if;
  v_queue_name:=case v_campaign.dispatch_lane when 'mei' then 'eva_outbound_mei' else 'eva_outbound_b2b' end;
  v_message:=jsonb_build_object('v',1,'job_type','blast_contact','empresa_id',v_campaign.empresa_id::text,'aggregate_id',v_contact.id::text,'correlation_id',gen_random_uuid()::text,'campaign_id',v_campaign.id::text,'created_at',now()::text);
  v_queue_id:=public.eva_queue_send(v_queue_name,v_message,0);
  update public.blast_contacts set queued_at=now(),queue_message_id=v_queue_id,queue_lane=v_queue_name where id=v_contact.id;
  return jsonb_build_object('queued',1,'queue',v_queue_name,'campaignId',v_campaign.id,'contactId',v_contact.id,'queueMessageId',v_queue_id);
end; $$;

create or replace function public.eva_queue_plan_running_blasts(p_campaign_limit integer default 100)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_campaign record; v_result jsonb; v_total integer:=0; v_campaigns integer:=0; v_results jsonb:='[]'::jsonb;
begin
  if p_campaign_limit not between 1 and 500 then raise exception 'Invalid planner policy' using errcode='22023'; end if;
  for v_campaign in select id from public.blast_campaigns where status='running' and queue_kernel_enabled order by started_at nulls first,created_at limit p_campaign_limit loop
    v_result:=public.eva_queue_enqueue_next_blast_contact(v_campaign.id);
    v_total:=v_total+coalesce((v_result->>'queued')::integer,0); v_campaigns:=v_campaigns+1; v_results:=v_results||jsonb_build_array(v_result);
  end loop;
  return jsonb_build_object('campaignsChecked',v_campaigns,'contactsQueued',v_total,'results',v_results);
end; $$;

create or replace function public.claim_blast_contacts(p_campaign_id uuid,p_limit integer,p_worker_id uuid)
returns setof public.blast_contacts language plpgsql security definer set search_path='pg_catalog','public','private' as $$
declare campaign_row public.blast_campaigns;
begin
  if p_limit is null or p_limit<1 or p_limit>50 or p_worker_id is null then raise exception 'invalid claim request' using errcode='22023'; end if;
  select * into campaign_row from public.blast_campaigns where id=p_campaign_id;
  if campaign_row.id is null or campaign_row.queue_kernel_enabled or not private.eva_external_effect_allowed_internal('whatsapp',campaign_row.empresa_id) then return; end if;
  if not public.blast_send_window_open(campaign_row.send_timezone,campaign_row.send_window_start,campaign_row.send_window_end,campaign_row.send_weekdays,now()) then return; end if;
  return query
  with candidates as (
    select contact.id
    from public.blast_contacts contact join public.blast_campaigns campaign on campaign.id=contact.campaign_id
    where campaign.id=p_campaign_id and campaign.status='running' and not campaign.queue_kernel_enabled
      and (not campaign.warmup_enabled or (contact.warmup_state='ready' and contact.warmup_simulated_at is not null and contact.warmup_added_at<=now()-interval '24 hours' and (campaign.warmup_mode='single' or contact.dispatch_released_at is not null)))
      and ((contact.status='pending' and coalesce(contact.next_attempt_at,now())<=now()) or (contact.status='processing' and contact.claimed_at<now()-interval '10 minutes'))
    order by coalesce(contact.next_attempt_at,contact.claimed_at,campaign.created_at),contact.id
    for update of contact skip locked limit p_limit
  )
  update public.blast_contacts contact
  set status='processing',claimed_at=now(),claim_token=p_worker_id,attempt_count=contact.attempt_count+1,last_attempt_at=now(),error_message=null
  from candidates where contact.id=candidates.id returning contact.*;
end; $$;

create or replace function public.eva_blast_schedule_next_contact(p_campaign_id uuid,p_delay_seconds integer)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $$
declare v_id uuid;
begin
  if p_delay_seconds<0 or p_delay_seconds>86400 then raise exception 'Invalid blast delay' using errcode='22023'; end if;
  select c.id into v_id from public.blast_contacts c where c.campaign_id=p_campaign_id and c.status='pending' and c.queued_at is null order by coalesce(c.next_attempt_at,c.created_at),c.id for update skip locked limit 1;
  if v_id is null then return null; end if;
  update public.blast_contacts set next_attempt_at=greatest(coalesce(next_attempt_at,now()),now()+make_interval(secs=>p_delay_seconds)) where id=v_id;
  return v_id;
end; $$;

create or replace function public.eva_blast_reconcile_campaign(p_campaign_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare v_sent integer; v_errors integer; v_unknown integer; v_open integer; v_campaign public.blast_campaigns;
begin
  select count(*) filter(where status='sent'),count(*) filter(where status='error'),count(*) filter(where status='delivery_unknown'),count(*) filter(where status in('pending','processing'))
  into v_sent,v_errors,v_unknown,v_open from public.blast_contacts where campaign_id=p_campaign_id;
  update public.blast_campaigns
  set sent_count=v_sent,error_count=v_errors,
      status=case when v_unknown>0 then 'paused'::public.campaign_status when v_open=0 then 'completed'::public.campaign_status else status end,
      error_message=case when v_unknown>0 then 'Há envios sem confirmação que exigem revisão.' when v_open=0 then null else error_message end,
      completed_at=case when v_unknown=0 and v_open=0 then coalesce(completed_at,now()) else completed_at end
  where id=p_campaign_id returning * into v_campaign;
  if not found then raise exception 'Campaign not found' using errcode='22023'; end if;
  return jsonb_build_object('sent',v_sent,'errors',v_errors,'deliveryUnknown',v_unknown,'open',v_open,'status',v_campaign.status);
end; $$;

-- -----------------------------------------------------------------------------
-- 4. Franchise adjustment storage for paid chargebacks.
-- -----------------------------------------------------------------------------
create table if not exists private.eva_franchise_share_adjustments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid not null references private.eva_business_units(id),
  share_entry_id uuid not null references private.eva_franchise_share_entries(id),
  payment_id uuid not null references public.eva_finance_payments(id),
  amount_cents bigint not null,
  adjustment_type text not null check(adjustment_type in ('reversal','manual_correction')),
  reason text not null,
  status text not null default 'open' check(status in ('open','applied','cancelled')),
  created_at timestamptz not null default now(),
  applied_closing_id uuid references private.eva_franchise_monthly_closings(id),
  unique(share_entry_id,adjustment_type)
);
create index if not exists eva_franchise_share_adjustments_open_idx
  on private.eva_franchise_share_adjustments(empresa_id,business_unit_id,status,created_at) where status='open';

-- -----------------------------------------------------------------------------
-- 5. Incremental DRE aggregates + immutable management ledger.
-- -----------------------------------------------------------------------------
create table if not exists private.eva_finance_monthly_aggregates (
  empresa_id uuid not null references public.crm_empresas(id),
  business_unit_key uuid not null,
  ledger_scope text not null,
  competence_month date not null,
  dre_section text not null,
  signed_cents bigint not null default 0,
  entry_count bigint not null default 0,
  updated_at timestamptz not null default now(),
  primary key(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section)
);
create index if not exists eva_finance_monthly_aggregates_query_idx
  on private.eva_finance_monthly_aggregates(empresa_id,ledger_scope,competence_month,business_unit_key);

create or replace function private.eva_management_entry_immutable()
returns trigger language plpgsql as $$
begin raise exception 'Management ledger is immutable; write an adjustment entry instead' using errcode='55000'; end; $$;

drop trigger if exists trg_eva_management_entry_immutable on private.eva_finance_management_entries;
create trigger trg_eva_management_entry_immutable before update or delete on private.eva_finance_management_entries
for each row execute function private.eva_management_entry_immutable();

create or replace function private.eva_management_aggregate_insert()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_section text; v_signed bigint; v_unit_key uuid;
begin
  select c.dre_section into v_section from private.eva_finance_chart_accounts c
  where c.empresa_id=new.empresa_id and c.code=new.account_code and c.active order by c.version desc limit 1;
  v_section:=coalesce(v_section,'unmapped');
  v_signed:=case when new.direction='credit' then new.amount_cents else -new.amount_cents end;
  v_unit_key:=coalesce(new.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid);
  insert into private.eva_finance_monthly_aggregates(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section,signed_cents,entry_count)
  values(new.empresa_id,v_unit_key,new.ledger_scope,new.competence_month,v_section,v_signed,1)
  on conflict(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section)
  do update set signed_cents=private.eva_finance_monthly_aggregates.signed_cents+excluded.signed_cents,
                entry_count=private.eva_finance_monthly_aggregates.entry_count+1,updated_at=now();
  return new;
end; $$;

drop trigger if exists trg_eva_management_aggregate_insert on private.eva_finance_management_entries;
create trigger trg_eva_management_aggregate_insert after insert on private.eva_finance_management_entries
for each row execute function private.eva_management_aggregate_insert();

insert into private.eva_finance_monthly_aggregates(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section,signed_cents,entry_count)
select e.empresa_id,coalesce(e.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid),e.ledger_scope,e.competence_month,
       coalesce(a.dre_section,'unmapped'),sum(case when e.direction='credit' then e.amount_cents else -e.amount_cents end),count(*)
from private.eva_finance_management_entries e
left join lateral (
  select c.dre_section from private.eva_finance_chart_accounts c
  where c.empresa_id=e.empresa_id and c.code=e.account_code and c.active order by c.version desc limit 1
) a on true
group by e.empresa_id,coalesce(e.business_unit_id,'00000000-0000-0000-0000-000000000000'::uuid),e.ledger_scope,e.competence_month,coalesce(a.dre_section,'unmapped')
on conflict(empresa_id,business_unit_key,ledger_scope,competence_month,dre_section)
do update set signed_cents=excluded.signed_cents,entry_count=excluded.entry_count,updated_at=now();

create or replace function public.eva_management_dre_scoped(
  p_empresa_id uuid,p_period_start date,p_period_end date,p_business_unit_id uuid,p_ledger_scope text
) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=auth.uid(); v_gross bigint:=0; v_deductions bigint:=0; v_direct bigint:=0; v_opex bigint:=0; v_financial bigint:=0; v_unmapped bigint:=0; v_net bigint; v_contribution bigint; v_ebitda bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if p_period_start is null or p_period_end is null or p_period_end<p_period_start then raise exception 'Periodo invalido' using errcode='22023'; end if;
  if p_ledger_scope not in ('corporate','unit_internal') then raise exception 'Ledger scope invalido' using errcode='22023'; end if;
  if p_ledger_scope='corporate' then
    if not private.eva_has_capability(p_empresa_id,v_user,'finance.dre.read') and not private.eva_has_capability(p_empresa_id,v_user,'bi.executive.read') then raise exception 'Sem acesso ao DRE corporativo' using errcode='42501'; end if;
  else
    if p_business_unit_id is null then raise exception 'Unidade obrigatoria para DRE interno' using errcode='22023'; end if;
    if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all') and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.read') then raise exception 'Sem acesso ao DRE interno da unidade' using errcode='42501'; end if;
  end if;
  select
    coalesce(sum(signed_cents) filter(where dre_section='gross_revenue'),0),
    coalesce(-sum(signed_cents) filter(where dre_section='deductions'),0),
    coalesce(-sum(signed_cents) filter(where dre_section='direct_costs'),0),
    coalesce(-sum(signed_cents) filter(where dre_section='operating_expenses'),0),
    coalesce(sum(signed_cents) filter(where dre_section='financial_result'),0),
    coalesce(sum(abs(signed_cents)) filter(where dre_section='unmapped'),0)
  into v_gross,v_deductions,v_direct,v_opex,v_financial,v_unmapped
  from private.eva_finance_monthly_aggregates a
  where a.empresa_id=p_empresa_id and a.ledger_scope=p_ledger_scope
    and a.competence_month between date_trunc('month',p_period_start)::date and date_trunc('month',p_period_end)::date
    and (p_business_unit_id is null or a.business_unit_key=p_business_unit_id);
  v_net:=v_gross-v_deductions; v_contribution:=v_net-v_direct; v_ebitda:=v_contribution-v_opex;
  return jsonb_build_object('ledgerScope',p_ledger_scope,'grossRevenueCents',v_gross,'deductionsCents',v_deductions,'netRevenueCents',v_net,'directCostsCents',v_direct,'contributionMarginCents',v_contribution,'operatingExpensesCents',v_opex,'managementEbitdaCents',v_ebitda,'financialResultCents',v_financial,'managementResultCents',v_ebitda+v_financial,'unmappedCents',v_unmapped,'dataQualityStatus',case when v_unmapped=0 then 'ok' else 'attention' end,'periodStart',p_period_start,'periodEnd',p_period_end,'businessUnitId',p_business_unit_id);
end; $$;

create or replace function public.eva_management_dre(p_empresa_id uuid,p_period_start date,p_period_end date,p_business_unit_id uuid default null)
returns jsonb language sql security definer set search_path=pg_catalog,public,private as $$
  select public.eva_management_dre_scoped(p_empresa_id,p_period_start,p_period_end,p_business_unit_id,'corporate');
$$;

-- -----------------------------------------------------------------------------
-- 6. Privilege hardening for consolidation functions.
-- -----------------------------------------------------------------------------
revoke all on function public.eva_admin_set_feature_flag(uuid,text,boolean,uuid[],text[],uuid[],text) from public,anon,authenticated;
revoke all on function public.eva_admin_feature_flag_status(uuid) from public,anon,authenticated;
revoke all on function public.eva_external_effect_begin(text,uuid,uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_external_effect_finish(text,uuid,uuid,text,text,text) from public,anon,authenticated;
revoke all on function public.eva_external_effect_status(text,uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_reserve_device_send_capacity(uuid,integer) from public,anon,authenticated;
revoke all on function public.eva_release_device_send_capacity(uuid) from public,anon,authenticated;
revoke all on function public.eva_queue_set_campaign_kernel(uuid,boolean,text) from public,anon,authenticated;
revoke all on function public.eva_queue_enqueue_next_blast_contact(uuid) from public,anon,authenticated;
revoke all on function public.eva_queue_plan_running_blasts(integer) from public,anon,authenticated;
revoke all on function public.eva_blast_schedule_next_contact(uuid,integer) from public,anon,authenticated;
revoke all on function public.eva_blast_reconcile_campaign(uuid) from public,anon,authenticated;
revoke all on function public.eva_management_dre_scoped(uuid,date,date,uuid,text) from public,anon,authenticated;

grant execute on function public.eva_admin_set_feature_flag(uuid,text,boolean,uuid[],text[],uuid[],text) to authenticated,service_role;
grant execute on function public.eva_admin_feature_flag_status(uuid) to authenticated,service_role;
grant execute on function public.eva_external_effect_begin(text,uuid,uuid,uuid) to service_role;
grant execute on function public.eva_external_effect_finish(text,uuid,uuid,text,text,text) to service_role;
grant execute on function public.eva_external_effect_status(text,uuid,uuid) to service_role;
grant execute on function public.eva_reserve_device_send_capacity(uuid,integer) to service_role;
grant execute on function public.eva_release_device_send_capacity(uuid) to service_role;
grant execute on function public.eva_queue_set_campaign_kernel(uuid,boolean,text) to service_role;
grant execute on function public.eva_queue_enqueue_next_blast_contact(uuid) to service_role;
grant execute on function public.eva_queue_plan_running_blasts(integer) to service_role;
grant execute on function public.eva_blast_schedule_next_contact(uuid,integer) to service_role;
grant execute on function public.eva_blast_reconcile_campaign(uuid) to service_role;
grant execute on function public.eva_management_dre_scoped(uuid,date,date,uuid,text) to authenticated;

-- -----------------------------------------------------------------------------
-- 7. Production-compatible external-effect authority.
-- Local historical migrations do not reconstruct this production authority.
-- Defaults remain fail-closed and existing production rows are never overwritten.
-- -----------------------------------------------------------------------------
create table if not exists private.eva_external_effect_controls (
  effect text primary key check(effect in ('whatsapp','email','erp','salvy')),
  mode text not null default 'disabled' check(mode in ('disabled','allowlist','enabled')),
  global_allowed boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  updated_reason text not null default 'V11 local-safe compatibility'
);

create table if not exists private.eva_external_effect_empresa_allowlist (
  effect text not null references private.eva_external_effect_controls(effect) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  allowed_at timestamptz not null default now(),
  allowed_by uuid references auth.users(id) on delete set null,
  reason text not null,
  primary key(effect,empresa_id)
);

insert into private.eva_external_effect_controls(effect,mode,global_allowed,updated_reason)
values
  ('whatsapp','disabled',false,'V11 fail-closed compatibility'),
  ('email','disabled',false,'V11 fail-closed compatibility'),
  ('erp','disabled',false,'V11 fail-closed compatibility'),
  ('salvy','disabled',false,'V11 fail-closed compatibility')
on conflict(effect) do nothing;

create or replace function private.eva_external_effect_allowed_internal(p_effect text,p_empresa_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path=pg_catalog,private
as $$
declare
  v_mode text;
  v_global_allowed boolean;
begin
  if p_effect not in ('whatsapp','email','erp','salvy') then
    raise exception using errcode='22023', message='invalid_external_effect';
  end if;

  select control.mode,control.global_allowed
    into v_mode,v_global_allowed
    from private.eva_external_effect_controls as control
   where control.effect=p_effect;
  if not found then
    raise exception using errcode='P0002', message='external_effect_control_missing';
  end if;

  if p_empresa_id is null then
    return v_mode='enabled' and v_global_allowed;
  end if;
  if not exists(
    select 1 from public.crm_empresas as empresa
    where empresa.id=p_empresa_id and empresa.active
  ) then
    return false;
  end if;
  if v_mode='enabled' then
    return true;
  end if;
  return v_mode='allowlist' and exists(
    select 1
    from private.eva_external_effect_empresa_allowlist as allowlist
    where allowlist.effect=p_effect and allowlist.empresa_id=p_empresa_id
  );
end;
$$;

revoke all on function private.eva_external_effect_allowed_internal(text,uuid)
  from public,anon,authenticated,service_role;

-- -----------------------------------------------------------------------------
-- 8. Production-compatible blast operational columns.
-- These fields exist in production but are absent from the historical local chain.
-- Defaults and constraints mirror the read-only production contract.
-- -----------------------------------------------------------------------------
alter table public.blast_campaigns
  add column if not exists product_key text not null default 'default',
  add column if not exists send_window_start time not null default '09:00:00',
  add column if not exists send_window_end time not null default '18:00:00',
  add column if not exists send_weekdays smallint[] not null default array[1,2,3,4,5]::smallint[],
  add column if not exists send_timezone text not null default 'America/Sao_Paulo',
  add column if not exists warmup_enabled boolean not null default false,
  add column if not exists warmup_mode text not null default 'single',
  add column if not exists warmup_maturation_hours integer not null default 24,
  add column if not exists warmup_daily_cap integer not null default 10,
  add column if not exists warmup_min_interval_seconds integer not null default 300,
  add column if not exists warmup_max_interval_seconds integer not null default 900;

alter table public.blast_contacts
  add column if not exists destination_hash text,
  add column if not exists warmup_state text not null default 'pending',
  add column if not exists warmup_added_at timestamptz not null default now(),
  add column if not exists warmup_ready_at timestamptz,
  add column if not exists warmup_simulated_at timestamptz,
  add column if not exists warmup_device_id uuid references public.devices(id) on delete set null,
  add column if not exists dispatch_released_at timestamptz;

do $$
begin
  if not exists(select 1 from pg_constraint where conname='blast_campaigns_warmup_mode_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_warmup_mode_check
      check(warmup_mode in ('single','progressive'));
  end if;
  if not exists(select 1 from pg_constraint where conname='blast_campaigns_warmup_maturation_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_warmup_maturation_check
      check(warmup_maturation_hours >= 24);
  end if;
  if not exists(select 1 from pg_constraint where conname='blast_campaigns_warmup_daily_cap_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_warmup_daily_cap_check
      check(warmup_daily_cap between 1 and 1000);
  end if;
  if not exists(select 1 from pg_constraint where conname='blast_campaigns_warmup_interval_check') then
    alter table public.blast_campaigns add constraint blast_campaigns_warmup_interval_check
      check(warmup_min_interval_seconds >= 60
        and warmup_max_interval_seconds >= warmup_min_interval_seconds
        and warmup_max_interval_seconds <= 86400);
  end if;
  if not exists(select 1 from pg_constraint where conname='blast_contacts_warmup_state_check') then
    alter table public.blast_contacts add constraint blast_contacts_warmup_state_check
      check(warmup_state in ('pending','ready','processing'));
  end if;
end $$;

-- -----------------------------------------------------------------------------
-- 9. Production-compatible blast send-window predicate.
-- Exact behavior reconciled read-only from production. Invalid timezone fails closed.
-- -----------------------------------------------------------------------------
create or replace function public.blast_send_window_open(
  p_timezone text,
  p_window_start time without time zone,
  p_window_end time without time zone,
  p_weekdays smallint[],
  p_at timestamptz default now()
)
returns boolean
language plpgsql
stable
set search_path=public
as $$
declare
  local_now timestamp without time zone;
begin
  local_now:=p_at at time zone coalesce(nullif(p_timezone,''),'America/Sao_Paulo');
  return extract(isodow from local_now)::smallint=any(coalesce(p_weekdays,array[1,2,3,4,5]::smallint[]))
    and local_now::time>=coalesce(p_window_start,time '09:00')
    and local_now::time<coalesce(p_window_end,time '18:00');
exception when invalid_parameter_value then
  return false;
end;
$$;

revoke all on function public.blast_send_window_open(text,time without time zone,time without time zone,smallint[],timestamptz)
  from public,anon,authenticated;
grant execute on function public.blast_send_window_open(text,time without time zone,time without time zone,smallint[],timestamptz)
  to service_role;
