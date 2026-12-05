-- CANDIDATE ONLY. DB Sol lane must reconcile and materialize with `supabase migration new`.
create schema if not exists private;

create table if not exists private.eva_capability_templates (
  template_key text primary key,
  capabilities text[] not null default '{}',
  active boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_org_units (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  parent_unit_id uuid references private.eva_org_units(id),
  unit_type text not null check (unit_type in ('company','department','commercial_team','franchise','cost_center','project')),
  code text not null,
  name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, code)
);

create table if not exists private.eva_org_positions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  unit_id uuid not null references private.eva_org_units(id),
  user_id uuid not null references auth.users(id) on delete cascade,
  position_key text not null,
  title text not null,
  reports_to_position_id uuid references private.eva_org_positions(id),
  capability_template_key text references private.eva_capability_templates(template_key),
  is_primary boolean not null default false,
  active_from date not null default current_date,
  active_until date,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create index if not exists eva_org_positions_user_active_idx
  on private.eva_org_positions (empresa_id, user_id, active);

create table if not exists private.eva_user_capability_overrides (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  capability text not null,
  effect text not null check (effect in ('grant','deny')),
  scope jsonb not null default '{}'::jsonb,
  reason text not null,
  created_at timestamptz not null default now(),
  primary key (empresa_id, user_id, capability)
);

create table if not exists private.eva_feature_flag_defaults (
  flag_key text primary key,
  enabled boolean not null default false,
  config jsonb not null default '{}'::jsonb
);

create table if not exists private.eva_feature_flag_overrides (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  flag_key text not null references private.eva_feature_flag_defaults(flag_key) on delete cascade,
  enabled boolean not null,
  config jsonb not null default '{}'::jsonb,
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, flag_key)
);

create table if not exists private.eva_business_units (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  org_unit_id uuid references private.eva_org_units(id),
  parent_business_unit_id uuid references private.eva_business_units(id),
  code text not null,
  name text not null,
  unit_type text not null check (unit_type in ('corporate_owned','franchise_external','franchise_like','shared','project')),
  consolidation_mode text not null default 'full' check (consolidation_mode in ('full','management_only','none')),
  ownership_percent numeric not null default 100 check (ownership_percent between 0 and 100),
  external_share_bps integer not null default 0 check (external_share_bps between 0 and 10000),
  supervisor_user_id uuid references auth.users(id),
  franchise_owner_user_id uuid references auth.users(id),
  source_commercial_team_id uuid references public.commercial_teams(id),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, code)
);

insert into private.eva_capability_templates(template_key, capabilities) values
('ceo_full', array['*']),
('finance_manager', array['finance.management.read','finance.management.manage','finance.dre.read','finance.centers.read','finance.centers.manage','finance.units.read','finance.units.manage','finance.payables.manage','finance.receivables.read','finance.debt.read','finance.debt.manage','finance.cash.read','finance.budget.read','finance.budget.manage','finance.closing.manage','franchise.read.all','bi.finance.read']),
('mcc_manager', array['sales.workspace.read','goals.read','goals.manage','campaign.read','campaign.manage']),
('supervisor', array['sales.workspace.read','sales.claim','goals.read','inbox.read','inbox.takeover','inbox.send']),
('seller', array['sales.workspace.read','sales.claim','sales.proposal.manage','inbox.read','inbox.takeover','inbox.send']),
('franchise_owner', array['franchise.own.read','franchise.finance.own.read','franchise.finance.own.manage','franchise.bi.own.read','goals.read']),
('legal_tenders', array['legal.tenders.read','legal.tenders.manage'])
on conflict (template_key) do update
set capabilities = excluded.capabilities, active = true, updated_at = now();

insert into private.eva_feature_flag_defaults(flag_key, enabled)
select flag, false
from unnest(array[
  'eva.seller_workspace','eva.executive_management','eva.team_management','eva.hr','eva.goals',
  'eva.franchise_management','eva.executive_bi','eva.finance_management','eva.finance_dre',
  'eva.finance_centers','eva.finance_units','eva.finance_debt','eva.finance_cash','eva.finance_budget',
  'eva.franchise_workspace','eva.franchise_finance','eva.franchise_bi','eva.legal_tenders','eva.queue_kernel'
]::text[]) flag
on conflict (flag_key) do nothing;

create or replace function private.eva_effective_capabilities(p_empresa_id uuid, p_user_id uuid)
returns text[]
language sql
security definer
set search_path = pg_catalog, public, private
as $$
with role_caps(capability) as (
  select '*' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('admin','c_level'))
  union all select 'sales.workspace.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller'))
  union all select 'sales.claim' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('supervisor','seller'))
  union all select 'goals.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('sales_manager','supervisor','seller','franchise_manager'))
  union all select 'franchise.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.finance.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
  union all select 'franchise.bi.own.read' where exists(select 1 from public.user_roles where user_id=p_user_id and role::text='franchise_manager')
), template_caps as (
  select unnest(t.capabilities)
  from private.eva_org_positions p
  join private.eva_capability_templates t on t.template_key=p.capability_template_key and t.active
  where p.empresa_id=p_empresa_id and p.user_id=p_user_id and p.active
    and p.active_from <= current_date and (p.active_until is null or p.active_until >= current_date)
), grants as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='grant'
), denies as (
  select capability from private.eva_user_capability_overrides
  where empresa_id=p_empresa_id and user_id=p_user_id and effect='deny'
), all_caps as (
  select capability from role_caps
  union select unnest from template_caps
  union select capability from grants
)
select coalesce(array_agg(distinct capability order by capability) filter (where capability not in (select capability from denies)), '{}'::text[])
from all_caps;
$$;

create or replace function private.eva_has_capability(p_empresa_id uuid, p_user_id uuid, p_capability text)
returns boolean
language sql
security definer
set search_path = pg_catalog, public, private
as $$
  select '*' = any(private.eva_effective_capabilities(p_empresa_id,p_user_id))
      or p_capability = any(private.eva_effective_capabilities(p_empresa_id,p_user_id));
$$;

create or replace function public.eva_my_runtime_context(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_roles text[];
  v_caps text[];
  v_flags jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not exists(
    select 1 from public.crm_empresa_members m
    join public.crm_empresas e on e.id=m.empresa_id
    where m.empresa_id=p_empresa_id and m.user_id=v_user and m.active and e.active
  ) then raise exception 'Operacao nao autorizada' using errcode='42501'; end if;

  select coalesce(array_agg(role::text order by role::text),'{}') into v_roles from public.user_roles where user_id=v_user;
  v_caps := private.eva_effective_capabilities(p_empresa_id,v_user);
  select coalesce(jsonb_object_agg(d.flag_key,coalesce(o.enabled,d.enabled)),'{}'::jsonb) into v_flags
  from private.eva_feature_flag_defaults d
  left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id;

  return jsonb_build_object('userId',v_user,'empresaId',p_empresa_id,'roles',v_roles,'capabilities',v_caps,'featureFlags',v_flags);
end;
$$;

revoke all on function public.eva_my_runtime_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_my_runtime_context(uuid) to authenticated;
