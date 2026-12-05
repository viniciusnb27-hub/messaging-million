# Banco da Eva: inventário e plano de limpeza

Levantamento de 25/10/2026, **só leitura** (MCP do Supabase, `cuzhggjtfamlhdvbzafj`). Nada foi removido, aplicado ou desligado. A remoção é a etapa 2, depois dos trens de hoje e com aprovação do dono. Base: auditoria do #705 (23/10), refeita onde mudou. Postgres no ar desde 20/08; `pg_stat_statements` desde 11/08.

## 1. O que o banco tem hoje

| Item                                     | Número (25/10)                                                  | Observação                                                                               |
| ---------------------------------------- | --------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| Migrations gravadas em produção          | 702 (a maior: `20261026190700`)                                 |                                                                                          |
| Tabelas nunca escritas                   | **305 de 528** (academy 14/41, private 165/274, public 126/213) | 11 MB no total. Subiu de 284 (23/10) porque o catálogo cresceu                           |
| Filas pgmq                               | 11, **10 sem uso**                                              | `eden_embeddings` foi usada (7.763); `eva_reconcile` teve 2 mensagens; as outras 9 têm 0 |
| Funções DEFINER em `public`              | 759, **375 chamáveis pelo `authenticated`**                     | era 311 em 23/10                                                                         |
| Tabelas sem RLS (public/academy/private) | 0                                                               |                                                                                          |
| Tabelas com RLS e sem policy             | 222                                                             | negação total, em geral em `private`                                                     |
| Índices duplicados                       | **0**                                                           | o #558 já está em produção (`20261020200000`); os 8 pares sumiram                        |
| Flags em `eva_feature_flag_defaults`     | 58                                                              | 3 ligadas por padrão (`live_map`, `patient_plan_withdrawal_period`, `telemetry.tracing`) |
| Realtime `postgres_changes`              | 5 tabelas                                                       | 29,6% do tempo do banco                                                                  |
| Polling de claim/worker                  | 5 s                                                             | ver seção 6                                                                              |

A lista nominal das 305 tabelas está na consulta da seção 8 (rode de novo; a lista muda).

## 2. Tabelas nunca escritas (305)

"Nunca escrita" não é "morta". Separe em quatro grupos antes de qualquer remoção:

- **Dormente (vai encher no lançamento).** Financeiro (`eva_finance_*`, `eva_billing_*`), RH (`eva_hr_*`), comissão (`eva_sales_commission_*`, `eva_franchise_*`), metas, portal do paciente (`eva_patient_*`), Cofre, e-mail, relatórios. Fica.
- **Dormente por flag desligada.** Salvy (`eva_salvy_*`, `salvy_*`), chips (`eva_chip_*`, `eva_warmup_*`), régua (`eva_billing_dunning_*`), follow-up (`eva_followup_touches`), voz. Fica até a flag ser ligada ou descartada.
- **Candidata a morta** (confirmar com o dono): `private.aiqfome_*` (9 tabelas), `public.erp_company_adapters`, `erp_integration_outbox`, `erp_webhook_events`, `crm_erp_*` (ERP legado), `private.sg_*` (Super Gestor, 11 tabelas, ver se o produto segue), `private.production_remediation_snapshot_20260713` e `eva_piloto_agente4_backup` (cópias pontuais), `public.wallet_entries`/`account_wallets` (possível duplicata de `eva_finance_wallet_entries`), `pipeline_*`, `seller_*` (possivelmente substituídas pela distribuição nova), `eva_workflows*`, `eva_orchestrator_shadow_traces`.
- **Sem decisão de produto:** `private.central_cpf_auth_links` (criada fora de qualquer migration; precisa de decisão antes de entrar em arquivo).

## 3. Filas pgmq sem uso

Nove filas com 0 mensagens desde 08/08: `eva_ai`, `eva_followup`, `eva_inbound`, `eva_outbound_b2b`, `eva_outbound_mei`, `eva_outbound_priority`, `eva_dlq_ai`, `eva_dlq_inbound`, `eva_dlq_outbound`. `eva_reconcile` teve 2 mensagens. A fila real é a tabela de jobs (`agent_message_jobs`, `message_delivery_outbox`, `eva_voice_transcription_jobs`) com `FOR UPDATE SKIP LOCKED`.

**Proposta:** um só padrão de fila (tabela de jobs). Arquivar as 10 filas pgmq (`pgmq.archive`/`drop_queue` só na etapa 2). `eden_embeddings` fica enquanto o Éden usar. Antes: `grep` por `pgmq.send` no repo e em `private.eva_queue_registry` (0 linhas hoje).

## 4. As duas Academy

- `public.eva_academy_*`: 6 tabelas, 0 linhas, mais RPCs `eva_academy_*` expostas.
- Schema `academy`: 41 tabelas, 14 vazias, conteúdo real (9 módulos, 37 aulas, 40 questões, jogo de negociação) e os gatilhos `yy_eva_academy_lead_release_*` em `crm_leads`. Papel `academy_app` com LOGIN (validade até 22/11 pelo `20261023180000`).
- Também existe `private.eva_academy_content_revisions` (0 linhas).

