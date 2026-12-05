-- Google Ads conectado à Eva (frente google-ads, 26/10/2026). Tudo atrás de flag OFF.
--
-- 1. Leitura diária de campanhas (gasto, cliques, conversões) em public.eva_google_ads_campaign_daily
--    e do gclid de cada clique em public.eva_google_ads_clicks (relatório click_view do Google).
-- 2. public.eva_google_ads_campaigns: métricas por campanha lidas do Google (sem ROI).
--    O gasto vai para o ROI (#809) pela Edge, via eva_ads_spend_ingest, que calcula CPL, CAC e ROAS.
-- 3. Controles (pausar, ativar, mudar orçamento): pedido -> confirmação da Diretoria -> aplicação
--    pela Edge Function eva-google-ads-sync. Tudo fica em public.eva_google_ads_change_requests e
--    respeita limites (variação %, teto diário e quantidade por dia) lidos da flag.
--
-- O Google Ads é fonte de dados: não calcula ROI, CPL, CAC nem ROAS (do #809) e não devolve
-- conversão ao Google (frente Conversões).
--
-- Flags (nascem OFF): eva.google_ads_sync (leitura), eva.google_ads_controls (controles).
-- Nenhum segredo no banco: o OAuth (client id/secret, refresh token) e o developer token são
-- Function secrets, só por nome. Não liga provedor nem agendador.
--
-- RPCs DEFINER (justificadas): leem a flag no schema private e conferem a permissão por dentro
-- (gestor da empresa para pedir, C-Level para confirmar); GRANT só authenticated. As do worker são
-- só service_role. As métricas são SECURITY INVOKER (RLS das tabelas).

begin;

-- ── 1. Flags ─────────────────────────────────────────────────────────────────────────────
-- dono: Diretoria (o dono liga por empresa a leitura e, depois, os controles; tokens no Cofre).
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values
  ('eva.google_ads_sync', false, jsonb_build_object(
    'description', 'Lê campanhas do Google Ads por dia (gasto, cliques, conversões) e o gclid dos cliques.',
    'release', 'eva_trem_17_20261026',
    'customer_id', null,
    'login_customer_id', null,
    'days_back', 3)),
  ('eva.google_ads_controls', false, jsonb_build_object(
    'description', 'Permite pausar, ativar e mudar o orçamento de campanhas, com confirmação da Diretoria.',
    'release', 'eva_trem_17_20261026',
    'max_budget_change_pct', 30,
    'max_daily_budget_cents', 50000,
    'max_changes_per_day', 10))
on conflict (flag_key) do nothing;

create or replace function private.eva_google_ads_flag(p_empresa_id uuid, p_flag_key text)
returns table (enabled boolean, config jsonb)
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(o.enabled, d.enabled, false),
         coalesce(d.config, '{}'::jsonb) || coalesce(o.config, '{}'::jsonb)
    from private.eva_feature_flag_defaults d
    left join private.eva_feature_flag_overrides o
      on o.flag_key = d.flag_key and o.empresa_id = p_empresa_id
   where d.flag_key = p_flag_key and p_empresa_id is not null;
$$;
revoke all on function private.eva_google_ads_flag(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_google_ads_flag(uuid, text) to service_role;

-- ── 2. Tabelas ───────────────────────────────────────────────────────────────────────────
create table if not exists public.eva_google_ads_campaign_daily (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  customer_id text not null check (customer_id ~ '^[0-9]{10}$'),
  campaign_id text not null check (campaign_id ~ '^[0-9]{1,20}$'),
  spend_date date not null,
  campaign_name text not null,
  campaign_status text,
  budget_micros bigint check (budget_micros is null or budget_micros >= 0),
  currency text not null default 'BRL',
  cost_micros bigint not null default 0 check (cost_micros >= 0),
  impressions bigint not null default 0 check (impressions >= 0),
  clicks bigint not null default 0 check (clicks >= 0),
  conversions numeric(18, 4) not null default 0 check (conversions >= 0),
  conversions_value numeric(18, 4) not null default 0 check (conversions_value >= 0),
  synced_at timestamptz not null default now(),
  primary key (empresa_id, customer_id, campaign_id, spend_date)
);
create index if not exists eva_google_ads_campaign_daily_date_idx
  on public.eva_google_ads_campaign_daily (empresa_id, spend_date desc);

create table if not exists public.eva_google_ads_clicks (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  gclid text not null check (char_length(gclid) between 10 and 200),
  campaign_id text not null check (campaign_id ~ '^[0-9]{1,20}$'),
  click_date date not null,
  created_at timestamptz not null default now(),
  primary key (empresa_id, gclid)
);

create table if not exists public.eva_google_ads_change_requests (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_id text not null check (campaign_id ~ '^[0-9]{1,20}$'),
  campaign_name text not null,
  action text not null check (action in ('pause', 'enable', 'set_budget')),
  from_budget_micros bigint,
  to_budget_micros bigint,
  reason text not null check (char_length(btrim(reason)) >= 5),
  status text not null default 'pending'
    check (status in ('pending', 'confirmed', 'rejected', 'applying', 'applied', 'failed', 'expired')),
  requested_by uuid not null,
  requested_at timestamptz not null default now(),
  decided_by uuid,
  decided_at timestamptz,
  decision_note text,
  applied_at timestamptz,
  error_code text,
  constraint eva_google_ads_change_budget_check check (
    (action = 'set_budget' and to_budget_micros is not null and to_budget_micros > 0)
    or (action <> 'set_budget' and to_budget_micros is null))
);
create index if not exists eva_google_ads_change_requests_empresa_idx
  on public.eva_google_ads_change_requests (empresa_id, requested_at desc);
create index if not exists eva_google_ads_change_requests_open_idx
  on public.eva_google_ads_change_requests (empresa_id, status) where status in ('pending', 'confirmed', 'applying');

alter table public.eva_google_ads_campaign_daily enable row level security;
alter table public.eva_google_ads_clicks enable row level security;
alter table public.eva_google_ads_change_requests enable row level security;

drop policy if exists eva_google_ads_campaign_daily_manager_read on public.eva_google_ads_campaign_daily;
create policy eva_google_ads_campaign_daily_manager_read on public.eva_google_ads_campaign_daily
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
drop policy if exists eva_google_ads_clicks_manager_read on public.eva_google_ads_clicks;
create policy eva_google_ads_clicks_manager_read on public.eva_google_ads_clicks
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));
drop policy if exists eva_google_ads_change_requests_manager_read on public.eva_google_ads_change_requests;
create policy eva_google_ads_change_requests_manager_read on public.eva_google_ads_change_requests
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));

