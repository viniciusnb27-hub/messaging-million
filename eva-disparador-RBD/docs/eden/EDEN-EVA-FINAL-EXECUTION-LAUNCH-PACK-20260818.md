---
id: EDEN-EVA-FINAL-EXECUTION-LAUNCH-PACK-20260818
status: EXECUTION_HANDOFF_READY
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
owner: Eden / Terra
prepared_at: 2026-08-18
---

# EVA — Launch Pack final sem redescoberta

## Comando inicial canônico

```bash
bash scripts/eden/eva-final-business-operating-system.sh check
```

Esse runner superior valida todos os componentes obrigatórios e chama internamente o runner detalhado. Não iniciar pelo runner detalhado isolado.

Se passar, Terra faz **uma única captura volátil** da produção, grava evidence IDs e distribui um fact pack comum. Não investigar novamente fatos estáveis.

## Autoridades de leitura

1. `AGENTS.md`;
2. `docs/eden/EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818.md`;
3. `docs/eden/specs/eva-final-business-operating-system-20260818.yaml`;
4. componentes obrigatórios apontados pelo manifesto superior:
   - execução detalhada;
   - business operating system overlay;
   - regras finais;
   - telas funcionais;
   - estratégia/portfólio/aquisição/contratos;
   - mapa de código;
   - matriz de navegação;
   - Finance e Security;
5. `docs/eden/EDEN-EVA-PRODUCTION-EXECUTION-CACHE-20260818.md`;
6. este launch pack.

Abrir backlog, PRs, V12 históricos e prebuilds somente por referência explícita da lane. São harvest/evidência, não autoridade concorrente.

## Modelo funcional

```text
C-LEVEL CONTROLA A EVA
→ ÉDEN PRESERVA A VERDADE E AS REGRAS
→ EVA RESOLVE CONTEXTO, POLICY, ORÇAMENTO E CAPACIDADE
→ EVA COORDENA PESSOAS, AGENTES, WORKFLOWS E INTEGRAÇÕES
→ COMMANDS/EVENTS/RECIBOS/MÉTRICAS PROVAM O RESULTADO
→ EVA RECONCILIA, ALERTA, BLOQUEIA E APRENDE
```

Nenhum domínio de controle termina como dashboard genérico/read-only.

Toda mutação sensível exige:

```text
CONTEXT
+ COMMAND SERVER-SIDE
+ CAPABILITY/POLICY
+ IDEMPOTENCY/TRANSACTION
+ STATE TRANSITION
+ EVENT/REASON
+ AUDIT/RECEIPT
+ RECONCILIATION
+ TESTS
```

## Capacidades recuperadas

Não omitir:

- Context Engine;
- Command Bus;
- Event Ledger/Reason Registry;
- Customer360/Timeline;
- Search/Command Palette;
- Action Center/Notifications;
- Control Tower;
- Workflow Studio;
- Agent Factory versionada/evals/canary/rollback;
- Customer Success/suporte/cobrança/renovação/expansão;
- parceiros/campo/aquisição;
- Data Quality/Entity Resolution;
- Feature/Effect Rollout;
- estratégia/objetivos/portfólio/projetos/sprints;
- aquisição/conteúdo/experimentos;
- contratos/obrigações/renovações;
- Finance O2C/P2P/despesas/ativos/rateios/Treasury/close/fiscal/intercompany/scenarios;
- Security Center.

Nenhuma vira “melhoria futura” ou “usar o Notion depois”.

## Fatos congelados

- repo: `yattatecnologia-stack/eva-disparador`;
- Supabase: `cuzhggjtfamlhdvbzafj`;
- readyz: `https://crm.yattatecnologia.com/readyz`;
- release por SHA imutável;
- source: `/opt/evadisparador/release-source`;
- releases: `/opt/evadisparador/releases/<sha>`;
- um web + um scheduler no mesmo SHA;
- CRM: `crm_leads`;
- pipeline: `pipeline_stages`;
- teams: `commercial_teams`;
- Finance V11: ledger único;
- Supabase Auth: identidade única;
- Portal/Central não volta como login;
- Context/Command/Event, MCP, dispatch, policy e product authorities são únicos;
- Éden/GitHub é verdade canônica; Notion é superfície governada;
- external effects são gates granulares.

## Captura única

