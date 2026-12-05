-- CANDIDATE ONLY. Sensitive V11 write commands. Sol DB lane must reconcile before materialization.

create table if not exists private.eva_management_command_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  command_name text not null,
  actor_user_id uuid,
  actor_role text not null,
  target_type text not null,
  target_id text,
  reason text not null,
  before_value jsonb,
  after_value jsonb,
  created_at timestamptz not null default now()
);
create index if not exists eva_management_command_audit_empresa_created_idx
  on private.eva_management_command_audit(empresa_id,created_at desc);

create or replace function private.eva_command_actor(p_empresa_id uuid,p_capability text)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_role text:=coalesce(auth.role(),'');
begin
  if v_role='service_role' then return null; end if;
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,p_capability) then
    raise exception 'Sem permissao para executar command' using errcode='42501';
  end if;
  return v_user;
end;
$$;

create or replace function public.eva_hr_update_salary(
  p_empresa_id uuid,p_user_id uuid,p_salary_cents bigint,p_active_from date,p_reason text
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid; v_id uuid; v_before jsonb; v_after jsonb;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'hr.compensation.manage');
  if p_salary_cents < 0 or p_active_from is null or nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Dados salariais invalidos' using errcode='22023'; end if;
  if not exists(select 1 from private.eva_hr_employee_records where empresa_id=p_empresa_id and user_id=p_user_id) then raise exception 'Vinculo RH inexistente' using errcode='22023'; end if;
  select to_jsonb(s) into v_before from private.eva_hr_salary_versions s where s.empresa_id=p_empresa_id and s.user_id=p_user_id and s.active_from<=p_active_from and (s.active_until is null or s.active_until>=p_active_from) order by s.active_from desc limit 1;
  update private.eva_hr_salary_versions set active_until=p_active_from-1 where empresa_id=p_empresa_id and user_id=p_user_id and active_from<p_active_from and (active_until is null or active_until>=p_active_from);
  insert into private.eva_hr_salary_versions(empresa_id,user_id,salary_cents,active_from,reason,approved_by)
  values(p_empresa_id,p_user_id,p_salary_cents,p_active_from,trim(p_reason),v_actor) returning id into v_id;
  select to_jsonb(s) into v_after from private.eva_hr_salary_versions s where s.id=v_id;
  insert into private.eva_management_command_audit(empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,before_value,after_value)
  values(p_empresa_id,'eva_hr_update_salary',v_actor,coalesce(auth.role(),''),'user',p_user_id::text,trim(p_reason),v_before,v_after);
  return v_id;
end;
$$;

create or replace function public.eva_finance_create_debt(
  p_empresa_id uuid,p_business_unit_id uuid,p_lender_name text,p_debt_type text,p_principal_cents bigint,
  p_interest_model text,p_nominal_rate_bps integer,p_indexer text,p_start_date date,p_maturity_date date,
  p_installments jsonb,p_reason text
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid; v_id uuid; v_item jsonb; v_principal_sum bigint:=0; v_after jsonb;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'finance.debt.manage');
  if p_principal_cents<=0 or nullif(trim(coalesce(p_lender_name,'')),'') is null or p_start_date is null or nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Divida invalida' using errcode='22023'; end if;
  if jsonb_typeof(p_installments)<>'array' or jsonb_array_length(p_installments)<1 then raise exception 'Cronograma obrigatorio' using errcode='22023'; end if;
  for v_item in select value from jsonb_array_elements(p_installments) loop
    if coalesce((v_item->>'sequenceNumber')::integer,0)<1 or (v_item->>'dueDate') is null then raise exception 'Parcela invalida' using errcode='22023'; end if;
    v_principal_sum:=v_principal_sum+coalesce((v_item->>'principalCents')::bigint,0);
  end loop;
  if v_principal_sum<>p_principal_cents then raise exception 'Soma do principal das parcelas deve ser igual ao principal da divida' using errcode='22023'; end if;
  insert into private.eva_finance_debts(empresa_id,business_unit_id,lender_name,debt_type,principal_cents,interest_model,nominal_rate_bps,indexer,start_date,maturity_date,status,metadata)
  values(p_empresa_id,p_business_unit_id,trim(p_lender_name),p_debt_type,p_principal_cents,p_interest_model,p_nominal_rate_bps,p_indexer,p_start_date,p_maturity_date,'active',jsonb_build_object('reason',trim(p_reason))) returning id into v_id;
  insert into private.eva_finance_debt_installments(debt_id,sequence_number,due_date,principal_due_cents,interest_due_cents,fees_due_cents,status)
  select v_id,(x->>'sequenceNumber')::integer,(x->>'dueDate')::date,coalesce((x->>'principalCents')::bigint,0),coalesce((x->>'interestCents')::bigint,0),coalesce((x->>'feesCents')::bigint,0),'pending'
  from jsonb_array_elements(p_installments) x;
  select to_jsonb(d) into v_after from private.eva_finance_debts d where d.id=v_id;
  insert into private.eva_management_command_audit(empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,after_value)
  values(p_empresa_id,'eva_finance_create_debt',v_actor,coalesce(auth.role(),''),'debt',v_id::text,trim(p_reason),v_after);
  return v_id;
