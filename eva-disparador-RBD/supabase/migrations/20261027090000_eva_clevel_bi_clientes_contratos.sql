-- Telas: BI executivo com produtos e canais (F9, 26/10).
--
-- Corrige "0 clientes e 1 contrato ativo" no BI consolidado. Causa (confirmada em produção
-- com SELECT agregado): eva_clevel_bi_by_product contava clientes como count(distinct
-- product_tenant_id), mas somava contratos de todas as linhas; contrato sem instância no
-- registro (product_tenant_id nulo) contava como contrato e não como cliente.
--
-- * private.eva_bi_product_monthly.active_customers: clientes com contrato ativo no fim do mês
--   (instância do registro ou, sem ela, o cliente do financeiro), calculado junto do contrato.
-- * Contrato ativo segue a regra do Cockpit: no mês corrente exige status 'active'; em meses
--   fechados vale a data de ativação e de cancelamento.
-- * eva_clevel_bi_by_product.customers passa a somar active_customers do último mês do período.
-- Sem tabela nova, sem grant novo, sem provedor: recria as duas funções existentes (mesma
-- assinatura, SECURITY DEFINER e revoke como antes). O resumo do mês corrente é recalculado
-- pela própria tela ao abrir (ou por "Atualizar").
begin;

alter table private.eva_bi_product_monthly
  add column if not exists active_customers integer not null default 0;

