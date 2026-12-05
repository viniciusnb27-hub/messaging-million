-- Noite N3: ligações do agendador para o resultado da conversa e para a análise semanal.
--
-- * eva_conversation_outcomes_tick: rede de segurança do sync em lote (eventos perdidos). Só
--   roda se alguma empresa estiver com eva.conversation_outcomes_events ligada. Sem efeito externo.
-- * eva_conversation_insights_targets: empresas com conversas ganhas/perdidas suficientes na
--   semana e sem análise concluída nos últimos 6 dias (a Edge eva-conversation-insights, sem
--   empresa_id, analisa essas, no máximo 3 por execução). A flag eva.conversation_insights
--   continua mandando; sugestões ficam 'pending' até o dono decidir: nada altera prompt sozinho.
-- * eva_conversation_insights_weekly_report: relatório da semana (últimas análises com as
--   sugestões), pelo RLS de quem chama.
-- * eva_referral_resolve_pending entra no mesmo tick de indicações (função da migration anterior).
-- SECURITY DEFINER (justificativa): eva_conversation_outcomes_tick le a flag em private e chama o sync que so
-- service_role executa; search_path vazio, revoke from public e EXECUTE so para service_role.
begin;

create function public.eva_conversation_outcomes_tick(p_limit integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'outcomes_tick_denied' using errcode = '42501';
  end if;
  if not exists (select 1 from public.crm_empresas c
                  where private.eva_chips_flag(c.id, 'eva.conversation_outcomes_events')) then
    return 0;
  end if;
  return public.eva_conversation_outcomes_sync(now() - interval '3 days',
    greatest(1, least(coalesce(p_limit, 500), 5000)));
end;
$$;
revoke all on function public.eva_conversation_outcomes_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_conversation_outcomes_tick(integer) to service_role;

create function public.eva_conversation_insights_targets(
  p_days integer default 7, p_min integer default 4, p_limit integer default 3
) returns table (empresa_id uuid)
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  select o.empresa_id
    from public.conversation_outcomes o
   where o.occurred_at >= now() - make_interval(days => greatest(1, least(coalesce(p_days, 7), 30)))
     and o.outcome in ('won', 'lost')
   group by o.empresa_id
  having count(distinct o.conversation_id) >= greatest(2, coalesce(p_min, 4))
     and not exists (select 1 from public.conversation_insight_runs r
                      where r.empresa_id = o.empresa_id and r.status in ('completed', 'capped')
                        and r.created_at > now() - interval '6 days')
   order by count(distinct o.conversation_id) desc
   limit greatest(1, least(coalesce(p_limit, 3), 10));
$$;
revoke all on function public.eva_conversation_insights_targets(integer, integer, integer)
  from public, anon, authenticated;
grant execute on function public.eva_conversation_insights_targets(integer, integer, integer) to service_role;

create function public.eva_conversation_insights_weekly_report(p_empresa_id uuid, p_limit integer default 4)
returns jsonb
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'run_id', r.id,
      'period_start', r.period_start,
      'period_end', r.period_end,
      'status', r.status,
      'sampled', r.sampled_count,
      'evaluated', r.evaluated_count,
      'cost_micro_usd', r.cost_micro_usd,
      'report', r.report,
      'suggestions', coalesce((
        select jsonb_agg(jsonb_build_object('id', s.id, 'kind', s.kind, 'title', s.title,
                 'suggestion', s.suggestion, 'status', s.status) order by s.created_at)
          from public.conversation_insight_suggestions s where s.run_id = r.id), '[]'::jsonb)
    ) order by r.created_at desc), '[]'::jsonb)
  from (
    select * from public.conversation_insight_runs x
     where x.empresa_id = p_empresa_id
     order by x.created_at desc
     limit greatest(1, least(coalesce(p_limit, 4), 12))
  ) r;
$$;
revoke all on function public.eva_conversation_insights_weekly_report(uuid, integer) from public, anon;
grant execute on function public.eva_conversation_insights_weekly_report(uuid, integer)
  to authenticated, service_role;

commit;
