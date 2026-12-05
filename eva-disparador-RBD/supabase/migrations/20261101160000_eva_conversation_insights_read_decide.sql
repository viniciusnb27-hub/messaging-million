-- Frente H: tela "Qualidade das conversas" (Diretoria). Só aditiva.
-- Duas funções SECURITY INVOKER sobre as tabelas da análise semanal de conversas
-- (conversation_insight_*): a leitura e a decisão do dono passam pelas policies (RLS) que já
-- existem; nenhum dado novo, nenhuma flag nova (eva.conversation_insights segue OFF).
-- Aprovar ou recusar só muda o status da sugestão; nada é aplicado ao prompt ou ao template.
begin;

create or replace function public.eva_conversation_insights_overview(
  p_empresa_id uuid,
  p_days integer default 30
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with win as (
    select greatest(1, least(coalesce(p_days, 30), 365)) as days
  ), rows_ as (
    select i.*
    from public.conversation_insights i, win
    where i.empresa_id = p_empresa_id
      and i.created_at >= now() - make_interval(days => win.days)
  ), objection as (
    select main_objection, count(*) as total
    from rows_
    where main_objection is not null and btrim(main_objection) <> ''
    group by main_objection
    order by total desc, main_objection
    limit 1
  )
  select jsonb_build_object(
    'analyzed', (select count(*) from rows_),
    'avgScore', (select round(avg(quality_score)::numeric, 1) from rows_ where quality_score is not null),
    'topObjection', (select main_objection from objection),
    'topObjectionCount', (select total from objection),
    'lastRunAt', (
      select max(r.created_at) from public.conversation_insight_runs r where r.empresa_id = p_empresa_id
    ),
    'lowScore', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', l.id,
        'conversationId', l.conversation_id,
        'outcome', l.outcome,
        'qualityScore', l.quality_score,
        'mainObjection', l.main_objection,
        'lossReason', l.loss_reason,
        'stuckStage', l.stuck_stage,
        'summary', l.summary,
        'createdAt', l.created_at
      ) order by l.quality_score, l.created_at desc)
      from (
        select * from rows_ where quality_score <= 2
        order by quality_score, created_at desc
        limit 20
      ) l
    ), '[]'::jsonb),
    'suggestions', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', s.id,
        'kind', s.kind,
        'title', s.title,
        'suggestion', s.suggestion,
        'createdAt', s.created_at
      ) order by s.created_at desc)
      from (
        select * from public.conversation_insight_suggestions
        where empresa_id = p_empresa_id and status = 'pending'
        order by created_at desc
        limit 20
      ) s
    ), '[]'::jsonb)
  );
$$;

create or replace function public.eva_conversation_insight_suggestion_decide(
  p_suggestion_id uuid,
  p_decision text
)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_updated integer;
begin
  if p_decision not in ('approved', 'rejected') then
    raise exception 'Decisão inválida: use aprovar ou recusar.' using errcode = '22023';
  end if;
  update public.conversation_insight_suggestions
     set status = p_decision, decided_by = (select auth.uid()), decided_at = now()
   where id = p_suggestion_id and status = 'pending';
  get diagnostics v_updated = row_count;
  return v_updated > 0;
end;
$$;

revoke all on function public.eva_conversation_insights_overview(uuid, integer) from public, anon;
revoke all on function public.eva_conversation_insight_suggestion_decide(uuid, text) from public, anon;
grant execute on function public.eva_conversation_insights_overview(uuid, integer) to authenticated;
grant execute on function public.eva_conversation_insight_suggestion_decide(uuid, text) to authenticated;

commit;
