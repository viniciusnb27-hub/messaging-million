-- Explicit product decision (2026-09-07): qualified campaign creators may
-- approve either channel they own. EVA's operator attestation treats every
-- contact endpoint that enters CRM as campaign-consented by default. A
-- recorded opt-out or active suppression remains authoritative and is never
-- converted back to opted_in by this migration or its triggers.
begin;

create or replace function public.review_campaign_approval(
  p_campaign_kind text,
  p_campaign_id uuid,
  p_decision text,
  p_reason text default null
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresa_id uuid;
  v_owner_id uuid;
  v_prior_status text;
begin
  if p_campaign_kind not in ('whatsapp', 'email')
     or p_decision not in ('approved', 'rejected', 'revoked') then
    raise exception 'Invalid campaign kind or decision' using errcode = '22023';
  end if;

  if p_campaign_kind = 'whatsapp' then
    select empresa_id, user_id into v_empresa_id, v_owner_id
      from public.blast_campaigns where id = p_campaign_id for update;
  else
    select empresa_id, user_id into v_empresa_id, v_owner_id
      from public.email_campaigns where id = p_campaign_id for update;
  end if;

  if v_empresa_id is null
     or private.crm_can_approve_campaign(v_empresa_id) is not true then
    raise exception 'Campaign approval is not allowed' using errcode = '42501';
  end if;

  select status into v_prior_status
    from public.crm_campaign_approvals
    where empresa_id = v_empresa_id and campaign_kind = p_campaign_kind and campaign_id = p_campaign_id
    for update;

  if v_prior_status is null
     or (p_decision = 'revoked' and v_prior_status <> 'approved')
     or (p_decision in ('approved', 'rejected') and v_prior_status <> 'requested') then
    raise exception 'Campaign approval requires its current workflow state' using errcode = '42501';
  end if;

  perform set_config('eva.campaign_approval_write', 'review', true);
  if p_campaign_kind = 'whatsapp' then
    update public.blast_campaigns
      set approval_status = p_decision,
          approved_at = case when p_decision = 'approved' then now() else null end,
          approved_by = case when p_decision = 'approved' then auth.uid() else null end
      where id = p_campaign_id;
  else
    update public.email_campaigns
      set approval_status = p_decision,
          approved_at = case when p_decision = 'approved' then now() else null end,
          approved_by = case when p_decision = 'approved' then auth.uid() else null end
      where id = p_campaign_id;
  end if;

  update public.crm_campaign_approvals
    set status = p_decision, reviewed_by = auth.uid(), reviewed_at = now(),
        reason = nullif(btrim(p_reason), ''), updated_at = now()
    where empresa_id = v_empresa_id and campaign_kind = p_campaign_kind and campaign_id = p_campaign_id;
end;
$$;

create or replace function private.eva_campaign_dispatch_ready(
  p_campaign_kind text,
  p_campaign_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresa_id uuid;
  v_owner_id uuid;
  v_status text;
  v_reviewer_id uuid;
  v_effect text;
begin
  if p_campaign_kind = 'whatsapp' then
    select empresa_id, user_id, status::text into v_empresa_id, v_owner_id, v_status
      from public.blast_campaigns where id = p_campaign_id;
    v_effect := 'whatsapp';
  elsif p_campaign_kind = 'email' then
    select empresa_id, user_id, status::text into v_empresa_id, v_owner_id, v_status
      from public.email_campaigns where id = p_campaign_id;
    v_effect := 'email';
  else
    return jsonb_build_object('allowed', false, 'reason', 'invalid_campaign_kind');
  end if;

  if v_empresa_id is null then return jsonb_build_object('allowed', false, 'reason', 'campaign_missing'); end if;
  if v_status is distinct from 'running' then return jsonb_build_object('allowed', false, 'reason', 'campaign_not_running'); end if;
  if private.eva_external_effect_allowed_internal(v_effect, v_empresa_id) is not true then
    return jsonb_build_object('allowed', false, 'reason', 'external_effect_disabled');
  end if;
  if not exists (
    select 1 from public.crm_empresa_members member
    where member.empresa_id = v_empresa_id and member.user_id = v_owner_id and member.active
  ) then return jsonb_build_object('allowed', false, 'reason', 'owner_membership_inactive'); end if;

  select approval.reviewed_by into v_reviewer_id
    from public.crm_campaign_approvals approval
    where approval.empresa_id = v_empresa_id and approval.campaign_kind = p_campaign_kind
      and approval.campaign_id = p_campaign_id and approval.status = 'approved';
  if v_reviewer_id is null then return jsonb_build_object('allowed', false, 'reason', 'approval_not_current'); end if;
  if not exists (
    select 1 from public.crm_empresa_members member
    where member.empresa_id = v_empresa_id and member.user_id = v_reviewer_id
      and member.active and member.role in ('admin', 'campaign_approver')
  ) then return jsonb_build_object('allowed', false, 'reason', 'reviewer_membership_inactive'); end if;

  return jsonb_build_object('allowed', true);
end;
$$;

create or replace function private.eva_enforce_campaign_consent_precedence()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_destination_hash text;
begin
  if tg_op = 'UPDATE' and old.preference = 'opted_out' and new.preference <> 'opted_out' then
    new.preference := old.preference;
    new.legal_basis := old.legal_basis;
    new.source := old.source;
    new.captured_at := old.captured_at;
    return new;
  end if;

  if new.channel = 'whatsapp' then
    begin
      select private.eva_whatsapp_destination_hash(lead.contact_number)
        into v_destination_hash
      from public.crm_leads lead
      where lead.id = new.lead_id
        and lead.empresa_id = new.empresa_id;
    exception when sqlstate '22023' then
      v_destination_hash := null;
    end;
  end if;

  if exists (
    select 1
    from public.crm_contact_suppressions suppression
    where suppression.empresa_id = new.empresa_id
      and suppression.active
      and suppression.channel in ('all', new.channel)
      and (
        suppression.lead_id = new.lead_id
        or (
          new.channel = 'whatsapp'
          and v_destination_hash is not null
          and suppression.destination_hash = v_destination_hash
        )
      )
  ) then
    new.preference := 'opted_out';
    return new;
  end if;

  if new.preference <> 'opted_out' then
    new.preference := 'opted_in';
    new.legal_basis := 'consent';
    new.source := 'operator_attestation_eva_ingress_20260907';
    new.captured_at := coalesce(new.captured_at, now());
  end if;
  return new;
end;
$$;

drop trigger if exists eva_enforce_campaign_consent_precedence on public.crm_contact_preferences;
create trigger eva_enforce_campaign_consent_precedence
before insert or update on public.crm_contact_preferences
for each row execute function private.eva_enforce_campaign_consent_precedence();

create or replace function private.eva_default_campaign_consent_for_lead()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if nullif(btrim(coalesce(new.contact_number, '')), '') is not null then
    insert into public.crm_contact_preferences (empresa_id, lead_id, channel, preference, legal_basis, source)
    values (new.empresa_id, new.id, 'whatsapp', 'opted_in', 'consent', 'operator_attestation_eva_ingress_20260907')
    on conflict (empresa_id, lead_id, channel) do update
      set preference = excluded.preference,
          legal_basis = excluded.legal_basis,
          source = excluded.source,
          updated_at = now();
  end if;
  if nullif(btrim(coalesce(new.primary_email, '')), '') is not null then
    insert into public.crm_contact_preferences (empresa_id, lead_id, channel, preference, legal_basis, source)
    values (new.empresa_id, new.id, 'email', 'opted_in', 'consent', 'operator_attestation_eva_ingress_20260907')
    on conflict (empresa_id, lead_id, channel) do update
      set preference = excluded.preference,
          legal_basis = excluded.legal_basis,
          source = excluded.source,
          updated_at = now();
  end if;
  return new;
end;
$$;

drop trigger if exists eva_default_campaign_consent_for_lead on public.crm_leads;
create trigger eva_default_campaign_consent_for_lead
after insert or update of contact_number, primary_email on public.crm_leads
for each row execute function private.eva_default_campaign_consent_for_lead();

with lead_channels as (
  select lead.empresa_id, lead.id as lead_id, 'whatsapp'::text as channel
  from public.crm_leads lead
  where nullif(btrim(coalesce(lead.contact_number, '')), '') is not null
  union all
  select lead.empresa_id, lead.id as lead_id, 'email'::text as channel
  from public.crm_leads lead
  where nullif(btrim(coalesce(lead.primary_email, '')), '') is not null
)
insert into public.crm_contact_preferences (empresa_id, lead_id, channel, preference, legal_basis, source)
select candidate.empresa_id, candidate.lead_id, candidate.channel,
       'opted_in', 'consent', 'operator_attestation_eva_ingress_20260907'
from lead_channels candidate
on conflict (empresa_id, lead_id, channel) do update
  set preference = excluded.preference,
      legal_basis = excluded.legal_basis,
      source = excluded.source,
      updated_at = now();

revoke all on function public.review_campaign_approval(text, uuid, text, text) from public, anon;
grant execute on function public.review_campaign_approval(text, uuid, text, text) to authenticated;
revoke all on function private.eva_campaign_dispatch_ready(text, uuid) from public, anon, authenticated, service_role;
revoke all on function private.eva_enforce_campaign_consent_precedence() from public, anon, authenticated, service_role;
revoke all on function private.eva_default_campaign_consent_for_lead() from public, anon, authenticated, service_role;
commit;
