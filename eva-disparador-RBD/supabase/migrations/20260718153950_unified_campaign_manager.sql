begin;

-- Depends on 20260718153612_crm_lead_master_multitenant.sql.
create table if not exists public.crm_campaign_segments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 2 and 160),
  description text,
  channel text not null check (channel in ('whatsapp', 'email', 'both')),
  filters jsonb not null default '{}'::jsonb check (jsonb_typeof(filters) = 'object'),
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, name)
);
create table if not exists public.crm_campaign_snapshots (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  segment_id uuid references public.crm_campaign_segments(id) on delete set null,
  campaign_kind text not null check (campaign_kind in ('whatsapp', 'email')),
  campaign_id uuid not null,
  captured_by uuid references auth.users(id) on delete set null,
  captured_at timestamptz not null default now(),
  filters jsonb not null default '{}'::jsonb check (jsonb_typeof(filters) = 'object'),
  recipient_count integer not null default 0 check (recipient_count >= 0),
  unique (empresa_id, campaign_kind, campaign_id)
);
create table if not exists public.crm_campaign_snapshot_recipients (
  id uuid primary key default gen_random_uuid(),
  snapshot_id uuid not null references public.crm_campaign_snapshots(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  channel text not null check (channel in ('whatsapp', 'email')),
  destination text not null check (char_length(btrim(destination)) between 2 and 320),
  eligible_at timestamptz not null default now(),
  suppressed_at timestamptz,
  suppression_reason text,
  created_at timestamptz not null default now(),
  unique (snapshot_id, lead_id, channel)
);
create table if not exists public.crm_campaign_approvals (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_kind text not null check (campaign_kind in ('whatsapp', 'email')),
  campaign_id uuid not null,
  status text not null default 'requested' check (status in ('requested', 'approved', 'rejected', 'revoked')),
  requested_by uuid references auth.users(id) on delete set null,
  reviewed_by uuid references auth.users(id) on delete set null,
  requested_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, campaign_kind, campaign_id)
);
create table if not exists public.crm_campaign_delivery_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_kind text not null check (campaign_kind in ('whatsapp', 'email')),
  campaign_id uuid not null,
  lead_id uuid references public.crm_leads(id) on delete set null,
  snapshot_recipient_id uuid references public.crm_campaign_snapshot_recipients(id) on delete set null,
  channel text not null check (channel in ('whatsapp', 'email')),
  event_type text not null check (event_type in ('queued', 'sent', 'accepted', 'delivered', 'failed', 'bounced', 'complained', 'replied', 'clicked', 'suppressed', 'cancelled')),
  occurred_at timestamptz not null default now(),
  detail jsonb not null default '{}'::jsonb check (jsonb_typeof(detail) = 'object'),
  source_event_key text,
  created_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, campaign_kind, campaign_id, source_event_key)
);

alter table public.blast_campaigns
  add column if not exists empresa_id uuid references public.crm_empresas(id) on delete restrict,
  add column if not exists channel text not null default 'whatsapp' check (channel = 'whatsapp'),
  add column if not exists segment_id uuid references public.crm_campaign_segments(id) on delete set null,
  add column if not exists snapshot_id uuid references public.crm_campaign_snapshots(id) on delete set null,
  add column if not exists approval_status text not null default 'draft' check (approval_status in ('draft', 'requested', 'approved', 'rejected', 'revoked')),
  add column if not exists approval_requested_at timestamptz,
  add column if not exists approved_at timestamptz,
  add column if not exists approved_by uuid references auth.users(id) on delete set null,
  add column if not exists attribution_stage_id uuid references public.pipeline_stages(id) on delete set null;
