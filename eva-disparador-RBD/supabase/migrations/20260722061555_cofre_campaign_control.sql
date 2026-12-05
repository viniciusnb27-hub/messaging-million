begin;

-- The Cofre remains the source of truth. This migration stores only the
-- operational identity and the immutable recipient set selected for a campaign.
alter table public.crm_campaign_segments
  add column if not exists product_key text not null default 'default';

alter table public.crm_campaign_snapshots
  add column if not exists product_key text not null default 'default',
  add column if not exists finalized_at timestamptz,
  add column if not exists content_hash text;

alter table public.crm_campaign_snapshot_recipients
  add column if not exists product_key text not null default 'default',
  add column if not exists contact_key text;

alter table public.blast_campaigns
  add column if not exists product_key text not null default 'default';
alter table public.email_campaigns
  add column if not exists product_key text not null default 'default';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'crm_campaign_segment_product_key_valid'
  ) then
    alter table public.crm_campaign_segments
      add constraint crm_campaign_segment_product_key_valid
      check (product_key ~ '^[a-z0-9][a-z0-9._-]{0,63}$') not valid;
  end if;
  if not exists (
    select 1 from pg_constraint where conname = 'crm_campaign_snapshot_product_key_valid'
  ) then
    alter table public.crm_campaign_snapshots
      add constraint crm_campaign_snapshot_product_key_valid
      check (product_key ~ '^[a-z0-9][a-z0-9._-]{0,63}$') not valid;
  end if;
  if not exists (
    select 1 from pg_constraint where conname = 'crm_campaign_recipient_product_key_valid'
  ) then
    alter table public.crm_campaign_snapshot_recipients
      add constraint crm_campaign_recipient_product_key_valid
      check (product_key ~ '^[a-z0-9][a-z0-9._-]{0,63}$') not valid;
  end if;
  if not exists (
    select 1 from pg_constraint where conname = 'crm_campaign_recipient_contact_key_valid'
  ) then
    alter table public.crm_campaign_snapshot_recipients
      add constraint crm_campaign_recipient_contact_key_valid
      check (contact_key is null or contact_key ~ '^[a-f0-9]{64}$') not valid;
  end if;
end $$;

alter table public.crm_campaign_segments validate constraint crm_campaign_segment_product_key_valid;
alter table public.crm_campaign_snapshots validate constraint crm_campaign_snapshot_product_key_valid;
alter table public.crm_campaign_snapshot_recipients validate constraint crm_campaign_recipient_product_key_valid;
alter table public.crm_campaign_snapshot_recipients validate constraint crm_campaign_recipient_contact_key_valid;

create table if not exists public.crm_campaign_recipient_reservations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_kind text not null check (campaign_kind in ('whatsapp', 'email')),
  campaign_id uuid not null,
  snapshot_id uuid not null references public.crm_campaign_snapshots(id) on delete cascade,
  snapshot_recipient_id uuid not null references public.crm_campaign_snapshot_recipients(id) on delete cascade,
  product_key text not null check (product_key ~ '^[a-z0-9][a-z0-9._-]{0,63}$'),
  cnpj_digits text not null check (cnpj_digits ~ '^[0-9]{14}$'),
  channel text not null check (channel in ('whatsapp', 'email')),
  contact_key text not null check (contact_key ~ '^[a-f0-9]{64}$'),
  state text not null default 'reserved' check (state in ('reserved', 'consumed', 'released', 'cooldown')),
  reserved_by uuid references auth.users(id) on delete set null,
  reserved_at timestamptz not null default now(),
  reservation_expires_at timestamptz not null,
  cooldown_until timestamptz not null,
  last_outcome text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, product_key, cnpj_digits, channel)
);

