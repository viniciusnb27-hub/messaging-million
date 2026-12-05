-- Noite N8 (item 32): custo por venda (chip + tokens de IA + taxa de pagamento) por campanha
-- e por agente, para o BI consumir. Só leitura; nenhuma tela é alterada aqui.
--
-- * public.eva_cost_settings: premissas de custo por empresa (centavos): mensalidade do chip,
--   taxa do meio de pagamento (pontos-base + fixo por venda), câmbio e teto diário de IA.
--   O dono edita pela RPC eva_cost_settings_set (capacidade de gestão da empresa).
-- * eva_sale_cost_report(empresa, início, fim, agrupar_por): SECURITY INVOKER (RLS de quem chama).
--   Venda = evento sale_won de public.ai_sales_events. Para cada campanha ou agente:
--     tokens = custo estimado de ai_llm_usage das conversas do grupo (USD x câmbio);
--     chip   = dias-chip usados (chip distinto por dia nas conversas do grupo) x mensalidade/30;
--     taxa   = vendas x fixo + valor vendido x pontos-base/10000.
--   Estimativa: o chip é rateado por uso, não por contrato.
-- Aditiva. Nenhum efeito externo.
begin;

create table public.eva_cost_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  chip_monthly_cost_cents integer not null default 0 check (chip_monthly_cost_cents >= 0),
  payment_fee_bps integer not null default 0 check (payment_fee_bps between 0 and 10000),
  payment_fee_fixed_cents integer not null default 0 check (payment_fee_fixed_cents >= 0),
  usd_brl numeric(8,4) not null default 5.50 check (usd_brl > 0),
  ai_daily_cap_cents bigint check (ai_daily_cap_cents is null or ai_daily_cap_cents > 0),
  ai_alert_pct integer not null default 80 check (ai_alert_pct between 1 and 100),
  updated_at timestamptz not null default now(),
  updated_by uuid
);
alter table public.eva_cost_settings enable row level security;
revoke all on public.eva_cost_settings from anon, authenticated;
grant select on public.eva_cost_settings to authenticated;
grant all on public.eva_cost_settings to service_role;
create policy eva_patient_auth_lock on public.eva_cost_settings
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy "CRM members read cost settings"
  on public.eva_cost_settings for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));

