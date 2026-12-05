-- Forward-only cross-seller commercial authority boundary.
-- No new capability, supervisor team write, provider or production activation.
begin;

create or replace function private.eva_assert_commercial_lead_scope(
  p_empresa_id uuid, p_lead_id uuid
) returns void
language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_seller uuid;
  v_service boolean:=coalesce(auth.role(),'')='service_role';
begin
  if not v_service and (
    v_actor is null
    or not private.eva_is_member(p_empresa_id,v_actor)
    or not private.eva_has_capability(p_empresa_id,'sales.pipeline.manage',v_actor)
  ) then
    raise exception 'Commercial authority lead outside actor scope' using errcode='42501';
  end if;

  select assigned_seller_id into v_seller from public.crm_leads
    where id=p_lead_id and empresa_id=p_empresa_id for update;
  if not found or (not v_service
    and not private.eva_is_c_level_owner(v_actor)
    and v_seller is distinct from v_actor) then
    raise exception 'Commercial authority lead outside actor scope' using errcode='42501';
  end if;
end;
$$;
revoke all on function private.eva_assert_commercial_lead_scope(uuid,uuid)
  from public,anon,authenticated;

-- Defense at the typed record sink: another generic command type must not
-- overwrite a commercial attribution record belonging to a different seller.
create or replace function private.eva_guard_commercial_authority_record()
returns trigger language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
begin
  if TG_OP='UPDATE' and OLD.record_type='LEAD_COMMERCIAL_AUTHORITY' then
    perform private.eva_assert_commercial_lead_scope(OLD.empresa_id,OLD.id);
    if NEW.id is distinct from OLD.id or NEW.empresa_id is distinct from OLD.empresa_id
       or NEW.record_type is distinct from OLD.record_type or NEW.domain is distinct from OLD.domain then
      raise exception 'Commercial authority record identity is immutable' using errcode='42501';
    end if;
  end if;
  if NEW.record_type='LEAD_COMMERCIAL_AUTHORITY' then
    if NEW.customer_id is distinct from NEW.id or NEW.domain<>'CRM' then
      raise exception 'Commercial authority target identifiers must agree' using errcode='22023';
    end if;
    perform private.eva_assert_commercial_lead_scope(NEW.empresa_id,NEW.id);
  end if;
  return NEW;
end;
$$;
revoke all on function private.eva_guard_commercial_authority_record() from public,anon,authenticated;
create trigger eva_commercial_authority_record_scope
  before insert or update on public.eva_operational_records
  for each row execute function private.eva_guard_commercial_authority_record();

-- Legacy CRM admin DML must not bypass the commercial command's narrower
-- capability/portfolio boundary. Unrelated lead fields and transfers are unchanged.
create or replace function private.eva_guard_commercial_lead_write()
returns trigger language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
begin
  perform private.eva_assert_commercial_lead_scope(OLD.empresa_id,OLD.id);
  return NEW;
end;
$$;
revoke all on function private.eva_guard_commercial_lead_write() from public,anon,authenticated;
create trigger eva_commercial_lead_write_scope
  before update on public.crm_leads
  for each row when (
    OLD.operational_owner is distinct from NEW.operational_owner
    or OLD.sale_actor is distinct from NEW.sale_actor
    or OLD.commercial_attribution is distinct from NEW.commercial_attribution
  ) execute function private.eva_guard_commercial_lead_write();