alter table public.email_campaigns
  add column if not exists empresa_id uuid references public.crm_empresas(id) on delete restrict,
  add column if not exists channel text not null default 'email' check (channel = 'email'),
  add column if not exists segment_id uuid references public.crm_campaign_segments(id) on delete set null,
  add column if not exists snapshot_id uuid references public.crm_campaign_snapshots(id) on delete set null,
  add column if not exists approval_status text not null default 'draft' check (approval_status in ('draft', 'requested', 'approved', 'rejected', 'revoked')),
  add column if not exists approval_requested_at timestamptz,
  add column if not exists approved_at timestamptz,
  add column if not exists approved_by uuid references auth.users(id) on delete set null,
  add column if not exists attribution_stage_id uuid references public.pipeline_stages(id) on delete set null;
alter table public.blast_contacts add column if not exists lead_id uuid references public.crm_leads(id) on delete set null, add column if not exists snapshot_recipient_id uuid references public.crm_campaign_snapshot_recipients(id) on delete set null;
alter table public.email_campaign_recipients add column if not exists lead_id uuid references public.crm_leads(id) on delete set null, add column if not exists snapshot_recipient_id uuid references public.crm_campaign_snapshot_recipients(id) on delete set null;

do $$ declare v_empresa_id uuid; begin
  select id into v_empresa_id from public.crm_empresas where slug = 'yatta-comercial';
  update public.blast_campaigns set empresa_id = v_empresa_id where empresa_id is null;
  update public.email_campaigns set empresa_id = v_empresa_id where empresa_id is null;
  update public.blast_campaigns set approval_status = case when status = 'running' then 'approved' else 'draft' end where approval_status = 'draft';
  update public.email_campaigns set approval_status = case when status = 'running' then 'approved' else 'draft' end where approval_status = 'draft';
end $$;
alter table public.blast_campaigns alter column empresa_id set not null;
alter table public.email_campaigns alter column empresa_id set not null;

create index if not exists blast_campaigns_empresa_created_idx on public.blast_campaigns (empresa_id, created_at desc);
create index if not exists email_campaigns_empresa_created_idx on public.email_campaigns (empresa_id, created_at desc);
create index if not exists blast_contacts_lead_idx on public.blast_contacts (lead_id) where lead_id is not null;
create index if not exists email_campaign_recipients_lead_idx on public.email_campaign_recipients (lead_id) where lead_id is not null;
create index if not exists crm_campaign_segments_empresa_active_idx on public.crm_campaign_segments (empresa_id, active, updated_at desc);
create index if not exists crm_campaign_snapshots_campaign_idx on public.crm_campaign_snapshots (empresa_id, campaign_kind, campaign_id);
create index if not exists crm_campaign_snapshot_recipients_lookup_idx on public.crm_campaign_snapshot_recipients (empresa_id, lead_id, channel);
create index if not exists crm_campaign_delivery_events_campaign_idx on public.crm_campaign_delivery_events (empresa_id, campaign_kind, campaign_id, occurred_at desc);

create or replace function private.crm_can_approve_campaign(p_empresa_id uuid) returns boolean language sql stable security definer set search_path = public, private as $$
  select auth.uid() is not null and exists (select 1 from public.crm_empresa_members member where member.empresa_id = p_empresa_id and member.user_id = auth.uid() and member.active and member.role in ('admin', 'campaign_approver'))
$$;
revoke all on function private.crm_can_approve_campaign(uuid) from public, anon;
grant execute on function private.crm_can_approve_campaign(uuid) to authenticated, service_role;

create or replace function private.crm_assign_campaign_empresa() returns trigger language plpgsql security definer set search_path = public, private as $$
declare v_empresa_id uuid;
begin
  if new.empresa_id is not null then return new; end if;
  select member.empresa_id into v_empresa_id from public.crm_empresa_members member where member.user_id = new.user_id and member.active order by member.empresa_id limit 1;
  if v_empresa_id is null then raise exception 'A empresa deve ser informada para a campanha'; end if;
  if (select count(*) from public.crm_empresa_members member where member.user_id = new.user_id and member.active) > 1 then raise exception 'Selecione a empresa para criar a campanha'; end if;
  new.empresa_id := v_empresa_id; return new;
