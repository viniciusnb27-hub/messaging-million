---
id: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
status: SOLE_FINAL_EXECUTION_AUTHORITY
owner: Eden / Terra
priority: P0_FINAL_COMPLETION
created_at: 2026-08-18
supersedes:
  - EDEN-EVA-FINAL-IMPLEMENTATION-ALL-IN-20260818
  - EDEN-EVA-ONE-SUPER-EXECUTION-MAX-20260817
machine_manifest: docs/eden/specs/eva-final-business-operating-system-20260818.yaml
canonical_runner: scripts/eden/eva-final-business-operating-system.sh
detailed_runner: scripts/eden/eva-final-implementation-all-in.sh
final_target: EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS
real_external_effects: CONTROLLED_BY_SEPARATE_GO
---

# EVA — IMPLEMENTAÇÃO FINAL DO SISTEMA OPERACIONAL DO NEGÓCIO

## 0. Autoridade única

Este documento é a única autoridade humana ativa para a próxima e única implementação funcional final da EVA antes dos testes reais.

Autoridade máquina superior:

```text
docs/eden/specs/eva-final-business-operating-system-20260818.yaml
```

Runner canônico:

```bash
bash scripts/eden/eva-final-business-operating-system.sh check
```

O manifesto superior une obrigatoriamente os contratos detalhados de execução, regras de negócio, produção, código, navegação, telas, estratégia, finanças, segurança, MCP, Notion e backlog. Documentos anteriores permanecem como harvest/evidência, não como planos concorrentes.

## 1. Decisão executiva

Esta é uma execução unificada, sem segunda rodada funcional para item conhecido.

```text
TODO ITEM DO ÉDEN, BACKLOG, REGRAS YATTA E CAPACIDADES APROVADAS
QUE POSSA SER RESOLVIDO POR SOFTWARE, WIRING, UI, MIGRATION, COMMAND,
EVENT, WORKFLOW, AGENTE, READ MODEL, GOVERNANÇA, SEGURANÇA,
OBSERVABILIDADE, AUTOMAÇÃO OU DOCUMENTAÇÃO EXECUTÁVEL → ENTRA AGORA.

SOMENTE CREDENCIAL/OAUTH EXTERNO, NÚMERO/SIP, DNS/DEPLOY EXTERNO,
HOMOLOGAÇÃO BANCÁRIA, DINHEIRO REAL, CANÁRIO REAL OU GO HUMANO
PODE PERMANECER COMO EXTERNAL_GATE.
```

SUB10 é irrelevante como limite. Completude, segurança, correção e evidência têm precedência sobre velocidade.

## 2. Éden e EVA

### Éden

É o cérebro institucional e a memória canônica da Yatta:

- regras de negócio;
- decisões, justificativas, owners e aprovadores;
- fontes, versões, vigências e hashes;
- arquitetura e autoridades únicas;
- contratos de dados, commands, events, workflows, agents e integrações;
- riscos, stop conditions e backlog;
- evidências de teste, release e ambiente;
- histórico preservado sem permitir retorno de autoridade superada.

Conhecimento sensível segue:

```text
DRAFT → REVIEWED → APPROVED → EFFECTIVE → SUPERSEDED | RETIRED
```

Draft ou conteúdo em revisão não alimenta preço, cobertura, policy, comissão, segurança, autorização ou finanças.

### EVA

É o Sistema Operacional do Negócio da Yatta.

```text
C-LEVEL DEFINE E APROVA
        ↓
ÉDEN PRESERVA A VERDADE E AS REGRAS
        ↓
EVA RESOLVE CONTEXTO, DECIDE E COORDENA
        ↓
PESSOAS + AGENTES + WORKFLOWS + INTEGRAÇÕES EXECUTAM
        ↓
EVENTOS + RECIBOS + MÉTRICAS + RECONCILIAÇÃO PROVAM
        ↓
C-LEVEL AJUSTA E A EVA MELHORA A OPERAÇÃO
```

Loop obrigatório:

```text
SENSE → CONTEXT → DECIDE → PLAN → EXECUTE → RECONCILE → LEARN
```

