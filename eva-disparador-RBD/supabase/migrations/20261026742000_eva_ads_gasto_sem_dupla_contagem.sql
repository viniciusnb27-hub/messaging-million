-- Anúncios (Meta, Google) e ROAS: duas correções de número, só leitura (nada é gravado).
--
-- 1. eva_roas_report: o gasto lançado à mão (source 'manual') e o importado da API (meta_api,
--    google_api) do mesmo canal e dia eram somados (a chave única inclui a fonte), contando o
--    gasto duas vezes quando o dono lançava à mão e depois ligava a importação. Agora, para
--    cada canal e dia que tem linha da API, a linha manual fica de fora. Sem linha da API, o
--    lançamento manual continua valendo como antes.
-- 2. eva_google_ads_campaigns: o gasto em centavos era o total de micros dividido por 10000
--    (trunca); a Edge manda ao ROAS o valor de cada dia arredondado (e a Meta também arredonda).
--    Agora a tela do Google soma o valor arredondado de cada dia, igual ao que o ROAS recebe.
--
-- Continua SECURITY INVOKER (RLS de quem chama). Corpo igual ao anterior fora dos trechos acima.
begin;

create or replace function public.eva_roas_report(
  p_empresa_id uuid,
  p_start date,
  p_end date,
  p_usd_brl numeric default 5.50
) returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_from timestamptz;
  v_to timestamptz;
  v_rows jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start
     or p_end - p_start > 400 or p_usd_brl is null or p_usd_brl <= 0 then
    raise exception 'eva_roas_invalid_input' using errcode = '22023';
  end if;
  v_from := p_start::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_end + 1)::timestamp at time zone 'America/Sao_Paulo';

  with lead_base as (
    select l.id as lead_id, l.conversation_id,
           upper(coalesce(nullif(o.attribution->>'channel', ''), nullif(o.source, ''), 'NAO_INFORMADO')) as channel,
           coalesce(nullif(o.attribution->>'utm_campaign', ''), o.campaign_id::text, '') as campaign_key,
           coalesce(nullif(o.attribution->>'cost_center', ''), '') as cost_center
      from public.crm_leads l
      left join lateral (
        select x.source, x.attribution, x.campaign_id
          from public.crm_lead_origins x
         where x.lead_id = l.id
         order by x.first_seen_at asc nulls last, x.created_at asc
         limit 1
      ) o on true
     where l.empresa_id = p_empresa_id and l.created_at >= v_from and l.created_at < v_to
  ), contracts as (
    select b.lead_id, c.id as contract_id, c.monthly_amount_cents, c.fidelity_months
      from lead_base b
      join public.eva_finance_contracts c
        on c.source_lead_id = b.lead_id and c.empresa_id = p_empresa_id
  ), paid as (
    select c.lead_id, sum(p.amount_cents) as revenue_cents
      from contracts c
      join public.eva_finance_installments i on i.contract_id = c.contract_id
      join public.eva_finance_payments p on p.installment_id = i.id
     where p.status = 'confirmed' and p.reversed_at is null
     group by c.lead_id
  ), ai as (
    select b.lead_id, sum(u.estimated_cost_usd) as usd
      from lead_base b
      join public.ai_llm_usage u on u.conversation_id = b.conversation_id and u.empresa_id = p_empresa_id
     where b.conversation_id is not null
     group by b.lead_id
  ), funnel as (
    select b.channel, b.campaign_key, b.cost_center,
           count(*) as leads,
           count(*) filter (where b.conversation_id is not null) as conversations,
           count(*) filter (where exists (select 1 from contracts c where c.lead_id = b.lead_id)) as signups,
           count(*) filter (where pd.revenue_cents is not null) as sales,
           coalesce(sum(pd.revenue_cents), 0) as revenue_cents,
           coalesce(sum(a.usd), 0) as ai_usd,
           avg((select avg(c.monthly_amount_cents) from contracts c where c.lead_id = b.lead_id))
             filter (where pd.revenue_cents is not null) as avg_monthly_cents,
           avg((select avg(c.fidelity_months) from contracts c where c.lead_id = b.lead_id))
             filter (where pd.revenue_cents is not null) as avg_fidelity_months
      from lead_base b
      left join paid pd on pd.lead_id = b.lead_id
      left join ai a on a.lead_id = b.lead_id
     group by 1, 2, 3
  ), spend as (
    select s.channel, s.campaign_key, s.cost_center,
           sum(s.amount_cents) as spend_cents,
           max(s.campaign_name) as campaign_name
      from public.eva_ads_spend_daily s
     where s.empresa_id = p_empresa_id and s.spend_date between p_start and p_end
       -- Gasto lançado à mão não soma com o importado do mesmo canal e dia: a API manda.
       and not (s.source = 'manual' and exists (
         select 1 from public.eva_ads_spend_daily a
          where a.empresa_id = s.empresa_id and a.spend_date = s.spend_date
            and a.channel = s.channel and a.source <> 'manual'))
     group by 1, 2, 3
  ), merged as (
    select coalesce(f.channel, s.channel) as channel,
           coalesce(f.campaign_key, s.campaign_key) as campaign_key,
           coalesce(f.cost_center, s.cost_center) as cost_center,
           s.campaign_name,
           coalesce(s.spend_cents, 0)::bigint as spend_cents,
           coalesce(f.leads, 0)::bigint as leads,
           coalesce(f.conversations, 0)::bigint as conversations,
           coalesce(f.signups, 0)::bigint as signups,
           coalesce(f.sales, 0)::bigint as sales,
           coalesce(f.revenue_cents, 0)::bigint as revenue_cents,
           round(coalesce(f.ai_usd, 0) * p_usd_brl * 100)::bigint as ai_cost_cents,
           f.avg_monthly_cents, f.avg_fidelity_months
      from funnel f
      full join spend s
        on s.channel = f.channel and s.campaign_key = f.campaign_key and s.cost_center = f.cost_center
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'channel', m.channel,
      'campaign_key', m.campaign_key,
      'campaign_name', m.campaign_name,
      'cost_center', m.cost_center,
      'spend_cents', m.spend_cents,
      'leads', m.leads,
      'conversations', m.conversations,
      'trials', null,
      'signups', m.signups,
      'sales', m.sales,
      'revenue_cents', m.revenue_cents,
      'ai_cost_cents', m.ai_cost_cents,
      'cpl_cents', case when m.leads > 0 and m.spend_cents > 0 then round(m.spend_cents::numeric / m.leads) end,
      'cac_cents', case when m.sales > 0 and (m.spend_cents + m.ai_cost_cents) > 0
                        then round((m.spend_cents + m.ai_cost_cents)::numeric / m.sales) end,
      'roas', case when m.spend_cents > 0 then round(m.revenue_cents::numeric / m.spend_cents, 2) end,
      'ltv_estimated_cents', case when m.sales > 0 and m.avg_monthly_cents is not null
                                  then round(m.avg_monthly_cents * coalesce(m.avg_fidelity_months, 12)) end
    ) order by m.spend_cents desc, m.revenue_cents desc, m.channel, m.campaign_key), '[]'::jsonb)
    into v_rows
    from merged m;

  return jsonb_build_object(
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'usd_brl', p_usd_brl,
    'rows', v_rows
  );
