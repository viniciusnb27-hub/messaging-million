# Auditoria do banco de produção (23/10/2026)

[← Índice](README.md) · Relacionado: [Bancos de dados](bancos-de-dados.md) · [Reconciliação de migrations](reconciliacao-migrations.md) · [Segurança e LGPD](seguranca-e-lgpd.md)

Para o dono, TI e quem for mexer no banco. Responde quatro perguntas sobre o Supabase de produção `cuzhggjtfamlhdvbzafj`: **está seguro, está rápido, está gastando à toa e como deveria ficar**. A seção 2 traz a lista priorizada. Cada item tem a evidência e a mudança proposta.

Levantamento de 23/10/2026, entre 19h e 20h UTC. Foi **só leitura**: catálogo, `pg_stat_*`, `pg_stat_statements`, conselheiros (advisors), logs das últimas 24 h e o código do repo em `main` (`558579ff`). Nada foi aplicado, implantado ou alterado. **Nenhuma mudança deste documento foi implementada**: o dono quer discutir antes. Não aparecem chaves, senhas ou dados de clientes; segredos são citados só pelo nome da coluna.

Janela das estatísticas: o Postgres está no ar desde 20/08/2026 06:47 UTC, e o `pg_stat_statements` conta desde 11/08/2026. Os números de "chamadas" e "tempo" valem, portanto, para cerca de 64 a 73 dias. Os dados reais ainda são quase só de teste, então os números de volume são pequenos. Os de **frequência** (polling, realtime, invocações) já são os que vão continuar depois do lançamento.

## 1. Resumo em uma página

- **O banco é pequeno e saudável**: 157 MB, 16 de 60 conexões, 100% das leituras saem da memória e a CPU fica quase ociosa. O total de execução é de 10.372 s em ~73 dias, cerca de 142 s por dia. **A máquina MICRO aguenta o lançamento.**
- **Há um incidente agora**: o `asaas-webhook` responde 503 em 13 de 13 chamadas desde 18:08 UTC de hoje. O `asaas-payment-inbox-worker` responde 503 em 73 de 73 desde 18:01 UTC. Antes disso foram 1.268 respostas 200. O Asaas pausa a fila de webhooks depois de 15 falhas seguidas. Causa conhecida, com correção no trem #678 (item C1).
- **Segurança**: o isolamento por empresa está bem montado. Todas as tabelas de `public` e de `academy` têm RLS, e as policies usam `(select auth.uid())`. Toda função SECURITY DEFINER tem `search_path` fixo. Só 2 funções aceitam `anon`, e as duas são de propósito. **Os pontos fracos são três:**
  - tokens de provedor do WhatsApp legíveis pelo navegador em `public.devices`;
  - EXECUTE dado por padrão ao `authenticated` em toda função nova de `public`, hoje 311 funções DEFINER chamáveis por `/rest/v1/rpc`;
  - um papel de login antigo, `academy_app`, sem validade e com policies `USING (true)`.
- **Desempenho**: 57% do tempo do banco vai para duas fontes que não fazem trabalho útil. A primeira é o Realtime `postgres_changes` (31%). A segunda são workers que perguntam "tem trabalho?" a cada 5 s (26%). No mesmo período chegaram só 7 webhooks de WhatsApp em 24 h.
- **Código morto**: 284 das 459 tabelas de `public`, `private` e `academy` (62%) **nunca receberam uma linha**. As 10 filas pgmq da EVA nunca foram usadas. Existem duas Academy (a nativa vazia e o schema `academy`).
- **Economia**: em dinheiro, o banco quase não tem o que cortar. O disco e as invocações estão dentro da cota do plano Pro. O ganho real está em três frentes:
  - cortar cerca de 90% das ~1,06 milhão de invocações por mês;
  - cortar cerca de metade do tempo de CPU;
  - encolher o banco em ~25%, tirando a cópia antiga do Éden e índices nunca usados.

  Isso adia a troca de máquina. O dinheiro de verdade está nos projetos Supabase ociosos (cerca de US$ 50/mês, ver [Bancos de dados](bancos-de-dados.md)).

## 2. Tabela priorizada

Impacto × risco × esforço. Esforço: P = horas, M = 1 a 2 dias, G = semana ou mais. "Mudança" é proposta; nada foi feito.

