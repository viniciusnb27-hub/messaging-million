-- Retorno por campanha e canal (ROAS): gasto diário de anúncios + relatório.
--
-- * public.eva_ads_spend_daily: gasto por dia, canal, campanha e centro de custo.
--   Lançamento manual pelo dono/gestor (source 'manual') ou gravado pelas frentes Meta Ads
--   (#825) e Google Ads (#822) por eva_ads_spend_ingest (source 'meta_api' / 'google_api').
-- * Flag eva.ads_spend_import, criada DESLIGADA: sem ela eva_ads_spend_ingest não grava.
--   O ROI só calcula; quem lê as APIs de anúncio são as frentes Meta Ads e Google Ads.
-- * public.eva_roas_report: SECURITY INVOKER (RLS de quem chama). Por canal, campanha e
--   centro de custo: gasto, leads, conversas, degustações, cadastros, vendas, receita,
--   custo de IA (reaproveita ai_llm_usage), CPL, CAC, ROAS e LTV estimado.
--
-- Só aditiva. Não toca provedor, WhatsApp, fila, segredo, scheduler nem financeiro
-- existente (só lê). Degustação ainda não tem tabela: sai null até a frente dela.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled,config) values
  ('eva.ads_spend_import',false,'{"meta_ad_account_id":null,"google_customer_id":null,"days_back":3}'::jsonb)
on conflict (flag_key) do nothing;

create table public.eva_ads_spend_daily (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  spend_date date not null,
  channel text not null check (channel ~ '^[A-Z0-9_]{2,32}$'),
  campaign_key text not null default '' check (length(campaign_key) <= 200),
  campaign_name text check (campaign_name is null or length(campaign_name) <= 200),
  cost_center text not null default '' check (length(cost_center) <= 80),
  amount_cents bigint not null check (amount_cents >= 0),
  source text not null default 'manual' check (source in ('manual','meta_api','google_api')),
  note text check (note is null or length(note) <= 500),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, spend_date, channel, campaign_key, cost_center, source)
);
create index eva_ads_spend_daily_empresa_date_idx
  on public.eva_ads_spend_daily (empresa_id, spend_date);

alter table public.eva_ads_spend_daily enable row level security;
create policy eva_ads_spend_daily_manager_select on public.eva_ads_spend_daily
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
create policy eva_ads_spend_daily_manager_insert on public.eva_ads_spend_daily
  for insert to authenticated
  with check (source = 'manual' and private.crm_can_manage_empresa(empresa_id));
create policy eva_ads_spend_daily_manager_update on public.eva_ads_spend_daily
  for update to authenticated
  using (source = 'manual' and private.crm_can_manage_empresa(empresa_id))
  with check (source = 'manual' and private.crm_can_manage_empresa(empresa_id));
create policy eva_ads_spend_daily_manager_delete on public.eva_ads_spend_daily
  for delete to authenticated
  using (source = 'manual' and private.crm_can_manage_empresa(empresa_id));
create policy eva_patient_auth_lock on public.eva_ads_spend_daily
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_ads_spend_daily from public, anon;
grant select, insert, update, delete on public.eva_ads_spend_daily to authenticated;
grant all on public.eva_ads_spend_daily to service_role;

-- Grava o gasto importado (idempotente por dia/canal/campanha/centro/fonte).
create function public.eva_ads_spend_ingest(p_empresa_id uuid, p_source text, p_rows jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_count integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_source not in ('meta_api','google_api')
     or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'ads_spend_ingest_invalid_input' using errcode='22023';
  end if;
  if not coalesce(private.eva_patient_plan_flag(p_empresa_id, 'eva.ads_spend_import'), false) then
    return jsonb_build_object('ingested', 0, 'reason', 'import_disabled');
  end if;
  insert into public.eva_ads_spend_daily(empresa_id, spend_date, channel, campaign_key,
      campaign_name, cost_center, amount_cents, source)
  select p_empresa_id, (r->>'date')::date,
         case p_source when 'meta_api' then 'ANUNCIO_META' else 'ANUNCIO_GOOGLE' end,
         left(coalesce(r->>'campaignKey',''), 200),
         left(nullif(r->>'campaignName',''), 200),
         left(coalesce(r->>'costCenter',''), 80),
         greatest((r->>'amountCents')::bigint, 0), p_source
    from jsonb_array_elements(p_rows) r
  on conflict (empresa_id, spend_date, channel, campaign_key, cost_center, source)
  do update set amount_cents = excluded.amount_cents,
                campaign_name = excluded.campaign_name,
                updated_at = now();
  get diagnostics v_count = row_count;
  return jsonb_build_object('ingested', v_count);
end; $$;
revoke all on function public.eva_ads_spend_ingest(uuid,text,jsonb) from public, anon, authenticated;
grant execute on function public.eva_ads_spend_ingest(uuid,text,jsonb) to service_role;

-- Relatório de retorno. Leads entram pela criação (fuso de São Paulo) dentro do período;
-- vendas e receita são os pagamentos confirmados e não estornados dos contratos desses
-- leads. Custo de IA = ai_llm_usage das conversas desses leads, em reais pelo câmbio
-- informado (estimativa). Custo de chip não entra: ainda não há fonte por lead.
-- Canal = códigos do contrato (ANUNCIO_META, ANUNCIO_GOOGLE, SITE, ...): attribution.channel
-- ou crm_lead_origins.source em maiúsculas; sem nada, NAO_INFORMADO; campanha = attribution.utm_campaign ou campaign_id;
-- centro de custo = attribution.cost_center. Lead sem origem fica em 'sem_origem'.
create function public.eva_roas_report(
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

commit;
