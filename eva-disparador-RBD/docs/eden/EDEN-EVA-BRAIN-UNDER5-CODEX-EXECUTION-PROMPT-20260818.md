---
id: EDEN-EVA-BRAIN-UNDER5-CODEX-EXECUTION-PROMPT-20260818
status: SEALED_EXECUTION_HANDOFF_V3
owner: Eden / Terra
project_ref: cuzhggjtfamlhdvbzafj
hard_ceiling_seconds: 300
external_effects: OFF
---

# Codex — execução final Éden Runtime Brain Under-5

## Missão

Executar SOMENTE o pacote já pré-construído do Éden. Não redesenhar arquitetura, não descobrir escopo, não criar segunda base de conhecimento, não ativar efeitos reais e não usar `supabase db push`.

Resultado máximo: `EDEN_RUNTIME_BRAIN_READY_FOR_REAL_TESTS`. Nunca chamar de `GO_LIVE`, `PRODUCTION_READY` ou autonomia ativa.

## Entrada mínima

Leia apenas `AGENTS.md`, `docs/eden/README.md`, `docs/eden/EDEN-EVA-BRAIN-UNDER5-PROJECT-20260818.md`, `docs/eden/specs/eva-eden-brain-under5-20260818.json` e este handoff. Depois:

```bash
bash scripts/eden/eva-eden-brain-under5.sh check
```

Se falhar: `NO_GO_EDEN_BRAIN_PREBUILD_INCOMPLETE`.

## Invariantes

```text
GitHub/docs/eden = verdade canônica
Supabase = projeção pesquisável/runtime
Supabase Auth = identidade única
service_role nunca no browser
Éden humano e RLS direto = admin/c_level
operator/seller/client = sem acesso ao Éden humano
SECURITY DEFINER privilegiado = somente private
cada migration = versão/timestamp único
sync = machine auth only
simulação = DRY_RUN_ONLY
external_effects = false
clínica/PII/segredos não vazam para resposta comercial
critical rule = APPROVED | EFFECTIVE
MCP/Context podem consultar Éden; Éden não bypassa Policy/Command Bus
```

## 1. Gate de base

- branch final `main`, worktree limpa e SHA sem drift;
- `node scripts/eden/verify-eden-brain-under5.mjs` deve passar;
- se a pré-certificação do mesmo SHA já estiver verde, rodar somente checks dirigidos;
- não reabrir decisões visuais ou de arquitetura.

## 2. Banco — aplicação seletiva obrigatória

Projeto Supabase: `cuzhggjtfamlhdvbzafj`.

PROIBIDO `supabase db push`, `supabase migration up --linked` ou qualquer aplicação de migration fora da lista. Use o mecanismo governado de `apply_migration`, exatamente nesta ordem, lendo o SQL selado do Git:

1. `20260818190000_eden_runtime_brain.sql` → `eden_runtime_brain`
2. `20260818190100_eden_runtime_observer.sql` → `eden_runtime_observer`
3. `20260818190200_eden_canonical_scope.sql` → `eden_canonical_scope`
4. `20260818190300_eden_embedding_queue_api.sql` → `eden_embedding_queue_api`
5. `20260818235900_eden_clevel_read_boundary.sql` → `eden_clevel_read_boundary`

A quinta versão usa timestamp reservado e não pode ser recolocada em `20260818190400`, que já pertence a outra migration da Super Implementação. Qualquer duplicidade de versão é `NO_GO_EDEN_DUPLICATE_MIGRATION_VERSION`.

Após qualquer erro: parar; não reparar history manualmente nem aplicar a próxima migration.

A quinta migration é obrigatória: ela alinha o RLS do banco ao runtime e remove `operator` do acesso humano ao Éden. Um pacote com apenas as quatro primeiras migrations é `NO_GO_EDEN_AUTH_BOUNDARY_INCOMPLETE`.

## 3. Provas SQL read-only

Depois das cinco migrations, provar:

```text
vector extension instalada
eva_eden_rules / decisions / runtime_facts / query_audit existem
fruto_knowledge_chunks.fts existe
embedding = vector(768)
policy RESTRICTIVE do Éden existe
eva_eden_hybrid_search existe
eva_eden_runtime_observe existe
fila eden_embeddings existe
private.eva_eden_can_read contém admin/c_level e não contém operator
anon não executa private.eva_eden_can_read
nenhum RPC public do Éden usa SECURITY DEFINER
nenhum grant indevido de search/observer/queue para anon/authenticated
```

