-- Governed CRM lifecycle commands for the canonical Eden seller and CS rules.
-- Internal records only: this migration neither dispatches a provider message nor
-- creates a payment, settlement, checkout, or external effect.
begin;

alter table public.crm_leads
  add column if not exists routed_product_id uuid references public.eva_products(id) on delete restrict;

create table if not exists private.eva_sales_seller_routing_presence (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  seller_user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'offline' check (status in ('available','away','offline')),
  available_until timestamptz,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (empresa_id,seller_user_id),
  check (available_until is null or available_until > updated_at)
);

revoke all on private.eva_sales_seller_routing_presence from public,anon,authenticated;
grant all on private.eva_sales_seller_routing_presence to service_role;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('crm.seller.presence.upsert','CRM','SELLER_PRESENCE','UPSERT_RECORD','sales.workspace.read','MEDIUM',false,false),
  ('crm.lead.round-robin.assign','CRM','LEAD_ASSIGNMENT','UPSERT_RECORD','sales.pipeline.manage','HIGH',false,false),
  ('customer.cs.touchpoint.upsert','CUSTOMER','CS_TOUCHPOINT','UPSERT_RECORD','sales.pipeline.manage','MEDIUM',false,false),
  ('crm.expansion.opportunity.create','CRM','EXPANSION_OPPORTUNITY','UPSERT_RECORD','sales.proposal.manage','HIGH',false,false)
on conflict(command_type) do update set
  domain=excluded.domain,
  record_type=excluded.record_type,
  mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,
  risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,
  external_effect=excluded.external_effect,
  active=true;

