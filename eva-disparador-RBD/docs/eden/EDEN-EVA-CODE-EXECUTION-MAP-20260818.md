---
id: EDEN-EVA-CODE-EXECUTION-MAP-20260818
status: EXECUTION_INPUT_CACHE
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
owner: Eden / Terra
priority: P0_NO_REDISCOVERY
captured_at: 2026-08-18
---

# EVA — MAPA DE EXECUÇÃO POR ARQUIVO E SUPERFÍCIE

## 1. Objetivo

Este mapa impede que a execução final gaste tempo redescobrindo a estrutura atual do frontend/runtime.

Regra:

```text
CONFIRMAR QUE O PATH AINDA EXISTE
→ COMPARAR DELTA
→ REUTILIZAR QUANDO EQUIVALENTE
→ ELEVAR/SUBSTITUIR/CRIAR CONFORME ESTE MAPA
→ NÃO CRIAR SEGUNDA AUTORIDADE
```

O SHA exato de `main` é capturado na largada; este arquivo congela a análise estrutural, não o SHA volátil.

## 2. Routing e navegação

### `src/App.tsx`

Estado observado:

- BrowserRouter e rotas protegidas;
- rotas atuais de Dashboard, Agents, Inbox, CRM, Finance, campanhas, canais, blasts, transfers, appointments, prospecting, warmup, logs, reports, emails, settings, admin users, `/connect`, marketplace e V11 planned routes;
- ainda não materializa hubs finais completos.

Ação: `ELEVATE`.

Adicionar/reconciliar:

```text
/trabalho
/crm/clientes/:id
/crm/propostas
/crm/parceiros
/crm/aquisicao
/crm/configuracoes
/operacao/*
/agentes/workflows
/pessoas
/academy
/clinica
/produtos/*
/governanca/*
/integracoes/*
/notificacoes
/gestao/estrategia
/trabalho/projetos
/governanca/contratos
/financeiro/treasury
/financeiro/cobranca
/financeiro/fornecedores
/financeiro/documentos
/financeiro/fechamento
/financeiro/intercompany
/financeiro/planejamento
/financeiro/contabilidade
```

Preservar deep links existentes e redirects seguros. Não quebrar login/reset/session.

### `src/lib/eva/v11/modules.ts`

Estado: registry de módulos V11 com capabilities/flags/roles.

Ação: `ELEVATE`.

- usar como foundation de módulos;
- adicionar hubs/novas capabilities sem duplicar registry;
- não usar role isolada como autorização;
- módulos globais apenas hubs, não sitemap completo.

### `src/lib/eva/v11/planned-routes.tsx`

Estado:

- mapa `implemented` para telas atuais;
- `management.hr`, `management.franchises`, `franchise.bi` e `legal.tenders` ainda caem em `AutoModuleV11Page`;
- route guards/shells existentes devem ser preservados.

Ação: `REPLACE_TARGETS_ONLY`.

Substituir os quatro AutoModules por workspaces dedicados. Adicionar novos workspaces ao registry/guards, não hardcodar bypass no App.

### `src/components/AppSidebar.tsx`

Estado:

- rail + drawer;
- V11SidebarModules;
- Academy ainda chama `academy-sso-handoff` e redireciona externamente.

Ação: `ELEVATE`.

- navegar Academy internamente;
- migrar navegação para hubs por papel;
- manter mobile/drawer;
- não duplicar subrotas de todos os workspaces.

### `src/components/AppLayout.tsx`

Estado:

- header/breadcrumb;
- botão de busca com texto “Busca global em breve”;
- sino sem Notification Center funcional.

Ação: `ELEVATE`.

- Universal Search;
- Command Palette;
- Notification/Action Center;
- company/product context e explain-current-scope;
- keyboard shortcuts/acessibilidade.

## 3. Início e Trabalho

### `src/pages/Dashboard.tsx`

Estado: cards/read models e alertas, sem command loop completo.

Ação: `ELEVATE_TO_EXECUTIVE_COMMAND_CENTER`.

- prioridades e exceptions;
- CTAs para Action Center/Customer360/Finance/Incidents/Integrations;
- dados `N/D` quando sem fonte;
- nenhuma lógica financeira inventada no frontend.

### Novos targets

```text
src/pages/v11/ExecutiveCommandCenterV11Page.tsx
src/pages/v11/WorkActionCenterV11Page.tsx
src/pages/v11/StrategyWorkspaceV11Page.tsx
src/pages/v11/PortfolioProjectsV11Page.tsx
src/components/eva/work/*
src/lib/eva/commands/*
src/lib/eva/events/*
```

Paths são candidatos; primeiro reconciliar estrutura equivalente.

## 4. CRM e Customer360

### `src/pages/CrmPage.tsx`

Ação: `KEEP_AND_ELEVATE`.

Preservar pipeline/kanban/operation. Integrar lifecycle, score/NBA, proposal, CS signals, attribution, command path e Customer360.

### `src/components/crm/LeadSheet.tsx`

Estado:

- tabs Details, Conversation, Tasks, ERP e History;
- já agrega lead, messages, tasks e ERP;
- atualiza `crm_leads` diretamente no browser.

