---
id: EDEN-EVA-FUNCTIONAL-CLEVEL-CONTROL-SURFACES-20260818
status: CANONICAL_FUNCTIONAL_UI_CONTRACT
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
owner: Eden / Terra
priority: P0_FINAL_COMPLETION
c_level_controls_eva: true
eva_controls_business_workflows: true
read_only_dashboard_not_acceptable_for_control_domains: true
---

# EVA — contrato final de telas funcionais e controle C-Level

## 1. Princípio

A EVA não é um BI passivo, um conjunto de cards ou uma coleção de menus técnicos.

```text
C-LEVEL DEFINE POLÍTICAS, LIMITES, APROVAÇÕES, PRODUTOS, PESSOAS E ORÇAMENTOS
        ↓
EVA RESOLVE CONTEXTO, APLICA POLICY E EMITE COMMANDS
        ↓
PESSOAS, AGENTES, WORKFLOWS E INTEGRAÇÕES EXECUTAM
        ↓
EVA REGISTRA EVENTS/RECEIPTS, RECONCILIA, ALERTA E BLOQUEIA
```

Uma tela funcional exige:

```text
READ MODEL
+ COMMAND SERVER-SIDE
+ CAPABILITY/POLICY
+ RLS/SCOPE
+ VALIDATION/IDEMPOTENCY
+ EVENT/REASON
+ AUDIT/LINEAGE/RECEIPT
+ RECONCILIATION
+ LOADING/EMPTY/ERROR/STALE/PARTIAL/N-D/SUCCESS
+ MAKER-CHECKER QUANDO SENSÍVEL
+ HISTORY/DIFF
+ RESPONSIVE/ACCESSIBLE
+ TESTS
```

`AutoModuleV11Page` não é destino final para domínios de controle.

## 2. Arquitetura de informação

### 2.1 Hubs globais

| Hub                 | Rota                 | Objetivo                                                                        |
| ------------------- | -------------------- | ------------------------------------------------------------------------------- |
| Início              | `/gestao`            | prioridades, saúde e decisões C-Level                                           |
| Trabalho            | `/trabalho`          | aprovações, tarefas, handoffs, notificações e exceções                          |
| Clientes & Vendas   | `/crm`               | Customer360, pipeline, propostas, campanhas, parceiros e vendedor               |
| Operação            | `/operacao`          | Control Tower, filas, agents, workflows, pós-venda, cobrança e incidentes       |
| Financeiro          | `/financeiro/gestao` | operação financeira, Treasury, planejamento, close e relatórios                 |
| Pessoas             | `/pessoas`           | equipe, RH, Academy, metas e acessos                                            |
| Produtos & Unidades | `/produtos`          | produtos, ofertas, franquias, acesso e readiness                                |
| Governança          | `/governanca`        | policies, knowledge, agents, workflows, integrações, dados, segurança e release |

O sidebar global mostra hubs e atalhos prioritários por papel. Cada hub possui navegação interna. Não criar um sitemap duplicado com todas as subrotas.

Rotas atuais permanecem como deep links ou redirects para evitar regressão.

### 2.2 Navegação por papel

- C-Level: todos os hubs autorizados e decisões sensíveis.
- Admin: operação delegada por capability; sem wildcard global implícito.
- Finance: Financeiro, Trabalho e relatórios autorizados.
- Supervisor/Sales Manager: Clientes & Vendas, equipe, metas, Inbox, Academy e Trabalho.
- Seller: Meu Dia, CRM próprio, Inbox, tarefas, Academy e financeiro pessoal autorizado.
- Franchise Manager: Minha Unidade, clientes, equipe, financeiro e BI own-scope.
- Patient: Portal separado com identidade Supabase; sem backoffice EVA.

## 3. Início — Command Center Executivo

Rota: `/gestao`.

O dashboard atual deve ser elevado para Command Center acionável.

Blocos:

- prioridades de hoje;
- vendas/funil/aging;
- clientes e vidas pagantes/cadastradas/ativas;
- caixa, compromissos, runway e fechamento;
- pessoas/capacidade;
- produtos/unidades/franquias;
- integrações/agents/workflows;
- incidentes e segurança;
- aprovações e exceções.

