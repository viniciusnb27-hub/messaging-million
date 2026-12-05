-- EVA Agent Factory / Workflow Studio / MCP / rollout governance.
-- Existing PR154 orchestrator stays runtime authority; this migration adds governed persistence/lifecycle.
begin;

create table if not exists public.eva_agent_versions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  agent_key text not null,
  version integer not null,
  name text not null,
  lifecycle_status text not null default 'DRAFT' check (
    lifecycle_status in ('DRAFT','TESTED','APPROVED','SHADOW','CANARY','ACTIVE','RETIRED')
  ),
  model_key text,
  prompt_hash text not null,
  prompt_source_ref text,
  config jsonb not null default '{}'::jsonb,
  required_capabilities text[] not null default '{}',
  allowed_tools text[] not null default '{}',
  customer_facing boolean not null default false,
  customer_effect_allowed boolean not null default false,
  immutable boolean not null default false,
  supersedes_id uuid references public.eva_agent_versions(id) on delete restrict,
  created_by uuid references auth.users(id) on delete set null,
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,agent_key,version)
);

create unique index if not exists eva_agent_one_customer_facing_active_idx
  on public.eva_agent_versions(empresa_id,product_id)
  where customer_facing and lifecycle_status='ACTIVE';

create table if not exists public.eva_workflows (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  workflow_key text not null,
  name text not null,
  description text,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','SUSPENDED','RETIRED')),
  current_version_id uuid,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,workflow_key)
);

create table if not exists public.eva_workflow_versions (
  id uuid primary key default gen_random_uuid(),
  workflow_id uuid not null references public.eva_workflows(id) on delete restrict,
  version integer not null,
  lifecycle_status text not null default 'DRAFT' check (
    lifecycle_status in ('DRAFT','TESTED','APPROVED','SHADOW','CANARY','ACTIVE','RETIRED')
  ),
  definition jsonb not null,
  content_hash text not null,
  max_hops integer not null default 8 check(max_hops between 1 and 64),
  max_retries integer not null default 2 check(max_retries between 0 and 10),
  timeout_ms integer not null default 30000 check(timeout_ms between 1000 and 300000),
  immutable boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  unique(workflow_id,version)
);

alter table public.eva_workflows
  drop constraint if exists eva_workflows_current_version_fk;
alter table public.eva_workflows
  add constraint eva_workflows_current_version_fk
  foreign key(current_version_id) references public.eva_workflow_versions(id) on delete restrict;

create table if not exists public.eva_workflow_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid references public.eva_products(id) on delete restrict,
  workflow_version_id uuid not null references public.eva_workflow_versions(id) on delete restrict,
  correlation_id uuid not null default gen_random_uuid(),
  mode text not null default 'SHADOW' check(mode in ('SHADOW','FAKE','CANARY','ACTIVE')),
  status text not null default 'QUEUED' check(status in ('QUEUED','RUNNING','SUCCEEDED','FAILED','BLOCKED','UNKNOWN','CANCELLED')),
  input jsonb not null default '{}'::jsonb,
  result jsonb,
  hop_count integer not null default 0,
  retry_count integer not null default 0,
  external_effects boolean not null default false,
  started_by uuid references auth.users(id) on delete set null,
  started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists eva_workflow_runs_status_idx
  on public.eva_workflow_runs(empresa_id,status,created_at desc);

create table if not exists public.eva_mcp_tool_policies (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  server_key text not null,
  tool_name text not null,
  state_mode text not null default 'READ' check(state_mode in ('READ','COMMAND_ONLY','DENY')),
  required_capabilities text[] not null default '{}',
  allowed_agent_keys text[] not null default '{}',
  pii_mode text not null default 'DENY' check(pii_mode in ('DENY','MINIMIZE')),
  timeout_ms integer not null default 15000,
  max_retries integer not null default 1,
  enabled boolean not null default false,
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,product_id,server_key,tool_name)
);

create table if not exists public.eva_effect_switchboard (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  effect_key text not null,
  mode text not null default 'OFF' check(mode in ('OFF','SHADOW','FAKE','CANARY','ACTIVE')),
  canary_percent integer not null default 0 check(canary_percent between 0 and 100),
  reason text not null,
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  updated_at timestamptz not null default now(),
  unique(empresa_id,product_id,effect_key)
);

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('automation.agent-version.upsert','AUTOMATION','AGENT_VERSION','CUSTOM','orchestration.read','HIGH',true,false),
  ('automation.workflow-version.upsert','AUTOMATION','WORKFLOW_VERSION','CUSTOM','orchestration.read','HIGH',true,false),
  ('automation.workflow.run','AUTOMATION','WORKFLOW_RUN','CUSTOM','orchestration.read','HIGH',false,false),
  ('governance.mcp-policy.upsert','GOVERNANCE','MCP_POLICY','CUSTOM','integrations.read','CRITICAL',true,false),
  ('governance.effect-switch.upsert','GOVERNANCE','EFFECT_SWITCH','CUSTOM','executive.read','CRITICAL',true,false),
  ('governance.contract.upsert','GOVERNANCE','CONTRACT','UPSERT_RECORD','executive.read','HIGH',true,false),
  ('governance.obligation.upsert','GOVERNANCE','OBLIGATION','UPSERT_RECORD','executive.read','HIGH',false,false),
  ('governance.data-quality.upsert','GOVERNANCE','DATA_QUALITY','UPSERT_RECORD','executive.read','MEDIUM',false,false)
