-- CANDIDATE COMPANION FOR DB2.
-- Atomic blast runtime helpers used by persistent workers.

create or replace function public.eva_blast_increment_campaign_counter(
  p_campaign_id uuid,p_sent_delta integer default 0,p_error_delta integer default 0
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare v public.blast_campaigns;
begin
  if abs(coalesce(p_sent_delta,0))>1 or abs(coalesce(p_error_delta,0))>1 then raise exception 'Invalid counter delta' using errcode='22023'; end if;
  update public.blast_campaigns
  set sent_count=greatest(0,sent_count+coalesce(p_sent_delta,0)),
      error_count=greatest(0,error_count+coalesce(p_error_delta,0))
  where id=p_campaign_id returning * into v;
  if not found then raise exception 'Campaign not found' using errcode='22023'; end if;
  return jsonb_build_object('sentCount',v.sent_count,'errorCount',v.error_count,'status',v.status);
end;
$$;

create or replace function public.eva_blast_schedule_next_contact(p_campaign_id uuid,p_delay_seconds integer)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare v_id uuid;
begin
  if p_delay_seconds<0 or p_delay_seconds>86400 then raise exception 'Invalid blast delay' using errcode='22023'; end if;
  select c.id into v_id
  from public.blast_contacts c
  where c.campaign_id=p_campaign_id and c.status='pending' and c.queued_at is null
  order by coalesce(c.next_attempt_at,c.created_at),c.id
  for update skip locked limit 1;
  if v_id is null then return null; end if;
  update public.blast_contacts
  set next_attempt_at=greatest(coalesce(next_attempt_at,now()),now()+make_interval(secs=>p_delay_seconds))
  where id=v_id;
  return v_id;
end;
$$;

create or replace function public.eva_blast_reconcile_campaign(p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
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
end;
$$;

revoke all on function public.eva_blast_increment_campaign_counter(uuid,integer,integer) from public,anon,authenticated;
revoke all on function public.eva_blast_schedule_next_contact(uuid,integer) from public,anon,authenticated;
revoke all on function public.eva_blast_reconcile_campaign(uuid) from public,anon,authenticated;
grant execute on function public.eva_blast_increment_campaign_counter(uuid,integer,integer) to service_role;
grant execute on function public.eva_blast_schedule_next_contact(uuid,integer) to service_role;
grant execute on function public.eva_blast_reconcile_campaign(uuid) to service_role;