Ações:

- abrir Action Center;
- abrir clientes/oportunidades em risco;
- abrir integração degradada;
- abrir divergência financeira;
- abrir incidente;
- aplicar STOP_REQUIRED/kill switch quando autorizado;
- abrir policy/knowledge gap;
- revisar close/renewal/capacity.

Indicador sem fonte deve aparecer `N/D`, nunca zero.

## 4. Trabalho — Action Center

Rota: `/trabalho`.

Unifica:

- aprovações;
- tarefas;
- handoffs;
- notificações;
- incidentes atribuídos;
- exceções e reconciliation;
- revisões de acesso;
- candidate changes do Notion;
- knowledge/data quality gaps.

Cada item tem owner, solicitante, empresa/produto, severidade, prazo/SLA, reason, policy, impacto, CTA, estado e timeline.

Ações:

- aprovar/rejeitar/pedir ajuste;
- aceitar/reatribuir handoff;
- concluir/snooze/escalar tarefa;
- reconhecer/resolver alerta;
- abrir diff/evidência;
- acionar command autorizado.

`/gestao/aprovacoes` pode permanecer como deep link filtrado de `/trabalho`.

## 5. Search, Command Palette e Notificações

### Universal Search

Disponível no `AppLayout`, substituindo “Busca global em breve”.

Pesquisar, conforme capability:

- cliente/lead/oportunidade;
- conversa/handoff/tarefa;
- pessoa/equipe/unidade/franquia;
- produto/oferta;
- proposta/contrato/pagamento;
- agent/workflow;
- integração/policy/knowledge;
- documento/incident/release.

A pesquisa respeita tenant/produto/capability e minimização de PII.

### Command Palette

Ações rápidas contextuais chamam commands autoritativos, por exemplo:

- criar tarefa;
- abrir cliente;
- pausar workflow;
- reconciliar `UNKNOWN`;
- abrir incidente;
- solicitar aprovação;
- testar integração read-only.

### Notification Center

Rota `/notificacoes` e painel global persistente, integrado a `/trabalho`.

Tipos: aprovação, SLA/handoff, integração, incidente, secret expiring, STOP_REQUIRED, divergência financeira, cobrança/renovação, candidate change, knowledge gap, falha de workflow/dispatch e segurança.

Notificações são deduplicadas e acionáveis; não são apenas feed.

## 6. Clientes & Vendas

### 6.1 CRM principal

Rota `/crm` preserva pipeline e operação atual.

Adicionar:

- lifecycle macro;
- score/NBA explicável;
- next action/data obrigatórios;
- seller ownership;
- SLA/aging;
- proposta/contrato;
- onboarding/CS/renewal signals;
- attribution e partner/channel.

### 6.2 Customer360

Rota `/crm/clientes/:id`, estendendo `src/components/crm/LeadSheet.tsx`; não criar segundo CRM.

Tabs:

```text
overview
identity-consent
journeys
conversations-handoffs
activities-tasks
proposal-contract
finance
onboarding-activation
support-cs
billing-renewal
universal-timeline
```

Ações:

- corrigir/enriquecer identidade via command;
- registrar consentimento/supressão;
- atribuir/transferir owner;
- criar next action/tarefa;
- aceitar controle humano;
- criar proposta/solicitar aprovação;
- iniciar onboarding;
- abrir suporte/CS/cobrança;
- criar expansão/reactivação;
- ver event lineage.

Dados clínicos permanecem fora, salvo mínimo operacional autorizado.

### 6.3 Meu Dia

Rota `/crm/meu-dia`.

Ações: claim/ownership, next action, follow-up, handoff, checkout, status de tentativa, scripts/oferta vigente, agenda, tarefas e alertas.

### 6.4 Propostas

Rota `/crm/propostas`.