end;
$$;

create or replace function public.eva_finance_register_debt_payment(
  p_empresa_id uuid,p_installment_id uuid,p_paid_at timestamptz,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid; v_installment private.eva_finance_debt_installments; v_debt private.eva_finance_debts; v_before jsonb; v_after jsonb; v_event text;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'finance.debt.manage');
  if p_paid_at is null or nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Pagamento invalido' using errcode='22023'; end if;
  select i.* into v_installment from private.eva_finance_debt_installments i join private.eva_finance_debts d on d.id=i.debt_id where i.id=p_installment_id and d.empresa_id=p_empresa_id for update;
  if not found then raise exception 'Parcela inexistente' using errcode='22023'; end if;
  if v_installment.status='paid' then return jsonb_build_object('id',v_installment.id,'status','paid','alreadyPaid',true); end if;
  select * into v_debt from private.eva_finance_debts where id=v_installment.debt_id;
  v_before:=to_jsonb(v_installment);
  update private.eva_finance_debt_installments set status='paid',paid_at=p_paid_at where id=p_installment_id returning to_jsonb(private.eva_finance_debt_installments.*) into v_after;
  v_event:='debt_installment:'||p_installment_id::text;
  if v_installment.interest_due_cents>0 then
    insert into private.eva_finance_management_entries(empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level,metadata)
    values(p_empresa_id,v_event,'interest',p_paid_at::date,date_trunc('month',p_paid_at)::date,'5.02','debit',v_installment.interest_due_cents,case when v_debt.business_unit_id is null then 'corporate' else 'unit_internal' end,v_debt.business_unit_id,'debt_installment',p_installment_id,'verified_by_eva',jsonb_build_object('reason',trim(p_reason))) on conflict(empresa_id,event_key,line_key) do nothing;
  end if;
  if v_installment.fees_due_cents>0 then
    insert into private.eva_finance_management_entries(empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level,metadata)
    values(p_empresa_id,v_event,'fees',p_paid_at::date,date_trunc('month',p_paid_at)::date,'5.03','debit',v_installment.fees_due_cents,case when v_debt.business_unit_id is null then 'corporate' else 'unit_internal' end,v_debt.business_unit_id,'debt_installment',p_installment_id,'verified_by_eva',jsonb_build_object('reason',trim(p_reason))) on conflict(empresa_id,event_key,line_key) do nothing;
  end if;
  insert into private.eva_management_command_audit(empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,before_value,after_value)
  values(p_empresa_id,'eva_finance_register_debt_payment',v_actor,coalesce(auth.role(),''),'debt_installment',p_installment_id::text,trim(p_reason),v_before,v_after);
  return jsonb_build_object('id',p_installment_id,'status','paid','principalCents',v_installment.principal_due_cents,'dreExpenseCents',v_installment.interest_due_cents+v_installment.fees_due_cents,'alreadyPaid',false);
end;
$$;

