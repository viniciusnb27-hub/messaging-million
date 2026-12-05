# Inventário do que está fora do padrão (25/10/2026, main f5ac1ee2)

Fontes: `scripts/padrao-eva-baseline.json` (medido), `REVISAO-CODIGO.md`, PR #605 (código morto), `docs/quality-debt.md`, mapa de código morto de 16/10 (sessão código-morto).
Nada aqui foi removido. A Etapa 2 só executa depois do aviso da coordenadora e do OK do dono.

## Números medidos pelas travas

| Item                              | Hoje                                          | Onde                                                                                                                        |
| --------------------------------- | --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| Telas fora de `src/pages/v11`     | 40 arquivos (39 telas + `patient-portal.css`) | `src/pages/*`                                                                                                               |
| `any` explícito                   | 295 em 68 arquivos                            | `process-message` (41), `AgentWizard` (31), `SimulatorPage` (21), `BlastDetailPage` (11), `clinic-financial-plan-sync` (11) |
| Cor solta (paleta crua, hex, rgb) | 538 em 72 arquivos                            | `EvaLiveMapV11Page` (77), `patient-portal.css` (63), `lib/error-page.ts` (24), `Dashboard` (23), `DevicesPage` (17)         |
| "C-Level" em texto                | 5                                             | `CollaboratorBenefitCard`, `v11/api.ts`, `Agents` (motivos de auditoria gravados no banco: trocar com cuidado)              |
| Segredo em log de Edge            | 0                                             | —                                                                                                                           |

## 1. Telas legadas

As 39 telas de `src/pages` **não são cópias mortas**: a maioria é a única versão em uso (Inbox, CRM, Dispositivos, Disparos...). Duplicada de verdade é pouca coisa. Regra: **tela nova só v11; migrar uma a uma quando a v11 equivalente existir**, e a legada vira `<Navigate>`.