on conflict(command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=excluded.external_effect,active=true;

create or replace function private.eva_json_hash(p_value jsonb)
returns text language sql immutable as $$ select md5(coalesce(p_value,'{}'::jsonb)::text); $$;

create or replace function public.eva_agent_version_create(
  p_empresa_id uuid,p_product_id uuid,p_agent_key text,p_name text,p_model_key text,p_prompt_hash text,
  p_prompt_source_ref text,p_config jsonb,p_required_capabilities text[],p_allowed_tools text[],p_customer_facing boolean
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_version integer; v_row public.eva_agent_versions;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'orchestration.read',v_user) then
    raise exception 'Agent Factory access denied' using errcode='42501';
  end if;
  select coalesce(max(version),0)+1 into v_version from public.eva_agent_versions
    where empresa_id=p_empresa_id and agent_key=p_agent_key;
  insert into public.eva_agent_versions(
    empresa_id,product_id,agent_key,version,name,model_key,prompt_hash,prompt_source_ref,config,
    required_capabilities,allowed_tools,customer_facing,customer_effect_allowed,created_by
  ) values (
    p_empresa_id,p_product_id,p_agent_key,v_version,p_name,p_model_key,p_prompt_hash,p_prompt_source_ref,
    coalesce(p_config,'{}'::jsonb),coalesce(p_required_capabilities,'{}'),coalesce(p_allowed_tools,'{}'),
    p_customer_facing,false,v_user
  ) returning * into v_row;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa_id,p_product_id,'automation.agent_version',v_row.id,'automation.agent_version.created','CLEVEL_DECISION',
    jsonb_build_object('agentKey',p_agent_key,'version',v_version,'lifecycle','DRAFT','externalEffects',false),v_user);
  return jsonb_build_object('agentVersion',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_agent_version_transition(
  p_agent_version_id uuid,p_target_status text,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_row public.eva_agent_versions; v_current text;
begin
  select * into v_row from public.eva_agent_versions where id=p_agent_version_id for update;
  if not found then raise exception 'Agent version not found' using errcode='22023'; end if;
  if v_user is null or not private.eva_has_capability(v_row.empresa_id,'orchestration.read',v_user) then
    raise exception 'Agent Factory access denied' using errcode='42501';
  end if;
  v_current:=v_row.lifecycle_status;
  if p_target_status not in ('DRAFT','TESTED','APPROVED','SHADOW','CANARY','ACTIVE','RETIRED') then
    raise exception 'Invalid lifecycle status' using errcode='22023';
  end if;
  if p_target_status in ('APPROVED','CANARY','ACTIVE','RETIRED') and not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level approval required for lifecycle transition' using errcode='42501';
  end if;
  if p_target_status='ACTIVE' and v_row.customer_facing and exists(
    select 1 from public.eva_agent_versions a
    where a.empresa_id=v_row.empresa_id and a.product_id is not distinct from v_row.product_id
      and a.customer_facing and a.lifecycle_status='ACTIVE' and a.id<>v_row.id
  ) then raise exception 'Only one customer-facing agent may be ACTIVE per product context' using errcode='23505'; end if;
  update public.eva_agent_versions set
    lifecycle_status=p_target_status,
    immutable=case when p_target_status in ('APPROVED','SHADOW','CANARY','ACTIVE','RETIRED') then true else immutable end,
    customer_effect_allowed=case when p_target_status in ('CANARY','ACTIVE') then false else false end,
    approved_by=case when p_target_status in ('APPROVED','CANARY','ACTIVE') then v_user else approved_by end,
    approved_at=case when p_target_status in ('APPROVED','CANARY','ACTIVE') then now() else approved_at end,
    updated_at=now()
  where id=v_row.id returning * into v_row;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(v_row.empresa_id,v_row.product_id,'automation.agent_version',v_row.id,'automation.agent_version.transitioned','CLEVEL_DECISION',
    jsonb_build_object('from',v_current,'to',p_target_status,'reason',left(coalesce(p_reason,''),500),'customerEffectAllowed',false),v_user);
  return jsonb_build_object('agentVersion',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_workflow_version_create(
  p_empresa_id uuid,p_product_id uuid,p_workflow_key text,p_name text,p_description text,p_definition jsonb
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_workflow public.eva_workflows; v_version integer; v_row public.eva_workflow_versions;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'orchestration.read',v_user) then
    raise exception 'Workflow Studio access denied' using errcode='42501';
  end if;
  select * into v_workflow from public.eva_workflows where empresa_id=p_empresa_id and workflow_key=p_workflow_key;
  if not found then
    insert into public.eva_workflows(empresa_id,product_id,workflow_key,name,description,created_by)
    values(p_empresa_id,p_product_id,p_workflow_key,p_name,p_description,v_user) returning * into v_workflow;
  end if;
  select coalesce(max(version),0)+1 into v_version from public.eva_workflow_versions where workflow_id=v_workflow.id;
  insert into public.eva_workflow_versions(workflow_id,version,definition,content_hash,created_by)
  values(v_workflow.id,v_version,coalesce(p_definition,'{}'::jsonb),private.eva_json_hash(p_definition),v_user)
  returning * into v_row;
  return jsonb_build_object('workflow',to_jsonb(v_workflow),'version',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_workflow_version_publish(
  p_version_id uuid,p_target_status text,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_row public.eva_workflow_versions; v_workflow public.eva_workflows;
begin
  select v.*,w.empresa_id as _empresa,w.product_id as _product into v_row
    from public.eva_workflow_versions v join public.eva_workflows w on w.id=v.workflow_id
    where v.id=p_version_id for update;
  select w.* into v_workflow from public.eva_workflows w join public.eva_workflow_versions v on v.workflow_id=w.id where v.id=p_version_id;
  if not found then raise exception 'Workflow version not found' using errcode='22023'; end if;
  if v_user is null or not private.eva_has_capability(v_workflow.empresa_id,'orchestration.read',v_user) then
    raise exception 'Workflow Studio access denied' using errcode='42501';
  end if;
  if p_target_status not in ('TESTED','APPROVED','SHADOW','CANARY','ACTIVE','RETIRED') then raise exception 'Invalid target status' using errcode='22023'; end if;
  if p_target_status in ('APPROVED','CANARY','ACTIVE','RETIRED') and not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level approval required' using errcode='42501';
  end if;
  update public.eva_workflow_versions set
    lifecycle_status=p_target_status,
    immutable=case when p_target_status in ('APPROVED','SHADOW','CANARY','ACTIVE','RETIRED') then true else immutable end,
    approved_by=case when p_target_status in ('APPROVED','CANARY','ACTIVE') then v_user else approved_by end,
    approved_at=case when p_target_status in ('APPROVED','CANARY','ACTIVE') then now() else approved_at end
    where id=p_version_id returning * into v_row;
  if p_target_status='ACTIVE' then
    update public.eva_workflows set current_version_id=p_version_id,updated_at=now() where id=v_workflow.id;
  end if;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(v_workflow.empresa_id,v_workflow.product_id,'automation.workflow_version',v_row.id,'automation.workflow_version.transitioned','CLEVEL_DECISION',
    jsonb_build_object('to',p_target_status,'reason',left(coalesce(p_reason,''),500),'externalEffects',false),v_user);
  return jsonb_build_object('version',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_effect_switch_set(
  p_empresa_id uuid,p_product_id uuid,p_effect_key text,p_mode text,p_canary_percent integer,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_row public.eva_effect_switchboard;
begin
  if v_user is null or not private.eva_command_actor_is_clevel(v_user) or not private.eva_is_member(p_empresa_id,v_user) then
    raise exception 'C-Level company-context approval required' using errcode='42501';
  end if;
  if p_mode not in ('OFF','SHADOW','FAKE','CANARY','ACTIVE') then raise exception 'Invalid effect mode' using errcode='22023'; end if;
  if p_canary_percent<0 or p_canary_percent>100 then raise exception 'Invalid canary percent' using errcode='22023'; end if;
  if p_mode='CANARY' and p_canary_percent=0 then raise exception 'Canary percent required' using errcode='22023'; end if;
  if p_mode='ACTIVE' and p_canary_percent<>100 then raise exception 'ACTIVE requires 100 percent scope' using errcode='22023'; end if;
  insert into public.eva_effect_switchboard(empresa_id,product_id,effect_key,mode,canary_percent,reason,approved_by,approved_at)
  values(p_empresa_id,p_product_id,p_effect_key,p_mode,p_canary_percent,left(p_reason,500),v_user,now())
  on conflict(empresa_id,product_id,effect_key) do update set
    mode=excluded.mode,canary_percent=excluded.canary_percent,reason=excluded.reason,
    approved_by=v_user,approved_at=now(),updated_at=now()
  returning * into v_row;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa_id,p_product_id,'governance.effect_switch',v_row.id,'governance.effect_switch.updated','CLEVEL_DECISION',
    jsonb_build_object('effectKey',p_effect_key,'mode',p_mode,'canaryPercent',p_canary_percent,'externalEffects',false),v_user);
  return jsonb_build_object('switch',to_jsonb(v_row),'externalEffects',false,'note','Runtime/provider still requires its own GO gate.');
end;
$$;

-- Immutable versions cannot be edited or deleted; edits always create a new version.
create or replace function private.eva_block_immutable_version_mutation()
returns trigger language plpgsql set search_path=pg_catalog,public,private as $$
begin
  if tg_op='DELETE' and old.immutable then raise exception 'Referenced version cannot be hard-deleted' using errcode='42501'; end if;
  if tg_op='UPDATE' and old.immutable and (
    new.definition is distinct from old.definition or new.content_hash is distinct from old.content_hash
  ) then raise exception 'Immutable workflow content; create a new version' using errcode='42501'; end if;
  return case when tg_op='DELETE' then old else new end;
end;
$$;

drop trigger if exists trg_eva_workflow_versions_immutable on public.eva_workflow_versions;
create trigger trg_eva_workflow_versions_immutable before update or delete on public.eva_workflow_versions
for each row execute function private.eva_block_immutable_version_mutation();

create or replace function private.eva_block_agent_version_delete()
returns trigger language plpgsql set search_path=pg_catalog,public,private as $$
begin
  if old.immutable or old.lifecycle_status<>'DRAFT' then raise exception 'Agent version cannot be hard-deleted' using errcode='42501'; end if;
  return old;
end;
$$;
drop trigger if exists trg_eva_agent_versions_no_hard_delete on public.eva_agent_versions;
create trigger trg_eva_agent_versions_no_hard_delete before delete on public.eva_agent_versions
for each row execute function private.eva_block_agent_version_delete();

-- RLS/read access; no browser writes.
do $$ declare t text; begin
  foreach t in array array['eva_agent_versions','eva_workflows','eva_workflow_versions','eva_workflow_runs','eva_mcp_tool_policies','eva_effect_switchboard'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke insert,update,delete on public.%I from authenticated',t);
    execute format('grant select on public.%I to authenticated',t);
  end loop;
end $$;

drop policy if exists eva_agent_versions_read on public.eva_agent_versions;
create policy eva_agent_versions_read on public.eva_agent_versions for select to authenticated using(private.eva_has_capability(empresa_id,'orchestration.read',auth.uid()));
drop policy if exists eva_workflows_read on public.eva_workflows;
create policy eva_workflows_read on public.eva_workflows for select to authenticated using(private.eva_has_capability(empresa_id,'orchestration.read',auth.uid()));
drop policy if exists eva_workflow_versions_read on public.eva_workflow_versions;
create policy eva_workflow_versions_read on public.eva_workflow_versions for select to authenticated using(exists(
  select 1 from public.eva_workflows w where w.id=workflow_id and private.eva_has_capability(w.empresa_id,'orchestration.read',auth.uid())
));
drop policy if exists eva_workflow_runs_read on public.eva_workflow_runs;
create policy eva_workflow_runs_read on public.eva_workflow_runs for select to authenticated using(private.eva_has_capability(empresa_id,'orchestration.read',auth.uid()));
drop policy if exists eva_mcp_tool_policies_read on public.eva_mcp_tool_policies;
create policy eva_mcp_tool_policies_read on public.eva_mcp_tool_policies for select to authenticated using(empresa_id is not null and private.eva_has_capability(empresa_id,'integrations.read',auth.uid()));
drop policy if exists eva_effect_switchboard_read on public.eva_effect_switchboard;
create policy eva_effect_switchboard_read on public.eva_effect_switchboard for select to authenticated using(private.eva_has_capability(empresa_id,'executive.read',auth.uid()));

revoke all on function public.eva_agent_version_create(uuid,uuid,text,text,text,text,text,jsonb,text[],text[],boolean) from public,anon;
grant execute on function public.eva_agent_version_create(uuid,uuid,text,text,text,text,text,jsonb,text[],text[],boolean) to authenticated;
revoke all on function public.eva_agent_version_transition(uuid,text,text) from public,anon;
grant execute on function public.eva_agent_version_transition(uuid,text,text) to authenticated;
revoke all on function public.eva_workflow_version_create(uuid,uuid,text,text,text,jsonb) from public,anon;
grant execute on function public.eva_workflow_version_create(uuid,uuid,text,text,text,jsonb) to authenticated;
revoke all on function public.eva_workflow_version_publish(uuid,text,text) from public,anon;
grant execute on function public.eva_workflow_version_publish(uuid,text,text) to authenticated;
revoke all on function public.eva_effect_switch_set(uuid,uuid,text,text,integer,text) from public,anon;
grant execute on function public.eva_effect_switch_set(uuid,uuid,text,text,integer,text) to authenticated;

commit;
