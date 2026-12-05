-- EVA V11 DB6 — FINAL MANAGEMENT POSTING
-- Idempotently maps authoritative EVA Finance facts into the immutable management ledger.
-- No external money movement is performed.

insert into private.eva_finance_chart_accounts(empresa_id,code,name,account_group,dre_section,version)
select e.id,x.code,x.name,x.account_group,x.dre_section,1
from public.crm_empresas e
cross join (values
  ('1.01','Receita recorrente','revenue','gross_revenue'),
  ('1.02','Receita de implantação','revenue','gross_revenue'),
  ('1.03','Receita de licitação','revenue','gross_revenue'),
  ('1.04','Outras receitas operacionais','revenue','gross_revenue'),
  ('1.05','Receita interna de share da franquia','revenue','gross_revenue'),
  ('2.01','Impostos sobre receita','deduction','deductions'),
  ('2.02','Estornos e devoluções','deduction','deductions'),
  ('2.03','Descontos','deduction','deductions'),
  ('3.01','Custo direto do serviço','direct_cost','direct_costs'),
  ('3.03','Comissão de seller','direct_cost','direct_costs'),
  ('3.04','Comissão de supervisor','direct_cost','direct_costs'),
  ('3.05','Comissão de licitação','direct_cost','direct_costs'),
  ('3.06','Share contratual de franquia','direct_cost','direct_costs'),
  ('3.07','Outros custos variáveis','direct_cost','direct_costs'),
  ('4.01','Pessoal','opex','operating_expenses'),
  ('4.02','Benefícios','opex','operating_expenses'),
  ('4.03','Marketing Comunicação e Comercial','opex','operating_expenses'),
  ('4.04','Tecnologia','opex','operating_expenses'),
  ('4.05','Jurídico e Licitações','opex','operating_expenses'),
  ('4.06','Administrativo','opex','operating_expenses'),
  ('4.07','Viagens','opex','operating_expenses'),
  ('4.08','Serviços de terceiros','opex','operating_expenses'),
  ('5.01','Receita financeira','financial','financial_result'),
  ('5.02','Juros de empréstimos','financial','financial_result'),
  ('5.03','Tarifas e encargos financeiros','financial','financial_result')
) x(code,name,account_group,dre_section)
where e.active
on conflict(empresa_id,code,version) do nothing;

create or replace function private.eva_management_business_unit_for_contract(p_contract_id uuid)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_contract public.eva_finance_contracts; v_unit uuid;
begin
  if p_contract_id is null then return null; end if;
  select * into v_contract from public.eva_finance_contracts where id=p_contract_id;
  if not found then return null; end if;
  select a.business_unit_id into v_unit
  from private.eva_franchise_customer_assignments a
  where a.empresa_id=v_contract.empresa_id and a.contract_id=v_contract.id and a.active
  order by a.assigned_at desc limit 1;
  if v_unit is not null then return v_unit; end if;
  if v_contract.seller_user_id is not null then
    select p.business_unit_id into v_unit
    from private.eva_sales_seller_profiles p
    where p.empresa_id=v_contract.empresa_id and p.seller_user_id=v_contract.seller_user_id and p.active;
  end if;
  if v_unit is not null then return v_unit; end if;
  select u.id into v_unit from private.eva_business_units u
  where u.empresa_id=v_contract.empresa_id and u.code='sales_internal' and u.active limit 1;
  return v_unit;
end;
$$;

create or replace function private.eva_franchise_accrue_share_for_payment(p_payment_id uuid)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_receivable public.eva_finance_receivables;
  v_contract public.eva_finance_contracts;
  v_assignment private.eva_franchise_customer_assignments;
  v_unit private.eva_business_units;
  v_id uuid;
  v_share bigint;
