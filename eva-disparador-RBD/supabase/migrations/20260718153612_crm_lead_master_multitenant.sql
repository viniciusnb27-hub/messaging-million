begin;

-- CRM lead master: additive tenant foundation. Existing commercial records are
-- retained and assigned to the initial Yatta Comercial tenant.
create schema if not exists private;

create table if not exists public.crm_empresas (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 2 and 160),
  slug text not null check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (slug)
);

create table if not exists public.crm_empresa_members (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('admin', 'operator', 'seller', 'campaign_approver')),
  permissions jsonb not null default '{}'::jsonb check (jsonb_typeof(permissions) = 'object'),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, user_id)
);

create index if not exists crm_empresa_members_user_idx
  on public.crm_empresa_members (user_id, empresa_id) where active;

insert into public.crm_empresas (name, slug)
values ('Yatta Comercial', 'yatta-comercial')
on conflict (slug) do update set name = excluded.name, updated_at = now();

do $$
declare
  v_empresa uuid;
begin
  select id into v_empresa from public.crm_empresas where slug = 'yatta-comercial';

  alter table public.pipelines add column if not exists empresa_id uuid;
  alter table public.pipeline_stages add column if not exists empresa_id uuid;
  alter table public.pipeline_sellers add column if not exists empresa_id uuid;
  alter table public.pipeline_rr_state add column if not exists empresa_id uuid;
  alter table public.crm_leads add column if not exists empresa_id uuid;
  alter table public.crm_leads add column if not exists primary_email text;
  alter table public.crm_leads add column if not exists lifecycle_status text not null default 'active'
    check (lifecycle_status in ('active', 'qualified', 'converted', 'lost', 'archived'));
  alter table public.crm_leads alter column contact_number drop not null;
  alter table public.conversations add column if not exists empresa_id uuid;
  alter table public.crm_erp_integrations add column if not exists empresa_id uuid;
  alter table public.erp_integration_outbox add column if not exists empresa_id uuid;
  alter table public.erp_webhook_events add column if not exists empresa_id uuid;

  update public.pipelines set empresa_id = v_empresa where empresa_id is null;
  update public.pipeline_stages s set empresa_id = p.empresa_id
    from public.pipelines p where s.pipeline_id = p.id and s.empresa_id is null;
  update public.pipeline_sellers s set empresa_id = p.empresa_id
    from public.pipelines p where s.pipeline_id = p.id and s.empresa_id is null;
  update public.pipeline_rr_state rr set empresa_id = p.empresa_id
    from public.pipelines p where rr.pipeline_id = p.id and rr.empresa_id is null;
  update public.crm_leads l set empresa_id = p.empresa_id
    from public.pipelines p where l.pipeline_id = p.id and l.empresa_id is null;
  update public.conversations c set empresa_id = coalesce(l.empresa_id, v_empresa)
    from public.crm_leads l where l.conversation_id = c.id and c.empresa_id is null;
  update public.conversations set empresa_id = v_empresa where empresa_id is null;
  update public.crm_erp_integrations i set empresa_id = l.empresa_id
    from public.crm_leads l where i.lead_id = l.id and i.empresa_id is null;
  update public.erp_integration_outbox o set empresa_id = l.empresa_id
    from public.crm_leads l where o.lead_id = l.id and o.empresa_id is null;
  update public.erp_webhook_events w set empresa_id = coalesce(l.empresa_id, v_empresa)
    from public.crm_leads l where w.lead_id = l.id and w.empresa_id is null;
  update public.erp_webhook_events set empresa_id = v_empresa where empresa_id is null;

  alter table public.pipelines alter column empresa_id set not null;
  alter table public.pipeline_stages alter column empresa_id set not null;
  alter table public.pipeline_sellers alter column empresa_id set not null;
  alter table public.pipeline_rr_state alter column empresa_id set not null;
  alter table public.crm_leads alter column empresa_id set not null;
  alter table public.conversations alter column empresa_id set not null;
  alter table public.crm_erp_integrations alter column empresa_id set not null;
  alter table public.erp_integration_outbox alter column empresa_id set not null;
  alter table public.erp_webhook_events alter column empresa_id set not null;

  alter table public.pipelines add constraint pipelines_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.pipeline_stages add constraint pipeline_stages_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.pipeline_sellers add constraint pipeline_sellers_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.pipeline_rr_state add constraint pipeline_rr_state_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.crm_leads add constraint crm_leads_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.conversations add constraint conversations_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.crm_erp_integrations add constraint crm_erp_integrations_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.erp_integration_outbox add constraint erp_integration_outbox_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
  alter table public.erp_webhook_events add constraint erp_webhook_events_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;