Ação: `EXTEND_TO_CUSTOMER360_AND_REMOVE_SENSITIVE_DIRECT_WRITES`.

- manter component ou dividir sem duplicar CRM;
- adicionar identidade/consent, journeys, proposal/contract, finance, onboarding, support/CS, billing/renewal e event timeline;
- substituir updates diretos por commands/RPCs;
- preservar optimistic UX somente após command contract/idempotency.

### CRM config / proposals / acquisition / partners

Criar ou materializar:

```text
src/pages/v11/Customer360V11Page.tsx
src/pages/v11/CrmConfigurationV11Page.tsx
src/pages/v11/ProposalsV11Page.tsx
src/pages/v11/AcquisitionWorkspaceV11Page.tsx
src/pages/v11/PartnerChannelWorkspaceV11Page.tsx
src/lib/eva/customer/*
src/lib/eva/acquisition/*
```

Reutilizar tabelas CRM e campaign authorities; não criar segundo lead/customer table.

## 5. Inbox, handoff, campanhas e operação

### Existentes

- `src/pages/InboxPage.tsx`;
- `src/pages/TransfersPage.tsx`;
- `src/pages/CampaignManagerPage.tsx`;
- `src/pages/BlastsPage.tsx`;
- `src/pages/NewBlastPage.tsx`;
- `src/pages/BlastDetailPage.tsx`;
- `src/pages/SalesChannelsPage.tsx`;
- `src/pages/DevicesPage.tsx`;
- `src/pages/ChipWarmupPage.tsx`;
- `src/pages/ProspectingPage.tsx`;
- `src/pages/AppointmentsPage.tsx`;
- `src/pages/ReportsPage.tsx`;
- `src/pages/EmailCampaignsPage.tsx`.

Ação: `KEEP_AND_BIND_TO_SINGLE_DISPATCH_EVENT_AND_CONTROL_TOWER`.

Fechar:

- consent/suppression;
- human requested/handoff SLA;
- approval/preflight/canary;
- effect lock/receipt/reconciliation;
- pause/stop/safe retry;
- attribution/event metrics;
- operational status truthfulness.

### Novos targets

```text
src/pages/v11/OperationsControlTowerV11Page.tsx
src/pages/v11/PostSaleWorkspaceV11Page.tsx
src/pages/v11/SupportWorkspaceV11Page.tsx
src/pages/v11/BillingOperationsV11Page.tsx
src/components/eva/operations/*
```

## 6. Agents, Orquestra e Workflows

### `src/pages/Agents.tsx`

Estado:

- lista/filter/edit/status;
- update direto em `agents`;
- hard delete direto;
- sem lifecycle de versão/eval/publish.

Ação: `ELEVATE_TO_AGENT_FACTORY`.

- agente lógico + versions;
- draft/test/approve/shadow/canary/active/retired;
- commands server-side;
- hard delete proibido para referenciado;
- evals/graders/champion-challenger/rollback.

### `src/pages/AgentWizard.tsx`

Ação: `KEEP_UX_REWORK_PERSISTENCE_TO_VERSIONED_COMMANDS`.

### `src/pages/v11/OrchestraV11Page.tsx`

Estado: explicitamente read-only/planejado; sem tool execution/config.

Ação: `REPLACE_WITH_FUNCTIONAL_CONTROL_PLANE`.

### Rehearsal harvest

- `src/config/orchestrator/*`;
- `src/lib/orchestrator/*`;
- tests T01–T30/shadow/replay;
- harvest seletivo da branch rehearsal; zero merge global.

### Novos targets

```text
src/pages/v11/WorkflowStudioV11Page.tsx
src/pages/v11/WorkflowRunsV11Page.tsx
src/components/eva/workflows/*
src/lib/eva/workflows/*
```

## 7. Integrações e MCP

### `src/pages/v11/AdminIntegrationsV11Page.tsx`

Estado:

- readiness read-only;
- somente Salvy e Voice;
- declara que não conecta/ativa/configura.

Ação: `REPLACE_WITH_UNIVERSAL_FUNCTIONAL_CONTROL_PLANE`.

### `src/pages/ConnectPage.tsx`

Estado: URL MCP + instruções externas.

Ação: `ABSORB_INTO_INTEGRATIONS_MCP_TAB`.

### Targets

```text
src/pages/v11/IntegrationsControlCenterV11Page.tsx
src/pages/v11/McpControlPlaneV11Page.tsx
src/pages/v11/NotionIntegrationV11Page.tsx
src/components/eva/integrations/*
src/lib/eva/integrations/*
src/lib/eva/mcp/*
```

Reutilizar MCP prebuilds. Status real via health/readiness/smoke; zero secret no browser.

## 8. Governança, dados, segurança e contratos

Targets:

```text
src/pages/v11/GovernanceWorkspaceV11Page.tsx
src/pages/v11/DataGovernanceV11Page.tsx
src/pages/v11/SecurityCenterV11Page.tsx
src/pages/v11/RolloutSwitchboardV11Page.tsx
src/pages/v11/ContractsObligationsV11Page.tsx
src/components/eva/governance/*
```