create or replace function public.eva_goals_publish_plan(p_empresa_id uuid,p_goal_plan_id uuid,p_reason text)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid; v_plan private.eva_goal_plans; v_before jsonb; v_after jsonb;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'goals.manage');
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Motivo obrigatorio' using errcode='22023'; end if;
  select * into v_plan from private.eva_goal_plans where id=p_goal_plan_id and empresa_id=p_empresa_id for update;
  if not found then raise exception 'Plano de meta inexistente' using errcode='22023'; end if;
  v_before:=to_jsonb(v_plan);
  update private.eva_goal_plans set status='retired',active_until=greatest(active_from,current_date-1) where empresa_id=p_empresa_id and code=v_plan.code and id<>v_plan.id and status='active';
  update private.eva_goal_plans set status='active' where id=v_plan.id returning to_jsonb(private.eva_goal_plans.*) into v_after;
  insert into private.eva_management_command_audit(empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,before_value,after_value)
  values(p_empresa_id,'eva_goals_publish_plan',v_actor,coalesce(auth.role(),''),'goal_plan',p_goal_plan_id::text,trim(p_reason),v_before,v_after);
  return v_after;
end;
$$;

create or replace function public.eva_franchise_calculate_month_close(p_empresa_id uuid,p_business_unit_id uuid,p_period_month date,p_reason text)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid; v_share bigint; v_close private.eva_franchise_monthly_closings; v_before jsonb;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'finance.closing.manage');
  if nullif(trim(coalesce(p_reason,'')),'') is null or date_trunc('month',p_period_month)::date<>p_period_month then raise exception 'Fechamento invalido' using errcode='22023'; end if;
  select coalesce(sum(s.share_cents),0) into v_share from private.eva_franchise_share_entries s where s.empresa_id=p_empresa_id and s.business_unit_id=p_business_unit_id and date_trunc('month',s.created_at)::date=p_period_month and s.status not in ('reversed','cancelled');
  select to_jsonb(c) into v_before from private.eva_franchise_monthly_closings c where c.business_unit_id=p_business_unit_id and c.period_month=p_period_month;
  insert into private.eva_franchise_monthly_closings(empresa_id,business_unit_id,period_month,share_cents,status,calculated_at)
  values(p_empresa_id,p_business_unit_id,p_period_month,v_share,'awaiting_invoice',now())
  on conflict(business_unit_id,period_month) do update set share_cents=excluded.share_cents,status=case when private.eva_franchise_monthly_closings.status in ('paid','closed') then private.eva_franchise_monthly_closings.status else 'awaiting_invoice' end,calculated_at=now()
  returning * into v_close;
  insert into private.eva_management_command_audit(empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,before_value,after_value)
  values(p_empresa_id,'eva_franchise_calculate_month_close',v_actor,coalesce(auth.role(),''),'franchise_close',v_close.id::text,trim(p_reason),v_before,to_jsonb(v_close));
  return to_jsonb(v_close);
end;
$$;

create or replace function public.eva_franchise_submit_invoice(p_empresa_id uuid,p_closing_id uuid,p_document_ref text,p_invoice_number text,p_amount_cents bigint,p_reason text)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid; v_close private.eva_franchise_monthly_closings; v_id uuid;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'franchise.finance.own.manage');
  if nullif(trim(coalesce(p_document_ref,'')),'') is null or p_amount_cents<=0 or nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'NF invalida' using errcode='22023'; end if;
  select * into v_close from private.eva_franchise_monthly_closings where id=p_closing_id and empresa_id=p_empresa_id for update;
  if not found then raise exception 'Fechamento inexistente' using errcode='22023'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,coalesce(v_actor,auth.uid()),v_close.business_unit_id,'franchise.read.all') and not private.eva_has_capability(p_empresa_id,coalesce(v_actor,auth.uid()),'franchise.finance.own.manage') then raise exception 'Sem acesso a unidade' using errcode='42501'; end if;
  if p_amount_cents<>v_close.share_cents then raise exception 'Valor da NF deve corresponder ao fechamento' using errcode='22023'; end if;
  insert into private.eva_franchise_invoice_documents(closing_id,document_ref,invoice_number,amount_cents,status)
  values(p_closing_id,trim(p_document_ref),nullif(trim(coalesce(p_invoice_number,'')),''),p_amount_cents,'submitted') returning id into v_id;
  update private.eva_franchise_monthly_closings set status='invoice_submitted' where id=p_closing_id and status not in ('paid','closed');
  insert into private.eva_management_command_audit(empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,after_value)
  values(p_empresa_id,'eva_franchise_submit_invoice',v_actor,coalesce(auth.role(),''),'franchise_invoice',v_id::text,trim(p_reason),jsonb_build_object('closingId',p_closing_id,'amountCents',p_amount_cents));
  return v_id;