end;
$$;
revoke all on function public.eva_roas_report(uuid,date,date,numeric) from public, anon;
grant execute on function public.eva_roas_report(uuid,date,date,numeric) to authenticated, service_role;

create or replace function public.eva_google_ads_campaigns(p_empresa_id uuid, p_start date, p_end date)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with spend as (
    select d.campaign_id,
           (array_agg(d.campaign_name order by d.spend_date desc))[1] as campaign_name,
           (array_agg(d.campaign_status order by d.spend_date desc))[1] as campaign_status,
           (array_agg(d.budget_micros order by d.spend_date desc))[1] as budget_micros,
           (array_agg(d.currency order by d.spend_date desc))[1] as currency,
           sum(round(d.cost_micros / 10000.0))::bigint as spend_cents,
           sum(d.impressions) as impressions,
           sum(d.clicks) as clicks,
           sum(d.conversions) as conversions,
           sum(d.conversions_value) as conversions_value
      from public.eva_google_ads_campaign_daily d
     where d.empresa_id = p_empresa_id and d.spend_date between p_start and p_end
     group by d.campaign_id
  )
  select jsonb_build_object(
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'rows', coalesce(jsonb_agg(jsonb_build_object(
      'campaign_id', campaign_id,
      'campaign_name', campaign_name,
      'status', campaign_status,
      'daily_budget_cents', (budget_micros / 10000),
      'currency', currency,
      'spend_cents', spend_cents,
      'impressions', impressions,
      'clicks', clicks,
      'conversions', conversions,
      'conversions_value', conversions_value,
      'cpc_cents', case when clicks > 0 then round(spend_cents::numeric / clicks) end,
      'cost_per_conversion_cents', case when conversions > 0 then round(spend_cents::numeric / conversions) end
    ) order by spend_cents desc), '[]'::jsonb),
    'totals', jsonb_build_object(
      'spend_cents', coalesce(sum(spend_cents), 0)::bigint,
      'clicks', coalesce(sum(clicks), 0),
      'conversions', coalesce(sum(conversions), 0))
  )
  from spend;
$$;
revoke all on function public.eva_google_ads_campaigns(uuid, date, date) from public, anon;
grant execute on function public.eva_google_ads_campaigns(uuid, date, date) to authenticated;

commit;