-- SECURITY DEFINER (justificativa): grava o resumo no schema private (sem acesso de authenticated) e lê
-- contratos de várias empresas; confere service_role ou o dono único antes de qualquer leitura.
create or replace function public.eva_bi_product_monthly_refresh(p_month date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_month date := date_trunc('month', p_month)::date;
  v_next date := (date_trunc('month', p_month) + interval '1 month')::date;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_rows integer;
begin
  if auth.role() is distinct from 'service_role'
     and not coalesce(private.eva_is_active_single_owner(auth.uid()), false) then
    raise exception 'eva_billing_account_owner_required' using errcode = '42501';
  end if;
  if p_month is null or v_month < date '2020-01-01' or v_month > v_today then
    raise exception 'eva_bi_month_invalid' using errcode = '22023';
  end if;

  delete from private.eva_bi_product_monthly where month = v_month;

  with contracts as (
    select c.id, c.empresa_id, c.customer_id, c.status, c.activated_at, c.cancelled_at,
      coalesce(c.product_id, private.eva_finance_contract_product_id(c.id)) as product_id,
      coalesce(account.owner_kind, 'platform') as account_kind
    from public.eva_finance_contracts c
    left join private.eva_billing_accounts account on account.id = c.billing_account_id
    -- Rascunho (proposta ainda não aceita) não cobra ninguém: fora do faturado e do atraso.
    where c.status <> 'draft'
  ),
  dims as (
    select c.*, (
      select t.id from private.eva_product_tenants t
      where t.product_id = c.product_id
        and (t.finance_customer_id = c.customer_id
          or (c.account_kind = 'customer' and t.client_empresa_id = c.empresa_id))
      order by (t.finance_customer_id = c.customer_id) desc nulls last, t.created_at
      limit 1
    ) as product_tenant_id,
    -- Mesma regra do Cockpit: contrato ativo. Nos meses já fechados o estado de hoje não vale,
    -- então vale a data de ativação e de cancelamento; no mês corrente exige status ativo.
    (c.activated_at is not null
      and (c.activated_at at time zone 'America/Sao_Paulo')::date < v_next
      and (c.cancelled_at is null or (c.cancelled_at at time zone 'America/Sao_Paulo')::date >= v_next)
      and (v_month < date_trunc('month', v_today)::date or c.status = 'active')) as is_active
    from contracts c
  ),
  installments as (
    select d.empresa_id, d.product_id, d.product_tenant_id, d.account_kind,
      sum(i.amount_cents) filter (where i.due_date >= v_month and i.due_date < v_next and i.status <> 'cancelled') as billed,
      sum(i.amount_cents) filter (where i.status in ('pending', 'overdue') and i.due_date < v_next) as open_amount,
      sum(i.amount_cents) filter (where i.status in ('pending', 'overdue') and i.due_date < least(v_next, v_today)) as overdue
    from dims d join public.eva_finance_installments i on i.contract_id = d.id
    group by 1, 2, 3, 4
  ),
  payments as (
    select d.empresa_id, d.product_id, d.product_tenant_id, d.account_kind, sum(p.amount_cents) as received
    from dims d
    join public.eva_finance_installments i on i.contract_id = d.id
    join public.eva_finance_payments p on p.installment_id = i.id
    where p.status = 'confirmed'
      and (p.paid_at at time zone 'America/Sao_Paulo')::date >= v_month
      and (p.paid_at at time zone 'America/Sao_Paulo')::date < v_next
    group by 1, 2, 3, 4
  ),
  counts as (
    select d.empresa_id, d.product_id, d.product_tenant_id, d.account_kind,
      count(*) filter (where d.is_active) as active_count,
      -- Cliente = a instância no registro ou, sem ela, o cliente do financeiro. Contrato sem
      -- instância continua contando como cliente (antes: 1 contrato ativo e 0 clientes).
      count(distinct coalesce(d.product_tenant_id, d.customer_id)) filter (where d.is_active) as active_customers,
      count(*) filter (where (d.activated_at at time zone 'America/Sao_Paulo')::date >= v_month
        and (d.activated_at at time zone 'America/Sao_Paulo')::date < v_next) as new_count,
      count(*) filter (where (d.cancelled_at at time zone 'America/Sao_Paulo')::date >= v_month
        and (d.cancelled_at at time zone 'America/Sao_Paulo')::date < v_next) as cancelled_count
    from dims d
    group by 1, 2, 3, 4
  ),
  usage_rows as (
    select u.operator_empresa_id as empresa_id, u.product_id, u.product_tenant_id, 'platform'::text as account_kind,
      sum(u.quantity) as quantity, sum(coalesce(u.customer_gmv_cents, 0) * u.quantity) as gmv
    from private.eva_billing_usage_entries u
    where (u.occurred_at at time zone 'America/Sao_Paulo')::date >= v_month
      and (u.occurred_at at time zone 'America/Sao_Paulo')::date < v_next
    group by 1, 2, 3, 4
  ),
  keys as (
    select empresa_id, product_id, product_tenant_id, account_kind from installments
    union select empresa_id, product_id, product_tenant_id, account_kind from payments
    union select empresa_id, product_id, product_tenant_id, account_kind from counts
      where active_count + new_count + cancelled_count > 0
    union select empresa_id, product_id, product_tenant_id, account_kind from usage_rows
  )
  insert into private.eva_bi_product_monthly(month, empresa_id, product_id, product_tenant_id, account_kind,
    billed_cents, received_cents, open_cents, overdue_cents, active_contracts, new_contracts, cancelled_contracts,
    usage_quantity, customer_gmv_cents, active_customers)
  select v_month, k.empresa_id, k.product_id, k.product_tenant_id, k.account_kind,
    coalesce(i.billed, 0), coalesce(p.received, 0), coalesce(i.open_amount, 0), coalesce(i.overdue, 0),
    coalesce(c.active_count, 0), coalesce(c.new_count, 0), coalesce(c.cancelled_count, 0),
    coalesce(u.quantity, 0), coalesce(u.gmv, 0), coalesce(c.active_customers, 0)
  from keys k
  left join installments i on (i.empresa_id, i.product_id, i.product_tenant_id, i.account_kind)
    is not distinct from (k.empresa_id, k.product_id, k.product_tenant_id, k.account_kind)
  left join payments p on (p.empresa_id, p.product_id, p.product_tenant_id, p.account_kind)
    is not distinct from (k.empresa_id, k.product_id, k.product_tenant_id, k.account_kind)
  left join counts c on (c.empresa_id, c.product_id, c.product_tenant_id, c.account_kind)
    is not distinct from (k.empresa_id, k.product_id, k.product_tenant_id, k.account_kind)
  left join usage_rows u on (u.empresa_id, u.product_id, u.product_tenant_id, u.account_kind)
    is not distinct from (k.empresa_id, k.product_id, k.product_tenant_id, k.account_kind);
  get diagnostics v_rows = row_count;
  return jsonb_build_object('month', v_month, 'rows', v_rows, 'calculatedAt', now(), 'externalEffects', false);
end;
$$;

-- SECURITY DEFINER (justificativa): lê o resumo do schema private de todas as empresas; a função chama
-- private.eva_clevel_bi_assert_owner() antes de ler, então só o dono único recebe dados.
create or replace function public.eva_clevel_bi_by_product(p_month_start date, p_month_end date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start date := date_trunc('month', p_month_start)::date;
  v_end date := date_trunc('month', coalesce(p_month_end, p_month_start))::date;
begin
  perform private.eva_clevel_bi_assert_owner();
  if v_start is null or v_end < v_start or v_end > v_start + interval '24 months' then
    raise exception 'eva_bi_month_invalid' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'periodStart', v_start,
    'periodEnd', v_end,
    'calculatedAt', (select max(calculated_at) from private.eva_bi_product_monthly where month between v_start and v_end),
    'products', coalesce((
      select jsonb_agg(jsonb_build_object(
        'productId', g.product_id,
        'productCode', coalesce(product.code, 'SEM_PRODUTO'),
        'productName', coalesce(product.name, 'Sem produto'),
        'yattaRevenue', private.eva_clevel_bi_money(g.platform_rows),
        'customerVolume', private.eva_clevel_bi_money(g.customer_rows),
        'activeContracts', g.active_contracts,
        'newContracts', g.new_contracts,
        'cancelledContracts', g.cancelled_contracts,
        'customers', g.customers,
        'usageQuantity', g.usage_quantity,
        'customerGmvCents', g.customer_gmv_cents)
        order by coalesce(product.code, 'ZZZ'))
      from (
        select r.product_id,
          coalesce(array_agg(r) filter (where r.account_kind = 'platform'), '{}') as platform_rows,
          coalesce(array_agg(r) filter (where r.account_kind = 'customer'), '{}') as customer_rows,
          sum(r.active_contracts) filter (where r.month = v_end) as active_contracts,
          sum(r.new_contracts) as new_contracts,
          sum(r.cancelled_contracts) as cancelled_contracts,
          coalesce(sum(r.active_customers) filter (where r.month = v_end), 0) as customers,
          sum(r.usage_quantity) as usage_quantity,
          sum(r.customer_gmv_cents) as customer_gmv_cents
        from private.eva_bi_product_monthly r
        where r.month between v_start and v_end
        group by r.product_id
      ) g
      left join public.eva_products product on product.id = g.product_id
    ), '[]'::jsonb)
  );
end;
$$;


revoke all on function public.eva_bi_product_monthly_refresh(date) from public, anon;
revoke all on function public.eva_clevel_bi_by_product(date, date) from public, anon;
grant execute on function public.eva_bi_product_monthly_refresh(date) to authenticated, service_role;
grant execute on function public.eva_clevel_bi_by_product(date, date) to authenticated;

commit;