create or replace function public.eva_sales_set_routing_presence(
  p_empresa_id uuid,
  p_seller_user_id uuid,
  p_status text,
  p_available_until timestamptz default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid:=auth.uid();
  v_command jsonb;
  v_presence private.eva_sales_seller_routing_presence;
begin
  if v_actor is null or not private.eva_is_member(p_empresa_id,v_actor) then
    raise exception 'CRM routing presence requires an authenticated company member' using errcode='42501';
  end if;
  if p_status not in ('available','away','offline') then
    raise exception 'Invalid routing presence status' using errcode='22023';
  end if;
  if p_available_until is not null and p_available_until <= now() then
    raise exception 'Routing availability must end in the future' using errcode='22023';
  end if;
  if p_seller_user_id<>v_actor
     and not private.eva_has_capability(p_empresa_id,'sales.pipeline.manage',v_actor) then
    raise exception 'Only sales management can update another seller presence' using errcode='42501';
  end if;
  if p_seller_user_id=v_actor
     and not private.eva_has_capability(p_empresa_id,'sales.workspace.read',v_actor) then
    raise exception 'Seller workspace capability required for routing presence' using errcode='42501';
  end if;
  if not exists(
    select 1 from public.crm_empresa_members m
    where m.empresa_id=p_empresa_id and m.user_id=p_seller_user_id and m.active
  ) then
    raise exception 'Seller is not active in the company' using errcode='22023';
  end if;

  v_command:=public.eva_command_submit(
    p_empresa_id,'crm.seller.presence.upsert','seller.routing_presence',p_seller_user_id,null,
    jsonb_build_object(
      'id',p_seller_user_id,'title','Seller routing presence','status',upper(p_status),
      'ownerUserId',p_seller_user_id,
      'metadata',jsonb_build_object('presence',p_status,'availableUntil',p_available_until,'externalEffects',false)
    ),
    'BUSINESS_RULE',
    'seller-presence:'||p_seller_user_id::text||':'||p_status||':'||coalesce(p_available_until::text,'open'),
    false
  );

  insert into private.eva_sales_seller_routing_presence(
    empresa_id,seller_user_id,status,available_until,updated_by,updated_at
  ) values(
    p_empresa_id,p_seller_user_id,p_status,p_available_until,v_actor,now()
  ) on conflict(empresa_id,seller_user_id) do update set
    status=excluded.status,
    available_until=excluded.available_until,
    updated_by=excluded.updated_by,
    updated_at=excluded.updated_at
  returning * into v_presence;

  return jsonb_build_object('command',v_command->'command','presence',to_jsonb(v_presence),'externalEffects',false);
end;
$$;

create or replace function public.eva_crm_round_robin_assign(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_product_id uuid,
  p_idempotency_key text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid:=auth.uid();
  v_lead public.crm_leads;
  v_product public.eva_products;
  v_last_index integer;
  v_seller_id uuid;
  v_position integer;
  v_command jsonb;
  v_key text;
begin
  if v_actor is null
     or not private.eva_is_member(p_empresa_id,v_actor)
     or not private.eva_has_capability(p_empresa_id,'sales.pipeline.manage',v_actor) then
    raise exception 'Sales pipeline management capability required' using errcode='42501';
  end if;
  if p_product_id is null then
    raise exception 'Product context is required for round-robin assignment' using errcode='22023';
  end if;
  select * into v_product
  from public.eva_products p
  where p.id=p_product_id and p.status='active' and p.sales_enabled;
  if not found then
    raise exception 'Active sellable product context required' using errcode='22023';
  end if;

  select * into v_lead
  from public.crm_leads l
  where l.id=p_lead_id and l.empresa_id=p_empresa_id and l.lifecycle_status in ('active','qualified')
  for update;
  if not found then
    raise exception 'Active CRM lead not found in the company' using errcode='22023';
  end if;
  if v_lead.assigned_seller_id is not null then
    raise exception 'Lead already has an owner; use an authorized transfer instead' using errcode='42501';
  end if;

  insert into public.pipeline_rr_state(pipeline_id,last_index,empresa_id)
  values(v_lead.pipeline_id,-1,p_empresa_id)
  on conflict(pipeline_id) do nothing;
  select last_index into v_last_index
  from public.pipeline_rr_state
  where pipeline_id=v_lead.pipeline_id and empresa_id=p_empresa_id
  for update;
  if not found then
    raise exception 'CRM round-robin state is unavailable' using errcode='55000';
  end if;

  with eligible as (
    select ps.seller_id,ps.position
    from public.pipeline_sellers ps
    join private.eva_sales_seller_profiles profile
      on profile.empresa_id=p_empresa_id
     and profile.seller_user_id=ps.seller_id
     and profile.active
    join private.eva_sales_seller_routing_presence presence
      on presence.empresa_id=p_empresa_id
     and presence.seller_user_id=ps.seller_id
     and presence.status='available'
     and (presence.available_until is null or presence.available_until>now())
    join public.eva_user_product_access product_access
      on product_access.empresa_id=p_empresa_id
     and product_access.user_id=ps.seller_id
     and product_access.product_id=p_product_id
     and product_access.access_status='enabled'
     and product_access.can_sell
     and product_access.valid_from<=now()
     and (product_access.valid_until is null or product_access.valid_until>now())
    where ps.pipeline_id=v_lead.pipeline_id
      and ps.empresa_id=p_empresa_id
      and (
        select count(*)
        from public.crm_leads open_lead
        where open_lead.empresa_id=p_empresa_id
          and open_lead.assigned_seller_id=ps.seller_id
          and open_lead.lifecycle_status in ('active','qualified')
      ) < profile.max_open_leads
      and (
        select count(*)
        from public.crm_leads new_assignment
        where new_assignment.empresa_id=p_empresa_id
          and new_assignment.assigned_seller_id=ps.seller_id
          and new_assignment.seller_assigned_at>=now()-interval '1 hour'
      ) < profile.max_new_assignments_per_hour
      and not exists(
        select 1
        from public.crm_leads overdue_lead
        where overdue_lead.empresa_id=p_empresa_id
          and overdue_lead.assigned_seller_id=ps.seller_id
          and overdue_lead.lifecycle_status in ('active','qualified')
          and overdue_lead.next_action_at is not null
          and overdue_lead.next_action_at<now()
      )
  )
  select seller_id,position into v_seller_id,v_position
  from eligible
  order by case when position>v_last_index then 0 else 1 end,position,seller_id
  limit 1;

  if v_seller_id is null then
    raise exception 'No seller meets presence, capacity, SLA, and product routing requirements' using errcode='55000';
  end if;

  v_key:=coalesce(nullif(trim(p_idempotency_key),''),'lead-round-robin:'||p_lead_id::text||':'||p_product_id::text);
  v_command:=public.eva_command_submit(
    p_empresa_id,'crm.lead.round-robin.assign','crm.lead',p_lead_id,p_product_id,
    jsonb_build_object(
      'id',p_lead_id,'title','Governed round-robin lead assignment','status','ASSIGNED',
      'ownerUserId',v_seller_id,'customerId',p_lead_id,
      'metadata',jsonb_build_object(
        'sellerUserId',v_seller_id,'position',v_position,'productId',p_product_id,
        'routingRequirements',jsonb_build_array('presence','capacity','sla','product'),
        'externalEffects',false
      )
    ),
    'BUSINESS_RULE',v_key,false
  );

  update public.crm_leads
  set assigned_seller_id=v_seller_id,
      seller_assigned_at=now(),
      lead_queue_id=null,
      routed_product_id=p_product_id,
      updated_at=now()
  where id=v_lead.id
    and empresa_id=p_empresa_id
    and assigned_seller_id is null;
  if not found then
    raise exception 'Lead assignment changed during governed routing' using errcode='40001';
  end if;
  update public.pipeline_rr_state
  set last_index=v_position
  where pipeline_id=v_lead.pipeline_id and empresa_id=p_empresa_id;
  insert into public.crm_lead_audit_events(empresa_id,lead_id,actor_user_id,source,action,metadata)
  values(
    p_empresa_id,v_lead.id,v_actor,'eva_command_bus','lead_round_robin_assigned',
    jsonb_build_object('sellerUserId',v_seller_id,'position',v_position,'productId',p_product_id,'externalEffects',false)
  );

  return jsonb_build_object(
    'command',v_command->'command','leadId',v_lead.id,'sellerUserId',v_seller_id,
    'position',v_position,'externalEffects',false
  );
end;
$$;

create or replace function public.eva_customer_success_schedule_cadence(
  p_empresa_id uuid,
  p_customer_id uuid,
  p_anchor_at timestamptz default now(),
  p_product_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid:=auth.uid();
  v_customer public.crm_leads;
  v_step text;
  v_due_at timestamptz;
  v_command jsonb;
  v_commands jsonb:='[]'::jsonb;
  v_anchor_key text;
begin
  if v_actor is null
     or not private.eva_is_member(p_empresa_id,v_actor)
     or not private.eva_has_capability(p_empresa_id,'sales.pipeline.manage',v_actor) then
    raise exception 'Sales pipeline management capability required for CS cadence' using errcode='42501';
  end if;
  if p_anchor_at is null then
    raise exception 'CS cadence anchor is required' using errcode='22023';
  end if;
  select * into v_customer
  from public.crm_leads l
  where l.id=p_customer_id and l.empresa_id=p_empresa_id and l.lifecycle_status in ('active','qualified','converted')
  limit 1;
  if not found then
    raise exception 'Customer CRM identity is not active in the company' using errcode='22023';
  end if;
  v_anchor_key:=to_char(p_anchor_at at time zone 'UTC','YYYYMMDD"T"HH24MISS');
  foreach v_step in array array['D1','D7','D30','QUARTERLY'] loop
    v_due_at:=case v_step
      when 'D1' then p_anchor_at+interval '1 day'
      when 'D7' then p_anchor_at+interval '7 days'
      when 'D30' then p_anchor_at+interval '30 days'
      else p_anchor_at+interval '3 months'
    end;
    v_command:=public.eva_command_submit(
      p_empresa_id,'customer.cs.touchpoint.upsert','customer.cs_touchpoint',gen_random_uuid(),p_product_id,
      jsonb_build_object(
        'title','Customer Success '||v_step,'status','OPEN','customerId',p_customer_id,
        'dueAt',v_due_at,
        'metadata',jsonb_build_object('cadence',v_step,'anchorAt',p_anchor_at,'externalEffects',false)
      ),
      'BUSINESS_RULE','cs-cadence:'||p_customer_id::text||':'||v_anchor_key||':'||v_step,false
    );
    v_commands:=v_commands||jsonb_build_array(v_command->'command');
  end loop;
  return jsonb_build_object('customerId',p_customer_id,'anchorAt',p_anchor_at,'commands',v_commands,'externalEffects',false);
end;
$$;

create or replace function public.eva_crm_create_expansion_opportunity(
  p_empresa_id uuid,
  p_customer_id uuid,
  p_source_contract_id uuid,
  p_product_id uuid,
  p_title text,
  p_idempotency_key text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid:=auth.uid();
  v_contract public.eva_finance_contracts;
  v_product public.eva_products;
  v_id uuid:=gen_random_uuid();
  v_key text;
begin
  if v_actor is null
     or not private.eva_is_member(p_empresa_id,v_actor)
     or not private.eva_has_capability(p_empresa_id,'sales.proposal.manage',v_actor) then
    raise exception 'Sales proposal management capability required for expansion' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_title,'')),'') is null then
    raise exception 'Expansion opportunity title is required' using errcode='22023';
  end if;
  select * into v_contract
  from public.eva_finance_contracts c
  where c.id=p_source_contract_id
    and c.empresa_id=p_empresa_id
    and c.source_lead_id=p_customer_id
    and c.status in ('active','suspended');
  if not found then
    raise exception 'Expansion requires an active customer contract in the same company' using errcode='22023';
  end if;
  select * into v_product
  from public.eva_products p
  where p.id=p_product_id and p.status='active' and p.sales_enabled;
  if not found then
    raise exception 'Expansion requires an active sellable product' using errcode='22023';
  end if;
  v_key:=coalesce(nullif(trim(p_idempotency_key),''),'expansion:'||p_source_contract_id::text||':'||p_product_id::text);
  return public.eva_command_submit(
    p_empresa_id,'crm.expansion.opportunity.create','crm.expansion_opportunity',v_id,p_product_id,
    jsonb_build_object(
      'id',v_id,'title',left(trim(p_title),200),'status','OPEN','customerId',p_customer_id,
      'externalRef','expansion:'||p_source_contract_id::text,
      'metadata',jsonb_build_object(
        'sourceContractId',p_source_contract_id,'kind','EXPANSION','silentContractChange',false,'externalEffects',false
      )
    ),
    'BUSINESS_RULE',v_key,false
  );
end;
$$;

revoke all on function public.eva_sales_set_routing_presence(uuid,uuid,text,timestamptz) from public,anon;
revoke all on function public.eva_crm_round_robin_assign(uuid,uuid,uuid,text) from public,anon;
revoke all on function public.eva_customer_success_schedule_cadence(uuid,uuid,timestamptz,uuid) from public,anon;
revoke all on function public.eva_crm_create_expansion_opportunity(uuid,uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.eva_sales_set_routing_presence(uuid,uuid,text,timestamptz) to authenticated;
grant execute on function public.eva_crm_round_robin_assign(uuid,uuid,uuid,text) to authenticated;
grant execute on function public.eva_customer_success_schedule_cadence(uuid,uuid,timestamptz,uuid) to authenticated;
grant execute on function public.eva_crm_create_expansion_opportunity(uuid,uuid,uuid,uuid,text,text) to authenticated;

commit;
