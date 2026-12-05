---
id: EDEN-EVA-NOTION-MCP-GOVERNED-IN-SCOPE-20260817
status: CANONICAL_SCOPE_AMENDMENT
parent_authority: EDEN-EVA-ONE-SUPER-EXECUTION-MAX-20260817
incorporated_by_manifest: eva-one-super-execution-max-20260817.yaml
machine_overlay: specs/eva-mcp-live-clients-overlay-20260817.yaml
integration_control_center: EDEN-EVA-INTEGRATIONS-CONTROL-CENTER-20260817.md
owner: Eden / Terra
priority: P0_MAXIMUM_EXECUTION
notion_part_of_eva: true
notion_mcp_live_target: true
chatgpt_mcp_live_target: true
codex_mcp_live_target: true
eva_internal_mcp_live_target: true
eva_mcp_runtime_must_start_healthy: true
integrations_control_center_in_scope: true
generic_unknown_mcp_live: false
eden_remains_canonical: true
---

# EVA — MCP + Notion + ChatGPT + Codex obrigatórios na Super Implementação

## 1. Decisão executiva

A Super Implementação deve entregar o MCP da EVA funcionando de verdade e integrado, na largada, com quatro clientes/conexões obrigatórios:

```text
EVA_INTERNAL
NOTION
CHATGPT
CODEX
```

A política correta é:

```text
EVA_INTERNAL = LIVE_REQUIRED
NOTION = LIVE_GOVERNED_REQUIRED
CHATGPT = LIVE_GOVERNED_REQUIRED
CODEX = LIVE_GOVERNED_REQUIRED
GENERIC_UNKNOWN_MCP = DEFAULT_DENY
OTHER_EXTERNAL_MCP = DEFAULT_OFF_UNTIL_REGISTERED_AND_APPROVED
```

Esta decisão substitui qualquer referência anterior onde `CHATGPT`, `CODEX` ou `NOTION` apareçam como `default_off` dentro do manifesto-base.

A precedência máquina específica está em:

```text
docs/eden/specs/eva-mcp-live-clients-overlay-20260817.yaml
```

## 2. Conta Notion alvo

A conexão Notion observada e autenticada no ambiente atual é:

- nome: `Yatta Tecnologia`;
- email: `yattatecnologia@gmail.com`.

Usar essa conta/workspace operacional como alvo. Não criar conta ou workspace paralelo apenas para a EVA.

## 3. Arquitetura

```text
EDEN / GitHub canonical truth
        |
        v
Policy + Knowledge + Offer + Brand + Agent Registries
        |
        v
EVA MCP Control Plane / Gateway
   |        |        |        |
   v        v        v        v
INTERNAL  NOTION   CHATGPT   CODEX
```

O Éden/GitHub continua autoridade canônica de regra de negócio, arquitetura, escopo e decisão.

## 4. MCP Control Plane obrigatório

Promover para runtime:

- gateway MCP único da EVA;
- server registry;
- client registry;
- tool registry;
- tool packs;
- Agent Registry binding;
- tenant/empresa/produto/agente/capability enforcement;
- Policy Arbiter binding;
- temporary grants;
- dry-run;
- explain-why/reason codes;
- timeout/retry/deadline;
- circuit breaker CLOSED/OPEN/HALF_OPEN;
- cycle detection;
- cost/rate/execution budgets;
- audit/trace/correlation/receipt;
- kill switches;
- data minimization;
- injection-defense boundary;
- cross-tenant/cross-product negatives;
- secrets server-only.

A simples existência de `/mcp` nunca prova funcionamento.

## 5. Definition of Done MCP

Para a Super Implementação terminar, buscar estados reais:

```text
EVA_MCP_INTERNAL_LIVE_HEALTHY
EVA_MCP_NOTION_LIVE_GOVERNED
EVA_MCP_CHATGPT_LIVE_GOVERNED
EVA_MCP_CODEX_LIVE_GOVERNED
EVA_INTEGRATIONS_CONTROL_CENTER_READY
```

`LIVE_HEALTHY` exige:

```text
liveness PASS
+ readiness PASS
+ registries loaded
+ policy/capability enforcement active
+ auth/handshake valid
+ directed smoke PASS
```

