begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the INSERT of the four default private.eva_external_effect_controls
-- rows (whatsapp/email/erp/salvy, all mode = 'disabled'). They are data rows;
-- public.eva_external_effect_allowed() already fails closed (returns false or
-- null) when a control row is absent.

-- EVA.Final authoritative, service-only external-effect controls.
-- Every production effect starts disabled.  Runtime flags are only a secondary
-- kill switch; an Edge Function must obtain this database decision immediately
-- before a provider request.
create schema if not exists private;

create table if not exists private.eva_external_effect_controls (
  effect text primary key check (effect in ('whatsapp', 'email', 'erp', 'salvy')),
  mode text not null default 'disabled' check (mode in ('disabled', 'allowlist', 'enabled')),
  global_allowed boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  updated_reason text not null default 'initial EVA.Final safe default'
);

create table if not exists private.eva_external_effect_empresa_allowlist (
  effect text not null references private.eva_external_effect_controls(effect) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  allowed_at timestamptz not null default now(),
  allowed_by uuid references auth.users(id) on delete set null,
  reason text not null,
  primary key (effect, empresa_id)
);

create table if not exists private.eva_external_effect_audit (
  id uuid primary key default gen_random_uuid(),
  occurred_at timestamptz not null default now(),
  effect text not null check (effect in ('whatsapp', 'email', 'erp', 'salvy')),
  previous_mode text,
  new_mode text not null check (new_mode in ('disabled', 'allowlist', 'enabled')),
  empresa_id uuid references public.crm_empresas(id) on delete set null,
  allowlist_enabled boolean,
  reason text not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  actor_role text not null,
  request_id text
);

alter table private.eva_external_effect_controls enable row level security;
alter table private.eva_external_effect_empresa_allowlist enable row level security;
alter table private.eva_external_effect_audit enable row level security;

revoke all on private.eva_external_effect_controls from public, anon, authenticated, service_role;
revoke all on private.eva_external_effect_empresa_allowlist from public, anon, authenticated, service_role;
revoke all on private.eva_external_effect_audit from public, anon, authenticated, service_role;