- proposta versionada;
- produto/segmento/preço/fonte/vigência;
- desconto approval;
- seller/source/UTM;
- diff;
- enviar somente se canal/effect permitido;
- aceitar/rejeitar/supersede;
- converter em contrato sem duplicidade.

### 6.5 CRM Config

Rota `/crm/configuracoes`.

Comandos:

- pipelines/stages;
- loss reasons;
- scoring/NBA;
- SLAs;
- distribuição/round-robin/presença/capacidade;
- attribution/UTM;
- consent/suppression;
- handoff;
- lifecycle transitions;
- campaign policies.

### 6.6 Parceiros e campo

Rota `/crm/parceiros`.

- partner/channel registry;
- programa/contrato e produto autorizado;
- assets/claims aprovados;
- QR/link/UTM;
- leads retornam ao CRM;
- performance/qualidade;
- auditoria de mensagens/promessas;
- suspender/revogar;
- nunca conceder tenant access por parceria.

### 6.7 Campanhas, Inbox e canais

Manter Campaigns, Blasts, Channels, Inbox, Transfers, Devices, Warmup, Prospecting, Reports e Emails.

Elevar com consent, approval hard stop, preflight, canary, quota/window, dispatch único, receipts, pause/stop/reconcile e audit.

## 7. Operação — Control Tower

Rota `/operacao`.

Tabs:

```text
overview
funnel
queues
agents
workflows
handoffs
post-sale
support
billing
readiness
incidents
events
retention-purge
release
```

Métricas da cadeia:

```text
selected → suppressed → queued → in-flight → accepted → delivered → read
→ replied → engaged → qualified → trial → consultation → handoff
→ proposal → won/customer → activated → active_life → revenue
→ renewal/expansion/churn/reactivation
```

Por etapa: volume, entrada/saída, média, mediana, p75, p95, aging, SLA e amostra.

Ações:

- pause/resume workflow/campaign;
- accept/reassign handoff;
- safe retry/reprocess;
- reconcile unknown;
- open incident;
- kill switch;
- inspect event/receipt/trace;
- retention dry-run/legal hold.

## 8. Customer Success, Suporte e Cobrança

### Pós-venda/CS

Rota `/operacao/pos-venda`.

Estados:

```text
ONBOARDING
ACTIVATING
ACTIVE_HEALTHY
ACTIVE_AT_RISK
RENEWAL_DUE
RENEWED
CHURN_RISK
CHURNED
REACTIVATION
```

Cadência D+1, D+7, D+30 e trimestral. Alertas de baixa ativação/uso, chamados repetidos, insatisfação, troca de owner, atraso e promessa não entregue.

### Suporte

Rota `/operacao/suporte`.

Ticket/caso, categoria, prioridade, SLA, owner, knowledge, fallback humano, produto/contrato/cliente/incidente e timeline.

### Cobrança

Rota operacional `/operacao/cobranca`; visão financeira `/financeiro/cobranca`.

Policy D-5/D+1/D+3/D+7/D+15, versionada e shadow-first. Pagamento cancela passos futuros; disputa pausa. Efeito real gated.

## 9. Agentes, Orquestra e Workflow Studio

### Agents

Rota `/agents`.

Agent lifecycle:

```text
DRAFT → TESTED → APPROVED → SHADOW → CANARY → ACTIVE → RETIRED
```

Comandos: criar agente lógico, criar versão, editar draft, schema input/output, model/provider, tools/capabilities, tenant/product, knowledge/memory, budgets/retries/fallback, dataset/evals/graders, approve, publish, canary, rollback e retire.

Hard delete de agente/versão referenciada é proibido.

### Orquestra

Rota `/agentes/orquestra`.

Configurar routing/intents/segments/risks, specialist priority, fallback, max hops, retries/deadlines, circuit, tool policies, temporary override, shadow comparison, trace/replay e health/incidents.

### Workflow Studio

Rota `/agentes/workflows`.

- editor visual/estruturado;
- catálogo fechado de nodes;
- validator/simulator;
- versions/diff;
- approve/publish;
- shadow/canary;
- run console;
- retries/fallback/circuit/deadline;
- metrics/hard stops;
- rollback/retire.

