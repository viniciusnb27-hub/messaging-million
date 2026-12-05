---
id: EDEN-EVA-FINAL-NAVIGATION-MATRIX-20260818
status: MANDATORY_EXECUTION_INPUT
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
owner: Eden / Terra / UX
priority: P0_INFORMATION_ARCHITECTURE
---

# EVA — MATRIZ FINAL DE NAVEGAÇÃO E AGRUPAMENTO DE TELAS

## 1. Regra

A EVA deve parecer um sistema operacional do negócio, não uma lista de tecnologias ou páginas duplicadas.

```text
GLOBAL NAV = HUBS DE TRABALHO
DOMAIN NAV = SUBROTAS E AÇÕES
PUBLIC ROUTES = FORA DO SHELL AUTENTICADO
LEGACY/ALIAS = REDIRECT SEGURO
```

Hubs globais:

```text
Início                /gestao
Trabalho              /trabalho
Clientes & Vendas     /crm
Operação              /operacao
Financeiro            /financeiro/gestao
Pessoas               /pessoas
Produtos & Unidades   /produtos
Governança            /governanca
Minha Conta           /settings
```

## 2. Rotas públicas e de identidade

| Rota                      | Destino         | Decisão                                        |
| ------------------------- | --------------- | ---------------------------------------------- |
| `/login`                  | Identity        | KEEP; Supabase direto                          |
| `/reset-password`         | Identity        | KEEP                                           |
| `/email-preferences`      | Comunicação     | KEEP pública/tokenizada conforme contrato      |
| `/reports/shared/:token`  | Reports         | KEEP com token seguro, expiração e minimização |
| `/simulator/share/:token` | Simulador       | KEEP público conforme policy                   |
| `/selecionar-operacao`    | Context         | KEEP; seleção de empresa/operação              |
| `/`                       | Role-based home | ELEVATE redirect para hub correto              |

Portal Paciente permanece experiência separada com Supabase identity, não entra no backoffice shell.

## 3. Início e gestão executiva

| Rota atual           | Hub final        | Decisão                                    |
| -------------------- | ---------------- | ------------------------------------------ |
| `/dashboard`         | `/gestao`        | alias/redirect após elevar Command Center  |
| `/gestao`            | Início           | KEEP_AND_ELEVATE                           |
| `/gestao/metas`      | Pessoas/Strategy | KEEP deep link; integrar objetivos/targets |
| `/gestao/estrategia` | Início           | CREATE                                     |
| `/gestao/aprovacoes` | Trabalho         | deep link filtrado de `/trabalho`          |

## 4. Trabalho

| Rota                 | Conteúdo                   | Decisão                                           |
| -------------------- | -------------------------- | ------------------------------------------------- |
| `/trabalho`          | Action Center              | CREATE                                            |
| `/trabalho/projetos` | portfólio/projetos/sprints | CREATE                                            |
| `/notificacoes`      | notificações acionáveis    | CREATE; integrado a Trabalho                      |
| `/transfers`         | handoffs/transferências    | KEEP deep link; incorporar ao Action Center/Inbox |
| `/logs`              | logs/eventos autorizados   | KEEP deep link; agrupar em Operação/Governança    |

## 5. Clientes & Vendas

| Rota atual/nova      | Subárea                         | Decisão                                     |
| -------------------- | ------------------------------- | ------------------------------------------- |
| `/crm`               | pipeline/CRM                    | KEEP_AND_ELEVATE                            |
| `/crm/meu-dia`       | Seller Workspace                | KEEP                                        |
| `/seller`            | Seller Workspace                | KEEP redirect `/crm/meu-dia`                |
| `/gestao-comercial`  | CRM                             | KEEP redirect `/crm`                        |
| `/crm/clientes/:id`  | Customer360                     | CREATE; estende LeadSheet                   |
| `/crm/propostas`     | propostas/versionamento         | CREATE                                      |
| `/crm/parceiros`     | parceiros/campo                 | CREATE                                      |
| `/crm/aquisicao`     | aquisição/conteúdo/experimentos | CREATE                                      |
| `/crm/configuracoes` | pipeline/score/SLA/distribuição | CREATE                                      |
| `/prospecting`       | aquisição/prospecção            | KEEP deep link; agrupar em CRM/Aquisição    |
| `/appointments`      | agenda operacional              | KEEP; agrupar em CRM/Cliente sem prontuário |
| `/campaigns`         | campanhas                       | KEEP; agrupar em CRM/Aquisição              |
| `/canais-venda`      | canais/partners                 | KEEP; agrupar em CRM/Aquisição/Parceiros    |
| `/blasts`            | distribuição                    | KEEP; operação governada                    |
| `/blasts/new`        | campanha/distribuição           | KEEP                                        |
| `/blasts/:id`        | campanha/distribuição           | KEEP                                        |
| `/emails`            | campanhas email                 | KEEP; efeito gated                          |

