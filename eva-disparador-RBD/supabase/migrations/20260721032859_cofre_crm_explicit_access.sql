-- Cofre data is never available merely because a person has CRM access.
-- A grant is explicit and can be platform-wide (C-level) or tenant-scoped.
create table if not exists public.crm_cofre_access_grants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  scope text not null check (scope in ('global', 'tenant')),
  can_lookup boolean not null default true,
  active boolean not null default true,
  granted_by uuid references auth.users(id) on delete set null,
  reason text not null default 'explicit cofre access',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((scope = 'global' and empresa_id is null) or (scope = 'tenant' and empresa_id is not null))
);

create unique index if not exists crm_cofre_access_grants_global_user_key
  on public.crm_cofre_access_grants (user_id)
  where scope = 'global';
create unique index if not exists crm_cofre_access_grants_tenant_user_key
  on public.crm_cofre_access_grants (user_id, empresa_id)
  where scope = 'tenant';
create index if not exists crm_cofre_access_grants_lookup_idx
  on public.crm_cofre_access_grants (user_id, empresa_id)
  where active and can_lookup;

alter table public.crm_cofre_access_grants enable row level security;
revoke all on public.crm_cofre_access_grants from anon, authenticated;
grant all on public.crm_cofre_access_grants to service_role;

drop trigger if exists update_crm_cofre_access_grants_updated_at on public.crm_cofre_access_grants;
create trigger update_crm_cofre_access_grants_updated_at
  before update on public.crm_cofre_access_grants
  for each row execute function public.update_updated_at_column();

-- Initial corporate Cofre access explicitly approved by the platform owner.
insert into public.crm_cofre_access_grants (user_id, scope, can_lookup, active, reason)
select seed.user_id,
       'global',
       true,
       true,
       seed.reason
from (
  values
    ('886850d2-58e2-44c7-b06a-db3e89312f1a'::uuid, 'platform master'),
    ('bf5c5897-9afd-41b0-9c1c-55ba10d9cf49'::uuid, 'C-level explicit cofre access'),
    ('7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3'::uuid, 'C-level explicit cofre access')
) as seed(user_id, reason)
join auth.users account on account.id = seed.user_id
on conflict do nothing;
