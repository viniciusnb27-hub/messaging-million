-- Recoverable, C-Level-governed archival of MobiMedical CRM-only leads.
-- No lead, identity, consent/suppression, clinical, financial, or audit row is
-- deleted. Candidates with downstream references are excluded fail-closed.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values (
  'CRM_LEAD_ARCHIVE_RESET',
  'CRM',
  'Arquivamento recuperável de leads MobiMedical autorizado pelo C-Level',
  'HIGH'
)
on conflict (code) do update set
  active = true,
  domain = excluded.domain,
  title = excluded.title,
  risk_class = excluded.risk_class;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values (
  'CRM_LEAD_ARCHIVE_RESTORE',
  'CRM',
  'Restauração governada de lote de leads MobiMedical',
  'HIGH'
)
on conflict (code) do update set
  active = true,
  domain = excluded.domain,
  title = excluded.title,
  risk_class = excluded.risk_class;

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
)
values
  ('crm.lead.mobimedical.archive_unlinked', 'CRM', 'CRM_LEAD_ARCHIVE_BATCH', 'CUSTOM', '*', 'HIGH', true, false),
  ('crm.lead.mobimedical.restore_archive', 'CRM', 'CRM_LEAD_ARCHIVE_BATCH', 'CUSTOM', '*', 'HIGH', true, false)
on conflict (command_type) do update set
  domain = excluded.domain,
  record_type = excluded.record_type,
  mutation_mode = excluded.mutation_mode,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = false,
  active = true;

create or replace function private.eva_crm_mobimedical_archive_catalog_approved(
  p_command_type text
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.eva_command_catalog catalog_row
    where catalog_row.command_type = p_command_type
      and catalog_row.domain = 'CRM'
      and catalog_row.record_type = 'CRM_LEAD_ARCHIVE_BATCH'
      and catalog_row.mutation_mode = 'CUSTOM'
      and catalog_row.required_capability = '*'
      and catalog_row.risk_class = 'HIGH'
      and catalog_row.requires_human_approval
      and not catalog_row.external_effect
      and catalog_row.active
  );
$$;
revoke all on function private.eva_crm_mobimedical_archive_catalog_approved(text)
  from public, anon, authenticated;
grant execute on function private.eva_crm_mobimedical_archive_catalog_approved(text)
  to service_role;

create table private.eva_crm_lead_archive_items (
  batch_id uuid not null references public.eva_commands(id) on delete restrict,
  lead_id uuid not null references public.crm_leads(id) on delete restrict,
  previous_lifecycle_status text not null
    check (previous_lifecycle_status in ('active', 'qualified', 'converted', 'lost')),
  previous_updated_at timestamptz not null,
  archived_updated_at timestamptz not null,
  primary key (batch_id, lead_id)
);

alter table private.eva_crm_lead_archive_items enable row level security;
revoke all on table private.eva_crm_lead_archive_items from public, anon, authenticated;
grant all on table private.eva_crm_lead_archive_items to service_role;

-- Archived MobiMedical history stays selectable through the explicit
-- "archived" filter, but disappears from the CRM's default view.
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
    and (
      (p_lifecycle_status is not null and lead.lifecycle_status = p_lifecycle_status)
      or (
        p_lifecycle_status is null
        and (
          lead.empresa_id <> '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
          or lead.lifecycle_status <> 'archived'
        )
      )
    )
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

create or replace function private.eva_crm_mobimedical_lead_has_protected_reference(
  p_empresa_id uuid,
  p_lead_id uuid
) returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_fk record;
  v_referenced boolean;
