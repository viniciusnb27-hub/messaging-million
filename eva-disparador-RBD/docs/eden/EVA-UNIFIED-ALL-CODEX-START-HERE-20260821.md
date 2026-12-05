---
id: EVA-UNIFIED-ALL-CODEX-START-HERE-20260821
status: ACTIVE_EXECUTION_ENTRY
owner: Terra
base_sha: 325c35dd374e2261187bb46eb8eac8fad68e89d3
branch: feat/eva-unified-all-20260821
pr: 176
external_effects: OFF
---

# EVA unified all-in — Codex execution entry

Este é o único ponto de entrada da implementação unificada da PR #176. A execução
deve permanecer exclusivamente nesta branch e reutilizar as autoridades canônicas
do Éden e os contratos PREVALIDATED/PREBOUND em `docs/eden/evidence/unified-all/`.

## W0 obrigatório

1. Fazer fetch e confirmar `main@325c35dd374e2261187bb46eb8eac8fad68e89d3`.
2. Revalidar `TARGET-SHA-DELTA.json`, `PATH-OWNERSHIP.json`,
   `HARVEST-BINDING.json` e `SHARED-HOTSPOT-QUEUE.json`.
3. Com baseline sem drift, seguir diretamente para materialização; com drift,
   fazer somente delta scan dirigido.
4. Terra é o único integrador dos hotspots compartilhados; lanes devem manter
   ownership de paths disjuntos.

## Regras invioláveis

- `NEW CONCEPT != NEW PAGE`: localizar, reutilizar, enriquecer e compor antes de criar.
- Não fazer merge, rebase ou cherry-pick global de PRs históricas; usar harvest seletivo.
- Preservar uma única autoridade para Identity, Context, Knowledge, Runtime,
  Commands, Events, Policy, Customer, Finance, Product, Integrations e MCP.
- Preservar os seis espaços: Comando, Crescimento, Operação, Produto, Empresa e
  Sistema EVA; dentro de Sistema EVA, Conhecimento, Automação & Inteligência,
  Integrações, Evolução e Governança.
- Auth/SSO permanece intacto salvo bloqueio técnico comprovado.
- Toda mutação sensível passa por Context, Capability/Policy, Command, Event,
  Audit/Receipt e reconciliação.
- Finance reutiliza Finance V11; não criar segundo ledger.
- `KNOWLEDGE_GAP` quando o Éden não contiver uma regra; nunca inventar regra.
- Voz, pagamentos, payouts, settlement, campanhas, WhatsApp, email, ERP, Salvy,
  `eva.queue_kernel`, `finance_posting` e qualquer provider real permanecem
  OFF/fail-closed. Não publicar produção nem fazer merge automático.

## Harvest permitido

Usar somente por arquivo/capacidade, após comparar com `main` e adaptar às
autoridades atuais: PRs #125, #146, #171, #172, #174 e demais fontes apontadas em
`HARVEST-BINDING.json`. É proibido importar branches ou PRs inteiras.

## Critério de encerramento

Só declarar execução concluída com lanes materializadas, hotspots compostos,
QA agregado, Auth/SSO preservado, efeitos externos OFF, evidence ledger fechado
no mesmo HEAD SHA, branch limpa e GO/NO_GO técnico explícito para review/merge.
