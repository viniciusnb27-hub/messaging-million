-- Explicit product decision (2026-09-07): a qualified WhatsApp campaign
-- creator may approve the campaign they own. E-mail remains maker-checker.
-- The canonical approval record, active membership, role, external-effect,
-- destination, consent, claim and provider-receipt gates stay authoritative.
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
     or private.crm_can_approve_campaign(v_empresa_id) is not true
     or (p_campaign_kind = 'email' and v_owner_id is not distinct from auth.uid()) then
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

revoke all on function public.review_campaign_approval(text, uuid, text, text) from public, anon;
grant execute on function public.review_campaign_approval(text, uuid, text, text) to authenticated;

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
  if p_campaign_kind = 'email' and v_reviewer_id = v_owner_id then
    return jsonb_build_object('allowed', false, 'reason', 'self_approval');
  end if;
  if not exists (
    select 1 from public.crm_empresa_members member
    where member.empresa_id = v_empresa_id and member.user_id = v_reviewer_id
      and member.active and member.role in ('admin', 'campaign_approver')
  ) then return jsonb_build_object('allowed', false, 'reason', 'reviewer_membership_inactive'); end if;

  return jsonb_build_object('allowed', true);
end;
$$;

revoke all on function private.eva_campaign_dispatch_ready(text, uuid) from public, anon, authenticated, service_role;
commit;
