begin;

create table if not exists private.sg_company_lookup_links (
  id uuid primary key default gen_random_uuid(),
  tenant_slug text not null check (tenant_slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  organization_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  capability text not null default 'company.cnpj.lookup'
    check (capability = 'company.cnpj.lookup'),
  enabled boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_slug, organization_id)
);

create table if not exists private.sg_company_lookup_link_events (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references private.sg_company_lookup_links(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  action text not null check (action in ('CREATED', 'UPDATED', 'ENABLED', 'DISABLED')),
  reason text not null check (char_length(btrim(reason)) between 8 and 500),
  previous_empresa_id uuid,
  next_empresa_id uuid not null,
  capability text not null check (capability = 'company.cnpj.lookup'),
  enabled boolean not null,
  created_at timestamptz not null default now()
);

create table if not exists private.sg_company_lookup_nonces (
  nonce uuid primary key,
  received_at timestamptz not null default now(),
  signed_at timestamptz not null,
  expires_at timestamptz not null default (now() + interval '24 hours')
);

create index if not exists sg_company_lookup_nonces_expiry_idx
  on private.sg_company_lookup_nonces (expires_at);

create table if not exists private.sg_company_lookup_audit (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique,
  tenant_slug text not null,
  organization_id uuid not null,
  actor_id text not null,
  link_id uuid references private.sg_company_lookup_links(id) on delete set null,
  empresa_id uuid references public.crm_empresas(id) on delete set null,
  capability text not null default 'company.cnpj.lookup'
    check (capability = 'company.cnpj.lookup'),
  cnpj_fingerprint text,
  cnpj_last4 text check (cnpj_last4 is null or cnpj_last4 ~ '^[A-Z0-9]{4}$'),
  outcome text not null check (outcome in ('DENIED', 'NOT_FOUND', 'PROVIDER_ERROR', 'SUCCESS')),
  authority text not null default 'YATTA_COFRE_CNPJ'
    check (authority = 'YATTA_COFRE_CNPJ'),
  normalization_version text not null default 'trusted-public-data.v1',
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now()
);

create index if not exists sg_company_lookup_audit_link_time_idx
  on private.sg_company_lookup_audit (link_id, created_at desc);
create index if not exists sg_company_lookup_audit_org_time_idx
  on private.sg_company_lookup_audit (organization_id, created_at desc);

-- Narrow service-role-only accessors keep the private schema unexposed through
-- PostgREST while allowing the HMAC-authenticated Edge Function to operate.
create or replace function public.sg_consume_company_lookup_nonce(
  p_nonce uuid,
  p_signed_at timestamptz
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_inserted uuid;
begin
  if p_nonce is null or p_signed_at is null then
    raise exception 'sg_company_lookup_nonce_invalid' using errcode = '22023';
  end if;

  delete from private.sg_company_lookup_nonces where expires_at < now();
  insert into private.sg_company_lookup_nonces (nonce, signed_at)
  values (p_nonce, p_signed_at)
  on conflict (nonce) do nothing
  returning nonce into v_inserted;
  return v_inserted is not null;
end;
$$;

create or replace function public.sg_resolve_company_lookup_link(
  p_tenant_slug text,
  p_organization_id uuid
)
returns jsonb
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select jsonb_build_object('id', link.id, 'empresa_id', link.empresa_id)
  from private.sg_company_lookup_links as link
  join public.crm_empresas as empresa
    on empresa.id = link.empresa_id
   and empresa.active
  where link.tenant_slug = p_tenant_slug
    and link.organization_id = p_organization_id
    and link.capability = 'company.cnpj.lookup'
    and link.enabled
  limit 1
$$;

create or replace function public.sg_record_company_lookup_audit(
  p_request_id uuid,
  p_tenant_slug text,
  p_organization_id uuid,
  p_actor_id text,
  p_cnpj_fingerprint text,
  p_cnpj_last4 text,
  p_link_id uuid,
  p_empresa_id uuid,
  p_outcome text,
  p_metadata jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_id uuid;
begin
  insert into private.sg_company_lookup_audit (
    request_id, tenant_slug, organization_id, actor_id, cnpj_fingerprint,
    cnpj_last4, link_id, empresa_id, outcome, metadata
  ) values (
    p_request_id, p_tenant_slug, p_organization_id, p_actor_id,
    p_cnpj_fingerprint, p_cnpj_last4, p_link_id, p_empresa_id,
    p_outcome, coalesce(p_metadata, '{}'::jsonb)
  ) returning id into v_id;
  return v_id;
end;
$$;

revoke all on function public.sg_consume_company_lookup_nonce(uuid, timestamptz)
  from public, anon, authenticated, service_role;
revoke all on function public.sg_resolve_company_lookup_link(text, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.sg_record_company_lookup_audit(
  uuid, text, uuid, text, text, text, uuid, uuid, text, jsonb
) from public, anon, authenticated, service_role;
grant execute on function public.sg_consume_company_lookup_nonce(uuid, timestamptz)
  to service_role;
grant execute on function public.sg_resolve_company_lookup_link(text, uuid)
  to service_role;
grant execute on function public.sg_record_company_lookup_audit(
  uuid, text, uuid, text, text, text, uuid, uuid, text, jsonb
) to service_role;

alter table private.sg_company_lookup_links enable row level security;
alter table private.sg_company_lookup_link_events enable row level security;
alter table private.sg_company_lookup_nonces enable row level security;
alter table private.sg_company_lookup_audit enable row level security;

revoke all on private.sg_company_lookup_links,
  private.sg_company_lookup_link_events,
  private.sg_company_lookup_nonces,
  private.sg_company_lookup_audit
  from public, anon, authenticated;
grant usage on schema private to service_role;
grant all on private.sg_company_lookup_links,
  private.sg_company_lookup_link_events,
  private.sg_company_lookup_nonces,
  private.sg_company_lookup_audit
  to service_role;

create or replace function public.admin_set_sg_company_lookup_link(
  p_tenant_slug text,
  p_organization_id uuid,
  p_empresa_id uuid,
  p_enabled boolean,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_slug text := lower(btrim(p_tenant_slug));
  v_reason text := btrim(p_reason);
  v_link private.sg_company_lookup_links%rowtype;
  v_previous_empresa uuid;
  v_was_enabled boolean;
  v_action text;
begin
  if v_actor is null or not private.eva_is_c_level_owner(v_actor) then
    raise exception 'sg_company_lookup_admin_required' using errcode = '42501';
  end if;
  if v_slug is null or v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'
     or p_organization_id is null or p_empresa_id is null then
    raise exception 'sg_company_lookup_mapping_invalid' using errcode = '22023';
  end if;
  if p_enabled is null or v_reason is null or char_length(v_reason) not between 8 and 500 then
    raise exception 'sg_company_lookup_mapping_reason_required' using errcode = '22023';
  end if;
  select *
    into v_link
  from private.sg_company_lookup_links
  where tenant_slug = v_slug and organization_id = p_organization_id
  for update;

  if not found then
    if not exists (select 1 from public.crm_empresas where id = p_empresa_id and active) then
      raise exception 'sg_company_lookup_eva_empresa_inactive' using errcode = '23503';
    end if;
    insert into private.sg_company_lookup_links (
      tenant_slug, organization_id, empresa_id, capability, enabled, created_by, updated_by
    ) values (
      v_slug, p_organization_id, p_empresa_id, 'company.cnpj.lookup', p_enabled, v_actor, v_actor
    ) returning * into v_link;
    v_action := 'CREATED';
  else
    if (p_enabled or p_empresa_id is distinct from v_link.empresa_id)
       and not exists (select 1 from public.crm_empresas where id = p_empresa_id and active) then
      raise exception 'sg_company_lookup_eva_empresa_inactive' using errcode = '23503';
    end if;
    v_previous_empresa := v_link.empresa_id;
    v_was_enabled := v_link.enabled;
    update private.sg_company_lookup_links
    set empresa_id = p_empresa_id,
        capability = 'company.cnpj.lookup',
        enabled = p_enabled,
        updated_by = v_actor,
        updated_at = now()
    where id = v_link.id
    returning * into v_link;
    v_action := case
      when v_was_enabled is distinct from p_enabled and p_enabled then 'ENABLED'
      when v_was_enabled is distinct from p_enabled and not p_enabled then 'DISABLED'
      else 'UPDATED'
    end;
  end if;

  insert into private.sg_company_lookup_link_events (
    link_id, actor_user_id, action, reason, previous_empresa_id, next_empresa_id,
    capability, enabled
  ) values (
    v_link.id, v_actor, v_action, v_reason, v_previous_empresa, v_link.empresa_id,
    v_link.capability, v_link.enabled
  );
  return v_link.id;
end;
$$;

revoke all on function public.admin_set_sg_company_lookup_link(text, uuid, uuid, boolean, text)
  from public, anon, authenticated;
grant execute on function public.admin_set_sg_company_lookup_link(text, uuid, uuid, boolean, text)
  to authenticated;

commit;
