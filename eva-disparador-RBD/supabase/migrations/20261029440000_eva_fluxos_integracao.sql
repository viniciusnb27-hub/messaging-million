-- SECURITY DEFINER (justificativa): a regra de Diretoria dos fluxos e a criação do agente de um passo leem e gravam
-- tabelas fechadas à API (private.eva_robot_runtime, agents, agent_config). Cada função checa a Diretoria dentro,
-- tem search_path vazio, revoke de public/anon/service_role e EXECUTE só para authenticated (a regra não é chamável).
-- Telas: Fluxos, W6 (integração final das frentes W1 a W5).
-- 1) Uma única regra de "Diretoria" para os fluxos. A W1 (private.eva_flows_is_diretoria) aceita quem tem papel
--    c_level na empresa; a W4 (private.eva_flow_is_diretoria) só aceitava o dono. Os contadores ao vivo
--    (eva_flow_live_counts) são chamados pela tela com o mesmo usuário das demais RPCs, então a regra da W4
--    passa a valer para os dois: dono C-Level OU Diretoria da W1. Ninguém fora da Diretoria passa.
-- 2) Índice redundante: unique (flow_id, version) já serve a consulta; o índice (flow_id, version desc) era duplicado.
-- Sem efeito externo, sem flag, sem dado alterado.

create or replace function private.eva_flow_is_diretoria(p_empresa uuid, p_user uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $fn$
declare v boolean;
begin
  if p_user is null then return false; end if;
  if pg_catalog.to_regprocedure('private.eva_flows_is_diretoria(uuid,uuid)') is not null then
    execute 'select private.eva_flows_is_diretoria($1,$2)' into v using p_empresa, p_user;
    if coalesce(v, false) then return true; end if;
  end if;
  if pg_catalog.to_regprocedure('private.eva_is_diretoria(uuid,uuid)') is not null then
    execute 'select private.eva_is_diretoria($1,$2)' into v using p_empresa, p_user;
    return coalesce(v, false);
  end if;
  return coalesce(private.eva_is_c_level_owner(p_user), false);
end $fn$;
revoke all on function private.eva_flow_is_diretoria(uuid, uuid) from public, anon, authenticated, service_role;

drop index if exists public.eva_flow_versions_flow_idx;

-- 3) O contrato da W1 manda as RPCs da Diretoria só para authenticated. A W4 reabriu a versão de um argumento
--    para service_role; a versão com janela (uuid, integer) segue para o serviço, a de um argumento volta ao contrato.
revoke execute on function public.eva_flow_live_counts(uuid) from service_role;

-- 4) Um agente por passo: modelo gpt-6-luna liberado (padrão do agente criado para um passo) e a RPC que cria o
--    agente do passo. O agente nasce INATIVO (não responde nada até a Diretoria ativar em Agentes); só então o
--    motor o usa, e só com o fluxo publicado e eva.fluxos_execucao ligada. Chips continuam sendo ligados no
--    editor do agente (nenhum chip é ligado aqui).
alter table private.eva_robot_runtime drop constraint if exists eva_robot_runtime_ai_model_check;
alter table private.eva_robot_runtime add constraint eva_robot_runtime_ai_model_check
  check (ai_model in ('gpt-4o-mini', 'gpt-4.1-mini', 'gpt-6-luna'));

create or replace function public.eva_flow_agent_create(p_empresa uuid, p_nome text, p_funcao text, p_prompt text,
  p_modelo text default 'gpt-6-luna', p_voz boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_nome text := btrim(coalesce(p_nome, ''));
  v_prompt text := btrim(coalesce(p_prompt, ''));
  v_modelo text := coalesce(nullif(btrim(p_modelo), ''), 'gpt-6-luna');
  v_id uuid;
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  if char_length(v_nome) not between 2 and 80 then
    raise exception 'Dê um nome de 2 a 80 letras ao agente.' using errcode = '22023', hint = 'agente_nome';
  end if;
  if char_length(v_prompt) not between 20 and 6000 then
    raise exception 'O prompt do agente precisa ter de 20 a 6000 letras.' using errcode = '22023', hint = 'agente_prompt';
  end if;
  if v_modelo not in ('gpt-4o-mini', 'gpt-4.1-mini', 'gpt-6-luna') then
    raise exception 'Modelo de IA não permitido.' using errcode = '22023', hint = 'agente_modelo';
  end if;
  insert into public.agents (user_id, name, type, status, empresa_id, llm_provider, llm_model, prompt_compiled, custom_prompt_enabled)
  values (auth.uid(), v_nome, 'receptive', 'inactive', p_empresa, 'openai', v_modelo, v_prompt, true)
  returning id into v_id;
  insert into public.agent_config (agent_id, agent_persona_name, product_service_description)
  values (v_id, v_nome, nullif(left(btrim(coalesce(p_funcao, '')), 200), ''));
  perform private.eva_robot_runtime_apply(p_empresa, 'agent:' || v_id::text,
    jsonb_build_object('ai_model', v_modelo, 'voice_enabled', coalesce(p_voz, false)));
  return jsonb_build_object('id', v_id, 'nome', v_nome, 'status', 'inactive', 'modelo', v_modelo,
    'voz', coalesce(p_voz, false), 'externalEffects', false);
end $fn$;
revoke all on function public.eva_flow_agent_create(uuid, text, text, text, text, boolean) from public, anon, service_role;
grant execute on function public.eva_flow_agent_create(uuid, text, text, text, text, boolean) to authenticated;
