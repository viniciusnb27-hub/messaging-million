-- Campanhas do Facebook e do Instagram pela Eva (Meta Marketing API), atrás da flag
-- eva.meta_ads, criada DESLIGADA.
--
--   public.eva_meta_ads_settings        por empresa: contas de anúncio usadas e o limite
--                                       máximo de orçamento diário (e de aumento por vez)
--   public.eva_meta_ads_assets          o que o token enxerga: contas de anúncio, páginas e
--                                       contas do Instagram
--   public.eva_meta_ads_objects         campanhas, conjuntos e anúncios (status e orçamento)
--   public.eva_meta_ads_insights_daily  Insights por dia: gasto, impressões, cliques, leads e
--                                       conversões (Pixel + Conversions API)
--   public.eva_meta_ads_actions         pausar/ativar/mudar orçamento: quem pediu, quem
--                                       confirmou, o que mudou e o retorno da Meta
--   public.eva_meta_ads_report          leitura (SECURITY INVOKER): métricas da Meta juntas
--                                       com leads, vendas e receita da Eva por campanha
--
-- Reaproveita a frente "Retorno por campanha" (#809) sem duplicar: o gasto por campanha
-- entra em public.eva_ads_spend_daily (source 'meta_api', campaign_key = id da campanha,
-- a mesma chave da Edge eva-ads-spend-import) e leads/vendas/receita/custo de IA vêm de
-- public.eva_roas_report. As duas são usadas só se existirem (sem dependência de ordem).
--
-- O token (System User do Business Manager) fica só em Edge secret, lido por nome
-- (META_ADS_ACCESS_TOKEN). Nada aqui chama a Meta, liga flag, agendador ou provedor.
--
-- SECURITY DEFINER (justificativa): as RPCs de escrita gravam em tabelas sem escrita para o
-- navegador e conferem a permissão por dentro: pedido e confirmação só da Diretoria (dono
-- C-Level ativo com '*' na empresa, a mesma regra do disparo de campanha); ingestão,
-- confirmação e retorno da Edge só service_role. GRANT restrito em cada função.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('META_ADS_CONTROL', 'INTEGRATIONS',
        'Campanhas Meta: pausar, ativar e mudar orçamento pela Diretoria', 'HIGH')
on conflict (code) do nothing;

-- dono: Diretoria (Ederson); liga e desliga a chave eva.meta_ads por empresa.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.meta_ads', false, '{"days_back":3}'::jsonb)
on conflict (flag_key) do nothing;

-- ── 1. Tabelas ───────────────────────────────────────────────────────────────────────────
create table public.eva_meta_ads_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  ad_account_ids text[] not null default '{}'
    check (array_position(ad_account_ids, null) is null and cardinality(ad_account_ids) <= 20),
  max_daily_budget_cents bigint not null default 20000
    check (max_daily_budget_cents between 100 and 100000000),
  max_increase_pct integer not null default 50 check (max_increase_pct between 1 and 500),
  last_sync_at timestamptz,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table public.eva_meta_ads_assets (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  kind text not null check (kind in ('ad_account', 'page', 'instagram')),
  external_id text not null check (external_id ~ '^(act_)?[0-9]{1,30}$'),
  name text check (name is null or length(name) <= 200),
  status text check (status is null or length(status) <= 40),
  currency text check (currency is null or currency ~ '^[A-Z]{3}$'),
  timezone text check (timezone is null or length(timezone) <= 60),
  parent_id text check (parent_id is null or length(parent_id) <= 40),
  last_seen_at timestamptz not null default now(),
  primary key (empresa_id, kind, external_id)
);

create table public.eva_meta_ads_objects (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  object_id text not null check (object_id ~ '^[0-9]{1,30}$'),
  level text not null check (level in ('campaign', 'adset', 'ad')),
  account_id text check (account_id is null or account_id ~ '^act_[0-9]{1,30}$'),
  campaign_id text check (campaign_id is null or campaign_id ~ '^[0-9]{1,30}$'),
  adset_id text check (adset_id is null or adset_id ~ '^[0-9]{1,30}$'),
  name text check (name is null or length(name) <= 300),
  objective text check (objective is null or length(objective) <= 60),
  status text check (status is null or length(status) <= 40),
  effective_status text check (effective_status is null or length(effective_status) <= 40),
  daily_budget_cents bigint check (daily_budget_cents is null or daily_budget_cents >= 0),
  lifetime_budget_cents bigint check (lifetime_budget_cents is null or lifetime_budget_cents >= 0),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, object_id)
);
create index eva_meta_ads_objects_level_idx on public.eva_meta_ads_objects (empresa_id, level);

create table public.eva_meta_ads_insights_daily (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  level text not null check (level in ('campaign', 'adset', 'ad')),
  object_id text not null check (object_id ~ '^[0-9]{1,30}$'),
  insight_date date not null,
  account_id text check (account_id is null or account_id ~ '^act_[0-9]{1,30}$'),
  campaign_id text check (campaign_id is null or campaign_id ~ '^[0-9]{1,30}$'),
  adset_id text check (adset_id is null or adset_id ~ '^[0-9]{1,30}$'),
  spend_cents bigint not null default 0 check (spend_cents >= 0),
  impressions bigint not null default 0 check (impressions >= 0),
  clicks bigint not null default 0 check (clicks >= 0),
  link_clicks bigint not null default 0 check (link_clicks >= 0),
  leads bigint not null default 0 check (leads >= 0),
  registrations bigint not null default 0 check (registrations >= 0),
  trials bigint not null default 0 check (trials >= 0),
  purchases bigint not null default 0 check (purchases >= 0),
  purchase_value_cents bigint not null default 0 check (purchase_value_cents >= 0),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, level, object_id, insight_date)
);
create index eva_meta_ads_insights_daily_date_idx
  on public.eva_meta_ads_insights_daily (empresa_id, insight_date);

