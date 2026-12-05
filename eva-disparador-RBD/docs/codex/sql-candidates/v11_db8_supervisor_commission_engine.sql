-- EVA V11 DB8 — SUPERVISOR COMMISSION ENGINE
-- Default: supervisor earns an override on the sellers' vested commission pool only after the team goal is met.

create table if not exists private.eva_supervisor_commission_periods (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  team_id uuid not null references public.commercial_teams(id),
  supervisor_user_id uuid not null references auth.users(id),
  period_month date not null,
  team_goal_cents bigint not null,
  team_actual_cents bigint not null,
  attainment_percent numeric not null,
  tier_rate_bps integer not null default 0,
  eligible_seller_pool_cents bigint not null default 0,
  commission_cents bigint not null default 0,
  ledger_posted_cents bigint not null default 0,
  status text not null default 'provisional' check(status in ('provisional','earned','closed','adjusted')),
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique(team_id,period_month)
);
create index if not exists eva_supervisor_commission_periods_supervisor_idx
  on private.eva_supervisor_commission_periods(empresa_id,supervisor_user_id,period_month desc);

create or replace function private.eva_supervisor_refresh_period(p_team_id uuid,p_period_month date)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_team public.commercial_teams;
  v_goal bigint:=0; v_actual bigint:=0; v_attainment numeric:=0; v_rate integer:=0;
  v_pool bigint:=0; v_commission bigint:=0; v_period private.eva_supervisor_commission_periods;
  v_delta bigint:=0; v_unit uuid; v_line text;
begin
  if date_trunc('month',p_period_month)::date<>p_period_month then raise exception 'Periodo invalido' using errcode='22023'; end if;
  select * into v_team from public.commercial_teams where id=p_team_id and active;
  if not found then return jsonb_build_object('refreshed',false,'reason','team_not_found'); end if;
  if v_team.supervisor_user_id is null then return jsonb_build_object('refreshed',false,'reason','supervisor_not_configured','teamId',p_team_id); end if;

  select coalesce(sum(round(q.target_cents*q.ramp_percent/100.0)::bigint),0) into v_goal
  from private.eva_sales_quotas q
  join public.commercial_team_members tm on tm.seller_user_id=q.owner_id and tm.team_id=p_team_id and tm.active
  where q.empresa_id=v_team.empresa_id and q.owner_type='seller' and q.period_month=p_period_month and q.metric_key='new_paid_mrr';

  select coalesce(sum(c.total_production_cents),0) into v_actual
  from private.eva_sales_period_closings c
  join public.commercial_team_members tm on tm.seller_user_id=c.seller_user_id and tm.team_id=p_team_id and tm.active
  where c.empresa_id=v_team.empresa_id and c.period_month=p_period_month and c.status in ('closed','adjusted');

  v_attainment:=case when v_goal>0 then round(v_actual*100.0/v_goal,2) else 0 end;
  if v_goal>0 then
    select coalesce(max(t.commission_rate_bps),0) into v_rate
    from public.commercial_commission_tiers t
    where t.team_id=p_team_id and t.active and t.minimum_goal_percent<=v_attainment;
  end if;

  select coalesce(sum(s.amount_cents),0) into v_pool
  from private.eva_sales_commission_settlements s
  join private.eva_sales_commission_entitlements e on e.id=s.entitlement_id
  join public.commercial_team_members tm on tm.seller_user_id=e.seller_user_id and tm.team_id=p_team_id and tm.active
  where e.empresa_id=v_team.empresa_id and e.period_month=p_period_month
    and s.status='earned' and s.reversed_at is null;

  if v_attainment>=100 and v_rate>0 then v_commission:=round(v_pool*v_rate/10000.0)::bigint; else v_commission:=0; end if;

  insert into private.eva_supervisor_commission_periods(
    empresa_id,team_id,supervisor_user_id,period_month,team_goal_cents,team_actual_cents,attainment_percent,
    tier_rate_bps,eligible_seller_pool_cents,commission_cents,status
  ) values(
    v_team.empresa_id,p_team_id,v_team.supervisor_user_id,p_period_month,v_goal,v_actual,v_attainment,v_rate,v_pool,v_commission,
    case when v_attainment>=100 then 'earned' else 'provisional' end
  ) on conflict(team_id,period_month) do update set
    supervisor_user_id=excluded.supervisor_user_id,team_goal_cents=excluded.team_goal_cents,team_actual_cents=excluded.team_actual_cents,
    attainment_percent=excluded.attainment_percent,tier_rate_bps=excluded.tier_rate_bps,
    eligible_seller_pool_cents=excluded.eligible_seller_pool_cents,commission_cents=excluded.commission_cents,
    status=case when excluded.attainment_percent>=100 then 'earned' else 'provisional' end,updated_at=now()
  returning * into v_period;

  v_delta:=v_period.commission_cents-v_period.ledger_posted_cents;
  if v_delta<>0 then
    select u.id into v_unit from private.eva_business_units u where u.source_commercial_team_id=p_team_id and u.active limit 1;
    if v_unit is null then select u.id into v_unit from private.eva_business_units u where u.empresa_id=v_team.empresa_id and u.code='sales_internal' and u.active limit 1; end if;
    v_line:='revision_'||extract(epoch from clock_timestamp())::bigint::text;
    insert into private.eva_finance_management_entries(
      empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
      business_unit_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata
    ) values(
      v_team.empresa_id,'supervisor_commission:'||v_period.id::text,v_line,current_date,p_period_month,'3.04',
      case when v_delta>0 then 'debit' else 'credit' end,abs(v_delta),'corporate',v_unit,v_team.supervisor_user_id,
      'eva_supervisor_commission_period',v_period.id,'verified_by_eva',jsonb_build_object('teamId',p_team_id,'attainmentPercent',v_attainment,'rateBps',v_rate)
    );
    update private.eva_supervisor_commission_periods set ledger_posted_cents=commission_cents,updated_at=now() where id=v_period.id returning * into v_period;
  end if;

  return jsonb_build_object(
    'refreshed',true,'periodId',v_period.id,'teamId',p_team_id,'supervisorUserId',v_team.supervisor_user_id,
    'goalCents',v_goal,'actualCents',v_actual,'attainmentPercent',v_attainment,'tierRateBps',v_rate,
    'eligibleSellerPoolCents',v_pool,'commissionCents',v_commission,'status',v_period.status
  );
