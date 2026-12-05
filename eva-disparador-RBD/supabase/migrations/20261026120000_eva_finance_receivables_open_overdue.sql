-- Financeiro da Diretoria (frente G3, 2026-10-26): "a receber" é o que ainda
-- não entrou, e a parcela vencida passa a ser marcada.
--
-- FIN-07: eva_finance_command_center somava em receivablesAvailableCents os
--   recebíveis 'available', que nascem de um pagamento confirmado (dinheiro que
--   já entrou), e devolvia receivablesOverdueCents fixo em 0. Agora os dois
--   vêm das parcelas em aberto (pending, overdue, partial: valor menos o já
--   confirmado) de contratos ativos ou suspensos; o atraso usa o dia de São
--   Paulo. O valor antigo continua visível como receivedAvailableCents.
-- FIN-08: eva_cash_forecast contava como "entrada prevista" todo recebível que
--   já entrou. Agora são as parcelas em aberto que vencem no horizonte (hoje em
--   São Paulo até hoje + p_days); o vencido sai à parte em
--   overdueReceivablesCents. A pagar e dívida também passam ao dia de São Paulo.
--   Autorização (inclusive o escopo da unidade) e mensagens não mudam.
-- FIN-12: public.eva_finance_mark_overdue_installments, chamada pelo agendador
--   (gate EVA_FINANCE_OVERDUE_WORKER_ENABLED, desligado), marca 'overdue' a
--   parcela 'pending' vencida (dia de São Paulo) de contrato ativo ou suspenso,
--   só nas empresas com o flag eva.finance_overdue_marking (nasce desligado).
--   Idempotente: só toca pending, e o ledger registra cada parcela uma vez.
--   Fica de fora a parcela de plano do paciente ainda sem cobrança no Asaas
--   (external_charge_id nulo): checkout, retentativa (20261024220300) e plano
--   anual (20261024270600) só reconhecem essa parcela como 'pending'.
--   SECURITY DEFINER porque lê os flags em private (sem grant para
--   service_role); search_path vazio e EXECUTE só para service_role.

begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.finance_overdue_marking',false)
on conflict(flag_key) do nothing;

insert into public.eva_reason_codes(code,domain,title,risk_class)
values('FINANCE_CONTROL','FINANCE','Controle financeiro','HIGH')
on conflict(code) do nothing;