create table if not exists public.crm_company_product_contacts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  company_ref_id uuid not null references public.crm_company_refs(id) on delete cascade,
  cnpj_digits text not null check (cnpj_digits ~ '^[0-9]{14}$'),
  product_key text not null check (product_key ~ '^[a-z0-9][a-z0-9._-]{0,63}$'),
  channel text not null check (channel in ('whatsapp', 'email', 'other')),
  contact_key text not null check (contact_key ~ '^[a-f0-9]{64}$'),
  lifecycle_state text not null default 'new'
    check (lifecycle_state in ('new', 'contacted', 'responded', 'qualified', 'sold', 'paid', 'returned')),
  last_campaign_kind text check (last_campaign_kind is null or last_campaign_kind in ('whatsapp', 'email')),
  last_campaign_id uuid,
  last_actor_user_id uuid references auth.users(id) on delete set null,
  first_contacted_at timestamptz,
  last_state_at timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object' and octet_length(metadata::text) <= 8192),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, product_key, cnpj_digits, channel, contact_key)
);

create index if not exists crm_campaign_reservations_expiry_idx
  on public.crm_campaign_recipient_reservations (empresa_id, state, reservation_expires_at, cooldown_until);
create index if not exists crm_company_product_contacts_state_idx
  on public.crm_company_product_contacts (empresa_id, product_key, lifecycle_state, last_state_at desc);
create index if not exists crm_campaign_snapshot_cnpj_dedup_idx
  on public.crm_campaign_snapshot_recipients (snapshot_id, product_key, cnpj_digits)
  where cnpj_digits is not null;

create or replace function private.crm_guard_campaign_snapshot_recipient()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  snapshot_row public.crm_campaign_snapshots;
begin
  select * into snapshot_row
  from public.crm_campaign_snapshots
  where id = coalesce(new.snapshot_id, old.snapshot_id)
  for update;

  if snapshot_row.id is null then
    raise exception 'campaign snapshot not found' using errcode = 'P0002';
  end if;
  if snapshot_row.finalized_at is not null then
    raise exception 'campaign snapshot recipients are immutable after finalization' using errcode = '55000';
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  if tg_op = 'UPDATE' then
    return new;
  end if;
  if new.empresa_id <> snapshot_row.empresa_id then
    raise exception 'snapshot recipient must belong to the campaign tenant' using errcode = '23514';
  end if;

  new.product_key := snapshot_row.product_key;
  new.contact_key := coalesce(
    nullif(btrim(new.contact_key), ''),
    nullif(btrim(new.destination_hash), ''),
    encode(extensions.digest(coalesce(new.destination_normalized, new.destination), 'sha256'), 'hex')
  );

  if new.cnpj_digits is not null and exists (
    select 1
    from public.crm_campaign_snapshot_recipients recipient
    where recipient.snapshot_id = new.snapshot_id
      and recipient.product_key = new.product_key
      and recipient.cnpj_digits = new.cnpj_digits
  ) then
    raise exception 'duplicate CNPJ in campaign snapshot' using errcode = '23505';
  end if;
  return new;
end $$;
revoke all on function private.crm_guard_campaign_snapshot_recipient() from public, anon, authenticated;

drop trigger if exists crm_guard_campaign_snapshot_recipient on public.crm_campaign_snapshot_recipients;
create trigger crm_guard_campaign_snapshot_recipient
  before insert or update or delete on public.crm_campaign_snapshot_recipients
  for each row execute function private.crm_guard_campaign_snapshot_recipient();

create or replace function private.crm_guard_campaign_snapshot()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.finalized_at is not null then
    raise exception 'finalized campaign snapshots are immutable' using errcode = '55000';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  if new.empresa_id <> old.empresa_id
     or new.campaign_kind <> old.campaign_kind
     or new.campaign_id <> old.campaign_id
     or new.product_key <> old.product_key then
    raise exception 'campaign snapshot identity is immutable' using errcode = '55000';
  end if;
  return new;
end $$;
revoke all on function private.crm_guard_campaign_snapshot() from public, anon, authenticated;

drop trigger if exists crm_guard_campaign_snapshot on public.crm_campaign_snapshots;
create trigger crm_guard_campaign_snapshot
  before update or delete on public.crm_campaign_snapshots
  for each row execute function private.crm_guard_campaign_snapshot();