create table public.eva_meta_ads_actions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  object_id text not null check (object_id ~ '^[0-9]{1,30}$'),
  level text not null check (level in ('campaign', 'adset')),
  object_name text check (object_name is null or length(object_name) <= 300),
  action text not null check (action in ('pause', 'activate', 'set_daily_budget')),
  from_status text,
  from_budget_cents bigint,
  to_budget_cents bigint check (to_budget_cents is null or to_budget_cents > 0),
  reason text check (reason is null or length(reason) <= 500),
  recommendation_code text check (recommendation_code is null or recommendation_code ~ '^[A-Z_]{2,40}$'),
  status text not null default 'requested'
    check (status in ('requested', 'executing', 'done', 'failed', 'cancelled', 'expired')),
  requested_by uuid references auth.users(id) on delete set null,
  requested_at timestamptz not null default now(),
  confirmed_by uuid references auth.users(id) on delete set null,
  confirmed_at timestamptz,
  finished_at timestamptz,
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_]{1,80}$'),
  check ((action = 'set_daily_budget') = (to_budget_cents is not null))
);
create index eva_meta_ads_actions_empresa_idx
  on public.eva_meta_ads_actions (empresa_id, requested_at desc);
create index eva_meta_ads_actions_requested_by_idx on public.eva_meta_ads_actions (requested_by);
create index eva_meta_ads_actions_confirmed_by_idx on public.eva_meta_ads_actions (confirmed_by);
create index eva_meta_ads_settings_updated_by_idx on public.eva_meta_ads_settings (updated_by);

-- Leitura: gestor da empresa (a mesma regra do gasto do #809). Escrita só pelas RPCs.
alter table public.eva_meta_ads_settings enable row level security;
create policy eva_meta_ads_settings_manager_select on public.eva_meta_ads_settings
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
create policy eva_patient_auth_lock on public.eva_meta_ads_settings
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_meta_ads_settings from public, anon, authenticated;
grant select on public.eva_meta_ads_settings to authenticated;
grant all on public.eva_meta_ads_settings to service_role;
alter table public.eva_meta_ads_assets enable row level security;
create policy eva_meta_ads_assets_manager_select on public.eva_meta_ads_assets
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
create policy eva_patient_auth_lock on public.eva_meta_ads_assets
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_meta_ads_assets from public, anon, authenticated;
grant select on public.eva_meta_ads_assets to authenticated;
grant all on public.eva_meta_ads_assets to service_role;
alter table public.eva_meta_ads_objects enable row level security;
create policy eva_meta_ads_objects_manager_select on public.eva_meta_ads_objects
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
create policy eva_patient_auth_lock on public.eva_meta_ads_objects
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_meta_ads_objects from public, anon, authenticated;
grant select on public.eva_meta_ads_objects to authenticated;
grant all on public.eva_meta_ads_objects to service_role;
alter table public.eva_meta_ads_insights_daily enable row level security;
create policy eva_meta_ads_insights_daily_manager_select on public.eva_meta_ads_insights_daily
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
create policy eva_patient_auth_lock on public.eva_meta_ads_insights_daily
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_meta_ads_insights_daily from public, anon, authenticated;
grant select on public.eva_meta_ads_insights_daily to authenticated;
grant all on public.eva_meta_ads_insights_daily to service_role;
alter table public.eva_meta_ads_actions enable row level security;
create policy eva_meta_ads_actions_manager_select on public.eva_meta_ads_actions
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
create policy eva_patient_auth_lock on public.eva_meta_ads_actions
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
revoke all on public.eva_meta_ads_actions from public, anon, authenticated;
grant select on public.eva_meta_ads_actions to authenticated;
grant all on public.eva_meta_ads_actions to service_role;

-- ── 2. Auxiliares ────────────────────────────────────────────────────────────────────────
-- Diretoria = dono C-Level ativo com '*' na empresa (mesma regra de eva_campaign_launch).
create function private.eva_meta_ads_is_diretoria(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer
set search_path = pg_catalog, public, private as $$
  select p_empresa_id is not null and p_user_id is not null
     and coalesce(private.eva_profile_is_active(p_user_id), false)
     and coalesce(private.eva_is_c_level_owner(p_user_id), false)
     and coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, p_user_id)), false);
$$;
revoke all on function private.eva_meta_ads_is_diretoria(uuid, uuid)
  from public, anon, authenticated, service_role;

