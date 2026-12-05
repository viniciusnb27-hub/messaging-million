-- Final lifecycle hardening for Agent Factory and Workflow Studio.
begin;

create or replace function private.eva_block_immutable_version_mutation()
returns trigger
language plpgsql
set search_path=pg_catalog,public,private
as $$
begin
  if tg_op='DELETE' then
    if old.immutable then
      raise exception 'Referenced workflow version cannot be hard-deleted' using errcode='42501';
    end if;
    return old;
  end if;

  if old.immutable and (
    new.definition is distinct from old.definition
    or new.content_hash is distinct from old.content_hash
    or new.workflow_id is distinct from old.workflow_id
    or new.version is distinct from old.version
  ) then
    raise exception 'Immutable workflow content; create a new version' using errcode='42501';
  end if;
  return new;
end;
$$;

-- NULL product is the consolidated scope, so it also needs a single active
-- customer-facing authority.
drop index if exists public.eva_agent_one_customer_facing_active_idx;
create unique index eva_agent_one_customer_facing_active_idx
  on public.eva_agent_versions(
    empresa_id,
    coalesce(product_id,'00000000-0000-0000-0000-000000000000'::uuid)
  )
  where customer_facing and lifecycle_status='ACTIVE';

commit;
