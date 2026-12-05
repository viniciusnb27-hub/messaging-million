-- CANDIDATE COMPANION FOR DB2.
-- Atomic device capacity reservation for concurrent persistent workers.

create or replace function public.eva_reserve_device_send_capacity(p_device_id uuid,p_daily_limit integer)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare v_day date:=(now() at time zone 'America/Sao_Paulo')::date; v_count integer;
begin
  if p_daily_limit is null or p_daily_limit<1 or p_daily_limit>100000 then raise exception 'Invalid daily limit' using errcode='22023'; end if;
  insert into public.device_daily_usage(device_id,day,sent_count)
  values(p_device_id,v_day,1)
  on conflict(device_id,day) do update
  set sent_count=public.device_daily_usage.sent_count+1
  where public.device_daily_usage.sent_count<p_daily_limit
  returning sent_count into v_count;
  if v_count is null then return jsonb_build_object('reserved',false,'day',v_day,'limit',p_daily_limit); end if;
  return jsonb_build_object('reserved',true,'day',v_day,'sentCount',v_count,'limit',p_daily_limit);
end;
$$;

create or replace function public.eva_release_device_send_capacity(p_device_id uuid)
returns integer
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare v_day date:=(now() at time zone 'America/Sao_Paulo')::date; v_count integer;
begin
  update public.device_daily_usage
  set sent_count=greatest(0,sent_count-1)
  where device_id=p_device_id and day=v_day
  returning sent_count into v_count;
  return coalesce(v_count,0);
end;
$$;

revoke all on function public.eva_reserve_device_send_capacity(uuid,integer) from public,anon,authenticated;
revoke all on function public.eva_release_device_send_capacity(uuid) from public,anon,authenticated;
grant execute on function public.eva_reserve_device_send_capacity(uuid,integer) to service_role;
grant execute on function public.eva_release_device_send_capacity(uuid) to service_role;