-- Trava de sessão do paciente (como toda tabela pública com RLS).
drop policy if exists eva_patient_auth_lock on public.eva_google_ads_campaign_daily;
create policy eva_patient_auth_lock on public.eva_google_ads_campaign_daily
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
drop policy if exists eva_patient_auth_lock on public.eva_google_ads_clicks;
create policy eva_patient_auth_lock on public.eva_google_ads_clicks
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
drop policy if exists eva_patient_auth_lock on public.eva_google_ads_change_requests;
create policy eva_patient_auth_lock on public.eva_google_ads_change_requests
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

revoke all on table public.eva_google_ads_campaign_daily, public.eva_google_ads_clicks,
  public.eva_google_ads_change_requests from public, anon, authenticated;
grant select on table public.eva_google_ads_campaign_daily, public.eva_google_ads_clicks,
  public.eva_google_ads_change_requests to authenticated;
grant select, insert, update, delete on table public.eva_google_ads_campaign_daily,
  public.eva_google_ads_clicks to service_role;
grant select, insert, update on table public.eva_google_ads_change_requests to service_role;

-- ── 3. Métricas por campanha (SECURITY INVOKER) ──────────────────────────────────────────
-- O Google Ads é só fonte de dados: gasto, cliques, impressões e conversões do próprio Google,
-- mais custo por clique e por conversão do Google. ROI, CPL, CAC e ROAS são do #809
-- (eva_roas_report), que recebe o gasto por eva_ads_spend_ingest. Gasto em centavos =
-- cost_micros / 10000.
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
           sum(d.cost_micros) as cost_micros,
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
      'spend_cents', (cost_micros / 10000)::bigint,
      'impressions', impressions,
      'clicks', clicks,
      'conversions', conversions,
      'conversions_value', conversions_value,
      'cpc_cents', case when clicks > 0 then round(cost_micros::numeric / 10000 / clicks) end,
      'cost_per_conversion_cents', case when conversions > 0 then round(cost_micros::numeric / 10000 / conversions) end
    ) order by cost_micros desc), '[]'::jsonb),
    'totals', jsonb_build_object(
      'spend_cents', coalesce(sum(cost_micros) / 10000, 0)::bigint,
      'clicks', coalesce(sum(clicks), 0),
      'conversions', coalesce(sum(conversions), 0))
  )
  from spend;
$$;
revoke all on function public.eva_google_ads_campaigns(uuid, date, date) from public, anon;
grant execute on function public.eva_google_ads_campaigns(uuid, date, date) to authenticated;

