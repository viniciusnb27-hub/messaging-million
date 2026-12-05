begin;

-- Additive governance layer for Lead Vault segment writes.  No campaign,
-- provider, queue, or recipient is created by this migration.
create table if not exists public.crm_campaign_segment_audit (
  id uuid primary key default gen_random_uuid(),
  segment_id uuid not null references public.crm_campaign_segments(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  actor_user_id uuid references auth.users(id) on delete set null,
  event_type text not null check (event_type in ('created', 'updated', 'deactivated')),
  filters jsonb not null default '{}'::jsonb check (jsonb_typeof(filters) = 'object'),
  external_effects boolean not null default false check (external_effects = false),
  created_at timestamptz not null default now()
);

create index if not exists crm_campaign_segment_audit_tenant_idx
  on public.crm_campaign_segment_audit (empresa_id, segment_id, created_at desc);

alter table public.crm_campaign_segment_audit enable row level security;
revoke all on public.crm_campaign_segment_audit from anon;
grant select on public.crm_campaign_segment_audit to authenticated;
grant all on public.crm_campaign_segment_audit to service_role;
drop policy if exists crm_campaign_segment_audit_read on public.crm_campaign_segment_audit;
create policy crm_campaign_segment_audit_read on public.crm_campaign_segment_audit
  for select to authenticated using (private.crm_can_access_empresa(empresa_id));

create or replace function private.crm_audit_lead_vault_segment()
returns trigger language plpgsql security definer set search_path = private, public, pg_temp as $$
begin
  insert into public.crm_campaign_segment_audit
    (segment_id, empresa_id, actor_user_id, event_type, filters, external_effects)
  values
    (new.id, new.empresa_id, auth.uid(),
     case when tg_op = 'INSERT' then 'created'
          when old.active and not new.active then 'deactivated'
          else 'updated' end,
     coalesce(new.filters, '{}'::jsonb), false);
  return new;
end;
$$;
revoke all on function private.crm_audit_lead_vault_segment() from public, anon, authenticated;
drop trigger if exists crm_campaign_segment_audit_trigger on public.crm_campaign_segments;
create trigger crm_campaign_segment_audit_trigger
  after insert or update of name, description, channel, filters, active
  on public.crm_campaign_segments
  for each row execute function private.crm_audit_lead_vault_segment();

commit;
