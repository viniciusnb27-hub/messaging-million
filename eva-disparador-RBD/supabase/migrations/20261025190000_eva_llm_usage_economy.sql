-- Frente 2: medição de tokens e economia no atendimento por IA.
--
-- * Reaproveita public.ai_llm_usage e public.ai_model_cost_rates (20260729155006,
--   já em produção, custo calculado pelo gatilho set_ai_llm_usage_estimated_cost
--   e leitura por membro da empresa via RLS). Nenhum código gravava nelas; agora o
--   process-message grava uma linha por resposta. Colunas novas, todas opcionais:
--   device_id, job_id, incoming_message_id, latency_ms, outcome e economies.
-- * Preço por modelo: só insere o que ainda não existe para o par provider+model
--   (as linhas que produção já tem não mudam).
-- * private.eva_llm_cost_daily: custo por dia, empresa, agente, chip e conversa.
-- * private.eva_conversation_memory: resumo curto do cliente para a memória
--   resumida (resumo + últimas mensagens em vez das últimas 50).
-- * Flags por empresa, todas criadas DESLIGADAS (config = parâmetros):
--     eva.llm_medicao            grava o uso;
--     eva.llm_juntar_mensagens   espera window_ms e responde só a última msg picada;
--     eva.llm_resposta_regra     "ok/obrigado/emoji" sem LLM;
--     eva.llm_prompt_cache       prefixo fixo do prompt (cache da OpenAI);
--     eva.llm_memoria_resumida   resumo + recent_messages;
--     eva.llm_teto_tokens        teto diário por conversa, com alerta;
--     eva.llm_respostas_curtas   max_output_tokens e instrução de resposta curta.
-- * RPCs SECURITY DEFINER só para service_role (leem/escrevem o schema private,
--   que não tem grant para as roles de API; checam auth.role() por dentro).
--
-- Só aditiva. Não toca provedor, WhatsApp, fila, segredo nem financeiro.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled,config) values
  ('eva.llm_medicao',false,'{}'::jsonb),
  ('eva.llm_juntar_mensagens',false,'{"window_ms":4000}'::jsonb),
  ('eva.llm_resposta_regra',false,'{}'::jsonb),
  ('eva.llm_prompt_cache',false,'{}'::jsonb),
  ('eva.llm_memoria_resumida',false,'{"recent_messages":8,"summarize_every":10}'::jsonb),
  ('eva.llm_teto_tokens',false,'{"max_tokens_per_conversation_day":60000}'::jsonb),
  ('eva.llm_respostas_curtas',false,'{"max_output_tokens":220}'::jsonb)
on conflict(flag_key) do nothing;

alter table public.ai_llm_usage
  add column if not exists device_id uuid,
  add column if not exists job_id uuid,
  add column if not exists incoming_message_id uuid,
  add column if not exists latency_ms integer check (latency_ms is null or latency_ms >= 0),
  add column if not exists outcome text not null default 'ok'
    check (outcome in ('ok','error','empty','rule_reply','rule_skip','merged_into_newer')),
  add column if not exists economies text[] not null default '{}';
create index if not exists ai_llm_usage_conversation_day_idx
  on public.ai_llm_usage (conversation_id, occurred_at);

-- Preços públicos de tabela (estimativa).
insert into public.ai_model_cost_rates(provider,model,input_per_million_usd,cached_input_per_million_usd,
  output_per_million_usd,effective_from,source_url)
select r.provider, r.model, r.input, r.cached, r.output, timestamptz '2026-01-01 00:00:00+00', r.url
  from (values
    ('openai','gpt-4o-mini',0.15,0.075,0.60,'https://openai.com/api/pricing/'),
    ('openai','gpt-4o',2.50,1.25,10.00,'https://openai.com/api/pricing/'),
    ('deepseek','deepseek-chat',0.27,0.07,1.10,'https://api-docs.deepseek.com/quick_start/pricing')
  ) as r(provider,model,input,cached,output,url)
 where not exists (select 1 from public.ai_model_cost_rates x
                    where x.provider=r.provider and x.model=r.model);