end $$;
revoke all on function private.crm_assign_campaign_empresa() from public, anon, authenticated;
drop trigger if exists crm_assign_blast_campaign_empresa on public.blast_campaigns;
create trigger crm_assign_blast_campaign_empresa before insert on public.blast_campaigns for each row execute function private.crm_assign_campaign_empresa();
drop trigger if exists crm_assign_email_campaign_empresa on public.email_campaigns;
create trigger crm_assign_email_campaign_empresa before insert on public.email_campaigns for each row execute function private.crm_assign_campaign_empresa();

alter table public.crm_campaign_segments enable row level security;
alter table public.crm_campaign_snapshots enable row level security;
alter table public.crm_campaign_snapshot_recipients enable row level security;
alter table public.crm_campaign_approvals enable row level security;
alter table public.crm_campaign_delivery_events enable row level security;
revoke all on public.crm_campaign_segments, public.crm_campaign_snapshots, public.crm_campaign_snapshot_recipients, public.crm_campaign_approvals, public.crm_campaign_delivery_events from anon;
grant select on public.crm_campaign_segments, public.crm_campaign_snapshots, public.crm_campaign_snapshot_recipients, public.crm_campaign_approvals, public.crm_campaign_delivery_events to authenticated;
grant insert, update, delete on public.crm_campaign_segments to authenticated;
grant all on public.crm_campaign_segments, public.crm_campaign_snapshots, public.crm_campaign_snapshot_recipients, public.crm_campaign_approvals, public.crm_campaign_delivery_events to service_role;
create policy crm_campaign_segments_read on public.crm_campaign_segments for select to authenticated using (private.crm_can_access_empresa(empresa_id));
create policy crm_campaign_segments_manage on public.crm_campaign_segments for all to authenticated using (private.crm_can_manage_empresa(empresa_id)) with check (private.crm_can_manage_empresa(empresa_id));
create policy crm_campaign_snapshots_read on public.crm_campaign_snapshots for select to authenticated using (private.crm_can_access_empresa(empresa_id));
create policy crm_campaign_snapshot_recipients_read on public.crm_campaign_snapshot_recipients for select to authenticated using (private.crm_can_access_empresa(empresa_id));
create policy crm_campaign_approvals_read on public.crm_campaign_approvals for select to authenticated using (private.crm_can_access_empresa(empresa_id));
create policy crm_campaign_delivery_events_read on public.crm_campaign_delivery_events for select to authenticated using (private.crm_can_access_empresa(empresa_id));
drop policy if exists crm_blast_campaign_tenant_isolation on public.blast_campaigns;
create policy crm_blast_campaign_tenant_isolation on public.blast_campaigns as restrictive for all to authenticated using (private.crm_can_access_empresa(empresa_id)) with check (private.crm_can_access_empresa(empresa_id));
drop policy if exists crm_email_campaign_tenant_isolation on public.email_campaigns;
create policy crm_email_campaign_tenant_isolation on public.email_campaigns as restrictive for all to authenticated using (private.crm_can_access_empresa(empresa_id)) with check (private.crm_can_access_empresa(empresa_id));

