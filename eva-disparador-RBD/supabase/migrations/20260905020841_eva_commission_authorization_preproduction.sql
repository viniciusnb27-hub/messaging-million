-- Forward authorization hardening for the existing DB7 commission API.
-- Calculation, plans, receivables, and historical commission facts are unchanged.
begin;

create or replace function public.eva_sales_preview_seller_period(
  p_empresa_id uuid,p_seller_user_id uuid,p_period_month date,p_plan_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_plan private.eva_sales_compensation_plans;
  v_total bigint:=0; v_excess bigint:=0; v_multiplier integer:=0; v_total_entitlement bigint:=0;
  v_contracts jsonb:='[]'::jsonb; v_row record; v_contract_excess bigint; v_contract_entitlement bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_is_member(p_empresa_id,v_user) then
    raise exception 'Sem acesso ao preview de comissao' using errcode='42501';
  end if;
  if date_trunc('month',p_period_month)::date<>p_period_month then raise exception 'Periodo deve ser primeiro dia do mes' using errcode='22023'; end if;
  if v_user<>p_seller_user_id
     and not private.eva_has_capability(p_empresa_id,v_user,'finance.management.read')
     and not private.eva_has_capability(p_empresa_id,v_user,'goals.manage') then
    raise exception 'Sem acesso ao preview de comissao' using errcode='42501';
  end if;
  if p_plan_id is not null then
    select * into v_plan from private.eva_sales_compensation_plans where id=p_plan_id and empresa_id=p_empresa_id;
  else
    select p.* into v_plan
    from private.eva_sales_seller_profiles s
    join private.eva_sales_compensation_plans p on p.id=s.compensation_plan_id
    where s.empresa_id=p_empresa_id and s.seller_user_id=p_seller_user_id and s.active
      and p.status='active' and p.active_from<=p_period_month and (p.active_until is null or p.active_until>=p_period_month)
    order by p.version desc limit 1;
  end if;
  if not found then raise exception 'Plano de compensacao ativo inexistente' using errcode='22023'; end if;
  if v_plan.production_metric<>'new_paid_mrr' then raise exception 'Metrica de producao ainda nao suportada por esta engine' using errcode='0A000'; end if;
  if v_plan.max_multiplier_bps is null then raise exception 'Plano sem teto de multiplicador; publique um teto antes de calcular' using errcode='22023'; end if;

  select coalesce(sum(production_cents),0) into v_total
  from private.eva_sales_period_contracts(p_empresa_id,p_seller_user_id,p_period_month);
  v_excess:=greatest(v_total-v_plan.threshold_cents,0);
  if v_excess>0 then
    v_multiplier:=least(
      10000 + floor(greatest(v_total-v_plan.threshold_cents,0)::numeric/v_plan.tier_step_cents)::integer * v_plan.tier_step_multiplier_bps,
      v_plan.max_multiplier_bps
    );
  end if;

  for v_row in select * from private.eva_sales_period_contracts(p_empresa_id,p_seller_user_id,p_period_month) loop
    v_contract_excess:=greatest(v_row.cumulative_after_cents-v_plan.threshold_cents,0)-greatest(v_row.cumulative_before_cents-v_plan.threshold_cents,0);
    v_contract_entitlement:=case when v_contract_excess>0 then round(v_contract_excess*v_multiplier/10000.0)::bigint else 0 end;
    v_total_entitlement:=v_total_entitlement+v_contract_entitlement;
    v_contracts:=v_contracts||jsonb_build_array(jsonb_build_object(
      'contractId',v_row.contract_id,'firstPaymentId',v_row.first_payment_id,'firstPaymentAt',v_row.first_payment_at,
      'productionCents',v_row.production_cents,'sequence',v_row.production_sequence,
      'cumulativeBeforeCents',v_row.cumulative_before_cents,'cumulativeAfterCents',v_row.cumulative_after_cents,
      'commissionableExcessCents',v_contract_excess,'entitlementCents',v_contract_entitlement
    ));
  end loop;
  return jsonb_build_object(
    'empresaId',p_empresa_id,'sellerUserId',p_seller_user_id,'periodMonth',p_period_month,'planId',v_plan.id,'planVersion',v_plan.version,
    'productionMetric',v_plan.production_metric,'totalProductionCents',v_total,'thresholdCents',v_plan.threshold_cents,
    'excessCents',v_excess,'multiplierBps',v_multiplier,'maxMultiplierBps',v_plan.max_multiplier_bps,
    'totalEntitlementCents',v_total_entitlement,'contracts',v_contracts
  );
end;
$$;

create or replace function public.eva_sales_close_seller_period(
  p_empresa_id uuid,p_seller_user_id uuid,p_period_month date,p_plan_id uuid default null,p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid(); v_preview jsonb; v_plan private.eva_sales_compensation_plans; v_close_id uuid; v_item jsonb; v_entitlement_id uuid;
  v_existing private.eva_sales_period_closings; v_payment record;
begin
  if v_user is null
     or not private.eva_is_member(p_empresa_id,v_user)
     or not private.eva_has_capability(p_empresa_id,v_user,'finance.management.manage') then
    raise exception 'Sem permissao para fechamento de comissao' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Motivo obrigatorio' using errcode='22023'; end if;
  if not private.eva_v11_runtime_gate_enabled(p_empresa_id,'sales_commission') then raise exception 'V11 sales commission gate disabled' using errcode='42501'; end if;
  select * into v_existing from private.eva_sales_period_closings where empresa_id=p_empresa_id and seller_user_id=p_seller_user_id and period_month=p_period_month and (p_plan_id is null or plan_id=p_plan_id);
  if found and v_existing.status='closed' then return jsonb_build_object('closingId',v_existing.id,'alreadyClosed',true,'totalEntitlementCents',v_existing.total_entitlement_cents); end if;
  v_preview:=public.eva_sales_preview_seller_period(p_empresa_id,p_seller_user_id,p_period_month,p_plan_id);
  select * into v_plan from private.eva_sales_compensation_plans where id=(v_preview->>'planId')::uuid;
  insert into private.eva_sales_period_closings(
    empresa_id,seller_user_id,period_month,plan_id,plan_version,production_metric,total_production_cents,
    threshold_cents,excess_cents,multiplier_bps,total_entitlement_cents,status,closed_by,snapshot
  ) values(
    p_empresa_id,p_seller_user_id,p_period_month,v_plan.id,v_plan.version,v_plan.production_metric,
    (v_preview->>'totalProductionCents')::bigint,v_plan.threshold_cents,(v_preview->>'excessCents')::bigint,
    (v_preview->>'multiplierBps')::integer,(v_preview->>'totalEntitlementCents')::bigint,'closed',v_user,v_preview
  ) on conflict(empresa_id,seller_user_id,period_month,plan_id) do update
    set snapshot=excluded.snapshot,closed_at=now(),closed_by=excluded.closed_by,status='closed'
  returning id into v_close_id;

  for v_item in select value from jsonb_array_elements(v_preview->'contracts') loop
    if (v_item->>'entitlementCents')::bigint<=0 then continue; end if;
    insert into private.eva_sales_commission_entitlements(
      empresa_id,seller_user_id,period_month,plan_id,plan_version,production_cents,excess_cents,multiplier_bps,
      entitlement_cents,settlement_receivable_count,status,snapshot,contract_id,source_first_payment_id,first_payment_at,
      contract_production_cents,contract_excess_cents,production_sequence
    ) values(
      p_empresa_id,p_seller_user_id,p_period_month,v_plan.id,v_plan.version,(v_preview->>'totalProductionCents')::bigint,
      (v_preview->>'excessCents')::bigint,(v_preview->>'multiplierBps')::integer,(v_item->>'entitlementCents')::bigint,
      3,'vesting',v_item,(v_item->>'contractId')::uuid,(v_item->>'firstPaymentId')::uuid,(v_item->>'firstPaymentAt')::timestamptz,
      (v_item->>'productionCents')::bigint,(v_item->>'commissionableExcessCents')::bigint,(v_item->>'sequence')::integer
    ) on conflict(empresa_id,seller_user_id,period_month,plan_id,contract_id) where contract_id is not null do update
      set snapshot=excluded.snapshot
    returning id into v_entitlement_id;
    for v_payment in
      select r.payment_id from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id
      where r.source_contract_id=(v_item->>'contractId')::uuid and r.status='available' and r.reversed_at is null
      order by coalesce(r.available_at,p.paid_at,r.created_at),r.id limit 3
    loop perform private.eva_sales_accrue_settlement_for_payment(v_payment.payment_id); end loop;
  end loop;
  return jsonb_build_object('closingId',v_close_id,'alreadyClosed',false,'preview',v_preview);
end;
$$;

revoke all on function public.eva_sales_preview_seller_period(uuid,uuid,date,uuid) from public,anon,authenticated;
revoke all on function public.eva_sales_close_seller_period(uuid,uuid,date,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_sales_preview_seller_period(uuid,uuid,date,uuid) to authenticated;
grant execute on function public.eva_sales_close_seller_period(uuid,uuid,date,uuid,text) to authenticated;

commit;