create or replace function public.eva_crm_set_commercial_authority(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_operational_owner text,
  p_sale_actor text,
  p_commercial_attribution text,
  p_idempotency_key text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_lead public.crm_leads;
  v_command jsonb;
  v_key text;
begin
  if v_actor is null
    or not private.eva_is_member(p_empresa_id, v_actor)
    or not private.eva_has_capability(p_empresa_id, 'sales.pipeline.manage', v_actor) then
    raise exception 'Sales pipeline management capability required' using errcode = '42501';
  end if;
  if p_operational_owner not in ('EVA', 'USER', 'TEAM', 'UNASSIGNED')
    or p_sale_actor not in ('EVA', 'USER', 'HYBRID', 'UNKNOWN')
    or p_commercial_attribution not in ('EVA_DIRECT', 'EVA_ASSISTED', 'HUMAN_DIRECT', 'PARTNER', 'FRANCHISE', 'UNKNOWN') then
    raise exception 'Invalid commercial authority values' using errcode = '22023';
  end if;
  if (p_commercial_attribution = 'EVA_DIRECT' and p_sale_actor <> 'EVA')
    or (p_commercial_attribution = 'HUMAN_DIRECT' and p_sale_actor <> 'USER')
    or (p_commercial_attribution = 'EVA_ASSISTED' and p_sale_actor <> 'HYBRID') then
    raise exception 'Commercial attribution and sale actor conflict' using errcode = '22023';
  end if;

  select * into v_lead
  from public.crm_leads lead
  where lead.id = p_lead_id and lead.empresa_id = p_empresa_id
  for update;
  if not found then raise exception 'CRM lead not found in the company' using errcode = '22023'; end if;

  perform private.eva_assert_commercial_lead_scope(p_empresa_id, p_lead_id);

  v_key := coalesce(nullif(trim(p_idempotency_key), ''),
    'commercial-authority:' || p_lead_id::text || ':' || p_operational_owner || ':' || p_sale_actor || ':' || p_commercial_attribution);
  v_command := public.eva_command_submit(
    p_empresa_id, 'crm.lead.commercial-authority.set', 'crm.lead', p_lead_id, null,
    jsonb_build_object(
      'id', p_lead_id, 'title', 'Governed commercial authority update',
      'status', 'APPLIED', 'ownerUserId', case when p_operational_owner = 'USER' then v_lead.assigned_seller_id else null end,
      'customerId', p_lead_id,
      'metadata', jsonb_build_object(
        'operationalOwner', p_operational_owner, 'saleActor', p_sale_actor,
        'commercialAttribution', p_commercial_attribution, 'externalEffects', false
      )
    ), 'BUSINESS_RULE', v_key, false
  );

  update public.crm_leads
  set operational_owner = p_operational_owner,
      sale_actor = p_sale_actor,
      commercial_attribution = p_commercial_attribution,
      updated_at = now()
  where id = v_lead.id and empresa_id = p_empresa_id;

  insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (
    p_empresa_id, p_lead_id, v_actor, 'eva_command_bus', 'commercial_authority_set',
    jsonb_build_object('operationalOwner', p_operational_owner, 'saleActor', p_sale_actor,
      'commercialAttribution', p_commercial_attribution, 'externalEffects', false)
  );

  return jsonb_build_object(
    'command', v_command->'command', 'leadId', p_lead_id,
    'operationalOwner', p_operational_owner, 'saleActor', p_sale_actor,
    'commercialAttribution', p_commercial_attribution, 'externalEffects', false
  );
end;
$$;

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

  -- Authorize the canonical commercial target before idempotency lookup as well
  -- as writes. A replay is not an authorization grant after portfolio transfer.
  if p_command_type='crm.lead.commercial-authority.set' then
    if coalesce(p_aggregate_id,nullif(p_payload->>'id','')::uuid) is null
       or (p_aggregate_id is not null and nullif(p_payload->>'id','') is not null
           and p_aggregate_id<>nullif(p_payload->>'id','')::uuid)
       or (nullif(p_payload->>'customerId','') is not null
           and coalesce(p_aggregate_id,nullif(p_payload->>'id','')::uuid)<>nullif(p_payload->>'customerId','')::uuid) then
      raise exception 'Commercial authority target identifiers must agree' using errcode='22023';
    end if;
    perform private.eva_assert_commercial_lead_scope(
      p_empresa_id, coalesce(p_aggregate_id,nullif(p_payload->>'id','')::uuid)
    );
  end if;

  v_key:=coalesce(
    nullif(trim(p_idempotency_key),''),
    md5(concat_ws('|',p_empresa_id::text,p_command_type,coalesce(p_aggregate_id::text,''),coalesce(p_payload::text,'')))
  );

  select * into c from public.eva_commands
    where empresa_id=p_empresa_id and command_type=p_command_type and idempotency_key=v_key;
  if found then
    if p_command_type='crm.lead.commercial-authority.set' then
      if c.aggregate_id is distinct from coalesce(p_aggregate_id,nullif(p_payload->>'id','')::uuid) then
        raise exception 'Commercial authority replay target must agree' using errcode='22023';
      end if;
      perform private.eva_assert_commercial_lead_scope(c.empresa_id,c.aggregate_id);
    end if;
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
      when cat.requires_human_approval and (not v_clevel or p_command_type='finance.governed-semantics.upsert') then 'PENDING_APPROVAL'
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

create or replace function private.eva_apply_record_command(p_command_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  c public.eva_commands;
  cat public.eva_command_catalog;
  v_id uuid;
  v_record public.eva_operational_records;
  v_status text;
  v_product_id uuid;
  v_period date;
begin
  select * into c from public.eva_commands where id=p_command_id for update;
  if not found then raise exception 'Command not found' using errcode='22023'; end if;
  select * into cat from public.eva_command_catalog where command_type=c.command_type and active;
  if not found then raise exception 'Command catalog missing' using errcode='22023'; end if;

  if c.command_type='finance.governed-semantics.upsert' then
    perform private.eva_finance_validate_governed_semantics(c.payload);
  end if;

  if c.dry_run then
    return jsonb_build_object('mode','DRY_RUN','commandId',c.id,'externalEffects',false);
  end if;

  if cat.domain='FINANCE' then
    v_period:=coalesce(nullif(c.payload#>>'{metadata,periodMonth}','')::date,current_date);
    if not private.eva_finance_period_is_open(c.empresa_id,v_period) then
      raise exception 'Finance period is locked for this command' using errcode='42501';
    end if;
  end if;

  if cat.mutation_mode='UPSERT_RECORD' then
    v_id:=coalesce(c.aggregate_id,nullif(c.payload->>'id','')::uuid,gen_random_uuid());

    -- A governed semantic may amend only its own typed control record.  Without
    -- this boundary, the generic upsert would allow a same-company aggregate id
    -- from another domain to be overwritten as FINANCE/GOVERNED_SEMANTICS.
    if c.command_type='finance.governed-semantics.upsert' then
      if c.aggregate_id is not null
         and nullif(c.payload->>'id','') is not null
         and c.aggregate_id<>nullif(c.payload->>'id','')::uuid then
        raise exception 'Governed finance semantic target identifiers must agree' using errcode='22023';
      end if;
      if exists(
        select 1
          from public.eva_operational_records r
         where r.id=v_id
           and (
             r.empresa_id<>c.empresa_id
             or r.domain<>'FINANCE'
             or r.record_type<>'GOVERNED_SEMANTICS'
           )
      ) then
        raise exception 'Governed finance semantics may only mutate FINANCE/GOVERNED_SEMANTICS records in the same company' using errcode='42501';
      end if;
    end if;

    v_status:=coalesce(nullif(c.payload->>'status',''),'OPEN');
    v_product_id:=coalesce(c.product_id,nullif(c.payload->>'productId','')::uuid);

    insert into public.eva_operational_records(
      id,empresa_id,product_id,domain,record_type,external_ref,title,status,owner_user_id,
      customer_id,amount_cents,due_at,metadata,created_by,updated_by
    ) values(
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
      -- Atomic conflict predicate: a pre-existing untyped/partner UUID must
      -- not absorb commercial metadata and evade the typed-record guard.
      and (c.command_type<>'crm.lead.commercial-authority.set' or (
        public.eva_operational_records.domain='CRM'
        and public.eva_operational_records.record_type='LEAD_COMMERCIAL_AUTHORITY'
      ))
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

commit;
