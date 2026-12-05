-- Voice transcripts are text-only message records.  They never carry raw
-- audio, but the Éden requires preserving the transcript record for five
-- years before it can enter the internal retention-review queue.  This is a
-- forward-only protection: it lengthens the review window and makes the
-- worker refuse candidates whose eligible_at is still in the future.
begin;

create or replace function public.refresh_retention_candidates_for_service(
  p_limit integer default 500,
  p_owner_user_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = public, private
as $$
declare
  upsert_count integer := 0;
begin
  if p_limit < 1 or p_limit > 1000 then
    raise exception 'retention refresh limit must be between 1 and 1000' using errcode = '22023';
  end if;

  with source_rows as (
    select *
    from (
      select
        'default_12_month_owner_review'::text as policy_key,
        agent.user_id as owner_user_id,
        'conversations'::text as source_table,
        conversation.id as source_id,
        coalesce(conversation.last_message_at, conversation.created_at) as source_recorded_at,
        coalesce(conversation.last_message_at, conversation.created_at) + interval '12 months' as eligible_at
      from public.conversations conversation
      join public.agents agent on agent.id = conversation.agent_id
      where conversation.status in ('closed', 'transferred')
        and coalesce(conversation.last_message_at, conversation.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or agent.user_id = p_owner_user_id)

      union all

      select
        case
          when message.content like '[Áudio transcrito]%' then 'voice_transcript_5_year_owner_review'
          else 'default_12_month_owner_review'
        end as policy_key,
        agent.user_id as owner_user_id,
        'messages'::text as source_table,
        message.id as source_id,
        message.created_at as source_recorded_at,
        message.created_at + case
          when message.content like '[Áudio transcrito]%' then interval '5 years'
          else interval '12 months'
        end as eligible_at
      from public.messages message
      join public.conversations conversation on conversation.id = message.conversation_id
      join public.agents agent on agent.id = conversation.agent_id
      where conversation.status in ('closed', 'transferred')
        and message.created_at <= now() - case
          when message.content like '[Áudio transcrito]%' then interval '5 years'
          else interval '12 months'
        end
        and (p_owner_user_id is null or agent.user_id = p_owner_user_id)

      union all

      select
        'default_12_month_owner_review'::text as policy_key,
        campaign.user_id as owner_user_id,
        'blast_campaigns'::text as source_table,
        campaign.id as source_id,
        coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) as source_recorded_at,
        coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) + interval '12 months' as eligible_at
      from public.blast_campaigns campaign
      where campaign.status in ('completed', 'error', 'paused')
        and coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or campaign.user_id = p_owner_user_id)

      union all

      select
        'default_12_month_owner_review'::text as policy_key,
        campaign.user_id as owner_user_id,
        'blast_contacts'::text as source_table,
        contact.id as source_id,
        coalesce(contact.sent_at, contact.created_at) as source_recorded_at,
        coalesce(contact.sent_at, contact.created_at) + interval '12 months' as eligible_at
      from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
      where campaign.status in ('completed', 'error', 'paused')
        and coalesce(contact.sent_at, contact.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or campaign.user_id = p_owner_user_id)

      union all

      select
        'default_12_month_owner_review'::text as policy_key,
        appointment.user_id as owner_user_id,
        'appointments'::text as source_table,
        appointment.id as source_id,
        coalesce(appointment.end_time, appointment.start_time, appointment.created_at) as source_recorded_at,
        coalesce(appointment.end_time, appointment.start_time, appointment.created_at) + interval '12 months' as eligible_at
      from public.appointments appointment
      where appointment.status in ('completed', 'cancelled')
        and coalesce(appointment.end_time, appointment.start_time, appointment.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or appointment.user_id = p_owner_user_id)

      union all

      select
        'default_12_month_owner_review'::text as policy_key,
        blacklist.user_id as owner_user_id,
        'blacklist'::text as source_table,
        blacklist.id as source_id,
        blacklist.created_at as source_recorded_at,
        blacklist.created_at + interval '12 months' as eligible_at
      from public.blacklist blacklist
      where blacklist.created_at <= now() - interval '12 months'
        and (p_owner_user_id is null or blacklist.user_id = p_owner_user_id)

      union all

      select
        'default_12_month_owner_review'::text as policy_key,
        warmup.user_id as owner_user_id,
        'chip_warmups'::text as source_table,
        warmup.id as source_id,
        warmup.created_at as source_recorded_at,
        warmup.created_at + interval '12 months' as eligible_at
      from public.chip_warmups warmup
      where warmup.created_at <= now() - interval '12 months'
        and (p_owner_user_id is null or warmup.user_id = p_owner_user_id)
    ) eligible_rows
    order by eligible_at, source_table, source_id
    limit p_limit
  ),
  upserted as (
    insert into private.retention_candidates (
      policy_key, owner_user_id, source_table, source_id, source_recorded_at,
      eligible_at, status, active_legal_hold, first_seen_at, last_seen_at
    )
    select
      source_row.policy_key,
      source_row.owner_user_id,
      source_row.source_table,
      source_row.source_id,
      source_row.source_recorded_at,
      source_row.eligible_at,
      case
        when exists (
          select 1 from private.privacy_legal_holds hold_row
          where hold_row.user_id = source_row.owner_user_id and hold_row.released_at is null
        ) then 'held'
        else 'pending_review'
      end,
      exists (
        select 1 from private.privacy_legal_holds hold_row
        where hold_row.user_id = source_row.owner_user_id and hold_row.released_at is null
      ),
      now(), now()
    from source_rows source_row
    on conflict (policy_key, source_table, source_id) do update
    set owner_user_id = excluded.owner_user_id,
        source_recorded_at = excluded.source_recorded_at,
        eligible_at = excluded.eligible_at,
        active_legal_hold = excluded.active_legal_hold,
        last_seen_at = now(),
        status = case
          when excluded.active_legal_hold then 'held'
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then 'pending_review'
          else private.retention_candidates.status
        end,
        claim_token = case
          when excluded.active_legal_hold then null
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then null
          else private.retention_candidates.claim_token
        end,
        claimed_at = case
          when excluded.active_legal_hold then null
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then null
          else private.retention_candidates.claimed_at
        end
    returning 1
  )
  select count(*)::integer into upsert_count from upserted;

  return upsert_count;