create or replace function public.finalize_cofre_campaign_snapshot(p_snapshot_id uuid)
returns public.crm_campaign_snapshots
language plpgsql
security invoker
set search_path = ''
as $$
declare
  snapshot_row public.crm_campaign_snapshots;
  recipient_total integer;
  recipient_hash text;
begin
  select * into snapshot_row
  from public.crm_campaign_snapshots
  where id = p_snapshot_id
  for update;
  if snapshot_row.id is null then
    raise exception 'campaign snapshot not found' using errcode = 'P0002';
  end if;
  if snapshot_row.finalized_at is not null then return snapshot_row; end if;

  select count(*)::integer,
         encode(extensions.digest(coalesce(string_agg(
           concat_ws(':', recipient.product_key, recipient.cnpj_digits, recipient.channel, recipient.contact_key),
           '|' order by recipient.product_key, recipient.cnpj_digits, recipient.channel, recipient.contact_key
         ), ''), 'sha256'), 'hex')
    into recipient_total, recipient_hash
  from public.crm_campaign_snapshot_recipients recipient
  where recipient.snapshot_id = p_snapshot_id;

  update public.crm_campaign_snapshots
  set recipient_count = recipient_total,
      content_hash = recipient_hash,
      finalized_at = now()
  where id = p_snapshot_id
  returning * into snapshot_row;
  return snapshot_row;
end $$;
revoke all on function public.finalize_cofre_campaign_snapshot(uuid) from public, anon, authenticated;
grant execute on function public.finalize_cofre_campaign_snapshot(uuid) to service_role;

