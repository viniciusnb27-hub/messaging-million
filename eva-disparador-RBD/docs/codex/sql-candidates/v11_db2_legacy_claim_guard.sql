-- CANDIDATE COMPANION FOR DB2.
-- Database-level mutual exclusion between legacy blast-processor and V11 PGMQ campaigns.
-- Based on the production claim_blast_contacts definition observed 2026-08-07.

create or replace function public.claim_blast_contacts(
  p_campaign_id uuid,
  p_limit integer,
  p_worker_id uuid
) returns setof public.blast_contacts
language plpgsql
security definer
set search_path to 'pg_catalog','public','private'
as $$
declare
  campaign_row public.blast_campaigns;
begin
  if p_limit is null or p_limit < 1 or p_limit > 50 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode='22023';
  end if;
  select * into campaign_row from public.blast_campaigns where id=p_campaign_id;
  if campaign_row.id is null
     or campaign_row.queue_kernel_enabled
     or not private.eva_external_effect_allowed_internal('whatsapp',campaign_row.empresa_id) then
    return;
  end if;
  if not public.blast_send_window_open(
    campaign_row.send_timezone,campaign_row.send_window_start,
    campaign_row.send_window_end,campaign_row.send_weekdays,now()
  ) then
    return;
  end if;
  return query
  with candidates as (
    select contact.id
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id=contact.campaign_id
    where campaign.id=p_campaign_id
      and campaign.status='running'
      and not campaign.queue_kernel_enabled
      and (
        not campaign.warmup_enabled
        or (
          contact.warmup_state='ready'
          and contact.warmup_simulated_at is not null
          and contact.warmup_added_at<=now()-interval '24 hours'
          and (campaign.warmup_mode='single' or contact.dispatch_released_at is not null)
        )
      )
      and (
        (contact.status='pending' and coalesce(contact.next_attempt_at,now())<=now())
        or (contact.status='processing' and contact.claimed_at<now()-interval '10 minutes')
      )
    order by coalesce(contact.next_attempt_at,contact.claimed_at,campaign.created_at),contact.id
    for update of contact skip locked
    limit p_limit
  )
  update public.blast_contacts contact
  set status='processing',claimed_at=now(),claim_token=p_worker_id,
      attempt_count=contact.attempt_count+1,last_attempt_at=now(),error_message=null
  from candidates
  where contact.id=candidates.id
  returning contact.*;
end;
$$;