**Proposta:** `academy` é a canônica. Etapa 2a: revogar EXECUTE das RPCs `eva_academy_*` nativas. Etapa 2b: mover as 6 tabelas nativas para o schema `archive` (sem USAGE). Só confirmar com o dono que ninguém usa a Academy nativa na UI (`git grep eva_academy_ src` antes).

## 5. Índices duplicados e não usados

- Duplicados idênticos: **0** hoje (#558 aplicado). O #558 continua aberto no GitHub com a migration já em produção; fechar sem mesclar, ou mesclar só se o arquivo ainda não estiver na main (`20261020200000` está).
- `message_delivery_outbox_idempotency_prefix_idx` **não** é duplicata: usa `text_pattern_ops` (busca por prefixo), o outro é único. Não apagar.
- Não usados (`idx_scan = 0`): 228 em 23/10, a maioria em tabela vazia. Esperar 30 dias de tráfego real após o lançamento; só então apagar os de tabelas com mais de 10 mil linhas. 565 FKs sem índice: o #578 (Super Gestor) cobriu 399; revisar as demais depois.

## 6. Polling de 5 s e Realtime (57% do tempo do banco)

| Fonte                                                                                                       | Tempo                                                                                                                                       | Evidência                                                                                                     |
| ----------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| Realtime `postgres_changes` (`realtime.list_changes`)                                                       | 29,6% (3.246 s, 404 mil chamadas)                                                                                                           | publicação `supabase_realtime`: `conversations`, `messages`, `blast_campaigns`, `blast_contacts`, `crm_leads` |
| Chamadas RPC do PostgREST (maior variante, provavelmente o claim de jobs: confirmar pelo corpo da consulta) | 22,9% (916 mil chamadas), mais 4,5% + 2,7% dos gates `eva_enforce_portal_data_api`/`eva_enforce_patient_data_api` (2,6 milhões de chamadas) |                                                                                                               |
| Loop do scheduler                                                                                           | `DEFAULT_INTERVAL_MS = 5_000` e `DEFAULT_EMAIL_INTERVAL_MS = 5_000` em `scripts/eva-scheduler.mjs`                                          | `process-message-worker` e `voice-transcription-worker`                                                       |

**Proposta (etapa 2, mudança de código, não de banco):**

1. Acordar o worker por evento (o `uazapi-webhook` e quem enfileira chamam o worker; ou `pg_notify` lido pelo `eva-queue`). O scheduler vira rede de segurança: 30 a 60 s ocioso, com backoff exponencial após N respostas vazias. Ganho estimado: −90% das invocações.
2. Trocar `postgres_changes` por Broadcast do banco (`realtime.broadcast_changes`) em canais privados `empresa:<id>`/`conversa:<id>`. Começar por `messages` e `conversations`; depois tirar `crm_leads` e `blast_*` da publicação.
3. O claim de voz vira duas consultas, uma por estado, cada uma no seu índice parcial.
   Não mexer antes do lançamento: é área de WhatsApp (flag) e precisa de teste de carga na homologação.

## 7. Flags

**Duplicadas.** Há duas variáveis de ambiente para o mesmo portão: `EXTERNAL_EFFECTS` e `EVA_EXTERNAL_EFFECTS`. O deploy grava as duas como `false` (`deploy-production.yml`, linhas ~3364 a ~3413). Leitores:

- exigem as duas: `src/server.ts` (chat LLM local) e `supabase/functions/_shared/salvyActivationCommand.ts`;
- leem só `EXTERNAL_EFFECTS`: `salvyProvisioning.ts` e as Edge `salvy-provisioning` e `salvy-whatsapp-activation-start`;
- o checkout financeiro está isolado de ambas de propósito.

**Proposta:** manter só `EVA_EXTERNAL_EFFECTS`. Passos: (1) as Edge e `salvyProvisioning` passam a ler `EVA_EXTERNAL_EFFECTS`; (2) o deploy continua gravando as duas por um trem (compatibilidade); (3) depois retira `EXTERNAL_EFFECTS` do `src/server.ts`, do deploy e dos scripts de preflight. Sensível (deploy): revisão humana.

**Declaradas e que nenhum código TS/Edge/worker lê pelo nome** (podem ainda ser lidas por função SQL; confirmar antes de remover):

- `eva.chips_conversa_cliente`, `eva.retention_offer`, `eva.patient_plan_family_extra_lsx`: não aparecem em `src`, `supabase/functions` nem `workers`. Lidas só por SQL (`private.eva_chips_flag` etc.).
- `eva.llm_memoria_resumida`, `eva.llm_resposta_regra`, `eva.llm_respostas_curtas`, `eva.llm_teto_tokens`: o código só consome o contexto agregado (`eva_llm_economy_context`), não a chave.
- `eva.history.block_hard_delete`: lida só pelo gatilho de histórico (`20261025100000`).
- `eva.queue_kernel`: 1 override desligado, 1 menção.
- `eva.clevel_unified_shell`, `eva.core`: existem em migration, ausentes da tabela de defaults de produção.

Chaves `eva.allow_history_delete`, `eva.asaas_inbox_scope`, `eva.campaign_approval_write`, `eva.chip_router_otp_phone`, `eva.contract_fidelity_writer`, `eva.crm_lead_materialization_no_handoff`, `eva.whatsapp_scope_admin_actor` **não são flags**: são variáveis de transação (`set_config`). Não entram no registro.

**Sem dono hoje:** todas as 58 (o repo não registra responsável). A trava `scripts/padrao-eva-check.mjs` (PR 817) exige `-- dono:` só em flag nova; as legadas ganham dono na próxima PR que tocar nelas.

## 8. Ordem proposta da limpeza (etapa 2, com aprovação do dono)

Cada passo é um PR pequeno, aditivo ou compensatório, sem `DROP` antes de 90 dias no `archive`.

1. **Sem risco, já na etapa 2:** fechar o #558 (já aplicado); registrar donos das flags legadas; mesclar as travas do PR 817.
2. **Flags duplicadas:** `EXTERNAL_EFFECTS` → `EVA_EXTERNAL_EFFECTS` (3 passos acima). Revisão humana por tocar deploy.
3. **Academy nativa:** revogar EXECUTE das RPCs, depois mover as 6 tabelas para `archive`.
4. **Filas pgmq:** arquivar as 10 sem uso, padronizar na tabela de jobs.
5. **Mortas confirmadas pelo dono** (aiqfome, ERP legado, `sg_*`, cópias pontuais, carteiras duplicadas): mover para `archive` (`alter table ... set schema archive`, sem USAGE), reversível.
6. **Polling:** acordar por evento + intervalo ocioso de 30 a 60 s com backoff (código do scheduler e do worker). Testar na homologação.
7. **Realtime:** Broadcast em `messages`/`conversations`, depois tirar as outras 3 tabelas da publicação.
8. **Depois de 30 dias de tráfego real:** índices não usados, FKs sem índice, retenção de telemetria.
9. **Depois de 90 dias no `archive`:** `DROP` do que continuar sem uso, com aprovação por escrito.

Quem faz o quê: 1 e 2 são do padrão (esta frente); 3 a 5 precisam de migration em faixa nova no trem; 6 e 7 são frente de performance, com teste de carga.

## 9. Reconciliação de migrations (repo × produção)

Estado em 25/10:

- Produção: 702 versões. Lote 1 (#682) e o pós-baseline (#679) estão mesclados.
- **Pendentes (rascunho, empilhados, nunca mesclados):** lote 2 (#683, 23 arquivos), lote 3 (#685, 21), lote 4 (#690, 23). Os três só adicionam arquivo de histórico com a mesma versão e o SQL de produção, sem dados. Nunca vão ao pacote PR156 (versões antes da baseline `20260817144519`).
- Os lotes 2 e 3 estão com CI verde (SKIPPED/SUCCESS). O #690 falha no `db-local` e no `quality_core`. A causa conhecida (doc de reconciliação, seção 5) é a fixture dos testes pgTAP: produção tem o trigger `crm_assign_agent_company` e as fixtures criam agente sem empresa ativa (34 arquivos), mais `digest(text, unknown)` (4 arquivos). Corrigir fixtures é trabalho de CI longo; **não foi feito aqui**.
- Os PRs estão empilhados (#690 → #685 → #683 → lote 1 já mesclado). O #683 precisa mudar a base para `main`, e os outros dois em cascata, antes de mesclar.
- Sobram sem decisão: `crm_leads.source_campaign_id` (o #803 já o trata por migration), `private.crm_company_hierarchy(uuid)`, as views `campaign_operational_*`, `private.central_cpf_auth_links` e outras (doc de reconciliação, seção 4).

**Por que não fechei os lotes:** concluir exige corrigir ~38 fixtures e rodar o `db-local` completo, e a regra do repositório proíbe rodar a suíte pesada na VPS com o CI ativo. Como os lotes são só histórico (sem efeito em produção), o risco de esperar é baixo. **Sequência segura:** (a) corrigir as fixtures num PR próprio contra `main` (só `supabase/tests`); (b) retargetar #683 → main e mesclar em ordem 683, 685, 690; (c) rodar o `db-local` com o histórico completo.

## 10. Como refazer as medições (só leitura)

Tabelas nunca escritas: `pg_stat_user_tables` com `n_tup_ins = 0 and n_live_tup = 0 and n_tup_upd = 0` nos schemas `public`, `private`, `academy`. Filas: `pgmq.list_queues()` com `pgmq.metrics`. Tempo: `extensions.pg_stat_statements` por `total_exec_time`. DEFINER exposta: `pg_proc.prosecdef` com `has_function_privilege('authenticated', oid, 'EXECUTE')`. Flags: `private.eva_feature_flag_defaults` e `eva_feature_flag_overrides`. Realtime: `pg_publication_tables`.