| Grupo                          | Telas                                                                                                                                                                                                                                                    | Proposta                                                                        |
| ------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------- |
| Casca ou já coberta pela v11   | `FinancePage` (24 l), `Dashboard` (/dashboard/operacional)                                                                                                                                                                                               | Redirecionar para a v11 (etapa 2)                                               |
| Não aparece em produção        | `LeadVaultPage` (726 l), `/sistema/infraestrutura` (v11), `EvaLiveMapV11Page` (flag `eva.live_map` nunca ligada), `AutoModuleV11Page` (sem rota; já no #605)                                                                                             | **Decisão do dono**: apagar ou ligar com dado real. Enquanto isso, escondidas   |
| Em uso, sem v11                | Inbox, Crm, Blasts/NewBlast/BlastDetail, CampaignManager, Devices, Agents/AgentWizard/Simulator, Reports/AiReports, Settings, AdminUsers, Logs, Transfers, Appointments, Prospecting, EmailCampaigns, SalesChannels, Marketplace, Connect, AiSetup, Eden | Não mexer agora. Migrar por área, na ordem do uso real, com e2e, um PR por tela |
| Login e portal (área sensível) | `Login`, `ResetPassword`, `FirstAccess`, `ClinicEntry`, `ClientHealthPortal`, `EmailPreferences`, `SharedReport`, `PublicSimulator`, `SelectEmpresa`, `NotFound`, `MobiMedical*`                                                                         | Ficam como estão; só com revisão humana                                         |

## 2. Código morto (REVISAO-CODIGO.md P7 e PR #605)

- #605 (aberto): −3.716 linhas (llm-gateway, unified, public-data, `auth-middleware`/`client.server` da Lovable, `AutoModuleV11Page`).
- Resto já provado morto pelo grafo de imports (~46 arquivos): Orquestrador Éden B (`src/lib/orchestrator`, `src/config/orchestrator`, ~4.000 l; sai junto com `scripts/eden/*orchestrator*`), "pista fake" do worker (~990 l), `useEvaLlmChat`, `v11/rules.ts`.
- mapa de código morto de 16/10 (sessão código-morto): ~37 workflows `*-once` e 10 scripts de uso único; pasta `recovery/` (precisa OK do dono); 6 edge functions aposentadas (só com OK; nunca apagar função remota).
- ~28 arquivos de teste cobrem só código morto e saem junto.

## 3. Estilos soltos

- 538 ocorrências de cor fora dos tokens. Começar por `Dashboard`, `DevicesPage`, `CampaignLaunchPanel`; `lib/error-page.ts` (HTML de erro do servidor) pode ficar como exceção documentada.
- `patient-portal.css` (63): tema próprio do portal; migrar para tokens só com revisão (área sensível).
- `EvaLiveMapV11Page` (77): some junto com a tela, se o dono decidir apagar.
- Classes `bg|text|border-(red|emerald|amber|blue|slate|gray)-NNN`: trocar por `destructive/success/warning/primary/muted` no PR de cada tela.

## 4. Regras duplicadas (um lugar por regra)

1. **Comissão em TS:** `v11/rules.ts`, `_shared/mobimedical-reseller-policy.ts`, edge `eva-revenda-commission-preview`, hook `useRevendaCommissionPreview` recalculam o que o SQL já calcula. Ficam só a prévia de faixas (`v11/api.ts`) e a multa de 30% (`patient-contract-client.ts`). Financeiro: revisão humana.
2. **Status do cliente:** espalhado (`financialStatus` + `billingMode`); passa a ser `eva_client_status` (frente Cortesia). Depois, remover cálculo de status nas telas.
3. **Wrappers de banco:** 12 `rpc<T>` idênticos e 18 `RpcInvoker`; 54 `functions.invoke` com o mesmo tratamento de erro → um `callRpc` central.
4. **Dinheiro em reais × centavos:** `crm_leads.value` e `crm_erp_commercial_integration.amount` em reais; o resto em `*_cents`.
5. **"Hoje" em UTC:** 91 usos de `current_date` no SQL → função única em `America/Sao_Paulo`.

## 5. Fora desta limpeza (coordenar)

`deploy-production.yml` com 2.301 linhas e testes que leem YAML como texto (REVISAO P1/P2); testes `.mjs` que não rodam (P6); `products/super-gestor` (60% do repo) pedindo repositório próprio (decisão do dono).

## Plano de limpeza priorizado (Etapa 2, PRs pequenos por área)

| #   | PR                                                                                   | Risco             | Depende de                             |
| --- | ------------------------------------------------------------------------------------ | ----------------- | -------------------------------------- |
| 1   | Mesclar #605 (código morto sem uso)                                                  | baixo             | revisão da coordenadora                |
| 2   | "C-Level" → "Diretoria" em strings de tela (não nos motivos já gravados)             | baixo             | —                                      |
| 3   | Cores soltas → tokens, tela a tela                                                   | baixo             | e2e 375 e 1440 px                      |
| 4   | Telas sem uso (Lead Vault, infraestrutura demo, Live Map): esconder e listar         | baixo             | **OK do dono**                         |
| 5   | `FinancePage` e `Dashboard` viram redirecionamento para a v11                        | médio             | v11 equivalente confirmada             |
| 6   | `callRpc` central e troca dos 12 wrappers                                            | médio             | —                                      |
| 7   | `any`: Edge de provedores primeiro, depois DTOs de telas; baseline diminui a cada PR | médio             | testes da borda                        |
| 8   | Orquestrador Éden B e workflows `*-once`                                             | médio             | **OK do dono**; coordenar scripts/eden |
| 9   | Motor de comissão em TS                                                              | alto (financeiro) | revisão humana                         |
| 10  | Telas em uso sem v11 (Inbox, Disparos, Dispositivos...) → v11                        | alto              | uma por vez, com e2e                   |

Regras da etapa 2: não remover nada sem aprovação do dono; quebrado que não interfere é escondido e listado; cada PR reduz a baseline (`--atualizar`).
