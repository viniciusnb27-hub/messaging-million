-- Preparation only: no existing effect control, campaign or allowlist is activated.
begin;

create table private.eva_whatsapp_global_dispatch_policy (
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default false
);
insert into private.eva_whatsapp_global_dispatch_policy(singleton, enabled) values (true, false);
create table private.eva_whatsapp_global_dispatch_reservations (
  attempt_key uuid primary key,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
revoke all on private.eva_whatsapp_global_dispatch_policy,
  private.eva_whatsapp_global_dispatch_reservations from public, anon, authenticated, service_role;

create or replace function private.eva_whatsapp_global_dispatch_enabled(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select control.mode = 'enabled' and control.global_allowed
    and policy.enabled and private.eva_external_effect_allowed_internal('whatsapp', p_empresa_id)
    from private.eva_external_effect_controls control
    cross join private.eva_whatsapp_global_dispatch_policy policy
    where control.effect = 'whatsapp' and policy.singleton), false)
$$;
revoke all on function private.eva_whatsapp_global_dispatch_enabled(uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_whatsapp_destination_allowed_internal(
  p_empresa_id uuid, p_campaign_id uuid, p_destination text
) returns boolean language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare v_mode text; v_hash text;
begin
  if p_empresa_id is null or p_campaign_id is null then return false; end if;
  begin v_hash := private.eva_whatsapp_destination_hash(p_destination);
  exception when others then return false; end;
  if v_hash is null or not exists(select 1 from public.blast_campaigns
    where id=p_campaign_id and empresa_id=p_empresa_id) then return false; end if;
  select mode into v_mode from private.eva_external_effect_controls where effect='whatsapp';
  if private.eva_whatsapp_global_dispatch_enabled(p_empresa_id) then return true; end if;
  if v_mode is distinct from 'allowlist'
    or private.eva_external_effect_allowed_internal('whatsapp',p_empresa_id) is distinct from true
  then return false; end if;
  return exists(select 1 from private.eva_whatsapp_destination_allowlist destination
    where destination.empresa_id=p_empresa_id and destination.campaign_id=p_campaign_id
      and destination.destination_hash=v_hash and destination.active
      and destination.expires_at>now() and destination.used_attempts<destination.max_attempts);
end $$;
revoke all on function private.eva_whatsapp_destination_allowed_internal(uuid,uuid,text)
  from public, anon, authenticated, service_role;

create or replace function public.eva_reserve_whatsapp_destination(
  p_empresa_id uuid, p_campaign_id uuid, p_destination text, p_attempt_key uuid
) returns boolean language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare v_hash text; v_reserved boolean := false;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_attempt_key is null then raise exception 'attempt_key_required' using errcode='22023'; end if;
  -- Lock mode/policy against concurrent activation or revocation during reservation.
  perform 1 from private.eva_external_effect_controls where effect='whatsapp' for share;
  perform 1 from private.eva_whatsapp_global_dispatch_policy where singleton for share;
  if not exists(select 1 from public.blast_campaigns where id=p_campaign_id
    and empresa_id=p_empresa_id and status::text='running' and not queue_kernel_enabled)
    or private.eva_whatsapp_destination_allowed_internal(p_empresa_id,p_campaign_id,p_destination) is distinct from true
  then return false; end if;
  v_hash := private.eva_whatsapp_destination_hash(p_destination);
  if private.eva_whatsapp_global_dispatch_enabled(p_empresa_id) then
    insert into private.eva_whatsapp_global_dispatch_reservations(attempt_key,empresa_id,campaign_id,destination_hash,expires_at)
      values(p_attempt_key,p_empresa_id,p_campaign_id,v_hash,now()+interval '5 minutes')
      on conflict(attempt_key) do nothing returning true into v_reserved;
  else
    update private.eva_whatsapp_destination_allowlist destination
      set used_attempts=destination.used_attempts+1,last_attempt_key=p_attempt_key,last_used_at=now(),updated_at=now()
      where destination.empresa_id=p_empresa_id and destination.campaign_id=p_campaign_id
        and destination.destination_hash=v_hash and destination.active and destination.expires_at>now()
        and destination.used_attempts<destination.max_attempts returning true into v_reserved;
  end if;
  return coalesce(v_reserved,false);
end $$;

create or replace function public.eva_whatsapp_destination_reservation_valid(
  p_empresa_id uuid, p_campaign_id uuid, p_destination text, p_attempt_key uuid
) returns boolean language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare v_hash text; v_mode text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_attempt_key is null
    or private.eva_external_effect_allowed_internal('whatsapp',p_empresa_id) is distinct from true
    or not exists(select 1 from public.blast_campaigns where id=p_campaign_id and empresa_id=p_empresa_id
      and status::text='running' and not queue_kernel_enabled) then return false; end if;
  begin v_hash:=private.eva_whatsapp_destination_hash(p_destination);
  exception when others then return false; end;
  if v_hash is null then return false; end if;
  if private.eva_whatsapp_global_dispatch_enabled(p_empresa_id) then
    return exists(select 1 from private.eva_whatsapp_global_dispatch_reservations reservation
      where reservation.attempt_key=p_attempt_key and reservation.empresa_id=p_empresa_id
        and reservation.campaign_id=p_campaign_id and reservation.destination_hash=v_hash
        and reservation.expires_at>now());
  end if;
  select mode into v_mode from private.eva_external_effect_controls where effect='whatsapp';
  if v_mode is distinct from 'allowlist' then return false; end if;
  return exists(select 1 from private.eva_whatsapp_destination_allowlist destination
    where destination.empresa_id=p_empresa_id and destination.campaign_id=p_campaign_id
      and destination.destination_hash=v_hash and destination.active and destination.expires_at>now()
      and destination.last_attempt_key=p_attempt_key and destination.used_attempts between 1 and destination.max_attempts);
end $$;
revoke all on function public.eva_reserve_whatsapp_destination(uuid,uuid,text,uuid),
  public.eva_whatsapp_destination_reservation_valid(uuid,uuid,text,uuid) from public, anon, authenticated;
grant execute on function public.eva_reserve_whatsapp_destination(uuid,uuid,text,uuid),
  public.eva_whatsapp_destination_reservation_valid(uuid,uuid,text,uuid) to service_role;
-- The existing atomic reservation RPC still enforces suppression, membership,
-- claim, campaign/device controls and the final provider-authority contract.
commit;
