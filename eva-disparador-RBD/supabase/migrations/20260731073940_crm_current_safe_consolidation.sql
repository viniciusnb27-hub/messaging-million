begin;

-- Safe CRM consolidation slice.
-- This migration intentionally keeps crm_empresas, crm_empresa_members and
-- crm_leads as the canonical model. It does not introduce CRM2 workspaces or a
-- parallel lead/contact model.

create or replace function public.crm_search_leads(
  p_pipeline_id uuid,
  p_search text default null,
  p_stage_id uuid default null,
  p_seller_id uuid default null,
  p_lifecycle_status text default null,
  p_limit integer default 1000,
  p_offset integer default 0
)
returns setof public.crm_leads
language sql
stable
security invoker
set search_path = public, private
as $$
  select lead.*
  from public.crm_leads lead
  where lead.pipeline_id = p_pipeline_id
    and (p_stage_id is null or lead.stage_id = p_stage_id)
    and (p_seller_id is null or lead.assigned_seller_id = p_seller_id)
    and (p_lifecycle_status is null or lead.lifecycle_status = p_lifecycle_status)
    and (
      nullif(btrim(p_search), '') is null
      or lead.contact_name ilike '%' || btrim(p_search) || '%'
      or coalesce(lead.contact_number, '') ilike '%' || btrim(p_search) || '%'
      or coalesce(lead.primary_email, '') ilike '%' || btrim(p_search) || '%'
      or exists (
        select 1
        from public.crm_lead_identities identity_row
        where identity_row.lead_id = lead.id
          and identity_row.empresa_id = lead.empresa_id
          and (
            identity_row.canonical_value ilike '%' || regexp_replace(btrim(p_search), '\\s', '', 'g') || '%'
            or coalesce(identity_row.display_value, '') ilike '%' || btrim(p_search) || '%'
          )
      )
    )
  order by lead.updated_at desc, lead.id
  limit least(greatest(coalesce(p_limit, 1000), 1), 1000)
  offset greatest(coalesce(p_offset, 0), 0)
$$;

revoke all on function public.crm_search_leads(uuid, text, uuid, uuid, text, integer, integer)
  from public, anon;
grant execute on function public.crm_search_leads(uuid, text, uuid, uuid, text, integer, integer)
  to authenticated, service_role;

create or replace function private.sync_crm_lead_identities()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_phone text;
  normalized_email text;
begin
  normalized_phone := regexp_replace(coalesce(new.contact_number, ''), '\\D', '', 'g');
  normalized_email := lower(btrim(coalesce(new.primary_email, '')));

  if normalized_phone <> '' then
    insert into public.crm_lead_identities (
      empresa_id, lead_id, kind, canonical_value, display_value, last_seen_at
    )
    values (
      new.empresa_id, new.id, 'phone', normalized_phone, new.contact_number, now()
    )
    on conflict (empresa_id, kind, canonical_value) do update
      set display_value = excluded.display_value,
          last_seen_at = now();
  end if;

  if normalized_email <> '' then
    insert into public.crm_lead_identities (
      empresa_id, lead_id, kind, canonical_value, display_value, last_seen_at
    )
    values (
      new.empresa_id, new.id, 'email', normalized_email, new.primary_email, now()
    )
    on conflict (empresa_id, kind, canonical_value) do update
      set display_value = excluded.display_value,
          last_seen_at = now();
  end if;

  return new;
end
$$;

revoke all on function private.sync_crm_lead_identities() from public, anon, authenticated;
grant execute on function private.sync_crm_lead_identities() to service_role;

drop trigger if exists sync_crm_lead_identities on public.crm_leads;
create trigger sync_crm_lead_identities
after insert or update of contact_number, primary_email on public.crm_leads
for each row execute function private.sync_crm_lead_identities();

-- Backfill normalized e-mail identities. Phone identities were already
-- backfilled by the tenant foundation migration.
insert into public.crm_lead_identities (
  empresa_id, lead_id, kind, canonical_value, display_value
)
select distinct on (lead.empresa_id, lower(btrim(lead.primary_email)))
  lead.empresa_id,
  lead.id,
  'email',
  lower(btrim(lead.primary_email)),
  lead.primary_email
from public.crm_leads lead
where nullif(btrim(lead.primary_email), '') is not null
order by lead.empresa_id, lower(btrim(lead.primary_email)), lead.created_at, lead.id
on conflict (empresa_id, kind, canonical_value) do update
  set display_value = excluded.display_value,
      last_seen_at = now();

create or replace function private.audit_crm_lead_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  event_action text;
  event_metadata jsonb;