begin
  select * into v_receivable from public.eva_finance_receivables where payment_id=p_payment_id and status='available' and reversed_at is null;
  if not found or v_receivable.source_contract_id is null then return null; end if;
  select * into v_contract from public.eva_finance_contracts where id=v_receivable.source_contract_id;
  if not found then return null; end if;
  select * into v_assignment from private.eva_franchise_customer_assignments
  where empresa_id=v_contract.empresa_id and customer_id=v_contract.customer_id and active
    and (contract_id is null or contract_id=v_contract.id)
  order by (contract_id=v_contract.id) desc,assigned_at desc limit 1;
  if not found then return null; end if;
  select * into v_unit from private.eva_business_units where id=v_assignment.business_unit_id and active;
  if not found or v_unit.unit_type<>'franchise_external' or v_unit.external_share_bps<=0 then return null; end if;
  v_share:=round(greatest(v_receivable.net_amount_cents,0)*v_unit.external_share_bps/10000.0)::bigint;
  insert into private.eva_franchise_share_entries(
    empresa_id,business_unit_id,payment_id,gross_received_cents,tax_cents,eligible_base_cents,share_bps,share_cents,status
  ) values(
    v_contract.empresa_id,v_unit.id,p_payment_id,v_receivable.gross_amount_cents,v_receivable.tax_amount_cents,
    v_receivable.net_amount_cents,v_unit.external_share_bps,v_share,'accrued'
  ) on conflict(business_unit_id,payment_id) do update
    set gross_received_cents=excluded.gross_received_cents,tax_cents=excluded.tax_cents,
        eligible_base_cents=excluded.eligible_base_cents,share_bps=excluded.share_bps,
        share_cents=excluded.share_cents
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function private.eva_finance_post_receivable(p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_r public.eva_finance_receivables;
  v_c public.eva_finance_contracts;
  v_unit uuid;
  v_date date;
  v_month date;
begin
  select * into v_r from public.eva_finance_receivables where payment_id=p_payment_id;
  if not found then return jsonb_build_object('posted',0,'reason','receivable_not_found'); end if;
  if v_r.source_contract_id is not null then select * into v_c from public.eva_finance_contracts where id=v_r.source_contract_id; end if;
  v_unit:=private.eva_management_business_unit_for_contract(v_r.source_contract_id);
  if v_r.reversed_at is null and v_r.status='available' then
    v_date:=coalesce(v_r.available_at::date,v_r.created_at::date,current_date); v_month:=date_trunc('month',v_date)::date;
    insert into private.eva_finance_management_entries(
      empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
      business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level
    ) values(
      v_r.empresa_id,'receivable:'||v_r.id::text,'gross',v_date,v_month,'1.01','credit',v_r.gross_amount_cents,'corporate',
      v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva'
    ) on conflict(empresa_id,event_key,line_key) do nothing;
    if v_r.tax_amount_cents>0 then
      insert into private.eva_finance_management_entries(
        empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
        business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level
      ) values(
        v_r.empresa_id,'receivable:'||v_r.id::text,'tax',v_date,v_month,'2.01','debit',v_r.tax_amount_cents,'corporate',
        v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva'
      ) on conflict(empresa_id,event_key,line_key) do nothing;
    end if;
  elsif v_r.reversed_at is not null then
    v_date:=v_r.reversed_at::date; v_month:=date_trunc('month',v_date)::date;
    insert into private.eva_finance_management_entries(
      empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
      business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
    ) values(
      v_r.empresa_id,'receivable_reversal:'||v_r.id::text,'gross',v_date,v_month,'1.01','debit',v_r.gross_amount_cents,'corporate',
      v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',jsonb_build_object('reason',v_r.reversal_reason)
    ) on conflict(empresa_id,event_key,line_key) do nothing;
    if v_r.tax_amount_cents>0 then
      insert into private.eva_finance_management_entries(
        empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
        business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
      ) values(
        v_r.empresa_id,'receivable_reversal:'||v_r.id::text,'tax',v_date,v_month,'2.01','credit',v_r.tax_amount_cents,'corporate',
        v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',jsonb_build_object('reason',v_r.reversal_reason)
      ) on conflict(empresa_id,event_key,line_key) do nothing;
    end if;
  end if;
  return jsonb_build_object('posted',1,'receivableId',v_r.id,'businessUnitId',v_unit);
end;
$$;

create or replace function private.eva_finance_post_franchise_share(p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_share private.eva_franchise_share_entries; v_r public.eva_finance_receivables; v_date date; v_month date; v_adjustment_id uuid;
begin
  perform private.eva_franchise_accrue_share_for_payment(p_payment_id);
  select * into v_share from private.eva_franchise_share_entries where payment_id=p_payment_id order by created_at desc limit 1;
  if not found then return jsonb_build_object('posted',0,'reason','no_franchise_share'); end if;
  select * into v_r from public.eva_finance_receivables where payment_id=p_payment_id;
  if v_r.reversed_at is null and v_r.status='available' then
    v_date:=coalesce(v_r.available_at::date,v_r.created_at::date,current_date); v_month:=date_trunc('month',v_date)::date;
    insert into private.eva_finance_management_entries(empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level)
    values(v_share.empresa_id,'franchise_share:'||v_share.id::text,'corporate_cost',v_date,v_month,'3.06','debit',v_share.share_cents,'corporate',v_share.business_unit_id,'eva_franchise_share',v_share.id,'verified_by_eva')
    on conflict(empresa_id,event_key,line_key) do nothing;
    insert into private.eva_finance_management_entries(empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level)
    values(v_share.empresa_id,'franchise_share:'||v_share.id::text,'unit_revenue',v_date,v_month,'1.05','credit',v_share.share_cents,'unit_internal',v_share.business_unit_id,'eva_franchise_share',v_share.id,'verified_by_eva')
    on conflict(empresa_id,event_key,line_key) do nothing;
  elsif v_r.reversed_at is not null then
    if v_share.status='paid' then
      insert into private.eva_franchise_share_adjustments(
        empresa_id,business_unit_id,share_entry_id,payment_id,amount_cents,adjustment_type,reason,status
      ) values(
        v_share.empresa_id,v_share.business_unit_id,v_share.id,p_payment_id,-v_share.share_cents,'reversal',
        coalesce(v_r.reversal_reason,'Recebimento revertido após repasse'),'open'
      ) on conflict(share_entry_id,adjustment_type) do nothing
      returning id into v_adjustment_id;
    else
      update private.eva_franchise_share_entries set status='reversed' where id=v_share.id and status<>'reversed';
    end if;
    v_date:=v_r.reversed_at::date; v_month:=date_trunc('month',v_date)::date;
    insert into private.eva_finance_management_entries(empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level,metadata)
    values(v_share.empresa_id,'franchise_share_reversal:'||v_share.id::text,'corporate_cost',v_date,v_month,'3.06','credit',v_share.share_cents,'corporate',v_share.business_unit_id,'eva_franchise_share',v_share.id,'verified_by_eva',jsonb_build_object('reason',v_r.reversal_reason))
    on conflict(empresa_id,event_key,line_key) do nothing;
    insert into private.eva_finance_management_entries(empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,business_unit_id,source_entity_type,source_entity_id,trust_level,metadata)
    values(v_share.empresa_id,'franchise_share_reversal:'||v_share.id::text,'unit_revenue',v_date,v_month,'1.05','debit',v_share.share_cents,'unit_internal',v_share.business_unit_id,'eva_franchise_share',v_share.id,'verified_by_eva',jsonb_build_object('reason',v_r.reversal_reason))
    on conflict(empresa_id,event_key,line_key) do nothing;
  end if;
  return jsonb_build_object('posted',1,'shareEntryId',v_share.id,'shareCents',v_share.share_cents,'businessUnitId',v_share.business_unit_id,'adjustmentId',v_adjustment_id);
end;
$$;

create or replace function private.eva_finance_sync_payment_management(p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_receivable jsonb; v_share jsonb;
begin
  v_receivable:=private.eva_finance_post_receivable(p_payment_id);
  v_share:=private.eva_finance_post_franchise_share(p_payment_id);
  return jsonb_build_object('receivable',v_receivable,'franchiseShare',v_share);
end;
$$;

create or replace function private.eva_finance_management_receivable_trigger()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin perform private.eva_finance_sync_payment_management(new.payment_id); return new; end;
$$;

drop trigger if exists trg_eva_finance_management_receivable on public.eva_finance_receivables;
create trigger trg_eva_finance_management_receivable
after insert or update of status,reversed_at,reversal_reason,tax_amount_cents,net_amount_cents,gross_amount_cents
on public.eva_finance_receivables
for each row execute function private.eva_finance_management_receivable_trigger();

create or replace function public.eva_finance_sync_management_ledger(p_empresa_id uuid,p_from date,p_to date)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_role text:=coalesce(auth.role(),''); v_row record; v_count integer:=0;
begin
  if p_from is null or p_to is null or p_to<p_from or p_to-p_from>730 then raise exception 'Invalid sync period' using errcode='22023'; end if;
  if v_role<>'service_role' and (v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.management.manage')) then raise exception 'Sem acesso ao sync financeiro' using errcode='42501'; end if;
  for v_row in select r.payment_id from public.eva_finance_receivables r
    where r.empresa_id=p_empresa_id and coalesce(r.available_at::date,r.created_at::date) between p_from and p_to order by r.created_at
  loop perform private.eva_finance_sync_payment_management(v_row.payment_id); v_count:=v_count+1; end loop;
  return jsonb_build_object('paymentsProcessed',v_count,'from',p_from,'to',p_to);
end;
$$;

revoke all on function public.eva_finance_sync_management_ledger(uuid,date,date) from public,anon,authenticated;
grant execute on function public.eva_finance_sync_management_ledger(uuid,date,date) to authenticated,service_role;

-- V11 SECURITY: DB6 private helpers are internal-only.
revoke all on function private.eva_management_business_unit_for_contract(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_franchise_accrue_share_for_payment(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_post_receivable(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_post_franchise_share(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_sync_payment_management(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_management_receivable_trigger() from public,anon,authenticated,service_role;