exception when duplicate_object then
  null;
end $$;

create index if not exists pipelines_empresa_idx on public.pipelines (empresa_id, position);
create index if not exists pipeline_stages_empresa_idx on public.pipeline_stages (empresa_id, pipeline_id, position);
create index if not exists pipeline_sellers_empresa_idx on public.pipeline_sellers (empresa_id, seller_id);
create index if not exists crm_leads_empresa_idx on public.crm_leads (empresa_id, updated_at desc);
create index if not exists crm_leads_empresa_assignee_idx on public.crm_leads (empresa_id, assigned_seller_id, updated_at desc);
create index if not exists conversations_empresa_idx on public.conversations (empresa_id, created_at desc);
create index if not exists crm_erp_integrations_empresa_idx on public.crm_erp_integrations (empresa_id, lead_id);
create index if not exists erp_integration_outbox_empresa_idx on public.erp_integration_outbox (empresa_id, status, next_attempt_at);

-- The former unique key prevented the same contact being represented by two
-- tenants on a shared device. Keep legacy behaviour inside each tenant.
alter table public.conversations
  drop constraint if exists conversations_agent_id_device_id_contact_number_key;
create unique index if not exists conversations_agent_device_empresa_contact_key
  on public.conversations (agent_id, device_id, empresa_id, contact_number)
  where contact_number is not null;

insert into public.crm_empresa_members (empresa_id, user_id, role)
select empresa.id,
       people.user_id,
       people.role
from public.crm_empresas empresa
cross join lateral (
  select ur.user_id,
         case
           when bool_or(ur.role = 'admin'::public.app_role) then 'admin'
           when bool_or(ur.role = 'seller'::public.app_role) then 'seller'
           else 'operator'
         end as role
  from public.user_roles ur
  group by ur.user_id
  union
  select p.owner_id, 'operator' from public.pipelines p where p.owner_id is not null
  union
  select ps.seller_id, 'seller' from public.pipeline_sellers ps
  union
  select a.user_id, 'seller' from public.agents a where a.user_id is not null
) people
where empresa.slug = 'yatta-comercial'
on conflict (empresa_id, user_id) do nothing;

create table if not exists public.crm_lead_identities (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  kind text not null check (kind in ('phone', 'email', 'external')),
  canonical_value text not null check (char_length(canonical_value) between 2 and 320),
  display_value text,
  verified_at timestamptz,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, kind, canonical_value)
);

create table if not exists public.crm_lead_origins (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  source text not null check (char_length(btrim(source)) between 2 and 100),
  external_id text,
  campaign_id uuid,
  attribution jsonb not null default '{}'::jsonb check (jsonb_typeof(attribution) = 'object'),
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, source, external_id)
);

create table if not exists public.crm_lead_tags (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  color text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, name)
);

create table if not exists public.crm_lead_tag_links (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  tag_id uuid not null references public.crm_lead_tags(id) on delete cascade,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (lead_id, tag_id)
);

create table if not exists public.crm_contact_preferences (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  channel text not null check (channel in ('whatsapp', 'email', 'sms', 'phone')),
  preference text not null default 'unknown' check (preference in ('unknown', 'opted_in', 'opted_out')),
  legal_basis text check (legal_basis in ('consent', 'legitimate_interest', 'contract', 'other')),
  source text,
  captured_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, lead_id, channel)
);

