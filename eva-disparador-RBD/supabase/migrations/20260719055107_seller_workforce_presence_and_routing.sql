begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the final INSERT into public.seller_groups that seeded four groups
-- for one specific production company (looked up by slug). Those rows are
-- production tenant data, not schema.
-- Note: the Portuguese error messages below keep the exact (double-encoded) text
-- stored in production for this version; later versions redefine these functions.

-- Sales workforce: groups, online-only lead routing and manual-sale requests.
-- No financial amount is treated as commission or paid revenue in the CRM.

create table if not exists public.seller_groups (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  name text not null check (char_length(trim(name)) between 2 and 120),
  kind text not null check (kind in ('clt', 'home_office', 'reseller', 'ai_reseller')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, name)
);

create table if not exists public.seller_group_members (
  group_id uuid not null references public.seller_groups(id) on delete cascade,
  seller_id uuid not null references public.profiles(id) on delete cascade,
  membership_role text not null default 'seller' check (membership_role in ('seller', 'supervisor')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (group_id, seller_id)
);

create table if not exists public.seller_presence (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  seller_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'offline' check (status in ('online', 'away', 'offline')),
  last_seen_at timestamptz not null default now(),
  last_assigned_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, seller_id)
);

create table if not exists public.crm_manual_sales (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  seller_id uuid not null references public.profiles(id) on delete restrict,
  lead_id uuid references public.crm_leads(id) on delete set null,
  customer_name text not null check (char_length(trim(customer_name)) between 2 and 200),
  customer_phone text,
  product_name text not null check (char_length(trim(product_name)) between 2 and 160),
  gross_amount numeric(14,2) not null check (gross_amount > 0),
  status text not null default 'pending_validation' check (status in ('pending_validation', 'approved', 'rejected', 'cancelled')),
  notes text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id) on delete set null
);

create index if not exists seller_presence_online_idx on public.seller_presence (empresa_id, status, last_seen_at desc);
create index if not exists crm_manual_sales_seller_idx on public.crm_manual_sales (seller_id, created_at desc);
create index if not exists seller_group_members_seller_idx on public.seller_group_members (seller_id) where active;

alter table public.seller_groups enable row level security;
alter table public.seller_group_members enable row level security;
alter table public.seller_presence enable row level security;
alter table public.crm_manual_sales enable row level security;