Tela somente informativa ou ação sem Context, Capability, Policy, Command, Event, Audit e Reconciliation não satisfaz o objetivo.

## 3. Estado final obrigatório

```text
EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS
+ EVA_FINAL_RUNTIME_READY_FOR_REAL_TESTS
+ SINGLE_CONTEXT_ENGINE
+ SINGLE_COMMAND_BUS
+ SINGLE_EVENT_LEDGER
+ SINGLE_REASON_CODE_REGISTRY
+ SINGLE_IDENTITY_AUTHORITY
+ SINGLE_CRM_CUSTOMER_IDENTITY
+ SINGLE_FINANCE_LEDGER
+ SINGLE_POLICY_ENGINE
+ SINGLE_DISPATCH_AUTHORITY
+ SINGLE_MCP_CONTROL_PLANE
+ SINGLE_PRODUCT_AUTHORITY
+ CUSTOMER360_READY
+ UNIVERSAL_SEARCH_COMMAND_PALETTE_READY
+ ACTION_CENTER_NOTIFICATION_READY
+ WORKFLOW_STUDIO_READY
+ AGENT_FACTORY_VERSIONED_READY
+ CONTROL_TOWER_READY
+ CUSTOMER_SUCCESS_SUPPORT_BILLING_READY
+ STRATEGY_PORTFOLIO_PROJECTS_READY
+ ACQUISITION_CONTENT_EXPERIMENTS_READY
+ CONTRACTS_OBLIGATIONS_READY
+ FINANCE_CLOSE_INTERCOMPANY_PLANNING_READY
+ FINANCE_EXPENSE_ASSET_ALLOCATION_CONTROLS_READY
+ SECURITY_CENTER_READY
+ MCP_INTERNAL_LIVE_HEALTHY
+ MCP_NOTION_LIVE_GOVERNED
+ MCP_CHATGPT_LIVE_GOVERNED
+ MCP_CODEX_LIVE_GOVERNED
+ INTEGRATIONS_CONTROL_CENTER_READY
+ FUNCTIONAL_WORKSPACES_READY
+ EXTERNAL_GATES_EXPLICIT
```

Não significa produção ou GO LIVE.

## 4. Autoridades únicas

```text
IDENTITY          = Supabase Auth
CONTEXT           = Eva Context Engine
CUSTOMER/LEAD     = CRM atual estendido; nunca segundo CRM
PIPELINE          = pipeline_stages estendido
TEAM              = commercial_teams estendido
COMMANDS          = Eva Command Bus server-side
EVENTS            = Eva Event Ledger append-only
POLICY            = Policy Arbiter
AGENTS            = Agent Registry + immutable versions
WORKFLOWS         = Workflow Registry + immutable versions
DISPATCH          = CAS/effect-lock/receipt único
FINANCE           = Finance V11 ledger/journal único
TREASURY/WALLET   = projeções/subledgers do Finance V11
MCP               = EVA MCP Control Plane único
PRODUCT           = Product Registry + Product Context
EDEN              = verdade canônica de regra/decisão/engenharia
NOTION            = superfície governada, nunca segunda verdade
```

## 5. Fundações obrigatórias

### Context Engine

Resolve uma vez actor, empresa/tenant, unidade/franquia, produto, role/capability, consent/suppression, feature/effect, policy e trace para UI, commands, RPCs, workers, agents e MCP.

### Command Bus

Toda mutação sensível:

```text
COMMAND → CONTEXT → CAPABILITY/POLICY → IDEMPOTENCY/TRANSACTION
→ STATE TRANSITION → EVENT/REASON → AUDIT/RECEIPT → EFFECT/RECONCILIATION
```

Zero escrita direta sensível pelo browser.

### Event Ledger e Reason Registry

Envelope append-only/versionado para campanha, mensagem, lead, funil, handoff, trial, consulta, proposta, contrato, pagamento, onboarding, CS, suporte, cobrança, agent, workflow, policy, integração, incidente, projeto e release.

## 6. Ciclos empresariais