Se um cliente exigir consentimento OAuth/conector externo, completar o handshake real durante a Super Implementação quando tecnicamente possível. Se o produto exigir confirmação humana externa que não possa ser automatizada, registrar especificamente esse handshake pendente; não falsificar `LIVE_HEALTHY`.

## 6. Central de Integrações

A área `Integrações` passa a ser o control plane visual da EVA.

Rota alvo:

```text
/integracoes
```

A rota antiga `/connect` deve ser absorvida/redirecionada, não permanecer como control plane concorrente.

A UI obrigatória está detalhada em:

```text
docs/eden/EDEN-EVA-INTEGRATIONS-CONTROL-CENTER-20260817.md
```

Cards obrigatórios:

- MCP EVA;
- Notion;
- ChatGPT;
- Codex;
- ElevenLabs;
- Salvy;
- WhatsApp;
- Email;
- financeiro externo.

O card MCP EVA deve mostrar status real `FUNCIONANDO | DEGRADADO | NAO_FUNCIONANDO`, liveness/readiness, SHA, registries, tools, agentes, latência, erros, circuit state, última chamada e kill switch.

O card Notion deve mostrar conexão/workspace, OAuth, webhooks, sync inbound/outbound, filas/DLQ, tools, agentes, fontes autorizadas, candidate changes, divergências com Éden, circuit e kill switches separados de leitura/escrita.

Os cards ChatGPT e Codex devem mostrar handshake, status da conexão ao MCP EVA, última chamada, tools/scopes, latência, erro, circuit state, smoke e kill switch por client.

## 7. Notion como parte nativa da EVA

Notion é superfície operacional e de conhecimento, não segunda fonte de verdade.

### Governed read

Agentes autorizados podem pesquisar/ler páginas e databases permitidos.

### Governed write

Tools explicitamente allowlisted podem criar/atualizar conteúdo operacional, sempre com auditoria.

### Conteúdo canônico/sensível

Preço, comissão, política, segurança, produto, financeiro, identidade, tenant/capability, consentimento, privacidade e regra de negócio nunca sobrescrevem o Éden silenciosamente.

Fluxo:

```text
NOTION CHANGE
-> CANDIDATE_CHANGE
-> DIFF
-> POLICY DECISION
-> HUMAN/CLEVEL REVIEW quando exigido
-> EDEN DECISION/COMMIT
-> downstream sync
```

## 8. Notion sync e eventos

Implementar/promover:

- adapter MCP real;
- OAuth/token server-side;
- connection/workspace registry;
- tool discovery + allowlist;
- Knowledge/Offer/Brand bindings;
- source/hash/version/effective dates;
- decision lineage;
- governed read/write;
- webhook endpoint;
- assinatura/replay/dedupe;
- fetch-after-event;
- reconciliation;
- circuit/kill switch;
- PII/clinical minimization;
- injection defense;
- UNKNOWN sem blind retry em writes sensíveis.

## 9. Segurança

- zero segredo em frontend/log/trace;
- generic SQL MCP proibido;
- generic provider MCP proibido;
- servidor/tool/client desconhecido = deny;
- cross-tenant/cross-product widening = deny;
- produto não substitui membership/capability;
- dados clínicos não sincronizam para Notion por default;
- tool output é não confiável para decisões subsequentes;
- writes sensíveis idempotentes quando possível;
- kill switch imediato.

## 10. Testes mínimos adicionais

Além de T-MCP-01..30 e NOTION-01..25:

```text
MCP-LIVE-01 EVA internal live smoke
MCP-LIVE-02 Notion governed live smoke
MCP-LIVE-03 ChatGPT governed live smoke
MCP-LIVE-04 Codex governed live smoke
MCP-LIVE-05 unknown client denied
MCP-LIVE-06 unknown server denied
MCP-LIVE-07 unknown tool denied
MCP-LIVE-08 UI cannot report healthy from route presence only
MCP-LIVE-09 secrets never rendered in integrations UI
MCP-LIVE-10 client kill switch blocks immediately
```

## 11. Regra de tempo

SUB10 não limita esta decisão.

Prioridade:

```text
COMPLETUDE
> SAFETY / PRIVACY / SECURITY
> CORRECTNESS
> QA / EVIDENCE
> SPEED
```
