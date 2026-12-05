-- Frente 9: analise semanal das conversas ganhas e perdidas.
--
-- Um job semanal (edge eva-conversation-insights, sem agendador) amostra
-- conversas de public.conversation_outcomes, avalia cada uma com modelo barato
-- (gpt-4o-mini) e grava aqui: objecao principal, motivo da perda, qualidade e
-- etapa onde travou. Cada execucao gera um relatorio curto (5 principais motivos
-- de perda) e sugestoes de ajuste de prompt/template que ficam 'pending' ate o
-- dono aprovar: nada e aplicado sozinho. Flag eva.conversation_insights nasce OFF.
-- Sem provedor, mensagem ou cobranca envolvidos nesta migration.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.conversation_insights',false)
on conflict(flag_key) do nothing;

create table if not exists public.conversation_insight_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  period_start timestamptz not null,
  period_end timestamptz not null,
  status text not null default 'running' check (status in ('running','completed','capped','failed')),
  sampled_count integer not null default 0 check (sampled_count >= 0),
  evaluated_count integer not null default 0 check (evaluated_count >= 0),
  cost_cap_micro_usd bigint not null check (cost_cap_micro_usd between 1 and 5000000),
  cost_micro_usd bigint not null default 0 check (cost_micro_usd >= 0),
  model text not null default 'gpt-4o-mini',
  report jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index if not exists conversation_insight_runs_empresa_idx
  on public.conversation_insight_runs (empresa_id, created_at desc);

create table if not exists public.conversation_insights (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references public.conversation_insight_runs(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  outcome text not null check (outcome in ('won','lost')),
  main_objection text check (main_objection is null or length(main_objection) <= 200),
  loss_reason text check (loss_reason is null or length(loss_reason) <= 200),
  quality_score smallint check (quality_score is null or quality_score between 1 and 5),
  stuck_stage text check (stuck_stage is null or length(stuck_stage) <= 100),
  summary text check (summary is null or length(summary) <= 600),
  model text not null,
  tokens_in integer not null default 0 check (tokens_in >= 0),
  tokens_out integer not null default 0 check (tokens_out >= 0),
  cost_micro_usd bigint not null default 0 check (cost_micro_usd >= 0),
  created_at timestamptz not null default now(),
  unique (run_id, conversation_id)
);
create index if not exists conversation_insights_empresa_idx
  on public.conversation_insights (empresa_id, created_at desc);
create index if not exists conversation_insights_conversation_idx
  on public.conversation_insights (conversation_id);

create table if not exists public.conversation_insight_suggestions (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references public.conversation_insight_runs(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  kind text not null check (kind in ('prompt','template')),
  title text not null check (length(btrim(title)) between 1 and 200),
  suggestion text not null check (length(btrim(suggestion)) between 1 and 2000),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  decided_by uuid references auth.users(id) on delete set null,
  decided_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists conversation_insight_suggestions_run_idx
  on public.conversation_insight_suggestions (run_id);
create index if not exists conversation_insight_suggestions_empresa_idx
  on public.conversation_insight_suggestions (empresa_id, status, created_at desc);
create index if not exists conversation_insight_suggestions_decider_idx
  on public.conversation_insight_suggestions (decided_by) where decided_by is not null;

alter table public.conversation_insight_runs enable row level security;
alter table public.conversation_insights enable row level security;
alter table public.conversation_insight_suggestions enable row level security;

revoke all on table public.conversation_insight_runs, public.conversation_insights,
  public.conversation_insight_suggestions from public, anon, authenticated;
grant select on table public.conversation_insight_runs, public.conversation_insights,
  public.conversation_insight_suggestions to authenticated;
-- O dono (admin) so decide: aprovar/rejeitar nao altera o texto da sugestao.
grant update (status, decided_by, decided_at) on table public.conversation_insight_suggestions to authenticated;
grant select, insert, update on table public.conversation_insight_runs to service_role;
grant select, insert on table public.conversation_insights to service_role;
grant select, insert on table public.conversation_insight_suggestions to service_role;

drop policy if exists conversation_insight_runs_member_select on public.conversation_insight_runs;
create policy conversation_insight_runs_member_select on public.conversation_insight_runs
  for select to authenticated
  using (exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = conversation_insight_runs.empresa_id
      and m.user_id = (select auth.uid())
      and m.active and m.role in ('admin','operator')
  ));

drop policy if exists conversation_insights_member_select on public.conversation_insights;
create policy conversation_insights_member_select on public.conversation_insights
  for select to authenticated
  using (exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = conversation_insights.empresa_id
      and m.user_id = (select auth.uid())
      and m.active and m.role in ('admin','operator')
  ));

drop policy if exists conversation_insight_suggestions_member_select on public.conversation_insight_suggestions;
create policy conversation_insight_suggestions_member_select on public.conversation_insight_suggestions
  for select to authenticated
  using (exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = conversation_insight_suggestions.empresa_id
      and m.user_id = (select auth.uid())
      and m.active and m.role in ('admin','operator')
  ));