- **Lead-to-Cash:** origem → identidade/consent → lead → oportunidade → proposta → contrato → ativação → recebível → pagamento → receita.
- **Service-to-Value:** venda → onboarding → ativação → adoção → suporte/CS → renovação → expansão → churn/reactivação.
- **Procure-to-Pay:** solicitação → fornecedor/documento → aprovação → compromisso → payable → pagamento → reconciliação.
- **Record-to-Report:** lançamentos → conciliações → accruals/assets/allocations → intercompany → fiscal → close/lock → relatórios/distribuição gated.
- **Hire-to-Perform:** vínculo → acesso → Academy → metas/capacidade → remuneração → transferência/offboarding.
- **Product-to-Operate:** produto → oferta/acesso → integração/capacidade → saúde/incidente → melhoria.
- **Strategy-to-Execution:** objetivo → KPI → iniciativa/projeto → orçamento/capacidade → sprints/marcos → benefício.
- **Govern-to-Improve:** evidência → decisão → draft/test/approve/shadow/canary/active → medir/corrigir/retirar.

## 7. Arquitetura de informação

Hubs globais:

| Hub                 | Rota                 | Função                                                                                     |
| ------------------- | -------------------- | ------------------------------------------------------------------------------------------ |
| Início              | `/gestao`            | Command Center executivo                                                                   |
| Trabalho            | `/trabalho`          | aprovações, tarefas, projetos, handoffs, notificações e exceções                           |
| Clientes & Vendas   | `/crm`               | Customer360, pipeline, propostas, aquisição, campanhas e parceiros                         |
| Operação            | `/operacao`          | Control Tower, queues, agents, workflows, pós-venda, billing e incidentes                  |
| Financeiro          | `/financeiro/gestao` | operação, Treasury, despesas, ativos, rateios, close e planejamento                        |
| Pessoas             | `/pessoas`           | equipe, RH, Academy, metas e acesso                                                        |
| Produtos & Unidades | `/produtos`          | produtos, ofertas, acessos, franquias e readiness                                          |
| Governança          | `/governanca`        | policies, knowledge, agents, workflows, integrações, contratos, dados, segurança e release |

Sidebar global mostra hubs por papel; subrotas ficam no workspace. Rotas atuais permanecem deep links ou redirects seguros.

## 8. Telas funcionais obrigatórias

### Elevar

- Dashboard `/gestao` → Command Center acionável;
- AppLayout → Search, Command Palette e Notification Center;
- CRM/LeadSheet → Customer360;
- Inbox/Transfers → handoff e controle IA/humano completos;
- Campaigns/Blasts/Channels → consent, approval, preflight, canary, attribution e dispatch único;
- Finance operation/read models → ciclo financeiro completo;
- Agents/AgentWizard → versions/evals/publish/canary/retire.

### Substituir

- AutoModule em RH, Franquias, BI e Licitações;
- Integrações e Orquestra read-only;
- `/connect` isolado;
- Academy externa no fluxo normal;
- Settings como depósito de controles empresariais.

### Criar/materializar

```text
/trabalho
/trabalho/projetos
/notificacoes
/gestao/estrategia
/crm/clientes/:id
/crm/propostas
/crm/parceiros
/crm/aquisicao
/crm/configuracoes
/operacao
/operacao/pos-venda
/operacao/suporte
/operacao/cobranca
/agentes/workflows
/integracoes
/integracoes/mcp
/integracoes/notion
/pessoas
/academy
/clinica
/produtos/*
/governanca
/governanca/dados
/governanca/seguranca
/governanca/rollout
/governanca/contratos
```

Financeiro:

```text
/financeiro/treasury
/financeiro/cobranca
/financeiro/fornecedores
/financeiro/documentos
/financeiro/despesas
/financeiro/cartoes-adiantamentos
/financeiro/ativos
/financeiro/rateios
/financeiro/fechamento
/financeiro/intercompany
/financeiro/planejamento
/financeiro/contabilidade
```

## 9. Cliente, pós-venda e aquisição