-- SECURITY DEFINER (justificativa): grava a tabela de premissas, que o chamador só lê.
-- Exige capacidade de gestão financeira na empresa; sem EXECUTE para anon.
create or replace function public.eva_cost_settings_set(
  p_empresa_id uuid,
  p_chip_monthly_cost_cents integer default null,
  p_payment_fee_bps integer default null,
  p_payment_fee_fixed_cents integer default null,
  p_usd_brl numeric default null,
  p_ai_daily_cap_cents bigint default null,
  p_ai_alert_pct integer default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.role() is distinct from 'service_role'
     and not private.eva_has_capability(p_empresa_id, 'finance.management.manage', auth.uid()) then
    raise exception 'Cost settings access denied' using errcode = '42501';
  end if;
  insert into public.eva_cost_settings as s (empresa_id, chip_monthly_cost_cents, payment_fee_bps,
    payment_fee_fixed_cents, usd_brl, ai_daily_cap_cents, ai_alert_pct, updated_by)
  values (p_empresa_id, coalesce(p_chip_monthly_cost_cents, 0), coalesce(p_payment_fee_bps, 0),
    coalesce(p_payment_fee_fixed_cents, 0), coalesce(p_usd_brl, 5.50), p_ai_daily_cap_cents,
    coalesce(p_ai_alert_pct, 80), auth.uid())
  on conflict (empresa_id) do update set
    chip_monthly_cost_cents = coalesce(p_chip_monthly_cost_cents, s.chip_monthly_cost_cents),
    payment_fee_bps = coalesce(p_payment_fee_bps, s.payment_fee_bps),
    payment_fee_fixed_cents = coalesce(p_payment_fee_fixed_cents, s.payment_fee_fixed_cents),
    usd_brl = coalesce(p_usd_brl, s.usd_brl),
    ai_daily_cap_cents = coalesce(p_ai_daily_cap_cents, s.ai_daily_cap_cents),
    ai_alert_pct = coalesce(p_ai_alert_pct, s.ai_alert_pct),
    updated_at = now(), updated_by = auth.uid();
  return jsonb_build_object('saved', true);
end;
$$;

create or replace function public.eva_sale_cost_report(
  p_empresa_id uuid,
  p_start date,
  p_end date,
  p_group_by text default 'campaign'
) returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_from timestamptz;
  v_to timestamptz;
  v_set public.eva_cost_settings;
  v_rows jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start
     or p_end - p_start > 400 or p_group_by not in ('campaign', 'agent') then
    raise exception 'eva_sale_cost_invalid_input' using errcode = '22023';
  end if;
  v_from := p_start::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_end + 1)::timestamp at time zone 'America/Sao_Paulo';
  select * into v_set from public.eva_cost_settings where empresa_id = p_empresa_id;
  if not found then
    v_set.usd_brl := 5.50;
  end if;

  with ev as (
    select e.*, case when p_group_by = 'campaign' then e.campaign_id else e.agent_id end as gid
      from public.ai_sales_events e
     where e.empresa_id = p_empresa_id and e.occurred_at >= v_from and e.occurred_at < v_to
  ), sales as (
    select gid, count(*) as sales, round(coalesce(sum(amount), 0) * 100)::bigint as revenue_cents
      from ev where event_type = 'sale_won' and gid is not null group by gid
  ), convs as (
    select distinct gid, conversation_id from ev where gid is not null and conversation_id is not null
  ), usage_rows as (
    select c.gid, u.estimated_cost_usd, u.device_id,
           (u.occurred_at at time zone 'America/Sao_Paulo')::date as day
      from convs c
      join public.ai_llm_usage u on u.conversation_id = c.conversation_id and u.empresa_id = p_empresa_id
     where u.occurred_at >= v_from and u.occurred_at < v_to
  ), cost as (
    select gid,
           coalesce(sum(estimated_cost_usd), 0) as usd,
           count(distinct (device_id, day)) filter (where device_id is not null) as chip_days
      from usage_rows group by gid
  ), merged as (
    select g.gid,
           coalesce(s.sales, 0) as sales,
           coalesce(s.revenue_cents, 0) as revenue_cents,
           round(coalesce(c.usd, 0) * v_set.usd_brl * 100)::bigint as tokens_cents,
           round(coalesce(c.chip_days, 0) * coalesce(v_set.chip_monthly_cost_cents, 0) / 30.0)::bigint as chip_cents,
           round(coalesce(s.sales, 0) * coalesce(v_set.payment_fee_fixed_cents, 0)
                 + coalesce(s.revenue_cents, 0) * coalesce(v_set.payment_fee_bps, 0) / 10000.0)::bigint as fee_cents
      from (select gid from sales union select gid from cost) g
      left join sales s on s.gid = g.gid
      left join cost c on c.gid = g.gid
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'group_id', m.gid,
      'group_name', case when p_group_by = 'campaign'
                         then (select b.name from public.blast_campaigns b where b.id = m.gid)
                         else (select a.name from public.agents a where a.id = m.gid) end,
      'sales', m.sales,
      'revenue_cents', m.revenue_cents,
      'tokens_cost_cents', m.tokens_cents,
      'chip_cost_cents', m.chip_cents,
      'fee_cost_cents', m.fee_cents,
      'total_cost_cents', m.tokens_cents + m.chip_cents + m.fee_cents,
      'cost_per_sale_cents', case when m.sales > 0
                                  then round((m.tokens_cents + m.chip_cents + m.fee_cents)::numeric / m.sales) end
    ) order by (m.tokens_cents + m.chip_cents + m.fee_cents) desc, m.sales desc), '[]'::jsonb)
    into v_rows
    from merged m;

  return jsonb_build_object(
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'group_by', p_group_by,
    'rows', v_rows
  );
end;
$$;

revoke all on function public.eva_cost_settings_set(uuid, integer, integer, integer, numeric, bigint, integer) from public, anon;
revoke all on function public.eva_sale_cost_report(uuid, date, date, text) from public, anon;
grant execute on function public.eva_cost_settings_set(uuid, integer, integer, integer, numeric, bigint, integer) to authenticated, service_role;
grant execute on function public.eva_sale_cost_report(uuid, date, date, text) to authenticated, service_role;

commit;
