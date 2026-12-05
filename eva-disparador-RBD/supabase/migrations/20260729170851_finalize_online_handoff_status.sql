begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Keep routing metadata consistent after the online-only assignment trigger.
create or replace function private.finalize_online_campaign_handoff_status()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if new.routing_source is distinct from 'campaign_qualified_reply' then
    return new;
  end if;

  if new.assigned_seller_id is not null then
    new.lead_queue_id := null;
    new.routing_status := 'assigned';
    new.routing_due_at := null;
  elsif new.lead_queue_id is not null then
    new.routing_status := 'queued';
    new.routing_due_at := coalesce(new.routing_due_at, now() + interval '10 minutes');
  else
    new.routing_status := 'unrouted';
    new.routing_due_at := null;
  end if;
  return new;
end;
$$;

drop trigger if exists zz_finalize_online_campaign_handoff_status on public.crm_leads;
create trigger zz_finalize_online_campaign_handoff_status
before insert or update of assigned_seller_id, lead_queue_id, routing_source
on public.crm_leads
for each row execute function private.finalize_online_campaign_handoff_status();

revoke all on function private.finalize_online_campaign_handoff_status()
  from public, anon, authenticated;
grant execute on function private.finalize_online_campaign_handoff_status()
  to service_role;

commit;