create or replace function public.eva_finance_command_center(p_empresa_id uuid,p_period_start date,p_period_end date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_user uuid := auth.uid(); v_dre jsonb; v_payables bigint; v_overdue_payables bigint; v_receivables bigint; v_overdue_receivables bigint; v_received bigint; v_debt bigint; v_units jsonb;
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.management.read') then raise exception 'Sem acesso financeiro' using errcode='42501'; end if;
  v_dre := public.eva_management_dre(p_empresa_id,p_period_start,p_period_end,null);
  select coalesce(sum(amount_cents) filter(where status='pending'),0),coalesce(sum(amount_cents) filter(where status='pending' and due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date),0) into v_payables,v_overdue_payables from public.eva_finance_payables where empresa_id=p_empresa_id;
  select coalesce(sum(o.open_cents),0),coalesce(sum(o.open_cents) filter(where o.due_date<v_today),0) into v_receivables,v_overdue_receivables
  from (
    select n.due_date,greatest(n.amount_cents-coalesce((select sum(p.amount_cents) from public.eva_finance_payments p
      where p.installment_id=n.id and p.status='confirmed'),0),0) as open_cents
    from public.eva_finance_installments n
    join public.eva_finance_contracts c on c.id=n.contract_id and c.empresa_id=n.empresa_id
    where n.empresa_id=p_empresa_id and n.status in ('pending','overdue','partial') and c.status in ('active','suspended')
  ) o;
  select coalesce(sum(net_amount_cents) filter(where status='available'),0) into v_received from public.eva_finance_receivables where empresa_id=p_empresa_id;
  select coalesce(sum(d.principal_cents - coalesce((select sum(i.principal_due_cents) from private.eva_finance_debt_installments i where i.debt_id=d.id and i.status='paid'),0)),0) into v_debt from private.eva_finance_debts d where d.empresa_id=p_empresa_id and d.status='active';
  select coalesce(jsonb_agg(jsonb_build_object('id',u.id,'name',u.name,'type',u.unit_type,'consolidationMode',u.consolidation_mode) order by u.name),'[]'::jsonb) into v_units from private.eva_business_units u where u.empresa_id=p_empresa_id and u.active;
  return jsonb_build_object('dre',v_dre,'payablesPendingCents',v_payables,'payablesOverdueCents',v_overdue_payables,'receivablesAvailableCents',v_receivables,'receivablesOverdueCents',v_overdue_receivables,'receivedAvailableCents',v_received,'debtBalanceCents',v_debt,'units',v_units);
end;
$$;

create or replace function public.eva_cash_forecast(
  p_empresa_id uuid,
  p_days integer default 30,
  p_business_unit_id uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_in bigint;
  v_overdue_in bigint;
  v_out bigint;
  v_debt_out bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode = '42501'; end if;
  if p_days not between 1 and 365 then raise exception 'Horizonte invalido' using errcode = '22023'; end if;
  if p_business_unit_id is null then
    if not private.eva_has_capability(p_empresa_id, v_user, 'finance.cash.read') then
      raise exception 'Sem acesso fluxo de caixa' using errcode = '42501';
    end if;
  elsif not private.eva_business_unit_can_access_scoped(
    p_empresa_id,
    v_user,
    p_business_unit_id,
    'finance.cash.read',
    'franchise.bi.own.read'
  ) then
    raise exception 'Sem acesso fluxo de caixa' using errcode = '42501';
  end if;

  -- Open installments only: what was already received is cash, not inflow.
  select
    coalesce(sum(open_item.open_cents) filter (where open_item.due_date between v_today and v_today + p_days), 0),
    coalesce(sum(open_item.open_cents) filter (where open_item.due_date < v_today), 0)
  into v_in, v_overdue_in
  from (
    select
      installment.due_date,
      greatest(installment.amount_cents - coalesce((
        select sum(payment.amount_cents)
        from public.eva_finance_payments as payment
        where payment.installment_id = installment.id
          and payment.status = 'confirmed'
      ), 0), 0) as open_cents
    from public.eva_finance_installments as installment
    join public.eva_finance_contracts as contract
      on contract.id = installment.contract_id and contract.empresa_id = installment.empresa_id
    where installment.empresa_id = p_empresa_id
      and installment.status in ('pending', 'overdue', 'partial')
      and contract.status in ('active', 'suspended')
      and (
        p_business_unit_id is null
        or exists(
          select 1
          from private.eva_franchise_customer_assignments as assignment
          where assignment.contract_id = contract.id
            and assignment.business_unit_id = p_business_unit_id
            and assignment.active
        )
      )
  ) as open_item;

  select coalesce(sum(payable.amount_cents), 0)
  into v_out
  from public.eva_finance_payables as payable
  where payable.empresa_id = p_empresa_id
    and payable.status = 'pending'
    and payable.due_date between v_today and v_today + p_days
    and (p_business_unit_id is null or payable.business_unit_id = p_business_unit_id);

  select coalesce(sum(installment.principal_due_cents + installment.interest_due_cents + installment.fees_due_cents), 0)
  into v_debt_out
  from private.eva_finance_debt_installments as installment
  join private.eva_finance_debts as debt on debt.id = installment.debt_id
  where debt.empresa_id = p_empresa_id
    and installment.status = 'pending'
    and installment.due_date between v_today and v_today + p_days
    and (p_business_unit_id is null or debt.business_unit_id = p_business_unit_id);

  return jsonb_build_object(
    'days', p_days,
    'expectedInflowCents', v_in,
    'overdueReceivablesCents', v_overdue_in,
    'expectedPayablesCents', v_out,
    'expectedDebtServiceCents', v_debt_out,
    'netForecastCents', v_in - v_out - v_debt_out
  );
end;
$$;

create function public.eva_finance_mark_overdue_installments(p_limit integer default 500)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date; v_marked integer;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_limit is null or p_limit not between 1 and 5000 then raise exception 'overdue_marking_invalid' using errcode='22023'; end if;
  with due as (
    select n.id from public.eva_finance_installments n
    join public.eva_finance_contracts c on c.id=n.contract_id and c.empresa_id=n.empresa_id
    where n.status='pending' and n.due_date<v_today and c.status in ('active','suspended')
      and (n.external_charge_id is not null or not coalesce(c.commercial_snapshot ? 'patientPlan',false))
      and private.eva_patient_plan_flag(n.empresa_id,'eva.finance_overdue_marking')
    order by n.due_date,n.id limit p_limit
    for update of n skip locked
  ), marked as (
    update public.eva_finance_installments n set status='overdue',updated_at=now()
    from due where n.id=due.id and n.status='pending'
    returning n.id,n.empresa_id,n.contract_id,n.due_date,n.amount_cents
  ), ledger as (
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
    select m.empresa_id,private.eva_finance_contract_product_id(m.contract_id),'finance.contract',m.contract_id,
      'finance.installment.overdue','FINANCE_CONTROL',
      jsonb_build_object('installmentId',m.id,'dueDate',m.due_date,'amountCents',m.amount_cents,'today',v_today)
    from marked m
    returning 1
  )
  select count(*) into v_marked from ledger;
  return jsonb_build_object('marked',v_marked,'today',v_today,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_mark_overdue_installments(integer) from public,anon,authenticated;
grant execute on function public.eva_finance_mark_overdue_installments(integer) to service_role;

commit;