Rodar security advisors após DDL. Novo finding P0/P1 do Éden = `NO_GO`.

## 4. Edge Functions

`eden-runtime`: `verify_jwt=true`, `requireUser`, somente `admin|c_level` da operação selecionada.

`eden-sync`: gateway pode usar `verify_jwt=false` somente porque a função exige `x-eva-internal-secret` e valida internamente; browser/user JWT não substitui machine auth.

`eden-embedding-worker`: `verify_jwt=false` no gateway, mas exige autenticação interna ou service-role server-side dentro da função.

Nenhuma delas altera WhatsApp, Salvy, email, Pix, checkout, finance posting, sales commission, usuário ou agente ativo.

## 5. Secrets/configuração

Reutilizar `OPENAI_API_KEY` já existente sem imprimir valor. FTS continua funcionando sem embedding/modelo. Configuração opcional:

```text
EDEN_LLM_FAST_MODEL
EDEN_LLM_DEEP_MODEL
EDEN_EMBEDDING_MODEL
EDEN_MODEL_<MODEL>_INPUT_USD_PER_M
EDEN_MODEL_<MODEL>_OUTPUT_USD_PER_M
```

Defaults: fast/deep `gpt-4.1-mini`; embedding `text-embedding-3-small`, 768 dimensões.

`EVA_INTERNAL_SECRET` deve existir no runtime e no GitHub Secret para sync automático. Se faltar apenas no GitHub, registrar `EXTERNAL_GATE_EDEN_GITHUB_SYNC_SECRET`; não rotacionar automaticamente e nunca revelar o segredo.

## 6. Primeiro sync

Após migrations e deploy, com `SUPABASE_URL` e `EVA_INTERNAL_SECRET`:

```bash
EDEN_SYNC_MODE=full \
EDEN_SYNC_BRANCH=main \
EDEN_SYNC_SHA="$(git rev-parse HEAD)" \
EDEN_SYNC_DRY_RUN=0 \
node scripts/eden/sync-eden-runtime.mjs
```

Fluxo: Git main → allowlist Éden → `eden-sync` → versionamento commit/blob SHA → chunks → fila de embeddings → worker → Supabase projection. Arquivo sem mudança não reprocessa; segredo detectado não vira conteúdo pesquisável.

## 7. Smoke funcional e negativos

Com sessão C-Level real e operação selecionada, provar `/eden`, consultar, conhecimento, regras, implementação, runtime, simular e governança. `simular` deve retornar `DRY_RUN` e `externalEffects=false`.

Negativos obrigatórios:

```text
operator -> Eden API/RLS = 403/deny
seller -> Eden API = 403
client -> Eden API = 403
sem user -> eden-runtime = 401
sem internal secret -> eden-sync = 401
sem internal/service credential -> embedding worker = 401
simulação não chama provider operacional
source DRAFT/REVIEWED não sustenta regra crítica
prompt injection em documento é tratado como dado
```

## 8. Qualidade final

O manifest sela **todas as cinco migrations**, os arquivos runtime e os testes. Rodar os testes dirigidos previstos no manifest, inclusive `eden-brain-auth-boundary.test.ts`; o pgTAP `eden_runtime_clevel_boundary.test.sql` pertence ao gate de banco completo da Super Implementação.

Se o SHA pré-certificado for o mesmo:

```bash
bash scripts/eden/eva-eden-brain-under5.sh execute
```

Hard ceiling: `300s`. Se passar, resultado máximo `EDEN_RUNTIME_BRAIN_READY_FOR_REAL_TESTS` com UI, Git sync, hybrid search, context snapshot, observer e simulator dry-run prontos para testes reais.

## 9. Evidência final

Registrar apenas evidência observada: `final_sha`, cinco migration ids/names, Edge Function versions, security advisor result, sync commit SHA, source/document/chunk counts, embedding ready/pending, negativos, execution_seconds e `external_effects=false`.

Atualizar o Éden sem reescrever decisões históricas. Divergência = finding exato + fail closed.