create function private.eva_meta_ads_enabled(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(private.eva_patient_plan_flag(p_empresa_id, 'eva.meta_ads'), false);
$$;
revoke all on function private.eva_meta_ads_enabled(uuid) from public, anon, authenticated, service_role;

-- Configuração efetiva (linha da empresa ou os padrões da tabela).
create function private.eva_meta_ads_settings_of(p_empresa_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'ad_account_ids', to_jsonb(coalesce(s.ad_account_ids, '{}'::text[])),
    'max_daily_budget_cents', coalesce(s.max_daily_budget_cents, 20000),
    'max_increase_pct', coalesce(s.max_increase_pct, 50),
    'last_sync_at', s.last_sync_at,
    'days_back', coalesce((
      coalesce((select d.config from private.eva_feature_flag_defaults d
                 where d.flag_key = 'eva.meta_ads'), '{}'::jsonb)
      || coalesce((select o.config from private.eva_feature_flag_overrides o
                    where o.empresa_id = p_empresa_id and o.flag_key = 'eva.meta_ads'), '{}'::jsonb)
    )->>'days_back', '3')::integer)
  from (select 1) one
  left join public.eva_meta_ads_settings s on s.empresa_id = p_empresa_id;
$$;
revoke all on function private.eva_meta_ads_settings_of(uuid) from public, anon, authenticated, service_role;

-- Evento sem dado pessoal (ids, valores e códigos).
create function private.eva_meta_ads_event(p_action public.eva_meta_ads_actions, p_event text, p_actor uuid)
returns void language sql security definer set search_path = '' as $$
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
                                      reason_code, payload, actor_user_id)
  values (p_action.empresa_id, 'ads.meta.action', p_action.id, p_event, 'META_ADS_CONTROL',
          jsonb_build_object('actionId', p_action.id, 'objectId', p_action.object_id,
                             'level', p_action.level, 'action', p_action.action,
                             'fromStatus', p_action.from_status,
                             'fromBudgetCents', p_action.from_budget_cents,
                             'toBudgetCents', p_action.to_budget_cents,
                             'recommendationCode', p_action.recommendation_code,
                             'status', p_action.status, 'code', p_action.error_code,
                             'source', 'EVA_META_ADS'),
          p_actor);
$$;
revoke all on function private.eva_meta_ads_event(public.eva_meta_ads_actions, text, uuid)
  from public, anon, authenticated, service_role;

