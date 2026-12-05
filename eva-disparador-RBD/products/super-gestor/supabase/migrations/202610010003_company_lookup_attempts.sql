begin;

-- Store only non-sensitive request metadata so the server-side CNPJ lookup
-- boundary can apply a persistent per-user rate limit without retaining CNPJs.
create table if not exists public.company_lookup_attempts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete cascade,
  actor_id uuid not null,
  attempted_at timestamptz not null default now()
);

create index if not exists company_lookup_attempts_actor_time_idx
  on public.company_lookup_attempts (organization_id, actor_id, attempted_at desc);

alter table public.company_lookup_attempts enable row level security;
revoke all on public.company_lookup_attempts from public, anon, authenticated;
grant select, insert on public.company_lookup_attempts to service_role;

create or replace function public.consume_company_lookup_rate_limit(
  target_organization_id uuid,
  target_actor_id uuid,
  max_attempts integer default 12,
  window_seconds integer default 900
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_limit integer := greatest(1, least(coalesce(max_attempts, 12), 100));
  v_window interval := make_interval(secs => greatest(60, least(coalesce(window_seconds, 900), 86400)));
begin
  if target_organization_id is null or target_actor_id is null then
    raise exception 'company_lookup_rate_limit_actor_required';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(
    target_organization_id::text || ':' || target_actor_id::text,
    0
  ));
  delete from public.company_lookup_attempts
  where organization_id = target_organization_id
    and actor_id = target_actor_id
    and attempted_at < now() - interval '24 hours';

  if (
    select count(*)
    from public.company_lookup_attempts
    where organization_id = target_organization_id
      and actor_id = target_actor_id
      and attempted_at >= now() - v_window
  ) >= v_limit then
    return false;
  end if;

  insert into public.company_lookup_attempts (organization_id, actor_id)
  values (target_organization_id, target_actor_id);
  return true;
end;
$$;

revoke all on function public.consume_company_lookup_rate_limit(uuid, uuid, integer, integer)
  from public, anon, authenticated;
grant execute on function public.consume_company_lookup_rate_limit(uuid, uuid, integer, integer)
  to service_role;

commit;