```text
CURRENT_MAIN_SHA
CURRENT_PRODUCTION_SHA
CURRENT_WEB/SCHEDULER
CURRENT_PROXY ROUTES
REMOTE MIGRATIONS
REMOTE EDGE/JWT
RLS/GRANTS/SECURITY DEFINER/HELPERS/CAPABILITIES
CURRENT EFFECT/FINANCE FLAGS + AUDIT
CURRENT HISTORICAL SECURITY FINDINGS STATUS
FREE MIGRATION TIMESTAMPS
TARGET PATH OWNERSHIP H1-H7
GLOBAL HUB + FUNCTIONAL ROUTE MAP
```

Depois disso, **Nenhuma Luna repete** inventário global sem finding contraditório com evidência.

## Estratégia Git

`batch/rehearsal-eva-full-20260817` está divergida de `main`.

- merge/rebase global: **PROIBIDO**;
- harvest seletivo;
- usar Academy, Orquestra, Seller, Finance, Treasury, Dispatch, ElevenLabs e Salvy somente quando superiores;
- capacidades V12 são requisitos, não autorização para restaurar arquitetura antiga;
- PR antiga: harvest → tiny adapt → testes atuais → arquivar sem merge.

## Lanes

### Luna A — Contexto, cliente, produto, aquisição e pessoas

Context Engine, Identity/AuthZ, Product, CRM/Customer360, proposals, partner/field, aquisição/conteúdo, seller, Academy, Clinic/Patient, consent/handoff, onboarding, CS/support e Cardápio.

### Luna B — Commands, Events, Agents, Workflows e Governança

Command Bus, Event/Reason, Policy/Knowledge/Brand, Agent Factory, Orquestra, Workflow Studio, MCP/Notion/GPT/Codex, Integrações, Search, Action Center, Data Quality, Rollout, templates/versions de contratos e obligation notifications.

### Luna C — Operação e efeitos

Dispatch/Effects, Control Tower, SLAs/handoffs/reprocess/reconciliation, Voice/ElevenLabs, Salvy/WhatsApp/Email, billing/post-sale workers shadow/gated.

### Luna D — Estratégia, projetos, Finance, gestão e segurança

Strategy/portfolio/projects/sprints, orçamento/capacidade/benefícios, Finance O2C/P2P/despesas/ativos/rateios/Treasury/collections/close/fiscal/intercompany/scenarios, contratos financeiros/obrigações, RH, Franquias, BI, Licitações, Incident/Retention/Purge, Security Center e qualidade.

### Terra

Fact pack, authorities/path/timestamps, strategy/decision lineage, barriers H1-H7, merge queue, integração dos ciclos, QA agregado, evidence index, SHA e Éden final.

### Sol

Review-only em auth/SSO, RLS/tenancy/SECURITY DEFINER, privacy, command/event authority, MCP trust, policy precedence, dispatch/effects, finance close/distribution/double-spend, contract privacy/access, campaign claims e incident/restore.

## Promoção

```text
1 locate authority
2 compare delta
3 reuse current equivalent
4 harvest superior only
5 tiny adapt schema/RLS/capabilities/imports/timestamps
6 implement Context + Command + Event + Audit
7 implement functional UI/read model/reconciliation
8 directed + negative tests
9 serial hotspot integration
10 SHA/evidence
```

## QA final

- build/typecheck/lint;
- migrations/history/pgTAP;
- Edge/Deno/JWT;
- secret/dependency/SBOM;
- cross-tenant/product/capability;
- Command/Event contracts;
- Customer360/privacy;
- Lead-to-Cash;
- Service-to-Value;
- Procure-to-Pay;
- Record-to-Report/close;
- Strategy-to-Execution/project/benefit;
- Acquisition-to-Revenue;
- Contract-to-Obligation/Renewal;
- CS/support/billing;
- Workflow/Agent version/eval/canary;
- Search/Action Center;
- partner/acquisition;
- Finance close/intercompany/distribution/assets/allocations;
- Security Center e achados históricos;
- T01–T30;
- MCP/Notion negatives/smokes;
- race/load/cycle;
- zero raw audio;
- no second authority;
- no sensitive direct browser write;
- no generic/read-only control domain;
- external effects fail-closed;
- readyz/SHA/evidence.

## Estado final

```text
EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS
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

O restante só pode ser `EXTERNAL_GATE`, `REAL_TEST` ou decisão explícita de produto/segurança.