create or replace function public.start_blast_campaign(p_campaign_id uuid) returns public.blast_campaigns language plpgsql security definer set search_path = public, private as $$
declare campaign_row public.blast_campaigns;
begin
  select * into campaign_row from public.blast_campaigns where id = p_campaign_id for update;
  if campaign_row.id is null or campaign_row.user_id <> (select auth.uid()) then raise exception 'Campaign not found'; end if;
  if campaign_row.approval_status <> 'approved' then raise exception 'Campaign approval is required before sending'; end if;
  if campaign_row.status = 'completed' then raise exception 'Completed campaigns cannot be restarted'; end if;
  if campaign_row.error_message like 'Cancelamento em andamento%' then raise exception 'Campaign cancellation is still in progress'; end if;
  if exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id and status = 'delivery_unknown') then raise exception 'Resolve unknown deliveries before restarting the campaign'; end if;
  with ordered_contacts as (select contact.id, row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position from public.blast_contacts contact where contact.campaign_id = p_campaign_id and contact.status = 'pending')
  update public.blast_contacts contact set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now())) + make_interval(secs => ordered_contacts.position::integer * greatest(campaign_row.interval_seconds, 5)), claimed_at = null, claim_token = null, error_message = null from ordered_contacts where contact.id = ordered_contacts.id;
  update public.blast_campaigns set status = 'running', started_at = coalesce(started_at, now()), completed_at = null, error_message = null where id = p_campaign_id returning * into campaign_row;
  return campaign_row;
end $$;
revoke all on function public.start_blast_campaign(uuid) from public, anon;
grant execute on function public.start_blast_campaign(uuid) to authenticated;

create or replace function public.start_email_campaign(p_campaign_id uuid) returns public.email_campaigns language plpgsql security definer set search_path = '' as $$
declare campaign_row public.email_campaigns;
begin
  select * into campaign_row from public.email_campaigns where id = p_campaign_id for update;
  if campaign_row.id is null or campaign_row.user_id <> (select auth.uid()) then raise exception 'email campaign not found' using errcode = 'P0002'; end if;
  if campaign_row.approval_status <> 'approved' then raise exception 'Campaign approval is required before sending' using errcode = '42501'; end if;
  if campaign_row.status in ('completed', 'cancelled') then raise exception 'email campaign cannot be restarted' using errcode = '22023'; end if;
  update public.email_campaign_recipients recipient set status = 'suppressed' where recipient.campaign_id = campaign_row.id and (exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) or (campaign_row.category = 'marketing' and (recipient.consented_at is null or recipient.consent_source is null or exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email) or not exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))));
  insert into public.email_delivery_outbox (user_id, campaign_id, recipient_id, category, recipient_email, idempotency_key, next_attempt_at)
  select campaign_row.user_id, campaign_row.id, recipient.id, campaign_row.category, recipient.email, 'email:' || campaign_row.id::text || ':' || recipient.id::text, greatest(now(), coalesce(campaign_row.scheduled_at, now())) from public.email_campaign_recipients recipient where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and not exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) and (campaign_row.category = 'transactional' or (recipient.consented_at is not null and recipient.consent_source is not null and not exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email) and exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))) on conflict (campaign_id, recipient_id) do nothing;
  with ordered as (select outbox.id, row_number() over (order by recipient.created_at, recipient.id) - 1 as position from public.email_delivery_outbox outbox join public.email_campaign_recipients recipient on recipient.id = outbox.recipient_id where outbox.campaign_id = campaign_row.id and outbox.status = 'pending') update public.email_delivery_outbox outbox set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now())) + ((ordered.position::numeric * 60) / campaign_row.rate_per_minute) * interval '1 second' from ordered where outbox.id = ordered.id;
  update public.email_campaign_recipients recipient set status = 'queued' where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and exists (select 1 from public.email_delivery_outbox outbox where outbox.recipient_id = recipient.id);
  update public.email_campaigns set status = 'running', started_at = coalesce(started_at, now()), completed_at = null, error_message = case when not exists (select 1 from public.email_delivery_outbox outbox where outbox.campaign_id = campaign_row.id and outbox.status in ('pending', 'sending')) then 'Nenhum destinatário elegível está disponível para esta campanha.' else null end where id = campaign_row.id returning * into campaign_row;
  if campaign_row.error_message is not null then update public.email_campaigns set status = 'paused' where id = campaign_row.id returning * into campaign_row; end if;
  return campaign_row;
end $$;
revoke all on function public.start_email_campaign(uuid) from public, anon;
grant execute on function public.start_email_campaign(uuid) to authenticated;

