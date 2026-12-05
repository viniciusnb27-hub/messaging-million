-- Supabase Auth becomes the target identity store during the gradual EVA
-- migration.  Browser roles have no access: only trusted server processes
-- associate a legacy central identity with an auth.users record.
create table if not exists public.eva_auth_identities (
  auth_user_id uuid primary key references auth.users(id) on delete cascade,
  central_user_id uuid not null unique,
  cpf_digits text unique check (cpf_digits is null or cpf_digits ~ '^[0-9]{11}$'),
  migration_state text not null default 'active' check (migration_state in ('active', 'pending_reset', 'disabled')),
  migrated_at timestamptz not null default now(),
  last_authenticated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.eva_auth_identities enable row level security;
revoke all on table public.eva_auth_identities from anon, authenticated;
grant select, insert, update, delete on table public.eva_auth_identities to service_role;

create index if not exists eva_auth_identities_cpf_digits_idx
  on public.eva_auth_identities (cpf_digits)
  where cpf_digits is not null;