-- Canal do gasto no "Retorno por campanha" (#809): código do contrato, igual ao de eva_lead_attribution.
create function private.eva_meta_ads_spend_channel()
returns text language sql immutable set search_path = '' as $$ select 'ANUNCIO_META'::text $$;
revoke all on function private.eva_meta_ads_spend_channel() from public, anon, authenticated, service_role;

-- Limite de orçamento: teto absoluto e aumento máximo por vez sobre o orçamento atual.
create function private.eva_meta_ads_budget_check(p_empresa_id uuid, p_from bigint, p_to bigint)
returns void language plpgsql stable security definer set search_path = '' as $$
declare v_settings jsonb := private.eva_meta_ads_settings_of(p_empresa_id);
begin
  if p_to is null or p_to < 100 then
    raise exception 'meta_ads_budget_too_low' using errcode = '22023';
  end if;
  if p_to > (v_settings->>'max_daily_budget_cents')::bigint then
    raise exception 'meta_ads_budget_above_limit' using errcode = '22023';
  end if;
  if coalesce(p_from, 0) > 0 and p_to > p_from
     and (p_to - p_from) * 100 > p_from * (v_settings->>'max_increase_pct')::bigint then
    raise exception 'meta_ads_budget_step_above_limit' using errcode = '22023';
  end if;
end $$;
revoke all on function private.eva_meta_ads_budget_check(uuid, bigint, bigint)
  from public, anon, authenticated, service_role;

-- ── 3. Para a tela (authenticated) ───────────────────────────────────────────────────────
create function public.eva_meta_ads_access(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare v_manager boolean := coalesce(private.crm_can_manage_empresa(p_empresa_id), false);
begin
  return jsonb_build_object(
    'manager', v_manager,
    'diretoria', v_manager and private.eva_meta_ads_is_diretoria(p_empresa_id, auth.uid()),
    'enabled', v_manager and private.eva_meta_ads_enabled(p_empresa_id));
end $$;
revoke all on function public.eva_meta_ads_access(uuid) from public, anon;
grant execute on function public.eva_meta_ads_access(uuid) to authenticated;

-- Relatório por campanha: Meta (gasto, impressões, cliques, CTR, CPC, leads e conversões)
-- + Eva (leads, vendas, receita, custo de IA via eva_roas_report, canal ANUNCIO_META).
-- Junção: campaign_key do lead (utm_campaign ou campaign_id gravados na captação) igual
-- ao id da campanha, ou igual ao nome quando o nome é único. O que é Meta na Eva e não
-- casa com nenhuma campanha sai em "unmatched" (ex.: lead só com fbclid, sem UTM).
create function public.eva_meta_ads_report(p_empresa_id uuid, p_start date, p_end date)
returns jsonb language plpgsql stable security invoker
set search_path = pg_catalog, public as $$
declare
  v_access jsonb;
  v_roi jsonb;
  v_roi_rows jsonb := '[]'::jsonb;
  v_roi_source text := 'pendente';
  v_campaigns jsonb;
  v_adsets jsonb;
  v_ads jsonb;
  v_unmatched jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start
     or p_end - p_start > 400 then
    raise exception 'eva_meta_ads_invalid_input' using errcode = '22023';
  end if;
  v_access := public.eva_meta_ads_access(p_empresa_id);
  if not (v_access->>'manager')::boolean then
    raise exception 'eva_meta_ads_access_denied' using errcode = '42501';
  end if;
  if to_regprocedure('public.eva_roas_report(uuid,date,date,numeric)') is not null then
    execute 'select public.eva_roas_report($1, $2, $3)' into v_roi using p_empresa_id, p_start, p_end;
    v_roi_rows := coalesce(v_roi->'rows', '[]'::jsonb);
    v_roi_source := 'eva_roas_report';
  end if;

  with roi as (
    select coalesce(r->>'campaign_key', '') as campaign_key, coalesce((r->>'leads')::bigint, 0) as leads,
           coalesce((r->>'signups')::bigint, 0) as signups, coalesce((r->>'sales')::bigint, 0) as sales,
           coalesce((r->>'revenue_cents')::bigint, 0) as revenue_cents,
           coalesce((r->>'ai_cost_cents')::bigint, 0) as ai_cost_cents,
           (r->>'cpl_cents')::numeric as cpl_cents, (r->>'cac_cents')::numeric as cac_cents,
           (r->>'roas')::numeric as roas,
           case when r->>'ltv_estimated_cents' is not null
                then coalesce((r->>'sales')::bigint, 0) end as ltv_sales,
           (r->>'ltv_estimated_cents')::numeric * coalesce((r->>'sales')::bigint, 0) as ltv_weighted
      from jsonb_array_elements(v_roi_rows) r
     where r->>'channel' = 'ANUNCIO_META'
  ), ins as (
    select i.level, i.object_id, sum(i.spend_cents) as spend_cents, sum(i.impressions) as impressions,
           sum(i.clicks) as clicks, sum(i.link_clicks) as link_clicks, sum(i.leads) as leads,
           sum(i.registrations) as registrations, sum(i.trials) as trials,
           sum(i.purchases) as purchases, sum(i.purchase_value_cents) as purchase_value_cents
      from public.eva_meta_ads_insights_daily i
     where i.empresa_id = p_empresa_id and i.insight_date between p_start and p_end
     group by 1, 2
  ), camp as (
    select o.*, coalesce(i.spend_cents, 0) as spend_cents, coalesce(i.impressions, 0) as impressions,
           coalesce(i.clicks, 0) as clicks, coalesce(i.link_clicks, 0) as link_clicks,
           coalesce(i.leads, 0) as meta_leads, coalesce(i.registrations, 0) as registrations,
           coalesce(i.trials, 0) as trials, coalesce(i.purchases, 0) as purchases,
           coalesce(i.purchase_value_cents, 0) as purchase_value_cents,
           count(*) over (partition by lower(coalesce(o.name, ''))) as same_name
      from public.eva_meta_ads_objects o
      left join ins i on i.level = 'campaign' and i.object_id = o.object_id
     where o.empresa_id = p_empresa_id and o.level = 'campaign'
       and (i.object_id is not null or o.effective_status = 'ACTIVE')
  ), matched as (
    select c.object_id, r.*
      from camp c
      join roi r
        on r.campaign_key = c.object_id
        or (c.same_name = 1 and r.campaign_key <> '' and lower(r.campaign_key) = lower(c.name)
            and not exists (select 1 from camp c2 where c2.object_id = r.campaign_key))
  ), eva as (
    select m.object_id, sum(m.leads) as leads, sum(m.signups) as signups, sum(m.sales) as sales,
           sum(m.revenue_cents) as revenue_cents, sum(m.ai_cost_cents) as ai_cost_cents,
           case when sum(m.ltv_sales) > 0 then round(sum(m.ltv_weighted) / sum(m.ltv_sales)) end as ltv_cents,
           -- CPL, CAC e ROAS são do eva_roas_report (fonte única). Com duas linhas casadas
           -- (id e nome) não há valor único: fica vazio em vez de recalcular aqui.
           case when count(*) = 1 then max(m.cpl_cents) end as cpl_cents,
           case when count(*) = 1 then max(m.cac_cents) end as cac_cents,
           case when count(*) = 1 then max(m.roas) end as roas
      from matched m group by 1
  ), rows as (
    select c.*, coalesce(e.leads, 0) as eva_leads, coalesce(e.signups, 0) as eva_signups,
           coalesce(e.sales, 0) as eva_sales, coalesce(e.revenue_cents, 0) as eva_revenue_cents,
           coalesce(e.ai_cost_cents, 0) as eva_ai_cost_cents, e.ltv_cents as eva_ltv_cents,
           e.cpl_cents as eva_cpl_cents, e.cac_cents as eva_cac_cents, e.roas as eva_roas
      from camp c left join eva e on e.object_id = c.object_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.object_id, 'name', r.name, 'account_id', r.account_id, 'objective', r.objective,
      'status', r.status, 'effective_status', r.effective_status,
      'daily_budget_cents', r.daily_budget_cents, 'lifetime_budget_cents', r.lifetime_budget_cents,
      'spend_cents', r.spend_cents, 'impressions', r.impressions, 'clicks', r.clicks,
      'link_clicks', r.link_clicks,
      'ctr', case when r.impressions > 0 then round(r.clicks::numeric * 100 / r.impressions, 2) end,
      'cpc_cents', case when r.clicks > 0 then round(r.spend_cents::numeric / r.clicks) end,
      'meta_leads', r.meta_leads, 'meta_registrations', r.registrations, 'meta_trials', r.trials,
      'meta_purchases', r.purchases, 'meta_purchase_value_cents', r.purchase_value_cents,
      'leads', r.eva_leads, 'signups', r.eva_signups, 'sales', r.eva_sales,
      'revenue_cents', r.eva_revenue_cents, 'ai_cost_cents', r.eva_ai_cost_cents,
      'cpl_cents', r.eva_cpl_cents, 'cac_cents', r.eva_cac_cents, 'roas', r.eva_roas,
      'ltv_estimated_cents', r.eva_ltv_cents
    ) order by r.spend_cents desc, r.eva_revenue_cents desc, r.object_id), '[]'::jsonb)
    into v_campaigns
    from rows r;

  -- Meta na Eva sem campanha correspondente (ex.: lead só com fbclid, sem UTM).
  select jsonb_build_object('leads', coalesce(sum((r->>'leads')::bigint), 0),
                            'sales', coalesce(sum((r->>'sales')::bigint), 0),
                            'revenue_cents', coalesce(sum((r->>'revenue_cents')::bigint), 0))
    into v_unmatched
    from jsonb_array_elements(v_roi_rows) r
   where r->>'channel' = 'ANUNCIO_META'
     and not exists (
       select 1 from public.eva_meta_ads_objects c
        where c.empresa_id = p_empresa_id and c.level = 'campaign'
          and (c.object_id = coalesce(r->>'campaign_key', '')
               or (coalesce(r->>'campaign_key', '') <> ''
                   and lower(r->>'campaign_key') = lower(coalesce(c.name, '')))));

  with ins as (
    select i.level, i.object_id, sum(i.spend_cents) as spend_cents, sum(i.impressions) as impressions,
           sum(i.clicks) as clicks, sum(i.leads) as leads,
           sum(i.registrations + i.trials + i.purchases) as conversions
      from public.eva_meta_ads_insights_daily i
     where i.empresa_id = p_empresa_id and i.insight_date between p_start and p_end
       and i.level in ('adset', 'ad')
     group by 1, 2
  ), lvl as (
    select o.level, jsonb_build_object(
             'id', o.object_id, 'name', o.name, 'campaign_id', o.campaign_id, 'adset_id', o.adset_id,
             'status', o.status, 'effective_status', o.effective_status,
             'daily_budget_cents', o.daily_budget_cents,
             'spend_cents', coalesce(i.spend_cents, 0), 'impressions', coalesce(i.impressions, 0),
             'clicks', coalesce(i.clicks, 0),
             'ctr', case when i.impressions > 0 then round(i.clicks::numeric * 100 / i.impressions, 2) end,
             'cpc_cents', case when i.clicks > 0 then round(i.spend_cents::numeric / i.clicks) end,
             'meta_leads', coalesce(i.leads, 0), 'meta_conversions', coalesce(i.conversions, 0)) as item,
           row_number() over (partition by o.level order by coalesce(i.spend_cents, 0) desc, o.object_id) as rn
      from public.eva_meta_ads_objects o
      left join ins i on i.level = o.level and i.object_id = o.object_id
     where o.empresa_id = p_empresa_id and o.level in ('adset', 'ad')
       and (i.object_id is not null or o.effective_status = 'ACTIVE')
  )
  select coalesce(jsonb_agg(item order by rn) filter (where level = 'adset' and rn <= 300), '[]'::jsonb),
         coalesce(jsonb_agg(item order by rn) filter (where level = 'ad' and rn <= 300), '[]'::jsonb)
    into v_adsets, v_ads
    from lvl;

  return jsonb_build_object(
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'access', v_access,
    'settings', (select to_jsonb(s) - 'empresa_id' - 'updated_by'
                   from public.eva_meta_ads_settings s where s.empresa_id = p_empresa_id),
    'assets', coalesce((select jsonb_agg(jsonb_build_object('kind', a.kind, 'id', a.external_id,
                          'name', a.name, 'status', a.status, 'currency', a.currency,
                          'parent_id', a.parent_id) order by a.kind, a.name)
                          from public.eva_meta_ads_assets a where a.empresa_id = p_empresa_id), '[]'::jsonb),
    'roi_source', v_roi_source,
    'campaigns', v_campaigns,
    'adsets', v_adsets,
    'ads', v_ads,
    'unmatched', v_unmatched,
    'actions', coalesce((select jsonb_agg(to_jsonb(x) - 'empresa_id' order by x.requested_at desc)
                           from (select * from public.eva_meta_ads_actions a
                                  where a.empresa_id = p_empresa_id
                                  order by a.requested_at desc limit 30) x), '[]'::jsonb));
