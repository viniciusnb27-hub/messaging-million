-- Hardening for typed Clinic writes and Finance control-period enforcement.
begin;

create or replace function public.eva_clinic_auth_link_upsert(
  p_empresa_id uuid,p_client_id uuid,p_user_id uuid,p_status text default 'ACTIVE',p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid();
  v_id uuid:=gen_random_uuid();
  v_cmd jsonb;
  v_row public.eva_client_auth_links;
begin
  if v_user is null
     or not private.eva_is_member(p_empresa_id,v_user)
     or not private.eva_has_capability(p_empresa_id,'org.manage',v_user)
     or not private.eva_command_actor_is_clevel(v_user) then
    raise exception 'C-Level Clinic auth-link management required' using errcode='42501';
  end if;
  if p_status not in ('ACTIVE','SUSPENDED','REVOKED') then raise exception 'Invalid auth-link status' using errcode='22023'; end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Auth-link reason required' using errcode='22023'; end if;

  v_cmd:=public.eva_command_submit(
    p_empresa_id,'clinic.auth-link.upsert','clinic.auth_link',v_id,null,
    jsonb_build_object(
      'id',v_id,'title','Vínculo Auth ↔ CLIENT','status',p_status,
      'metadata',jsonb_build_object('clientId',p_client_id,'userId',p_user_id,'reason',left(p_reason,500))
    ),
    'CLEVEL_DECISION',v_id::text,false
  );

  insert into public.eva_client_auth_links(id,empresa_id,client_id,user_id,status,created_by)
  values(v_id,p_empresa_id,p_client_id,p_user_id,p_status,v_user)
  on conflict(empresa_id,client_id) do update set
    user_id=excluded.user_id,status=excluded.status,updated_at=now()
  returning * into v_row;

  insert into public.eva_event_ledger(
    empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values(
    p_empresa_id,'clinic.auth_link',v_row.id,'clinic.auth_link.updated','CLEVEL_DECISION',
    jsonb_build_object('clientId',p_client_id,'userId',p_user_id,'status',p_status,'externalEffects',false),v_user
  );

  return jsonb_build_object('command',v_cmd->'command','authLink',to_jsonb(v_row),'externalEffects',false);
end;
$$;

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
  v_period date;
begin
  select * into c from public.eva_commands where id=p_command_id for update;
  if not found then raise exception 'Command not found' using errcode='22023'; end if;
  select * into cat from public.eva_command_catalog where command_type=c.command_type and active;
  if not found then raise exception 'Command catalog missing' using errcode='22023'; end if;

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
revoke all on function public.eva_clinic_auth_link_upsert(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.eva_clinic_auth_link_upsert(uuid,uuid,uuid,text,text) to authenticated;

commit;