create or replace function public.request_campaign_approval(p_campaign_kind text, p_campaign_id uuid)
returns void language plpgsql security definer set search_path = public, private as $$
declare v_empresa_id uuid; v_user_id uuid;
begin
  if p_campaign_kind not in ('whatsapp', 'email') then raise exception 'Invalid campaign kind'; end if;
  if p_campaign_kind = 'whatsapp' then
    select empresa_id, user_id into v_empresa_id, v_user_id from public.blast_campaigns where id = p_campaign_id for update;
    if v_empresa_id is null or v_user_id <> auth.uid() then raise exception 'Campaign not found'; end if;
    update public.blast_campaigns set approval_status = 'requested', approval_requested_at = now(), approved_at = null, approved_by = null where id = p_campaign_id;
  else
    select empresa_id, user_id into v_empresa_id, v_user_id from public.email_campaigns where id = p_campaign_id for update;
    if v_empresa_id is null or v_user_id <> auth.uid() then raise exception 'Campaign not found'; end if;
    update public.email_campaigns set approval_status = 'requested', approval_requested_at = now(), approved_at = null, approved_by = null where id = p_campaign_id;
  end if;
  insert into public.crm_campaign_approvals (empresa_id, campaign_kind, campaign_id, status, requested_by, requested_at)
  values (v_empresa_id, p_campaign_kind, p_campaign_id, 'requested', auth.uid(), now())
  on conflict (empresa_id, campaign_kind, campaign_id) do update set status = 'requested', requested_by = excluded.requested_by, requested_at = excluded.requested_at, reviewed_by = null, reviewed_at = null, reason = null, updated_at = now();
end $$;
revoke all on function public.request_campaign_approval(text, uuid) from public, anon;
grant execute on function public.request_campaign_approval(text, uuid) to authenticated;

create or replace function public.review_campaign_approval(p_campaign_kind text, p_campaign_id uuid, p_decision text, p_reason text default null)
returns void language plpgsql security definer set search_path = public, private as $$
declare v_empresa_id uuid; v_status text;
begin
  if p_campaign_kind not in ('whatsapp', 'email') or p_decision not in ('approved', 'rejected', 'revoked') then raise exception 'Invalid approval decision'; end if;
  if p_campaign_kind = 'whatsapp' then select empresa_id into v_empresa_id from public.blast_campaigns where id = p_campaign_id for update;
  else select empresa_id into v_empresa_id from public.email_campaigns where id = p_campaign_id for update; end if;
  if v_empresa_id is null or not private.crm_can_approve_campaign(v_empresa_id) then raise exception 'Campaign approval is not allowed'; end if;
  if p_campaign_kind = 'whatsapp' then update public.blast_campaigns set approval_status = p_decision, approved_at = case when p_decision = 'approved' then now() else null end, approved_by = case when p_decision = 'approved' then auth.uid() else null end where id = p_campaign_id;
  else update public.email_campaigns set approval_status = p_decision, approved_at = case when p_decision = 'approved' then now() else null end, approved_by = case when p_decision = 'approved' then auth.uid() else null end where id = p_campaign_id; end if;
  insert into public.crm_campaign_approvals (empresa_id, campaign_kind, campaign_id, status, reviewed_by, reviewed_at, reason)
  values (v_empresa_id, p_campaign_kind, p_campaign_id, p_decision, auth.uid(), now(), nullif(btrim(p_reason), ''))
  on conflict (empresa_id, campaign_kind, campaign_id) do update set status = excluded.status, reviewed_by = excluded.reviewed_by, reviewed_at = excluded.reviewed_at, reason = excluded.reason, updated_at = now();
end $$;
revoke all on function public.review_campaign_approval(text, uuid, text, text) from public, anon;
grant execute on function public.review_campaign_approval(text, uuid, text, text) to authenticated;

