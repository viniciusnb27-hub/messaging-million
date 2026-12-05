-- Rodada da noite N2: Eva vendedora (objeções, simulador de preço, respostas fixas,
-- resumo de passagem). Só flags, todas DESLIGADAS, e a leitura delas pelo
-- contexto de economia que o process-message já consulta a cada resposta.
--
--   eva.vendas_objecoes        biblioteca de objeções (respostas aprovadas) no prompt;
--   eva.vendas_simulador_preco preço por número de vidas, só da tabela oficial;
--   eva.vendas_templates_fixos preço, link, código e horário sem chamar a IA;
--   eva.vendas_handoff_resumo  resumo pronto para o consultor na passagem.
--
-- Não toca provedor, WhatsApp, fila, segredo nem financeiro. Aditiva: a função
-- é a mesma de 20261025190000 com quatro chaves a mais no objeto de flags.
begin;

-- dono: Diretoria (o dono liga por empresa, uma de cada vez, depois de ver a medição de tokens).
insert into private.eva_feature_flag_defaults(flag_key,enabled,config) values
  ('eva.vendas_objecoes',false,'{}'::jsonb),
  ('eva.vendas_simulador_preco',false,'{}'::jsonb),
  ('eva.vendas_templates_fixos',false,'{}'::jsonb),
  ('eva.vendas_handoff_resumo',false,'{}'::jsonb)
on conflict(flag_key) do nothing;

-- SECURITY DEFINER (justificativa): lê flags e o resumo da conversa no schema private, que as roles de API não acessam;
-- EXECUTE só para service_role (Edge process-message) e checa auth.role() por dentro.
create or replace function public.eva_llm_economy_context(p_empresa_id uuid, p_conversation_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null then
    return jsonb_build_object('flags','{}'::jsonb,'conversationTokensToday',0,'memory',null);
  end if;
  return jsonb_build_object(
    'flags', jsonb_strip_nulls(jsonb_build_object(
      'medicao', private.eva_llm_flag_config(p_empresa_id,'eva.llm_medicao'),
      'juntarMensagens', private.eva_llm_flag_config(p_empresa_id,'eva.llm_juntar_mensagens'),
      'respostaRegra', private.eva_llm_flag_config(p_empresa_id,'eva.llm_resposta_regra'),
      'promptCache', private.eva_llm_flag_config(p_empresa_id,'eva.llm_prompt_cache'),
      'memoriaResumida', private.eva_llm_flag_config(p_empresa_id,'eva.llm_memoria_resumida'),
      'tetoTokens', private.eva_llm_flag_config(p_empresa_id,'eva.llm_teto_tokens'),
      'respostasCurtas', private.eva_llm_flag_config(p_empresa_id,'eva.llm_respostas_curtas'),
      'objecoes', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_objecoes'),
      'simuladorPreco', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_simulador_preco'),
      'templatesFixos', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_templates_fixos'),
      'handoffResumo', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_handoff_resumo'))),
    'conversationTokensToday', private.eva_llm_conversation_tokens_today(p_conversation_id),
    'memory', (select jsonb_build_object('summary',m.summary,'summarizedUntil',m.summarized_until,
                 'summarizedMessages',m.summarized_messages)
                 from private.eva_conversation_memory m
                where p_conversation_id is not null and m.conversation_id=p_conversation_id
                  and m.empresa_id is not distinct from p_empresa_id));
end; $$;
revoke all on function public.eva_llm_economy_context(uuid,uuid) from public, anon, authenticated;
grant execute on function public.eva_llm_economy_context(uuid,uuid) to service_role;

commit;