create table private.eva_conversation_memory (
  conversation_id uuid primary key,
  empresa_id uuid,
  summary text not null check(length(summary) between 1 and 4000),
  summarized_until timestamptz not null,
  summarized_messages integer not null default 0 check(summarized_messages>=0),
  updated_at timestamptz not null default now()
);
alter table private.eva_conversation_memory enable row level security;
create policy eva_conversation_memory_deny_all on private.eva_conversation_memory
  as restrictive for all using (false) with check (false);
revoke all on private.eva_conversation_memory from public, anon, authenticated, service_role;

-- Custo por dia (America/Sao_Paulo), empresa, agente, chip e conversa.
create view private.eva_llm_cost_daily with (security_invoker=true) as
select (u.occurred_at at time zone 'America/Sao_Paulo')::date as day,
       u.empresa_id, u.agent_id, u.device_id, u.conversation_id,
       count(*) filter (where u.outcome in ('ok','empty','error')) as llm_calls,
       count(*) filter (where u.outcome in ('rule_reply','rule_skip','merged_into_newer')) as llm_calls_avoided,
       sum(u.prompt_tokens)::bigint as input_tokens,
       sum(u.cached_prompt_tokens)::bigint as cached_input_tokens,
       sum(u.completion_tokens)::bigint as output_tokens,
       round(avg(u.latency_ms) filter (where u.latency_ms is not null))::integer as avg_latency_ms,
       sum(coalesce(u.estimated_cost_usd,0)) as estimated_cost_usd
  from public.ai_llm_usage u
 group by 1,2,3,4,5;
revoke all on private.eva_llm_cost_daily from public, anon, authenticated, service_role;

create function private.eva_llm_flag_config(p_empresa_id uuid, p_flag text)
returns jsonb language sql stable security invoker set search_path='' as $$
  select case when private.eva_patient_plan_flag(p_empresa_id,p_flag) then
    coalesce((select d.config from private.eva_feature_flag_defaults d where d.flag_key=p_flag),'{}'::jsonb)
    || coalesce((select o.config from private.eva_feature_flag_overrides o
                  where o.empresa_id=p_empresa_id and o.flag_key=p_flag),'{}'::jsonb)
  end
$$;
revoke all on function private.eva_llm_flag_config(uuid,text) from public, anon, authenticated, service_role;

create function private.eva_llm_conversation_tokens_today(p_conversation_id uuid)
returns bigint language sql stable security invoker set search_path='' as $$
  select coalesce(sum(u.prompt_tokens+u.completion_tokens),0)::bigint
    from public.ai_llm_usage u
   where p_conversation_id is not null and u.conversation_id=p_conversation_id
     and u.occurred_at>=(date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo')
$$;
revoke all on function private.eva_llm_conversation_tokens_today(uuid) from public, anon, authenticated, service_role;

-- Tudo que o process-message precisa numa ida: flags (null = desligada),
-- tokens da conversa hoje e a memória resumida.
create function public.eva_llm_economy_context(p_empresa_id uuid, p_conversation_id uuid)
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
      'respostasCurtas', private.eva_llm_flag_config(p_empresa_id,'eva.llm_respostas_curtas'))),
    'conversationTokensToday', private.eva_llm_conversation_tokens_today(p_conversation_id),
    'memory', (select jsonb_build_object('summary',m.summary,'summarizedUntil',m.summarized_until,
                 'summarizedMessages',m.summarized_messages)
                 from private.eva_conversation_memory m
                where p_conversation_id is not null and m.conversation_id=p_conversation_id
                  and m.empresa_id is not distinct from p_empresa_id));
end; $$;
revoke all on function public.eva_llm_economy_context(uuid,uuid) from public, anon, authenticated;
grant execute on function public.eva_llm_economy_context(uuid,uuid) to service_role;

