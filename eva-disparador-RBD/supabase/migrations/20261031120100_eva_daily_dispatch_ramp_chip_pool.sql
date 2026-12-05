begin;
-- Site/ads replies and OTPs share the 140-message ceiling; cold sends leave 30% for hot leads
-- and 10% as an operational buffer. The feature-off branch matches the previous function.
-- SECURITY DEFINER (justificativa): mantém a decisão de quota em contexto privilegiado; EXECUTE restrito a service_role.
create or replace function private.eva_chip_pool_allows(p_device_id uuid, p_kind text, p_at timestamptz default now())
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  v_empresa_id uuid;
  v_capacity jsonb;
begin
  if p_kind not in ('otp', 'reply', 'blast') then return false; end if;
  if p_kind = 'blast' and private.eva_chip_blast_paused(p_device_id, p_at) then return false; end if;
  select assignment.empresa_id into v_empresa_id
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last limit 1;
  if v_empresa_id is null then return true; end if;
  if private.eva_chips_flag(v_empresa_id, 'eva.daily_dispatch_ramp') then
    return private.eva_daily_dispatch_ramp_chip_allows(p_device_id, p_kind, p_at);
  end if;
  if not private.eva_chips_flag(v_empresa_id, 'eva.chips_pool') then return true; end if;
  v_capacity := private.eva_chip_pool_capacity(p_device_id, p_at);
  return coalesce((v_capacity->'remaining'->>p_kind)::integer, 0) > 0;
end;
$$;
revoke all on function private.eva_chip_pool_allows(uuid, text, timestamptz) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_allows(uuid, text, timestamptz) to service_role;

commit;
