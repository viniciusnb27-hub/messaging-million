-- Flow: painel por passo (flag eva.flow_painel_passo, nasce DESLIGADA).
-- Leitura pura sobre eva_flow_runs / eva_flow_run_steps. SECURITY INVOKER: a RLS da Diretoria
-- (eva_flows_diretoria_select) decide o que a pessoa enxerga; nada é gravado nem enviado.
begin;

-- dono: a Diretoria liga eva.flow_painel_passo por empresa, depois de conferir os números.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.flow_painel_passo', false)
on conflict (flag_key) do nothing;

-- Por passo de MENSAGEM do Flow, nos últimos p_days dias (1 a 90):
--   agora       quantos leads estão no passo agora (execução ATIVA ou ESPERANDO);
--   enviadas    mensagens que saíram desse passo;
--   respondidas das que saíram, quantas tiveram resposta do cliente depois do envio;
--   sair        execuções cuja última mensagem foi desse passo e terminaram por SAIR;
--   compraram   execuções cuja última mensagem foi desse passo e terminaram em venda (ganho).
-- Passos sem mensagem (espera, condição...) trazem só "agora".
create or replace function public.eva_flow_step_panel(p_flow uuid, p_days integer default 30)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $fn$
declare
  v_flow public.eva_flows;
  v_days integer := least(greatest(coalesce(p_days, 30), 1), 90);
  v_since timestamptz;
  v_out jsonb;
begin
  -- Sob RLS: quem não é da Diretoria desta empresa não enxerga o fluxo.
  select * into v_flow from public.eva_flows f where f.id = p_flow;
  if not found then
    raise exception 'flow_not_found' using errcode = 'P0002';
  end if;
  v_since := pg_catalog.now() - pg_catalog.make_interval(days => v_days);

  with agora as (
    select r.current_node_id node_id, count(*)::integer n
      from public.eva_flow_runs r
     where r.flow_id = v_flow.id and r.empresa_id = v_flow.empresa_id
       and r.status in ('ATIVO', 'ESPERANDO')
     group by r.current_node_id
  ), enviadas as (
    select s.node_id,
           count(*)::integer enviadas,
           count(*) filter (where exists (
             select 1 from public.messages m
              where m.conversation_id = r.conversation_id
                and m.role::text = 'user'
                and m.created_at > s.created_at))::integer respondidas
      from public.eva_flow_run_steps s
      join public.eva_flow_runs r on r.id = s.run_id and r.empresa_id = s.empresa_id
     where s.flow_id = v_flow.id and s.empresa_id = v_flow.empresa_id
       and s.node_type = 'mensagem' and s.sent and s.created_at >= v_since
     group by s.node_id
  ), ultima as (
    -- Última mensagem enviada de cada execução que terminou na janela.
    select distinct on (r.id) r.id run_id, s.node_id, r.resultado, r.context->>'saida_automatica' saida
      from public.eva_flow_runs r
      join public.eva_flow_run_steps s on s.run_id = r.id and s.empresa_id = r.empresa_id
     where r.flow_id = v_flow.id and r.empresa_id = v_flow.empresa_id
       and r.finished_at >= v_since
       and s.node_type = 'mensagem' and s.sent
     order by r.id, s.created_at desc
  ), fim as (
    select u.node_id,
           count(*) filter (where u.saida = 'sair')::integer sair,
           count(*) filter (where u.resultado = 'ganho')::integer compraram
      from ultima u
     group by u.node_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'nodeId', k.node_id,
      'agora', coalesce(a.n, 0),
      'enviadas', coalesce(e.enviadas, 0),
      'respondidas', coalesce(e.respondidas, 0),
      'sair', coalesce(f.sair, 0),
      'compraram', coalesce(f.compraram, 0)) order by k.node_id), '[]'::jsonb)
    into v_out
    from (
      select node_id from agora
      union select node_id from enviadas
      union select node_id from fim
    ) k
    left join agora a on a.node_id = k.node_id
    left join enviadas e on e.node_id = k.node_id
    left join fim f on f.node_id = k.node_id;

  return jsonb_build_object('flowId', v_flow.id, 'janelaDias', v_days,
    'passos', v_out, 'externalEffects', false);
end
$fn$;
revoke all on function public.eva_flow_step_panel(uuid, integer) from public, anon;
grant execute on function public.eva_flow_step_panel(uuid, integer) to authenticated, service_role;

commit;