Reutilizar Policy/Knowledge/Offer/Brand/Agent/Integration/Incident registries. Não criar engines paralelos.

## 9. Produtos, Pessoas, Academy e Clínica

### Produtos

Promover prebuild multiproduct para caminhos atuais reconciliados:

- product registry/context/access;
- `/produtos` e readiness;
- Product Launch Broker;
- product-linked Academy/CRM/Finance.

### People/RH/Franchises/BI/Tenders

Substituir AutoModule targets por:

```text
HrWorkspaceV11Page
FranchiseManagementV11Page
FranchiseBiV11Page
TendersWorkspaceV11Page
PeopleHubV11Page
```

### Academy

Harvest seletivo da rehearsal/PRs antigas:

- quiz/simulation/training/certification;
- routes/progress/content;
- reescrever auth/guards conforme Supabase atual;
- retirar external handoff do normal flow.

### Clinic

Criar admin control, patient identity mapping e reconciliation sem prontuário no CRM.

## 10. Finance

### Existente funcional

- `src/pages/v11/finance-operation/FinanceOperationPage.tsx` possui commands internos de contrato, recebimento, despesa e aprovação;
- preservar capability checks, empresa scope e ausência de provider real;
- elevar para Command Bus/Event/Audit comum.

### Existente read models

- `FinanceManagementV11Page`;
- `FinanceCashV11Page`;
- DRE/Budget/Debt/Centers/Units/People pages;
- preservar read models, remover cálculo oculto no frontend.

### Adicionar

```text
src/pages/v11/finance-workspace/TreasuryV11Page.tsx
src/pages/v11/finance-workspace/CollectionsV11Page.tsx
src/pages/v11/finance-workspace/SuppliersV11Page.tsx
src/pages/v11/finance-workspace/FinanceDocumentsV11Page.tsx
src/pages/v11/finance-workspace/MonthCloseV11Page.tsx
src/pages/v11/finance-workspace/IntercompanyV11Page.tsx
src/pages/v11/finance-workspace/PlanningScenariosV11Page.tsx
src/pages/v11/finance-workspace/AccountingBridgeV11Page.tsx
src/lib/eva/finance/commands/*
src/lib/eva/finance/events/*
```

Reutilizar `eva_finance_*`; nenhuma segunda tabela/ledger sem prova de necessidade aditiva.

## 11. Settings e direct browser writes

### `src/pages/SettingsPage.tsx`

Estado: perfil, plano, blacklist; updates/inserts/deletes diretos.

Ação:

- manter conta/preferências pessoais;
- mover suppression empresarial para CRM/Communication;
- commands para mutações sensíveis;
- não usar Settings como control plane geral.

### Varredura obrigatória

Buscar `.from(...).insert/update/delete/upsert` no frontend e classificar:

```text
SAFE_PERSONAL_OR_NON_SENSITIVE
MIGRATE_TO_COMMAND
DENY_AS_BROWSER_MUTATION
```

Target final: zero escrita direta sensível.

## 12. Command/Event target architecture

Candidatos, sujeitos a reconciliação com estrutura atual:

```text
src/lib/eva/context/*
src/lib/eva/commands/contracts.ts
src/lib/eva/commands/client.ts
src/lib/eva/events/contracts.ts
src/lib/eva/events/reason-codes.ts
supabase/functions/eva-command/index.ts ou RPCs específicas
supabase/migrations/<timestamp>_eva_context_command_event_foundation.sql
supabase/tests/database/*command*event*.test.sql
tests/unit/*command*event*.test.ts
```

Não criar uma Edge Function monolítica se RPCs/domínios específicos forem mais seguros. O contrato comum é obrigatório; a materialização deve respeitar authorities atuais.

## 13. Strategy, portfolio, acquisition e contracts

Targets:

```text
StrategyWorkspaceV11Page
PortfolioProjectsV11Page
AcquisitionWorkspaceV11Page
ContractsObligationsV11Page
```

Vincular ao Notion apenas como colaboração/documentação governada; estados, commands, budgets e metrics ficam na EVA.

## 14. QA e path ownership

### H1

Auth/membership/capability/RLS/Context — merge serial Terra/Luna A.

### H2

Migrations/schema — timestamps reservados por Terra.

### H3

Orquestra/Dispatch/Effects/MCP/Workflows — merge serial Luna B/C.

### H4

Finance/Treasury/Close/Intercompany — merge serial Luna D.

### H5

Routes/sidebar/product/hubs — merge serial depois de route map.

### H6

Command/Event/Customer360 lifecycle — merge serial Luna A/B/C.

### H7

Security/privacy/secrets/retention — review Sol + Terra.

## 15. Definition of Done deste mapa

O executor começa com esta classificação e somente refaz inventário se o path mudou ou surgiu evidência contraditória.

```text
CURRENT CODE REUSED
+ TARGET PATHS RESERVED
+ MUTATIONS CONVERTED TO COMMANDS
+ GENERIC/READONLY SURFACES REPLACED
+ NEW ROUTES GROUPED BY HUB
+ TESTS/EVIDENCE
```

Este mapa não autoriza copiar caminhos cegamente; autoriza evitar redescoberta e orientar o delta.
