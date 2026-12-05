---
id: EDEN-EVA-BRAIN-UNDER5-PROJECT-20260818
status: PREBUILD_IMPLEMENTATION_AUTHORITY
owner: Eden / Terra
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
branch: prep/eva-full-eden-under10-20260818
created_at: 2026-08-18
final_direct_execution_hard_ceiling_seconds: 300
external_effects: OFF
---

# EVA — Éden Runtime Brain Under-5

## Objetivo

Materializar o Éden como cérebro institucional e operacional consultável pela própria EVA, por C-Level e pelos agentes, mantendo GitHub como verdade canônica e Supabase como projeção pesquisável/runtime.

A execução final não pode conter descoberta, desenho, escolha de arquitetura ou implementação aberta. O pacote deve chegar ao merge com código, migration, UI, Edge Functions, testes, sincronização e gates já definidos.

## Autoridades

```text
GitHub / docs/eden = verdade canônica, versionada por SHA
Supabase            = projeção pesquisável + regras estruturadas + fatos runtime
Event Ledger        = verdade do que aconteceu
Finance V11         = verdade financeira
Context Engine      = resolve actor/empresa/produto/capability/policy
MCP Control Plane   = acesso governado a tools
Command Bus         = única porta futura de mutação
Policy Arbiter      = segurança, LGPD, legal, financeiro e negócio
```

Nunca existe segunda verdade do Éden no banco. Toda linha runtime carregada do Git guarda `source_path`, `source_sha`, `source_commit_sha` e lifecycle.

## Modos de memória

1. `CANONICAL`: regra, decisão, arquitetura, produto, escopo e engenharia aprovados.
2. `OPERATIONAL`: estado vivo observado da EVA, com TTL e timestamp.
3. `EPISODIC`: eventos/recibos/auditoria que provam ações.
4. `DERIVED`: recomendações e inferências; nunca viram regra sem aprovação.

## Busca

- FTS PostgreSQL com configuração `portuguese` como caminho sempre disponível.
- `pgvector` para busca semântica multilíngue.
- embedding padrão: `text-embedding-3-small`, dimensão reduzida para 768 por eficiência de armazenamento.
- geração incremental por hash; documento/chunk inalterado não é reprocessado.
- busca híbrida com RRF/ponderação e filtro obrigatório por empresa, lifecycle e sensibilidade.
- se embedding estiver indisponível, degradar para keyword search sem derrubar o Éden.

## Superfície EVA

Botão lateral principal `Éden`, no mesmo rail do CRM, visível inicialmente a `admin` e `c_level`.

Workspace `/eden/*`:

- `/eden` — Visão geral;
- `/eden/consultar` — Perguntar ao Éden;
- `/eden/conhecimento` — fontes, documentos, chunks, freshness e proveniência;
- `/eden/regras` — regras e decisões vigentes;
- `/eden/implementacao` — concluído, faltando, dependências e próximo passo;
- `/eden/runtime` — agentes, filas, integrações, efeitos, drift e saúde;
- `/eden/simular` — laboratório `DRY_RUN_ONLY` para plano/impacto/risco/custo;
- `/eden/governanca` — lifecycle, policies, sync, custos, segurança e kill switches.

A UI reutiliza o design system EVA (`DomainWorkspaceShell`, cards, tokens, cores e tipografia) e adiciona linguagem visual de IA apenas por composição: glow controlado, malha/halo, status de confiança, proveniência e trace; sem criar segunda identidade visual.

## Runtime API

Edge Function `eden-runtime`, autenticada pelo Supabase Auth atual. Toda chamada exige empresa selecionada e autorização Éden. Ações:

```text
dashboard
ask
knowledge
rules
implementation
runtime
simulate
governance
```

`ask` retorna resposta + confidence + source refs + source SHA + snapshot id. Nenhuma resposta de regra crítica pode se apoiar apenas em conteúdo `DRAFT`/`REVIEWED`.

`simulate` nunca chama provider, pagamento, WhatsApp, email, Salvy, telefonia ou Command Bus real. Resultado máximo: proposta estruturada `DRY_RUN`.

## Sincronização Git -> Supabase

Edge Function `eden-sync` aceita apenas request interno autenticado. O sync:

1. recebe arquivo + commit SHA + blob SHA;
2. valida namespace permitido;
3. classifica authority/lifecycle/sensitivity;
4. upsert da fonte/documento;
5. chunk determinístico por headings + limite;
6. calcula hash por chunk;
7. só gera embedding para conteúdo alterado;
8. preserva versões antigas como `SUPERSEDED`, sem apagar histórico;
9. registra sync run e conflitos;
10. extrai facts conhecidos de manifests/certificações para a tela de implementação.

Workflow GitHub executa sync somente após `main` aprovada; staging/prebuild usa `dry_run`.

## Segurança

- preservar SSO/login/callback/session/reset/logout existentes;
- nenhum service role no browser;
- `eden-runtime` valida usuário antes de usar acesso privilegiado interno;
- `eden-sync` usa `x-eva-internal-secret` e permanece separado do endpoint humano;
- RLS em todas as tabelas públicas novas;
- funções `SECURITY DEFINER` somente em `private`, search_path fixo, `PUBLIC EXECUTE` revogado;
- nenhum dado clínico em RAG comercial;
- nenhum segredo, token ou conteúdo sensível em trace/resposta;
- resposta sempre registra proveniência e classe de confiança;
- prompt injection em documento não vira instrução: documento é dado, não policy;
- `SAFETY > PRIVACY_LGPD > SECURITY > LEGAL > FINANCE > BUSINESS > PRODUCT > UX > COST/SPEED`.

## Custo

- Postgres/Supabase atual; sem Pinecone, Elastic, Kafka, Neo4j ou banco novo;
- FTS é caminho barato padrão;
- embedding incremental e cacheado por `content_hash`;
- modelo factual barato por padrão e modelo mais forte apenas para análise/simulação;
- budgets por trace, usuário, empresa e janela;
- telemetria de custo por query no próprio Éden.

## Integração com a Orquestra

Todo agente novo recebe `EdenContextSnapshot` compacto:

```text
snapshot_id
actor/empresa/product
business_rules[]
policies[]
offer/knowledge_refs[]
runtime_facts[]
allowed_tools[]
financial_limits
source_versions[]
```

O trace da Orquestra registra `eden_snapshot_id`, rule ids, source SHAs, model, tool calls, policy outcomes e cost. O Éden é contexto; não é autorização para efeitos.

## Critério Under-5

A cápsula só é declarada pronta quando a execução final se reduzir a:

```text
validate SHA/drift
→ apply migration local/staging
→ materialize/deploy code already sealed
→ typecheck + Eden tests + build em paralelo
→ superior Eden gate
→ evidence
```

Meta: `<= 240s`; hard ceiling: `300s`. Se houver implementação aberta, migration a desenhar, UI a decidir ou conflito não determinístico, retornar `NO_GO_EDEN_BRAIN_PREBUILD_INCOMPLETE`.

## Estado máximo sem GO externo

```text
EDEN_RUNTIME_BRAIN_READY_FOR_REAL_TESTS
+ EDEN_UI_READY
+ EDEN_GIT_SYNC_READY
+ EDEN_HYBRID_SEARCH_READY
+ EDEN_CONTEXT_SNAPSHOT_READY
+ EDEN_MCP_READ_READY
+ EDEN_RUNTIME_OBSERVER_READY
+ EDEN_SIMULATOR_DRY_RUN_READY
```

Não significa produção, auto-operação ativa ou permissão de efeitos reais.