begin
  if tg_op = 'INSERT' then
    event_action := 'lead_created';
    event_metadata := jsonb_build_object(
      'pipeline_id', new.pipeline_id,
      'stage_id', new.stage_id,
      'assigned_seller_id', new.assigned_seller_id,
      'lifecycle_status', new.lifecycle_status,
      'value', new.value
    );
  else
    event_action := 'lead_updated';
    event_metadata := jsonb_strip_nulls(jsonb_build_object(
      'from_stage_id', case when old.stage_id is distinct from new.stage_id then old.stage_id end,
      'to_stage_id', case when old.stage_id is distinct from new.stage_id then new.stage_id end,
      'from_seller_id', case when old.assigned_seller_id is distinct from new.assigned_seller_id then old.assigned_seller_id end,
      'to_seller_id', case when old.assigned_seller_id is distinct from new.assigned_seller_id then new.assigned_seller_id end,
      'from_lifecycle_status', case when old.lifecycle_status is distinct from new.lifecycle_status then old.lifecycle_status end,
      'to_lifecycle_status', case when old.lifecycle_status is distinct from new.lifecycle_status then new.lifecycle_status end,
      'from_value', case when old.value is distinct from new.value then old.value end,
      'to_value', case when old.value is distinct from new.value then new.value end,
      'contact_name_changed', case when old.contact_name is distinct from new.contact_name then true end,
      'contact_number_changed', case when old.contact_number is distinct from new.contact_number then true end,
      'primary_email_changed', case when old.primary_email is distinct from new.primary_email then true end,
      'notes_changed', case when old.notes is distinct from new.notes then true end
    ));

    if event_metadata = '{}'::jsonb then
      return new;
    end if;
  end if;

  insert into public.crm_lead_audit_events (
    empresa_id, lead_id, actor_user_id, source, action, metadata
  )
  values (
    new.empresa_id, new.id, auth.uid(), 'crm', event_action, event_metadata
  );

  return new;
end
$$;

revoke all on function private.audit_crm_lead_change() from public, anon, authenticated;
grant execute on function private.audit_crm_lead_change() to service_role;

drop trigger if exists audit_crm_lead_change on public.crm_leads;
create trigger audit_crm_lead_change
after insert or update on public.crm_leads
for each row execute function private.audit_crm_lead_change();

create or replace function private.crm_get_lead_timeline(
  p_lead_id uuid,
  p_limit integer default 100
)
returns table (
  id uuid,
  source text,
  action text,
  metadata jsonb,
  actor_user_id uuid,
  created_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select event.id,
         event.source,
         event.action,
         event.metadata,
         event.actor_user_id,
         event.created_at
  from public.crm_lead_audit_events event
  join public.crm_leads lead on lead.id = event.lead_id
  where event.lead_id = p_lead_id
    and private.crm_has_empresa_access(lead.empresa_id)
  order by event.created_at desc, event.id desc
  limit least(greatest(coalesce(p_limit, 100), 1), 250)
$$;

revoke all on function private.crm_get_lead_timeline(uuid, integer)
  from public, anon;
grant execute on function private.crm_get_lead_timeline(uuid, integer)
  to authenticated, service_role;

create or replace function public.crm_get_lead_timeline(
  p_lead_id uuid,
  p_limit integer default 100
)
returns table (
  id uuid,
  source text,
  action text,
  metadata jsonb,
  actor_user_id uuid,
  created_at timestamptz
)
language sql
stable
security invoker
set search_path = public, private
as $$
  select *
  from private.crm_get_lead_timeline(p_lead_id, p_limit)
$$;

revoke all on function public.crm_get_lead_timeline(uuid, integer) from public, anon;
grant execute on function public.crm_get_lead_timeline(uuid, integer)
  to authenticated, service_role;

create or replace function public.crm_get_lead_identities(p_lead_id uuid)
returns table (
  id uuid,
  kind text,
  canonical_value text,
  display_value text,
  verified_at timestamptz,
  first_seen_at timestamptz,
  last_seen_at timestamptz
)
language sql
stable
security invoker
set search_path = public, private
as $$
  select identity_row.id,
         identity_row.kind,
         identity_row.canonical_value,
         identity_row.display_value,
         identity_row.verified_at,
         identity_row.first_seen_at,
         identity_row.last_seen_at
  from public.crm_lead_identities identity_row
  join public.crm_leads lead on lead.id = identity_row.lead_id
  where identity_row.lead_id = p_lead_id
    and identity_row.empresa_id = lead.empresa_id
    and private.crm_has_empresa_access(lead.empresa_id)
  order by identity_row.kind, identity_row.last_seen_at desc, identity_row.id
$$;

revoke all on function public.crm_get_lead_identities(uuid) from public, anon;
grant execute on function public.crm_get_lead_identities(uuid)
  to authenticated, service_role;

create or replace function public.crm_find_lead_duplicates(p_lead_id uuid)
returns table (
  lead_id uuid,
  contact_name text,
  contact_number text,
  primary_email text,
  matched_on text[]
)
language sql
stable
security invoker
set search_path = public, private
as $$
  with target as (
    select lead.*,
           regexp_replace(coalesce(lead.contact_number, ''), '\\D', '', 'g') as normalized_phone,
           lower(btrim(coalesce(lead.primary_email, ''))) as normalized_email
    from public.crm_leads lead
    where lead.id = p_lead_id
      and private.crm_has_empresa_access(lead.empresa_id)
  )
  select candidate.id,
         candidate.contact_name,
         candidate.contact_number,
         candidate.primary_email,
         array_remove(array[
           case when target.normalized_phone <> ''
                     and regexp_replace(coalesce(candidate.contact_number, ''), '\\D', '', 'g') = target.normalized_phone
                then 'phone' end,
           case when target.normalized_email <> ''
                     and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
                then 'email' end
         ], null)::text[]
  from target
  join public.crm_leads candidate
    on candidate.empresa_id = target.empresa_id
   and candidate.id <> target.id
  where (
      target.normalized_phone <> ''
      and regexp_replace(coalesce(candidate.contact_number, ''), '\\D', '', 'g') = target.normalized_phone
    ) or (
      target.normalized_email <> ''
      and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
    )
  order by candidate.updated_at desc, candidate.id
  limit 25
$$;

revoke all on function public.crm_find_lead_duplicates(uuid) from public, anon;
grant execute on function public.crm_find_lead_duplicates(uuid)
  to authenticated, service_role;

commit;
