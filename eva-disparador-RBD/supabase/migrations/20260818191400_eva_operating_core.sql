-- EVA Business Operating System core authorities.
-- Additive only: preserves Supabase Auth, existing CRM and Finance V11 authorities.
-- All browser mutations are routed through the Command Bus; external effects remain OFF.

begin;

create schema if not exists private;

create or replace function private.eva_is_member(p_empresa_id uuid, p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null and exists (
    select 1
    from public.crm_empresa_members m
    join public.crm_empresas e on e.id = m.empresa_id
    where m.empresa_id = p_empresa_id
      and m.user_id = p_user_id
      and m.active
      and e.active
  );
$$;

revoke all on function private.eva_is_member(uuid, uuid) from public, anon;
grant execute on function private.eva_is_member(uuid, uuid) to authenticated;
comment on function private.eva_is_member(uuid, uuid) is
  'Canonical EVA company-membership helper. Membership never grants product/effect authority by itself.';

create or replace function private.eva_has_capability(
  p_empresa_id uuid,
  p_capability text,
  p_user_id uuid default auth.uid()
) returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select
    auth.role() = 'service_role'
    or (
      private.eva_is_member(p_empresa_id, p_user_id)
      and (
        '*' = any(private.eva_effective_capabilities(p_empresa_id, p_user_id))
        or p_capability = any(private.eva_effective_capabilities(p_empresa_id, p_user_id))
      )
    );
$$;

revoke all on function private.eva_has_capability(uuid, text, uuid) from public, anon;
grant execute on function private.eva_has_capability(uuid, text, uuid) to authenticated;

create or replace function private.eva_domain_required_capability(p_domain text)
returns text
language sql
immutable
as $$
select case upper(coalesce(p_domain,''))
  when 'CRM' then 'sales.workspace.read'
  when 'CUSTOMER' then 'sales.workspace.read'
  when 'WORK' then 'org.read'
  when 'OPERATIONS' then 'org.read'
  when 'FINANCE' then 'finance.management.read'
  when 'STRATEGY' then 'executive.read'
  when 'PEOPLE' then 'org.read'
  when 'HR' then 'hr.read'
  when 'FRANCHISE' then 'franchise.read.all'
  when 'LEGAL' then 'legal.tenders.read'
  when 'GOVERNANCE' then 'executive.read'
  when 'SECURITY' then 'executive.read'
  when 'INTEGRATIONS' then 'integrations.read'
  when 'AUTOMATION' then 'orchestration.read'
  when 'CLINIC' then 'org.read'
  else 'executive.read'
end;
$$;

-- ---------------------------------------------------------------------------
-- Product authority. Product != company != tenant != client != franchise.
-- ---------------------------------------------------------------------------
create table if not exists public.eva_products (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  name text not null,
  status text not null default 'planned' check (status in ('planned','active','suspended','retired')),
  launch_mode text not null default 'internal' check (launch_mode in ('internal','handoff','external')),
  launch_host text,
  launch_path text,
  sales_enabled boolean not null default false,
  billing_enabled boolean not null default false,
  commission_enabled boolean not null default false,
  academy_enabled boolean not null default false,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.eva_user_product_access (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  access_status text not null default 'disabled' check (access_status in ('disabled','enabled','suspended')),
  can_open boolean not null default false,
  can_sell boolean not null default false,
  can_manage boolean not null default false,
  valid_from timestamptz not null default now(),
  valid_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(user_id, empresa_id, product_id)
);

insert into public.eva_products(
  code,name,status,launch_mode,sales_enabled,billing_enabled,commission_enabled,academy_enabled
) values
  ('MOBIMEDICAL','MobiMedical','active','internal',true,false,false,true),
  ('FREEMOBI','Freemobi','planned','internal',false,false,false,false),
  ('CARDAPIO_DIGITAL','Cardápio Digital','planned','handoff',false,false,false,false)
on conflict (code) do update set name=excluded.name, updated_at=now();

-- ---------------------------------------------------------------------------
-- Reason Code Registry, append-only Event Ledger and Command Bus.
-- ---------------------------------------------------------------------------
create table if not exists public.eva_reason_codes (
  code text primary key,
  domain text not null,
  title text not null,
  risk_class text not null default 'LOW' check (risk_class in ('LOW','MEDIUM','HIGH','CRITICAL')),
  active boolean not null default true,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

insert into public.eva_reason_codes(code,domain,title,risk_class) values
  ('USER_REQUEST','GENERAL','Solicitação explícita de usuário','LOW'),
  ('CLEVEL_DECISION','GOVERNANCE','Decisão C-Level','HIGH'),
  ('BUSINESS_RULE','GOVERNANCE','Regra de negócio canônica','MEDIUM'),
  ('WORKFLOW_AUTOMATION','AUTOMATION','Execução de workflow governado','MEDIUM'),
  ('FINANCE_CONTROL','FINANCE','Controle financeiro','HIGH'),
  ('SECURITY_CONTROL','SECURITY','Controle de segurança','CRITICAL'),
  ('CLINIC_OPERATION','CLINIC','Operação clínica não assistencial','HIGH'),
  ('SYSTEM_RECONCILIATION','SYSTEM','Reconciliação do sistema','MEDIUM')
on conflict (code) do nothing;

create table if not exists public.eva_event_ledger (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid references public.eva_products(id) on delete restrict,
  aggregate_type text not null,
  aggregate_id uuid,
  event_type text not null,
  reason_code text references public.eva_reason_codes(code),
  payload jsonb not null default '{}'::jsonb,
  correlation_id uuid not null default gen_random_uuid(),
  causation_id uuid,
  actor_user_id uuid references auth.users(id) on delete set null,
  occurred_at timestamptz not null default now()
);

create index if not exists eva_event_ledger_aggregate_idx
  on public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,occurred_at desc);
create index if not exists eva_event_ledger_correlation_idx
  on public.eva_event_ledger(correlation_id,occurred_at);

create table if not exists public.eva_command_catalog (
  command_type text primary key,
  domain text not null,
  record_type text,
  mutation_mode text not null check (mutation_mode in ('UPSERT_RECORD','TRANSITION_RECORD','COMPLETE_ACTION','CUSTOM')),
  required_capability text not null,
  risk_class text not null default 'MEDIUM' check (risk_class in ('LOW','MEDIUM','HIGH','CRITICAL')),
  requires_human_approval boolean not null default false,
  external_effect boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.eva_commands (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid references public.eva_products(id) on delete restrict,
  command_type text not null references public.eva_command_catalog(command_type),
  aggregate_type text not null,
  aggregate_id uuid,
  idempotency_key text not null,
  payload jsonb not null default '{}'::jsonb,
  status text not null check (status in ('PENDING_APPROVAL','EXECUTING','EXECUTED','SIMULATED','BLOCKED','REJECTED','FAILED')),
  required_capability text not null,
  risk_class text not null,
  external_effect boolean not null default false,
  dry_run boolean not null default false,
  reason_code text references public.eva_reason_codes(code),
  result jsonb,
  actor_user_id uuid references auth.users(id) on delete set null,
  approved_by uuid references auth.users(id) on delete set null,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,command_type,idempotency_key)
);

create index if not exists eva_commands_status_idx
  on public.eva_commands(empresa_id,status,created_at desc);

-- ---------------------------------------------------------------------------
-- Shared operational record plane. This is storage, not a UI authority.
-- Specialized domain pages consume typed workspace snapshots.
-- ---------------------------------------------------------------------------
create table if not exists public.eva_operational_records (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid references public.eva_products(id) on delete restrict,
  domain text not null,
  record_type text not null,
  external_ref text,
  title text not null,
  status text not null default 'OPEN',
  owner_user_id uuid references auth.users(id) on delete set null,
  customer_id uuid,
  amount_cents bigint,
  due_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  version integer not null default 1,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists eva_operational_records_workspace_idx
  on public.eva_operational_records(empresa_id,domain,record_type,status,updated_at desc);
create index if not exists eva_operational_records_customer_idx
  on public.eva_operational_records(empresa_id,customer_id,updated_at desc)
  where customer_id is not null;

create table if not exists public.eva_action_items (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid references public.eva_products(id) on delete restrict,
  source_domain text not null,
  source_type text not null,
  source_id uuid,
  title text not null,
  priority text not null default 'NORMAL' check (priority in ('LOW','NORMAL','HIGH','CRITICAL')),
  status text not null default 'OPEN' check (status in ('OPEN','IN_PROGRESS','BLOCKED','DONE','DISMISSED')),
  owner_user_id uuid references auth.users(id) on delete set null,
  due_at timestamptz,
  reason_code text references public.eva_reason_codes(code),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists eva_action_items_owner_idx
  on public.eva_action_items(empresa_id,owner_user_id,status,priority,due_at);

create table if not exists public.eva_customer_identity_aliases (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  customer_id uuid not null,
  alias_type text not null,
  alias_hash text not null,
  display_hint text,
  source text not null,
  confidence text not null default 'HIGH' check (confidence in ('LOW','MEDIUM','HIGH','VERIFIED')),
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique(empresa_id,alias_type,alias_hash)
);

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('crm.proposal.upsert','CRM','PROPOSAL','UPSERT_RECORD','sales.proposal.manage','MEDIUM',false,false),
  ('crm.partner.upsert','CRM','PARTNER','UPSERT_RECORD','sales.pipeline.manage','MEDIUM',false,false),
  ('crm.acquisition.upsert','CRM','ACQUISITION','UPSERT_RECORD','sales.pipeline.manage','MEDIUM',false,false),
  ('customer.lifecycle.record','CUSTOMER','LIFECYCLE','UPSERT_RECORD','sales.pipeline.manage','MEDIUM',false,false),
  ('work.action.upsert','WORK','ACTION','UPSERT_RECORD','org.manage','MEDIUM',false,false),
  ('work.action.transition','WORK','ACTION','TRANSITION_RECORD','org.manage','MEDIUM',false,false)
on conflict (command_type) do update set
  domain=excluded.domain,
  record_type=excluded.record_type,
  mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,
  risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,
  external_effect=excluded.external_effect,
  active=true;

create or replace function private.eva_command_actor_is_clevel(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null and exists(
    select 1 from public.user_roles r
    where r.user_id=p_user_id and r.role::text='c_level'
  );
$$;
revoke all on function private.eva_command_actor_is_clevel(uuid) from public,anon,authenticated;

create or replace function private.eva_apply_record_command(p_command_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  c public.eva_commands;
  cat public.eva_command_catalog;
  v_id uuid;
  v_record public.eva_operational_records;
  v_status text;
  v_product_id uuid;
begin
  select * into c from public.eva_commands where id=p_command_id for update;
  if not found then raise exception 'Command not found' using errcode='22023'; end if;
  select * into cat from public.eva_command_catalog where command_type=c.command_type and active;
  if not found then raise exception 'Command catalog missing' using errcode='22023'; end if;

  if c.dry_run then
    return jsonb_build_object('mode','DRY_RUN','commandId',c.id,'externalEffects',false);
  end if;

  if cat.mutation_mode='UPSERT_RECORD' then
    v_id:=coalesce(c.aggregate_id,nullif(c.payload->>'id','')::uuid,gen_random_uuid());
    v_status:=coalesce(nullif(c.payload->>'status',''),'OPEN');
    v_product_id:=coalesce(c.product_id,nullif(c.payload->>'productId','')::uuid);

    insert into public.eva_operational_records(
      id,empresa_id,product_id,domain,record_type,external_ref,title,status,owner_user_id,
      customer_id,amount_cents,due_at,metadata,created_by,updated_by
    ) values (
      v_id,c.empresa_id,v_product_id,cat.domain,cat.record_type,
      nullif(c.payload->>'externalRef',''),
      coalesce(nullif(trim(c.payload->>'title'),''),cat.record_type),
      v_status,
      nullif(c.payload->>'ownerUserId','')::uuid,
      nullif(c.payload->>'customerId','')::uuid,
      nullif(c.payload->>'amountCents','')::bigint,
      nullif(c.payload->>'dueAt','')::timestamptz,
      coalesce(c.payload->'metadata','{}'::jsonb),
      c.actor_user_id,c.actor_user_id
    )
    on conflict(id) do update set
      product_id=excluded.product_id,
      external_ref=excluded.external_ref,
      title=excluded.title,
      status=excluded.status,
      owner_user_id=excluded.owner_user_id,
      customer_id=excluded.customer_id,
      amount_cents=excluded.amount_cents,
      due_at=excluded.due_at,
      metadata=excluded.metadata,
      version=public.eva_operational_records.version+1,
      updated_by=c.actor_user_id,
      updated_at=now()
    where public.eva_operational_records.empresa_id=c.empresa_id
    returning * into v_record;

    if v_record.id is null then raise exception 'Cross-company record mutation denied' using errcode='42501'; end if;
    update public.eva_commands set aggregate_id=v_id where id=c.id;
    return jsonb_build_object('record',to_jsonb(v_record),'externalEffects',false);
  end if;

  if cat.mutation_mode='TRANSITION_RECORD' then
    v_id:=coalesce(c.aggregate_id,nullif(c.payload->>'id','')::uuid);
    if v_id is null then raise exception 'Record id required' using errcode='22023'; end if;
    v_status:=nullif(c.payload->>'status','');
    if v_status is null then raise exception 'Target status required' using errcode='22023'; end if;
    update public.eva_operational_records
      set status=v_status,version=version+1,updated_by=c.actor_user_id,updated_at=now()
      where id=v_id and empresa_id=c.empresa_id
      returning * into v_record;
    if not found then raise exception 'Record not found' using errcode='22023'; end if;
    return jsonb_build_object('record',to_jsonb(v_record),'externalEffects',false);
  end if;

  raise exception 'Command requires specialized handler: %',c.command_type using errcode='0A000';
end;
$$;
revoke all on function private.eva_apply_record_command(uuid) from public,anon,authenticated;

create or replace function private.eva_emit_event_for_command(p_command_id uuid,p_result jsonb)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare c public.eva_commands; v_event uuid;
begin
  select * into c from public.eva_commands where id=p_command_id;
  if not found then raise exception 'Command not found for event' using errcode='22023'; end if;
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,
    correlation_id,causation_id,actor_user_id
  ) values (
    c.empresa_id,c.product_id,c.aggregate_type,c.aggregate_id,
    c.command_type || case when c.dry_run then '.simulated' else '.executed' end,
    c.reason_code,
    jsonb_build_object('commandId',c.id,'result',coalesce(p_result,'{}'::jsonb),'dryRun',c.dry_run),
    c.id,c.id,c.actor_user_id
  ) returning id into v_event;
  return v_event;
end;
$$;
revoke all on function private.eva_emit_event_for_command(uuid,jsonb) from public,anon,authenticated;

create or replace function public.eva_command_submit(
  p_empresa_id uuid,
  p_command_type text,
  p_aggregate_type text,
  p_aggregate_id uuid default null,
  p_product_id uuid default null,
  p_payload jsonb default '{}'::jsonb,
  p_reason_code text default 'USER_REQUEST',
  p_idempotency_key text default null,
  p_dry_run boolean default false
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid();
  v_role text:=coalesce(auth.role(),'');
  cat public.eva_command_catalog;
  c public.eva_commands;
  v_result jsonb;
  v_key text;
  v_clevel boolean:=false;
begin
  if v_role<>'service_role' and v_user is null then
    raise exception 'Authenticated EVA actor required' using errcode='42501';
  end if;

  select * into cat from public.eva_command_catalog where command_type=p_command_type and active;
  if not found then raise exception 'Unknown or disabled command type' using errcode='22023'; end if;

  if v_role<>'service_role' and not private.eva_has_capability(p_empresa_id,cat.required_capability,v_user) then
    raise exception 'Missing EVA capability: %',cat.required_capability using errcode='42501';
  end if;

  if p_product_id is not null and not exists(
    select 1 from public.eva_products p where p.id=p_product_id and p.status<>'retired'
  ) then raise exception 'Invalid product context' using errcode='22023'; end if;

  v_key:=coalesce(
    nullif(trim(p_idempotency_key),''),
    md5(concat_ws('|',p_empresa_id::text,p_command_type,coalesce(p_aggregate_id::text,''),coalesce(p_payload::text,'')))
  );

  select * into c from public.eva_commands
    where empresa_id=p_empresa_id and command_type=p_command_type and idempotency_key=v_key;
  if found then
    return jsonb_build_object('command',to_jsonb(c),'replayed',true,'externalEffects',false);
  end if;

  v_clevel:=v_role='service_role' or private.eva_command_actor_is_clevel(v_user);

  insert into public.eva_commands(
    empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id
  ) values (
    p_empresa_id,p_product_id,p_command_type,coalesce(nullif(p_aggregate_type,''),cat.record_type,'record'),p_aggregate_id,
    v_key,coalesce(p_payload,'{}'::jsonb),
    case
      when cat.external_effect then 'BLOCKED'
      when p_dry_run then 'SIMULATED'
      when cat.requires_human_approval and not v_clevel then 'PENDING_APPROVAL'
      else 'EXECUTING'
    end,
    cat.required_capability,cat.risk_class,cat.external_effect,p_dry_run,p_reason_code,v_user
  ) returning * into c;

  if cat.external_effect then
    v_result:=jsonb_build_object('blocked',true,'reason','EXTERNAL_EFFECT_REQUIRES_SEPARATE_GO','externalEffects',false);
    update public.eva_commands set result=v_result,updated_at=now() where id=c.id returning * into c;
    return jsonb_build_object('command',to_jsonb(c),'replayed',false,'externalEffects',false);
  end if;

  if c.status='PENDING_APPROVAL' then
    return jsonb_build_object('command',to_jsonb(c),'requiresHumanApproval',true,'externalEffects',false);
  end if;

  begin
    v_result:=private.eva_apply_record_command(c.id);
    update public.eva_commands
      set status=case when p_dry_run then 'SIMULATED' else 'EXECUTED' end,
          result=v_result,updated_at=now()
      where id=c.id returning * into c;
    perform private.eva_emit_event_for_command(c.id,v_result);
  exception when others then
    update public.eva_commands
      set status='FAILED',result=jsonb_build_object('safeError',left(sqlerrm,400),'externalEffects',false),updated_at=now()
      where id=c.id returning * into c;
    raise;
  end;

  return jsonb_build_object('command',to_jsonb(c),'result',v_result,'replayed',false,'externalEffects',false);
end;
$$;

create or replace function public.eva_command_approve(p_command_id uuid,p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid:=auth.uid(); c public.eva_commands; v_result jsonb;
begin
  if v_user is null then raise exception 'Authenticated EVA actor required' using errcode='42501'; end if;
  select * into c from public.eva_commands where id=p_command_id for update;
  if not found then raise exception 'Command not found' using errcode='22023'; end if;
  if not private.eva_is_member(c.empresa_id,v_user) or not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level approval required in the same company context' using errcode='42501';
  end if;
  if c.status<>'PENDING_APPROVAL' then
    return jsonb_build_object('command',to_jsonb(c),'noop',true,'externalEffects',false);
  end if;
  if c.external_effect then raise exception 'External effect requires separate GO' using errcode='42501'; end if;
  v_result:=private.eva_apply_record_command(c.id);
  update public.eva_commands set
    status='EXECUTED',approved_by=v_user,approved_at=now(),result=v_result,
    payload=payload||jsonb_build_object('approvalReason',left(coalesce(p_reason,''),500)),updated_at=now()
    where id=c.id returning * into c;
  perform private.eva_emit_event_for_command(c.id,v_result);
  return jsonb_build_object('command',to_jsonb(c),'result',v_result,'externalEffects',false);
end;
$$;

-- ---------------------------------------------------------------------------
-- Read models: Context, Customer360, Action Center and typed workspaces.
-- ---------------------------------------------------------------------------
create or replace function public.eva_context_snapshot(
  p_empresa_id uuid,
  p_product_id uuid default null,
  p_customer_id uuid default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare v_user uuid:=auth.uid(); v_runtime jsonb; v_product jsonb;
begin
  if v_user is null or not private.eva_is_member(p_empresa_id,v_user) then
    raise exception 'Context access denied' using errcode='42501';
  end if;
  v_runtime:=public.eva_my_runtime_context(p_empresa_id);
  if p_product_id is not null then
    select to_jsonb(p) into v_product from public.eva_products p where p.id=p_product_id and p.status<>'retired';
    if v_product is null then raise exception 'Product context not found' using errcode='22023'; end if;
  end if;
  return jsonb_build_object(
    'snapshotClass','EVA_CONTEXT','actorUserId',v_user,'empresaId',p_empresa_id,
    'productId',p_product_id,'customerId',p_customer_id,'runtime',v_runtime,'product',v_product,
    'authority',jsonb_build_object(
      'identity','SUPABASE_AUTH','context','EVA_CONTEXT_ENGINE','customer','CRM','finance','FINANCE_V11',
      'rules','EDEN','commands','EVA_COMMAND_BUS','events','EVA_EVENT_LEDGER'
    ),
    'externalEffects',false,'generatedAt',now()
  );
end;
$$;

create or replace function public.eva_customer_360(p_empresa_id uuid,p_customer_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid(); v_customer jsonb; v_aliases jsonb; v_events jsonb; v_records jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,'sales.workspace.read',v_user) then
    raise exception 'Customer360 access denied' using errcode='42501';
  end if;
  select to_jsonb(l) into v_customer from public.crm_leads l where l.id=p_customer_id and l.empresa_id=p_empresa_id;
  if v_customer is null then raise exception 'Customer not found' using errcode='22023'; end if;
  select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at desc),'[]'::jsonb) into v_aliases
    from public.eva_customer_identity_aliases a
    where a.empresa_id=p_empresa_id and a.customer_id=p_customer_id and a.active;
  select coalesce(jsonb_agg(to_jsonb(e) order by e.occurred_at desc),'[]'::jsonb) into v_events
    from (select * from public.eva_event_ledger where empresa_id=p_empresa_id and aggregate_id=p_customer_id order by occurred_at desc limit 100) e;
  select coalesce(jsonb_agg(to_jsonb(r) order by r.updated_at desc),'[]'::jsonb) into v_records
    from (select * from public.eva_operational_records where empresa_id=p_empresa_id and customer_id=p_customer_id order by updated_at desc limit 100) r;
  return jsonb_build_object('customer',v_customer,'aliases',v_aliases,'timeline',v_events,'relatedRecords',v_records,'externalEffects',false);
end;
$$;

create or replace function private.eva_workspace_required_capability(p_workspace text)
returns text
language sql
immutable
as $$
select case
  when p_workspace like 'crm.%' then 'sales.workspace.read'
  when p_workspace in ('work.actions','work.projects') then 'org.read'
  when p_workspace like 'operations.%' then 'org.read'
  when p_workspace like 'finance.%' then 'finance.management.read'
  when p_workspace like 'strategy.%' then 'executive.read'
  when p_workspace like 'people.%' then 'org.read'
  when p_workspace like 'hr.%' then 'hr.read'
  when p_workspace like 'franchise.%' then 'franchise.read.all'
  when p_workspace like 'legal.%' then 'legal.tenders.read'
  when p_workspace like 'governance.%' then 'executive.read'
  when p_workspace like 'integrations.%' then 'integrations.read'
  when p_workspace like 'automation.%' then 'orchestration.read'
  when p_workspace like 'clinic.%' then 'org.read'
  else 'executive.read'
end;
$$;

create or replace function private.eva_workspace_domain(p_workspace text)
returns text
language sql
immutable
as $$
select case split_part(p_workspace,'.',1)
  when 'crm' then 'CRM'
  when 'work' then 'WORK'
  when 'operations' then 'OPERATIONS'
  when 'finance' then 'FINANCE'
  when 'strategy' then 'STRATEGY'
  when 'people' then 'PEOPLE'
  when 'hr' then 'HR'
  when 'franchise' then 'FRANCHISE'
  when 'legal' then 'LEGAL'
  when 'governance' then 'GOVERNANCE'
  when 'integrations' then 'INTEGRATIONS'
  when 'automation' then 'AUTOMATION'
  when 'clinic' then 'CLINIC'
  else upper(split_part(p_workspace,'.',1))
end;
$$;

create or replace function public.eva_operating_workspace_snapshot(
  p_empresa_id uuid,
  p_workspace text,
  p_limit integer default 100
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid();
  v_cap text:=private.eva_workspace_required_capability(p_workspace);
  v_domain text:=private.eva_workspace_domain(p_workspace);
  v_records jsonb; v_actions jsonb; v_events jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_cap,v_user) then
    raise exception 'Workspace access denied: %',p_workspace using errcode='42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(r) order by r.updated_at desc),'[]'::jsonb) into v_records
  from (
    select * from public.eva_operational_records
    where empresa_id=p_empresa_id and domain=v_domain
    order by updated_at desc limit least(greatest(p_limit,1),250)
  ) r;
  select coalesce(jsonb_agg(to_jsonb(a) order by a.priority desc,a.due_at nulls last,a.updated_at desc),'[]'::jsonb) into v_actions
  from (
    select * from public.eva_action_items
    where empresa_id=p_empresa_id and (source_domain=v_domain or owner_user_id=v_user)
      and status not in ('DONE','DISMISSED')
    order by updated_at desc limit 100
  ) a;
  select coalesce(jsonb_agg(to_jsonb(e) order by e.occurred_at desc),'[]'::jsonb) into v_events
  from (
    select * from public.eva_event_ledger
    where empresa_id=p_empresa_id
      and (aggregate_type ilike lower(v_domain)||'%' or event_type ilike lower(v_domain)||'.%')
    order by occurred_at desc limit 50
  ) e;
  return jsonb_build_object(
    'workspace',p_workspace,'domain',v_domain,'requiredCapability',v_cap,
    'records',v_records,'actions',v_actions,'events',v_events,
    'externalEffects',false,'generatedAt',now()
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- RLS / grants. Direct authenticated writes stay denied.
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'eva_products','eva_user_product_access','eva_reason_codes','eva_event_ledger','eva_command_catalog',
    'eva_commands','eva_operational_records','eva_action_items','eva_customer_identity_aliases'
  ] loop
    execute format('alter table public.%I enable row level security',t);
  end loop;
end $$;

revoke insert,update,delete on public.eva_products from authenticated;
revoke insert,update,delete on public.eva_user_product_access from authenticated;
revoke insert,update,delete on public.eva_reason_codes from authenticated;
revoke insert,update,delete on public.eva_event_ledger from authenticated;
revoke insert,update,delete on public.eva_command_catalog from authenticated;
revoke insert,update,delete on public.eva_commands from authenticated;
revoke insert,update,delete on public.eva_operational_records from authenticated;
revoke insert,update,delete on public.eva_action_items from authenticated;
revoke insert,update,delete on public.eva_customer_identity_aliases from authenticated;

grant select on public.eva_products,public.eva_reason_codes,public.eva_command_catalog to authenticated;
grant select on public.eva_user_product_access,public.eva_event_ledger,public.eva_commands,
  public.eva_operational_records,public.eva_action_items,public.eva_customer_identity_aliases to authenticated;

drop policy if exists eva_products_authenticated_read on public.eva_products;
create policy eva_products_authenticated_read on public.eva_products
  for select to authenticated using (status<>'retired');

drop policy if exists eva_reason_codes_read on public.eva_reason_codes;
create policy eva_reason_codes_read on public.eva_reason_codes
  for select to authenticated using (active);

drop policy if exists eva_command_catalog_read on public.eva_command_catalog;
create policy eva_command_catalog_read on public.eva_command_catalog
  for select to authenticated using (active);

drop policy if exists eva_user_product_access_read on public.eva_user_product_access;
create policy eva_user_product_access_read on public.eva_user_product_access
  for select to authenticated using (
    private.eva_is_member(empresa_id,auth.uid())
    and (user_id=auth.uid() or private.eva_has_capability(empresa_id,'org.read',auth.uid()))
  );

drop policy if exists eva_commands_read on public.eva_commands;
create policy eva_commands_read on public.eva_commands
  for select to authenticated using (
    private.eva_is_member(empresa_id,auth.uid())
    and (actor_user_id=auth.uid() or private.eva_has_capability(empresa_id,'executive.read',auth.uid()))
  );

drop policy if exists eva_operational_records_read on public.eva_operational_records;
create policy eva_operational_records_read on public.eva_operational_records
  for select to authenticated using (
    private.eva_has_capability(empresa_id,private.eva_domain_required_capability(domain),auth.uid())
  );

drop policy if exists eva_action_items_read on public.eva_action_items;
create policy eva_action_items_read on public.eva_action_items
  for select to authenticated using (
    owner_user_id=auth.uid()
    or private.eva_has_capability(empresa_id,private.eva_domain_required_capability(source_domain),auth.uid())
  );

drop policy if exists eva_customer_identity_aliases_read on public.eva_customer_identity_aliases;
create policy eva_customer_identity_aliases_read on public.eva_customer_identity_aliases
  for select to authenticated using (private.eva_has_capability(empresa_id,'sales.workspace.read',auth.uid()));

drop policy if exists eva_event_ledger_read on public.eva_event_ledger;
create policy eva_event_ledger_read on public.eva_event_ledger
  for select to authenticated using (
    private.eva_has_capability(
      empresa_id,
      private.eva_domain_required_capability(split_part(upper(aggregate_type),'.',1)),
      auth.uid()
    )
  );

revoke all on function public.eva_command_submit(uuid,text,text,uuid,uuid,jsonb,text,text,boolean) from public,anon;
grant execute on function public.eva_command_submit(uuid,text,text,uuid,uuid,jsonb,text,text,boolean) to authenticated;
revoke all on function public.eva_command_approve(uuid,text) from public,anon;
grant execute on function public.eva_command_approve(uuid,text) to authenticated;
revoke all on function public.eva_context_snapshot(uuid,uuid,uuid) from public,anon;
grant execute on function public.eva_context_snapshot(uuid,uuid,uuid) to authenticated;
revoke all on function public.eva_customer_360(uuid,uuid) from public,anon;
grant execute on function public.eva_customer_360(uuid,uuid) to authenticated;
revoke all on function public.eva_operating_workspace_snapshot(uuid,text,integer) from public,anon;
grant execute on function public.eva_operating_workspace_snapshot(uuid,text,integer) to authenticated;

commit;
