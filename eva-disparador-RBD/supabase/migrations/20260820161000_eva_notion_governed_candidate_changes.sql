-- Governed Notion candidate-change lineage. No OAuth token, provider call or
-- canonical rule mutation is stored or performed by this migration.
begin;

create table if not exists public.eva_notion_candidate_changes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  source_event_id text not null check (source_event_id ~ '^[a-z][a-z0-9_:.\-/]{2,159}$'),
  sensitive_domain text not null check (sensitive_domain in (
    'price','commission','policy','security','product','finance','identity',
    'tenant_capability','consent','privacy','business_rule'
  )),
  rule_key text not null check (rule_key ~ '^[a-z][a-z0-9_:.\-/]{2,159}$'),
  source_version text not null check (length(trim(source_version)) between 1 and 200),
  source_hash text not null check (source_hash ~ '^[a-f0-9]{64}$'),
  proposed_hash text not null check (proposed_hash ~ '^[a-f0-9]{64}$'),
  diff jsonb not null check (jsonb_typeof(diff) = 'object'),
  state text not null default 'PENDING_POLICY_REVIEW' check (state in (
    'PENDING_POLICY_REVIEW','PENDING_EDEN_REVIEW','REJECTED','EDEN_COMMITTED'
  )),
  submitted_by uuid not null references auth.users(id) on delete restrict,
  reviewed_by uuid references auth.users(id) on delete restrict,
  review_reason text,
  eden_commit_sha text check (eden_commit_sha is null or eden_commit_sha ~ '^[a-f0-9]{40}$'),
  eden_committed_by uuid references auth.users(id) on delete restrict,
  eden_committed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, source_event_id)
);

create index if not exists eva_notion_candidate_changes_review_idx
  on public.eva_notion_candidate_changes (empresa_id, state, created_at desc);

