-- Temporary, server-side destination guard for controlled WhatsApp outbound tests.
-- Raw phone numbers are never stored in this table.
create table if not exists private.eva_whatsapp_destination_allowlist (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  active boolean not null default true,
  max_attempts integer not null default 1 check (max_attempts between 1 and 10),
  used_attempts integer not null default 0 check (used_attempts >= 0),
  expires_at timestamptz not null,
  allowed_by uuid references auth.users(id) on delete set null,
  reason text not null,
  last_attempt_key uuid,
  last_used_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, campaign_id, destination_hash),
  check (used_attempts <= max_attempts)
);

revoke all on private.eva_whatsapp_destination_allowlist from public, anon, authenticated;
grant select, insert, update, delete on private.eva_whatsapp_destination_allowlist to service_role;

create or replace function private.eva_canonical_whatsapp_destination(p_destination text)
returns text
language plpgsql
immutable
strict
set search_path = pg_catalog
as $$
declare
  v_digits text := regexp_replace(p_destination, '\D', '', 'g');
begin
  if length(v_digits) in (10, 11) then
    v_digits := '55' || v_digits;
  elsif length(v_digits) = 12 and left(v_digits, 2) = '55' then
    v_digits := left(v_digits, 4) || '9' || substring(v_digits from 5);
  end if;

  if length(v_digits) <> 13 or left(v_digits, 2) <> '55' then
    raise exception 'invalid_whatsapp_destination' using errcode = '22023';
  end if;
  return v_digits;
end;
$$;

create or replace function private.eva_whatsapp_destination_hash(p_destination text)
returns text
language sql
immutable
strict
set search_path = pg_catalog, extensions, private
as $$
  select encode(
    extensions.digest(private.eva_canonical_whatsapp_destination(p_destination), 'sha256'),
    'hex'
  )
$$;