create or replace function public.claim_blast_contacts(p_campaign_id uuid, p_limit integer, p_worker_id uuid) returns setof public.blast_contacts language plpgsql security definer set search_path = public, private as $$
begin
  if p_limit < 1 or p_limit > 50 then raise exception 'Invalid claim limit'; end if;
  return query with candidates as (
    select contact.id from public.blast_contacts contact join public.blast_campaigns campaign on campaign.id = contact.campaign_id where campaign.id = p_campaign_id and campaign.status = 'running' and campaign.approval_status = 'approved' and ((contact.status = 'pending' and coalesce(contact.next_attempt_at, now()) <= now()) or (contact.status = 'processing' and contact.claimed_at < now() - interval '10 minutes')) and not exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign.empresa_id and suppression.active and suppression.channel in ('all', 'whatsapp') and (suppression.lead_id = contact.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'phone' and identity_row.canonical_value = regexp_replace(contact.phone, '\\D', '', 'g')))) order by coalesce(contact.next_attempt_at, contact.claimed_at, campaign.created_at), contact.id for update of contact skip locked limit p_limit
  ) update public.blast_contacts contact set status = 'processing', claimed_at = now(), claim_token = p_worker_id, attempt_count = contact.attempt_count + 1, last_attempt_at = now(), error_message = null from candidates where contact.id = candidates.id returning contact.*;
end $$;
revoke all on function public.claim_blast_contacts(uuid, integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_blast_contacts(uuid, integer, uuid) to service_role;

create or replace function private.crm_campaign_record_delivery_event() returns trigger language plpgsql security definer set search_path = public, private as $$
declare v_empresa uuid; v_kind text; v_campaign uuid; v_lead uuid; v_snapshot uuid; v_channel text; v_status text;
begin
  if tg_table_name = 'blast_contacts' then select empresa_id into v_empresa from public.blast_campaigns where id = new.campaign_id; v_kind := 'whatsapp'; v_campaign := new.campaign_id; v_lead := new.lead_id; v_snapshot := new.snapshot_recipient_id; v_channel := 'whatsapp'; v_status := new.status::text;
  else select empresa_id into v_empresa from public.email_campaigns where id = new.campaign_id; v_kind := 'email'; v_campaign := new.campaign_id; v_lead := new.lead_id; v_snapshot := new.snapshot_recipient_id; v_channel := 'email'; v_status := new.status; end if;
  if tg_op = 'UPDATE' and old.status is not distinct from new.status then return new; end if;
  if v_status not in ('queued','sent','accepted','delivered','failed','bounced','complained','replied','suppressed','cancelled') then return new; end if;
  insert into public.crm_campaign_delivery_events (empresa_id, campaign_kind, campaign_id, lead_id, snapshot_recipient_id, channel, event_type, source_event_key) values (v_empresa, v_kind, v_campaign, v_lead, v_snapshot, v_channel, v_status, tg_table_name || ':' || new.id::text || ':' || v_status) on conflict do nothing;
  return new;
end $$;
revoke all on function private.crm_campaign_record_delivery_event() from public, anon, authenticated;
drop trigger if exists crm_blast_contact_delivery_event on public.blast_contacts;
create trigger crm_blast_contact_delivery_event after insert or update of status on public.blast_contacts for each row execute function private.crm_campaign_record_delivery_event();
drop trigger if exists crm_email_recipient_delivery_event on public.email_campaign_recipients;
create trigger crm_email_recipient_delivery_event after insert or update of status on public.email_campaign_recipients for each row execute function private.crm_campaign_record_delivery_event();
drop trigger if exists update_crm_campaign_segments_updated_at on public.crm_campaign_segments;
create trigger update_crm_campaign_segments_updated_at before update on public.crm_campaign_segments for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_campaign_approvals_updated_at on public.crm_campaign_approvals;
create trigger update_crm_campaign_approvals_updated_at before update on public.crm_campaign_approvals for each row execute function public.update_updated_at_column();
commit;
