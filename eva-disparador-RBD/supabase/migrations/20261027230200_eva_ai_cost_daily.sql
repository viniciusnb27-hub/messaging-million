-- Noite N8 (item 33): painel de custo de IA por dia, com teto e alerta.
--
-- * eva_ai_cost_daily(empresa, início, fim): SECURITY INVOKER (RLS de ai_llm_usage). Por dia
--   (America/Sao_Paulo): chamadas, tokens, custo em centavos, teto diário e situação
--   ('ok', 'atencao' ao passar de ai_alert_pct do teto, 'estourado' ao passar do teto).
--   O teto e o limite de alerta vêm de public.eva_cost_settings (20261027230100).
-- * eva_ai_cost_cap_check(empresa): só service_role (agendador). Calcula o dia de hoje e,
--   se passou do alerta, abre um item em eva_data_quality_issues (mesmo padrão do teto de
--   tokens por conversa). Só grava alerta interno; não corta nem desliga a IA e não envia nada.
--   Atrás da flag eva.llm_teto_custo (nasce DESLIGADA).
-- Aditiva. Nenhum efeito externo.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled,config) values
  -- dono: Ederson (liga e desliga o alerta de teto diário de custo da IA)
  ('eva.llm_teto_custo',false,'{}'::jsonb)
on conflict (flag_key) do nothing;

create or replace function public.eva_ai_cost_daily(
  p_empresa_id uuid,
  p_start date,
  p_end date
) returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_set public.eva_cost_settings;
  v_from timestamptz;
  v_to timestamptz;
  v_rows jsonb;
begin
  if p_empresa_id is null or p_start is null or p_end is null or p_end < p_start
     or p_end - p_start > 400 then
    raise exception 'eva_ai_cost_invalid_input' using errcode = '22023';
  end if;
  v_from := p_start::timestamp at time zone 'America/Sao_Paulo';
  v_to := (p_end + 1)::timestamp at time zone 'America/Sao_Paulo';
  select * into v_set from public.eva_cost_settings where empresa_id = p_empresa_id;
  if not found then
    v_set.usd_brl := 5.50;
    v_set.ai_alert_pct := 80;
  end if;

  with days as (
    select d::date as day from generate_series(p_start, p_end, interval '1 day') d
  ), agg as (
    select (u.occurred_at at time zone 'America/Sao_Paulo')::date as day,
           count(*) filter (where u.outcome in ('ok', 'empty', 'error')) as calls,
           sum(u.prompt_tokens + u.completion_tokens)::bigint as tokens,
           round(coalesce(sum(u.estimated_cost_usd), 0) * v_set.usd_brl * 100)::bigint as cost_cents
      from public.ai_llm_usage u
     where u.empresa_id = p_empresa_id and u.occurred_at >= v_from and u.occurred_at < v_to
     group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'day', d.day,
      'calls', coalesce(a.calls, 0),
      'tokens', coalesce(a.tokens, 0),
      'cost_cents', coalesce(a.cost_cents, 0),
      'cap_cents', v_set.ai_daily_cap_cents,
      'status', case
        when v_set.ai_daily_cap_cents is null then 'ok'
        when coalesce(a.cost_cents, 0) >= v_set.ai_daily_cap_cents then 'estourado'
        when coalesce(a.cost_cents, 0) * 100 >= v_set.ai_daily_cap_cents * v_set.ai_alert_pct then 'atencao'
        else 'ok' end
    ) order by d.day desc), '[]'::jsonb)
    into v_rows
    from days d left join agg a on a.day = d.day;

  return jsonb_build_object(
    'period', jsonb_build_object('start', p_start, 'end', p_end),
    'cap_cents', v_set.ai_daily_cap_cents,
    'alert_pct', v_set.ai_alert_pct,
    'rows', v_rows
  );
end;
$$;

-- SECURITY DEFINER (justificativa): grava o alerta em eva_data_quality_issues, que o
-- agendador (service_role) não grava direto por papel de API. Exige service_role por dentro.
create or replace function public.eva_ai_cost_cap_check(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_report jsonb;
  v_row jsonb;
  v_status text;
  v_opened integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id, 'eva.llm_teto_custo') then
    return jsonb_build_object('checked', false, 'reason', 'cost_cap_disabled');
  end if;
  v_report := public.eva_ai_cost_daily(p_empresa_id, v_today, v_today);
  v_row := v_report -> 'rows' -> 0;
  v_status := v_row ->> 'status';
  if v_status in ('atencao', 'estourado') then
    insert into public.eva_data_quality_issues(empresa_id, entity_type, entity_id, issue_code, severity, evidence)
    values (p_empresa_id, 'ai.company', p_empresa_id, 'llm_daily_cost_cap', 'WARNING',
      jsonb_build_object('day', v_today, 'status', v_status, 'costCents', v_row -> 'cost_cents',
        'capCents', v_row -> 'cap_cents', 'externalEffects', false))
    on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing;
    get diagnostics v_opened = row_count;
  end if;
  return jsonb_build_object('checked', true, 'status', coalesce(v_status, 'ok'), 'alertOpened', v_opened > 0);
end;
$$;

revoke all on function public.eva_ai_cost_daily(uuid, date, date) from public, anon;
revoke all on function public.eva_ai_cost_cap_check(uuid) from public, anon, authenticated;
grant execute on function public.eva_ai_cost_daily(uuid, date, date) to authenticated, service_role;
grant execute on function public.eva_ai_cost_cap_check(uuid) to service_role;

commit;