create or replace function public.eva_external_effect_allowed(
  p_effect text,
  p_empresa_id uuid default null
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_mode text;
  v_global_allowed boolean;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;

  if p_effect not in ('whatsapp', 'email', 'erp', 'salvy') then
    raise exception using errcode = '22023', message = 'invalid_external_effect';
  end if;

  select control.mode, control.global_allowed
    into v_mode, v_global_allowed
    from private.eva_external_effect_controls as control
   where control.effect = p_effect;

  -- Null empresa IDs are never implicitly global. They require an explicit,
  -- separately audited global contract in addition to enabled mode.
  if p_empresa_id is null then
    return v_mode = 'enabled' and v_global_allowed;
  end if;

  -- Even enabled mode never authorizes a deleted or inactive tenant.
  if not exists (
    select 1 from public.crm_empresas as empresa
     where empresa.id = p_empresa_id and empresa.active
  ) then
    return false;
  end if;

  if v_mode = 'enabled' then
    return true;
  end if;
  if v_mode <> 'allowlist' then
    return false;
  end if;

  return exists (
    select 1
      from private.eva_external_effect_empresa_allowlist as allowlist
      join public.crm_empresas as empresa
        on empresa.id = allowlist.empresa_id
       and empresa.active
     where allowlist.effect = p_effect
       and allowlist.empresa_id = p_empresa_id
  );
end;
$$;

create or replace function public.eva_external_effect_mode(p_effect text)
returns text
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_mode text;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  if p_effect not in ('whatsapp', 'email', 'erp', 'salvy') then
    raise exception using errcode = '22023', message = 'invalid_external_effect';
  end if;
  select control.mode into v_mode
    from private.eva_external_effect_controls as control
   where control.effect = p_effect;
  if v_mode is null then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;
  return v_mode;
end;
$$;

create or replace function public.eva_assert_external_effect_allowed(
  p_effect text,
  p_empresa_id uuid default null
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if not public.eva_external_effect_allowed(p_effect, p_empresa_id) then
    raise exception using
      errcode = 'P0001',
      message = 'external_effect_disabled',
      detail = 'EVA.Final external effect is disabled or not allowlisted.';
  end if;
  return true;
end;
$$;

create or replace function public.eva_configure_external_effect(
  p_effect text,
  p_mode text,
  p_empresa_id uuid default null,
  p_allowlist_enabled boolean default null,
  p_reason text default null
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_previous_mode text;
  v_reason text;
  v_actor_role text;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  if p_effect not in ('whatsapp', 'email', 'erp', 'salvy')
     or p_mode not in ('disabled', 'allowlist', 'enabled') then
    raise exception using errcode = '22023', message = 'invalid_external_effect_configuration';
  end if;
  if (p_empresa_id is null) <> (p_allowlist_enabled is null) then
    raise exception using errcode = '22023', message = 'allowlist_empresa_pair_required';
  end if;
  v_reason := left(btrim(coalesce(p_reason, '')), 500);
  if char_length(v_reason) < 3 then
    raise exception using errcode = '22023', message = 'external_effect_reason_required';
  end if;
  if p_allowlist_enabled and not exists (
    select 1 from public.crm_empresas as empresa
     where empresa.id = p_empresa_id and empresa.active
  ) then
    raise exception using errcode = '22023', message = 'external_effect_empresa_must_be_active';
  end if;

  select mode into v_previous_mode
    from private.eva_external_effect_controls
   where effect = p_effect
   for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;

  update private.eva_external_effect_controls
     set mode = p_mode,
         global_allowed = false,
         updated_at = now(),
         updated_by = auth.uid(),
         updated_reason = v_reason
   where effect = p_effect;

  if p_empresa_id is not null then
    if p_allowlist_enabled then
      insert into private.eva_external_effect_empresa_allowlist (
        effect, empresa_id, allowed_by, reason
      ) values (p_effect, p_empresa_id, auth.uid(), v_reason)
      on conflict (effect, empresa_id) do update
        set allowed_at = now(), allowed_by = excluded.allowed_by, reason = excluded.reason;
    else
      delete from private.eva_external_effect_empresa_allowlist
       where effect = p_effect and empresa_id = p_empresa_id;
    end if;
  end if;

  v_actor_role := coalesce(auth.role(), 'unknown');
  insert into private.eva_external_effect_audit (
    effect, previous_mode, new_mode, empresa_id, allowlist_enabled,
    reason, actor_user_id, actor_role, request_id
  ) values (
    p_effect, v_previous_mode, p_mode, p_empresa_id, p_allowlist_enabled,
    v_reason, auth.uid(), v_actor_role,
    coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb)
      ->> 'x-request-id'
  );

  return true;
end;
$$;

revoke all on function public.eva_external_effect_allowed(text, uuid) from public, anon, authenticated;
revoke all on function public.eva_external_effect_mode(text) from public, anon, authenticated;
revoke all on function public.eva_assert_external_effect_allowed(text, uuid) from public, anon, authenticated;
revoke all on function public.eva_configure_external_effect(text, text, uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.eva_external_effect_allowed(text, uuid) to service_role;
grant execute on function public.eva_external_effect_mode(text) to service_role;
grant execute on function public.eva_assert_external_effect_allowed(text, uuid) to service_role;
grant execute on function public.eva_configure_external_effect(text, text, uuid, boolean, text) to service_role;

-- Internal predicate used inside claim transactions. It is deliberately not
-- exposed through PostgREST, so a claim cannot race a separate preflight RPC.
create or replace function private.eva_external_effect_allowed_internal(
  p_effect text,
  p_empresa_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_mode text;
  v_global_allowed boolean;
begin
  if p_effect not in ('whatsapp', 'email', 'erp', 'salvy') then
    raise exception using errcode = '22023', message = 'invalid_external_effect';
  end if;

  select control.mode, control.global_allowed
    into v_mode, v_global_allowed
    from private.eva_external_effect_controls as control
   where control.effect = p_effect;
  if not found then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;

  if p_empresa_id is null then
    return v_mode = 'enabled' and v_global_allowed;
  end if;
  if not exists (
    select 1 from public.crm_empresas as empresa
     where empresa.id = p_empresa_id and empresa.active
  ) then
    return false;
  end if;
  if v_mode = 'enabled' then
    return true;
  end if;
  return v_mode = 'allowlist' and exists (
    select 1
      from private.eva_external_effect_empresa_allowlist as allowlist
     where allowlist.effect = p_effect
       and allowlist.empresa_id = p_empresa_id
  );
end;
$$;
revoke all on function private.eva_external_effect_allowed_internal(text, uuid)
  from public, anon, authenticated, service_role;

-- Reuse the exact same predicate for public service-role checks.
create or replace function public.eva_external_effect_allowed(
  p_effect text,
  p_empresa_id uuid default null
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  return private.eva_external_effect_allowed_internal(p_effect, p_empresa_id);
end;
$$;

create or replace function public.eva_external_effect_state(p_effect text)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_state jsonb;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  if p_effect not in ('whatsapp', 'email', 'erp', 'salvy') then
    raise exception using errcode = '22023', message = 'invalid_external_effect';
  end if;
  select jsonb_build_object(
    'effect', control.effect,
    'mode', control.mode,
    'global_allowed', control.global_allowed,
    'allowlist_count', count(allowlist.empresa_id),
    'empresa_ids', coalesce(
      jsonb_agg(allowlist.empresa_id order by allowlist.empresa_id)
        filter (where allowlist.empresa_id is not null),
      '[]'::jsonb
    )
  )
    into v_state
    from private.eva_external_effect_controls as control
    left join private.eva_external_effect_empresa_allowlist as allowlist
      on allowlist.effect = control.effect
   where control.effect = p_effect
   group by control.effect, control.mode, control.global_allowed;
  if v_state is null then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;
  return v_state;
end;
$$;

-- Pilot activation is one atomic operation: lock the effect, clear every stale
-- tenant, add exactly the approved active tenant, and keep global use disabled.
create or replace function public.eva_configure_external_effect_pilot(
  p_effect text,
  p_empresa_id uuid,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_previous_mode text;
  v_reason text;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  if p_effect not in ('whatsapp', 'email', 'erp', 'salvy') or p_empresa_id is null then
    raise exception using errcode = '22023', message = 'invalid_external_effect_pilot';
  end if;
  v_reason := left(btrim(coalesce(p_reason, '')), 500);
  if char_length(v_reason) < 3 then
    raise exception using errcode = '22023', message = 'external_effect_reason_required';
  end if;
  if not exists (
    select 1 from public.crm_empresas as empresa
     where empresa.id = p_empresa_id and empresa.active
  ) then
    raise exception using errcode = '22023', message = 'external_effect_empresa_must_be_active';
  end if;

  select mode into v_previous_mode
    from private.eva_external_effect_controls
   where effect = p_effect
   for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;

  delete from private.eva_external_effect_empresa_allowlist where effect = p_effect;
  insert into private.eva_external_effect_empresa_allowlist(
    effect, empresa_id, allowed_by, reason
  ) values (p_effect, p_empresa_id, auth.uid(), v_reason);
  update private.eva_external_effect_controls
     set mode = 'allowlist', global_allowed = false, updated_at = now(),
         updated_by = auth.uid(), updated_reason = v_reason
   where effect = p_effect;
  insert into private.eva_external_effect_audit(
    effect, previous_mode, new_mode, empresa_id, allowlist_enabled,
    reason, actor_user_id, actor_role, request_id
  ) values (
    p_effect, v_previous_mode, 'allowlist', p_empresa_id, true,
    v_reason, auth.uid(), coalesce(auth.role(), 'unknown'),
    coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb)
      ->> 'x-request-id'
  );
  return public.eva_external_effect_state(p_effect);
end;
$$;

create or replace function public.eva_snapshot_disable_external_effects(p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_reason text;
  v_snapshot jsonb;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  v_reason := left(btrim(coalesce(p_reason, '')), 500);
  if char_length(v_reason) < 3 then
    raise exception using errcode = '22023', message = 'external_effect_reason_required';
  end if;
  perform 1 from private.eva_external_effect_controls order by effect for update;
  select jsonb_build_object(
    'schema_version', 1,
    'controls', (
      select jsonb_agg(jsonb_build_object(
        'effect', effect, 'mode', mode, 'global_allowed', global_allowed
      ) order by effect)
      from private.eva_external_effect_controls
    ),
    'allowlist', coalesce((
      select jsonb_agg(jsonb_build_object(
        'effect', effect, 'empresa_id', empresa_id, 'reason', reason
      ) order by effect, empresa_id)
      from private.eva_external_effect_empresa_allowlist
    ), '[]'::jsonb)
  ) into v_snapshot;

  insert into private.eva_external_effect_audit(
    effect, previous_mode, new_mode, allowlist_enabled, reason,
    actor_user_id, actor_role, request_id
  )
  select effect, mode, 'disabled', false, v_reason, auth.uid(),
         coalesce(auth.role(), 'unknown'),
         coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb)
           ->> 'x-request-id'
    from private.eva_external_effect_controls;
  update private.eva_external_effect_controls
     set mode = 'disabled', global_allowed = false, updated_at = now(),
         updated_by = auth.uid(), updated_reason = v_reason;
  delete from private.eva_external_effect_empresa_allowlist;
  return v_snapshot;
end;
$$;

create or replace function public.eva_restore_external_effects(
  p_snapshot jsonb,
  p_reason text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_reason text;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  v_reason := left(btrim(coalesce(p_reason, '')), 500);
  if char_length(v_reason) < 3 then
    raise exception using errcode = '22023', message = 'external_effect_reason_required';
  end if;
  if jsonb_typeof(p_snapshot) <> 'object'
     or p_snapshot ->> 'schema_version' <> '1'
     or jsonb_typeof(p_snapshot -> 'controls') <> 'array'
     or jsonb_typeof(p_snapshot -> 'allowlist') <> 'array'
     or jsonb_array_length(p_snapshot -> 'controls') <> 4 then
    raise exception using errcode = '22023', message = 'invalid_external_effect_snapshot';
  end if;
  if exists (
    select 1 from jsonb_to_recordset(p_snapshot -> 'controls')
      as item(effect text, mode text, global_allowed boolean)
    where item.effect not in ('whatsapp', 'email', 'erp', 'salvy')
       or item.mode not in ('disabled', 'allowlist', 'enabled')
       or item.global_allowed is null
       or (item.global_allowed and item.mode <> 'enabled')
  ) or (
    select count(distinct item.effect)
      from jsonb_to_recordset(p_snapshot -> 'controls')
        as item(effect text, mode text, global_allowed boolean)
  ) <> 4 then
    raise exception using errcode = '22023', message = 'invalid_external_effect_snapshot_controls';
  end if;
  if exists (
    select 1
      from jsonb_to_recordset(p_snapshot -> 'allowlist')
        as item(effect text, empresa_id uuid, reason text)
      left join public.crm_empresas as empresa on empresa.id = item.empresa_id
     where item.effect not in ('whatsapp', 'email', 'erp', 'salvy')
        or item.empresa_id is null or empresa.id is null or not empresa.active
        or char_length(btrim(coalesce(item.reason, ''))) < 3
  ) or exists (
    select 1
      from jsonb_to_recordset(p_snapshot -> 'allowlist')
        as item(effect text, empresa_id uuid, reason text)
     group by item.effect, item.empresa_id having count(*) > 1
  ) then
    raise exception using errcode = '22023', message = 'invalid_external_effect_snapshot_allowlist';
  end if;

  perform 1 from private.eva_external_effect_controls order by effect for update;
  insert into private.eva_external_effect_audit(
    effect, previous_mode, new_mode, allowlist_enabled, reason,
    actor_user_id, actor_role, request_id
  )
  select control.effect, control.mode, item.mode, item.mode = 'allowlist',
         v_reason, auth.uid(), coalesce(auth.role(), 'unknown'),
         coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb)
           ->> 'x-request-id'
    from private.eva_external_effect_controls as control
    join jsonb_to_recordset(p_snapshot -> 'controls')
      as item(effect text, mode text, global_allowed boolean)
      on item.effect = control.effect;
  delete from private.eva_external_effect_empresa_allowlist;
  update private.eva_external_effect_controls as control
     set mode = item.mode, global_allowed = item.global_allowed,
         updated_at = now(), updated_by = auth.uid(), updated_reason = v_reason
    from jsonb_to_recordset(p_snapshot -> 'controls')
      as item(effect text, mode text, global_allowed boolean)
   where item.effect = control.effect;
  insert into private.eva_external_effect_empresa_allowlist(
    effect, empresa_id, allowed_by, reason
  )
  select item.effect, item.empresa_id, auth.uid(), item.reason
    from jsonb_to_recordset(p_snapshot -> 'allowlist')
      as item(effect text, empresa_id uuid, reason text);
  return true;
end;
$$;

create or replace function public.eva_disable_external_effect(
  p_effect text,
  p_reason text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_previous_mode text;
  v_reason text;
begin
  if auth.role() <> 'service_role' then
    raise exception using errcode = '42501', message = 'service_role_required';
  end if;
  if p_effect not in ('whatsapp', 'email', 'erp', 'salvy') then
    raise exception using errcode = '22023', message = 'invalid_external_effect';
  end if;
  v_reason := left(btrim(coalesce(p_reason, '')), 500);
  if char_length(v_reason) < 3 then
    raise exception using errcode = '22023', message = 'external_effect_reason_required';
  end if;
  select mode into v_previous_mode from private.eva_external_effect_controls
   where effect = p_effect for update;
  if not found then
    raise exception using errcode = 'P0002', message = 'external_effect_control_missing';
  end if;
  update private.eva_external_effect_controls
     set mode = 'disabled', global_allowed = false, updated_at = now(),
         updated_by = auth.uid(), updated_reason = v_reason
   where effect = p_effect;
  delete from private.eva_external_effect_empresa_allowlist where effect = p_effect;
  insert into private.eva_external_effect_audit(
    effect, previous_mode, new_mode, allowlist_enabled, reason,
    actor_user_id, actor_role, request_id
  ) values (
    p_effect, v_previous_mode, 'disabled', false, v_reason,
    auth.uid(), coalesce(auth.role(), 'unknown'),
    coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb)
      ->> 'x-request-id'
  );
  return true;
end;
$$;

revoke all on function public.eva_external_effect_state(text) from public, anon, authenticated;
revoke all on function public.eva_configure_external_effect_pilot(text, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_snapshot_disable_external_effects(text) from public, anon, authenticated;
revoke all on function public.eva_restore_external_effects(jsonb, text) from public, anon, authenticated;
revoke all on function public.eva_disable_external_effect(text, text) from public, anon, authenticated;
grant execute on function public.eva_external_effect_state(text) to service_role;
grant execute on function public.eva_configure_external_effect_pilot(text, uuid, text) to service_role;
grant execute on function public.eva_snapshot_disable_external_effects(text) to service_role;
grant execute on function public.eva_restore_external_effects(jsonb, text) to service_role;
grant execute on function public.eva_disable_external_effect(text, text) to service_role;

-- Claims are effect-gated in the same transaction and before every status,
-- attempt counter, claim token, or stale-lease recovery mutation.
create or replace function public.claim_email_delivery_outbox(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.email_delivery_outbox
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_limit is null or p_limit < 1 or p_limit > 50 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode = '22023';
  end if;
  return query
  with candidates as (
    select outbox.id
      from public.email_delivery_outbox as outbox
      left join public.email_campaigns as campaign on campaign.id = outbox.campaign_id
     where private.eva_external_effect_allowed_internal('email', campaign.empresa_id)
       and (outbox.category = 'test' or outbox.campaign_id is null or campaign.status = 'running')
       and (
         (outbox.status = 'pending' and outbox.next_attempt_at <= now())
         or (outbox.status = 'sending' and outbox.claimed_at < now() - interval '10 minutes')
       )
     order by outbox.next_attempt_at, outbox.created_at
     for update of outbox skip locked
     limit p_limit
  )
  update public.email_delivery_outbox as outbox
     set status = 'sending', claimed_at = now(), claim_token = p_worker_id,
         attempt_count = outbox.attempt_count + 1, last_attempt_at = now(), last_error = null
    from candidates
   where outbox.id = candidates.id
  returning outbox.*;
end;
$$;

create or replace function public.claim_blast_contacts(
  p_campaign_id uuid,
  p_limit integer,
  p_worker_id uuid
)
returns setof public.blast_contacts
language plpgsql
security definer
set search_path = public, private
as $$
declare
  campaign_row public.blast_campaigns;
begin
  if p_limit is null or p_limit < 1 or p_limit > 50 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode = '22023';
  end if;
  select * into campaign_row from public.blast_campaigns where id = p_campaign_id;
  if campaign_row.id is null
     or not private.eva_external_effect_allowed_internal('whatsapp', campaign_row.empresa_id) then
    return;
  end if;
  if not public.blast_send_window_open(
    campaign_row.send_timezone, campaign_row.send_window_start,
    campaign_row.send_window_end, campaign_row.send_weekdays, now()
  ) then return; end if;
  return query
  with candidates as (
    select contact.id
      from public.blast_contacts as contact
      join public.blast_campaigns as campaign on campaign.id = contact.campaign_id
     where campaign.id = p_campaign_id and campaign.status = 'running'
       and (
         (contact.status = 'pending' and coalesce(contact.next_attempt_at, now()) <= now())
         or (contact.status = 'processing' and contact.claimed_at < now() - interval '10 minutes')
       )
     order by coalesce(contact.next_attempt_at, contact.claimed_at, campaign.created_at), contact.id
     for update of contact skip locked limit p_limit
  )
  update public.blast_contacts as contact
     set status = 'processing', claimed_at = now(), claim_token = p_worker_id,
         attempt_count = contact.attempt_count + 1, last_attempt_at = now(), error_message = null
    from candidates where contact.id = candidates.id
  returning contact.*;
end;
$$;

create or replace function public.claim_erp_integration_outbox(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.erp_integration_outbox
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.role() <> 'service_role' then raise exception 'forbidden'; end if;
  if p_limit is null or p_limit < 1 or p_limit > 100 or p_worker_id is null then
    raise exception 'invalid_claim_request';
  end if;

  with expired as (
    update public.erp_integration_outbox as outbox
       set status = 'dead_letter', dead_lettered_at = now(), claimed_at = null,
           claim_token = null, next_attempt_at = null,
           last_error = coalesce(outbox.last_error, 'worker_lease_expired_after_max_attempts'),
           updated_at = now()
     where private.eva_external_effect_allowed_internal('erp', outbox.empresa_id)
       and outbox.status = 'processing' and outbox.attempts >= 10
       and (outbox.claimed_at is null or outbox.claimed_at < now() - interval '10 minutes')
     returning outbox.id, outbox.empresa_id, outbox.lead_id, outbox.idempotency_key
  ), integration_reconciled as (
    update public.crm_erp_integrations as integration
       set status = 'sync_error', last_error = 'worker_lease_expired_after_max_attempts', updated_at = now()
      from expired
     where integration.lead_id = expired.lead_id and integration.empresa_id = expired.empresa_id
  )
  update public.crm_leads as lead
     set erp_sync_status = 'sync_error', erp_last_error = 'worker_lease_expired_after_max_attempts',
         erp_delivery_metadata = coalesce(lead.erp_delivery_metadata, '{}'::jsonb)
           || jsonb_build_object('outbox_id', expired.id, 'idempotency_key', expired.idempotency_key,
                                 'recovered_at', clock_timestamp(),
                                 'recovery', 'worker_lease_expired_after_max_attempts')
    from expired
   where lead.id = expired.lead_id and lead.empresa_id = expired.empresa_id;

  return query
  with eligible as (
    select outbox.id
      from public.erp_integration_outbox as outbox
      join public.erp_company_adapters as adapter
        on adapter.empresa_id = outbox.empresa_id and adapter.enabled
       and adapter.status in ('ready', 'degraded')
     where private.eva_external_effect_allowed_internal('erp', outbox.empresa_id)
       and outbox.attempts < 10
       and ((outbox.status in ('pending', 'failed') and outbox.next_attempt_at <= now())
         or (outbox.status = 'processing'
           and (outbox.claimed_at is null or outbox.claimed_at < now() - interval '10 minutes')))
     order by outbox.created_at for update of outbox skip locked limit p_limit
  ), claimed as (
    update public.erp_integration_outbox as outbox
       set status = 'processing', attempts = outbox.attempts + 1, claimed_at = now(),
           claim_token = p_worker_id, updated_at = now(),
           last_error = case when outbox.status = 'processing'
             then coalesce(outbox.last_error, 'worker_claim_recovered') else outbox.last_error end
      from eligible where outbox.id = eligible.id returning outbox.*
  ) select * from claimed;
end;
$$;

revoke all on function public.claim_email_delivery_outbox(integer, uuid) from public, anon, authenticated;
revoke all on function public.claim_blast_contacts(uuid, integer, uuid) from public, anon, authenticated;
revoke all on function public.claim_erp_integration_outbox(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_email_delivery_outbox(integer, uuid) to service_role;
grant execute on function public.claim_blast_contacts(uuid, integer, uuid) to service_role;
grant execute on function public.claim_erp_integration_outbox(integer, uuid) to service_role;

comment on table private.eva_external_effect_controls is
  'Authoritative EVA.Final external-provider kill switch. Defaults disabled.';
comment on table private.eva_external_effect_empresa_allowlist is
  'Explicit per-empresa pilot permission, effective only when its effect mode is allowlist.';
comment on table private.eva_external_effect_audit is
  'Append-only audit of service-role EVA.Final external-effect configuration changes.';

commit;