begin
  if p_empresa_id is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
     or p_lead_id is null then
    return true;
  end if;

  -- These are preserved CRM history/identity controls. Open follow-up tasks,
  -- active commercial ownership, campaign snapshots, ERP, patient, clinical,
  -- finance, and unknown future FK references are not in this allowlist.
  for v_fk in
    select
      child_ns.nspname as child_schema,
      child.relname as child_table,
      max(child_att.attname) filter (where parent_att.attname = 'id') as lead_id_column
    from pg_catalog.pg_constraint constraint_row
    join pg_catalog.pg_class child on child.oid = constraint_row.conrelid
    join pg_catalog.pg_namespace child_ns on child_ns.oid = child.relnamespace
    cross join lateral pg_catalog.unnest(constraint_row.conkey)
      with ordinality as key_ordinal(attnum, ordinality)
    join pg_catalog.pg_attribute child_att
      on child_att.attrelid = child.oid and child_att.attnum = key_ordinal.attnum
    join pg_catalog.pg_class parent on parent.oid = constraint_row.confrelid
    join pg_catalog.pg_attribute parent_att
      on parent_att.attrelid = parent.oid
     and parent_att.attnum = (constraint_row.confkey)[key_ordinal.ordinality]
    where constraint_row.contype = 'f'
      and constraint_row.confrelid = 'public.crm_leads'::regclass
    group by child_ns.nspname, child.relname, constraint_row.oid
    having bool_or(parent_att.attname = 'id')
  loop
    if (v_fk.child_schema || '.' || v_fk.child_table) = any (array[
      'public.crm_lead_audit_events',
      'public.crm_lead_identities',
      'public.crm_lead_import_rows',
      'public.crm_lead_inbound_requests',
      'public.crm_lead_origins',
      'public.crm_lead_tag_links',
      'public.crm_contact_preferences',
      'public.crm_contact_suppressions',
      'public.crm_campaign_delivery_events',
      'public.lead_tasks',
      'private.eva_lead_commercial_assignments',
      'private.eva_crm_lead_archive_items'
    ]) then
      continue;
    end if;

    execute pg_catalog.format(
      'select exists (select 1 from %I.%I where %I = $1)',
      v_fk.child_schema,
      v_fk.child_table,
      v_fk.lead_id_column
    ) into v_referenced using p_lead_id;
    if coalesce(v_referenced, false) then
      return true;
    end if;
  end loop;

  if exists (
    select 1
    from public.lead_tasks task_row
    where task_row.lead_id = p_lead_id and not task_row.done
  ) then
    return true;
  end if;

  if exists (
    select 1
    from private.eva_lead_commercial_assignments assignment_row
    where assignment_row.empresa_id = p_empresa_id
      and assignment_row.lead_id = p_lead_id
      and assignment_row.active
  ) then
    return true;
  end if;

  if exists (
    select 1
    from public.eva_legal_holds hold_row
    where hold_row.empresa_id = p_empresa_id
      and hold_row.scope_key = p_lead_id::text
      and hold_row.status = 'ACTIVE'
  ) then
    return true;
  end if;

  return false;