end;
$$;

revoke all on function public.refresh_retention_candidates_for_service(integer, uuid) from public, anon, authenticated;
grant execute on function public.refresh_retention_candidates_for_service(integer, uuid) to service_role;

-- The existing candidate queue is shared by several retention policies.  It
-- must honor eligible_at before any policy can enter manual review.
create or replace function public.claim_retention_candidates_for_service(
  p_limit integer,
  p_worker_id uuid
)
returns setof private.retention_candidates
language plpgsql
security definer
set search_path = private, public
as $$
begin
  if p_limit < 1 or p_limit > 250 then
    raise exception 'invalid claim limit' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select candidate.id
    from private.retention_candidates candidate
    where candidate.active_legal_hold = false
      and candidate.eligible_at <= now()
      and (
        candidate.status = 'pending_review'
        or (candidate.status = 'processing' and candidate.claimed_at < now() - interval '10 minutes')
      )
    order by candidate.eligible_at, candidate.source_table, candidate.source_id
    for update of candidate skip locked
    limit p_limit
  )
  update private.retention_candidates candidate
  set status = 'processing', claim_token = p_worker_id, claimed_at = now()
  from candidates
  where candidate.id = candidates.id
  returning candidate.*;
end;
$$;

revoke all on function public.claim_retention_candidates_for_service(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_retention_candidates_for_service(integer, uuid) to service_role;

-- Reclassify outstanding transcript candidates from the legacy 12-month
-- policy.  This does not delete data or mark it reviewable; it postpones any
-- outstanding review to the five-year date.
update private.retention_candidates candidate
set policy_key = 'voice_transcript_5_year_owner_review',
    eligible_at = message.created_at + interval '5 years',
    status = case when candidate.status = 'processing' then 'pending_review' else candidate.status end,
    claim_token = null,
    claimed_at = null,
    updated_at = now()
from public.messages message
where candidate.policy_key = 'default_12_month_owner_review'
  and candidate.source_table = 'messages'
  and candidate.source_id = message.id
  and message.content like '[Áudio transcrito]%';

commit;