| #   | Prioridade  | Área        | Achado                                                                                                                                                 | Mudança proposta                                                                  | Esforço |
| --- | ----------- | ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------- | ------- |
| C1  | **Crítico** | Operação    | Webhook e worker do Asaas em 503 desde ~18:00 UTC de hoje                                                                                              | Causa: segredo `EVA_ASAAS_WEBHOOK_CONNECTIONS` (token > 255); fix no trem #678    | P       |
| A1  | **Alto**    | Segurança   | `public.devices` expõe `api_token`, `instance_token`, `admin_token` e `evolution_api_key` ao `authenticated`                                           | REVOKE SELECT dessas colunas; mover os tokens para `private`/Vault                | P–M     |
| A2  | **Alto**    | Segurança   | DEFAULT PRIVILEGES dão EXECUTE ao `authenticated` em toda função nova de `public` (311 DEFINER expostas)                                               | Revogar o padrão; GRANT explícito por função; checagem no CI                      | M       |
| A3  | **Alto**    | Desempenho  | Workers com polling a cada 5 s: 32 mil invocações/dia e 26% do tempo do banco                                                                          | Acordar por evento + intervalo ocioso de 30–60 s com backoff                      | M       |
| A4  | **Alto**    | Desempenho  | Realtime `postgres_changes` em 5 tabelas = 31% do tempo do banco                                                                                       | Trocar por Broadcast do banco em canais privados por empresa/conversa             | M–G     |
| M1  | Médio       | Segurança   | Papel `academy_app` com LOGIN, sem validade, policies `USING (true)` em 41 tabelas; o repo não usa                                                     | Confirmar que a Academy antiga morreu; `NOLOGIN` ou rotacionar com validade       | P       |
| M2  | Médio       | Arquitetura | Duas Academy: `public.eva_academy_*` (6 tabelas, 0 linhas) × schema `academy` (41 tabelas, 198 linhas)                                                 | Eleger `academy` como canônica; arquivar a nativa                                 | M       |
| M3  | Médio       | Arquitetura | 284 tabelas nunca escritas; 10 filas pgmq sem uso; resíduos aiqfome/salvy/erp; backup sem PK                                                           | Inventário "dormente × morto"; mover mortos para schema `archive` (compensatório) | M–G     |
| M4  | Médio       | Economia    | Éden = 76 MB de 157 MB; índice HNSW (23 MB) e FTS (4 MB) nunca usados; cópia Yatta de 2.145 chunks                                                     | Apagar a cópia (decisão do #688); decidir se a busca vetorial fica                | P–M     |
| M5  | Médio       | Economia    | Worker de retenção desligado; telemetria e auditorias sem prazo                                                                                        | Ligar retenção: telemetria 30–90 dias, auditoria financeira/LGPD conforme a lei   | P       |
| M6  | Médio       | Identidade  | CPF em `public.eva_identity_profiles.cpf_digits` (legível pelo `authenticated` dono ou Diretoria) e também no `private.eva_customer_documents` do #593 | Um só lugar para CPF/CNPJ: `private`; a tela recebe só máscara                    | M       |
| M7  | Médio       | Segurança   | 82 tabelas de `private` sem RLS (salário, comissão, `crm_inbound_api_keys`)                                                                            | Ligar RLS sem policy (nega tudo) como segunda barreira                            | P       |
| M8  | Médio       | Desempenho  | Recarga do cache do PostgREST: 940 recargas, ~450 s; 1.402 funções no catálogo                                                                         | Tirar funções internas de `public`; menos NOTIFY de DDL                           | M       |
| B1  | Baixo       | Desempenho  | 228 índices nunca usados (32 MB de 53 MB); 565 FKs sem índice; 1 índice duplicado                                                                      | Esperar 30 dias de tráfego real; depois limpar com base em `idx_scan`             | M       |
| B2  | Baixo       | Desempenho  | `crm_leads` com 15 gatilhos; `messages` com 9 policies e checagem por linha                                                                            | Testar com 60 mil leads na homologação antes de crescer                           | M       |
| B3  | Baixo       | Segurança   | Proteção contra senha vazada desligada; Auth com 10 conexões fixas                                                                                     | Ligar no painel Auth; trocar para percentual                                      | P       |
| B4  | Baixo       | Segurança   | 2 funções INVOKER com `search_path` mutável; bucket público `agent-media` (0 objetos)                                                                  | Fixar `search_path`; tornar o bucket privado se não houver uso público            | P       |
| B5  | Baixo       | Arquitetura | 19 edge functions remotas sem código no repo; 29 do repo (GestorFlow/Pedidos) ainda não implantadas                                                    | Inventário; **não apagar** nada remoto (AGENTS.md)                                | P       |
| I1  | Info        | Capacidade  | MICRO: 157 MB, 16/60 conexões, cache 100%, ~142 s de CPU/dia                                                                                           | Manter no lançamento; subir para Small por gatilho (seção 7)                      | –       |

## 3. Detalhe e evidência

### C1 — Asaas em 503 (incidente em curso)

Evidência (`query_logs`, `function_edge_logs`, últimas 24 h):

| Função                       |  Status | Chamadas | Primeira (UTC) | Última (UTC) |
| ---------------------------- | ------: | -------: | -------------- | ------------ |
| `asaas-payment-inbox-worker` |     200 |    1.268 | 22/10 19:31    | 23/10 18:00  |
| `asaas-payment-inbox-worker` |     503 |       73 | 23/10 18:01    | 23/10 19:26  |
| `asaas-webhook`              |     503 |       13 | 23/10 18:08    | 23/10 19:13  |
| `eva-patient-plan-checkout`  | 503/500 |      3+1 | 23/10 16:17    | 23/10 18:40  |

`list_edge_functions` mostra `asaas-webhook` (v41), `asaas-payment-inbox-worker` (v47), `eva-patient-plan-checkout` e mais três atualizadas às 18:15 UTC. No mesmo intervalo, `postgres_logs` não tem ERROR e o PostgREST não tem resposta ≥ 400 nas RPCs do Asaas. A falha acontece **antes do banco**. No código, o 503 do webhook só sai em dois casos: `webhook_auth_unavailable`, quando `authenticate()` lança erro, ou `webhook_receipt_unavailable` (`supabase/functions/_shared/asaas-webhook-handler.ts:76` e `:103`). O worker devolve 503 em qualquer exceção (`asaas-payment-inbox-worker-handler.ts:78`). **Causa (confirmada pela sessão principal):** às 18:00 UTC o segredo `EVA_ASAAS_WEBHOOK_CONNECTIONS` foi regravado com o token novo do Asaas. O `parseConnections` rejeita esse valor, provavelmente porque o token passa de 255 caracteres. Sem conexão válida, o `authenticate()` falha e as duas funções devolvem 503.

**Por que é crítico**: o próprio handler registra que o Asaas pausa a fila de webhooks da conta depois de 15 falhas seguidas. Já foram 13. A sessão principal foi avisada na hora.

**Mudança (já em andamento)**: a correção está no trem #678. Ela aceita token de até 1.024 caracteres e registra no log o motivo da rejeição. O deploy fica com a sessão principal e com o dono. Depois do deploy, confirmar que o `asaas-webhook` voltou a responder 200 e que a fila do Asaas não ficou pausada; se ficou, reativá-la no painel do Asaas. Lição para o futuro: um teste de contrato que valide o formato do segredo e um alarme para qualquer 503 seguido no webhook.

### A1 — Tokens de provedor legíveis pelo navegador

Evidência: `has_column_privilege('authenticated', 'public.devices', …, 'SELECT')` é verdadeiro para `api_token`, `instance_token`, `admin_token` e `evolution_api_key`. Hoje 2 chips têm `api_token` e 2 têm `instance_token`. A policy `Tenant members select assigned devices` libera a linha para qualquer membro com `private.user_can_access_device(...)`, o que inclui vendedores com acesso ao chip. Ou seja, um vendedor logado consegue ler o token da instância UAZAPI com `supabase.from('devices').select('api_token')`.

As telas não precisam desses campos: `src/pages/DevicesPage.tsx:188` e `src/components/wizard/WizardStep1.tsx:29` pedem colunas explícitas, sem token. Os tokens aparecem só em `src/integrations/supabase/types.ts` (tipos gerados) e nas edge functions (service_role).

**Mudança**: `REVOKE SELECT (api_token, instance_token, admin_token, evolution_api_key) ON public.devices FROM authenticated`, depois de conferir os `select('*')` de `devices` no front. Em seguida, mover os tokens para `private.device_credentials` ou para o Vault, como já foi feito com `agents.llm_api_key` e `agent_clinic_config.api_token`, que o `authenticated` não lê. Por fim, rotacionar os 2 tokens na UAZAPI.

### A2 — EXECUTE por padrão nas funções novas

Evidência (`pg_default_acl`):

```
postgres public f {postgres=X, authenticated=X, service_role=X}
postgres public r {postgres=arwdDxtm, authenticated=arwd, service_role=arwdDxtm}
```

Toda função criada em `public` nasce executável pelo `authenticated`. O `anon` foi bem removido. O conselheiro conta **311 funções SECURITY DEFINER** chamáveis por `/rest/v1/rpc/...` (`authenticated_security_definer_function_executable`). Das 637 DEFINER em `public`, 326 já tiveram o EXECUTE revogado, então a equipe faz isso à mão, migration a migration.

Fiz uma amostra: procurei as 311 funções cujo corpo não cita `auth.uid`, `_actor`, `has_role`, `_can_` e afins. Sobraram 27. Todas delegam a uma função de `private` que checa acesso, como `crm_get_lead_timeline` → `private.crm_has_empresa_access`, `eva_revenda_*` → `eva_revenda_resolve_unit` (`auth.uid()` + escopo) e `eva_patient_*` → `eva_patient_contract_holder`. Também há stubs que só lançam erro ou devolvem `false`. **Não achei RPC aberta sem checagem.** O risco é de processo: basta esquecer o REVOKE numa migration nova.

**Mudança**:

1. `ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM authenticated, PUBLIC;`
2. Cada RPC de tela ganha `GRANT EXECUTE ... TO authenticated` explícito na própria migration.
3. Um teste pgTAP ou do CI falha quando aparece uma função DEFINER em `public` executável por `authenticated` fora de uma lista aprovada.

O mesmo vale para tabelas: o padrão `authenticated=arwd` em `public.r` faz toda tabela nova nascer gravável, e só a RLS segura.

### A3 — Polling a cada 5 s

Evidência:

- `scripts/eva-scheduler.mjs:3`: `DEFAULT_INTERVAL_MS = 5_000`, usado por `process-message-worker` e `voice-transcription-worker`. Este último está sempre ligado, por comentário no código. O e-mail também usa 5 s quando estiver ligado.
- Edge logs de 24 h: `process-message-worker` com 16.201 chamadas e `voice-transcription-worker` com 16.192, cerca de uma a cada 5,3 s cada. Já `uazapi-webhook`, o trabalho real que chega, teve **7 chamadas**.
- `pg_stat_statements`:
  - `claim_agent_message_jobs`: 1,16 milhão de chamadas e 2.703 s, **26%** de todo o tempo do banco; a média da variante principal é 2,8 ms.
  - `eva_voice_claim_durable_uazapi_jobs`: 909 mil chamadas, 199 s.
  - Os gates `eva_enforce_portal_data_api` e `eva_enforce_patient_data_api` rodam em toda requisição PostgREST: 2,5 milhões de chamadas, ~860 s (8%).
- `pg_stat_user_tables`:
  - `agent_message_jobs`: 25 milhões de leituras por índice e 58 milhões de linhas lidas em seq scan, com 2.384 linhas.
  - `private.eva_voice_transcription_jobs`: 841 mil seq scans para 56 linhas. O claim usa `OR` entre dois estados e não aproveita o índice parcial `..._due_idx`.
  - `private.eva_whatsapp_agent_reply_scopes`: 2,2 milhões de seq scans para 18 linhas.

**Mudança**:

1. O `uazapi-webhook` e quem enfileira jobs acordam o worker na hora, por chamada direta ou por `pg_notify` lido pelo `eva-queue`.
2. O scheduler fica só como rede de segurança: 30–60 s quando ocioso, com backoff exponencial depois de N respostas IDLE seguidas.
3. O claim de voz vira duas consultas, uma por estado, cada uma no seu índice parcial.

Ganho estimado: cerca de −90% das invocações (~970 mil por mês a menos) e −20 a −25% do tempo de CPU do banco, sem mudar a latência de resposta.

### A4 — Realtime `postgres_changes`

Evidência:

- A publicação `supabase_realtime` tem `blast_campaigns`, `blast_contacts`, `conversations`, `crm_leads` e `messages`. Ela é assinada em 5 telas: `InboxPage`, `CrmPage`, `BlastDetailPage`, `ConversationTab` e `useEvaLiveMap`.
- A consulta de WAL do Realtime (`realtime.list_changes`) teve 403.190 chamadas e 3.232 s, **31%** do tempo total do banco. É a maior consumidora sozinha.
- Em `postgres_changes`, cada mudança é reavaliada contra a RLS de cada assinante. `messages` tem 9 policies, e uma delas chama `private.can_access_crm_conversation` por linha. O custo cresce com assinantes × mudanças.

**Mudança**: migrar para **Broadcast a partir do banco**. Um gatilho chama `realtime.broadcast_changes` em canais privados `empresa:<id>` ou `conversa:<id>`, com autorização em `realtime.messages`. A ordem sugerida é `messages`/`conversations` primeiro, que são as telas de atendimento. Depois, tirar `crm_leads`, `blast_*` e `blast_contacts` da publicação e trocar por refetch sob demanda.

### M1 — Papel `academy_app`

Evidência: `rolcanlogin = true`, `rolvaliduntil = null` e não herda outros papéis. Tem SELECT, INSERT, UPDATE e DELETE em `academy` e 41 policies `academy_app_full_access` ou `academy_app_manage` com `USING (true) WITH CHECK (true)`. `grep` no repo não acha `academy_app` em `src`, `supabase/functions` nem `workers`. Tudo indica que é resto da Academy separada, de antes da unificação. O `cli_login_postgres` expira hoje (23/10 18:20 UTC) e é temporário do CLI, sem ação.

**Mudança**: confirmar com o dono que a Academy antiga foi desligada. Depois, `ALTER ROLE academy_app NOLOGIN` (compensatório e reversível) e, mais tarde, remover as policies `academy_app_*`. Se ela ainda for usada, rotacionar a senha e pôr `VALID UNTIL`.

### M2 — Duas Academy

- `public.eva_academy_*`: 6 tabelas (courses, modules, lessons, enrollments, lesson*progress, certifications), **0 linhas**. Existem RPCs `eva_academy*\*`DEFINER expostas ao`authenticated`.
- Schema `academy`: 41 tabelas, 198 linhas (9 módulos, 37 aulas, 40 questões, jogo de negociação etc.), 14 tabelas vazias, 33 índices nunca usados e as regras de liberação de lead (`eva_lead_release_*`) ligadas aos gatilhos `yy_eva_academy_lead_release_*` em `crm_leads`.

**Mudança**: `academy` é a canônica, porque tem conteúdo e gatilhos vivos. Os passos são revogar EXECUTE das RPCs `eva_academy_*` nativas sem uso, marcá-las como obsoletas e, depois da reconciliação de migrations, arquivar as 6 tabelas.

### M3 — Tabelas e filas sem uso

| Schema    | Tabelas | Nunca escritas | Vazias hoje | Tamanho das vazias |
| --------- | ------: | -------------: | ----------: | -----------------: |
| `public`  |     206 |            132 |         132 |             5,9 MB |
| `private` |     212 |            138 |         138 |             4,6 MB |
| `academy` |      41 |             14 |          14 |             0,4 MB |

Boa parte é **dormente, não morta**: financeiro, RH, comissões e franquias foram construídos antes do uso real e vão encher com o lançamento. Candidatos a morto, a confirmar com o dono:

- Filas pgmq `eva_inbound`, `eva_outbound_priority`, `eva_outbound_b2b`, `eva_outbound_mei`, `eva_ai`, `eva_followup`, `eva_reconcile` e três DLQs, todas criadas em 08/08 com **0 mensagens desde sempre**. A fila real é a tabela `agent_message_jobs`. Só `eden_embeddings` foi usada (7.763 mensagens, todas arquivadas; o arquivo ocupa 1,8 MB).
- `private.aiqfome_*` (9 tabelas, 0 linhas), referenciadas só em handlers e scripts.
- `private.eva_salvy_*` e `public.salvy_*` (13 tabelas, 2 linhas), com o provedor ligado por flag.
- `public.erp_company_adapters`, `erp_integration_outbox` e `erp_webhook_events` (0 linhas), do ERP legado.
- `private.eva_piloto_agente4_backup` (1 linha, sem PK): backup pontual.

**Mudança**: mover os mortos confirmados para um schema `archive`, sem USAGE para ninguém, com migration compensatória. **Nada de DROP** antes da reconciliação de migrations (AGENTS.md). Para as filas pgmq: escolher **um** padrão de fila (seção 6) e arquivar as outras.

### M4 — Éden ocupa metade do banco

`public.fruto_knowledge_chunks` ocupa 76 MB: 11 MB de dados, 36 MB de TOAST (os vetores) e 29 MB de índices. São 7.757 chunks.

- `fruto_knowledge_chunks_embedding_hnsw_idx`: 23 MB, **0 scans**.
- `fruto_knowledge_chunks_fts_idx`: 4,2 MB, **0 scans**.
- 2.145 chunks e 221 documentos são a cópia da Yatta Tecnologia, de 21/08, iguais aos da MobiMedical (nota "limpeza-empresas", #688).

**Mudança**: apagar a cópia Yatta pelo plano do #688 (cerca de 28% dos chunks). Se a busca do Éden não usa vetor nem FTS (0 scans em 64 dias), apagar os dois índices também. Ganho: cerca de 40 MB, ~25% do banco, e menos RAM disputada no MICRO.

### M5 — Retenção desligada

O `data-retention-worker` existe (`supabase/functions/data-retention-worker`, scheduler `EVA_DATA_RETENTION_ENABLED`), mas não teve nenhuma invocação em 24 h, então está desligado. As tabelas que crescem sem prazo são `eva_telemetry_events` (8.789 linhas), `eva_telemetry_spans` (4.604), `eva_telemetry_traces` (2.315), `private.eva_crm_lead_materialization_events` (2.253) e `eva_eden_sync_runs` (829). As partições de `realtime.messages` já rodam sozinhas, uma por dia.

**Mudança**: ligar a retenção com prazos por tipo. A telemetria fica 30 dias, ou 90 com agregação diária. Os logs técnicos ficam 90 dias. A auditoria financeira e a de LGPD seguem o prazo legal e nunca são apagadas pelo worker.

### M6 — Onde mora o CPF

- `public.eva_identity_profiles.cpf_digits`: 11 linhas preenchidas. O `authenticated` lê as colunas, e a policy libera o próprio usuário ou `crm_can_view_all_accounts()`.
- `public.eva_auth_identities.cpf_digits`: o `authenticated` não lê, o que é correto.
- O desenho de identidade única (#593) põe CPF e CNPJ em `private.eva_customer_documents`, sem acesso do navegador.

**Mudança**: um só lugar para documento de pessoa, `private`. As telas recebem só a versão mascarada (`***.***.123-**`) por RPC. Isso fecha a LGPD e evita três cópias do CPF divergindo. O mesmo raciocínio vale para dados de saúde e óbito do GestorFlow quando o schema `gestor` chegar.

### M7 — `private` sem RLS

São 82 tabelas de `private` com RLS desligada, entre elas `eva_hr_salary_versions`, `eva_hr_payroll_items`, `eva_sales_commission_*`, `eva_finance_*` e `crm_inbound_api_keys`. Hoje estão protegidas porque só o `service_role` tem USAGE em `private`. Se alguém der `GRANT USAGE ON SCHEMA private` por engano, essas tabelas ficam abertas.

**Mudança**: `ENABLE ROW LEVEL SECURITY` sem policy (nega tudo para quem não é dono), como segunda barreira. As funções DEFINER, donas das tabelas, continuam funcionando. As outras 130 tabelas de `private` já fazem assim: é o conselheiro `rls_enabled_no_policy`, com 127 casos.

### M8 — Recarga do schema do PostgREST

O papel `authenticator` rodou as consultas de introspecção 940 vezes: `pg_timezone_names` (262 s), tipos (114 s + 42 s) e relações (30 s), cerca de 450 s ao todo. Cada migration e cada `NOTIFY pgrst` recarrega um catálogo com **1.402 funções e 529 tabelas**. Quanto mais funções internas ficarem em `public`, mais lenta e cara é cada recarga. Ela também segura as requisições por ~0,5 a 3 s.

**Mudança**: o padrão de RPC da seção 6, com a lógica em `private` e a fachada fina em `public`. Lotes de migration com um único reload no final.

### B1 — Índices

- 1.288 índices em `public`, `private` e `academy`, somando 53 MB. Há 228 nunca usados (32 MB): 150 em `public`, 45 em `private` e 33 em `academy`. A maioria está em tabelas vazias ou quase vazias, então "nunca usado" ainda não quer dizer inútil.
- 565 FKs sem índice de cobertura (307 em `private`, 255 em `public`). Nas tabelas quentes isso não pesa hoje, porque `messages`, `conversations` e `agent_message_jobs` usam índice em mais de 99% das leituras.
- 1 duplicado real: `message_delivery_outbox_idempotency_prefix_idx` = `idx_message_delivery_outbox_idempotency_key` (224 kB).
- O catálogo em tabelas minúsculas recebe muito seq scan (`agents` com 3 milhões de seq scans para 1 linha; `profiles` com 735 mil; `user_roles` com 296 mil). Para tabelas tão pequenas isso é o plano certo e não precisa de mudança.

**Mudança**: apagar o duplicado. Revisar o resto **depois de 30 dias de tráfego real** do lançamento: índice com `idx_scan = 0` em tabela com mais de 10 mil linhas sai, e FK em tabela com mais de 10 mil linhas e DELETE ou JOIN frequente ganha índice.

### B2 — Gatilhos e policies em tabelas quentes

- `crm_leads` tem 15 gatilhos: auditoria, atribuição de vendedor online, herança de campanha, handoff, consentimento, arquivo MobiMedical, identidades, revenda, liberação da Academy (2) e outros. Cada INSERT ou UPDATE de lead roda todos. Hoje são 2.187 updates para 20 leads.
- `eva_finance_contracts` tem 9; `blast_campaigns` e `blast_contacts` têm 7 cada.
- `messages` tem 9 policies, e a checagem por linha chama `private.can_access_crm_conversation(uid, conversation_id)`. O conselheiro aponta 67 tabelas com policies permissivas múltiplas para a mesma ação.

**Mudança**: antes de importar base grande, como o banco de leads, medir na homologação com 60 mil leads e 500 mil mensagens. Fundir policies permissivas na mesma ação quando a tabela for tocada.

### B3, B4, B5 — Itens pequenos

- **B3**: `auth_leaked_password_protection` desligado. O Auth está com 10 conexões fixas (`auth_db_connections_absolute`). Os dois se resolvem no painel.
- **B4**: `private.eva_automind_error_code` e `private.eva_warmup_ramp` são INVOKER com `search_path` mutável. O bucket `agent-media` é público, tem limite de 10 MB e 0 objetos. O `eva-voice-library` é privado.
- **B5**: são 132 edge functions remotas para 142 pastas no repo.
  - Remotas sem código no repo (19): `bridge-sync-user`, `cofre-*` (5), `clinic-sso`, `academy-sso`, `tenant-users`, `mobi-outbound-readiness`, `uazapi-live-status`, `evolution-live-status`, `salvy-*` (3), `asaas-gateway`, `chip-warmup-command`, `eva-voice-library-test-dispatch` e `dev-portal-authorize`.
  - No repo e ainda não implantadas (29): `gestor-*` (27), `pedidos-order-core` e `eva-event-inbox-worker`. Os schemas `gestor`, `pedidos` e `pedidos_private` **ainda não existem em produção**.
  - 39 funções têm `verify_jwt = false`, o normal para webhooks.
  - **Não apagar nada remoto** (AGENTS.md): fazer o inventário e, para cada uma, decidir entre trazer para o repo e desligar por flag.

## 4. Segurança: o que está bem

Isto é para registro, para não refazer:

- Nenhuma tabela de `public` ou `academy` sem RLS. `private` e `academy` não têm USAGE para `anon` nem `authenticated`.
- **Nenhuma** função SECURITY DEFINER sem `search_path` fixo. Ao todo são 1.044 DEFINER: 637 em `public`, 396 em `private` e 8 em `academy`.
- O conselheiro não acusou `auth_rls_initplan`: as policies usam `(select auth.uid())`. Nenhuma função VOLATILE aparece em policy.
- O `anon` executa só 2 funções de `public`: `eva_patient_auth_session_gate` e `eva_enforce_patient_data_api`, ambas gates do portal, de propósito. O `anon` não tem GRANT em tabela de `public`.
- O `authenticator` tem `statement_timeout = 8s`, `lock_timeout = 8s`, `safeupdate` e `pgrst.db_pre_request = public.eva_enforce_patient_data_api`.
- Extensões enxutas: `pg_stat_statements`, `pgcrypto`, `uuid-ossp`, `vector`, `pgmq` e `supabase_vault`. Não há `pg_cron` nem `pg_net`: o agendamento mora no `eva-scheduler` da VPS.
- Segredos de agente (`agents.llm_api_key`, `agent_clinic_config.api_token`) já estão fora do alcance do `authenticated`. Falta fazer o mesmo com `devices` (A1).

## 5. Economia

| Recurso                     | Hoje                                                    | Depois das mudanças           | Efeito em dinheiro                                                                 |
| --------------------------- | ------------------------------------------------------- | ----------------------------- | ---------------------------------------------------------------------------------- |
| Invocações de edge function | ~35 mil/dia ≈ 1,06 milhão/mês (97% ociosas)             | ~100–150 mil/mês (A3)         | Hoje dentro da cota Pro de 2 milhões; evita excedente quando o volume real crescer |
| Tempo de CPU do banco       | ~142 s/dia; 57% em realtime + polling                   | ~60–70 s/dia (A3 + A4)        | Adia a troca MICRO → Small                                                         |
| Tamanho do banco            | 157 MB                                                  | ~115 MB (M4 + B1 + M3)        | Disco dentro dos 8 GB do plano; backups e restauração mais rápidos                 |
| Projetos Supabase ociosos   | ~US$ 50/mês (doc [Bancos de dados](bancos-de-dados.md)) | US$ 0 se pausados ou fechados | **É aqui que está o dinheiro**                                                     |

Os preços são da tabela pública do Supabase e precisam ser **conferidos no painel de cobrança** antes de decidir. O excedente de invocações é de cerca de US$ 2 por milhão, e o MICRO → Small é de cerca de US$ 10 → 15/mês.

## 6. Como deveria ficar (recomendação)

### 6.1 Schemas por produto

| Schema                        | Conteúdo                                                                               | Quem acessa                                           |
| ----------------------------- | -------------------------------------------------------------------------------------- | ----------------------------------------------------- |
| `public`                      | Só fachada para o navegador: views `security_invoker` e RPCs finas com GRANT explícito | `authenticated` (e `anon` só nos gates do portal)     |
| `private`                     | Núcleo EVA: CRM, WhatsApp, financeiro, identidade, flags, auditoria                    | Funções DEFINER e `service_role`                      |
| `academy`                     | Academy (canônica, M2)                                                                 | Via RPC de `public`; sem papel de login próprio (M1)  |
| `gestor` / `gestor_private`   | GestorFlow (Celomar, Luto/Cruzeiro Life), quando chegar no trem                        | Igual: fachada em `public` ou edge function           |
| `pedidos` / `pedidos_private` | MobiPedidos                                                                            | Igual                                                 |
| `archive`                     | Tabelas mortas confirmadas (M3), sem USAGE                                             | Ninguém; DROP só depois de 90 dias e da reconciliação |

Como `gestor` e `pedidos` ainda não estão em produção, eles podem **nascer certos**:

- default privileges sem EXECUTE ou GRANT para `authenticated`;
- RLS ligada em tudo;
- dados de saúde, óbito e CPF só em `*_private`;
- nada exposto pelo PostgREST além da fachada.

### 6.2 Tenancy

- Toda tabela de negócio tem `empresa_id NOT NULL`. Uma função única, `private.crm_has_empresa_access(empresa_id)` ou `private.eva_product_tenant_can(...)` do #595, STABLE e chamada como `(select ...)`, decide o acesso. Para cada produto e cliente, `private.eva_product_tenants` (#595) liga produto, operadora e empresa cliente.
- As policies RESTRICTIVE de isolamento (`crm_tenant_isolation`, `eva_patient_auth_lock`) continuam como estão. Elas já são o padrão certo.
- **Empresa ativa no servidor** (#603), em vez de `p_empresa_id` vindo do navegador em toda RPC.

### 6.3 Padrão de RPC

```sql
-- public: fachada fina, INVOKER, GRANT explícito
create function public.crm_x(p uuid) returns ... language sql security invoker
  set search_path = '' as $$ select * from private.crm_x(p) $$;
revoke all on function public.crm_x(uuid) from public;
grant execute on function public.crm_x(uuid) to authenticated;

-- private: lógica, DEFINER, checa o ator logo na primeira linha
create function private.crm_x(p uuid) ... security definer set search_path = '' as $$
begin
  if not private.crm_has_empresa_access(...) then raise exception ... using errcode = '42501'; end if;
  ...
end $$;
```

O CI falha quando aparece DEFINER em `public` executável por `authenticated` fora da lista aprovada (A2).

### 6.4 Filas e workers

- **Um** mecanismo de fila. O que já funciona é a tabela de jobs com `FOR UPDATE SKIP LOCKED` (`agent_message_jobs`, `eva_voice_transcription_jobs`, `message_delivery_outbox`). A recomendação é padronizar nele e arquivar as 10 filas pgmq que nunca foram usadas. Se o dono preferir pgmq, migrar tudo para lá. Os dois juntos não.
- O worker é acordado por evento. O scheduler serve só como varredura de segurança, com backoff (A3).
- Os efeitos externos (WhatsApp, e-mail, ERP, Salvy, cobrança) continuam atrás de flag, como manda o AGENTS.md.

### 6.5 Retenção

Uma tabela `private.eva_retention_policies (table, column, days, mode: delete|aggregate|never)` lida pelo `data-retention-worker`, que roda uma vez por dia. Auditoria financeira, LGPD e consentimento ficam em `never` ou no prazo legal.

### 6.6 Identidade e cliente único

O cliente é `crm_leads` mais `crm_lead_identities` (telefone canônico) e `private.eva_customer_documents` (CPF/CNPJ), como no #593. O login é `auth.users` → `profiles` / `eva_client_auth_links`. Proposta: aposentar o CPF em `public.eva_identity_profiles` (M6), para que exista um único caminho de "quem é este cliente" para todos os produtos.

## 7. Capacidade (MICRO)

| Métrica                      | Valor                                    | Limite MICRO               |
| ---------------------------- | ---------------------------------------- | -------------------------- |
| Tamanho                      | 157 MB                                   | disco de 8 GB              |
| `shared_buffers` / cache hit | 256 MB / 100%                            | 1 GB de RAM                |
| Conexões                     | 16                                       | 60 diretas                 |
| Tempo de execução            | ~142 s/dia (~0,2% de 1 vCPU, na média)   | 2 vCPU compartilhadas      |
| Pior consulta de app (máx.)  | 7,2 s (`claim_agent_message_jobs`, pico) | `statement_timeout` de 8 s |

**Veredito**: o MICRO aguenta o lançamento de segunda (26/10). Subir para Small quando **qualquer** destes gatilhos aparecer: conexões acima de 40 em pico; cache hit abaixo de 99%; CPU acima de 60% por 15 min no painel; banco acima de 1 GB. A3 e A4 adiam esses gatilhos. Mais importante que a máquina é a **proteção**: ligar PITR antes de entrarem dados reais de pagamento (ver [Bancos de dados](bancos-de-dados.md), seção 7).

## 8. Como refazer as medições

Todas as consultas são só leitura e rodam pelo MCP do Supabase (`execute_sql`, `get_advisors`, `query_logs`, `list_edge_functions`):

- Tamanho por schema: `pg_total_relation_size` agrupado por `pg_namespace`.
- Tabelas: `pg_stat_user_tables` (`n_live_tup`, `n_tup_ins/upd/del`, `seq_scan`, `seq_tup_read`, `idx_scan`).
- Consultas: `extensions.pg_stat_statements` ordenado por `total_exec_time`, com `pg_stat_statements_info.stats_reset`.
- Grants: `pg_default_acl`, `has_function_privilege`, `has_column_privilege`, `information_schema.role_table_grants`.
- DEFINER sem checagem: `pg_proc` com `prosecdef` e `has_function_privilege('authenticated', oid, 'EXECUTE')`, filtrando `prosrc` sem `auth.uid` ou helpers de acesso.
- Invocações: `query_logs` em `function_edge_logs`, agrupado pelo nome extraído de `request.url` e por `response.status_code`.