end $$;
revoke all on function public.eva_meta_ads_report(uuid, date, date) from public, anon;
grant execute on function public.eva_meta_ads_report(uuid, date, date) to authenticated;

-- Limite de orçamento e contas usadas: só a Diretoria.
create function public.eva_meta_ads_settings_save(
  p_empresa_id uuid,
  p_max_daily_budget_cents bigint,
  p_max_increase_pct integer,
  p_ad_account_ids text[] default null
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := auth.uid();
  v_ids text[];
begin
  if not private.eva_meta_ads_is_diretoria(p_empresa_id, v_user) then
    raise exception 'meta_ads_diretoria_required' using errcode = '42501';
  end if;
  if p_max_daily_budget_cents is null or p_max_daily_budget_cents not between 100 and 100000000
     or p_max_increase_pct is null or p_max_increase_pct not between 1 and 500 then
    raise exception 'meta_ads_settings_invalid' using errcode = '22023';
  end if;
  select coalesce(array_agg(distinct 'act_' || regexp_replace(x, '^act_', '')), '{}')
    into v_ids
    from unnest(coalesce(p_ad_account_ids, '{}'::text[])) x;
  if exists (select 1 from unnest(v_ids) x where x !~ '^act_[0-9]{1,30}$') or cardinality(v_ids) > 20 then
    raise exception 'meta_ads_settings_invalid' using errcode = '22023';
  end if;
  insert into public.eva_meta_ads_settings(empresa_id, ad_account_ids, max_daily_budget_cents,
                                           max_increase_pct, updated_by, updated_at)
  values (p_empresa_id, v_ids, p_max_daily_budget_cents, p_max_increase_pct, v_user, now())
  on conflict (empresa_id) do update
    set ad_account_ids = case when p_ad_account_ids is null
                              then eva_meta_ads_settings.ad_account_ids else excluded.ad_account_ids end,
        max_daily_budget_cents = excluded.max_daily_budget_cents,
        max_increase_pct = excluded.max_increase_pct,
        updated_by = v_user, updated_at = now();
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
                                      reason_code, payload, actor_user_id)
  values (p_empresa_id, 'ads.meta.settings', p_empresa_id, 'ads.meta.settings.changed', 'META_ADS_CONTROL',
          jsonb_build_object('maxDailyBudgetCents', p_max_daily_budget_cents,
                             'maxIncreasePct', p_max_increase_pct,
                             'adAccounts', cardinality(v_ids), 'source', 'EVA_META_ADS'),
          v_user);
  return private.eva_meta_ads_settings_of(p_empresa_id);
