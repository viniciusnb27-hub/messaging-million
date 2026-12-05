-- G4 / GES-04 e GES-11: a Central de supervisão mostrava "Atingimento 0,0% de
-- R$ 0,00" porque eva_supervisor_commercial_summary (20260901220000) devolvia
-- targetCents e attainmentPercent fixos em 0, e "Oportunidades abertas"
-- deixava de fora os leads qualificados.
--
-- Recria a função com a mesma assinatura, owner, ACL, SECURITY DEFINER,
-- search_path e trava (supervision.results.read + equipes supervisionadas):
--   * meta de cada vendedora da equipe no mês = soma das metas reais em
--     private.eva_revenda_seller_goals (a meta mensal que o gestor grava pela
--     tela da equipe, eva_revenda_seller_goal_set); sem meta gravada, a
--     vendedora fica sem meta (null). A função continua sem ler cota ou
--     comissão (eva_sales_quotas, eva_sales_commission_entitlements);
--   * meta da equipe = soma das metas das vendedoras; atingimento = produção
--     convertida no mês / meta, 0 quando não há meta;
--   * openLeads conta 'active' e 'qualified'.
-- Só leitura: nenhuma tabela, policy, GRANT, flag ou efeito externo muda.
begin;

create or replace function public.eva_supervisor_commercial_summary(
  p_empresa_id uuid,
  p_period_month date default date_trunc('month', current_date)::date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_user uuid := auth.uid();
  v_team_ids uuid[];
  v_teams jsonb;
  v_sellers jsonb;
  v_actual bigint;
  v_target bigint;
  v_month date := date_trunc('month', coalesce(p_period_month, current_date))::date;
begin
  if v_user is null
     or not private.eva_has_capability(p_empresa_id, 'supervision.results.read', v_user) then
    raise exception 'Sem acesso supervisor' using errcode = '42501';
  end if;

  v_team_ids := private.eva_supervised_team_ids(p_empresa_id, v_user);
  if cardinality(v_team_ids) = 0 then
    raise exception 'Supervisor sem equipe ativa' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', team.id, 'name', team.name) order by team.name, team.id), '[]'::jsonb)
    into v_teams
  from public.commercial_teams team
  where team.id = any(v_team_ids);

  with scoped_sellers as (
    select distinct member.seller_user_id
    from public.commercial_team_members member
    where member.team_id = any(v_team_ids)
      and member.active
  ), seller_rows as (
    select seller.seller_user_id,
      coalesce(profile.name, 'Vendedora da equipe') as name,
      (
        select count(*)
        from public.crm_leads lead
        where lead.empresa_id = p_empresa_id
          and lead.assigned_seller_id = seller.seller_user_id
          and lead.lifecycle_status in ('active', 'qualified')
      ) as open_leads,
      (
        select coalesce(sum(round(coalesce(lead.value, 0) * 100))::bigint, 0)
        from public.crm_leads lead
        where lead.empresa_id = p_empresa_id
          and lead.assigned_seller_id = seller.seller_user_id
          and lead.lifecycle_status = 'converted'
          and lead.updated_at >= v_month
          and lead.updated_at < (v_month + interval '1 month')
      ) as production_cents,
      (
        select sum(goal.target_cents)::bigint
        from private.eva_revenda_seller_goals goal
        where goal.empresa_id = p_empresa_id
          and goal.seller_user_id = seller.seller_user_id
          and goal.period_month = v_month
      ) as target_cents
    from scoped_sellers seller
    left join public.profiles profile on profile.id = seller.seller_user_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'userId', sr.seller_user_id,
      'name', sr.name,
      'openLeads', sr.open_leads,
      'productionCents', sr.production_cents,
      'targetCents', sr.target_cents,
      'attainmentPercent', case when sr.target_cents > 0
        then round(sr.production_cents * 100.0 / sr.target_cents, 2) end
    ) order by sr.name, sr.seller_user_id), '[]'::jsonb),
    coalesce(sum(sr.target_cents), 0)::bigint
    into v_sellers, v_target
  from seller_rows sr;

  with scoped_sellers as (
    select distinct member.seller_user_id
    from public.commercial_team_members member
    where member.team_id = any(v_team_ids)
      and member.active
  )
  select coalesce(sum(round(coalesce(lead.value, 0) * 100))::bigint, 0)
    into v_actual
  from public.crm_leads lead
  join scoped_sellers seller on seller.seller_user_id = lead.assigned_seller_id
  where lead.empresa_id = p_empresa_id
    and lead.lifecycle_status = 'converted'
    and lead.updated_at >= v_month
    and lead.updated_at < (v_month + interval '1 month');

  return jsonb_build_object(
    'teams', v_teams,
    'teamCount', cardinality(v_team_ids),
    'periodMonth', v_month,
    'targetCents', v_target,
    'actualCents', v_actual,
    'attainmentPercent', case when v_target > 0 then round(v_actual * 100.0 / v_target, 2) else 0 end,
    'sellers', v_sellers,
    'externalEffects', false
  );
end;
$$;

commit;