## 6. Inbox e comunicação

| Rota                     | Hub final                    | Decisão                       |
| ------------------------ | ---------------------------- | ----------------------------- |
| `/inbox`                 | Clientes & Vendas / Operação | KEEP                          |
| `/inbox/:conversationId` | Customer/Conversation        | KEEP                          |
| `/devices`               | Operação / Integrações       | KEEP; provider/device control |
| `/warmup`                | Operação / Canais            | KEEP                          |

A navegação global pode destacar Inbox para sellers/supervisores sem criar um hub separado.

## 7. Operação

| Rota                      | Decisão                                               |
| ------------------------- | ----------------------------------------------------- |
| `/operacao`               | CREATE Control Tower                                  |
| `/operacao/pos-venda`     | CREATE CS/onboarding/renewal                          |
| `/operacao/suporte`       | CREATE support cases                                  |
| `/operacao/cobranca`      | CREATE billing operations/shadow                      |
| `/operacao?tab=queues`    | CREATE view                                           |
| `/operacao?tab=agents`    | CREATE view                                           |
| `/operacao?tab=workflows` | CREATE view                                           |
| `/operacao?tab=handoffs`  | CREATE view                                           |
| `/operacao?tab=readiness` | CREATE view                                           |
| `/operacao?tab=incidents` | CREATE view                                           |
| `/operacao?tab=events`    | CREATE Event Ledger view                              |
| `/reports`                | KEEP; agrupar em Operação/Reports Center              |
| `/reports/ai`             | KEEP; agrupar em Operação/Governança AI observability |

## 8. Agents, Orquestra e Workflows

| Rota atual/nova         | Hub final              | Decisão                                           |
| ----------------------- | ---------------------- | ------------------------------------------------- |
| `/agents`               | Governança / Operação  | KEEP_AND_ELEVATE Agent Factory                    |
| `/agents/new`           | Agent Factory          | KEEP, cria draft/version                          |
| `/agents/:id/edit`      | Agent Factory          | KEEP, edita draft/version                         |
| `/agents/:id/simulator` | Evals/Simulator        | KEEP_AND_ELEVATE                                  |
| `/agentes/orquestra`    | Governança             | REPLACE read-only por control plane               |
| `/agentes/workflows`    | Governança             | CREATE Workflow Studio                            |
| `/ajuste-ia`            | Governança/Agents      | ABSORB como config/eval/model routing ou redirect |
| `/marketplace`          | Governança/Integrações | KEEP; marketplace, não autoridade própria         |

Operação monitora runs; Governança configura/publica.

## 9. Integrações

| Rota atual/nova       | Decisão                               |
| --------------------- | ------------------------------------- |
| `/integracoes`        | CREATE control plane universal        |
| `/integracoes/mcp`    | CREATE                                |
| `/integracoes/notion` | CREATE                                |
| `/admin/integracoes`  | REDIRECT/ABSORB em `/integracoes`     |
| `/connect`            | REDIRECT/ABSORB em `/integracoes/mcp` |

Cards: EVA MCP, Notion, ChatGPT, Codex, ElevenLabs, Salvy, WhatsApp, Email, ERP, Finance providers, Telefonia e MobiPedidos.

## 10. Financeiro

### Rotas existentes

| Rota atual                        | Decisão                                                      |
| --------------------------------- | ------------------------------------------------------------ |
| `/financeiro`                     | KEEP shell/root                                              |
| `/financeiro/gestao`              | KEEP_AND_ELEVATE cockpit                                     |
| `/financeiro/operacao`            | redirect contratos                                           |
| `/financeiro/operacao/contratos`  | KEEP functional                                              |
| `/financeiro/operacao/receber`    | KEEP functional                                              |
| `/financeiro/operacao/pagar`      | KEEP functional                                              |
| `/financeiro/operacao/aprovacoes` | KEEP functional                                              |
| `/financeiro/pessoas`             | KEEP                                                         |
| `/financeiro/controle`            | KEEP                                                         |
| `/financeiro/dre`                 | KEEP                                                         |
| `/financeiro/centros`             | KEEP                                                         |
| `/financeiro/unidades`            | KEEP                                                         |
| `/financeiro/dividas`             | KEEP                                                         |
| `/financeiro/fluxo-caixa`         | KEEP_AND_ELEVATE diário/reconciliado                         |
| `/financeiro/orcamento`           | KEEP_AND_ELEVATE planejamento                                |
| `/financeiro/legado`              | KEEP redirect `/financeiro/pessoas`                          |
| `/financeiro/comissoes`           | KEEP redirect ou view dentro Pessoas, sem segundo engine     |
| `/erp/*`                          | KEEP redirect Finance contracts; retirar autoridade residual |

