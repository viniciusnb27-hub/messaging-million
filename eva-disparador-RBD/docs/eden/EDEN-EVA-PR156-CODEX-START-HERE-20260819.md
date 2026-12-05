# EVA / ÉDEN — PR #156 — CODEX START HERE — 2026-08-19

## Missão

Executar somente o restante não provado da PR #156, com **zero retrabalho e mínimo consumo de créditos**.

Branch única:
`prep/eva-full-eden-under10-20260818`

Estado:
`IMPLEMENTATION_MATERIALIZED_PENDING_SAME_SHA_PROOF`

Já PASS no SHA de implementação `3c229e1d14d03a96c4afebb97ed169db4fd2a285` — **não repetir por padrão**:

- NAV;
- human-readiness 8 testes;
- Academy 8/8;
- Orquestra materialization;
- Orquestra unit 13 testes;
- 8 agentes canônicos;
- default mode off / external effects false;
- Deno dirigido de `process-message-worker` + `sales-orchestrator-shadow`.

## Único comando agora

```bash
bash scripts/eden/eva-pr156-remaining-only.sh all
```

O wrapper faz sozinho:

1. precheck Supabase CLI + Docker;
2. DB reset + replay migrations + pgTAP;
3. validators restantes de Éden/Finance/Clinic/operating core;
4. preflight;
5. warmup idempotente;
6. **uma única tentativa pesada de `CERTIFY_FULL`**;
7. receipt compacto;
8. evidence pack same-SHA com hashes + tails mínimos dos logs executados.

O runner interno de validação chamado pelo wrapper é:

```text
scripts/eden/eva-pr156-codex-validate-only.sh
```

Logs longos ficam em `.artifacts`; não despejar no chat.

Se não houver runner DB descartável/reset-capable: sair imediatamente com `DB_ENV_BLOCKED`. Não substituir DB reset/pgTAP por SQL remoto em produção.

## Se falhar

Devolver somente:

- a linha compacta `PR156_REMAINING_FAIL...` ou `PR156_CERTIFY_FAILED...`;
- `.artifacts/pr156-validate/failure-<SHA>.json`, se existir.

Não fazer discovery. Não analisar logs amplamente. Não repetir gate PASS. A correção será roteada pelo Éden/Chat Pro.

Agentes: 1 Terra coordena; no máximo 1 Luna por falha independente; Sol proibido.

## Se retornar `PR156_REMAINING_ONLY_PASS`

**PARE. Não feche proof ledgers, não gere seal e não faça deploy nesta execução.**

Devolva somente o conteúdo integral de:

```text
.artifacts/pr156-remaining/receipt-<HEAD_SHA>.json
.artifacts/pr156-remaining/evidence-pack-<HEAD_SHA>.json
```

O Chat Pro/Éden fará a reconciliação de QA/LANE/HOTSPOT/Clinic/Finance/FINAL-STATE e preparará o seal sem gastar créditos desta conta.

Depois, em uma execução futura e somente após o Éden registrar `SEALED_FULL_EDEN_PREBUILD_CERTIFIED`, o Codex poderá ser usado novamente para o mínimo inevitável: final seal/drift + exact-SHA staging + release + smoke, seguindo `docs/eden/EDEN-EVA-PR156-POST-SEAL-RELEASE-HANDOFF-20260819.txt` e `docs/production-release-runbook.md`.

## Regras de economia

- sem discovery;
- sem releitura do Éden inteiro;
- sem reimplementação W1–W6;
- sem repetir NAV/Academy/Orquestra/Deno;
- sem segunda certificação pesada antes de corrigir receipt real;
- `startup_failure` do Actions antes de jobs não é falha da aplicação;
- produção nunca é alterada antes do seal.

Estimativa canônica de execução direta: `15–30 min` caminho limpo; `30–90 min` com pequenas correções reais.

Resposta desta execução: apenas failure receipt, ou receipt + evidence pack.
