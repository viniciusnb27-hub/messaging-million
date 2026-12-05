-- Webhook repetido não cancela o próprio job da IA.
--
-- 20260911155057 limitou a fila por conversa (private.eva_inbound_processing_controls; a
-- MobiMedical está com max_pending_jobs = 1). Ao receber uma mensagem, a função cancela os
-- jobs pendentes da conversa e cria o da mensagem nova. Mas quando o provedor reentrega o
-- MESMO webhook (UAZAPI/Evolution fazem isso), o job pendente daquela mensagem também era
-- contado e cancelado, e o "on conflict (incoming_message_id) do update" não o reativa: o
-- cliente ficava sem resposta.
--
-- Agora a contagem e o cancelamento ignoram o job da própria mensagem. Mensagens novas
-- continuam substituindo o acúmulo como antes. A função é alterada a partir da definição do
-- banco (pg_get_functiondef); se o trecho esperado não existir, a migration para com erro.
--
-- Não toca provedor, segredo, flag nem Edge Function.

begin;

do $$
declare
  v_function regprocedure := 'public.enqueue_agent_message_job(uuid,uuid,uuid,uuid)'::regprocedure;
  v_definition text := pg_get_functiondef(v_function);
  v_pattern text := 'and job\.status in \(''pending'', ''failed''\)';
  v_count integer := regexp_count(v_definition, v_pattern);
begin
  if v_count <> 2 then
    raise exception 'eva_agent_job_duplicate_webhook: % expected 2 match(es) of %, found %',
      v_function, v_pattern, v_count;
  end if;
  execute regexp_replace(v_definition, v_pattern,
    'and job.status in (''pending'', ''failed'')
      and job.incoming_message_id is distinct from p_incoming_message_id', 'g');
end $$;

revoke all on function public.enqueue_agent_message_job(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.enqueue_agent_message_job(uuid, uuid, uuid, uuid)
  to service_role;

notify pgrst, 'reload schema';
commit;
