-- Saúde do chip e realocação de campanha.
--
-- Before this migration a campaign paused with "Nenhum dispositivo saudável
-- está disponível." stayed paused until a person clicked start again, even
-- after the chip reconnected. The pause is now recorded with a machine code
-- (`pause_code`) and a service-role RPC resumes those campaigns when a chip of
-- the same agent reports connected (uazapi-webhook, device-connect,
-- device-status). Campaigns paused for any other reason (unknown delivery,
-- revoked membership, authorization) are not touched.
--
-- Additive: one nullable column, one backfill of the existing pause message,
-- one reason code, one RPC.

begin;

alter table public.blast_campaigns
  add column if not exists pause_code text
  check (pause_code is null or pause_code in ('no_healthy_device', 'delivery_unknown', 'authorization', 'membership_revoked', 'manual'));

comment on column public.blast_campaigns.pause_code is
  'Machine-readable reason of the last automatic pause. no_healthy_device is resumed automatically by eva_blast_resume_after_device_recovery.';

-- Campaigns already paused by the old message get the code so they can resume.
-- The migration runs without an end-user session, so the campaigns:manage guard
-- is bypassed only for this one-off backfill of the new nullable column.
-- The guard trigger exists in production but not in every local history.
do $guard_off$ begin
  if exists (select 1 from pg_catalog.pg_trigger t where t.tgrelid = 'public.blast_campaigns'::regclass and t.tgname = 'eva_guard_campaign_mutation' and not t.tgisinternal) then
    execute 'alter table public.blast_campaigns disable trigger eva_guard_campaign_mutation';
  end if;
end $guard_off$;
update public.blast_campaigns
   set pause_code = 'no_healthy_device'
 where status = 'paused'
   and pause_code is null
   and error_message = 'Nenhum dispositivo saudável está disponível.';
do $guard_on$ begin
  if exists (select 1 from pg_catalog.pg_trigger t where t.tgrelid = 'public.blast_campaigns'::regclass and t.tgname = 'eva_guard_campaign_mutation' and not t.tgisinternal) then
    execute 'alter table public.blast_campaigns enable trigger eva_guard_campaign_mutation';
  end if;
end $guard_on$;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('CHIP_HEALTH', 'INTEGRATIONS', 'Saúde do chip WhatsApp e realocação de campanha', 'MEDIUM')
on conflict (code) do nothing;

create or replace function public.eva_blast_resume_after_device_recovery(p_device_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_device public.devices;
  v_ids uuid[];
  v_campaign public.blast_campaigns;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_device from public.devices where id = p_device_id;
  if v_device.id is null or v_device.status <> 'connected'
     or (v_device.circuit_open_until is not null and v_device.circuit_open_until > now()) then
    return jsonb_build_object('deviceId', p_device_id, 'resumedCampaigns', 0, 'reason', 'device_not_ready');
  end if;

  with resumed as (
    update public.blast_campaigns c
       set status = 'running',
           pause_code = null,
           error_message = null
     where c.status = 'paused'
       and c.pause_code = 'no_healthy_device'
       and c.agent_id in (
         select b.agent_id from public.agent_devices b
          where b.device_id = p_device_id and b.lifecycle = 'active'
       )
       and exists (
         select 1 from public.device_empresa_assignments x
          where x.device_id = p_device_id and x.empresa_id = c.empresa_id and x.released_at is null
       )
       and exists (
         select 1 from public.blast_contacts d
          where d.campaign_id = c.id and d.status in ('pending', 'processing')
       )
    returning c.id, c.empresa_id
  )
  select array_agg(id) into v_ids from resumed;

  if v_ids is null or cardinality(v_ids) = 0 then
    return jsonb_build_object('deviceId', p_device_id, 'resumedCampaigns', 0);
  end if;

  -- Pending contacts were pushed +60s when the pool was empty; let them go now.
  update public.blast_contacts
     set next_attempt_at = least(coalesce(next_attempt_at, now()), now())
   where campaign_id = any(v_ids) and status = 'pending';

  for v_campaign in select * from public.blast_campaigns where id = any(v_ids) loop
    insert into public.eva_event_ledger(
      empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload
    ) values (
      v_campaign.empresa_id, 'blast_campaign', v_campaign.id,
      'BLAST_CAMPAIGN_RESUMED_AFTER_DEVICE_RECOVERY', 'CHIP_HEALTH',
      jsonb_build_object('deviceId', p_device_id, 'externalEffects', false)
    );
  end loop;

  return jsonb_build_object('deviceId', p_device_id, 'resumedCampaigns', cardinality(v_ids),
    'campaignIds', to_jsonb(v_ids));
end;
$$;

revoke all on function public.eva_blast_resume_after_device_recovery(uuid) from public, anon, authenticated;
grant execute on function public.eva_blast_resume_after_device_recovery(uuid) to service_role;

commit;