create or replace function public.reserve_cofre_campaign_recipient(
  p_campaign_kind text,
  p_campaign_id uuid,
  p_snapshot_recipient_id uuid,
  p_reservation_minutes integer default 30,
  p_cooldown_hours integer default 72
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  recipient_row record;
  reservation_id uuid;
begin
  if p_campaign_kind not in ('whatsapp', 'email') then
    raise exception 'invalid campaign kind' using errcode = '22023';
  end if;
  if p_reservation_minutes not between 1 and 1440 or p_cooldown_hours not between 1 and 2160 then
    raise exception 'invalid reservation window' using errcode = '22023';
  end if;

  select recipient.id, recipient.empresa_id, recipient.snapshot_id, recipient.product_key,
         recipient.cnpj_digits, recipient.channel, recipient.contact_key
    into recipient_row
  from public.crm_campaign_snapshot_recipients recipient
  join public.crm_campaign_snapshots snapshot on snapshot.id = recipient.snapshot_id
  where recipient.id = p_snapshot_recipient_id
    and snapshot.campaign_kind = p_campaign_kind
    and snapshot.campaign_id = p_campaign_id
    and recipient.empresa_id = snapshot.empresa_id
    and recipient.channel = p_campaign_kind
    and snapshot.finalized_at is not null;

  if recipient_row.id is null or recipient_row.cnpj_digits is null or recipient_row.contact_key is null then
    raise exception 'eligible finalized snapshot recipient not found' using errcode = 'P0002';
  end if;

  insert into public.crm_campaign_recipient_reservations (
    empresa_id, campaign_kind, campaign_id, snapshot_id, snapshot_recipient_id,
    product_key, cnpj_digits, channel, contact_key, state, reserved_at,
    reservation_expires_at, cooldown_until
  ) values (
    recipient_row.empresa_id, p_campaign_kind, p_campaign_id, recipient_row.snapshot_id,
    recipient_row.id, recipient_row.product_key, recipient_row.cnpj_digits,
    recipient_row.channel, recipient_row.contact_key, 'reserved', now(),
    now() + make_interval(mins => p_reservation_minutes),
    now() + make_interval(hours => p_cooldown_hours)
  )
  on conflict (empresa_id, product_key, cnpj_digits, channel) do update
  set campaign_kind = excluded.campaign_kind,
      campaign_id = excluded.campaign_id,
      snapshot_id = excluded.snapshot_id,
      snapshot_recipient_id = excluded.snapshot_recipient_id,
      contact_key = excluded.contact_key,
      state = 'reserved',
      reserved_at = now(),
      reservation_expires_at = excluded.reservation_expires_at,
      cooldown_until = excluded.cooldown_until,
      updated_at = now()
  where crm_campaign_recipient_reservations.campaign_id = excluded.campaign_id
     or crm_campaign_recipient_reservations.reservation_expires_at <= now()
     or crm_campaign_recipient_reservations.cooldown_until <= now()
  returning id into reservation_id;

  return reservation_id;
end $$;
revoke all on function public.reserve_cofre_campaign_recipient(text, uuid, uuid, integer, integer)
  from public, anon, authenticated;
grant execute on function public.reserve_cofre_campaign_recipient(text, uuid, uuid, integer, integer)
  to service_role;

create or replace function public.complete_cofre_campaign_reservation(
  p_snapshot_recipient_id uuid,
  p_outcome text
)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if p_outcome not in ('sent', 'delivery_unknown', 'rejected', 'suppressed') then
    raise exception 'invalid reservation outcome' using errcode = '22023';
  end if;
  update public.crm_campaign_recipient_reservations reservation
  set state = case
        when p_outcome in ('sent', 'delivery_unknown') then 'cooldown'
        else 'released'
      end,
      cooldown_until = case
        when p_outcome in ('sent', 'delivery_unknown') then reservation.cooldown_until
        else now()
      end,
      reservation_expires_at = now(),
      last_outcome = p_outcome,
      updated_at = now()
  where reservation.snapshot_recipient_id = p_snapshot_recipient_id;
  return found;
end $$;
revoke all on function public.complete_cofre_campaign_reservation(uuid, text)
  from public, anon, authenticated;
grant execute on function public.complete_cofre_campaign_reservation(uuid, text)
  to service_role;

create or replace function public.record_cofre_campaign_state(
  p_campaign_kind text,
  p_campaign_id uuid,
  p_product_key text,
  p_cnpj text,
  p_channel text,
  p_contact_key text,
  p_state text,
  p_metadata jsonb default '{}'::jsonb
)
returns public.crm_company_product_contacts
language plpgsql
security definer
set search_path = ''
as $$
declare
  empresa_id_value uuid;
  cnpj_value text := regexp_replace(coalesce(p_cnpj, ''), '[^0-9]', '', 'g');
  product_value text := lower(btrim(coalesce(p_product_key, '')));
  company_ref_value uuid;
  existing_state text;
  result_row public.crm_company_product_contacts;
begin
  if (select auth.uid()) is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;
  if p_campaign_kind = 'whatsapp' then
    select campaign.empresa_id into empresa_id_value
    from public.blast_campaigns campaign where campaign.id = p_campaign_id;
  elsif p_campaign_kind = 'email' then
    select campaign.empresa_id into empresa_id_value
    from public.email_campaigns campaign where campaign.id = p_campaign_id;
  else
    raise exception 'invalid campaign kind' using errcode = '22023';
  end if;
  if empresa_id_value is null then
    raise exception 'campaign not found' using errcode = 'P0002';
  end if;
  if not private.crm_can_access_empresa(empresa_id_value) then
    raise exception 'campaign tenant access denied' using errcode = '42501';
  end if;
  if cnpj_value !~ '^[0-9]{14}$'
     or product_value !~ '^[a-z0-9][a-z0-9._-]{0,63}$'
     or p_channel not in ('whatsapp', 'email', 'other')
     or btrim(coalesce(p_contact_key, '')) !~ '^[a-f0-9]{64}$'
     or p_state not in ('new', 'contacted', 'responded', 'qualified', 'sold', 'paid', 'returned')
     or jsonb_typeof(coalesce(p_metadata, '{}'::jsonb)) <> 'object'
     or octet_length(coalesce(p_metadata, '{}'::jsonb)::text) > 8192 then
    raise exception 'invalid lifecycle payload' using errcode = '22023';
  end if;

  insert into public.crm_company_refs (empresa_id, cnpj_digits, source_key, last_seen_at)
  values (empresa_id_value, cnpj_value, 'cofre', now())
  on conflict (empresa_id, cnpj_digits) do update set last_seen_at = now()
  returning id into company_ref_value;

  select contact.lifecycle_state into existing_state
  from public.crm_company_product_contacts contact
  where contact.empresa_id = empresa_id_value
    and contact.product_key = product_value
    and contact.cnpj_digits = cnpj_value
    and contact.channel = p_channel
    and contact.contact_key = btrim(p_contact_key)
  for update;

  if existing_state is not null and p_state <> 'returned' and
     array_position(array['new','contacted','responded','qualified','sold','paid','returned'], p_state) <
     array_position(array['new','contacted','responded','qualified','sold','paid','returned'], existing_state) then
    raise exception 'lifecycle state cannot move backwards' using errcode = '22023';
  end if;

  insert into public.crm_company_product_contacts (
    empresa_id, company_ref_id, cnpj_digits, product_key, channel, contact_key,
    lifecycle_state, last_campaign_kind, last_campaign_id, last_actor_user_id,
    first_contacted_at, last_state_at, metadata
  ) values (
    empresa_id_value, company_ref_value, cnpj_value, product_value, p_channel,
    btrim(p_contact_key), p_state, p_campaign_kind, p_campaign_id, (select auth.uid()),
    case when p_state <> 'new' then now() else null end, now(), coalesce(p_metadata, '{}'::jsonb)
  )
  on conflict (empresa_id, product_key, cnpj_digits, channel, contact_key) do update
  set lifecycle_state = excluded.lifecycle_state,
      last_campaign_kind = excluded.last_campaign_kind,
      last_campaign_id = excluded.last_campaign_id,
      last_actor_user_id = excluded.last_actor_user_id,
      first_contacted_at = coalesce(public.crm_company_product_contacts.first_contacted_at, excluded.first_contacted_at),
      last_state_at = now(),
      metadata = public.crm_company_product_contacts.metadata || excluded.metadata,
      updated_at = now()
  returning * into result_row;

  insert into public.crm_company_events (
    empresa_id, company_ref_id, cnpj_digits, event_type, campaign_id,
    actor_user_id, metadata
  ) values (
    empresa_id_value, company_ref_value, cnpj_value, 'campaign_' || p_state,
    p_campaign_id, (select auth.uid()),
    jsonb_build_object('product_key', product_value, 'channel', p_channel,
      'contact_key', btrim(p_contact_key), 'campaign_kind', p_campaign_kind) || coalesce(p_metadata, '{}'::jsonb)
  );
  return result_row;
end $$;
revoke all on function public.record_cofre_campaign_state(text, uuid, text, text, text, text, text, jsonb)
  from public, anon;
grant execute on function public.record_cofre_campaign_state(text, uuid, text, text, text, text, text, jsonb)
  to authenticated, service_role;

drop trigger if exists crm_company_product_contacts_tenant on public.crm_company_product_contacts;
create trigger crm_company_product_contacts_tenant
  before insert or update on public.crm_company_product_contacts
  for each row execute function private.crm_assert_company_ref_tenant();
drop trigger if exists update_crm_campaign_recipient_reservations_updated_at on public.crm_campaign_recipient_reservations;
create trigger update_crm_campaign_recipient_reservations_updated_at
  before update on public.crm_campaign_recipient_reservations
  for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_company_product_contacts_updated_at on public.crm_company_product_contacts;
create trigger update_crm_company_product_contacts_updated_at
  before update on public.crm_company_product_contacts
  for each row execute function public.update_updated_at_column();

alter table public.crm_campaign_recipient_reservations enable row level security;
alter table public.crm_company_product_contacts enable row level security;
revoke all on public.crm_campaign_recipient_reservations, public.crm_company_product_contacts from anon;
revoke all on public.crm_campaign_recipient_reservations, public.crm_company_product_contacts from authenticated;
grant all on public.crm_campaign_recipient_reservations, public.crm_company_product_contacts to service_role;
grant select on public.crm_company_product_contacts to authenticated;
create policy crm_company_product_contacts_member_read
  on public.crm_company_product_contacts for select to authenticated
  using (private.crm_can_access_empresa(empresa_id));

commit;

