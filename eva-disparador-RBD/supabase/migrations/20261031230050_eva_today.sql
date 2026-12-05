-- eva_today_20261021 (PR #596, aprovado pelo dono em 29/10; trazido pela F1 do Trem 47 na faixa
-- 20261031230000-230999, antes das migrations de cobrança que já o usam): "hoje" da EVA é o dia de
-- São Paulo, não o do servidor (UTC).
--
-- current_date no banco é UTC: entre 21h e 0h de Brasília ele já é o dia seguinte, e
-- metas, fechamentos, vencimentos e "ativo hoje" mudam de dia três horas antes. RPCs
-- novas usam public.eva_today() no lugar de current_date. As antigas não mudam aqui.
--
-- SECURITY INVOKER, sem acesso a tabela. Não lê nem grava dados.

begin;

create or replace function public.eva_today(p_at timestamptz default now())
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (coalesce(p_at, now()) at time zone 'America/Sao_Paulo')::date;
$$;

comment on function public.eva_today(timestamptz) is
  'Dia corrente em America/Sao_Paulo (eva_today_20261021). Use no lugar de current_date em RPCs novas.';

revoke all on function public.eva_today(timestamptz) from public, anon;
grant execute on function public.eva_today(timestamptz) to authenticated, service_role;

commit;
