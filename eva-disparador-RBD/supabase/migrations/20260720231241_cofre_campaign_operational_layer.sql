begin;

-- This is an operational overlay only.  The lead vault remains the source of
-- truth and no lead payload is copied into this database.
create table if not exists public.crm_company_refs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  cnpj_digits text not null check (cnpj_digits ~ '^[0-9]{14}$'),
  source_key text not null default 'cofre' check (char_length(btrim(source_key)) between 2 and 64),
  source_lead_ref text,
  display_name text,
  source_updated_at timestamptz,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, cnpj_digits)
);

create table if not exists public.crm_company_markers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  company_ref_id uuid not null references public.crm_company_refs(id) on delete cascade,
  status text not null default 'new' check (status in ('new', 'reviewing', 'selected', 'contacted', 'interested', 'not_interested', 'customer', 'blocked')),
  priority smallint not null default 0 check (priority between 0 and 5),
  assigned_user_id uuid references auth.users(id) on delete set null,
  next_action_at timestamptz,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, company_ref_id)
);

create table if not exists public.crm_company_notes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  company_ref_id uuid not null references public.crm_company_refs(id) on delete cascade,
  body text not null check (char_length(btrim(body)) between 1 and 8000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.crm_company_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  company_ref_id uuid references public.crm_company_refs(id) on delete set null,
  cnpj_digits text not null check (cnpj_digits ~ '^[0-9]{14}$'),
  event_type text not null check (char_length(btrim(event_type)) between 2 and 80),
  campaign_id uuid,
  actor_user_id uuid references auth.users(id) on delete set null,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  occurred_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

alter table public.crm_leads
  add column if not exists company_ref_id uuid references public.crm_company_refs(id) on delete set null;

-- Campaigns may use a versioned collection in the vault.  The filters are a
-- reproducibility record, never executable SQL supplied by a browser.
alter table public.crm_campaign_segments
  add column if not exists source_kind text not null default 'crm' check (source_kind in ('crm', 'cofre', 'mixed')),
  add column if not exists dataset_collection_id uuid,
  add column if not exists dataset_collection_version integer,
  add column if not exists recipient_mode text not null default 'all_contacts' check (recipient_mode in ('all_contacts'));

alter table public.crm_campaign_snapshot_recipients
  alter column lead_id drop not null,
  add column if not exists company_ref_id uuid references public.crm_company_refs(id) on delete set null,
  add column if not exists cnpj_digits text check (cnpj_digits is null or cnpj_digits ~ '^[0-9]{14}$'),
  add column if not exists source_lead_ref text,
  add column if not exists source_updated_at timestamptz,
  add column if not exists destination_normalized text,
  add column if not exists destination_hash text;
alter table public.crm_campaign_snapshot_recipients
  add constraint crm_campaign_snapshot_recipient_identity_present
  check (lead_id is not null or company_ref_id is not null or cnpj_digits is not null) not valid;
alter table public.crm_campaign_snapshot_recipients
  validate constraint crm_campaign_snapshot_recipient_identity_present;

alter table public.blast_contacts
  add column if not exists company_ref_id uuid references public.crm_company_refs(id) on delete set null,
  add column if not exists cnpj_digits text check (cnpj_digits is null or cnpj_digits ~ '^[0-9]{14}$'),
  add column if not exists destination_hash text;
alter table public.email_campaign_recipients
  add column if not exists company_ref_id uuid references public.crm_company_refs(id) on delete set null,
  add column if not exists cnpj_digits text check (cnpj_digits is null or cnpj_digits ~ '^[0-9]{14}$'),
  add column if not exists destination_hash text;

alter table public.crm_campaign_snapshot_recipients
  drop constraint if exists crm_campaign_snapshot_recipients_snapshot_id_lead_id_channel_key;
create unique index if not exists crm_campaign_snapshot_recipient_destination_unique
  on public.crm_campaign_snapshot_recipients (snapshot_id, channel, destination_hash)
  where destination_hash is not null;
create unique index if not exists crm_campaign_snapshot_recipient_lead_unique
  on public.crm_campaign_snapshot_recipients (snapshot_id, lead_id, channel)
  where lead_id is not null;

alter table public.crm_contact_suppressions
  alter column lead_id drop not null,
  add column if not exists company_ref_id uuid references public.crm_company_refs(id) on delete set null,
  add column if not exists cnpj_digits text check (cnpj_digits is null or cnpj_digits ~ '^[0-9]{14}$'),
  add column if not exists destination_hash text;
alter table public.crm_contact_suppressions
  add constraint crm_contact_suppression_identity_present
  check (lead_id is not null or company_ref_id is not null or cnpj_digits is not null or destination_hash is not null) not valid;
alter table public.crm_contact_suppressions
  validate constraint crm_contact_suppression_identity_present;
alter table public.crm_contact_suppressions
  drop constraint if exists crm_contact_suppressions_empresa_id_lead_id_channel_active_key;
create unique index if not exists crm_contact_suppressions_external_unique
  on public.crm_contact_suppressions (empresa_id, channel, active, cnpj_digits, destination_hash)
  where lead_id is null;
create unique index if not exists crm_contact_suppressions_lead_unique
  on public.crm_contact_suppressions (empresa_id, lead_id, channel, active)
  where lead_id is not null;

create index if not exists crm_company_refs_empresa_cnpj_idx on public.crm_company_refs (empresa_id, cnpj_digits);
create index if not exists crm_company_markers_queue_idx on public.crm_company_markers (empresa_id, status, next_action_at);
create index if not exists crm_company_notes_timeline_idx on public.crm_company_notes (empresa_id, company_ref_id, created_at desc);
create index if not exists crm_company_events_timeline_idx on public.crm_company_events (empresa_id, cnpj_digits, occurred_at desc);
create index if not exists crm_campaign_snapshot_recipients_cofre_idx on public.crm_campaign_snapshot_recipients (empresa_id, cnpj_digits, channel) where cnpj_digits is not null;
create index if not exists crm_contact_suppressions_cnpj_idx on public.crm_contact_suppressions (empresa_id, cnpj_digits, channel) where active and cnpj_digits is not null;
create index if not exists crm_contact_suppressions_destination_hash_idx on public.crm_contact_suppressions (empresa_id, destination_hash, channel) where active and destination_hash is not null;

-- A foreign key alone cannot prove that a referenced operational company
-- belongs to the same tenant. Keep that invariant in the database.
create or replace function private.crm_assert_company_ref_tenant() returns trigger
language plpgsql security definer set search_path = public, private as $$
declare v_empresa_id uuid;
begin
  if new.company_ref_id is null then return new; end if;
  select empresa_id into v_empresa_id from public.crm_company_refs where id = new.company_ref_id;
  if v_empresa_id is null or v_empresa_id <> new.empresa_id then
    raise exception 'company_ref_id must belong to empresa_id';
  end if;
  return new;
end $$;
revoke all on function private.crm_assert_company_ref_tenant() from public, anon, authenticated;
grant execute on function private.crm_assert_company_ref_tenant() to authenticated, service_role;
drop trigger if exists crm_company_markers_company_ref_tenant on public.crm_company_markers;
create trigger crm_company_markers_company_ref_tenant before insert or update on public.crm_company_markers for each row execute function private.crm_assert_company_ref_tenant();
drop trigger if exists crm_company_notes_company_ref_tenant on public.crm_company_notes;
create trigger crm_company_notes_company_ref_tenant before insert or update on public.crm_company_notes for each row execute function private.crm_assert_company_ref_tenant();
drop trigger if exists crm_company_events_company_ref_tenant on public.crm_company_events;
create trigger crm_company_events_company_ref_tenant before insert or update on public.crm_company_events for each row execute function private.crm_assert_company_ref_tenant();

alter table public.crm_company_refs enable row level security;
alter table public.crm_company_markers enable row level security;
alter table public.crm_company_notes enable row level security;
alter table public.crm_company_events enable row level security;
revoke all on public.crm_company_refs, public.crm_company_markers, public.crm_company_notes, public.crm_company_events from anon;
grant select, insert, update, delete on public.crm_company_refs, public.crm_company_markers, public.crm_company_notes, public.crm_company_events to authenticated;
grant all on public.crm_company_refs, public.crm_company_markers, public.crm_company_notes, public.crm_company_events to service_role;

create policy crm_company_refs_member_access on public.crm_company_refs for all to authenticated
  using (private.crm_can_access_empresa(empresa_id)) with check (private.crm_can_access_empresa(empresa_id));
create policy crm_company_markers_member_access on public.crm_company_markers for all to authenticated
  using (private.crm_can_access_empresa(empresa_id)) with check (private.crm_can_access_empresa(empresa_id));
create policy crm_company_notes_member_access on public.crm_company_notes for all to authenticated
  using (private.crm_can_access_empresa(empresa_id)) with check (private.crm_can_access_empresa(empresa_id));
create policy crm_company_events_member_read on public.crm_company_events for select to authenticated
  using (private.crm_can_access_empresa(empresa_id));
create policy crm_company_events_member_insert on public.crm_company_events for insert to authenticated
  with check (private.crm_can_access_empresa(empresa_id));

drop trigger if exists update_crm_company_refs_updated_at on public.crm_company_refs;
create trigger update_crm_company_refs_updated_at before update on public.crm_company_refs for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_company_markers_updated_at on public.crm_company_markers;
create trigger update_crm_company_markers_updated_at before update on public.crm_company_markers for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_company_notes_updated_at on public.crm_company_notes;
create trigger update_crm_company_notes_updated_at before update on public.crm_company_notes for each row execute function public.update_updated_at_column();

commit;
