-- Bilateral intercompany control commands.
-- This is a reconciliation/control authority only; it never posts cash or creates a second ledger.

begin;

create or replace function public.eva_intercompany_pair_upsert(
  p_empresa_id uuid,
  p_counterparty_empresa_id uuid,
  p_period_month date,
  p_source_reference text,
  p_amount_cents bigint,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_period date:=date_trunc('month',p_period_month)::date;
  v_pair_key text;
  v_left public.eva_intercompany_controls;
  v_right public.eva_intercompany_controls;
begin
  if v_actor is null
     or not private.eva_command_actor_is_clevel(v_actor)
     or not private.eva_has_capability(p_empresa_id,'finance.management.manage',v_actor)
     or not private.eva_has_capability(p_counterparty_empresa_id,'finance.management.manage',v_actor) then
    raise exception 'C-Level finance authority is required in both companies' using errcode='42501';
  end if;
  if p_empresa_id=p_counterparty_empresa_id then raise exception 'Counterparty must be another company' using errcode='22023'; end if;
  if p_amount_cents<=0 then raise exception 'Intercompany amount must be positive' using errcode='22023'; end if;
  if nullif(trim(coalesce(p_source_reference,'')),'') is null or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Source reference and reason are required' using errcode='22023';
  end if;
  if not private.eva_finance_period_is_open(p_empresa_id,v_period)
     or not private.eva_finance_period_is_open(p_counterparty_empresa_id,v_period) then
    raise exception 'Intercompany period is locked in at least one company' using errcode='42501';
  end if;

  v_pair_key:=md5(concat_ws('|',least(p_empresa_id::text,p_counterparty_empresa_id::text),greatest(p_empresa_id::text,p_counterparty_empresa_id::text),v_period::text,trim(p_source_reference)));

  insert into public.eva_intercompany_controls(
    empresa_id,counterparty_empresa_id,period_month,source_reference,amount_cents,direction,
    matching_reference,status,metadata,created_by,updated_by
  ) values(
    p_empresa_id,p_counterparty_empresa_id,v_period,trim(p_source_reference),p_amount_cents,'RECEIVABLE',
    v_pair_key,'MATCHED',jsonb_build_object('pairKey',v_pair_key,'reason',left(trim(p_reason),500),'externalEffects',false),v_actor,v_actor
  )
  on conflict(empresa_id,counterparty_empresa_id,period_month,source_reference) do update set
    amount_cents=excluded.amount_cents,direction='RECEIVABLE',matching_reference=v_pair_key,status='MATCHED',
    metadata=excluded.metadata,updated_by=v_actor,updated_at=now()
  returning * into v_left;

  insert into public.eva_intercompany_controls(
    empresa_id,counterparty_empresa_id,period_month,source_reference,amount_cents,direction,
    matching_reference,status,metadata,created_by,updated_by
  ) values(
    p_counterparty_empresa_id,p_empresa_id,v_period,trim(p_source_reference),p_amount_cents,'PAYABLE',
    v_pair_key,'MATCHED',jsonb_build_object('pairKey',v_pair_key,'reason',left(trim(p_reason),500),'externalEffects',false),v_actor,v_actor
  )
  on conflict(empresa_id,counterparty_empresa_id,period_month,source_reference) do update set
    amount_cents=excluded.amount_cents,direction='PAYABLE',matching_reference=v_pair_key,status='MATCHED',
    metadata=excluded.metadata,updated_by=v_actor,updated_at=now()
  returning * into v_right;

  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values
    (p_empresa_id,'finance.intercompany',v_left.id,'finance.intercompany.paired','FINANCE_CONTROL',jsonb_build_object('pairKey',v_pair_key,'counterpartyEmpresaId',p_counterparty_empresa_id,'amountCents',p_amount_cents,'externalEffects',false),v_actor),
    (p_counterparty_empresa_id,'finance.intercompany',v_right.id,'finance.intercompany.paired','FINANCE_CONTROL',jsonb_build_object('pairKey',v_pair_key,'counterpartyEmpresaId',p_empresa_id,'amountCents',p_amount_cents,'externalEffects',false),v_actor);

  return jsonb_build_object('pairKey',v_pair_key,'receivable',to_jsonb(v_left),'payable',to_jsonb(v_right),'externalEffects',false);
end;
$$;

create or replace function public.eva_intercompany_pair_reconcile(
  p_empresa_id uuid,
  p_intercompany_id uuid,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_row public.eva_intercompany_controls;
  v_other public.eva_intercompany_controls;
begin
  select * into v_row from public.eva_intercompany_controls where id=p_intercompany_id and empresa_id=p_empresa_id for update;
  if not found then raise exception 'Intercompany item not found' using errcode='22023'; end if;
  if v_actor is null or not private.eva_command_actor_is_clevel(v_actor)
     or not private.eva_has_capability(v_row.empresa_id,'finance.management.manage',v_actor)
     or not private.eva_has_capability(v_row.counterparty_empresa_id,'finance.management.manage',v_actor) then
    raise exception 'C-Level finance authority is required in both companies' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Reconciliation reason required' using errcode='22023'; end if;

  select * into v_other
  from public.eva_intercompany_controls
  where empresa_id=v_row.counterparty_empresa_id
    and counterparty_empresa_id=v_row.empresa_id
    and period_month=v_row.period_month
    and source_reference=v_row.source_reference
    and matching_reference=v_row.matching_reference
  for update;
  if not found or v_other.amount_cents<>v_row.amount_cents or v_other.direction=v_row.direction then
    raise exception 'Bilateral pair is inconsistent' using errcode='55000';
  end if;

  update public.eva_intercompany_controls
  set status='RECONCILED',metadata=metadata||jsonb_build_object('reconciledReason',left(trim(p_reason),500),'reconciledBy',v_actor),updated_by=v_actor,updated_at=now()
  where id in (v_row.id,v_other.id);

  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values
    (v_row.empresa_id,'finance.intercompany',v_row.id,'finance.intercompany.reconciled','FINANCE_CONTROL',jsonb_build_object('pairKey',v_row.matching_reference,'externalEffects',false),v_actor),
    (v_other.empresa_id,'finance.intercompany',v_other.id,'finance.intercompany.reconciled','FINANCE_CONTROL',jsonb_build_object('pairKey',v_row.matching_reference,'externalEffects',false),v_actor);

  return jsonb_build_object('pairKey',v_row.matching_reference,'status','RECONCILED','externalEffects',false);
end;
$$;

revoke all on function public.eva_intercompany_pair_upsert(uuid,uuid,date,text,bigint,text) from public,anon;
grant execute on function public.eva_intercompany_pair_upsert(uuid,uuid,date,text,bigint,text) to authenticated;
revoke all on function public.eva_intercompany_pair_reconcile(uuid,uuid,text) from public,anon;
grant execute on function public.eva_intercompany_pair_reconcile(uuid,uuid,text) to authenticated;

commit;