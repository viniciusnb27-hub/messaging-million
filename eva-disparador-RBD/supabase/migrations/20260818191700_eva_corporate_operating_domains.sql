-- EVA corporate operating domains over the shared Command/Event plane.
-- These are controls/read models; Finance V11 remains the only financial ledger.
begin;

create table if not exists public.eva_finance_period_controls (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  period_month date not null,
  status text not null default 'OPEN' check(status in ('OPEN','SOFT_CLOSED','LOCKED','REOPENED')),
  close_reason text,
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  locked_at timestamptz,
  reopened_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,period_month)
);

create table if not exists public.eva_intercompany_controls (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  counterparty_empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  period_month date not null,
  source_reference text not null,
  amount_cents bigint not null,
  direction text not null check(direction in ('RECEIVABLE','PAYABLE')),
  matching_reference text,
  status text not null default 'OPEN' check(status in ('OPEN','MATCHED','RECONCILED','DISPUTED')),
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,counterparty_empresa_id,period_month,source_reference),
  check(empresa_id<>counterparty_empresa_id)
);

create table if not exists public.eva_legal_holds (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  scope_type text not null,
  scope_key text not null,
  reason text not null,
  status text not null default 'ACTIVE' check(status in ('ACTIVE','RELEASED')),
  created_by uuid references auth.users(id) on delete set null,
  released_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  released_at timestamptz
);
create unique index if not exists eva_legal_hold_active_scope_uq
  on public.eva_legal_holds(empresa_id,scope_type,scope_key) where status='ACTIVE';