Customer360 estende o CRM/LeadSheet com identidade/aliases, consent/suppression, lifecycle/journeys, score/NBA, conversa/handoff, tarefas, proposta/contrato, financeiro, onboarding, suporte, CS, cobrança, renovação, expansão e timeline. Dados clínicos permanecem fora, salvo mínimo operacional autorizado.

CS: D+1, D+7, D+30 e trimestral.

```text
ONBOARDING → ACTIVATING → ACTIVE_HEALTHY | ACTIVE_AT_RISK
→ RENEWAL_DUE → RENEWED | CHURN_RISK → CHURNED → REACTIVATION
```

Cobrança default D-5/D+1/D+3/D+7/D+15, policy versionada, shadow-first, pagamento cancela contatos e disputa pausa. Expansão cria nova oportunidade; contrato não muda silenciosamente.

Aquisição/conteúdo/experimentos possui briefing, audience, consent/base, oferta, asset/claim aprovado, UTM, budget, approval, preflight, canary e aprendizado ligado a cliente/ativação/receita.

## 10. Estratégia, projetos e contratos

- `/gestao/estrategia`: objetivos, KPIs, prioridades, cenários, decisões e riscos.
- `/trabalho/projetos`: portfolio, projetos, workstreams, sprints, marcos, tarefas, dependências, budget/capacity e benefit review.
- `/governanca/contratos`: lifecycle, versões, parties, terms, obligations, renewals, amendments e evidence.

Notion é colaboração/documentação governada; EVA mantém estados, commands, budgets e metrics; Éden mantém a verdade canônica.

## 11. Workflow Studio e Agent Factory

Lifecycle comum:

```text
DRAFT → TESTED → APPROVED → SHADOW → CANARY → ACTIVE → RETIRED
```

Workflow Studio: editor, validator, simulator, versions/diff, approval/publish, run console, retry/fallback/deadline/circuit, metrics e rollback.

Agent Factory: agente lógico + versions, schemas, model/provider, tools/capabilities, product/tenant, knowledge/memory, budgets, evals/graders, champion/challenger, rollout e rollback.

Hard delete de agent/workflow referenciado é proibido.

## 12. Financeiro

Finance V11 é ledger único. Implementar:

- O2C e P2P;
- fornecedores/documentos/fiscal/accounting bridge;
- despesas, reembolsos, cartões e adiantamentos;
- CAPEX, ativos, prepaids e depreciação proposals;
- rateio de custos compartilhados;
- cobrança/disputa;
- Treasury/liquidez/runway;
- close/lock;
- intercompany;
- budget/forecast/scenarios;
- unit economics;
- anomaly/fraud indicators;
- distribuição somente após close, impostos, obrigações, reserva e dívida.

Preservar regras societárias/econômicas aprovadas. Base contábil/tributária da remuneração Michael e termos do financiamento de R$ 40 mil permanecem fail-closed até definição aprovada.

## 13. MobiMedical e vendedores

- policlínica médica digital com cuidado humano; não white label;
- pronto atendimento médico 24/7 sem ampliar para especialidades;
- B2C Individual R$39,90 (LSX 203), Duplo R$59,90 (LSX 204), Familiar titular+2 R$89,90 (LSX 206), conforme emenda aprovada `mobimedical-20261007-v2` em [catálogo vigente](EDEN-MOBIMEDICAL-PLAN-LSX-CATALOG-V2-20261007.md), preservando contratos e snapshots históricos;
- degustação clínica no plano LSX 207, sem dependentes, uma consulta gratuita, atribuição/revogação mediante comando e recibo governados; plano existente não é prova de ativação;
- B2B combo NR-1 + PA 24/7 R$49,90/vida; NR-1 isolado R$29,90/vida;
- faixas de escala somente via Offer Registry com segmento, serviços, vigência e overlap validados;
- Psicologia R$49,90 por consulta para elegibilidade aprovada;
- Nutrição sem preço até fonte aprovada;
- retorno gratuito em 30 dias somente quando clinicamente recomendado no PA;
- não prometer atestado, receita ou resultado clínico;
- dados clínicos separados do CRM;
- sellers atuais Home Office PJ sob Juliana, salvo correção formal individual;
- round-robin com presença/capacidade/SLA;
- lead com owner até ganho, perda ou transferência autorizada;
- desconto com supervisão; autoaprovação proibida;
- PJ seg-dom/fecha segunda/paga quarta; CLT mensal/5º dia útil.

