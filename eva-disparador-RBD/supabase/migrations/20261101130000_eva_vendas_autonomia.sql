-- Vendas sozinhas × passadas: quantas vendas pagas a Eva fechou sem passar ao vendedor.
-- Aditiva, só leitura. A Eva grava o marco sales.handoff no eva_event_ledger (process-message)
-- quando a conversa vai para uma pessoa; aqui ele é cruzado com o primeiro pagamento confirmado.
--
-- CONTRATO (a Frente C chama no resumo diário): eva_sales_autonomy_report(p_empresa_id, p_from, p_to)
-- devolve jsonb:
--   period            {start, end}
--   paid_sales        vendas pagas no período = clientes cujo 1º pagamento confirmado (não estornado)
--                     caiu no período (dia de São Paulo); cliente pagante só conta uma vez
--   alone             dessas, sem sales.handoff antes do pagamento (a Eva fechou sozinha)
--   handed            dessas, com sales.handoff antes do pagamento (venda assistida)
--   autonomy_rate     alone / paid_sales, 0 a 1 com 4 casas; null quando paid_sales = 0
--   revenue_alone_cents, revenue_handed_cents   receita confirmada de cada grupo no período
--   handoffs_total    leads com passagem no período (1ª passagem de cada lead)
--   handoff_reasons   [{reason, count}] por motivo, do maior para o menor
--                     (empresa_5_ou_mais_vidas, familia_acima_do_portal, modelo, ...)
-- Entrada inválida (nulo, período invertido ou > 400 dias) levanta 22023. Sem dado pessoal.
--
-- SECURITY INVOKER: o acesso é o da RLS de quem chama (a mesma do eva_roas_report).
begin;

create or replace function public.eva_sales_autonomy_report(
  p_empresa_id uuid,
  p_from date,
  p_to date
) returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_from timestamptz;
  v_to timestamptz;
  v_result jsonb;
begin
  if p_empresa_id is null or p_from is null or p_to is null or p_to < p_from
     or p_to - p_from > 400 then
    raise exception 'eva_sales_autonomy_invalid_input' using errcode = '22023';
  end if;
  v_from := p_from::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_to + 1)::timestamp at time zone 'America/Sao_Paulo';

  with first_paid as (
    select c.source_lead_id as lead_id,
           min(coalesce(p.paid_at, p.created_at)) as first_paid_at
      from public.eva_finance_contracts c
      join public.eva_finance_installments i on i.contract_id = c.id
      join public.eva_finance_payments p on p.installment_id = i.id
     where c.empresa_id = p_empresa_id and c.source_lead_id is not null
       and p.empresa_id = p_empresa_id
       and p.status = 'confirmed' and p.reversed_at is null
     group by c.source_lead_id
  ), sales as (
    select f.lead_id, f.first_paid_at,
           exists (
             select 1 from public.eva_event_ledger e
              where e.empresa_id = p_empresa_id and e.aggregate_type = 'client'
                and e.aggregate_id = f.lead_id and e.event_type = 'sales.handoff'
                and e.occurred_at <= f.first_paid_at
           ) as handed
      from first_paid f
     where f.first_paid_at >= v_from and f.first_paid_at < v_to
  ), revenue as (
    select s.handed, coalesce(sum(p.amount_cents), 0)::bigint as cents
      from sales s
      join public.eva_finance_contracts c
        on c.source_lead_id = s.lead_id and c.empresa_id = p_empresa_id
      join public.eva_finance_installments i on i.contract_id = c.id
      join public.eva_finance_payments p on p.installment_id = i.id
     where p.empresa_id = p_empresa_id and p.status = 'confirmed' and p.reversed_at is null
       and coalesce(p.paid_at, p.created_at) >= v_from and coalesce(p.paid_at, p.created_at) < v_to
     group by s.handed
  ), handoffs as (
    select distinct on (e.aggregate_id)
           e.aggregate_id as lead_id,
           coalesce(nullif(e.payload->>'reason', ''), 'modelo') as reason
      from public.eva_event_ledger e
     where e.empresa_id = p_empresa_id and e.aggregate_type = 'client'
       and e.event_type = 'sales.handoff' and e.aggregate_id is not null
       and e.occurred_at >= v_from and e.occurred_at < v_to
     -- Mesmo instante: desempate pelo nome do motivo, para o resultado não depender da ordem física.
     order by e.aggregate_id, e.occurred_at asc, coalesce(nullif(e.payload->>'reason', ''), 'modelo') asc
  ), reasons as (
    select h.reason, count(*)::bigint as n from handoffs h group by h.reason
  ), tot as (
    select count(*)::bigint as paid,
           count(*) filter (where not handed)::bigint as alone,
           count(*) filter (where handed)::bigint as handed
      from sales
  )
  select jsonb_build_object(
    'period', jsonb_build_object('start', p_from, 'end', p_to),
    'paid_sales', t.paid,
    'alone', t.alone,
    'handed', t.handed,
    'autonomy_rate', case when t.paid > 0 then round(t.alone::numeric / t.paid, 4) end,
    'revenue_alone_cents', coalesce((select r.cents from revenue r where not r.handed), 0),
    'revenue_handed_cents', coalesce((select r.cents from revenue r where r.handed), 0),
    'handoffs_total', (select count(*) from handoffs),
    'handoff_reasons', coalesce((
      select jsonb_agg(jsonb_build_object('reason', r.reason, 'count', r.n) order by r.n desc, r.reason)
        from reasons r), '[]'::jsonb)
  ) into v_result
  from tot t;

  return v_result;
end;
$$;

revoke all on function public.eva_sales_autonomy_report(uuid, date, date) from public, anon;
grant execute on function public.eva_sales_autonomy_report(uuid, date, date) to authenticated, service_role;

commit;
