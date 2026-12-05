begin;
create table if not exists public.eva_product_catalog (
  product_key text primary key check (product_key ~ '^[a-z0-9][a-z0-9._-]{0,63}$'),
  name text not null check (char_length(btrim(name)) between 2 and 160),
  description text, active boolean not null default true, campaign_enabled boolean not null default true,
  financial_enabled boolean not null default false, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
insert into public.eva_product_catalog (product_key,name)
select distinct product_key,initcap(replace(product_key,'-',' ')) from (
 select product_key from public.crm_campaign_segments union select product_key from public.crm_campaign_snapshots union select product_key from public.crm_company_product_contacts
) products where product_key ~ '^[a-z0-9][a-z0-9._-]{0,63}$' on conflict (product_key) do nothing;
insert into public.eva_product_catalog(product_key,name) values ('default','Produto padrão') on conflict(product_key) do nothing;
alter table public.crm_campaign_segments drop constraint if exists crm_campaign_segments_product_key_fkey;
alter table public.crm_campaign_segments add constraint crm_campaign_segments_product_key_fkey foreign key(product_key) references public.eva_product_catalog(product_key) not valid;
alter table public.crm_campaign_snapshots drop constraint if exists crm_campaign_snapshots_product_key_fkey;
alter table public.crm_campaign_snapshots add constraint crm_campaign_snapshots_product_key_fkey foreign key(product_key) references public.eva_product_catalog(product_key) not valid;
alter table public.crm_company_product_contacts drop constraint if exists crm_company_product_contacts_product_key_fkey;
alter table public.crm_company_product_contacts add constraint crm_company_product_contacts_product_key_fkey foreign key(product_key) references public.eva_product_catalog(product_key) not valid;
alter table public.crm_company_product_contacts drop constraint if exists crm_company_product_contacts_lifecycle_state_check;
alter table public.crm_company_product_contacts add constraint crm_company_product_contacts_lifecycle_state_check check(lifecycle_state in ('new','contacted','responded','qualified','sold','paid','returned','lost','blocked')) not valid;
create table if not exists public.crm_company_product_events (
 id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
 company_ref_id uuid not null references public.crm_company_refs(id) on delete cascade,cnpj_digits text not null check(cnpj_digits~'^[0-9]{14}$'),
 product_key text not null references public.eva_product_catalog(product_key),channel text not null check(channel in ('whatsapp','email','other')),
 contact_key text not null check(contact_key~'^[a-f0-9]{64}$'),event_type text not null check(event_type in ('offered','contacted','sent','delivered','responded','qualified','proposal','sold','paid','returned','lost','blocked','opt_out')),
 campaign_kind text check(campaign_kind is null or campaign_kind in('whatsapp','email')),campaign_id uuid,actor_user_id uuid references auth.users(id) on delete set null,
 metadata jsonb not null default '{}'::jsonb check(jsonb_typeof(metadata)='object' and octet_length(metadata::text)<=8192),occurred_at timestamptz not null default now(),created_at timestamptz not null default now()
);
create index if not exists crm_company_product_events_timeline_idx on public.crm_company_product_events(empresa_id,cnpj_digits,product_key,occurred_at desc);
create table if not exists private.crm_global_contact_blocks (
 id uuid primary key default gen_random_uuid(),channel text not null check(channel in ('whatsapp','email','other')),contact_key text not null check(contact_key~'^[a-f0-9]{64}$'),
 reason_code text not null check(reason_code in('opt_out','legal','procon','suppressed')),active boolean not null default true,created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),revoked_at timestamptz,unique(channel,contact_key)
);
create index if not exists crm_global_contact_blocks_active_idx on private.crm_global_contact_blocks(channel,contact_key) where active;
alter table public.eva_product_catalog enable row level security;alter table public.crm_company_product_events enable row level security;alter table private.crm_global_contact_blocks enable row level security;
revoke all on public.eva_product_catalog,public.crm_company_product_events from anon;revoke all on private.crm_global_contact_blocks from public,anon,authenticated;
grant select on public.eva_product_catalog,public.crm_company_product_events to authenticated;grant all on public.eva_product_catalog,public.crm_company_product_events,private.crm_global_contact_blocks to service_role;
drop policy if exists eva_product_catalog_read on public.eva_product_catalog;
create policy eva_product_catalog_read on public.eva_product_catalog for select to authenticated using(active or private.has_role(auth.uid(),'admin'::app_role));
drop policy if exists eva_product_catalog_admin_manage on public.eva_product_catalog;
create policy eva_product_catalog_admin_manage on public.eva_product_catalog for all to authenticated using(private.has_role(auth.uid(),'admin'::app_role)) with check(private.has_role(auth.uid(),'admin'::app_role));
drop policy if exists crm_company_product_events_member_read on public.crm_company_product_events;
create policy crm_company_product_events_member_read on public.crm_company_product_events for select to authenticated using(private.crm_can_access_empresa(empresa_id));
create or replace function private.crm_cofre_is_globally_blocked(p_channel text,p_contact_key text) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from private.crm_global_contact_blocks block where block.channel=p_channel and block.contact_key=p_contact_key and block.active)$$;
revoke all on function private.crm_cofre_is_globally_blocked(text,text) from public,anon,authenticated;grant execute on function private.crm_cofre_is_globally_blocked(text,text) to service_role;
drop trigger if exists crm_company_product_events_tenant on public.crm_company_product_events;
create trigger crm_company_product_events_tenant before insert or update on public.crm_company_product_events for each row execute function private.crm_assert_company_ref_tenant();
drop trigger if exists update_eva_product_catalog_updated_at on public.eva_product_catalog;
create trigger update_eva_product_catalog_updated_at before update on public.eva_product_catalog for each row execute function public.update_updated_at_column();
commit;