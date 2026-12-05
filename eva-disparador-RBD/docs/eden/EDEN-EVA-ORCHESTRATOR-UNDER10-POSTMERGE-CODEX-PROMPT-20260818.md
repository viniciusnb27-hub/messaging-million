---
id: EDEN-EVA-ORCHESTRATOR-UNDER10-POSTMERGE-CODEX-PROMPT-20260818
status: FINAL_EXECUTION_PROMPT
owner: Eden / Terra
parent_authority: EDEN-EVA-ORCHESTRATOR-UNDER10-POSTMERGE-OVERRIDE-20260818
hard_ceiling_seconds: 600
external_effects: OFF
---

# Codex — execução final pós-merge da Orquestra Under-10

Não faça nova descoberta, não redesenhe agentes, não reconcilie branches manualmente e não reescreva prompts. Toda a implementação previsível está codificada no materializador e protegida pelo selo.

## Comando único

```bash
bash scripts/eden/eva-orchestrator-under10-postmerge-final.sh execute
```

## Ordem mínima de leitura

1. `AGENTS.md`;
2. `docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md`;
3. `docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-POSTMERGE-OVERRIDE-20260818.md`;
4. `docs/eden/specs/eva-orchestrator-under10-postmerge-override-20260818.json`;
5. `docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-CI.json`.

## O runner fará

```text
validar que main/HEAD avançaram somente pelos arquivos da cápsula
→ liberar internamente o SHA-base antigo apenas para esse delta exato
→ materializar arquivos imutáveis M0/M1/Sales
→ gerar prompts, aliases, shadow router, migration e pgTAP
→ typecheck + 66 testes + build em paralelo
→ normalizar as quatro rotas MCP regeneradas pelo build
→ refazer e verificar o selo
→ executar 45 evals, package gate e gate superior do Éden
→ medir o relógio e falhar acima de 600 segundos
```

## Proibições

- não habilitar `canary`, `active`, real send ou real payment;
- não alterar o agente legado ou seu binding;
- não aplicar migration remota;
- não fazer deploy de Edge Function;
- não ignorar `NO_GO_CAPSULE_DRIFT`;
- não usar `EVA_UNDER10_ALLOW_BASE_DRIFT=1` manualmente fora do guard pós-merge;
- não retirar testes, evals, prompts ou conteúdo para ganhar tempo;
- não chamar `SALES_AUTONOMY_SHADOW_READY` de produção.

## Saída autorizada

```text
SALES_AUTONOMY_SHADOW_READY
```

Ou um `NO_GO_*` específico. Não force sucesso para cumprir o relógio.