end;
$$;
revoke all on function private.eva_crm_mobimedical_lead_has_protected_reference(uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_crm_mobimedical_lead_has_protected_reference(uuid, uuid)
  to service_role;

-- Serialize protected child-reference writes against the parent-row locks
-- acquired by the archive operation. FOR SHARE conflicts with the archive's
-- FOR UPDATE; a waiting writer sees the committed archived state and fails.
create or replace function private.eva_crm_mobimedical_lead_reference_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lead_id uuid;
  v_empresa_id uuid;
  v_lifecycle_status text;
  v_row jsonb := pg_catalog.to_jsonb(new);
begin
  v_lead_id := nullif(v_row ->> tg_argv[0], '')::uuid;
  if v_lead_id is null then
    return new;
  end if;

  select lead_row.empresa_id, lead_row.lifecycle_status
    into v_empresa_id, v_lifecycle_status
  from public.crm_leads lead_row
  where lead_row.id = v_lead_id
  for share;

  if not found
     or v_empresa_id is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
     or v_lifecycle_status <> 'archived' then
    return new;
  end if;

  if tg_argv[1] = 'task'
     and coalesce((v_row ->> 'done')::boolean, false) then
    return new;
  end if;
  if tg_argv[1] = 'assignment'
     and not coalesce((v_row ->> 'active')::boolean, true) then
    return new;
  end if;

  raise exception 'crm_lead_archived_reference_denied' using errcode = '55000';
end;
$$;
revoke all on function private.eva_crm_mobimedical_lead_reference_guard()
  from public, anon, authenticated;
grant execute on function private.eva_crm_mobimedical_lead_reference_guard()
  to service_role;

-- Keep the candidate cohort detached from all conversations. The same lead-row
-- lock used by archiving serializes a concurrent conversation attachment; this
-- guard rejects an attachment that resumes after the lead has been archived.
-- Archive and restore lifecycle transitions must also have a matching in-flight
-- governed command and an immutable batch item.
create or replace function private.eva_crm_mobimedical_lead_archive_state_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
       and new.lifecycle_status = 'archived' then
      raise exception 'crm_lead_archive_command_required' using errcode = '55000';
    end if;
    return new;
  end if;

  if old.empresa_id is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
     and new.empresa_id is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid then
    return new;
  end if;

  if new.empresa_id is distinct from old.empresa_id then
    raise exception 'crm_lead_archive_company_transfer_denied' using errcode = '55000';
  end if;

  if old.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
     and old.lifecycle_status = 'archived'
     and new.conversation_id is distinct from old.conversation_id then
    raise exception 'crm_lead_archived_conversation_link_denied' using errcode = '55000';
  end if;

  if new.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
     and new.lifecycle_status = 'archived'
     and old.lifecycle_status is distinct from 'archived' then
    if new.conversation_id is not null then
      raise exception 'crm_lead_archive_conversation_link_denied' using errcode = '55000';
    end if;
    if not exists (
      select 1
      from public.eva_commands command_row
      join private.eva_crm_lead_archive_items item_row
        on item_row.batch_id = command_row.id
       and item_row.lead_id = old.id
      where command_row.command_type = 'crm.lead.mobimedical.archive_unlinked'
        and command_row.status = 'EXECUTING'
        and command_row.actor_user_id = auth.uid()
    ) then
      raise exception 'crm_lead_archive_command_required' using errcode = '55000';
    end if;
  end if;

  if old.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
     and old.lifecycle_status = 'archived'
     and new.lifecycle_status is distinct from 'archived'
     and not exists (
       select 1
       from public.eva_commands command_row
       join private.eva_crm_lead_archive_items item_row
         on item_row.batch_id::text = (command_row.payload ->> 'batchId')
        and item_row.lead_id = old.id
        and item_row.previous_lifecycle_status = new.lifecycle_status
       where command_row.command_type = 'crm.lead.mobimedical.restore_archive'
         and command_row.status = 'EXECUTING'
         and command_row.actor_user_id = auth.uid()
     ) then
    raise exception 'crm_lead_archive_restore_command_required' using errcode = '55000';
  end if;

  return new;
end;
$$;
revoke all on function private.eva_crm_mobimedical_lead_archive_state_guard()
  from public, anon, authenticated, service_role;
drop trigger if exists eva_mm_archive_insert_guard on public.crm_leads;
create trigger eva_mm_archive_insert_guard
before insert on public.crm_leads
for each row execute function private.eva_crm_mobimedical_lead_archive_state_guard();
drop trigger if exists eva_mm_archive_state_guard on public.crm_leads;
create trigger eva_mm_archive_state_guard
before update of empresa_id, lifecycle_status, conversation_id on public.crm_leads
for each row execute function private.eva_crm_mobimedical_lead_archive_state_guard();

-- Guard every current FK column that points at crm_leads.id, except append-only
-- audit/delivery history and contact preference/suppression records. Unknown
-- future relationships are excluded from the archive preview and writes to
-- archived MobiMedical leads fail closed.
do $$
declare
  v_fk record;
  v_trigger_name text;
  v_mode text;
begin
  for v_fk in
    select distinct
      child_ns.nspname as child_schema,
      child.relname as child_table,
      child_att.attname as lead_id_column
    from pg_catalog.pg_constraint constraint_row
    join pg_catalog.pg_class child on child.oid = constraint_row.conrelid
    join pg_catalog.pg_namespace child_ns on child_ns.oid = child.relnamespace
    cross join lateral pg_catalog.unnest(constraint_row.conkey)
      with ordinality as key_ordinal(attnum, ordinality)
    join pg_catalog.pg_attribute child_att
      on child_att.attrelid = child.oid and child_att.attnum = key_ordinal.attnum
    join pg_catalog.pg_class parent on parent.oid = constraint_row.confrelid
    join pg_catalog.pg_attribute parent_att
      on parent_att.attrelid = parent.oid
     and parent_att.attnum = (constraint_row.confkey)[key_ordinal.ordinality]
    where constraint_row.contype = 'f'
      and constraint_row.confrelid = 'public.crm_leads'::regclass
      and parent_att.attname = 'id'
      and (child_ns.nspname || '.' || child.relname) <> all (array[
        'public.crm_lead_audit_events',
        'public.crm_contact_preferences',
        'public.crm_contact_suppressions',
        'public.crm_campaign_delivery_events',
        'private.eva_crm_lead_archive_items'
      ])
  loop
    v_trigger_name := 'eva_mm_archive_guard_' ||
      pg_catalog.substr(pg_catalog.md5(
        v_fk.child_schema || '.' || v_fk.child_table || '.' || v_fk.lead_id_column
      ), 1, 24);
    v_mode := case
      when v_fk.child_schema = 'public' and v_fk.child_table = 'lead_tasks' then 'task'
      when v_fk.child_schema = 'private' and v_fk.child_table = 'eva_lead_commercial_assignments' then 'assignment'
      else 'deny'
    end;

    if not exists (
      select 1
      from pg_catalog.pg_trigger trigger_row
      join pg_catalog.pg_class child on child.oid = trigger_row.tgrelid
      join pg_catalog.pg_namespace child_ns on child_ns.oid = child.relnamespace
      where child_ns.nspname = v_fk.child_schema
        and child.relname = v_fk.child_table
        and trigger_row.tgname = v_trigger_name
        and not trigger_row.tgisinternal
    ) then
      execute pg_catalog.format(
        'create trigger %I before insert or update on %I.%I '
        'for each row execute function private.eva_crm_mobimedical_lead_reference_guard(%L, %L)',
        v_trigger_name,
        v_fk.child_schema,
        v_fk.child_table,
        v_fk.lead_id_column,
        v_mode
      );
    end if;
  end loop;
end;
$$;

create or replace function private.eva_crm_mobimedical_lead_archive_candidates()
returns table(lead_id uuid, lifecycle_status text, updated_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select lead_row.id, lead_row.lifecycle_status, lead_row.updated_at
  from public.crm_leads lead_row
  join public.crm_empresas company_row
    on company_row.id = lead_row.empresa_id
   and company_row.id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
   and company_row.name = 'MobiMedical'
   and company_row.slug = 'mobimedical-67043320000108'
   and company_row.active
  where lead_row.lifecycle_status <> 'archived'
    and lead_row.conversation_id is null
    and not private.eva_crm_mobimedical_lead_has_protected_reference(
      company_row.id, lead_row.id
    )
$$;
revoke all on function private.eva_crm_mobimedical_lead_archive_candidates()
  from public, anon, authenticated;
grant execute on function private.eva_crm_mobimedical_lead_archive_candidates()
  to service_role;

create or replace function private.eva_crm_mobimedical_archive_actor_allowed(
  p_actor_user_id uuid
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_actor_user_id is not null
    and auth.uid() is not null
    and auth.uid() = p_actor_user_id
    and private.eva_is_c_level_owner(p_actor_user_id)
    and private.eva_is_member(
      '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid, p_actor_user_id
    )
    and '*' = any(private.eva_effective_capabilities(
      '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid, p_actor_user_id
    ));
$$;
revoke all on function private.eva_crm_mobimedical_archive_actor_allowed(uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_crm_mobimedical_lead_archive_preview_for_actor(
  p_actor_user_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
  v_fingerprint text;
begin
  if auth.uid() is null or auth.uid() is distinct from p_actor_user_id then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  if not private.eva_crm_mobimedical_archive_actor_allowed(p_actor_user_id) then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  if not private.eva_crm_mobimedical_archive_catalog_approved(
    'crm.lead.mobimedical.archive_unlinked'
  ) then
    raise exception 'crm_lead_archive_catalog_not_approved' using errcode = '55000';
  end if;

  select
    count(*)::integer,
    encode(extensions.digest(
      coalesce(pg_catalog.string_agg(candidate.lead_id::text, ',' order by candidate.lead_id), ''),
      'sha256'
    ), 'hex')
  into v_count, v_fingerprint
  from private.eva_crm_mobimedical_lead_archive_candidates() candidate;

  return jsonb_build_object(
    'company', 'MobiMedical',
    'eligibleLeadCount', v_count,
    'fingerprintSha256', v_fingerprint,
    'mode', 'DRY_RUN',
    'reversible', true,
    'externalEffects', false
  );
end;
$$;
revoke all on function private.eva_crm_mobimedical_lead_archive_preview_for_actor(uuid)
  from public, anon, authenticated, service_role;

create or replace function public.eva_crm_mobimedical_lead_archive_preview(
  p_actor_user_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or auth.uid() is distinct from p_actor_user_id then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  return private.eva_crm_mobimedical_lead_archive_preview_for_actor(p_actor_user_id);
end;
$$;
revoke all on function public.eva_crm_mobimedical_lead_archive_preview(uuid)
  from public, anon, service_role;
grant execute on function public.eva_crm_mobimedical_lead_archive_preview(uuid)
  to authenticated;

create or replace function private.eva_crm_mobimedical_lead_archive_for_actor(
  p_actor_user_id uuid,
  p_expected_lead_count integer,
  p_expected_fingerprint_sha256 text,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa_id constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid;
  v_command public.eva_commands;
  v_existing public.eva_commands;
  v_ids uuid[];
  v_count integer;
  v_fingerprint text;
  v_payload jsonb;
  v_result jsonb;
  v_changed integer;
begin
  if auth.uid() is null or auth.uid() is distinct from p_actor_user_id then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  if not private.eva_crm_mobimedical_archive_actor_allowed(p_actor_user_id) then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  if p_expected_lead_count is null
     or p_expected_lead_count not between 1 and 10000
     or coalesce(p_expected_fingerprint_sha256, '') !~ '^[0-9a-f]{64}$'
     or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
     or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'crm_lead_archive_invalid_request' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('crm.mobimedical.unlinked.lead.archive', 0)
  );
  select * into v_existing
  from public.eva_commands
  where empresa_id = v_empresa_id
    and command_type = 'crm.lead.mobimedical.archive_unlinked'
    and idempotency_key = btrim(p_idempotency_key)
  for update;

  v_payload := jsonb_build_object(
    'actorUserId', p_actor_user_id,
    'companyId', v_empresa_id,
    'expectedLeadCount', p_expected_lead_count,
    'expectedFingerprintSha256', p_expected_fingerprint_sha256,
    'reason', btrim(p_reason),
    'humanApprovalMode', 'C_LEVEL_OWNER_INVOCATION',
    'externalEffects', false
  );
  if found then
    if v_existing.payload is distinct from v_payload or v_existing.status <> 'EXECUTED' then
      raise exception 'crm_lead_archive_idempotency_conflict' using errcode = '22023';
    end if;
    return coalesce(v_existing.result, '{}'::jsonb) || jsonb_build_object('replayed', true);
  end if;

  perform 1 from public.crm_empresas
  where id = v_empresa_id
    and name = 'MobiMedical'
    and slug = 'mobimedical-67043320000108'
    and active
  for update;
  if not found then
    raise exception 'crm_lead_archive_company_not_verified' using errcode = '42501';
  end if;

  -- Lock only this company's unarchived rows before checking child references.
  -- The company row lock above also blocks new lead inserts via their FK.
  perform 1
  from public.crm_leads lead_row
  where lead_row.empresa_id = v_empresa_id
    and lead_row.lifecycle_status <> 'archived'
  order by lead_row.id
  for update of lead_row;

  -- A replay with the original key returned above. Prevent a second cleanup
  -- batch with a new key after any successful execution, even if restored.
  perform 1
  from public.eva_commands command_row
  where command_row.empresa_id = v_empresa_id
    and command_row.command_type = 'crm.lead.mobimedical.archive_unlinked'
    and command_row.status = 'EXECUTED'
  limit 1;
  if found then
    raise exception 'crm_lead_archive_already_executed' using errcode = '55000';
  end if;

  select
    pg_catalog.array_agg(candidate.lead_id order by candidate.lead_id),
    count(*)::integer,
    encode(extensions.digest(
      coalesce(pg_catalog.string_agg(candidate.lead_id::text, ',' order by candidate.lead_id), ''),
      'sha256'
    ), 'hex')
  into v_ids, v_count, v_fingerprint
  from private.eva_crm_mobimedical_lead_archive_candidates() candidate;

  if v_count <> p_expected_lead_count
     or v_fingerprint is distinct from p_expected_fingerprint_sha256 then
    raise exception 'crm_lead_archive_snapshot_changed' using errcode = '55000';
  end if;

  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, actor_user_id, approved_by, approved_at
  ) values (
    v_empresa_id, 'crm.lead.mobimedical.archive_unlinked', 'crm_lead_archive_batch',
    v_empresa_id, btrim(p_idempotency_key), v_payload, 'EXECUTING', '*', 'HIGH',
    false, false, 'CRM_LEAD_ARCHIVE_RESET', p_actor_user_id, p_actor_user_id, now()
  ) returning * into v_command;

  insert into private.eva_crm_lead_archive_items(
    batch_id, lead_id, previous_lifecycle_status, previous_updated_at, archived_updated_at
  )
  select v_command.id, lead_row.id, lead_row.lifecycle_status, lead_row.updated_at, v_command.created_at
  from public.crm_leads lead_row
  where lead_row.id = any(v_ids)
    and lead_row.empresa_id = v_empresa_id;

  update public.crm_leads lead_row
  set lifecycle_status = 'archived', updated_at = now()
  where lead_row.id = any(v_ids)
    and lead_row.empresa_id = v_empresa_id
    and lead_row.lifecycle_status <> 'archived';
  get diagnostics v_changed = row_count;
  if v_changed <> v_count then
    raise exception 'crm_lead_archive_row_count_changed' using errcode = '55000';
  end if;

  update private.eva_crm_lead_archive_items item_row
  set archived_updated_at = lead_row.updated_at
  from public.crm_leads lead_row
  where item_row.batch_id = v_command.id
    and lead_row.id = item_row.lead_id;

  insert into public.crm_lead_audit_events(
    empresa_id, lead_id, actor_user_id, source, action, metadata
  )
  select
    v_empresa_id,
    item_row.lead_id,
    p_actor_user_id,
    'eva_command_bus',
    'lead_archived_for_mobimedical_reset',
    jsonb_build_object(
      'commandId', v_command.id,
      'previousLifecycleStatus', item_row.previous_lifecycle_status,
      'reason', btrim(p_reason),
      'externalEffects', false
    )
  from private.eva_crm_lead_archive_items item_row
  where item_row.batch_id = v_command.id;

  v_result := jsonb_build_object(
    'commandId', v_command.id,
    'company', 'MobiMedical',
    'archivedLeadCount', v_count,
    'fingerprintSha256', v_fingerprint,
    'reversible', true,
    'clinicalRecordsChanged', false,
    'financialRecordsChanged', false,
    'identityAndAuthChanged', false,
    'contactPreferencesAndSuppressionsChanged', false,
    'auditAndHistoryDeleted', false,
    'externalEffects', false,
    'replayed', false
  );
  update public.eva_commands
  set status = 'EXECUTED', result = v_result, updated_at = now()
  where id = v_command.id;

  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code,
    payload, correlation_id, causation_id, actor_user_id
  ) values (
    v_empresa_id, 'crm_lead_archive_batch', v_command.id,
    'crm.leads.mobimedical.archived', 'CRM_LEAD_ARCHIVE_RESET', v_result,
    v_command.id, v_command.id, p_actor_user_id
  );
  return v_result;
end;
$$;
revoke all on function private.eva_crm_mobimedical_lead_archive_for_actor(uuid, integer, text, text, text)
  from public, anon, authenticated, service_role;

create or replace function public.eva_crm_mobimedical_lead_archive_for_actor(
  p_actor_user_id uuid,
  p_expected_lead_count integer,
  p_expected_fingerprint_sha256 text,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or auth.uid() is distinct from p_actor_user_id then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  return private.eva_crm_mobimedical_lead_archive_for_actor(
    p_actor_user_id,
    p_expected_lead_count,
    p_expected_fingerprint_sha256,
    p_idempotency_key,
    p_reason
  );
end;
$$;
revoke all on function public.eva_crm_mobimedical_lead_archive_for_actor(uuid, integer, text, text, text)
  from public, anon, service_role;
grant execute on function public.eva_crm_mobimedical_lead_archive_for_actor(uuid, integer, text, text, text)
  to authenticated;

create or replace function private.eva_crm_mobimedical_lead_archive_restore_for_actor(
  p_actor_user_id uuid,
  p_batch_id uuid,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa_id constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid;
  v_batch public.eva_commands;
  v_command public.eva_commands;
  v_existing public.eva_commands;
  v_payload jsonb;
  v_result jsonb;
  v_restored integer;
begin
  if auth.uid() is null or auth.uid() is distinct from p_actor_user_id then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  if not private.eva_crm_mobimedical_archive_actor_allowed(p_actor_user_id) then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  if not private.eva_crm_mobimedical_archive_catalog_approved(
    'crm.lead.mobimedical.restore_archive'
  ) then
    raise exception 'crm_lead_archive_catalog_not_approved' using errcode = '55000';
  end if;
  if p_batch_id is null
     or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
     or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'crm_lead_archive_restore_invalid_request' using errcode = '22023';
  end if;

  select * into v_batch
  from public.eva_commands
  where id = p_batch_id
    and empresa_id = v_empresa_id
    and command_type = 'crm.lead.mobimedical.archive_unlinked'
    and status = 'EXECUTED';
  if not found then
    raise exception 'crm_lead_archive_batch_not_found' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('crm.mobimedical.unlinked.lead.archive', 0)
  );
  v_payload := jsonb_build_object(
    'actorUserId', p_actor_user_id,
    'batchId', p_batch_id,
    'reason', btrim(p_reason),
    'humanApprovalMode', 'C_LEVEL_OWNER_INVOCATION',
    'externalEffects', false
  );
  select * into v_existing
  from public.eva_commands
  where empresa_id = v_empresa_id
    and command_type = 'crm.lead.mobimedical.restore_archive'
    and idempotency_key = btrim(p_idempotency_key)
  for update;
  if found then
    if v_existing.payload is distinct from v_payload or v_existing.status <> 'EXECUTED' then
      raise exception 'crm_lead_archive_restore_idempotency_conflict' using errcode = '22023';
    end if;
    return coalesce(v_existing.result, '{}'::jsonb) || jsonb_build_object('replayed', true);
  end if;

  perform 1
  from public.crm_leads lead_row
  join private.eva_crm_lead_archive_items item_row on item_row.lead_id = lead_row.id
  where item_row.batch_id = p_batch_id
  order by lead_row.id
  for update of lead_row;

  if not exists (
    select 1 from private.eva_crm_lead_archive_items where batch_id = p_batch_id
  ) or exists (
    select 1
    from private.eva_crm_lead_archive_items item_row
    join public.crm_leads lead_row on lead_row.id = item_row.lead_id
    where item_row.batch_id = p_batch_id
      and (
        lead_row.empresa_id <> v_empresa_id
        or lead_row.lifecycle_status <> 'archived'
        or lead_row.updated_at is distinct from item_row.archived_updated_at
        or private.eva_crm_mobimedical_lead_has_protected_reference(v_empresa_id, lead_row.id)
      )
  ) then
    raise exception 'crm_lead_archive_restore_state_changed' using errcode = '55000';
  end if;

  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, actor_user_id, approved_by, approved_at
  ) values (
    v_empresa_id, 'crm.lead.mobimedical.restore_archive', 'crm_lead_archive_batch',
    p_batch_id, btrim(p_idempotency_key), v_payload, 'EXECUTING', '*', 'HIGH',
    false, false, 'CRM_LEAD_ARCHIVE_RESTORE', p_actor_user_id, p_actor_user_id, now()
  ) returning * into v_command;

  update public.crm_leads lead_row
  set lifecycle_status = item_row.previous_lifecycle_status,
      updated_at = now()
  from private.eva_crm_lead_archive_items item_row
  where item_row.batch_id = p_batch_id
    and item_row.lead_id = lead_row.id
    and lead_row.empresa_id = v_empresa_id
    and lead_row.lifecycle_status = 'archived'
    and lead_row.updated_at = item_row.archived_updated_at;
  get diagnostics v_restored = row_count;

  if v_restored <> (select count(*)::integer from private.eva_crm_lead_archive_items where batch_id = p_batch_id) then
    raise exception 'crm_lead_archive_restore_row_count_changed' using errcode = '55000';
  end if;

  insert into public.crm_lead_audit_events(
    empresa_id, lead_id, actor_user_id, source, action, metadata
  )
  select
    v_empresa_id,
    item_row.lead_id,
    p_actor_user_id,
    'eva_command_bus',
    'lead_restored_from_mobimedical_archive',
    jsonb_build_object(
      'commandId', v_command.id,
      'archiveBatchId', p_batch_id,
      'reason', btrim(p_reason),
      'externalEffects', false
    )
  from private.eva_crm_lead_archive_items item_row
  where item_row.batch_id = p_batch_id;

  v_result := jsonb_build_object(
    'commandId', v_command.id,
    'archiveBatchId', p_batch_id,
    'restoredLeadCount', v_restored,
    'externalEffects', false,
    'replayed', false
  );
  update public.eva_commands
  set status = 'EXECUTED', result = v_result, updated_at = now()
  where id = v_command.id;

  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code,
    payload, correlation_id, causation_id, actor_user_id
  ) values (
    v_empresa_id, 'crm_lead_archive_batch', p_batch_id,
    'crm.leads.mobimedical.archive_restored', 'CRM_LEAD_ARCHIVE_RESTORE',
    v_result, v_command.id, p_batch_id, p_actor_user_id
  );
  return v_result;
end;
$$;
revoke all on function private.eva_crm_mobimedical_lead_archive_restore_for_actor(uuid, uuid, text, text)
  from public, anon, authenticated, service_role;

create or replace function public.eva_crm_mobimedical_lead_archive_restore_for_actor(
  p_actor_user_id uuid,
  p_batch_id uuid,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or auth.uid() is distinct from p_actor_user_id then
    raise exception 'crm_lead_archive_c_level_actor_required' using errcode = '42501';
  end if;
  return private.eva_crm_mobimedical_lead_archive_restore_for_actor(
    p_actor_user_id, p_batch_id, p_idempotency_key, p_reason
  );
end;
$$;
revoke all on function public.eva_crm_mobimedical_lead_archive_restore_for_actor(uuid, uuid, text, text)
  from public, anon, service_role;
grant execute on function public.eva_crm_mobimedical_lead_archive_restore_for_actor(uuid, uuid, text, text)
  to authenticated;

comment on function public.eva_crm_mobimedical_lead_archive_preview(uuid) is
  'Authenticated C-Level-only dry run. Returns only MobiMedical eligible-lead count and SHA-256 fingerprint; does not mutate data.';
comment on function public.eva_crm_mobimedical_lead_archive_for_actor(uuid, integer, text, text, text) is
  'Authenticated C-Level-only reversible MobiMedical CRM archive. Revalidates exact count/fingerprint in transaction and changes only crm_leads.lifecycle_status.';
comment on function public.eva_crm_mobimedical_lead_archive_restore_for_actor(uuid, uuid, text, text) is
  'Authenticated C-Level-only restore of one unchanged archive batch. Fails closed after any protected reference or lead-state change.';

notify pgrst, 'reload schema';
commit;
