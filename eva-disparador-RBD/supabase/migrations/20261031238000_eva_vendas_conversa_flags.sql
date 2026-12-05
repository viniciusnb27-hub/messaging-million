-- Trem 47 (F13): Eva na conversa de venda. Só flags, todas DESLIGADAS, e a leitura
-- delas pelo contexto que o process-message já consulta a cada resposta.
--
--   eva.vendas_prova_social  frase aprovada de prova social (sem dado de cliente);
--   eva.vendas_audio_seguro  áudio sem transcrição recebe resposta segura;
--   eva.vendas_perfil_vivo   tom e oferta pelo perfil vivo do lead (F4);
--   eva.vendas_fora_horario  fora das 8h-20h oferece aguardar o consultor ou seguir com a Eva.
--
-- Não toca provedor, WhatsApp, fila, segredo nem financeiro. Aditiva: a função é a
-- mesma de 20261027170000 com quatro chaves a mais no objeto de flags.
begin;

-- dono: Diretoria (o dono liga por empresa, uma de cada vez, depois de ver a conversa de teste).
insert into private.eva_feature_flag_defaults(flag_key,enabled,config) values
  ('eva.vendas_prova_social',false,'{}'::jsonb),
  ('eva.vendas_audio_seguro',false,'{}'::jsonb),
  ('eva.vendas_perfil_vivo',false,'{}'::jsonb),
  ('eva.vendas_fora_horario',false,'{}'::jsonb)
on conflict(flag_key) do nothing;

-- SECURITY DEFINER (justificativa): lê flags e o resumo da conversa no schema private, que as roles de API não acessam;
-- EXECUTE só para service_role (Edge process-message e voice-transcription-worker) e checa auth.role() por dentro.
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
      'handoffResumo', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_handoff_resumo'),
      'provaSocial', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_prova_social'),
      'audioSeguro', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_audio_seguro'),
      'perfilVivo', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_perfil_vivo'),
      'foraHorario', private.eva_llm_flag_config(p_empresa_id,'eva.vendas_fora_horario'))),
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
