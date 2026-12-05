-- Governed, internal-only finance semantics from the canonical Éden contract.
-- This adds a typed control plane on top of the existing Finance V11 authority;
-- it never creates a payment, payout, provider settlement, or second ledger.
begin;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values (
  'finance.governed-semantics.upsert','FINANCE','GOVERNED_SEMANTICS','UPSERT_RECORD',
  'finance.management.manage','CRITICAL',true,false
)
on conflict(command_type) do update set
  domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
  required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=excluded.external_effect,active=true;

create or replace function private.eva_finance_validate_governed_semantics(p_payload jsonb)
returns void
language plpgsql
immutable
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_metadata jsonb:=coalesce(p_payload->'metadata','{}'::jsonb);
  v_definition jsonb:=coalesce(v_metadata->'definition','{}'::jsonb);
  v_key text:=v_metadata->>'semanticKey';
  v_class text:=v_metadata->>'classification';
  v_status text:=v_metadata->>'status';
  v_owners jsonb;
begin
  if p_payload->>'amountCents' is not null
     or coalesce((v_metadata->>'externalEffects')::boolean,true) then
    raise exception 'Governed finance semantics are internal controls only' using errcode='22023';
  end if;
  if nullif(trim(coalesce(v_metadata->>'sourceRef','')),'') is null
     or coalesce((v_metadata->>'version')::integer,0)<1 then
    raise exception 'Governed finance semantic source and version are required' using errcode='22023';
  end if;

  case v_key
    when 'MOBIMEDICAL_RECEIVED_NET_30_70' then
      if v_class<>'REVENUE_ALLOCATION_POLICY'
         or v_status<>'APPROVED_PRINCIPLE'
         or v_definition->>'calculationBase'<>'CASH_RECEIVED_NET_OF_TAXES_AND_APPROVED_DEDUCTIONS'
         or v_definition->>'beforePaymentReconciliation'<>'PROJECTION_ONLY'
         or v_definition->>'afterReconciliation'<>'FREEZE_CALCULATION_SNAPSHOT'
         or v_definition->>'partyMapping'<>'APPROVED_PRODUCT_CONTRACT_CONFIGURATION'
         or coalesce((v_definition->>'partyMappingEffectiveDatesRequired')::boolean,false) is not true
         or coalesce((v_definition->>'postingWithoutPartyMapping')::boolean,true) is not false then
        raise exception 'Invalid MobiMedical received-net 30/70 governed definition' using errcode='22023';
      end if;
    when 'DISTRIBUTION_WATERFALL' then
      if v_class<>'PROFIT_DISTRIBUTION'
         or v_status<>'INTERNAL_PREPARATION_ONLY'
         or coalesce((v_definition->>'periodCloseRequired')::boolean,false) is not true
         or coalesce((v_definition->>'reconciliationRequired')::boolean,false) is not true
         or coalesce((v_definition->>'taxObligationsRequired')::boolean,false) is not true
         or coalesce((v_definition->>'reserveRequired')::boolean,false) is not true
         or coalesce((v_definition->>'debtRequired')::boolean,false) is not true
         or coalesce((v_definition->>'makerCheckerRequired')::boolean,false) is not true
         or coalesce((v_definition->>'externalSettlementAllowed')::boolean,true) is not false then
        raise exception 'Invalid governed distribution waterfall definition' using errcode='22023';
      end if;
    when 'YATTA_EQUITY' then
      v_owners:=v_definition->'owners';
      if v_class<>'EQUITY_OWNERSHIP'
         or jsonb_typeof(v_owners)<>'array'
         or jsonb_array_length(v_owners)<>2
         or not exists(select 1 from jsonb_array_elements(v_owners) x where x->>'partyCode'='EDERSON_JUNIOR' and (x->>'shareBps')::integer=7500)
         or not exists(select 1 from jsonb_array_elements(v_owners) x where x->>'partyCode'='DANIEL_ELIAS_FERREIRA' and (x->>'shareBps')::integer=2500)
         or (select coalesce(sum((x->>'shareBps')::integer),0) from jsonb_array_elements(v_owners) x)<>10000
         or coalesce((v_definition->>'createsPayable')::boolean,true) is not false then
        raise exception 'Invalid Yatta equity governed definition' using errcode='22023';
      end if;
    when 'YATTA_DISTRIBUTABLE_PROFIT' then
      if v_class<>'PROFIT_DISTRIBUTION'
         or (v_definition->>'financialReserveBps')::integer<>5000
         or (v_definition->>'shareholderPoolBps')::integer<>5000
         or (v_definition#>>'{shareholderPoolSplit,edersonJuniorBps}')::integer<>7500
         or (v_definition#>>'{shareholderPoolSplit,danielEliasFerreiraBps}')::integer<>2500
         or coalesce((v_definition->>'externalSettlementAllowed')::boolean,true) is not false then
        raise exception 'Invalid Yatta distributable-profit governed definition' using errcode='22023';
      end if;
    when 'MOBIPEDIDOS_OWNERSHIP' then
      if v_class<>'EQUITY_OWNERSHIP'
         or (v_definition#>>'{yatta,numerator}')::integer<>2
         or (v_definition#>>'{yatta,denominator}')::integer<>3
         or (v_definition#>>'{michael,numerator}')::integer<>1
         or (v_definition#>>'{michael,denominator}')::integer<>3
         or coalesce((v_definition->>'createsPayable')::boolean,true) is not false then
        raise exception 'Invalid MobiPedidos ownership governed definition' using errcode='22023';
      end if;
    when 'MOBIPEDIDOS_DEBT_TO_YATTA' then
      if v_class<>'INTERCOMPANY_REIMBURSABLE_CONTRIBUTION'
         or (v_definition->>'principalCents')::bigint<>1000000
         or (v_definition#>>'{origin,edersonJuniorCents}')::bigint<>500000
         or (v_definition#>>'{origin,danielEliasFerreiraCents}')::bigint<>500000
         or v_definition->>'creditorScope'<>'YATTA'
         or coalesce((v_definition->>'priorityBeforeProfitDistribution')::boolean,false) is not true
         or coalesce((v_definition->>'automaticSettlementAllowed')::boolean,true) is not false then
        raise exception 'Invalid MobiPedidos debt governed definition' using errcode='22023';
      end if;
    when 'MOBIMEDICAL_MANAGER_COMPENSATION' then
      if v_class<>'MANAGEMENT_VARIABLE_COMPENSATION'
         or v_status<>'BASIS_DEFINITION_PENDING'
         or v_definition->>'beneficiaryCode'<>'MICHAEL'
         or v_definition->>'roleCode'<>'GERENTE_COMERCIAL'
         or (v_definition->>'rateBps')::integer<>1000
         or v_definition->>'basis'<>'NET_PROFIT_MOBIMEDICAL'
         or coalesce((v_definition->>'roleActiveRequired')::boolean,false) is not true
         or coalesce((v_definition->>'equity')::boolean,false) is not false
         or coalesce((v_definition->>'salesCommission')::boolean,false) is not false
         or coalesce((v_definition->>'definitivePostingAllowed')::boolean,true) is not false then
        raise exception 'Invalid MobiMedical management compensation governed definition' using errcode='22023';
      end if;
    when 'BUSINESS_FINANCING_40000' then
      if v_class<>'EXTERNAL_FINANCING_DEBT'
         or v_status<>'PENDING_DETAILS'
         or (v_definition->>'principalInformedCents')::bigint<>4000000
         or coalesce((v_definition->>'termsInvented')::boolean,true) is not false
         or coalesce((v_definition->>'definitivePostingAllowed')::boolean,true) is not false
         or coalesce((v_definition->>'externalSettlementAllowed')::boolean,true) is not false then
        raise exception 'Invalid business financing governed definition' using errcode='22023';
      end if;
    else
      raise exception 'Unknown governed finance semantic key: %',coalesce(v_key,'') using errcode='22023';
  end case;
end;
$$;
revoke all on function private.eva_finance_validate_governed_semantics(jsonb) from public,anon,authenticated;

-- The generic Command Bus is the single mutation entrance. The finance semantic
-- command is additionally validated before its record can be materialized.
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

-- Finance semantics always remain two-person maker-checker controls, including
-- when the maker happens to be C-Level.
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
  if c.command_type='finance.governed-semantics.upsert'
     and not private.eva_has_capability(c.empresa_id,'finance.management.manage',v_user) then
    raise exception 'Finance governed semantics approval requires finance.management.manage capability' using errcode='42501';
  end if;
  if c.command_type='finance.governed-semantics.upsert' and c.actor_user_id=v_user then
    raise exception 'Finance governed semantics require a distinct maker and checker' using errcode='42501';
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

revoke all on function public.eva_command_submit(uuid,text,text,uuid,uuid,jsonb,text,text,boolean) from public,anon;
grant execute on function public.eva_command_submit(uuid,text,text,uuid,uuid,jsonb,text,text,boolean) to authenticated;
revoke all on function public.eva_command_approve(uuid,text) from public,anon;
grant execute on function public.eva_command_approve(uuid,text) to authenticated;

commit;