drop policy if exists conversation_insight_suggestions_admin_decide on public.conversation_insight_suggestions;
create policy conversation_insight_suggestions_admin_decide on public.conversation_insight_suggestions
  for update to authenticated
  using (exists (
    select 1 from public.crm_empresa_members m
    where m.empresa_id = conversation_insight_suggestions.empresa_id
      and m.user_id = (select auth.uid())
      and m.active and m.role = 'admin'
  ))
  with check (
    status in ('approved','rejected')
    and decided_by = (select auth.uid())
    and exists (
      select 1 from public.crm_empresa_members m
      where m.empresa_id = conversation_insight_suggestions.empresa_id
        and m.user_id = (select auth.uid())
        and m.active and m.role = 'admin'
    )
  );

drop policy if exists eva_patient_auth_lock on public.conversation_insight_runs;
create policy eva_patient_auth_lock on public.conversation_insight_runs
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
drop policy if exists eva_patient_auth_lock on public.conversation_insights;
create policy eva_patient_auth_lock on public.conversation_insights
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
drop policy if exists eva_patient_auth_lock on public.conversation_insight_suggestions;
create policy eva_patient_auth_lock on public.conversation_insight_suggestions
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

drop policy if exists conversation_insight_runs_service_all on public.conversation_insight_runs;
create policy conversation_insight_runs_service_all on public.conversation_insight_runs
  for all to service_role using (true) with check (true);
drop policy if exists conversation_insights_service_all on public.conversation_insights;
create policy conversation_insights_service_all on public.conversation_insights
  for all to service_role using (true) with check (true);
drop policy if exists conversation_insight_suggestions_service_all on public.conversation_insight_suggestions;
create policy conversation_insight_suggestions_service_all on public.conversation_insight_suggestions
  for all to service_role using (true) with check (true);

-- A flag vive no schema private, que a edge nao le. SECURITY DEFINER so para
-- devolver um boolean; sem argumentos, sem dados; EXECUTE so service_role.
create or replace function public.eva_conversation_insights_enabled()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select coalesce((select d.enabled from private.eva_feature_flag_defaults d
    where d.flag_key = 'eva.conversation_insights'), false);
$$;
revoke all on function public.eva_conversation_insights_enabled() from public, anon, authenticated;
grant execute on function public.eva_conversation_insights_enabled() to service_role;

-- Amostra equilibrada: metade perdidas (arredonda para cima) e metade ganhas,
-- usando o desfecho mais recente de cada conversa no periodo.
create or replace function public.eva_conversation_insights_sample(
  p_empresa_id uuid,
  p_since timestamptz,
  p_limit integer default 20
)
returns table (conversation_id uuid, outcome text, loss_reason text)
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
begin
  if p_limit < 2 or p_limit > 100 then
    raise exception 'insights sample limit must be between 2 and 100' using errcode = '22023';
  end if;
  return query
  with latest as (
    select distinct on (o.conversation_id) o.conversation_id as cid, o.outcome as oc, o.loss_reason as lr
    from public.conversation_outcomes o
    where o.empresa_id = p_empresa_id
      and o.occurred_at >= p_since
      and o.outcome in ('won','lost')
    order by o.conversation_id, o.occurred_at desc, o.created_at desc
  ),
  ranked as (
    select l.cid, l.oc, l.lr, row_number() over (partition by l.oc order by random()) as rn
    from latest l
  )
  select r.cid, r.oc, r.lr
  from ranked r
  where r.rn <= case when r.oc = 'lost' then (p_limit + 1) / 2 else p_limit / 2 end;
end;
$$;
revoke all on function public.eva_conversation_insights_sample(uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function public.eva_conversation_insights_sample(uuid, timestamptz, integer) to service_role;

commit;
