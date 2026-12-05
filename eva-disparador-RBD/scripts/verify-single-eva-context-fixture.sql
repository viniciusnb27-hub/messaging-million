create extension if not exists pgcrypto;
create role anon; create role authenticated; create role service_role;
create schema auth; create schema private;
create type public.app_role as enum ('admin', 'c_level', 'seller');
create table auth.users(id uuid primary key);
create table public.profiles(id uuid primary key, active boolean not null);
create table public.user_roles(user_id uuid, role public.app_role);
create table public.eva_academy_certifications(empresa_id uuid, user_id uuid, status text, grants_capability text, expires_at timestamptz);
create table public.crm_empresas(id uuid primary key, name text not null, slug text not null, active boolean not null);
create table public.crm_empresa_members(empresa_id uuid, user_id uuid, role text, permissions jsonb, active boolean not null, primary key (empresa_id, user_id));
create table private.eva_owner_fixture(user_id uuid primary key, active boolean not null);
create table private.eva_org_positions(empresa_id uuid, user_id uuid, position_key text, active boolean, active_from date, active_until date);
create table private.eva_business_units(id uuid primary key, empresa_id uuid, active boolean, franchise_owner_user_id uuid, supervisor_user_id uuid, source_commercial_team_id uuid);
create table public.commercial_team_members(team_id uuid, seller_user_id uuid, active boolean);
create table private.eva_feature_flag_defaults(flag_key text primary key, enabled boolean);
create table private.eva_feature_flag_overrides(flag_key text, empresa_id uuid, enabled boolean, config jsonb);
create table public.blast_campaigns(id uuid primary key, empresa_id uuid, user_id uuid, status text);
grant select on public.blast_campaigns to authenticated;
create table public.blast_contacts(id uuid primary key, campaign_id uuid not null references public.blast_campaigns(id), phone text not null, status text not null default 'pending');
grant select, update on public.blast_contacts to authenticated;
alter table public.blast_contacts enable row level security;
create table public.email_campaigns(id uuid primary key, empresa_id uuid, user_id uuid, status text);
create table public.test_effects(enabled boolean not null); insert into public.test_effects values (true);

create function auth.uid() returns uuid language sql stable as $$
  select (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')::uuid
$$;
create function auth.role() returns text language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', 'anon')
$$;
create policy legacy_creator_contacts on public.blast_contacts for all to authenticated
  using (exists(select 1 from public.blast_campaigns campaign where campaign.id=blast_contacts.campaign_id and campaign.user_id=auth.uid()))
  with check (exists(select 1 from public.blast_campaigns campaign where campaign.id=blast_contacts.campaign_id and campaign.user_id=auth.uid()));
create function private.eva_resolve_profile_user_id(p_user uuid) returns uuid language sql stable as $$select id from public.profiles where id=p_user$$;
create function private.eva_profile_is_active(p_user uuid) returns boolean language sql stable as $$
  select exists(select 1 from public.profiles where id = p_user and active)
$$;
create function private.eva_is_c_level_owner(p_user uuid) returns boolean language sql stable as $$
  select exists(select 1 from private.eva_owner_fixture where user_id = p_user and active)
$$;
create function private.eva_is_member(p_empresa uuid, p_user uuid) returns boolean language sql stable as $$
  select exists(select 1 from public.crm_empresa_members where empresa_id = p_empresa and user_id = p_user and active)
$$;
create function private.has_role(p_user uuid, p_role public.app_role) returns boolean language sql stable as $$
  select exists(select 1 from public.user_roles where user_id = p_user and role = p_role)
$$;
create table public.fixture_capabilities(empresa_id uuid,user_id uuid,capability text);
create function private.eva_effective_capabilities(p_empresa uuid, p_user uuid) returns text[] language sql stable as $$select coalesce(array_agg(capability),'{}'::text[]) from public.fixture_capabilities where empresa_id=p_empresa and user_id=p_user$$;
create function private.eva_external_effect_allowed_internal(text, uuid) returns boolean language sql stable as $$select enabled from public.test_effects limit 1$$;

insert into auth.users values
  ('10000000-0000-0000-0000-000000000001'), ('10000000-0000-0000-0000-000000000002'),
  ('10000000-0000-0000-0000-000000000003'), ('10000000-0000-0000-0000-000000000004'), ('10000000-0000-0000-0000-000000000006');
insert into public.profiles values
  ('10000000-0000-0000-0000-000000000001', true), ('10000000-0000-0000-0000-000000000002', true),
  ('10000000-0000-0000-0000-000000000003', false), ('10000000-0000-0000-0000-000000000004', true), ('10000000-0000-0000-0000-000000000006', true);
insert into private.eva_owner_fixture values ('10000000-0000-0000-0000-000000000001', true);
insert into public.user_roles values
  ('10000000-0000-0000-0000-000000000001', 'c_level'), ('10000000-0000-0000-0000-000000000002', 'seller'),
  ('10000000-0000-0000-0000-000000000003', 'seller'), ('10000000-0000-0000-0000-000000000004', 'admin'), ('10000000-0000-0000-0000-000000000006', 'c_level');
insert into public.crm_empresas values
  ('20000000-0000-0000-0000-000000000001', 'Active A', 'active-a', true),
  ('20000000-0000-0000-0000-000000000002', 'Active B', 'active-b', true),
  ('20000000-0000-0000-0000-000000000003', 'Inactive', 'inactive', false);
insert into public.crm_empresa_members values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', 'seller', '{}'::jsonb, true),
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', 'seller', '{}'::jsonb, true);
insert into public.blast_campaigns values ('30000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', 'running');
insert into public.blast_campaigns values ('30000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', 'pending');
insert into public.blast_campaigns values ('30000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000002', 'pending');
insert into public.blast_contacts select ('40000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid, '30000000-0000-0000-0000-000000000002', '5511999000' || lpad(n::text, 3, '0'), 'pending' from generate_series(1,7) n;

-- Legacy Auth member with an explicit capability but no central profile.
insert into auth.users values ('10000000-0000-0000-0000-000000000005');
insert into public.crm_empresa_members values ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','seller','{}'::jsonb,true);
insert into public.fixture_capabilities values ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','crm.lead.read');