create or replace function public.eva_notion_candidate_change_create(
  p_empresa_id uuid,
  p_product_id uuid,
  p_source_event_id text,
  p_sensitive_domain text,
  p_rule_key text,
  p_source_version text,
  p_source_hash text,
  p_proposed_hash text,
  p_diff jsonb
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_row public.eva_notion_candidate_changes;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id,v_user)
     or not private.eva_has_capability(p_empresa_id,'integrations.read',v_user)
     or not private.eva_command_actor_is_clevel(v_user)
     or not exists (
       select 1 from public.eva_user_product_access access_row
       where access_row.user_id=v_user and access_row.empresa_id=p_empresa_id
         and access_row.product_id=p_product_id and access_row.access_status='enabled'
         and access_row.can_manage
     ) then
    raise exception 'C-Level governed Notion candidate authority required' using errcode='42501';
  end if;
  if p_sensitive_domain not in ('price','commission','policy','security','product','finance','identity','tenant_capability','consent','privacy','business_rule')
     or p_source_event_id !~ '^[a-z][a-z0-9_:.\-/]{2,159}$'
     or p_rule_key !~ '^[a-z][a-z0-9_:.\-/]{2,159}$'
     or coalesce(length(trim(p_source_version)),0) not between 1 and 200
     or p_source_hash !~ '^[a-f0-9]{64}$'
     or p_proposed_hash !~ '^[a-f0-9]{64}$'
     or jsonb_typeof(p_diff) <> 'object' then
    raise exception 'Invalid governed Notion candidate lineage' using errcode='22023';
  end if;

  insert into public.eva_notion_candidate_changes(
    empresa_id,product_id,source_event_id,sensitive_domain,rule_key,source_version,
    source_hash,proposed_hash,diff,submitted_by
  ) values (
    p_empresa_id,p_product_id,p_source_event_id,p_sensitive_domain,p_rule_key,trim(p_source_version),
    p_source_hash,p_proposed_hash,p_diff,v_user
  ) returning * into v_row;

  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    p_empresa_id,p_product_id,'integrations.notion_candidate',v_row.id,
    'integrations.notion_candidate.created','CLEVEL_DECISION',
    jsonb_build_object('sourceEventId',p_source_event_id,'sensitiveDomain',p_sensitive_domain,
      'ruleKey',p_rule_key,'sourceHash',p_source_hash,'proposedHash',p_proposed_hash,
      'state',v_row.state,'externalEffects',false),v_user
  );
  return jsonb_build_object('candidate',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_notion_candidate_change_review(
  p_candidate_id uuid,
  p_decision text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_row public.eva_notion_candidate_changes;
begin
  select * into v_row from public.eva_notion_candidate_changes where id=p_candidate_id for update;
  if not found then raise exception 'Notion candidate not found' using errcode='P0002'; end if;
  if v_user is null or v_user=v_row.submitted_by or not private.eva_is_member(v_row.empresa_id,v_user)
     or not private.eva_has_capability(v_row.empresa_id,'integrations.read',v_user)
     or not private.eva_command_actor_is_clevel(v_user)
     or not exists (
       select 1 from public.eva_user_product_access access_row
       where access_row.user_id=v_user and access_row.empresa_id=v_row.empresa_id
         and access_row.product_id=v_row.product_id and access_row.access_status='enabled'
         and access_row.can_manage
     ) then
    raise exception 'Independent C-Level Notion review required' using errcode='42501';
  end if;
  if v_row.state <> 'PENDING_POLICY_REVIEW' or p_decision not in ('APPROVE_FOR_EDEN_REVIEW','REJECT')
     or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Invalid Notion candidate review transition' using errcode='22023';
  end if;

  update public.eva_notion_candidate_changes
  set state=case when p_decision='APPROVE_FOR_EDEN_REVIEW' then 'PENDING_EDEN_REVIEW' else 'REJECTED' end,
      reviewed_by=v_user,review_reason=left(trim(p_reason),500),updated_at=now()
  where id=v_row.id returning * into v_row;
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    v_row.empresa_id,v_row.product_id,'integrations.notion_candidate',v_row.id,
    'integrations.notion_candidate.reviewed','CLEVEL_DECISION',
    jsonb_build_object('decision',p_decision,'state',v_row.state,'externalEffects',false),v_user
  );
  return jsonb_build_object('candidate',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_notion_candidate_change_record_eden_commit(
  p_candidate_id uuid,
  p_eden_commit_sha text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_row public.eva_notion_candidate_changes;
begin
  select * into v_row from public.eva_notion_candidate_changes where id=p_candidate_id for update;
  if not found then raise exception 'Notion candidate not found' using errcode='P0002'; end if;
  if v_user is null or not private.eva_is_member(v_row.empresa_id,v_user)
     or not private.eva_has_capability(v_row.empresa_id,'integrations.read',v_user)
     or not private.eva_command_actor_is_clevel(v_user)
     or not exists (
       select 1 from public.eva_user_product_access access_row
       where access_row.user_id=v_user and access_row.empresa_id=v_row.empresa_id
         and access_row.product_id=v_row.product_id and access_row.access_status='enabled'
         and access_row.can_manage
     ) then
    raise exception 'C-Level Eden commit record authority required' using errcode='42501';
  end if;
  if v_row.state <> 'PENDING_EDEN_REVIEW' or lower(coalesce(p_eden_commit_sha,'')) !~ '^[a-f0-9]{40}$' then
    raise exception 'Approved candidate and canonical Eden commit SHA required' using errcode='22023';
  end if;

  update public.eva_notion_candidate_changes
  set state='EDEN_COMMITTED',eden_commit_sha=lower(p_eden_commit_sha),eden_committed_by=v_user,
      eden_committed_at=now(),updated_at=now()
  where id=v_row.id returning * into v_row;
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    v_row.empresa_id,v_row.product_id,'integrations.notion_candidate',v_row.id,
    'integrations.notion_candidate.eden_commit_recorded','CLEVEL_DECISION',
    jsonb_build_object('edenCommitSha',v_row.eden_commit_sha,'externalEffects',false),v_user
  );
  return jsonb_build_object('candidate',to_jsonb(v_row),'externalEffects',false);
end;
$$;

alter table public.eva_notion_candidate_changes enable row level security;
revoke insert,update,delete on public.eva_notion_candidate_changes from public,anon,authenticated;
grant select on public.eva_notion_candidate_changes to authenticated;
drop policy if exists eva_notion_candidate_changes_read on public.eva_notion_candidate_changes;
create policy eva_notion_candidate_changes_read on public.eva_notion_candidate_changes
  for select to authenticated
  using (private.eva_has_capability(empresa_id,'integrations.read',auth.uid()));

revoke all on function public.eva_notion_candidate_change_create(uuid,uuid,text,text,text,text,text,text,jsonb) from public,anon;
grant execute on function public.eva_notion_candidate_change_create(uuid,uuid,text,text,text,text,text,text,jsonb) to authenticated;
revoke all on function public.eva_notion_candidate_change_review(uuid,text,text) from public,anon;
grant execute on function public.eva_notion_candidate_change_review(uuid,text,text) to authenticated;
revoke all on function public.eva_notion_candidate_change_record_eden_commit(uuid,text) from public,anon;
grant execute on function public.eva_notion_candidate_change_record_eden_commit(uuid,text) to authenticated;

commit;
