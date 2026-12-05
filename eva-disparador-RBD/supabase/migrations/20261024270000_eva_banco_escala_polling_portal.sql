-- Banco pronto para muitas vidas: polling da fila de respostas e índices do portal.
--
-- Medido em produção (só leitura, pg_stat_statements desde 31/08):
--   * claim_agent_message_jobs: 902 mil chamadas x 2,78 ms = 23,8% do tempo do banco. O
--     agendador chama a cada 5 s e quase sempre não há job. Um EXPLAIN ANALYZE da
--     consulta da fila com a fila vazia dá 0,3 ms de execução e ~6 ms de planejamento:
--     o custo é planejar a consulta grande (12 tabelas, escopo, supressão) a cada chamada.
--   * Portal do paciente: as RPCs são sobretudo funções aninhadas sobre tabelas pequenas;
--     os planos usam índice. Três buscas por coluna ainda não tinham índice e passam a
--     ser varredura quando as tabelas crescerem com os pacientes (abaixo).
--
-- 1. claim_agent_message_jobs sai cedo quando não há o que reservar. Antes da consulta
--    grande, uma consulta pequena (índices parciais de "vencido" e "processing") verifica
--    se existe algum job vencido ou abandonado com escopo de resposta ativo e dentro da
--    validade para o mesmo agente. Isso é condição necessária da consulta grande (ela exige
--    o mesmo estado do job e um escopo do mesmo agente, ativo, iniciado e não vencido), então
--    o resultado não muda: só deixa de planejar a consulta grande quando ela devolveria
--    zero linhas. Também cobre jobs presos de um agente sem escopo (antes eles faziam a
--    consulta grande rodar a cada 5 s). Se uma migration futura relaxar a validade do
--    escopo na consulta grande, relaxe também esta checagem.
--    Como em 20261023130300_eva_roteador_de_chips, a função é alterada a partir da
--    definição do banco (pg_get_functiondef); se o trecho esperado não existir, a
--    migration para com erro.
--
-- 2. Índices aditivos para o portal (criados só se tabela e colunas existirem):
--    * private.eva_patient_self_registration_consents(user_id) where completed_at is not
--      null: private.eva_patient_auth_scoped busca o consentimento por user_id e a tabela
--      só tinha índice em challenge_id (uma linha por cadastro feito no portal).
--    * public.crm_empresa_members(user_id): eva_patient_auth_eligible,
--      eva_patient_plan_actor e eva_patient_principal_scope perguntam "este usuário é
--      membro de alguma empresa?" sem filtrar active; o índice existente
--      (user_id, empresa_id) where active não serve para isso.
--    * public.eva_client_auth_links(client_id): eva_patient_plan_scope verifica se o lead já
--      tem vínculo de login só por client_id; o índice existente começa por empresa_id.
--
-- Não muda regra de negócio, RLS, GRANT, flag, provedor nem Edge Function. As tabelas são
-- pequenas hoje: o build não concorrente leva milissegundos dentro da transação.

begin;

do $$
declare
  v_function regprocedure := 'public.claim_agent_message_jobs(integer,uuid)'::regprocedure;
  v_definition text := pg_get_functiondef(v_function);
  v_pattern text := 'raise exception ''Invalid claim limit'';\s*end if;';
  v_count integer := regexp_count(v_definition, v_pattern);
begin
  if v_count <> 1 then
    raise exception 'eva_banco_escala_polling_portal: % expected 1 match of %, found %',
      v_function, v_pattern, v_count;
  end if;
  if position('eva_claim_idle_exit' in v_definition) > 0 then
    raise exception 'eva_banco_escala_polling_portal: % already has the idle exit', v_function;
  end if;
  execute regexp_replace(v_definition, v_pattern,
    'raise exception ''Invalid claim limit'';
  end if;
  -- eva_claim_idle_exit: sem job vencido ou abandonado com escopo ativo do mesmo agente,
  -- a consulta abaixo devolveria zero linhas; sai sem planejá-la.
  if not exists (
    select 1 from public.agent_message_jobs job
    where ((job.status in (''pending'', ''failed'') and job.attempt_count < 5 and job.next_attempt_at <= now())
      or (job.status = ''processing'' and job.claimed_at < now() - interval ''10 minutes''))
      and exists (select 1 from private.eva_whatsapp_agent_reply_scopes scope
        where scope.agent_id = job.agent_id and scope.active
          and scope.starts_at <= now() and scope.expires_at > now())
  ) then
    return;
  end if;');
end $$;

revoke all on function public.claim_agent_message_jobs(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_agent_message_jobs(integer, uuid) to service_role;

create function pg_temp.eva_escala_index(
  p_table text,
  p_name text,
  p_columns text[],
  p_definition text
) returns void language plpgsql set search_path = '' as $$
begin
  if to_regclass(p_table) is null then
    raise notice 'escala index % skipped: % does not exist', p_name, p_table;
    return;
  end if;
  if exists (
    select 1 from unnest(p_columns) c(name)
    where not exists (
      select 1 from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(p_table) and a.attname = c.name and a.attnum > 0 and not a.attisdropped
    )
  ) then
    raise notice 'escala index % skipped: missing column on %', p_name, p_table;
    return;
  end if;
  execute format('create index if not exists %I on %s %s', p_name, p_table, p_definition);
end;
$$;

select pg_temp.eva_escala_index('private.eva_patient_self_registration_consents',
  'eva_patient_self_registration_consents_user_idx',
  array['user_id','completed_at'], '(user_id) where completed_at is not null');
select pg_temp.eva_escala_index('public.crm_empresa_members', 'crm_empresa_members_any_user_idx',
  array['user_id'], '(user_id)');
select pg_temp.eva_escala_index('public.eva_client_auth_links', 'eva_client_auth_links_client_idx',
  array['client_id'], '(client_id)');

notify pgrst, 'reload schema';
commit;