-- ── 4. Visão geral e controles (DEFINER; conferem a permissão por dentro) ─────────────────
create or replace function public.eva_google_ads_overview(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_sync record;
  v_ctl record;
begin
  if not private.crm_can_manage_empresa(p_empresa_id) then
    raise exception 'google_ads_forbidden' using errcode = '42501';
  end if;
  select * into v_sync from private.eva_google_ads_flag(p_empresa_id, 'eva.google_ads_sync');
  select * into v_ctl from private.eva_google_ads_flag(p_empresa_id, 'eva.google_ads_controls');
  return jsonb_build_object(
    'sync_enabled', coalesce(v_sync.enabled, false),
    'controls_enabled', coalesce(v_ctl.enabled, false),
    'customer_configured', coalesce(v_sync.config ->> 'customer_id', '') <> '',
    'last_sync_at', (select max(synced_at) from public.eva_google_ads_campaign_daily where empresa_id = p_empresa_id),
    'limits', jsonb_build_object(
      'max_budget_change_pct', coalesce((v_ctl.config ->> 'max_budget_change_pct')::numeric, 30),
      'max_daily_budget_cents', coalesce((v_ctl.config ->> 'max_daily_budget_cents')::bigint, 50000),
      'max_changes_per_day', coalesce((v_ctl.config ->> 'max_changes_per_day')::int, 10)),
    'is_c_level', private.crm_is_c_level_for_empresa(p_empresa_id),
    'open_requests', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.id, 'campaign_id', r.campaign_id, 'campaign_name', r.campaign_name, 'action', r.action,
        'from_budget_cents', r.from_budget_micros / 10000, 'to_budget_cents', r.to_budget_micros / 10000,
        'reason', r.reason, 'status', r.status, 'requested_at', r.requested_at) order by r.requested_at desc)
      from public.eva_google_ads_change_requests r
      where r.empresa_id = p_empresa_id and r.status in ('pending', 'confirmed', 'applying')), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.eva_google_ads_overview(uuid) from public, anon;
grant execute on function public.eva_google_ads_overview(uuid) to authenticated;

-- Limites: pausar/ativar não têm valor; orçamento respeita variação %, teto diário e quantidade
-- de mudanças por dia. Usada no pedido e de novo na aplicação (o orçamento pode ter mudado).
create or replace function private.eva_google_ads_check_limits(
  p_empresa_id uuid, p_action text, p_from_micros bigint, p_to_micros bigint, p_exclude uuid default null)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ctl record;
  v_pct numeric;
  v_max_cents bigint;
  v_max_changes int;
begin
  select * into v_ctl from private.eva_google_ads_flag(p_empresa_id, 'eva.google_ads_controls');
  if not coalesce(v_ctl.enabled, false) then return 'google_ads_controls_disabled'; end if;
  v_pct := coalesce((v_ctl.config ->> 'max_budget_change_pct')::numeric, 30);
  v_max_cents := coalesce((v_ctl.config ->> 'max_daily_budget_cents')::bigint, 50000);
  v_max_changes := coalesce((v_ctl.config ->> 'max_changes_per_day')::int, 10);
  if (select count(*) from public.eva_google_ads_change_requests r
       where r.empresa_id = p_empresa_id and r.status in ('applying', 'applied')
         and r.applied_at >= now() - interval '1 day' and r.id is distinct from p_exclude) >= v_max_changes then
    return 'google_ads_daily_change_limit';
  end if;
  if p_action = 'set_budget' then
    if p_to_micros is null or p_to_micros <= 0 then return 'google_ads_budget_invalid'; end if;
    if p_to_micros / 10000 > v_max_cents then return 'google_ads_budget_above_cap'; end if;
    if p_from_micros is null or p_from_micros <= 0 then return 'google_ads_budget_unknown'; end if;
    if abs(p_to_micros - p_from_micros)::numeric * 100 / p_from_micros > v_pct then
      return 'google_ads_budget_change_too_large';
    end if;
  end if;
  return null;
end;
$$;
revoke all on function private.eva_google_ads_check_limits(uuid, text, bigint, bigint, uuid) from public, anon, authenticated;
grant execute on function private.eva_google_ads_check_limits(uuid, text, bigint, bigint, uuid) to service_role;