end $$;
revoke all on function public.eva_meta_ads_settings_save(uuid, bigint, integer, text[]) from public, anon;
grant execute on function public.eva_meta_ads_settings_save(uuid, bigint, integer, text[]) to authenticated;

-- Passo 1 do controle: a Diretoria pede (a tela mostra "de → para" e pede a confirmação).
create function public.eva_meta_ads_action_request(
  p_empresa_id uuid,
  p_object_id text,
  p_action text,
  p_daily_budget_cents bigint default null,
  p_reason text default null,
  p_recommendation_code text default null
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := auth.uid();
  v_object public.eva_meta_ads_objects;
  v_action public.eva_meta_ads_actions;
begin
  if not private.eva_meta_ads_is_diretoria(p_empresa_id, v_user) then
    raise exception 'meta_ads_diretoria_required' using errcode = '42501';
  end if;
  if not private.eva_meta_ads_enabled(p_empresa_id) then
    raise exception 'meta_ads_disabled' using errcode = '55000';
  end if;
  if p_action is null or p_action not in ('pause', 'activate', 'set_daily_budget')
     or (p_action = 'set_daily_budget') <> (p_daily_budget_cents is not null) then
    raise exception 'meta_ads_action_invalid' using errcode = '22023';
  end if;
  select * into v_object from public.eva_meta_ads_objects o
   where o.empresa_id = p_empresa_id and o.object_id = p_object_id and o.level in ('campaign', 'adset')
   for update;
  if not found then
    raise exception 'meta_ads_object_not_found' using errcode = 'P0002';
  end if;
  if p_action = 'set_daily_budget' then
    if v_object.daily_budget_cents is null or v_object.daily_budget_cents = 0 then
      raise exception 'meta_ads_budget_not_daily' using errcode = '22023';
    end if;
    perform private.eva_meta_ads_budget_check(p_empresa_id, v_object.daily_budget_cents, p_daily_budget_cents);
  end if;

  -- Um pedido aberto por objeto: o anterior é cancelado.
  update public.eva_meta_ads_actions a set status = 'cancelled', finished_at = now()
   where a.empresa_id = p_empresa_id and a.object_id = p_object_id and a.status = 'requested';

  insert into public.eva_meta_ads_actions(empresa_id, object_id, level, object_name, action, from_status,
                                          from_budget_cents, to_budget_cents, reason,
                                          recommendation_code, requested_by)
  values (p_empresa_id, p_object_id, v_object.level, v_object.name, p_action, v_object.status,
          v_object.daily_budget_cents, p_daily_budget_cents, nullif(left(btrim(p_reason), 500), ''),
          nullif(p_recommendation_code, ''), v_user)
  returning * into v_action;
  perform private.eva_meta_ads_event(v_action, 'ads.meta.action.requested', v_user);
  return to_jsonb(v_action) - 'empresa_id';
end $$;
revoke all on function public.eva_meta_ads_action_request(uuid, text, text, bigint, text, text) from public, anon;
grant execute on function public.eva_meta_ads_action_request(uuid, text, text, bigint, text, text) to authenticated;

create function public.eva_meta_ads_action_cancel(p_action_id uuid)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := auth.uid();
  v_action public.eva_meta_ads_actions;
begin
  select * into v_action from public.eva_meta_ads_actions where id = p_action_id for update;
  if not found or not private.eva_meta_ads_is_diretoria(v_action.empresa_id, v_user) then
    raise exception 'meta_ads_diretoria_required' using errcode = '42501';
  end if;
  if v_action.status <> 'requested' then
    raise exception 'meta_ads_action_not_pending' using errcode = '55000';
  end if;
  update public.eva_meta_ads_actions set status = 'cancelled', finished_at = now()
   where id = p_action_id returning * into v_action;
  perform private.eva_meta_ads_event(v_action, 'ads.meta.action.cancelled', v_user);
  return to_jsonb(v_action) - 'empresa_id';
end $$;
revoke all on function public.eva_meta_ads_action_cancel(uuid) from public, anon;
grant execute on function public.eva_meta_ads_action_cancel(uuid) to authenticated;

-- ── 4. Para a Edge eva-meta-ads (service_role) ───────────────────────────────────────────
create function public.eva_meta_ads_config(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_empresa_id is null or not private.eva_meta_ads_enabled(p_empresa_id) then
    return jsonb_build_object('enabled', false);
  end if;
  return jsonb_build_object(
    'enabled', true,
    'settings', private.eva_meta_ads_settings_of(p_empresa_id),
    'known_ad_accounts', coalesce((select jsonb_agg(a.external_id order by a.external_id)
                                     from public.eva_meta_ads_assets a
                                    where a.empresa_id = p_empresa_id and a.kind = 'ad_account'), '[]'::jsonb));
end $$;
revoke all on function public.eva_meta_ads_config(uuid) from public, anon, authenticated;
grant execute on function public.eva_meta_ads_config(uuid) to service_role;

-- Empresas com a flag ligada (o agendador chama a Edge sem corpo).
create function public.eva_meta_ads_enabled_empresas()
returns setof uuid language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  return query
    select e.id from public.crm_empresas e
     where private.eva_meta_ads_enabled(e.id)
     order by e.id
     limit 50;
end $$;
revoke all on function public.eva_meta_ads_enabled_empresas() from public, anon, authenticated;
grant execute on function public.eva_meta_ads_enabled_empresas() to service_role;

-- Grava o que a Meta devolveu (idempotente) e alimenta o gasto do ROI (#809), se existir.
create function public.eva_meta_ads_ingest(p_empresa_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_assets integer := 0;
  v_objects integer := 0;
  v_insights integer := 0;
  v_spend integer := 0;
  v_insight_rows jsonb := coalesce(p_payload->'insights', '[]'::jsonb);
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_payload is null or jsonb_typeof(p_payload) <> 'object'
     or jsonb_typeof(coalesce(p_payload->'assets', '[]'::jsonb)) <> 'array'
     or jsonb_typeof(coalesce(p_payload->'objects', '[]'::jsonb)) <> 'array'
     or jsonb_typeof(v_insight_rows) <> 'array' then
    raise exception 'meta_ads_ingest_invalid_input' using errcode = '22023';
  end if;
  if not private.eva_meta_ads_enabled(p_empresa_id) then
    return jsonb_build_object('ingested', 0, 'reason', 'disabled');
  end if;

  insert into public.eva_meta_ads_assets(empresa_id, kind, external_id, name, status, currency,
                                         timezone, parent_id, last_seen_at)
  select p_empresa_id, a->>'kind', a->>'id', left(a->>'name', 200), left(a->>'status', 40),
         nullif(a->>'currency', ''), left(a->>'timezone', 60), left(a->>'parentId', 40), now()
    from jsonb_array_elements(coalesce(p_payload->'assets', '[]'::jsonb)) a
  on conflict (empresa_id, kind, external_id) do update
    set name = excluded.name, status = excluded.status, currency = excluded.currency,
        timezone = excluded.timezone, parent_id = excluded.parent_id, last_seen_at = now();
  get diagnostics v_assets = row_count;

  insert into public.eva_meta_ads_objects(empresa_id, object_id, level, account_id, campaign_id,
         adset_id, name, objective, status, effective_status, daily_budget_cents,
         lifetime_budget_cents, updated_at)
  select p_empresa_id, o->>'id', o->>'level', nullif(o->>'accountId', ''), nullif(o->>'campaignId', ''),
         nullif(o->>'adsetId', ''), left(o->>'name', 300), left(o->>'objective', 60),
         left(o->>'status', 40), left(o->>'effectiveStatus', 40),
         (o->>'dailyBudgetCents')::bigint, (o->>'lifetimeBudgetCents')::bigint, now()
    from jsonb_array_elements(coalesce(p_payload->'objects', '[]'::jsonb)) o
  on conflict (empresa_id, object_id) do update
    set level = excluded.level, account_id = excluded.account_id, campaign_id = excluded.campaign_id,
        adset_id = excluded.adset_id, name = excluded.name, objective = excluded.objective,
        status = excluded.status, effective_status = excluded.effective_status,
        daily_budget_cents = excluded.daily_budget_cents,
        lifetime_budget_cents = excluded.lifetime_budget_cents, updated_at = now();
  get diagnostics v_objects = row_count;

  -- Objeto arquivado/apagado ainda aparece nos Insights: fica registrado só com o nome.
  insert into public.eva_meta_ads_objects(empresa_id, object_id, level, account_id, campaign_id,
                                          adset_id, name)
  select distinct on (r->>'objectId') p_empresa_id, r->>'objectId', r->>'level',
         nullif(r->>'accountId', ''), nullif(r->>'campaignId', ''), nullif(r->>'adsetId', ''),
         left(r->>'name', 300)
    from jsonb_array_elements(v_insight_rows) r
  on conflict (empresa_id, object_id) do nothing;

  insert into public.eva_meta_ads_insights_daily(empresa_id, level, object_id, insight_date, account_id,
         campaign_id, adset_id, spend_cents, impressions, clicks, link_clicks, leads, registrations,
         trials, purchases, purchase_value_cents, updated_at)
  select p_empresa_id, r->>'level', r->>'objectId', (r->>'date')::date, nullif(r->>'accountId', ''),
         nullif(r->>'campaignId', ''), nullif(r->>'adsetId', ''),
         greatest(coalesce((r->>'spendCents')::bigint, 0), 0),
         greatest(coalesce((r->>'impressions')::bigint, 0), 0),
         greatest(coalesce((r->>'clicks')::bigint, 0), 0),
         greatest(coalesce((r->>'linkClicks')::bigint, 0), 0),
         greatest(coalesce((r->>'leads')::bigint, 0), 0),
         greatest(coalesce((r->>'registrations')::bigint, 0), 0),
         greatest(coalesce((r->>'trials')::bigint, 0), 0),
         greatest(coalesce((r->>'purchases')::bigint, 0), 0),
         greatest(coalesce((r->>'purchaseValueCents')::bigint, 0), 0), now()
    from jsonb_array_elements(v_insight_rows) r
  on conflict (empresa_id, level, object_id, insight_date) do update
    set account_id = excluded.account_id, campaign_id = excluded.campaign_id, adset_id = excluded.adset_id,
        spend_cents = excluded.spend_cents, impressions = excluded.impressions, clicks = excluded.clicks,
        link_clicks = excluded.link_clicks, leads = excluded.leads,
        registrations = excluded.registrations, trials = excluded.trials,
        purchases = excluded.purchases, purchase_value_cents = excluded.purchase_value_cents,
        updated_at = now();
  get diagnostics v_insights = row_count;

  -- Fonte Meta do "Retorno por campanha" (#809): mesma chave da Edge eva-ads-spend-import.
  if to_regclass('public.eva_ads_spend_daily') is not null then
    execute $sql$
      insert into public.eva_ads_spend_daily(empresa_id, spend_date, channel, campaign_key,
                                             campaign_name, cost_center, amount_cents, source)
      select $1, (r->>'date')::date, private.eva_meta_ads_spend_channel(), r->>'objectId',
             left(nullif(r->>'name', ''), 200), '', greatest(coalesce((r->>'spendCents')::bigint, 0), 0),
             'meta_api'
        from jsonb_array_elements($2) r
       where r->>'level' = 'campaign'
      on conflict (empresa_id, spend_date, channel, campaign_key, cost_center, source)
      do update set amount_cents = excluded.amount_cents, campaign_name = excluded.campaign_name,
                    updated_at = now()
    $sql$ using p_empresa_id, v_insight_rows;
    get diagnostics v_spend = row_count;
  end if;

  insert into public.eva_meta_ads_settings(empresa_id, last_sync_at)
  values (p_empresa_id, now())
  on conflict (empresa_id) do update set last_sync_at = now();

  return jsonb_build_object('assets', v_assets, 'objects', v_objects, 'insights', v_insights,
                            'roiSpendRows', v_spend);
end $$;
revoke all on function public.eva_meta_ads_ingest(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.eva_meta_ads_ingest(uuid, jsonb) to service_role;

-- Passo 2: a Edge confirma em nome do usuário que ela autenticou. Revalida Diretoria, flag,
-- validade do pedido (30 min) e o limite de orçamento vigente; marca 'executing'.
create function public.eva_meta_ads_action_claim(p_action_id uuid, p_user_id uuid)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_action public.eva_meta_ads_actions;
  v_object public.eva_meta_ads_objects;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_action from public.eva_meta_ads_actions where id = p_action_id for update;
  if not found or not private.eva_meta_ads_is_diretoria(v_action.empresa_id, p_user_id) then
    raise exception 'meta_ads_diretoria_required' using errcode = '42501';
  end if;
  if v_action.status <> 'requested' then
    raise exception 'meta_ads_action_not_pending' using errcode = '55000';
  end if;
  if v_action.requested_at < now() - interval '30 minutes' then
    update public.eva_meta_ads_actions set status = 'expired', finished_at = now()
     where id = p_action_id returning * into v_action;
    perform private.eva_meta_ads_event(v_action, 'ads.meta.action.expired', p_user_id);
    return jsonb_build_object('claimed', false, 'code', 'meta_ads_action_expired');
  end if;
  if not private.eva_meta_ads_enabled(v_action.empresa_id) then
    raise exception 'meta_ads_disabled' using errcode = '55000';
  end if;
  select * into v_object from public.eva_meta_ads_objects
   where empresa_id = v_action.empresa_id and object_id = v_action.object_id;
  if v_action.action = 'set_daily_budget' then
    perform private.eva_meta_ads_budget_check(v_action.empresa_id, v_object.daily_budget_cents,
                                              v_action.to_budget_cents);
  end if;
  update public.eva_meta_ads_actions
     set status = 'executing', confirmed_by = p_user_id, confirmed_at = now()
   where id = p_action_id returning * into v_action;
  perform private.eva_meta_ads_event(v_action, 'ads.meta.action.confirmed', p_user_id);
  return jsonb_build_object('claimed', true, 'id', v_action.id, 'empresa_id', v_action.empresa_id,
                            'object_id', v_action.object_id, 'level', v_action.level,
                            'action', v_action.action, 'to_budget_cents', v_action.to_budget_cents,
                            'account_id', v_object.account_id);
end $$;
revoke all on function public.eva_meta_ads_action_claim(uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_meta_ads_action_claim(uuid, uuid) to service_role;

-- Passo 3: retorno da Meta (lido de volta pela Edge depois da mudança).
create function public.eva_meta_ads_action_finish(
  p_action_id uuid,
  p_ok boolean,
  p_error_code text default null,
  p_status text default null,
  p_daily_budget_cents bigint default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_action public.eva_meta_ads_actions;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  update public.eva_meta_ads_actions
     set status = case when p_ok then 'done' else 'failed' end,
         error_code = case when p_ok then null
                           else coalesce(substring(lower(p_error_code) from '^[a-z0-9_]{1,80}'), 'meta_error') end,
         finished_at = now()
   where id = p_action_id and status = 'executing'
  returning * into v_action;
  if not found then
    raise exception 'meta_ads_action_not_executing' using errcode = '55000';
  end if;
  if p_ok then
    update public.eva_meta_ads_objects
       set status = coalesce(left(p_status, 40), status),
           effective_status = coalesce(left(p_status, 40), effective_status),
           daily_budget_cents = coalesce(p_daily_budget_cents, daily_budget_cents),
           updated_at = now()
     where empresa_id = v_action.empresa_id and object_id = v_action.object_id;
  end if;
  perform private.eva_meta_ads_event(v_action, 'ads.meta.action.' || v_action.status, v_action.confirmed_by);
  return to_jsonb(v_action) - 'empresa_id';
end $$;
revoke all on function public.eva_meta_ads_action_finish(uuid, boolean, text, text, bigint)
  from public, anon, authenticated;
grant execute on function public.eva_meta_ads_action_finish(uuid, boolean, text, text, bigint) to service_role;

commit;