create table if not exists public.eva_incidents (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  severity text not null check(severity in ('SEV0','SEV1','SEV2','SEV3')),
  title text not null,
  status text not null default 'OPEN' check(status in ('OPEN','CONTAINED','RECOVERING','RESOLVED','POSTMORTEM_DONE')),
  owner_user_id uuid references auth.users(id) on delete set null,
  detected_at timestamptz not null default now(),
  contained_at timestamptz,
  resolved_at timestamptz,
  root_cause text,
  containment text,
  recovery text,
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists public.eva_data_quality_issues (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  entity_type text not null,
  entity_id uuid,
  issue_code text not null,
  severity text not null default 'WARNING' check(severity in ('INFO','WARNING','ERROR','BLOCKING')),
  status text not null default 'OPEN' check(status in ('OPEN','ACKNOWLEDGED','RESOLVED','IGNORED')),
  evidence jsonb not null default '{}'::jsonb,
  owner_user_id uuid references auth.users(id) on delete set null,
  detected_at timestamptz not null default now(),
  resolved_at timestamptz,
  unique(empresa_id,entity_type,entity_id,issue_code,status)
);

create table if not exists public.eva_operating_slo_snapshots (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  domain text not null,
  metric_key text not null,
  observed_value numeric,
  target_value numeric,
  state text not null check(state in ('NORMAL','WARNING','THROTTLE','STOP_RECOMMENDED','STOP_REQUIRED')),
  reason_codes text[] not null default '{}',
  observed_at timestamptz not null default now()
);

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('strategy.objective.upsert','STRATEGY','OBJECTIVE','UPSERT_RECORD','executive.read','HIGH',false,false),
  ('strategy.project.upsert','STRATEGY','PROJECT','UPSERT_RECORD','executive.read','HIGH',false,false),
  ('strategy.milestone.upsert','STRATEGY','MILESTONE','UPSERT_RECORD','executive.read','MEDIUM',false,false),
  ('people.profile.upsert','PEOPLE','PROFILE','UPSERT_RECORD','org.manage','HIGH',false,false),
  ('hr.assignment.upsert','HR','ASSIGNMENT','UPSERT_RECORD','hr.manage','HIGH',false,false),
  ('hr.compensation-plan.upsert','HR','COMPENSATION_PLAN','UPSERT_RECORD','hr.compensation.manage','CRITICAL',true,false),
  ('operations.support.upsert','OPERATIONS','SUPPORT_CASE','UPSERT_RECORD','org.read','MEDIUM',false,false),
  ('operations.post-sale.upsert','OPERATIONS','POST_SALE_CASE','UPSERT_RECORD','org.read','MEDIUM',false,false),
  ('operations.billing.upsert','OPERATIONS','BILLING_CASE','UPSERT_RECORD','finance.receivables.read','HIGH',false,false),
  ('operations.handoff.upsert','OPERATIONS','HANDOFF','UPSERT_RECORD','org.read','HIGH',false,false),
  ('operations.provider-readiness.upsert','OPERATIONS','PROVIDER_READINESS','UPSERT_RECORD','integrations.read','HIGH',false,false),
  ('franchise.management.upsert','FRANCHISE','MANAGEMENT','UPSERT_RECORD','franchise.manage','HIGH',false,false),
  ('legal.tender.upsert','LEGAL','TENDER','UPSERT_RECORD','legal.tenders.manage','HIGH',false,false),
  ('governance.security-finding.upsert','SECURITY','SECURITY_FINDING','UPSERT_RECORD','executive.read','CRITICAL',true,false),
  ('governance.retention-policy.upsert','GOVERNANCE','RETENTION_POLICY','UPSERT_RECORD','executive.read','CRITICAL',true,false),
  ('finance.supplier.upsert','FINANCE','SUPPLIER','UPSERT_RECORD','finance.management.manage','HIGH',false,false),
  ('finance.document.upsert','FINANCE','DOCUMENT','UPSERT_RECORD','finance.management.manage','HIGH',false,false),
  ('finance.expense.upsert','FINANCE','EXPENSE_REQUEST','UPSERT_RECORD','finance.payables.manage','HIGH',true,false),
  ('finance.reimbursement.upsert','FINANCE','REIMBURSEMENT','UPSERT_RECORD','finance.payables.manage','HIGH',true,false),
  ('finance.card-advance.upsert','FINANCE','CARD_ADVANCE','UPSERT_RECORD','finance.payables.manage','HIGH',true,false),
  ('finance.asset.upsert','FINANCE','ASSET','UPSERT_RECORD','finance.management.manage','HIGH',false,false),
  ('finance.prepaid.upsert','FINANCE','PREPAID','UPSERT_RECORD','finance.management.manage','HIGH',false,false),
  ('finance.allocation.upsert','FINANCE','COST_ALLOCATION','UPSERT_RECORD','finance.management.manage','HIGH',false,false),
  ('finance.collection.upsert','FINANCE','COLLECTION_CASE','UPSERT_RECORD','finance.receivables.read','HIGH',false,false),
  ('finance.treasury-control.upsert','FINANCE','TREASURY_CONTROL','UPSERT_RECORD','finance.cash.read','HIGH',false,false),
  ('finance.accounting-bridge.upsert','FINANCE','ACCOUNTING_BRIDGE','UPSERT_RECORD','finance.management.manage','HIGH',false,false)
on conflict(command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=excluded.external_effect,active=true;

create or replace function private.eva_finance_period_is_open(p_empresa_id uuid,p_date date)
returns boolean
language sql
stable
security definer
set search_path=pg_catalog,public,private
as $$
  select coalesce((
    select c.status in ('OPEN','REOPENED')
    from public.eva_finance_period_controls c
    where c.empresa_id=p_empresa_id and c.period_month=date_trunc('month',p_date)::date
  ),true);
$$;
revoke all on function private.eva_finance_period_is_open(uuid,date) from public,anon,authenticated;

create or replace function public.eva_finance_period_transition(
  p_empresa_id uuid,p_period_month date,p_target_status text,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_row public.eva_finance_period_controls;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id,v_user)
     or not private.eva_has_capability(p_empresa_id,'finance.closing.manage',v_user)
     or not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level finance close authority required' using errcode='42501';
  end if;
  if p_target_status not in ('OPEN','SOFT_CLOSED','LOCKED','REOPENED') then raise exception 'Invalid period status' using errcode='22023'; end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Close/reopen reason required' using errcode='22023'; end if;
  insert into public.eva_finance_period_controls(
    empresa_id,period_month,status,close_reason,approved_by,approved_at,locked_at,reopened_at
  ) values (
    p_empresa_id,date_trunc('month',p_period_month)::date,p_target_status,left(p_reason,500),v_user,now(),
    case when p_target_status='LOCKED' then now() else null end,
    case when p_target_status='REOPENED' then now() else null end
  )
  on conflict(empresa_id,period_month) do update set
    status=excluded.status,close_reason=excluded.close_reason,approved_by=v_user,approved_at=now(),
    locked_at=case when excluded.status='LOCKED' then now() else public.eva_finance_period_controls.locked_at end,
    reopened_at=case when excluded.status='REOPENED' then now() else public.eva_finance_period_controls.reopened_at end,
    updated_at=now()
  returning * into v_row;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa_id,'finance.period',v_row.id,'finance.period.transitioned','FINANCE_CONTROL',
    jsonb_build_object('period',v_row.period_month,'status',v_row.status,'reason',left(p_reason,500),'externalEffects',false),v_user);
  return jsonb_build_object('period',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_incident_upsert(
  p_empresa_id uuid,p_product_id uuid,p_severity text,p_title text,p_status text,p_owner uuid,p_metadata jsonb,p_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_id uuid:=coalesce(p_id,gen_random_uuid()); v_row public.eva_incidents;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'executive.read',v_user) then
    raise exception 'Incident management denied' using errcode='42501';
  end if;
  insert into public.eva_incidents(id,empresa_id,product_id,severity,title,status,owner_user_id,metadata,created_by)
  values(v_id,p_empresa_id,p_product_id,p_severity,p_title,p_status,p_owner,coalesce(p_metadata,'{}'::jsonb),v_user)
  on conflict(id) do update set severity=excluded.severity,title=excluded.title,status=excluded.status,
    owner_user_id=excluded.owner_user_id,metadata=excluded.metadata,
    contained_at=case when excluded.status='CONTAINED' then now() else public.eva_incidents.contained_at end,
    resolved_at=case when excluded.status in ('RESOLVED','POSTMORTEM_DONE') then now() else public.eva_incidents.resolved_at end,
    updated_at=now()
  where public.eva_incidents.empresa_id=p_empresa_id returning * into v_row;
  if v_row.id is null then raise exception 'Cross-company incident mutation denied' using errcode='42501'; end if;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa_id,p_product_id,'security.incident',v_row.id,'security.incident.updated','SECURITY_CONTROL',
    jsonb_build_object('severity',p_severity,'status',p_status,'externalEffects',false),v_user);
  return jsonb_build_object('incident',to_jsonb(v_row),'externalEffects',false);
end;
$$;

create or replace function public.eva_legal_hold_set(
  p_empresa_id uuid,p_scope_type text,p_scope_key text,p_reason text,p_active boolean
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_row public.eva_legal_holds;
begin
  if v_user is null or not private.eva_command_actor_is_clevel(v_user) or not private.eva_is_member(p_empresa_id,v_user) then
    raise exception 'C-Level legal-hold authority required' using errcode='42501';
  end if;
  if p_active then
    insert into public.eva_legal_holds(empresa_id,scope_type,scope_key,reason,created_by)
    values(p_empresa_id,p_scope_type,p_scope_key,p_reason,v_user)
    on conflict(empresa_id,scope_type,scope_key) where status='ACTIVE' do update set reason=excluded.reason
    returning * into v_row;
  else
    update public.eva_legal_holds set status='RELEASED',released_by=v_user,released_at=now()
    where empresa_id=p_empresa_id and scope_type=p_scope_type and scope_key=p_scope_key and status='ACTIVE'
    returning * into v_row;
    if not found then raise exception 'Active legal hold not found' using errcode='22023'; end if;
  end if;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa_id,'governance.legal_hold',v_row.id,'governance.legal_hold.updated','SECURITY_CONTROL',
    jsonb_build_object('scopeType',p_scope_type,'scopeKey',p_scope_key,'status',v_row.status,'externalEffects',false),v_user);
  return jsonb_build_object('legalHold',to_jsonb(v_row),'externalEffects',false);
end;
$$;

-- Read access only; browser writes remain denied.
do $$ declare t text; begin
  foreach t in array array['eva_finance_period_controls','eva_intercompany_controls','eva_legal_holds','eva_incidents','eva_data_quality_issues','eva_operating_slo_snapshots'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke insert,update,delete on public.%I from authenticated',t);
    execute format('grant select on public.%I to authenticated',t);
  end loop;
end $$;

drop policy if exists eva_finance_period_controls_read on public.eva_finance_period_controls;
create policy eva_finance_period_controls_read on public.eva_finance_period_controls for select to authenticated using(private.eva_has_capability(empresa_id,'finance.management.read',auth.uid()));
drop policy if exists eva_intercompany_controls_read on public.eva_intercompany_controls;
create policy eva_intercompany_controls_read on public.eva_intercompany_controls for select to authenticated using(private.eva_has_capability(empresa_id,'finance.management.read',auth.uid()));
drop policy if exists eva_legal_holds_read on public.eva_legal_holds;
create policy eva_legal_holds_read on public.eva_legal_holds for select to authenticated using(private.eva_has_capability(empresa_id,'executive.read',auth.uid()));
drop policy if exists eva_incidents_read on public.eva_incidents;
create policy eva_incidents_read on public.eva_incidents for select to authenticated using(private.eva_has_capability(empresa_id,'executive.read',auth.uid()));
drop policy if exists eva_data_quality_issues_read on public.eva_data_quality_issues;
create policy eva_data_quality_issues_read on public.eva_data_quality_issues for select to authenticated using(private.eva_has_capability(empresa_id,'executive.read',auth.uid()));
drop policy if exists eva_operating_slo_snapshots_read on public.eva_operating_slo_snapshots;
create policy eva_operating_slo_snapshots_read on public.eva_operating_slo_snapshots for select to authenticated using(private.eva_is_member(empresa_id,auth.uid()));

revoke all on function public.eva_finance_period_transition(uuid,date,text,text) from public,anon;
grant execute on function public.eva_finance_period_transition(uuid,date,text,text) to authenticated;
revoke all on function public.eva_incident_upsert(uuid,uuid,text,text,text,uuid,jsonb,uuid) from public,anon;
grant execute on function public.eva_incident_upsert(uuid,uuid,text,text,text,uuid,jsonb,uuid) to authenticated;
revoke all on function public.eva_legal_hold_set(uuid,text,text,text,boolean) from public,anon;
grant execute on function public.eva_legal_hold_set(uuid,text,text,text,boolean) to authenticated;

commit;