create or replace function public.eva_google_ads_request_change(
  p_empresa_id uuid, p_campaign_id text, p_action text,
  p_new_daily_budget_cents bigint default null, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_last record;
  v_to bigint := case when p_new_daily_budget_cents is null then null else p_new_daily_budget_cents * 10000 end;
  v_code text;
  v_id uuid;
begin
  if auth.uid() is null or not private.crm_can_manage_empresa(p_empresa_id) then
    raise exception 'google_ads_forbidden' using errcode = '42501';
  end if;
  if p_action not in ('pause', 'enable', 'set_budget') then
    raise exception 'google_ads_action_invalid' using errcode = '22023';
  end if;
  select d.campaign_name, d.campaign_status, d.budget_micros into v_last
    from public.eva_google_ads_campaign_daily d
   where d.empresa_id = p_empresa_id and d.campaign_id = p_campaign_id
   order by d.spend_date desc limit 1;
  if not found then raise exception 'google_ads_campaign_unknown' using errcode = 'P0002'; end if;
  if p_action = 'pause' and v_last.campaign_status = 'PAUSED' then
    raise exception 'google_ads_already_paused' using errcode = '22023';
  end if;
  if p_action = 'enable' and v_last.campaign_status = 'ENABLED' then
    raise exception 'google_ads_already_enabled' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 5 then
    raise exception 'google_ads_reason_required' using errcode = '22023';
  end if;
  v_code := private.eva_google_ads_check_limits(p_empresa_id, p_action, v_last.budget_micros, v_to);
  if v_code is not null then raise exception '%', v_code using errcode = '22023'; end if;
  insert into public.eva_google_ads_change_requests
    (empresa_id, campaign_id, campaign_name, action, from_budget_micros, to_budget_micros, reason, requested_by)
  values (p_empresa_id, p_campaign_id, v_last.campaign_name, p_action,
          case when p_action = 'set_budget' then v_last.budget_micros end, v_to, btrim(p_reason), auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'status', 'pending');
end;
$$;
revoke all on function public.eva_google_ads_request_change(uuid, text, text, bigint, text) from public, anon;
grant execute on function public.eva_google_ads_request_change(uuid, text, text, bigint, text) to authenticated;

-- Confirmação da Diretoria (C-Level). Só confirma; quem aplica é o worker, que confere de novo.
create or replace function public.eva_google_ads_decide_change(
  p_request_id uuid, p_approve boolean, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req public.eva_google_ads_change_requests%rowtype;
  v_status text := case when p_approve then 'confirmed' else 'rejected' end;
begin
  select * into v_req from public.eva_google_ads_change_requests where id = p_request_id for update;
  if not found then raise exception 'google_ads_request_unknown' using errcode = 'P0002'; end if;
  if auth.uid() is null or not private.crm_is_c_level_for_empresa(v_req.empresa_id) then
    raise exception 'google_ads_forbidden' using errcode = '42501';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'google_ads_request_not_pending' using errcode = '22023';
  end if;
  update public.eva_google_ads_change_requests
     set status = v_status, decided_by = auth.uid(), decided_at = now(), decision_note = nullif(btrim(p_note), '')
   where id = p_request_id;
  return jsonb_build_object('id', p_request_id, 'status', v_status);
end;
$$;
revoke all on function public.eva_google_ads_decide_change(uuid, boolean, text) from public, anon;
grant execute on function public.eva_google_ads_decide_change(uuid, boolean, text) to authenticated;

-- ── 5. RPCs do worker (service_role) ─────────────────────────────────────────────────────
create or replace function public.eva_google_ads_sync_targets()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'empresa_id', e.id,
    'customer_id', f.config ->> 'customer_id',
    'login_customer_id', f.config ->> 'login_customer_id',
    'days_back', least(greatest(coalesce((f.config ->> 'days_back')::int, 3), 1), 30),
    'controls_enabled', coalesce((select c.enabled from private.eva_google_ads_flag(e.id, 'eva.google_ads_controls') c), false))), '[]'::jsonb)
  from public.crm_empresas e
  cross join lateral private.eva_google_ads_flag(e.id, 'eva.google_ads_sync') f
  where e.active and f.enabled and coalesce(f.config ->> 'customer_id', '') ~ '^[0-9]{10}$';
$$;
revoke all on function public.eva_google_ads_sync_targets() from public, anon, authenticated;
grant execute on function public.eva_google_ads_sync_targets() to service_role;