create or replace function private.crm_is_group_supervisor(p_user_id uuid, p_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select exists (
    select 1 from public.seller_group_members m
    where m.group_id = p_group_id
      and m.seller_id = p_user_id
      and m.membership_role = 'supervisor'
      and m.active
  );
$$;

revoke all on function private.crm_is_group_supervisor(uuid, uuid) from public, anon, authenticated;

create policy "Admins manage seller groups" on public.seller_groups for all to authenticated
  using (private.has_role((select auth.uid()), 'admin'::public.app_role))
  with check (private.has_role((select auth.uid()), 'admin'::public.app_role));
create policy "Members read own seller groups" on public.seller_groups for select to authenticated
  using (exists (select 1 from public.seller_group_members m where m.group_id=id and m.seller_id=(select auth.uid()) and m.active));

create policy "Admins manage seller group members" on public.seller_group_members for all to authenticated
  using (private.has_role((select auth.uid()), 'admin'::public.app_role))
  with check (private.has_role((select auth.uid()), 'admin'::public.app_role));
create policy "Members read own group membership" on public.seller_group_members for select to authenticated
  using (seller_id=(select auth.uid()) or private.crm_is_group_supervisor((select auth.uid()), group_id));

create policy "Admins read seller presence" on public.seller_presence for select to authenticated
  using (private.has_role((select auth.uid()), 'admin'::public.app_role));
create policy "Sellers manage their own presence" on public.seller_presence for all to authenticated
  using (seller_id=(select auth.uid())) with check (seller_id=(select auth.uid()));

create policy "Sellers read own manual sales" on public.crm_manual_sales for select to authenticated
  using (seller_id=(select auth.uid()) or private.has_role((select auth.uid()), 'admin'::public.app_role));
create policy "Sellers create own manual sales" on public.crm_manual_sales for insert to authenticated
  with check (seller_id=(select auth.uid()));
create policy "Admins manage manual sales" on public.crm_manual_sales for all to authenticated
  using (private.has_role((select auth.uid()), 'admin'::public.app_role))
  with check (private.has_role((select auth.uid()), 'admin'::public.app_role));

create or replace function public.crm_set_seller_presence(p_status text default 'online')
returns void
language plpgsql
security definer
set search_path = public, private
as $$
declare v_empresa_id uuid;
begin
  if auth.uid() is null or not private.has_role(auth.uid(), 'seller'::public.app_role) then
    raise exception 'Apenas vendedores podem atualizar presenÃ§a.' using errcode='42501';
  end if;
  if p_status not in ('online', 'away', 'offline') then
    raise exception 'Status de presenÃ§a invÃ¡lido.' using errcode='22023';
  end if;
  select empresa_id into v_empresa_id from public.crm_empresa_members
   where user_id=auth.uid() and active order by created_at asc limit 1;
  if v_empresa_id is null then raise exception 'Vendedor sem empresa ativa.' using errcode='42501'; end if;
  insert into public.seller_presence (empresa_id, seller_id, status, last_seen_at, updated_at)
  values (v_empresa_id, auth.uid(), p_status, now(), now())
  on conflict (empresa_id, seller_id) do update set status=excluded.status, last_seen_at=now(), updated_at=now();
end;
$$;

create or replace function public.crm_register_manual_sale(
  p_customer_name text, p_customer_phone text, p_product_name text, p_gross_amount numeric, p_notes text default '', p_lead_id uuid default null
) returns uuid
language plpgsql
security definer
set search_path = public, private
as $$
declare v_empresa_id uuid; v_sale_id uuid;
begin
  if auth.uid() is null or not private.has_role(auth.uid(), 'seller'::public.app_role) then
    raise exception 'Apenas vendedores podem registrar venda manual.' using errcode='42501';
  end if;
  if coalesce(length(trim(p_customer_name)),0)<2 or coalesce(length(trim(p_product_name)),0)<2 or coalesce(p_gross_amount,0)<=0 then
    raise exception 'Informe cliente, produto e valor vÃ¡lido.' using errcode='22023';
  end if;
  if p_lead_id is not null then
    select empresa_id into v_empresa_id from public.crm_leads where id=p_lead_id and assigned_seller_id=auth.uid();
  else
    select empresa_id into v_empresa_id from public.crm_empresa_members where user_id=auth.uid() and active order by created_at asc limit 1;
  end if;
  if v_empresa_id is null then raise exception 'Lead ou empresa nÃ£o autorizado.' using errcode='42501'; end if;
  insert into public.crm_manual_sales (empresa_id,seller_id,lead_id,customer_name,customer_phone,product_name,gross_amount,notes)
  values (v_empresa_id,auth.uid(),p_lead_id,trim(p_customer_name),nullif(trim(coalesce(p_customer_phone,'')),''),trim(p_product_name),p_gross_amount,trim(coalesce(p_notes,''))) returning id into v_sale_id;
  insert into public.crm_lead_audit_events (empresa_id,lead_id,actor_user_id,source,action,metadata)
  values (v_empresa_id,p_lead_id,auth.uid(),'seller_workspace','manual_sale_submitted',jsonb_build_object('manual_sale_id',v_sale_id));
  return v_sale_id;
end;
$$;

create or replace function private.crm_assign_online_seller_on_insert()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
declare v_seller_id uuid;
begin
  if new.assigned_seller_id is not null then return new; end if;
  select ps.seller_id into v_seller_id
  from public.pipeline_sellers ps
  join public.seller_presence sp on sp.seller_id=ps.seller_id and sp.empresa_id=new.empresa_id
  join public.crm_empresa_members em on em.user_id=ps.seller_id and em.empresa_id=new.empresa_id and em.active
  where ps.pipeline_id=new.pipeline_id and ps.empresa_id=new.empresa_id
    and sp.status='online' and sp.last_seen_at > now() - interval '2 minutes'
  order by sp.last_assigned_at nulls first, sp.last_seen_at asc
  limit 1 for update of sp skip locked;
  if v_seller_id is not null then
    new.assigned_seller_id := v_seller_id;
    update public.seller_presence set last_assigned_at=now(),updated_at=now() where empresa_id=new.empresa_id and seller_id=v_seller_id;
  end if;
  return new;
end;
$$;

drop trigger if exists crm_assign_online_seller_before_insert on public.crm_leads;
create trigger crm_assign_online_seller_before_insert before insert on public.crm_leads
for each row execute function private.crm_assign_online_seller_on_insert();

create or replace function public.crm_assign_lead_to_seller(p_lead_id uuid, p_seller_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, private
as $$
declare v_lead public.crm_leads; v_before uuid;
begin
  if auth.uid() is null or not private.has_role(auth.uid(), 'admin'::public.app_role) then raise exception 'Apenas administradores podem distribuir leads.' using errcode='42501'; end if;
  select * into v_lead from public.crm_leads where id=p_lead_id for update;
  if not found then raise exception 'Lead nÃ£o encontrado.' using errcode='P0002'; end if;
  if not exists (select 1 from public.pipeline_sellers ps join public.crm_empresa_members em on em.user_id=ps.seller_id and em.empresa_id=v_lead.empresa_id and em.active where ps.pipeline_id=v_lead.pipeline_id and ps.seller_id=p_seller_id and ps.empresa_id=v_lead.empresa_id) then raise exception 'Vendedor nÃ£o habilitado neste pipeline.' using errcode='42501'; end if;
  v_before:=v_lead.assigned_seller_id;
  update public.crm_leads set assigned_seller_id=p_seller_id where id=p_lead_id;
  insert into public.crm_lead_audit_events (empresa_id,lead_id,actor_user_id,source,action,metadata) values (v_lead.empresa_id,p_lead_id,auth.uid(),'crm_master','seller_assigned',jsonb_build_object('previous_seller_id',v_before,'seller_id',p_seller_id));
  return p_seller_id;
end;
$$;

create or replace function public.crm_supervisor_team_status()
returns table (seller_id uuid, seller_name text, seller_email text, group_name text, status text, last_seen_at timestamptz)
language sql
security definer
set search_path = public, private
as $$
  select m.seller_id,p.name,p.email,g.name,coalesce(sp.status,'offline'),sp.last_seen_at
  from public.seller_group_members m
  join public.seller_groups g on g.id=m.group_id and g.active
  join public.profiles p on p.id=m.seller_id
  left join public.seller_presence sp on sp.seller_id=m.seller_id and sp.empresa_id=g.empresa_id
  where m.active and private.crm_is_group_supervisor(auth.uid(),m.group_id)
  order by g.name,p.name;
$$;

revoke all on function public.crm_set_seller_presence(text) from public, anon;
revoke all on function public.crm_register_manual_sale(text,text,text,numeric,text,uuid) from public, anon;
revoke all on function public.crm_assign_lead_to_seller(uuid,uuid) from public, anon;
revoke all on function public.crm_supervisor_team_status() from public, anon;
grant execute on function public.crm_set_seller_presence(text), public.crm_register_manual_sale(text,text,text,numeric,text,uuid), public.crm_assign_lead_to_seller(uuid,uuid), public.crm_supervisor_team_status() to authenticated;

commit;
