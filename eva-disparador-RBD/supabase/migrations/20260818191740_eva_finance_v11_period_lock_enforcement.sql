-- Enforce EVA close/lock against the existing Finance V11 persistence authorities.
-- This is additive governance around Finance V11, never a second ledger.
begin;

create or replace function private.eva_finance_period_lock_guard()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_row jsonb:=case when tg_op='DELETE' then to_jsonb(old) else to_jsonb(new) end;
  v_empresa uuid;
  v_date date;
  v_period date;
begin
  v_empresa:=nullif(v_row->>'empresa_id','')::uuid;
  if v_empresa is null then
    -- Only tables with an explicit company authority use this generic guard.
    return case when tg_op='DELETE' then old else new end;
  end if;

  v_date:=coalesce(
    nullif(v_row->>'competence_month','')::date,
    nullif(v_row->>'entry_date','')::date,
    nullif(v_row->>'paid_at','')::timestamptz::date,
    nullif(v_row->>'received_at','')::timestamptz::date,
    nullif(v_row->>'due_date','')::date,
    nullif(v_row->>'start_date','')::date,
    nullif(v_row->>'created_at','')::timestamptz::date,
    current_date
  );
  v_period:=date_trunc('month',v_date)::date;

  if not private.eva_finance_period_is_open(v_empresa,v_period) then
    raise exception 'Finance V11 period % is locked for %',v_period,tg_table_name using errcode='42501';
  end if;
  return case when tg_op='DELETE' then old else new end;
end;
$$;
revoke all on function private.eva_finance_period_lock_guard() from public,anon,authenticated;

-- Attach only to existing transactional/actuals authorities that have empresa_id.
do $$
declare
  t text;
  v_schema_name text;
  v_table_name text;
  trigger_name text;
begin
  foreach t in array array[
    'public.eva_finance_contracts',
    'public.eva_finance_payments',
    'public.eva_finance_receivables',
    'public.eva_finance_payables',
    'public.eva_finance_sales_allocations',
    'private.eva_finance_management_entries',
    'private.eva_finance_debts',
    'private.eva_franchise_share_entries',
    'private.eva_franchise_monthly_closings'
  ] loop
    v_schema_name:=split_part(t,'.',1);
    v_table_name:=split_part(t,'.',2);
    if to_regclass(t) is null then continue; end if;
    if not exists(
      select 1 from information_schema.columns c
      where c.table_schema=v_schema_name and c.table_name=v_table_name and c.column_name='empresa_id'
    ) then continue; end if;
    trigger_name:='trg_'||v_table_name||'_period_lock';
    execute format('drop trigger if exists %I on %I.%I',trigger_name,v_schema_name,v_table_name);
    execute format(
      'create trigger %I before insert or update or delete on %I.%I for each row execute function private.eva_finance_period_lock_guard()',
      trigger_name,v_schema_name,v_table_name
    );
  end loop;
end $$;

-- Debt installments do not carry empresa_id, so protect the known payment writer
-- before it changes the installment or creates management entries.
create or replace function public.eva_finance_register_debt_payment(
  p_empresa_id uuid,p_installment_id uuid,p_paid_at timestamptz,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid;
  v_installment private.eva_finance_debt_installments;
  v_debt private.eva_finance_debts;
  v_before jsonb;
  v_after jsonb;
  v_event text;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'finance.debt.manage');
  if p_paid_at is null or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Pagamento invalido' using errcode='22023';
  end if;
  if not private.eva_finance_period_is_open(p_empresa_id,p_paid_at::date) then
    raise exception 'Finance period is locked for debt payment' using errcode='42501';
  end if;
  select i.* into v_installment
  from private.eva_finance_debt_installments i
  join private.eva_finance_debts d on d.id=i.debt_id
  where i.id=p_installment_id and d.empresa_id=p_empresa_id
  for update;
  if not found then raise exception 'Parcela inexistente' using errcode='22023'; end if;
  if v_installment.status='paid' then
    return jsonb_build_object('id',v_installment.id,'status','paid','alreadyPaid',true);
  end if;
  select * into v_debt from private.eva_finance_debts where id=v_installment.debt_id;
  v_before:=to_jsonb(v_installment);
  update private.eva_finance_debt_installments
    set status='paid',paid_at=p_paid_at
    where id=p_installment_id
    returning to_jsonb(private.eva_finance_debt_installments.*) into v_after;
  v_event:='debt_installment:'||p_installment_id::text;
  if v_installment.interest_due_cents>0 then
    insert into private.eva_finance_management_entries(
      empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,
      ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level,metadata
    ) values(
      p_empresa_id,v_event,'interest',p_paid_at::date,date_trunc('month',p_paid_at)::date,'5.02','debit',
      v_installment.interest_due_cents,case when v_debt.business_unit_id is null then 'corporate' else 'unit_internal' end,
      v_debt.business_unit_id,'debt_installment',p_installment_id,'verified_by_eva',jsonb_build_object('reason',trim(p_reason))
    ) on conflict(empresa_id,event_key,line_key) do nothing;
  end if;
  if v_installment.fees_due_cents>0 then
    insert into private.eva_finance_management_entries(
      empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,
      ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level,metadata
    ) values(
      p_empresa_id,v_event,'fees',p_paid_at::date,date_trunc('month',p_paid_at)::date,'5.03','debit',
      v_installment.fees_due_cents,case when v_debt.business_unit_id is null then 'corporate' else 'unit_internal' end,
      v_debt.business_unit_id,'debt_installment',p_installment_id,'verified_by_eva',jsonb_build_object('reason',trim(p_reason))
    ) on conflict(empresa_id,event_key,line_key) do nothing;
  end if;
  insert into private.eva_management_command_audit(
    empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,before_value,after_value
  ) values(
    p_empresa_id,'eva_finance_register_debt_payment',v_actor,coalesce(auth.role(),''),'debt_installment',
    p_installment_id::text,trim(p_reason),v_before,v_after
  );
  return jsonb_build_object(
    'id',p_installment_id,'status','paid','principalCents',v_installment.principal_due_cents,
    'dreExpenseCents',v_installment.interest_due_cents+v_installment.fees_due_cents,'alreadyPaid',false
  );
end;
$$;

commit;