Binding permanece fixo para execução/conversa em andamento.

## 10. Integrações e MCP

Rota `/integracoes`, absorvendo `/admin/integracoes` e `/connect`.

`admin.integrations` deve substituir readiness read-only por control plane funcional.

Cards/tabs: MCP EVA, Notion, ChatGPT, Codex, ElevenLabs, Salvy, WhatsApp/Evolution, Email, ERP, Finance providers, telefonia e MobiPedidos.

Ações: connect/reauth, enable/disable, read/write/effect switches, scopes, tool allowlist, budgets, read-only test, dry-run, reconcile, queue/DLQ, receipts, circuit, kill switch e request GO.

`FUNCIONANDO` exige liveness+readiness+registry+policy/capability+handshake+smoke.

### MCP

Rota `/integracoes/mcp`.

Server/client/tool registries, packs, bindings, temporary grants, scopes, budgets, circuit, kill switches, traces, replay/dedupe, dry-run e smoke.

Clientes alvo: EVA_INTERNAL, NOTION, CHATGPT e CODEX.

### Notion

Rota `/integracoes/notion`.

Workspace, OAuth, fontes, read/write, webhook, sync, reconcile, queues/DLQ, candidate changes, divergências, agent/tool scopes, circuit e kill switch. Éden vence conflito canônico.

## 11. Governança

Rota `/governanca`.

Tabs/hubs:

- Policies;
- Knowledge;
- Offers;
- Brand;
- Dados;
- Segurança;
- Rollout;
- Agents/Workflows;
- Integrações;
- Releases/Evidence.

### Policies/Knowledge/Offers/Brand

Criar/editar/versionar, owner, source/hash, effective dates, status, scope, approvals, simulate/diff, activate/retire/reconcile.

Draft/em revisão não alimenta runtime sensível.

### Data Quality

Rota `/governanca/dados`.

Identidade/aliases, duplicates, merge review, source/confidence, freshness/completeness, reconciliation, data contracts e lineage. Merge nunca perde histórico; dados clínicos não entram em scoring comercial.

### Security Center

Rota `/governanca/seguranca`.

Tabs posture, access, RLS/grants/RPCs, secrets, webhooks, vulnerabilities, infrastructure, privacy/retention, backup/restore e incidents.

Ações usam commands/approvals; não expõem segredo nem corrigem risco diretamente sem gate.

### Rollout Switchboard

Rota `/governanca/rollout`.

```text
CODE_READY → CONFIG_READY → HEALTHY → CANARY_READY → GO_APPROVED
→ LIVE → DEGRADED | DISABLED
```

Separar feature, capability, provider config, effect GO, tenant/product allowlist, canary e kill switch.

## 12. Produtos & Unidades

Rota `/produtos`.

Registry, metadata, active-by-company, access, capabilities, legal entity/effective dates, launch mode, readiness, integrations, Academy, finance, sellers e history.

Páginas: `/produtos/mobimedical`, `/produtos/cardapio`, `/produtos/freemobi`.

MobiMedical ativa; Cardápio/Freemobi comercialmente gated, mas controlados/configurados pela EVA.

Franquias/unidades podem ser acessadas dentro desse hub e pelos deep links atuais.

## 13. Pessoas, RH, Equipe e Academy

Hub `/pessoas`.

Subrotas/deep links: `/gestao/equipe`, `/gestao/rh`, `/gestao/metas`, `/academy` e acessos.

### Equipe

Aprovar seller, transferir, suspender/reativar, equipe/produto, metas, supervisor, permissions, readiness e history.

### RH

`management.hr` deve substituir AutoModule por workspace funcional.

Tabs Pessoas, Vínculos, Remuneração, Fechamentos, Pendências e Auditoria.

### Academy

Academy sidebar deve remover handoff externo do fluxo normal.

Rota interna `/academy`: catálogo, trilha, curso, conteúdo, quiz, simulação, treinamento, certificação, progresso, gestão, matrícula/acesso e relatórios.

### Configurações pessoais

