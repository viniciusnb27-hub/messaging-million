begin;
-- Reserve outbox capacity under the same per-chip advisory lock as cold campaign dispatch.
-- SECURITY DEFINER (justificativa): trigger precisa consultar atribuições e flag privadas ao inserir no outbox.
create or replace function private.eva_daily_dispatch_ramp_reserve_outbox()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_empresa_id uuid;
  v_kind text;
  v_day date := (new.created_at at time zone 'America/Sao_Paulo')::date;
begin
  if new.device_id is null then return new; end if;
  if new.idempotency_key is not null and exists (
    select 1 from public.message_delivery_outbox existing
     where existing.idempotency_key = new.idempotency_key
  ) then
    return new;
  end if;
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = new.device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last limit 1;
  if v_empresa_id is null or not private.eva_chips_flag(v_empresa_id, 'eva.daily_dispatch_ramp') then
    return new;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(
    'eva.daily_dispatch_ramp_lock' || ':' || new.device_id::text || ':' || v_day::text, 0));
  v_kind := private.eva_chip_pool_outbox_kind(new.source);
  if not private.eva_daily_dispatch_ramp_chip_allows(new.device_id, v_kind, new.created_at) then
    raise exception 'daily_ramp_chip_capacity_exhausted' using errcode = 'P0001';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_daily_dispatch_ramp_reserve_outbox() from public, anon, authenticated, service_role;
drop trigger if exists eva_daily_dispatch_ramp_outbox_reservation on public.message_delivery_outbox;
create trigger eva_daily_dispatch_ramp_outbox_reservation
  before insert on public.message_delivery_outbox
  for each row execute function private.eva_daily_dispatch_ramp_reserve_outbox();

commit;