end;
$$;

create or replace function public.eva_tender_approve_commission_pool(p_empresa_id uuid,p_tender_id uuid,p_realized_contribution_profit_cents bigint,p_approved_pool_bps integer,p_allocations jsonb,p_reason text)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid; v_pool_id uuid; v_pool_cents bigint; v_split integer; v_item jsonb;
begin
  v_actor:=private.eva_command_actor(p_empresa_id,'legal.tenders.commission.manage');
  if p_realized_contribution_profit_cents<0 or p_approved_pool_bps not between 0 and 3000 or nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Pool invalido' using errcode='22023'; end if;
  if not exists(select 1 from private.eva_legal_tenders where id=p_tender_id and empresa_id=p_empresa_id) then raise exception 'Licitacao inexistente' using errcode='22023'; end if;
  if jsonb_typeof(p_allocations)<>'array' or jsonb_array_length(p_allocations)<1 then raise exception 'Split obrigatorio' using errcode='22023'; end if;
  select coalesce(sum((x->>'splitBps')::integer),0) into v_split from jsonb_array_elements(p_allocations) x;
  if v_split<>10000 then raise exception 'Split deve somar 100%%' using errcode='22023'; end if;
  v_pool_cents:=round(p_realized_contribution_profit_cents*p_approved_pool_bps/10000.0)::bigint;
  insert into private.eva_tender_commission_pools(tender_id,realized_contribution_profit_cents,approved_pool_bps,pool_cents,approved_by,approved_at,status)
  values(p_tender_id,p_realized_contribution_profit_cents,p_approved_pool_bps,v_pool_cents,v_actor,now(),'approved') returning id into v_pool_id;
  for v_item in select value from jsonb_array_elements(p_allocations) loop
    insert into private.eva_tender_commission_allocations(pool_id,beneficiary_user_id,contribution_role,split_bps)
    values(v_pool_id,(v_item->>'beneficiaryUserId')::uuid,v_item->>'contributionRole',(v_item->>'splitBps')::integer);
  end loop;
  perform private.eva_tender_assert_pool(v_pool_id);
  insert into private.eva_management_command_audit(empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,after_value)
  values(p_empresa_id,'eva_tender_approve_commission_pool',v_actor,coalesce(auth.role(),''),'tender_commission_pool',v_pool_id::text,trim(p_reason),jsonb_build_object('profitCents',p_realized_contribution_profit_cents,'poolBps',p_approved_pool_bps,'poolCents',v_pool_cents,'allocations',p_allocations));
  return v_pool_id;
end;
$$;

revoke all on function public.eva_hr_update_salary(uuid,uuid,bigint,date,text) from public,anon,authenticated;
revoke all on function public.eva_finance_create_debt(uuid,uuid,text,text,bigint,text,integer,text,date,date,jsonb,text) from public,anon,authenticated;
revoke all on function public.eva_finance_register_debt_payment(uuid,uuid,timestamptz,text) from public,anon,authenticated;
revoke all on function public.eva_goals_publish_plan(uuid,uuid,text) from public,anon,authenticated;
revoke all on function public.eva_franchise_calculate_month_close(uuid,uuid,date,text) from public,anon,authenticated;
revoke all on function public.eva_franchise_submit_invoice(uuid,uuid,text,text,bigint,text) from public,anon,authenticated;
revoke all on function public.eva_tender_approve_commission_pool(uuid,uuid,bigint,integer,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_hr_update_salary(uuid,uuid,bigint,date,text) to authenticated;
grant execute on function public.eva_finance_create_debt(uuid,uuid,text,text,bigint,text,integer,text,date,date,jsonb,text) to authenticated;
grant execute on function public.eva_finance_register_debt_payment(uuid,uuid,timestamptz,text) to authenticated;
grant execute on function public.eva_goals_publish_plan(uuid,uuid,text) to authenticated;
grant execute on function public.eva_franchise_calculate_month_close(uuid,uuid,date,text) to authenticated;
grant execute on function public.eva_franchise_submit_invoice(uuid,uuid,text,text,bigint,text) to authenticated;
grant execute on function public.eva_tender_approve_commission_pool(uuid,uuid,bigint,integer,jsonb,text) to authenticated;