create table if not exists public.crm_contact_suppressions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  channel text not null check (channel in ('whatsapp', 'email', 'sms', 'phone', 'all')),
  reason text not null check (char_length(btrim(reason)) between 2 and 160),
  source text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  lifted_at timestamptz,
  unique nulls not distinct (empresa_id, lead_id, channel, active)
);

create table if not exists public.crm_lead_imports (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  requested_by uuid references auth.users(id) on delete set null,
  source_filename text,
  source_kind text not null default 'csv' check (source_kind in ('csv', 'api', 'migration')),
  status text not null default 'pending' check (status in ('pending', 'validating', 'importing', 'completed', 'failed', 'cancelled')),
  mapping jsonb not null default '{}'::jsonb check (jsonb_typeof(mapping) = 'object'),
  total_rows integer not null default 0 check (total_rows >= 0),
  accepted_rows integer not null default 0 check (accepted_rows >= 0),
  rejected_rows integer not null default 0 check (rejected_rows >= 0),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);

create table if not exists public.crm_lead_import_rows (
  id uuid primary key default gen_random_uuid(),
  import_id uuid not null references public.crm_lead_imports(id) on delete cascade,
  row_number integer not null check (row_number > 0),
  status text not null default 'pending' check (status in ('pending', 'accepted', 'duplicate', 'rejected')),
  raw_data jsonb not null default '{}'::jsonb check (jsonb_typeof(raw_data) = 'object'),
  errors jsonb not null default '[]'::jsonb check (jsonb_typeof(errors) = 'array'),
  lead_id uuid references public.crm_leads(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (import_id, row_number)
);

create table if not exists public.crm_lead_inbound_requests (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  key_id text not null,
  idempotency_key text not null,
  request_hash text not null,
  status text not null default 'received' check (status in ('received', 'completed', 'failed')),
  lead_id uuid references public.crm_leads(id) on delete set null,
  response_body jsonb,
  error_code text,
  received_at timestamptz not null default now(),
  completed_at timestamptz,
  unique (empresa_id, idempotency_key)
);

create table if not exists public.crm_lead_audit_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  lead_id uuid references public.crm_leads(id) on delete set null,
  actor_user_id uuid references auth.users(id) on delete set null,
  source text not null,
  action text not null,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now()
);

create index if not exists crm_lead_identities_lead_idx on public.crm_lead_identities (empresa_id, lead_id);
create index if not exists crm_lead_origins_lead_idx on public.crm_lead_origins (empresa_id, lead_id, created_at desc);
create index if not exists crm_contact_preferences_lead_idx on public.crm_contact_preferences (empresa_id, lead_id, channel);
create index if not exists crm_contact_suppressions_active_idx on public.crm_contact_suppressions (empresa_id, lead_id, channel) where active;
create index if not exists crm_lead_imports_empresa_idx on public.crm_lead_imports (empresa_id, created_at desc);
create index if not exists crm_lead_inbound_requests_empresa_idx on public.crm_lead_inbound_requests (empresa_id, received_at desc);
create index if not exists crm_lead_audit_events_empresa_idx on public.crm_lead_audit_events (empresa_id, lead_id, created_at desc);

-- Backfill canonical identities from the previous single-tenant lead shape.
insert into public.crm_lead_identities (empresa_id, lead_id, kind, canonical_value, display_value)
select distinct on (empresa_id, regexp_replace(contact_number, '\\D', '', 'g'))
  empresa_id, id, 'phone', regexp_replace(contact_number, '\\D', '', 'g'), contact_number
from public.crm_leads
where contact_number is not null and regexp_replace(contact_number, '\\D', '', 'g') <> ''
order by empresa_id, regexp_replace(contact_number, '\\D', '', 'g'), created_at
on conflict (empresa_id, kind, canonical_value) do nothing;

-- Private key registry: never exposed through PostgREST to browser roles.
create table if not exists private.crm_inbound_api_keys (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  key_id text not null check (char_length(key_id) between 8 and 80),
  secret text not null check (char_length(secret) >= 32),
  active boolean not null default true,
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  rotated_at timestamptz,
  primary key (empresa_id, key_id)
);
revoke all on table private.crm_inbound_api_keys from public, anon, authenticated;
grant usage on schema private to service_role;
grant select, insert, update, delete on table private.crm_inbound_api_keys to service_role;

