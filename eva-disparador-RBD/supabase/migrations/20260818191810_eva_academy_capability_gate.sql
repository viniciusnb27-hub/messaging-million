-- Academy certifications extend the EVA OS capability helper used by the new
-- operating domains. Supabase Auth remains the identity authority.
begin;

create or replace function private.eva_has_capability(
  p_empresa_id uuid,
  p_capability text,
  p_user_id uuid default auth.uid()
) returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select
    auth.role() = 'service_role'
    or (
      private.eva_is_member(p_empresa_id,p_user_id)
      and (
        '*' = any(private.eva_effective_capabilities(p_empresa_id,p_user_id))
        or p_capability = any(private.eva_effective_capabilities(p_empresa_id,p_user_id))
        or exists(
          select 1
          from public.eva_academy_certifications c
          where c.empresa_id=p_empresa_id
            and c.user_id=p_user_id
            and c.status='ACTIVE'
            and c.grants_capability=p_capability
            and (c.expires_at is null or c.expires_at>=now())
        )
      )
    );
$$;

revoke all on function private.eva_has_capability(uuid,text,uuid) from public,anon;
grant execute on function private.eva_has_capability(uuid,text,uuid) to authenticated;

create or replace function public.eva_academy_effective_capabilities(p_empresa_id uuid)
returns text[]
language sql
stable
security definer
set search_path=pg_catalog,public,private
as $$
  select array(
    select distinct cap
    from (
      select unnest(private.eva_effective_capabilities(p_empresa_id,auth.uid())) as cap
      union all
      select c.grants_capability
      from public.eva_academy_certifications c
      where c.empresa_id=p_empresa_id and c.user_id=auth.uid() and c.status='ACTIVE'
        and c.grants_capability is not null and (c.expires_at is null or c.expires_at>=now())
    ) x
    where cap is not null
    order by cap
  );
$$;

revoke all on function public.eva_academy_effective_capabilities(uuid) from public,anon;
grant execute on function public.eva_academy_effective_capabilities(uuid) to authenticated;

commit;