## 14. MCP, Notion e Integrações

```text
EVA_INTERNAL = LIVE_HEALTHY
NOTION = LIVE_GOVERNED
CHATGPT = LIVE_GOVERNED
CODEX = LIVE_GOVERNED
UNKNOWN = DEFAULT_DENY
```

`/integracoes` é control plane universal. `FUNCIONANDO` exige health/readiness/registry/policy/handshake/smoke. Notion usa workspace Yatta e produz candidate change para regra sensível; Éden vence conflito.

## 15. Segurança e confiança

- revalidar achados históricos em W0;
- `SECURITY DEFINER` revoke-by-default;
- private tables avaliadas por exposição/grants/RPC/RLS ou isolamento equivalente;
- service role nunca no browser; C-Level não bypassa policy;
- segredo só no cofre e nunca query string;
- webhook assinado/timestamp/replay/dedupe/rate limit;
- CSP sem `unsafe-eval` em produção;
- documentos privados server-side/signed URL;
- containers non-root, redes segmentadas, SBOM/provenance;
- privacy classification, consent/suppression, DSR, retention, legal hold e purge;
- áudio bruto não persistido pela EVA;
- Security Center e Incident Registry funcionais.

## 16. Usabilidade

Home por perfil, Action Center, Search/Command Palette, Customer360, saved views/URL filters, bulk preview/dry-run, explain-why, estados zero/error/stale/partial/N-D, autosave/diff, mobile/acessibilidade, ajuda contextual e status runtime-backed.

## 17. Execução única

- **W0:** captura/reconciliação da verdade compartilhada.
- **W1:** Context, Identity, Customer, Product, People, Academy, Clinic, Acquisition, CS/support.
- **W2:** Command/Event, Governance, Agent Factory, Workflow Studio, MCP/Notion/GPT/Codex, Search/Action Center/Data Quality/Contracts.
- **W3:** Dispatch, Control Tower, Voice, Channels, billing/post-sale effects.
- **W4:** Strategy/Projects, Finance completo, RH, Franquias, BI, Licitações, metrics, incidents e Security Center.
- **W5:** hardening, privacy, retention, UX, performance, legacy harvest/archive e runbooks.
- **W6:** E2E dos ciclos, negativos, concorrência, readiness e evidence.

## 18. External gates

OAuth/credencial externa, número/SIP, banco/Pix/dinheiro, DNS/deploy externo, canário real, GO de channels/providers, lançamento Freemobi/Cardápio, MFA live, restore real e termos financeiros pendentes.

Código, UI, control plane, gates e testes internos entram agora.

## 19. Definition of Done

```text
Context Engine
+ Command Bus
+ Event/Reason Ledger
+ Customer360
+ Search/Action Center
+ Control Tower
+ Workflow Studio
+ Agent Factory
+ CS/Support/Billing/Upsell
+ Strategy/Portfolio/Projects
+ Acquisition/Content/Experiments
+ Contracts/Obligations
+ Product/Partner
+ Data Quality
+ Finance O2C/P2P/Expenses/Assets/Allocations/Close/Intercompany/Scenario
+ Security Center
+ MCP/Notion/GPT/Codex
+ telas funcionais
+ authorities únicas
+ testes negativos/E2E/concurrency
+ SHA/evidence/runbooks
```

Targets:

```text
remaining_internal_functional_backlog = 0
remaining_missing_recovered_capabilities = 0
remaining_strategy_execution_gap = 0
remaining_acquisition_governance_gap = 0
remaining_contract_obligation_gap = 0
remaining_generic_control_surfaces = 0
remaining_sensitive_direct_browser_writes = 0
```

O próximo passo é execução de código, não nova descoberta de escopo.
