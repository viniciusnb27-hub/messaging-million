-- Store one canonical representation for every *new* WhatsApp campaign
-- recipient. Historical rows may contain encrypted/legacy provider values, so
-- this migration intentionally does not rewrite them without a separate,
-- receipt-aware data-reconciliation plan.
create or replace function private.eva_canonical_blast_contact_phone_strict(p_phone text)
returns text
language plpgsql
immutable
strict
set search_path = pg_catalog
as $$
declare
  v_digits text := regexp_replace(p_phone, '\D', '', 'g');
begin
  if length(v_digits) = 10 then
    v_digits := '55' || left(v_digits, 2) || '9' || substring(v_digits from 3);
  elsif length(v_digits) = 11 then
    v_digits := '55' || v_digits;
  elsif length(v_digits) = 12 and left(v_digits, 2) = '55' then
    raise exception 'ambiguous_whatsapp_destination_requires_ninth_digit'
      using errcode = '22023';
  end if;

  if v_digits !~ '^55[1-9][0-9]9[0-9]{8}$' then
    raise exception 'invalid_whatsapp_destination' using errcode = '22023';
  end if;

  return v_digits;
end;
$$;

create or replace function private.eva_normalize_blast_contact_phone()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  -- Legacy queue/test paths accept broader historical payloads. New contacts
  -- created by the campaign UI declare their provenance and are fail-closed.
  if new.source_system in ('manual_campaign_upload', 'controlled_test_canary') then
    new.phone := private.eva_canonical_blast_contact_phone_strict(new.phone);
  end if;
  return new;
end;
$$;

revoke all on function private.eva_canonical_blast_contact_phone_strict(text)
  from public, anon, authenticated;
revoke all on function private.eva_normalize_blast_contact_phone()
  from public, anon, authenticated;

alter table public.blast_contacts
  add column if not exists source_system text;

alter table public.blast_contacts
  drop constraint if exists blast_contacts_phone_canonical_check;

alter table public.blast_contacts
  add constraint blast_contacts_phone_canonical_check
  check (
    source_system not in ('manual_campaign_upload', 'controlled_test_canary')
    or phone ~ '^55[1-9][0-9]9[0-9]{8}$'
  ) not valid;

-- This unique index applies to the canonical values enforced for all new rows.
-- It deliberately excludes unreconciled historical representations.
create unique index if not exists blast_contacts_campaign_canonical_phone_key
  on public.blast_contacts (campaign_id, phone)
  where source_system in ('manual_campaign_upload', 'controlled_test_canary')
    and phone ~ '^55[1-9][0-9]9[0-9]{8}$';

drop trigger if exists eva_normalize_blast_contact_phone on public.blast_contacts;
create trigger eva_normalize_blast_contact_phone
  before insert or update of phone on public.blast_contacts
  for each row execute function private.eva_normalize_blast_contact_phone();
