begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Restaura a visão consolidada da plataforma para os administradores
-- explicitamente autorizados. A autorização continua restrita à allowlist
-- private.crm_platform_viewers; não concede alteração de dados de outra conta.

create or replace function public.crm_platform_agents()
returns table (
  account_user_id uuid,
  account_name text,
  account_email text,
  account_active boolean,
  agent_id uuid,
  agent_name text,
  agent_type text,
  agent_status text,
  crm_enabled boolean,
  assigned_devices bigint,
  connected_devices bigint,
  conversations bigint,
  messages bigint,
  last_activity_at timestamptz
)
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_platform_agents(); $$;

revoke all on function public.crm_platform_agents() from public, anon;
grant execute on function public.crm_platform_agents() to authenticated;

drop policy if exists "Platform viewers can read chip warmups" on public.chip_warmups;
create policy "Platform viewers can read chip warmups"
on public.chip_warmups
for select
to authenticated
using ((select private.crm_can_view_all_accounts()));

commit;