create or replace function private.eva_whatsapp_destination_allowed_internal(
  p_empresa_id uuid,
  p_campaign_id uuid,
  p_destination text
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_mode text;
  v_global_allowed boolean;
  v_hash text;
begin
  select mode, global_allowed
    into v_mode, v_global_allowed
    from private.eva_external_effect_controls
   where effect = 'whatsapp';

  if not found or v_mode = 'disabled' then
    return false;
  end if;
  if v_mode = 'enabled' and v_global_allowed then
    return true;
  end if;
  if v_mode <> 'allowlist'
     or not private.eva_external_effect_allowed_internal('whatsapp', p_empresa_id) then
    return false;
  end if;

  begin
    v_hash := private.eva_whatsapp_destination_hash(p_destination);
  exception when others then
    return false;
  end;

  return exists (
    select 1
      from private.eva_whatsapp_destination_allowlist destination
     where destination.empresa_id = p_empresa_id
       and destination.campaign_id = p_campaign_id
       and destination.destination_hash = v_hash
       and destination.active
       and destination.expires_at > now()
       and destination.used_attempts < destination.max_attempts
  );
end;
$$;

revoke all on function private.eva_canonical_whatsapp_destination(text)
  from public, anon, authenticated;
revoke all on function private.eva_whatsapp_destination_hash(text)
  from public, anon, authenticated;
revoke all on function private.eva_whatsapp_destination_allowed_internal(uuid, uuid, text)
  from public, anon, authenticated, service_role;

create or replace function public.eva_whatsapp_destination_allowed(
  p_empresa_id uuid,
  p_campaign_id uuid,
  p_destination text
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return private.eva_whatsapp_destination_allowed_internal(
    p_empresa_id,
    p_campaign_id,
    p_destination
  );
end;
$$;

create or replace function public.eva_reserve_whatsapp_destination(
  p_empresa_id uuid,
  p_campaign_id uuid,
  p_destination text,
  p_attempt_key uuid
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_hash text;
  v_reserved boolean := false;
begin
  if auth.role() <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_attempt_key is null then
    raise exception 'attempt_key_required' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.blast_campaigns campaign
     where campaign.id = p_campaign_id
       and campaign.empresa_id = p_empresa_id
       and campaign.status::text = 'running'
  ) then
    return false;
  end if;
  if not private.eva_whatsapp_destination_allowed_internal(
    p_empresa_id,
    p_campaign_id,
    p_destination
  ) then
    return false;
  end if;

  v_hash := private.eva_whatsapp_destination_hash(p_destination);
  update private.eva_whatsapp_destination_allowlist destination
     set used_attempts = destination.used_attempts + 1,
         last_attempt_key = p_attempt_key,
         last_used_at = now(),
         updated_at = now()
   where destination.empresa_id = p_empresa_id
     and destination.campaign_id = p_campaign_id
     and destination.destination_hash = v_hash
     and destination.active
     and destination.expires_at > now()
     and destination.used_attempts < destination.max_attempts
  returning true into v_reserved;

  return coalesce(v_reserved, false);
end;
$$;

create or replace function public.eva_whatsapp_destination_reservation_valid(
  p_empresa_id uuid,
  p_campaign_id uuid,
  p_destination text,
  p_attempt_key uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_hash text;
begin
  if auth.role() <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_attempt_key is null
     or not private.eva_external_effect_allowed_internal('whatsapp', p_empresa_id)
     or not exists (
       select 1 from public.blast_campaigns campaign
        where campaign.id = p_campaign_id
          and campaign.empresa_id = p_empresa_id
          and campaign.status::text = 'running'
          and not campaign.queue_kernel_enabled
     ) then
    return false;
  end if;

  begin
    v_hash := private.eva_whatsapp_destination_hash(p_destination);
  exception when others then
    return false;
  end;

  return exists (
    select 1
      from private.eva_whatsapp_destination_allowlist destination
     where destination.empresa_id = p_empresa_id
       and destination.campaign_id = p_campaign_id
       and destination.destination_hash = v_hash
       and destination.active
       and destination.expires_at > now()
       and destination.last_attempt_key = p_attempt_key
       and destination.used_attempts between 1 and destination.max_attempts
  );
end;
$$;

revoke all on function public.eva_whatsapp_destination_allowed(uuid, uuid, text)
  from public, anon, authenticated;
revoke all on function public.eva_reserve_whatsapp_destination(uuid, uuid, text, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_whatsapp_destination_reservation_valid(uuid, uuid, text, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_destination_allowed(uuid, uuid, text)
  to service_role;
grant execute on function public.eva_reserve_whatsapp_destination(uuid, uuid, text, uuid)
  to service_role;
grant execute on function public.eva_whatsapp_destination_reservation_valid(uuid, uuid, text, uuid)
  to service_role;

create or replace function private.eva_block_allowlist_queue_kernel()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_mode text;
begin
  if not new.queue_kernel_enabled then
    return new;
  end if;
  select mode into v_mode
    from private.eva_external_effect_controls
   where effect = 'whatsapp';
  if v_mode = 'allowlist' then
    raise exception 'queue kernel is disabled for controlled WhatsApp allowlist tests'
      using errcode = '55000';
  end if;
  return new;
end;
$$;

revoke all on function private.eva_block_allowlist_queue_kernel()
  from public, anon, authenticated;

drop trigger if exists eva_block_allowlist_queue_kernel on public.blast_campaigns;
create trigger eva_block_allowlist_queue_kernel
before insert or update of queue_kernel_enabled on public.blast_campaigns
for each row execute function private.eva_block_allowlist_queue_kernel();

create or replace function private.eva_block_campaign_start_when_effect_disabled()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_effect text;
  v_mode text;
begin
  if new.status::text <> 'running' then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status::text = 'running' then
    return new;
  end if;

  v_effect := case tg_table_name
    when 'blast_campaigns' then 'whatsapp'
    when 'email_campaigns' then 'email'
    else null
  end;
  if v_effect is null then
    raise exception 'Unsupported campaign table for dispatch guard' using errcode = '55000';
  end if;
  if not private.eva_external_effect_allowed_internal(v_effect, new.empresa_id) then
    raise exception '% dispatch is disabled; activate it manually before starting campaigns', v_effect
      using errcode = '55000';
  end if;

  if v_effect = 'whatsapp' then
    select mode into v_mode
      from private.eva_external_effect_controls
     where effect = 'whatsapp';
    if v_mode = 'allowlist' then
      if not exists (
        select 1 from public.blast_contacts contact where contact.campaign_id = new.id
      ) or exists (
        select 1
          from public.blast_contacts contact
         where contact.campaign_id = new.id
           and not private.eva_whatsapp_destination_allowed_internal(
             new.empresa_id,
             new.id,
             contact.phone
           )
      ) then
        raise exception 'whatsapp destination allowlist rejected campaign'
          using errcode = '55000';
      end if;
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.eva_block_campaign_start_when_effect_disabled()
  from public, anon, authenticated;