end;
$$;

create or replace function private.eva_supervisor_refresh_for_seller_period(p_empresa_id uuid,p_seller_user_id uuid,p_period_month date)
returns void
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_team record;
begin
  for v_team in
    select tm.team_id from public.commercial_team_members tm
    join public.commercial_teams t on t.id=tm.team_id
    where tm.seller_user_id=p_seller_user_id and tm.active and t.active and t.empresa_id=p_empresa_id
  loop
    perform private.eva_supervisor_refresh_period(v_team.team_id,p_period_month);
  end loop;
end;
$$;

create or replace function private.eva_supervisor_settlement_trigger()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_e private.eva_sales_commission_entitlements;
begin
  select * into v_e from private.eva_sales_commission_entitlements where id=new.entitlement_id;
  if found then perform private.eva_supervisor_refresh_for_seller_period(v_e.empresa_id,v_e.seller_user_id,v_e.period_month); end if;
  return new;
end;
$$;

drop trigger if exists trg_eva_supervisor_settlement_refresh on private.eva_sales_commission_settlements;
create trigger trg_eva_supervisor_settlement_refresh
after insert or update of status,reversed_at on private.eva_sales_commission_settlements
for each row execute function private.eva_supervisor_settlement_trigger();

create or replace function public.eva_supervisor_commission_summary(p_empresa_id uuid,p_period_month date)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_rows jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_has_capability(p_empresa_id,v_user,'sales.workspace.read') and not private.eva_has_capability(p_empresa_id,v_user,'finance.management.read') then raise exception 'Sem acesso supervisor' using errcode='42501'; end if;
  select coalesce(jsonb_agg(to_jsonb(p) order by p.team_id),'[]'::jsonb) into v_rows
  from private.eva_supervisor_commission_periods p
  where p.empresa_id=p_empresa_id and p.period_month=p_period_month
    and (p.supervisor_user_id=v_user or private.eva_has_capability(p_empresa_id,v_user,'finance.management.read') or private.eva_has_capability(p_empresa_id,v_user,'bi.executive.read'));
  return jsonb_build_object('periodMonth',p_period_month,'rows',v_rows);
end;
$$;

revoke all on function public.eva_supervisor_commission_summary(uuid,date) from public,anon,authenticated;
grant execute on function public.eva_supervisor_commission_summary(uuid,date) to authenticated;

-- V11 SECURITY: DB8 private helpers are internal-only.
revoke all on function private.eva_supervisor_refresh_period(uuid,date) from public,anon,authenticated,service_role;
revoke all on function private.eva_supervisor_refresh_for_seller_period(uuid,uuid,date) from public,anon,authenticated,service_role;
revoke all on function private.eva_supervisor_settlement_trigger() from public,anon,authenticated,service_role;