`/settings` fica personal-only. Controles empresariais migram para o domínio correto. Blacklist/suppression empresarial vai para CRM/Comunicação.

## 14. Clínica/Portal Paciente

Rota administrativa `/clinica`.

Integração, patient identity mapping, account status, trial, produto/plano, links seguros, consentimento, provisionamento e reconciliation.

CRM não vira prontuário. Dados clínicos permanecem no domínio assistencial autorizado.

## 15. Financeiro

Manter/elevar:

- `/financeiro/gestao`;
- `/financeiro/operacao/contratos`;
- `/financeiro/operacao/receber`;
- `/financeiro/operacao/pagar`;
- `/financeiro/operacao/aprovacoes`;
- `/financeiro/fluxo-caixa`;
- `/financeiro/orcamento`;
- `/financeiro/dividas`;
- `/financeiro/dre`;
- `/financeiro/centros`;
- `/financeiro/unidades`;
- `/financeiro/pessoas`.

Criar/materializar:

- `/financeiro/treasury`;
- `/financeiro/cobranca`;
- `/financeiro/fornecedores`;
- `/financeiro/documentos`;
- `/financeiro/fechamento`;
- `/financeiro/intercompany`;
- `/financeiro/planejamento`;
- `/financeiro/contabilidade`.

Comandos: O2C/P2P, categorizar/dimensionar, documentos, approval, commitment, reconciliation, reversal, reserve/release, close/lock/reopen, intercompany, budget/scenario, accounting export/tie-out e investigation.

Nenhum dinheiro real sem GO.

## 16. Franquias, BI e Licitações

`management.franchises` deve substituir AutoModule por workspace funcional.

Tabs unidades, gestores, produtos, metas, clientes, repasses, saúde e BI. C-Level cria/edita/ativa/suspende/atribui/configura; franchise manager own-scope.

`franchise.bi` deve substituir AutoModule por BI dedicado, com KPI definitions, targets, thresholds e alerts autorizados.

`legal.tenders` deve substituir AutoModule por workspace funcional: pipeline, oportunidades, documentos, prazos, custos, responsáveis, approvals e history; create/edit/assign/attach/deadline/cost/go-no-go/approve.

## 17. Regras de experiência e segurança

- role-based home;
- saved views e URL filters;
- bulk actions com preview/dry-run/limit/confirmation;
- autosave/draft/diff;
- reason code e explain-why;
- estados zero/loading/error/stale/partial/N-D;
- mobile 320px+, teclado, contraste e acessibilidade;
- ajuda contextual ligada à Academy/Knowledge;
- status sempre runtime-backed;
- service role nunca no browser;
- C-Level não bypassa Policy Arbiter;
- hard delete proibido para entidade referenciada;
- toda ação sensível possui idempotência, audit e compensating action.

## 18. Matriz explícita de substituição no main

```text
admin.integrations → substituir readiness read-only por /integracoes funcional
/connect → absorver em /integracoes
management.hr → substituir AutoModule por HrWorkspaceV11Page
management.franchises → substituir AutoModule por FranchiseManagementV11Page
franchise.bi → substituir AutoModule por FranchiseBiV11Page
legal.tenders → substituir AutoModule por TendersWorkspaceV11Page
Academy sidebar → remover handoff externo e navegar para /academy interno
OrchestraV11Page → substituir postura read-only por control plane
Dashboard → elevar para Command Center
AppLayout search/bell → materializar Search/Command Palette/Notifications
LeadSheet → elevar para Customer360
Agents hard delete/direct config → version lifecycle/commands
Settings business controls → mover para workspaces de domínio
```

## 19. Definition of Done funcional

Nenhuma superfície é final sem:

```text
real command path
+ read model
+ capability/policy
+ event/reason/audit
+ reconciliation
+ responsive states
+ history/diff
+ maker-checker when sensitive
+ negative/E2E tests
```

Targets:

```text
remaining_generic_control_surfaces = 0
remaining_readonly_control_domains = 0
remaining_sensitive_direct_browser_writes = 0
```

Required for `EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS`.
