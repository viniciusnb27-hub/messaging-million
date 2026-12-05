# EVA / ÉDEN — RELEASE CONTROL INDEX — 2026-08-20

Status: CANÔNICO PARA RELEASE PLANES E FECHAMENTO PR156
Owner: Éden / C-Level
Branch atual: `prep/eva-full-eden-under10-20260818`

## Entrada final da PR #156

Autoridade humana:
`docs/eden/EDEN-EVA-PR156-FINAL-5MIN-EXECUTION-PROMPT-20260819.md`

Autoridade machine-readable:
`docs/eden/specs/full-eden-under10/pr156-final-5min-execution-20260819.json`

Auditoria estática final registrada em:
`docs/eden/evidence/EDEN-EVA-PR156-STATIC-AUDIT-20260820.json`

Preflight barato obrigatório antes de lanes pesadas:

```bash
node scripts/eden/eva-pr156-final-static-preflight.mjs
bash scripts/eden/eva-pr156-node22-runtime-check.sh
```

Provas suplementares obrigatórias antes do fechamento dos ledgers:
`docs/eden/specs/full-eden-under10/pr156-final-supplemental-proof-gates-20260820.json`

Reconciliação da coordenação Sol:
`docs/eden/evidence/PR156-SOL-COORDINATION-RECONCILIATION-20260820.json`

Mapa de fechamento de proof ledgers:
`docs/eden/specs/full-eden-under10/pr156-proof-ledger-closure-map-20260819.json`

Evidence pack local content-addressed:
`scripts/eden/eva-pr156-build-evidence-pack.mjs`

Seal provenance-aware + legacy:
`scripts/eden/verify-eva-full-eden-under10-seal-v2.mjs`

Seal/drift final:
`scripts/eden/eva-full-eden-under5-final.sh`

## Três planos independentes

1. FRONTEND / UI
2. BACKEND SUBSTRATE
3. ACTIVATION

Documento de autoridade:
`docs/eden/EDEN-EVA-RELEASE-PLANES-20260819.md`

Registry canônico:
`docs/eden/specs/eva-release-activation-registry-20260819.json`

Estados permitidos:

- UI_AVAILABLE_BACKEND_PENDING
- BACKEND_READY_EFFECTS_OFF
- READY_FOR_ACTIVATION
- ACTIVE_GOVERNED
- SUSPENDED
- BLOCKED

Default institucional: `EXTERNAL_EFFECTS=false`.

## Frontend / UI

Preflight específico:
`scripts/eden/eva-pr156-ui-release-preflight.sh`

Deploy VPS UI-only:
`scripts/deploy-production-ui-only-vps.sh`

Workflow preparado:
`.github/workflows/deploy-production-ui-only-pr156.yml`

Smoke:
`scripts/eden/eva-pr156-ui-release-smoke.sh`

Rollback com verificação pública do release anterior:
`scripts/eden/eva-pr156-ui-release-rollback.sh`

Regra: UI deploy não aplica migrations, não deploya Edge Functions, não muda scheduler e não autoriza provider. Marcadores UI/env não substituem gates reais de backend.

## Backend Substrate

Package canônico do delta pós-W0:
`docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json`

Baseline de produção conhecido:
`20260817144519`

Dry-run gate:
`scripts/eden/eva-pr156-backend-substrate-dry-run.sh`

Edge deploy exato por manifesto:
`scripts/deploy-edge-functions-manifest.mjs`

Regras:

- pacote cobre 100% das migrations locais posteriores ao baseline conhecido;
- `supabase migration list --linked` antes do apply;
- `supabase db push --linked --dry-run` obrigatório;
- `--include-all` proibido;
- não reaplicar migrations W0/históricas;
- deploy somente das Edge Functions do manifesto;
- não prune de funções remotas inesperadas;
- backend deploy não ativa provider ou efeito real.

## Activation

Fonte:
`docs/eden/specs/eva-release-activation-registry-20260819.json`

Sem GO explícito do Product Owner para o módulo, activation não executa.

## Toolchain final

- Node real 22.x obrigatório para Vitest V8 coverage;
- shim `node -> bun` proibido para coverage;
- Bun requerido;
- Deno requerido;
- Docker requerido;
- Supabase CLI 2.111.0;
- Playwright Chromium requerido.

## Tempo

- sessão ideal: 300s;
- sessão desejada: até 1200s;
- certificação agregada final: teto 600s;
- seal/drift final: teto 300s;
- tempo nunca autoriza reduzir teste, segurança ou prova.

## Postura atual

- implementação materializada;
- auditoria estática final materializada e registrada, sem promover runtime PASS;
- Frontend/UI: READY_FOR_FINAL_EXECUTION;
- Backend Substrate: PACKAGED_NOT_APPLIED;
- Activation: EXPLICIT_GO_REQUIRED;
- External effects: false;
- Produção: não alterada pela preparação/auditoria;
- PR156: aguardando execução final same-SHA, provas suplementares, seal, merge e release.

## Regra para futuras melhorias

Toda melhoria nova da EVA deve informar separadamente:

- `frontend_delta`
- `backend_substrate_delta`
- `activation_delta`

Nenhum dos três pode ser inferido automaticamente dos demais.