-- Grava uma linha em public.ai_llm_usage (só com eva.llm_medicao ligada) e, com
-- eva.llm_teto_tokens ligada, abre um alerta quando a conversa passa do teto.
-- Chamada sem LLM (regra, mensagens juntadas) entra com provider 'eva' e
-- model 'none', sem tokens nem custo.
create function public.eva_llm_usage_record(p_usage jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_empresa uuid;
  v_conversation uuid;
  v_in integer;
  v_out integer;
  v_row public.ai_llm_usage;
  v_cap_limit bigint;
  v_today bigint;
  v_alerted integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_usage is null or jsonb_typeof(p_usage)<>'object' then
    raise exception 'llm_usage_invalid_input' using errcode='22023';
  end if;
  v_empresa := nullif(p_usage->>'empresaId','')::uuid;
  if v_empresa is null or not private.eva_patient_plan_flag(v_empresa,'eva.llm_medicao') then
    return jsonb_build_object('recorded',false,'reason','measurement_disabled');
  end if;
  v_conversation := nullif(p_usage->>'conversationId','')::uuid;
  v_in := greatest(coalesce((p_usage->>'inputTokens')::integer,0),0);
  v_out := greatest(coalesce((p_usage->>'outputTokens')::integer,0),0);

  insert into public.ai_llm_usage(empresa_id,agent_id,conversation_id,provider,model,phase,
    prompt_tokens,cached_prompt_tokens,completion_tokens,total_tokens,idempotency_key,
    device_id,job_id,incoming_message_id,latency_ms,outcome,economies)
  values (v_empresa, nullif(p_usage->>'agentId','')::uuid, v_conversation,
    coalesce(left(nullif(p_usage->>'provider',''),32),'eva'),
    coalesce(left(nullif(p_usage->>'model',''),64),'none'),
    coalesce(nullif(p_usage->>'purpose',''),'reply'),
    v_in, least(greatest(coalesce((p_usage->>'cachedInputTokens')::integer,0),0),v_in), v_out, v_in+v_out,
    'eva-llm:'||coalesce(nullif(p_usage->>'jobId',''),'nojob')||':'||gen_random_uuid(),
    nullif(p_usage->>'deviceId','')::uuid, nullif(p_usage->>'jobId','')::uuid,
    nullif(p_usage->>'incomingMessageId','')::uuid, nullif(p_usage->>'latencyMs','')::integer,
    coalesce(nullif(p_usage->>'outcome',''),'ok'),
    coalesce((select array_agg(left(e,40)) from jsonb_array_elements_text(
      case when jsonb_typeof(p_usage->'economies')='array' then p_usage->'economies' else '[]'::jsonb end) e),'{}'))
  returning * into v_row;

  v_cap_limit := nullif(private.eva_llm_flag_config(v_empresa,'eva.llm_teto_tokens')
                        ->>'max_tokens_per_conversation_day','')::bigint;
  if v_conversation is not null and v_cap_limit is not null then
    v_today := private.eva_llm_conversation_tokens_today(v_conversation);
    if v_today>v_cap_limit then
      insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
      values (v_empresa,'ai.conversation',v_conversation,'llm_token_cap_exceeded','WARNING',
        jsonb_build_object('tokensToday',v_today,'cap',v_cap_limit,'externalEffects',false))
      on conflict (empresa_id,entity_type,entity_id,issue_code,status) do nothing;
      get diagnostics v_alerted = row_count;
    end if;
  end if;
  return jsonb_build_object('recorded',true,'id',v_row.id,'estimatedCostUsd',v_row.estimated_cost_usd,
    'capAlertOpened',v_alerted>0);
end; $$;
revoke all on function public.eva_llm_usage_record(jsonb) from public, anon, authenticated;
grant execute on function public.eva_llm_usage_record(jsonb) to service_role;

-- Salva o resumo do cliente (só com eva.llm_memoria_resumida ligada). Não
-- recua: um resumo mais antigo que o salvo é ignorado.
create function public.eva_conversation_memory_save(
  p_empresa_id uuid, p_conversation_id uuid, p_summary text, p_summarized_until timestamptz,
  p_summarized_messages integer
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_conversation_id is null or p_summarized_until is null
     or coalesce(length(btrim(p_summary)),0)=0 then
    raise exception 'conversation_memory_invalid_input' using errcode='22023';
  end if;
  if not exists (select 1 from public.conversations c
                  where c.id=p_conversation_id and c.empresa_id=p_empresa_id) then
    raise exception 'conversation_memory_scope_mismatch' using errcode='42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.llm_memoria_resumida') then
    return jsonb_build_object('saved',false,'reason','memory_disabled');
  end if;
  insert into private.eva_conversation_memory(conversation_id,empresa_id,summary,summarized_until,summarized_messages)
  values (p_conversation_id,p_empresa_id,left(btrim(p_summary),4000),p_summarized_until,greatest(coalesce(p_summarized_messages,0),0))
  on conflict (conversation_id) do update
    set summary=excluded.summary, summarized_until=excluded.summarized_until,
        summarized_messages=excluded.summarized_messages, updated_at=now()
  where private.eva_conversation_memory.summarized_until<excluded.summarized_until;
  get diagnostics v_count = row_count;
  return jsonb_build_object('saved',v_count>0);
end; $$;
revoke all on function public.eva_conversation_memory_save(uuid,uuid,text,timestamptz,integer) from public, anon, authenticated;
grant execute on function public.eva_conversation_memory_save(uuid,uuid,text,timestamptz,integer) to service_role;

-- Leitura do custo para operação/C-Level via service role (painel futuro).
create function public.eva_llm_cost_report(p_empresa_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_from is null or p_to is null or p_to<p_from or p_to-p_from>92 then
    raise exception 'llm_cost_report_invalid_input' using errcode='22023';
  end if;
  return jsonb_build_object(
    'byDay', coalesce((select jsonb_agg(jsonb_build_object('day',x.day,'llmCalls',x.calls,'avoided',x.avoided,
        'inputTokens',x.inp,'cachedInputTokens',x.cached,'outputTokens',x.outp,'estimatedCostUsd',x.cost) order by x.day)
      from (select d.day, sum(d.llm_calls) calls, sum(d.llm_calls_avoided) avoided, sum(d.input_tokens) inp,
                   sum(d.cached_input_tokens) cached, sum(d.output_tokens) outp, sum(d.estimated_cost_usd) cost
              from private.eva_llm_cost_daily d
             where d.empresa_id=p_empresa_id and d.day between p_from and p_to group by d.day) x),'[]'::jsonb),
    'byAgent', coalesce((select jsonb_agg(jsonb_build_object('agentId',x.agent_id,'llmCalls',x.calls,
        'conversations',x.convs,'estimatedCostUsd',x.cost) order by x.cost desc)
      from (select d.agent_id, sum(d.llm_calls) calls, count(distinct d.conversation_id) convs,
                   sum(d.estimated_cost_usd) cost
              from private.eva_llm_cost_daily d
             where d.empresa_id=p_empresa_id and d.day between p_from and p_to group by d.agent_id) x),'[]'::jsonb),
    'topConversations', coalesce((select jsonb_agg(jsonb_build_object('conversationId',x.conversation_id,
        'tokens',x.tokens,'estimatedCostUsd',x.cost) order by x.cost desc)
      from (select d.conversation_id, sum(d.input_tokens+d.output_tokens) tokens, sum(d.estimated_cost_usd) cost
              from private.eva_llm_cost_daily d
             where d.empresa_id=p_empresa_id and d.day between p_from and p_to and d.conversation_id is not null
             group by d.conversation_id order by 3 desc limit 20) x),'[]'::jsonb));
end; $$;
revoke all on function public.eva_llm_cost_report(uuid,date,date) from public, anon, authenticated;
grant execute on function public.eva_llm_cost_report(uuid,date,date) to service_role;

notify pgrst, 'reload schema';
commit;
