begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- RLS policies invoke this helper as authenticated. Keep the helper executable
-- but bind an interactive lookup to the caller's own identity.
create or replace function private.crm_agent_company_access(
  p_empresa_id uuid,
  p_user_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_empresa_id is not null
    and private.eva_profile_is_active(p_user_id)
    and (
      p_user_id = (select auth.uid())
      or (select auth.role()) = 'service_role'
      or (
        coalesce((select auth.role()), '') = ''
        and session_user in ('postgres', 'supabase_admin')
      )
    )
    and exists (
      select 1
      from public.crm_empresa_members membership
      join public.crm_empresas empresa
        on empresa.id = membership.empresa_id and empresa.active
      where membership.empresa_id = p_empresa_id
        and membership.user_id = p_user_id
        and membership.active
    );
$$;
revoke all on function private.crm_agent_company_access(uuid, uuid)
  from public, anon;
grant execute on function private.crm_agent_company_access(uuid, uuid)
  to authenticated, service_role;

-- Avoid reading credential-protected agent columns in an invoker RLS subquery.
create or replace function private.user_can_read_agent_device(
  p_user_id uuid,
  p_agent_id uuid,
  p_device_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and p_user_id = (select auth.uid())
    and private.eva_profile_is_active(p_user_id)
    and exists (
      select 1
      from public.agents agent
      join public.crm_empresa_members member
        on member.empresa_id = agent.empresa_id
       and member.user_id = p_user_id
       and member.active
      join public.crm_empresas empresa
        on empresa.id = agent.empresa_id
       and empresa.active
      where agent.id = p_agent_id
        and (
          p_device_id is null
          or exists (
            select 1
            from public.device_empresa_assignments assignment
            where assignment.device_id = p_device_id
              and assignment.empresa_id = agent.empresa_id
              and assignment.released_at is null
          )
        )
    );
$$;
revoke all on function private.user_can_read_agent_device(uuid, uuid, uuid)
  from public, anon;
grant execute on function private.user_can_read_agent_device(uuid, uuid, uuid)
  to authenticated, service_role;

drop policy if exists "Tenant members read agent message jobs"
  on public.agent_message_jobs;
create policy "Tenant members read agent message jobs"
  on public.agent_message_jobs for select to authenticated
  using (
    private.user_can_read_agent_device(
      (select auth.uid()),
      agent_id,
      device_id
    )
  );

-- An UPSERT fires the INSERT guard before conflict resolution. Review an
-- existing request with an explicit UPDATE so a direct approved INSERT remains
-- denied and separation of duties stays enforceable.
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
  v_current_status text;
  v_expected_status text;
  v_requested_by uuid;
  v_updated boolean;
begin
  if p_campaign_kind not in ('whatsapp', 'email')
     or p_decision not in ('approved', 'rejected', 'revoked') then
    raise exception 'Invalid approval decision' using errcode = '22023';
  end if;

  if p_campaign_kind = 'whatsapp' then
    select campaign.empresa_id, campaign.approval_status
      into v_empresa_id, v_current_status
      from public.blast_campaigns campaign
     where campaign.id = p_campaign_id
     for update;
  else
    select campaign.empresa_id, campaign.approval_status
      into v_empresa_id, v_current_status
      from public.email_campaigns campaign
     where campaign.id = p_campaign_id
     for update;
  end if;

  if v_empresa_id is null or not private.eva_can_review_campaign(v_empresa_id) then
    raise exception 'Campaign approval is not allowed';
  end if;

  v_expected_status := case when p_decision = 'revoked' then 'approved' else 'requested' end;
  if v_current_status is distinct from v_expected_status then
    raise exception 'Campaign approval transition is not allowed' using errcode = '22023';
  end if;

  select approval.requested_by
    into v_requested_by
    from public.crm_campaign_approvals approval
   where approval.empresa_id = v_empresa_id
     and approval.campaign_kind = p_campaign_kind
     and approval.campaign_id = p_campaign_id
     and approval.status = v_expected_status
   for update;
  if v_requested_by = auth.uid() then
    raise exception 'Campaign requester cannot review their own request' using errcode = '42501';
  end if;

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
     set status = p_decision,
         reviewed_by = auth.uid(),
         reviewed_at = now(),
         reason = nullif(btrim(p_reason), ''),
         updated_at = now()
   where empresa_id = v_empresa_id
     and campaign_kind = p_campaign_kind
     and campaign_id = p_campaign_id
     and status = v_expected_status
     and (auth.uid() is null or requested_by is distinct from auth.uid())
  returning true into v_updated;

  if not coalesce(v_updated, false) then
    raise exception 'Campaign approval request is required' using errcode = '22023';
  end if;
end;
$$;
revoke all on function public.review_campaign_approval(text, uuid, text, text)
  from public, anon;
grant execute on function public.review_campaign_approval(text, uuid, text, text)
  to authenticated;


-- Final forward definition: prevent a requester from reviewing the same approval.
create or replace function private.eva_guard_campaign_mutation()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_empresa_id uuid;
begin
  if tg_table_name in ('blast_campaigns','email_campaigns') then
    v_empresa_id := coalesce(new.empresa_id, old.empresa_id);
  elsif tg_table_name = 'blast_contacts' then
    select empresa_id into v_empresa_id from public.blast_campaigns where id = coalesce(new.campaign_id, old.campaign_id);
  elsif tg_table_name = 'email_delivery_outbox' then
    select campaign.empresa_id into v_empresa_id from public.email_campaigns campaign where campaign.id = coalesce(new.campaign_id, old.campaign_id);
  elsif tg_table_name = 'crm_campaign_approvals' then
    v_empresa_id := coalesce(new.empresa_id, old.empresa_id);
  end if;

  -- A reviewer may change only the approval decision fields on the campaign.
  -- Any status, audience, scheduling or delivery mutation still falls through
  -- to campaigns:manage below.
  if tg_op = 'UPDATE'
     and tg_table_name in ('blast_campaigns', 'email_campaigns') then
    if new.approval_status is distinct from old.approval_status
       and new.approval_status in ('approved', 'rejected', 'revoked') then
      if (
           (new.approval_status in ('approved', 'rejected') and old.approval_status = 'requested')
           or (new.approval_status = 'revoked' and old.approval_status = 'approved')
         )
         and (
           (new.approval_status = 'approved'
             and new.approved_by is not distinct from auth.uid()
             and new.approved_at is not null)
           or (new.approval_status in ('rejected', 'revoked')
             and new.approved_by is null and new.approved_at is null)
         )
         and (to_jsonb(new) - array['approval_status','approved_at','approved_by','updated_at']::text[])
           = (to_jsonb(old) - array['approval_status','approved_at','approved_by','updated_at']::text[])
         and exists (
           select 1
           from public.crm_campaign_approvals approval
           where approval.empresa_id = v_empresa_id
             and approval.campaign_id = new.id
             and approval.campaign_kind = case
               when tg_table_name = 'blast_campaigns' then 'whatsapp'
               else 'email'
             end
             and approval.status = case
               when new.approval_status = 'revoked' then 'approved'
               else 'requested'
             end
             and (auth.uid() is null or approval.requested_by is distinct from auth.uid())
         )
         and private.eva_can_review_campaign(v_empresa_id) then
        return new;
      end if;
      raise exception 'campaign review authorization denied' using errcode = '42501';
    end if;
  end if;

  -- The approval journal follows the same separation of duties.  Identity and
  -- request fields are immutable during a review; only the decision payload may
  -- change, and its campaign must belong to the recorded empresa.
  if tg_op in ('INSERT', 'UPDATE')
     and tg_table_name = 'crm_campaign_approvals' then
    if new.status in ('approved', 'rejected', 'revoked') then
      if tg_op = 'UPDATE'
         and (
           (new.status in ('approved', 'rejected') and old.status = 'requested')
           or (new.status = 'revoked' and old.status = 'approved')
         )
         and new.reviewed_by is not distinct from auth.uid()
         and new.reviewed_at is not null
         and (
           (new.campaign_kind = 'whatsapp' and exists (
             select 1 from public.blast_campaigns campaign
             where campaign.id = new.campaign_id and campaign.empresa_id = new.empresa_id
           ))
           or (new.campaign_kind = 'email' and exists (
             select 1 from public.email_campaigns campaign
             where campaign.id = new.campaign_id and campaign.empresa_id = new.empresa_id
           ))
         )
         and new.empresa_id is not distinct from old.empresa_id
         and new.campaign_kind is not distinct from old.campaign_kind
         and new.campaign_id is not distinct from old.campaign_id
         and new.requested_by is not distinct from old.requested_by
         and new.requested_at is not distinct from old.requested_at
         and new.created_at is not distinct from old.created_at
         and (auth.uid() is null or new.requested_by is distinct from auth.uid())
         and private.eva_can_review_campaign(v_empresa_id) then
        return new;
      end if;
      raise exception 'campaign review authorization denied' using errcode = '42501';
    end if;
  end if;

  perform private.eva_assert_empresa_capability(v_empresa_id, 'campaigns:manage');
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

commit;