create or replace function public.eva_google_ads_ingest(
  p_empresa_id uuid, p_customer_id text, p_rows jsonb, p_clicks jsonb default '[]'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rows integer := 0;
  v_clicks integer := 0;
begin
  if coalesce(auth.role(), 'service_role') <> 'service_role' then
    raise exception 'google_ads_forbidden' using errcode = '42501';
  end if;
  if not coalesce((select enabled from private.eva_google_ads_flag(p_empresa_id, 'eva.google_ads_sync')), false) then
    raise exception 'google_ads_sync_disabled' using errcode = '22023';
  end if;
  insert into public.eva_google_ads_campaign_daily
    (empresa_id, customer_id, campaign_id, spend_date, campaign_name, campaign_status, budget_micros,
     currency, cost_micros, impressions, clicks, conversions, conversions_value, synced_at)
  select p_empresa_id, p_customer_id, r.campaign_id, r.spend_date, r.campaign_name, r.campaign_status,
         r.budget_micros, coalesce(r.currency, 'BRL'), coalesce(r.cost_micros, 0), coalesce(r.impressions, 0),
         coalesce(r.clicks, 0), coalesce(r.conversions, 0), coalesce(r.conversions_value, 0), now()
    from jsonb_to_recordset(coalesce(p_rows, '[]'::jsonb)) as r(
      campaign_id text, spend_date date, campaign_name text, campaign_status text, budget_micros bigint,
      currency text, cost_micros bigint, impressions bigint, clicks bigint, conversions numeric,
      conversions_value numeric)
  on conflict (empresa_id, customer_id, campaign_id, spend_date) do update set
    campaign_name = excluded.campaign_name, campaign_status = excluded.campaign_status,
    budget_micros = excluded.budget_micros, currency = excluded.currency, cost_micros = excluded.cost_micros,
    impressions = excluded.impressions, clicks = excluded.clicks, conversions = excluded.conversions,
    conversions_value = excluded.conversions_value, synced_at = now();
  get diagnostics v_rows = row_count;
  insert into public.eva_google_ads_clicks (empresa_id, gclid, campaign_id, click_date)
  select p_empresa_id, c.gclid, c.campaign_id, c.click_date
    from jsonb_to_recordset(coalesce(p_clicks, '[]'::jsonb)) as c(gclid text, campaign_id text, click_date date)
  on conflict (empresa_id, gclid) do nothing;
  get diagnostics v_clicks = row_count;
  return jsonb_build_object('rows', v_rows, 'clicks', v_clicks);
end;
$$;
revoke all on function public.eva_google_ads_ingest(uuid, text, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.eva_google_ads_ingest(uuid, text, jsonb, jsonb) to service_role;

-- Pega o pedido confirmado mais antigo (até 24 h) e o marca 'applying'. Reconfere os limites com
-- o orçamento atual; se violar, o pedido vira 'failed' com o código, sem chamar o Google.
create or replace function public.eva_google_ads_change_claim(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req public.eva_google_ads_change_requests%rowtype;
  v_current bigint;
  v_code text;
begin
  if coalesce(auth.role(), 'service_role') <> 'service_role' then
    raise exception 'google_ads_forbidden' using errcode = '42501';
  end if;
  update public.eva_google_ads_change_requests set status = 'expired'
   where empresa_id = p_empresa_id and status = 'confirmed' and decided_at < now() - interval '24 hours';
  select * into v_req from public.eva_google_ads_change_requests
   where empresa_id = p_empresa_id and status = 'confirmed'
   order by decided_at limit 1 for update skip locked;
  if not found then return null; end if;
  select d.budget_micros into v_current from public.eva_google_ads_campaign_daily d
   where d.empresa_id = p_empresa_id and d.campaign_id = v_req.campaign_id
   order by d.spend_date desc limit 1;
  v_code := private.eva_google_ads_check_limits(p_empresa_id, v_req.action, v_current, v_req.to_budget_micros, v_req.id);
  if v_code is not null then
    update public.eva_google_ads_change_requests set status = 'failed', error_code = v_code where id = v_req.id;
    return jsonb_build_object('id', v_req.id, 'skipped', true, 'code', v_code);
  end if;
  update public.eva_google_ads_change_requests set status = 'applying', applied_at = now() where id = v_req.id;
  return jsonb_build_object('id', v_req.id, 'campaign_id', v_req.campaign_id, 'action', v_req.action,
    'to_budget_micros', v_req.to_budget_micros);
end;
$$;
revoke all on function public.eva_google_ads_change_claim(uuid) from public, anon, authenticated;
grant execute on function public.eva_google_ads_change_claim(uuid) to service_role;

create or replace function public.eva_google_ads_change_finish(p_request_id uuid, p_ok boolean, p_code text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), 'service_role') <> 'service_role' then
    raise exception 'google_ads_forbidden' using errcode = '42501';
  end if;
  update public.eva_google_ads_change_requests
     set status = case when p_ok then 'applied' else 'failed' end,
         applied_at = now(), error_code = case when p_ok then null else left(coalesce(p_code, 'google_ads_error'), 80) end
   where id = p_request_id and status = 'applying';
end;
$$;
revoke all on function public.eva_google_ads_change_finish(uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.eva_google_ads_change_finish(uuid, boolean, text) to service_role;

commit;
