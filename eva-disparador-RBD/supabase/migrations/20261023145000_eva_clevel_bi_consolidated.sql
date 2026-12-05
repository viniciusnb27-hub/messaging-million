-- eva_clevel_bi_20261021 (migration 20261023145000): BI consolidado do C-Level por produto e por cliente.
--
-- Unificação, fase 4 (desenho: docs/eva-unification/cobranca-bi-unificados-desenho.md §4.5).
-- O BI de hoje (eva_executive_bi_summary) vê uma empresa por vez e não tem produto. Este
-- resumo atravessa as empresas do banco único, por mês, produto, cliente (instância do
-- registro central) e tipo de conta de cobrança, e separa sempre:
--   * receita da Yatta: contratos na conta da plataforma (ou na conta legada da EVA);
--   * volume do cliente: o que o cliente cobra dos clientes dele na conta Asaas do CNPJ
--     dele (ex.: mensalidades da Luto). Não é receita da Yatta e nunca é somado a ela.
--
-- * private.eva_bi_product_monthly: resumo mensal, recalculado por mês em uma consulta
--   por conjunto (aguenta 60 mil contratos sem varrer tudo a cada tela).
-- * public.eva_bi_product_monthly_refresh(mês): dono ou serviço (agendador).
-- * public.eva_clevel_bi_by_product / eva_clevel_bi_by_customer: só o dono (C-Level da
--   plataforma). C-Level de cliente continua só com eva_executive_bi_summary da empresa dele.
--
-- Por que SECURITY DEFINER: lê várias empresas e o schema private; cada RPC confere o
-- dono antes de ler. Não grava dado financeiro, não chama provedor.

begin;

create table if not exists private.eva_bi_product_monthly (
  month date not null check (month = date_trunc('month', month)::date),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete cascade,
  product_tenant_id uuid references private.eva_product_tenants(id) on delete cascade,
  account_kind text not null check (account_kind in ('platform', 'customer')),
  billed_cents bigint not null default 0,
  received_cents bigint not null default 0,
  open_cents bigint not null default 0,
  overdue_cents bigint not null default 0,
  active_contracts integer not null default 0,
  new_contracts integer not null default 0,
  cancelled_contracts integer not null default 0,
  usage_quantity bigint not null default 0,
  customer_gmv_cents bigint not null default 0,
  calculated_at timestamptz not null default now()
);
create unique index if not exists eva_bi_product_monthly_key_uidx
  on private.eva_bi_product_monthly(month, empresa_id,
    coalesce(product_id, '00000000-0000-0000-0000-000000000000'::uuid),
    coalesce(product_tenant_id, '00000000-0000-0000-0000-000000000000'::uuid), account_kind);
create index if not exists eva_bi_product_monthly_product_idx
  on private.eva_bi_product_monthly(month, product_id);

alter table private.eva_bi_product_monthly enable row level security;
revoke all on table private.eva_bi_product_monthly from public, anon, authenticated;

-- Recalcula um mês inteiro (apaga e grava o mês). Dia de São Paulo.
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
    ) as product_tenant_id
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
      count(*) filter (where d.activated_at is not null
        and (d.activated_at at time zone 'America/Sao_Paulo')::date < v_next
        and (d.cancelled_at is null or (d.cancelled_at at time zone 'America/Sao_Paulo')::date >= v_next)) as active_count,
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
    usage_quantity, customer_gmv_cents)
  select v_month, k.empresa_id, k.product_id, k.product_tenant_id, k.account_kind,
    coalesce(i.billed, 0), coalesce(p.received, 0), coalesce(i.open_amount, 0), coalesce(i.overdue, 0),
    coalesce(c.active_count, 0), coalesce(c.new_count, 0), coalesce(c.cancelled_count, 0),
    coalesce(u.quantity, 0), coalesce(u.gmv, 0)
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

create or replace function private.eva_clevel_bi_assert_owner()
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not private.eva_is_active_single_owner(auth.uid()) then
    raise exception 'eva_clevel_bi_owner_required' using errcode = '42501';
  end if;
end;
$$;

create or replace function private.eva_clevel_bi_money(p_rows private.eva_bi_product_monthly[])
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'billedCents', coalesce(sum(r.billed_cents), 0),
    'receivedCents', coalesce(sum(r.received_cents), 0),
    'openCents', coalesce(sum(r.open_cents), 0),
    'overdueCents', coalesce(sum(r.overdue_cents), 0))
  from unnest(p_rows) r;
$$;

-- Por produto: receita da Yatta e volume dos clientes em blocos separados.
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
          count(distinct r.product_tenant_id) as customers,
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

-- Por cliente (instância do registro central) de um produto, ou de todos.
create or replace function public.eva_clevel_bi_by_customer(
  p_month_start date,
  p_month_end date default null,
  p_product_code text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start date := date_trunc('month', p_month_start)::date;
  v_end date := date_trunc('month', coalesce(p_month_end, p_month_start))::date;
  v_product_id uuid;
begin
  perform private.eva_clevel_bi_assert_owner();
  if v_start is null or v_end < v_start or v_end > v_start + interval '24 months' then
    raise exception 'eva_bi_month_invalid' using errcode = '22023';
  end if;
  if p_product_code is not null then
    v_product_id := (private.eva_product_canonical(p_product_code)).id;
  end if;
  return jsonb_build_object(
    'periodStart', v_start,
    'periodEnd', v_end,
    'customers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'productTenantId', g.product_tenant_id,
        'displayName', coalesce(tenant.display_name, 'Clientes diretos'),
        'clientEmpresaId', tenant.client_empresa_id,
        'productCode', product.code,
        'yattaRevenue', private.eva_clevel_bi_money(g.platform_rows),
        'customerVolume', private.eva_clevel_bi_money(g.customer_rows),
        'activeContracts', g.active_contracts,
        'usageQuantity', g.usage_quantity,
        'customerGmvCents', g.customer_gmv_cents)
        order by coalesce(tenant.display_name, ''), product.code)
      from (
        select r.product_id, r.product_tenant_id,
          coalesce(array_agg(r) filter (where r.account_kind = 'platform'), '{}') as platform_rows,
          coalesce(array_agg(r) filter (where r.account_kind = 'customer'), '{}') as customer_rows,
          sum(r.active_contracts) filter (where r.month = v_end) as active_contracts,
          sum(r.usage_quantity) as usage_quantity,
          sum(r.customer_gmv_cents) as customer_gmv_cents
        from private.eva_bi_product_monthly r
        where r.month between v_start and v_end
          and (v_product_id is null or r.product_id = v_product_id)
        group by r.product_id, r.product_tenant_id
      ) g
      left join private.eva_product_tenants tenant on tenant.id = g.product_tenant_id
      left join public.eva_products product on product.id = g.product_id
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function private.eva_clevel_bi_assert_owner() from public, anon, authenticated;
revoke all on function private.eva_clevel_bi_money(private.eva_bi_product_monthly[]) from public, anon, authenticated;
revoke all on function public.eva_bi_product_monthly_refresh(date) from public, anon;
revoke all on function public.eva_clevel_bi_by_product(date, date) from public, anon;
revoke all on function public.eva_clevel_bi_by_customer(date, date, text) from public, anon;
grant execute on function public.eva_bi_product_monthly_refresh(date) to authenticated, service_role;
grant execute on function public.eva_clevel_bi_by_product(date, date) to authenticated;
grant execute on function public.eva_clevel_bi_by_customer(date, date, text) to authenticated;

commit;