create or replace function public.get_crm_inbound_api_key(p_empresa_id uuid, p_key_id text)
returns table(secret text, active boolean, expires_at timestamptz)
language sql
stable
security definer
set search_path = public, private
as $$
  select k.secret, k.active, k.expires_at
  from private.crm_inbound_api_keys k
  where k.empresa_id = p_empresa_id and k.key_id = p_key_id
$$;
revoke all on function public.get_crm_inbound_api_key(uuid, text) from public, anon, authenticated;
grant execute on function public.get_crm_inbound_api_key(uuid, text) to service_role;

create or replace function private.crm_has_empresa_access(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select auth.uid() is not null and exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = p_empresa_id and m.user_id = auth.uid() and m.active
  )
$$;
revoke all on function private.crm_has_empresa_access(uuid) from public, anon;
grant execute on function private.crm_has_empresa_access(uuid) to authenticated, service_role;

-- Stable alias for consumers outside the CRM implementation.
create or replace function private.crm_can_access_empresa(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select private.crm_has_empresa_access(p_empresa_id)
$$;
revoke all on function private.crm_can_access_empresa(uuid) from public, anon;
grant execute on function private.crm_can_access_empresa(uuid) to authenticated, service_role;

create or replace function private.crm_can_manage_empresa(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select auth.uid() is not null and exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = p_empresa_id and m.user_id = auth.uid() and m.active
      and m.role in ('admin', 'operator')
  )
$$;
revoke all on function private.crm_can_manage_empresa(uuid) from public, anon;
grant execute on function private.crm_can_manage_empresa(uuid) to authenticated, service_role;

create or replace function private.crm_is_empresa_admin(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select auth.uid() is not null and exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = p_empresa_id and m.user_id = auth.uid() and m.active and m.role = 'admin'
  )
$$;
revoke all on function private.crm_is_empresa_admin(uuid) from public, anon;
grant execute on function private.crm_is_empresa_admin(uuid) to authenticated, service_role;

-- The existing legacy policies remain in place. Restrictive tenant policies
-- compose with them, so no role can reach a row merely by knowing its UUID.
do $$
declare
  item record;
begin
  for item in select * from (values
    ('pipelines', 'empresa_id'),
    ('pipeline_stages', 'empresa_id'),
    ('pipeline_sellers', 'empresa_id'),
    ('pipeline_rr_state', 'empresa_id'),
    ('crm_leads', 'empresa_id'),
    ('conversations', 'empresa_id'),
    ('crm_erp_integrations', 'empresa_id'),
    ('erp_integration_outbox', 'empresa_id'),
    ('erp_webhook_events', 'empresa_id')
  ) as v(tablename, columnname)
  loop
    execute format('drop policy if exists crm_tenant_isolation on public.%I', item.tablename);
    execute format(
      'create policy crm_tenant_isolation on public.%I as restrictive for all to authenticated using (private.crm_has_empresa_access(%I)) with check (private.crm_has_empresa_access(%I))',
      item.tablename, item.columnname, item.columnname
    );
  end loop;
end $$;

alter table public.crm_empresas enable row level security;
alter table public.crm_empresa_members enable row level security;
alter table public.crm_lead_identities enable row level security;
alter table public.crm_lead_origins enable row level security;
alter table public.crm_lead_tags enable row level security;
alter table public.crm_lead_tag_links enable row level security;
alter table public.crm_contact_preferences enable row level security;
alter table public.crm_contact_suppressions enable row level security;
alter table public.crm_lead_imports enable row level security;
alter table public.crm_lead_import_rows enable row level security;
alter table public.crm_lead_inbound_requests enable row level security;
alter table public.crm_lead_audit_events enable row level security;

revoke all on public.crm_empresas, public.crm_empresa_members, public.crm_lead_identities,
  public.crm_lead_origins, public.crm_lead_tags, public.crm_lead_tag_links,
  public.crm_contact_preferences, public.crm_contact_suppressions,
  public.crm_lead_imports, public.crm_lead_import_rows, public.crm_lead_inbound_requests,
  public.crm_lead_audit_events from anon;
grant select on public.crm_empresas, public.crm_empresa_members, public.crm_lead_identities,
  public.crm_lead_origins, public.crm_lead_tags, public.crm_lead_tag_links,
  public.crm_contact_preferences, public.crm_contact_suppressions to authenticated;
grant insert, update, delete on public.crm_lead_tags, public.crm_lead_tag_links,
  public.crm_contact_preferences, public.crm_contact_suppressions to authenticated;
grant all on public.crm_empresas, public.crm_empresa_members, public.crm_lead_identities,
  public.crm_lead_origins, public.crm_lead_tags, public.crm_lead_tag_links,
  public.crm_contact_preferences, public.crm_contact_suppressions,
  public.crm_lead_imports, public.crm_lead_import_rows, public.crm_lead_inbound_requests,
  public.crm_lead_audit_events to service_role;

create policy crm_empresas_member_select on public.crm_empresas for select to authenticated
  using (private.crm_has_empresa_access(id));
create policy crm_empresas_manager_update on public.crm_empresas for update to authenticated
  using (private.crm_is_empresa_admin(id)) with check (private.crm_is_empresa_admin(id));
create policy crm_empresa_members_member_select on public.crm_empresa_members for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy crm_empresa_members_admin_manage on public.crm_empresa_members for all to authenticated
  using (private.crm_is_empresa_admin(empresa_id)) with check (private.crm_is_empresa_admin(empresa_id));

create policy crm_lead_identities_member_select on public.crm_lead_identities for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy crm_lead_identities_manager_manage on public.crm_lead_identities for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id)) with check (private.crm_can_manage_empresa(empresa_id));
create policy crm_lead_origins_member_select on public.crm_lead_origins for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy crm_lead_origins_manager_manage on public.crm_lead_origins for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id)) with check (private.crm_can_manage_empresa(empresa_id));
create policy crm_lead_tags_member_select on public.crm_lead_tags for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy crm_lead_tags_manager_manage on public.crm_lead_tags for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id)) with check (private.crm_can_manage_empresa(empresa_id));
create policy crm_lead_tag_links_member_select on public.crm_lead_tag_links for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy crm_lead_tag_links_manager_manage on public.crm_lead_tag_links for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id)) with check (private.crm_can_manage_empresa(empresa_id));
create policy crm_contact_preferences_member_select on public.crm_contact_preferences for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy crm_contact_preferences_manager_manage on public.crm_contact_preferences for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id)) with check (private.crm_can_manage_empresa(empresa_id));
create policy crm_contact_suppressions_member_select on public.crm_contact_suppressions for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));
create policy crm_contact_suppressions_manager_manage on public.crm_contact_suppressions for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id)) with check (private.crm_can_manage_empresa(empresa_id));

-- Imports, inbound requests and audit events are intentionally service-only.
revoke all on public.crm_lead_imports, public.crm_lead_import_rows,
  public.crm_lead_inbound_requests, public.crm_lead_audit_events from authenticated;

drop trigger if exists update_crm_empresas_updated_at on public.crm_empresas;
create trigger update_crm_empresas_updated_at before update on public.crm_empresas
  for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_empresa_members_updated_at on public.crm_empresa_members;
create trigger update_crm_empresa_members_updated_at before update on public.crm_empresa_members
  for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_lead_identities_updated_at on public.crm_lead_identities;
create trigger update_crm_lead_identities_updated_at before update on public.crm_lead_identities
  for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_lead_tags_updated_at on public.crm_lead_tags;
create trigger update_crm_lead_tags_updated_at before update on public.crm_lead_tags
  for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_contact_preferences_updated_at on public.crm_contact_preferences;
create trigger update_crm_contact_preferences_updated_at before update on public.crm_contact_preferences
  for each row execute function public.update_updated_at_column();

commit;
