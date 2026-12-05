---
id: EDEN-EVA-ORCHESTRATOR-UNDER10-POSTMERGE-OVERRIDE-20260818
status: CANONICAL_POSTMERGE_EXECUTION_OVERRIDE
owner: Eden / Terra
created_at: 2026-08-18
parent_authority: EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818
machine_override: docs/eden/specs/eva-orchestrator-under10-postmerge-override-20260818.json
final_runner: scripts/eden/eva-orchestrator-under10-postmerge-final.sh
hard_ceiling_seconds: 600
external_effects: OFF
---

# EVA Orchestrator Under-10 — override canônico pós-merge

## 1. Motivo

A cápsula foi originalmente selada contra a `main` anterior ao próprio PR. Depois do merge, a `main` avança naturalmente pelos arquivos bootstrap da cápsula. Exigir igualdade literal com o SHA anterior bloquearia a execução que o próprio PR preparou.

Este override não libera drift genérico. Ele permite somente o delta produzido pelos arquivos da própria cápsula e mantém `NO_GO` para qualquer mudança externa.

## 2. Autoridade final de execução

Depois do merge na `main`, o comando único é:

```bash
bash scripts/eden/eva-orchestrator-under10-postmerge-final.sh execute
```

Validação sem materialização:

```bash
bash scripts/eden/eva-orchestrator-under10-postmerge-final.sh check
```

Simulação do cenário pós-merge durante CI:

```bash
bash scripts/eden/eva-orchestrator-under10-postmerge-final.sh simulate-postmerge
```

## 3. Como o guard funciona

Antes de delegar ao runner selado, o guard confirma:

```text
base SHA é ancestral do HEAD
+ base SHA é ancestral da main remota
+ delta base → HEAD contém somente namespace da cápsula
+ delta base → main contém somente namespace da cápsula
+ HEAD deriva da main quando ambos já avançaram
```

Namespaces permitidos:

```text
.github/workflows/eva-orchestrator-under10-*
docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-*
docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-*
docs/eden/specs/eva-orchestrator-under10-*
docs/eden/prebuild/orchestrator-under10/**
scripts/eden/eva-orchestrator-under10*
scripts/eden/materialize-eva-orchestrator-under10*
scripts/eden/finalize-eva-orchestrator-under10.mjs
scripts/eden/normalize-eva-orchestrator-under10-postbuild.sh
quatro rotas MCP normalizadas e seladas
```

Qualquer outro arquivo produz:

```text
NO_GO_CAPSULE_DRIFT
```

## 4. Segurança preservada

O guard pós-merge não altera:

- Supabase Auth, login, sessão, callbacks ou SSO;
- agente legado, prompt ou binding ativo;
- WhatsApp, email, Salvy ou voz;
- checkout, Pix ou pagamento real;
- finance posting ou sales commission;
- migration ou Edge Function remota;
- limite de um agente customer-facing por turno;
- auditor com zero efeito;
- regra `UNKNOWN` sem retry cego.

O runner continua default-off e o resultado máximo autorizado permanece:

```text
SALES_AUTONOMY_SHADOW_READY
```

## 5. Precedência

Este documento substitui somente o ponteiro de **execução final pós-merge** do documento pai. Todo o restante da autoridade, catálogo, conteúdo, hashes, prompts, evals, tests, gates e stop conditions permanece íntegro.

```text
contract runner:
  scripts/eden/eva-orchestrator-under10.sh

pre-merge sealed runner:
  scripts/eden/eva-orchestrator-under10-final.sh

final post-merge runner:
  scripts/eden/eva-orchestrator-under10-postmerge-final.sh
```