### Novas rotas agrupadas

| Grupo                     | Rotas                                                                             | Função                                                       |
| ------------------------- | --------------------------------------------------------------------------------- | ------------------------------------------------------------ |
| Treasury e liquidez       | `/financeiro/treasury`                                                            | contas, subcontas, wallet, reservas, transferências e runway |
| Receita e cobrança        | `/financeiro/cobranca`                                                            | aging, policies, disputes e shadow runs                      |
| Fornecedores e documentos | `/financeiro/fornecedores`, `/financeiro/documentos`                              | P2P, master data, NF, comprovantes, commitments e risco      |
| Despesas de pessoas       | `/financeiro/despesas`, `/financeiro/cartoes-adiantamentos`                       | reembolsos, cartões, adiantamentos e prestação de contas     |
| Ativos e rateios          | `/financeiro/ativos`, `/financeiro/rateios`                                       | CAPEX/prepaids/depreciação e shared-cost allocation          |
| Fechamento e consolidação | `/financeiro/fechamento`, `/financeiro/intercompany`, `/financeiro/contabilidade` | close/lock, due-to/from, fiscal/accounting export/tie-out    |
| Planejamento              | `/financeiro/planejamento`                                                        | budget, forecast e cenários                                  |

Todas permanecem no mesmo Finance V11 ledger/command/event authority.

## 11. Pessoas

| Rota atual/nova                  | Decisão                                                      |
| -------------------------------- | ------------------------------------------------------------ |
| `/pessoas`                       | CREATE hub                                                   |
| `/gestao/equipe`                 | KEEP_AND_ELEVATE                                             |
| `/gestao/rh`                     | REPLACE AutoModule                                           |
| `/gestao/metas`                  | KEEP                                                         |
| `/academy`                       | CREATE internal module                                       |
| `/admin/users`                   | KEEP; agrupar Pessoas/Acessos e endurecer command/capability |
| Academy sidebar external handoff | REMOVE normal flow                                           |

## 12. Produtos & Unidades

| Rota atual/nova         | Decisão                                  |
| ----------------------- | ---------------------------------------- |
| `/produtos`             | CREATE/Promote prebuild                  |
| `/produtos/mobimedical` | CREATE                                   |
| `/produtos/cardapio`    | CREATE readiness/gated                   |
| `/produtos/freemobi`    | CREATE readiness/gated                   |
| `/gestao/franquias`     | REPLACE AutoModule; deep link dentro hub |
| `/franquia`             | KEEP own-scope home                      |
| `/franquia/financeiro`  | KEEP                                     |
| `/franquia/bi`          | REPLACE AutoModule por BI dedicado       |

## 13. Governança

| Rota                    | Decisão                                      |
| ----------------------- | -------------------------------------------- |
| `/governanca`           | CREATE hub                                   |
| `/governanca/dados`     | CREATE                                       |
| `/governanca/seguranca` | CREATE                                       |
| `/governanca/rollout`   | CREATE                                       |
| `/governanca/contratos` | CREATE                                       |
| `/integracoes`          | deep link/hub integrado                      |
| `/agents`               | deep link/hub integrado                      |
| `/agentes/workflows`    | deep link/hub integrado                      |
| `/juridico/licitacoes`  | REPLACE AutoModule; agrupar Governança/Legal |

## 14. Clínica e paciente

| Rota            | Decisão                                            |
| --------------- | -------------------------------------------------- |
| `/clinica`      | CREATE admin/integration control                   |
| Portal Paciente | experiência separada; não duplicar dentro do shell |

## 15. Minha Conta e configurações

| Rota        | Decisão            |
| ----------- | ------------------ |
| `/settings` | KEEP personal-only |

Mover blacklist/suppression empresarial para CRM/Comunicação. Release diagnostics C-Level migra para Operação/Governança.

## 16. Rota não encontrada

`*` permanece `NotFound`, mas redirects conhecidos são definidos antes para não quebrar favoritos/deep links.

## 17. Regras de implementação

- não mostrar item sem capability/flag/product access;
- não inferir autorização apenas por role;
- breadcrumbs derivados do registry;
- hub mantém contexto empresa/produto/unidade;
- URL/filter/saved view preservados;
- mobile drawer com paridade desktop;
- cada redirect possui teste;
- nenhuma rota antiga volta a ser autoridade;
- nenhuma subrota sensível acessível por deep link sem guard;
- nenhum hub duplica a mesma autoridade visual.

## 18. Definition of Done

```text
every existing route classified
+ every new route owned
+ no duplicate visual authority
+ hubs role-based
+ redirects tested
+ functional screens replace generic/read-only targets
+ accessibility/mobile/deep-link guards
```
