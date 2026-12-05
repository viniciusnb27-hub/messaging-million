# Revisão de código da Eva — 18/10/2026

Base analisada: `origin/main` em `f78a1bb9` (1.961 commits desde 12/07/2026).
Nada foi alterado em produção. Dois PRs pequenos foram abertos (ver "O que já foi corrigido").

Critérios, na ordem que o dono pediu: **segurança**, **manutenção**, **escala**, **evolução do produto**.
Cada recomendação diz qual critério ela serve. Não há reescrita nem "v2" aqui: tudo é incremental,
em PRs pequenos, sem parar a venda.

---

## 1. Resumo para o dono (sem jargão)

A Eva funciona e as partes sensíveis (cobrança Asaas, WhatsApp, fila, login) estão melhores do que
o tamanho do código sugere: os webhooks têm autenticação e não processam o mesmo evento duas vezes,
o dinheiro está em centavos quase sempre, e a fila não envia a mesma mensagem duas vezes.

O problema da Eva não é "código que quebra"; é **código demais para o que ela faz**. Em números:

| Área                          | Tamanho                             | Observação                                                                            |
| ----------------------------- | ----------------------------------- | ------------------------------------------------------------------------------------- |
| Telas e lógica (`src`)        | 450 arquivos, 87 mil linhas         | 33 mil em `src/pages` legado, 15 mil em `v11`                                         |
| Banco (`supabase/migrations`) | 382 arquivos, 77 mil linhas         | prod e repo divergem (101 migrations em prod sem arquivo, 34 no repo nunca aplicadas) |
| Edge functions                | 205 arquivos, 40 mil linhas         |                                                                                       |
| Testes                        | 542 arquivos, 64 mil linhas         | ~12 mil linhas testam **o YAML de deploy**, não o produto                             |
| Docs/scripts do Éden          | 430 + 52 arquivos                   | histórico, não instrução (AGENTS.md já diz)                                           |
| Workflow de deploy            | **2.301 linhas, 151 passos, 1 job** | 55 "escopos" de release, 92 commits no arquivo                                        |

O que mais custa hoje, por ordem de impacto:

1. **A máquina de release** (`deploy-production.yml` + reconciliação de migrations). Cada funcionalidade
   nova exige editar 7 a 10 lugares, sempre nas mesmas linhas. Foi isso que causou os conflitos e
   as falhas de CI de 16 a 18/10 (ex.: PR #467 só existiu para "restaurar os passos de release
   estragados pelo merge do #462"). **Segurança e manutenção.**
2. **Testes que testam o YAML e o texto do código** em vez do comportamento (≈ 94 arquivos lêem código
   fonte como string e fazem `toContain`). Qualquer renomeação quebra 10 testes sem bug real. **Manutenção.**
3. **"Hoje" calculado em UTC** em telas financeiras e em funções SQL. Das 21h às 23h59 de Brasília,
   "este mês", "vencido" e "semana atual" apontam para o dia seguinte. Três telas já corrigidas no
   PR #499; o lado SQL precisa de uma migration. **Produto (números certos) e manutenção.**
4. **Duas versões de muita coisa**: telas legado × v11, helpers de RPC repetidos, dinheiro em reais
   em duas tabelas do CRM × centavos no financeiro. **Manutenção e evolução.**
5. **Suíte de testes lenta e frágil**: jsdom ligado para todos os 488 arquivos (≈ 14 min), 2 arquivos
   falham sempre no Windows, 8 testes `.mjs` nunca rodam em lugar nenhum. **Manutenção.**

A boa notícia: a maior parte disso **se resolve apagando**, não reescrevendo. Um grafo de imports
provou que 85 arquivos de `src`/`workers` (10 mil linhas) não são alcançados por nenhuma tela ou
servidor, e outros 5 mil de testes existem só para cobrir esse código morto. Estimativa:
**≈ −43 mil linhas (16% do código próprio)** só com remoções e consolidações de baixo risco, o
workflow de deploy de 2.301 para menos de 400 linhas, e o repositório pela metade se
`products/super-gestor` (137 mil linhas, 60% do repo, não faz parte da Eva) ganhar repositório próprio.

Quatro PRs já abertos e verdes/em CI (seção 3) tiram as primeiras 2 mil linhas e corrigem 4 bugs reais.

---

## 2. Os 10 problemas por impacto

Legenda: 🔒 segurança · 🔧 manutenção · 📈 escala · 🚀 evolução do produto · **[I]** = dá para fazer
incrementalmente, sem reescrita.

### P1 · Release por "escopo" costurado à mão no YAML — 🔒🔧 [I]

`.github/workflows/deploy-production.yml`: 2.301 linhas, 1 job, 151 passos. Divisão medida:

| Parte                                                                                               | Linhas |
| --------------------------------------------------------------------------------------------------- | ------ |
| Inputs (55 opções de `edge_manifest` + 25 inputs)                                                   | 183    |
| Guardas "Require exact … scope" + "Select … manifest" (1 por escopo)                                | 1.083  |
| "Require terminal successful main certification" (**o mesmo bloco `gh api`/`jq` copiado 39 vezes**) | 519    |
| Trabalho real (migrations, edge, app, VPS)                                                          | 516    |

Para publicar uma funcionalidade hoje, alguém edita: (1) a lista de opções, (2) o `case` de validação,
(3) um passo de guarda, (4) um passo de seleção de manifest, (5) um passo de certificação, (6) uma
expressão `EVA_PR156_RECONCILE_DOMAIN_SCOPE` de ~4.000 caracteres numa linha só, (7) o `Map` em
`scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs` (1.057 linhas), (8) um JSON em
`docs/eden/specs`, (9) o pacote `eva-pr156-backend-substrate-package-20260819.json` (940 linhas) e
(10) um teste `tests/unit/*-release-scope.test.*` que lê o YAML por string e executa o bash do passo.
Resultado: 55 commits no workflow só em outubro; todo PR paralelo conflita nas mesmas 5 linhas.

Risco de segurança: o arquivo é tão grande que ninguém revisa de verdade; um merge mal resolvido já
apagou passos (PR #467). Proposta completa na seção 4.

### P2 · Testes que leem código como texto — 🔧 [I]

- 48 arquivos / 6.658 linhas leem `deploy-production.yml` e fazem `toContain`/`split` por nome de passo.
- 94 arquivos / 11.467 linhas leem `src/`, `supabase/`, `workers/` como string e testam com regex
  (ex.: `crm-franchise-visibility-contract.test.ts` procura `create policy` nas migrations).
- 46 arquivos dependem de JSONs em `docs/eden/specs` — contradiz o AGENTS.md ("docs/eden é histórico").

Esses testes não executam o código; só travam renomeações. Trocar por testes do comportamento
(função exportada, pgTAP para policy) e apagar os de YAML quando o workflow for simplificado.

### P3 · "Hoje" em UTC no financeiro — 🚀🔧 [I]

Telas (corrigidas no PR #499): semana do fechamento (`FinanceMonthCloseControlV11Page`), competência e
vencimento de despesa nova (`FinanceOperationPage`), vencimento do checkout nativo
(`NativeSalePreparationSection`).

SQL (pendente, precisa de migration): 91 usos de `current_date` contra 51 de `at time zone`.
Exemplos: contas vencidas = `due_date < current_date`
(`20260808160347_eva_v11_db4_extended_readmodels.sql:250`), "mês atual" =
`date_trunc('month', current_date)` (`20260808160320…:166`, `20260818190400…:363,954`). Correção
simples: uma função `eva_today()` = `(now() at time zone 'America/Sao_Paulo')::date` e troca ponto a ponto.

### P4 · Duas convenções de dinheiro — 🚀🔧 [I]

142 colunas `*_cents` (financeiro, checkout, assinatura) **e** `crm_leads.value numeric(14,2)` e
`crm_erp_commercial_integration.amount numeric(14,2)` em reais. `erp-crm-command` recebe reais, manda
`Math.round(amount*100)` para o ERP e o valor cru para o banco. Hoje não há bug confirmado, mas é a
fronteira CRM→financeiro, onde a comissão é calculada. Caminho: coluna `value_cents` nova, backfill,
telas passam a ler/gravar centavos, coluna antiga vira somente leitura e sai depois.

### P5 · Corrida na aba de conversa do CRM — 🚀 [I] (corrigido no PR #499)

`ConversationTab.tsx`: trocar de lead rápido deixava a resposta mais lenta do lead anterior sobrescrever
as mensagens e o estado "pausado" do lead atual, com o canal realtime assinado no lead novo. Outros 13
`useEffect` assíncronos sem guarda existem só no legado (`src/pages/*`); as telas v11 usam react-query
e não têm o problema.

### P6 · Suíte lenta e com testes que nunca rodam — 🔧 [I]

- `vitest.config.ts` liga jsdom para todos os 488 arquivos; só 21 optam por `node`. ≈ 1,7 s por arquivo
  → ≈ 14 min a suíte toda. Com `node` como padrão e jsdom só nos 69 `.tsx`, cai para 4–5 min.
- 8 testes `.mjs` de release-scope **não são chamados por nada** (o `ci.yml` lista 12 dos 23 à mão);
  4 `tests/*.test.mjs` na raiz, 2 `tests/sql/*.sql` e `src/lib/eva/v11/workspace-routing.test.ts`
  também nunca rodam.
- Falham sempre no Windows: `production-forward-only-deploy.test.ts` (30/30, symlink) e
  `patient-otp-immediate-release.test.ts` (`/bin/bash`). 13 arquivos chamam `bash`, 8 chamam `git`,
  2 criam `git worktree` no repositório real.
- `patient-fast` no CI roda o Playwright sem `EVA_E2E_NETWORK_ISOLATED` (sempre quebra; quase nunca dispara).
- E2E exige Linux + root (`unshare`, `iptables`) + `pnpm exec` dentro de um projeto bun.

### P7 · Páginas legado × v11 e código sem dono — 🔧🚀 [I]

Grafo de imports construído a partir das entradas reais (`start.ts`, `router.tsx`, `server.ts`,
`App.tsx`, `src/routes/**`, `workers/eva-queue/src/{main,planner}.ts`):

- **85 arquivos / 10.142 linhas em `src` e `workers` não são alcançados por nenhuma entrada de produção**:
  14 sem importador nenhum (1.882 l), 29 importados só por testes (2.716 l), 42 importados só por outros
  arquivos mortos (5.544 l). Os blocos: `src/lib/orchestrator` + `src/config/orchestrator` (Éden parte B,
  ~3.800 l), `src/lib/eva/unified` (~1.230 l), `src/lib/llm-gateway` (547 l), `src/lib/eva/public-data`
  (433 l), a "pista fake" do worker (~990 l), `AutoModuleV11Page.tsx` (259 l, sem rota),
  `integrations/supabase/{auth-middleware,client.server}.ts` (Lovable).
- **28 testes / 4.885 linhas existem só para cobrir esse código morto.**
- **Telas que existem mas produção nunca mostra**: `/crm/lead-vault` (`LeadVaultPage` 726 l + cliente/
  servidor ~700 l) e `/sistema/infraestrutura` (224 l + libs) só aparecem com `VITE_EVA_SHOW_DEMO_SCREENS`,
  que ninguém define; `/sistema/live-map` (799 l) depende de `eva.live_map`, semeado `false` e nunca ligado;
  o chat da IA privada em `server.ts:90-342` (~250 l) responde 503 porque `EVA_LLM_CHAT_MODE` é forçado
  `disabled` em todo setter. Decisão de produto: ligar com dados reais ou apagar.
- **Motor financeiro paralelo em TS que produção não chama**: `src/lib/eva/v11/rules.ts` (118 l),
  `_shared/mobimedical-reseller-policy.ts` (310 l), a edge `eva-revenda-commission-preview` (143 l) e o
  hook `useRevendaCommissionPreview` recalculam comissão/repasse que o SQL já calcula
  (`eva_revenda_seller_commission`, `eva_franchise_accrue_share_for_payment`). Só uma cópia TS está viva
  e é legítima: a prévia de faixas semanais em `v11/api.ts:440-490` e a multa de 30% em
  `patient-contract-client.ts:211` (espelho intencional para a tela). Regra: **cálculo de dinheiro só no
  SQL; TS só formata.**
- **Doze wrappers `rpc<T>` idênticos** (5 linhas, só muda o prefixo do erro) em `src/lib/eva/*` e
  18 cópias do tipo `RpcInvoker`; 54 chamadas `functions.invoke` em 29 arquivos com o mesmo
  `if (error) throw …` (`DevicesPage.tsx` tem 10). Um `callRpc(name, args, prefixo)` em
  `src/integrations/supabase` substitui ~120 linhas e centraliza a tradução de erro. Sete helpers de
  "erro → mensagem" fazem a mesma coisa; `error instanceof Error ? error.message : …` aparece 51 vezes.
- `src/pages` legado: 40 arquivos / ~17.300 l, **todos ainda roteados** em `App.tsx`, com 100 `any`
  (v11: 1). Portal do paciente: `clinic-client.ts` e `ClientHealthPortalPage.tsx` (1.479 l) carregam
  dois caminhos (`isPatientBffEnabled()` direto × BFF) em 8 pontos.
- **`products/super-gestor`: 914 arquivos / 137 mil linhas**, 60% de todas as linhas do repositório, com
  `package.json` próprio e CI próprio; não entra no build da Eva. O dono disse em 16/10 que é a única
  cópia: manter, mas num repositório próprio (é o maior "peso morto" para quem clona e busca).
- Flags: `EXTERNAL_EFFECTS` e `EVA_EXTERNAL_EFFECTS` são dois nomes para o mesmo interruptor
  (`server.ts:236` e várias edge functions); 12 variáveis lidas pelas edge functions não aparecem em
  nenhum `.env*.example`, compose ou workflow; `eva.queue_kernel` e `eva.clevel_unified_shell` são
  declaradas e nunca lidas.

### P7b · Banco: 914 funções, 832 `SECURITY DEFINER`, schema `private` sem RLS — 🔒🔧 [I]

- 1.218 `CREATE FUNCTION` para 914 funções distintas: 190 são redefinidas 2+ vezes, 64 redefinidas 3+.
  `private.eva_effective_capabilities` (o predicado de RLS da maioria das policies v11) foi reescrita
  **10 vezes**; `resolve_inbound_route` e `claim_agent_message_jobs` 7 vezes cada. Cada reescrita muda
  silenciosamente quem vê o quê. Só 18 `DROP FUNCTION` em todo o histórico; 371 tabelas criadas, 1 apagada.
- **832 de 914 funções são `SECURITY DEFINER`** (91%). O AGENTS.md diz "INVOKER por padrão": a regra
  escrita não é a praticada. Ponto positivo: **zero** DEFINER sem `set search_path`.
- Todas as 284 tabelas `public` têm RLS (68 sem policy = só service role, intencional). Mas o schema
  `private` tem **87 tabelas sem RLS** (folha de pagamento, comissões, Salvy) e `GRANT USAGE ON SCHEMA
private TO authenticated` desde a migration de 14/06. Está seguro só porque o PostgREST não expõe o
  schema `private` (convenção, não controle). Decisão a tomar: revogar o USAGE ou ligar RLS nas 87.
- `GRANT … TO anon` real: 3 (um `SELECT` em `simulator_shares` da era Lovable e duas funções do gate do
  portal do paciente, corretas por desenho).
- Migrations: 217 arquivos com schema de verdade; 122 só reescrevem funções; 27 só dados/flags; 5 vazios.
  Baseline após reconciliação reduziria 77 mil linhas ao DDL vivo (item "grande").

### P7c · Edge functions: 2 estilos, helpers copiados — 🔧🔒 [I]

`_shared/request-security.ts` já é o framework de fato (98 de 109 funções importam). Mesmo assim:
18 funções têm `corsHeaders` próprio, 30 criam `createClient` na mão lendo a service-role key, 8 têm um
`json()` local (as 5 `salvy-*` formam um mini-framework à parte), 31 ainda usam `serve` do
`std@0.168.0`. `process-message/index.ts` tem 2.517 linhas num arquivo só. Duplicatas vivas:
`blast-start` × `start-blast` (a UI só chama `start-blast`), `request-security` × `request-security-core`,
`asaas-payment-inbox-worker` × `-handler`. Dez funções não são citadas em lugar nenhum fora do
`inventory.json` (`agent-handoff-worker`, `warmup-processor`, `blast-start`, `eva-voice-library-render`,
`aiqfome-base-enrichment`, `product-control-plane`, `salvy-provisioning`, `salvy-webhook`,
`salvy-whatsapp-activation-start`, `salvy-reconcile`); as Salvy são webhooks/produto (manter), as outras
precisam de confirmação em `supabase functions list` antes de sair.

### P7d · Funções sem caminho de publicação — 🔒🔧 [I]

Desde 19/08 o `deploy-production.yml` só publica edge functions listadas num manifest de
`docs/eden/specs`. **42 das 109 funções não aparecem em manifest nenhum**: uma alteração nelas chega ao
`main`, passa no CI e **nunca chega a produção** pelo workflow. Foi o caso do PR #499 em
`erp-crm-command` (corrigido pelo PR #521, que cria o escopo `eva_erp_crm_command_20261019`). Nenhuma
delas foi alterada por workflow desde então; o que está em prod é o que foi publicado à mão antes de
agosto, sem rastro no repo.

| Grupo                                           | Funções (última alteração no repo)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | O que fazer                                                                                                                                                                           |
| ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Chamadas pela UI hoje (22)                      | `admin-create-user` (31/07), `agent-credentials` (12/07), `ai-report-openai` (13/07), `apify-google-maps` (13/07), `device-diagnostics` (11/08), `device-disconnect` (13/07), `device-register` (27/08), `device-status` (13/07), `email-unsubscribe` (14/07), `erp-crm-command` (18/10, PR #521), `eva-agent-llm-health` (11/09), `evolution-list-instances` (13/07), `extract-lead-data` (13/07), `generate-variations` (13/07), `public-simulator-agent` (12/07), `public-simulator-chat` (09/09), `report-presets` (17/08), `report-share` (14/07), `resolve-blast-contact` (12/07), `simulate-chat` (09/09), `start-blast` (27/08), `uazapi-list-instances` (13/07) | Criar **um** manifest "eva_edge_baseline" com todas, publicar uma vez com o SHA de `main` e, a partir daí, toda alteração entra num escopo. É a prova mais barata de que prod = repo. |
| Webhooks, crons e workers chamados de fora (12) | `blast-cron` (13/07), `erp-crm-webhook` (17/07), `erp-crm-outbox-worker` (08/08), `resend-webhook` (14/07), `data-retention-worker` (13/07), `report-delivery-worker` (17/08), `crm-inbound-lead` (08/09), `eva-finance-mobimedical-billing` (09/09), `academy-sso-handoff` (11/08), `salvy-reconcile` (08/08), `warmup-processor` (08/08), `agent-handoff-worker` (08/08)                                                                                                                                                                                                                                                                                               | Mesmo manifest baseline; conferir em `supabase functions list` quais existem em prod e com que versão.                                                                                |
| Aposentadas ou duplicadas (8)                   | `agent-runtime-diagnostics`, `clinic-test-connection`, `mobmedical-probe`, `uazapi-get-instance-token`, `commission-financial` (sempre 410), `blast-start` (cópia de `start-blast`), `advanced-agent-report` (13/07), `eva-voice-library-render` (31/08)                                                                                                                                                                                                                                                                                                                                                                                                                 | Apagar do repo + `inventory.json` + despublicar (seção 6).                                                                                                                            |

Com o modelo de release da seção 4 isso deixa de existir: o `validate.mjs` recusa um release cujo
diff em `supabase/functions` toque numa função que não esteja listada.

### P8 · Erros engolidos em pontos de autenticação — 🔒 [I]

≈ 120 `catch` vazios no total; a grande maioria é fallback de JSON ou telemetria comentada. Os que
importam: `src/lib/patient-auth-server.ts:942` (`verify_fail`) e `:1055` (`pin_login_abort`) descartam
falha da RPC que contabiliza tentativas erradas. Hoje o lease expira sozinho, então vira "algumas
tentativas a mais", não um bypass. Trocar por log estruturado.

### P9 · Token de webhook aceito na query string — 🔒 [I]

`supabase/functions/_shared/request-security.ts:521-522`: `x-eva-webhook-token` também é aceito como
`?token=`; vai parar em log de proxy. Remover o fallback quando os provedores estiverem configurados
por header.

### P10 · Rate-limit do chat da IA cresce sem limite — 📈 [I]

`src/server.ts:87,196-208`: `evaLlmRateWindowByUser` ganha uma entrada por usuário e nunca apaga.
Vazamento lento, limitado pelo número de usuários. Apagar janelas expiradas ao reservar.

---

## 3. O que já foi corrigido (PRs abertos, sem merge)

| PR                                                                 | O que faz                                                                                                                                                  | Risco                      |
| ------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- |
| [#499](https://github.com/yattatecnologia/eva-disparador/pull/499) | Datas de negócio em São Paulo (helper + teste), corrida da aba de conversa, corpo limitado em `/auth/portal-session`, `amount` finito no `erp-crm-command` | baixo; sem migration       |
| [#500](https://github.com/yattatecnologia/eva-disparador/pull/500) | Remove `ui/sidebar.tsx` (744 linhas) e `hooks/use-mobile.tsx`, sem importadores                                                                            | nenhum                     |
| [#504](https://github.com/yattatecnologia/eva-disparador/pull/504) | Remove 17 dependências de `package.json` sem nenhum importador; lockfiles regenerados                                                                      | baixo; só remoções no lock |
| [#510](https://github.com/yattatecnologia/eva-disparador/pull/510) | Remove 9 testes `.mjs` que nenhum runner executa; move o teste de roteamento v11 para dentro do glob do vitest (passa a rodar, 7 casos novos)              | nenhum                     |
| [#521](https://github.com/yattatecnologia/eva-disparador/pull/521) | Escopo Edge-only `eva_erp_crm_command_20261019` para `erp-crm-command` ter caminho até produção (P7d)                                                      | nenhum; não publica nada   |

Verificados ("ok, não mexer"): inbox Asaas com `unique(account_ref, event_id)`; pagamentos com
`unique(empresa_id, provider, provider_payment_id)`; comandos de checkout com `idempotency_key`;
dedupe de mensagem recebida por `idx_messages_evolution_id`; HMAC no webhook do ERP; fila pgmq com
`for update skip locked`; o worker de disparo reconfere `outcome='confirmed'` antes de enviar; o chat
da IA confere `empresaId` do cliente contra `eva_my_runtime_context`.

---

## 4. Proposta: um modelo de release simples e seguro — 🔒🔧 [I]

### Princípio

Hoje a "segurança" do deploy vem de **55 guardas escritas à mão** que dizem o que cada escopo NÃO pode
fazer. A proposta inverte: o workflow faz **sempre a mesma coisa**, e o que varia é um **arquivo de dados
por release** validado por um único script. Menos peças móveis, padrão convencional (GitHub Actions +
Supabase CLI), nada "esperto".

### Como fica

```
releases/
  2026-10-19-pente-fino-whatsapp.json   ← 1 arquivo por release (gerado por script)
scripts/release/
  validate.mjs                          ← valida o JSON contra o repo (único lugar com regras)
  apply-migrations.mjs                  ← aplica em ordem só as migrations listadas
.github/workflows/deploy-production.yml ← 1 job genérico, ~300 linhas
```

O JSON de release (substitui manifest + pacote + Map + guardas + teste):

```json
{
  "sha": "f78a1bb9…",
  "migrations": ["20261019220000_eva_limpar_dados_teste_20261019.sql"],
  "edgeFunctions": ["process-message", "send-message"],
  "application": false,
  "operations": []
}
```

O workflow genérico, em 6 passos fixos:

1. `release_file` é o único input. Checkout no `sha` do arquivo.
2. **Certificação** (1 passo, não 39): o CI de `main` para esse `sha` está verde (`gh api` + `jq`, já existe).
3. `validate.mjs`: toda migration listada existe no repo e ainda não está em prod; toda function
   listada existe em `supabase/functions` e no `inventory.json`; `operations` só aceita nomes de uma
   lista fechada; nenhum campo desconhecido. Qualquer dúvida → falha antes de tocar em prod.
4. `apply-migrations.mjs`: `supabase migration up --include-all` **nunca**; aplica uma a uma, em ordem,
   só as listadas, gravando recibo. (A lógica de reconciliação atual — aliases de setembro, candidatos
   "deferred" — vira dados num `releases/_history.json`, não código.)
5. Deploy das functions listadas (`deploy-edge-functions-manifest.mjs` já faz isso; mantém "sem prune").
6. Deploy da aplicação se `application: true` (`deploy-production-vps.sh` já existe).

Operações raras (rotacionar segredo do scheduler, recriar runtime, ligar canário) saem do workflow de
deploy e viram **workflows pequenos e separados**, um por operação, com `environment: production` e
confirmação por string como hoje. Elas já são 8 dos 25 inputs e 600 das 2.301 linhas.

### O que isso elimina

| Hoje                                                                    | Depois                                                          |
| ----------------------------------------------------------------------- | --------------------------------------------------------------- |
| 55 opções + 55 guardas + 55 selects + 39 certificações                  | 1 input, 1 guarda, 1 certificação                               |
| JSON manifest + pacote de 940 linhas + Map no `.mjs` + teste por escopo | 1 JSON por release + 1 teste de tabela do `validate.mjs`        |
| 2.301 linhas de YAML                                                    | < 400                                                           |
| 48 testes lendo YAML (6.658 linhas)                                     | ~150 linhas testando `validate.mjs` com JSONs bons e ruins      |
| conflito em todo PR                                                     | PRs não tocam o workflow; cada release adiciona um arquivo novo |

### Esforço e ordem (incremental, sem parar releases)

| Passo                                                                                                      | Esforço                       | Risco                          |
| ---------------------------------------------------------------------------------------------------------- | ----------------------------- | ------------------------------ |
| 1. Escrever `validate.mjs` + `apply-migrations.mjs` + testes, sem ligar ao workflow                        | 1–2 dias                      | nenhum                         |
| 2. Novo workflow `deploy-release.yml` ao lado do atual; primeira release real por ele num escopo Edge-only | 1 dia + 1 release acompanhada | baixo (o atual continua)       |
| 3. Converter os escopos ainda não publicados para `releases/*.json`; releases novas só pelo novo           | 0,5 dia                       | baixo                          |
| 4. Apagar `deploy-production.yml`, os 48 testes de YAML, os 55 manifests, o pacote e o `prepare-pr156…mjs` | 0,5 dia                       | nenhum (histórico fica no git) |

**Total: ~4 dias de trabalho de uma pessoa**, podendo ser feito em paralelo com o desenvolvimento,
porque até o passo 4 nada do atual é removido. Pré-requisito que já existe no AGENTS.md: a
reconciliação prod × repo das migrations (101 sem arquivo, 34 nunca aplicadas) precisa estar
documentada no `_history.json` antes do passo 2 aplicar migrations.

---

## 5. Roteiro de simplificação

### Quick wins (dias; cada item é 1 PR pequeno)

| #   | O que                                                                                                                                                                                                                       | Critério | Incremental |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------- | ----------- |
| Q1  | Apagar os testes que nada executa (PR #510 tira 9 + liga 1; faltam 3 na raiz de `tests/` citados só por recibos em `docs/operations`, 2 `tests/sql`, 2 `.test.sh`)                                                          | 🔧       | sim         |
| Q1b | Apagar os 85 arquivos inalcançáveis de `src`/`workers` + os 28 testes que só os cobrem (seção 6), em 3–4 PRs por bloco (orchestrator, unified+llm-gateway, public-data+lead-vault libs, worker fake lane)                   | 🔧🚀     | sim         |
| Q1c | `callRpc` único em `src/integrations/supabase` e remoção dos 12 wrappers + 18 `RpcInvoker`                                                                                                                                  | 🔧       | sim         |
| Q1d | Unificar `EXTERNAL_EFFECTS`/`EVA_EXTERNAL_EFFECTS` num nome só (ler os dois por uma versão, avisar, depois remover o antigo)                                                                                                | 🔒🔧     | sim         |
| Q2  | `vitest`: `environment: node` padrão, jsdom só em `tests/unit/**/*.test.tsx`; suíte cai de ~14 para ~5 min                                                                                                                  | 🔧📈     | sim         |
| Q3  | `ci.yml`: trocar a lista manual de `node --test` por glob (ou converter `.mjs` em vitest); apagar o lane `patient-fast` quebrado                                                                                            | 🔧       | sim         |
| Q4  | Migration `eva_today()` e troca dos `current_date` nas read-models financeiras (P3)                                                                                                                                         | 🚀🔧     | sim         |
| Q5  | `patient-auth-server.ts`: logar em vez de engolir `verify_fail` / `pin_login_abort` (P8)                                                                                                                                    | 🔒       | sim         |
| Q6  | `server.ts`: podar o mapa de rate-limit (P10)                                                                                                                                                                               | 📈       | sim         |
| Q7  | `request-security.ts`: remover `?token=` (P9) após conferir os provedores configurados                                                                                                                                      | 🔒       | sim         |
| Q8  | Remover as 17 dependências sem importador (PR #504) e depois os lockfiles extras: `pnpm-lock.yaml` só existe para o `pnpm audit` do CI (trocar por `bun audit` ou `npm audit` sobre o `bun.lock`); `deno.lock` se nada o lê | 🔒🔧     | sim         |
| Q10 | Apagar os 14 workflows manuais parados (seção 6)                                                                                                                                                                            | 🔧       | sim         |
| Q9  | Marcar `skipIf(win32)` nos 2 testes que falham no Windows, enquanto não forem apagados com o workflow                                                                                                                       | 🔧       | sim         |

### Médio (1–2 semanas, em paralelo com a venda)

| #   | O que                                                                                                                                                                                                                                                                                               | Critério | Incremental                     |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------- | ------------------------------- |
| M1  | Novo modelo de release (seção 4), passos 1–4                                                                                                                                                                                                                                                        | 🔒🔧     | sim, o atual continua até o fim |
| M2  | Aposentar a era PR156: `scripts/eden/*pr156*` (29 arquivos), 12 testes (3.183 linhas), evidências em `docs/eden/evidence` que o workflow lê; só depois do M1                                                                                                                                        | 🔧       | sim                             |
| M3  | Converter os 10 maiores testes "código como texto" em testes de comportamento; policies de RLS viram pgTAP                                                                                                                                                                                          | 🔧🔒     | sim                             |
| M4  | Dinheiro do CRM em centavos (P4): `value_cents`, backfill, telas, depois dropar `value`                                                                                                                                                                                                             | 🚀🔧     | sim (coluna nova ao lado)       |
| M5  | Adicionar `active`/AbortController nos 13 `useEffect` legado restantes ou migrar essas telas para react-query ao tocá-las                                                                                                                                                                           | 🚀       | sim                             |
| M6  | Edge functions: um esqueleto só (handler em `_shared`, `Deno.serve`, `createServiceClient`, `jsonResponse`); migrar as 5 `salvy-*` primeiro, depois as 18 com `corsHeaders` e as 30 com `createClient` inline; apagar `blast-start`, `request-security-core`, o `-handler` duplicado do inbox Asaas | 🔧🔒     | sim, função a função            |
| M7  | Schema `private`: decidir "service-role-only" e revogar `USAGE … FROM authenticated`, ou ligar RLS nas 87 tabelas; congelar `eva_effective_capabilities`/`eva_has_capability` atrás de pgTAP                                                                                                        | 🔒       | sim (1 migration + testes)      |
| M8  | Fila: escolher pgmq como única pista e mover `agent_message_jobs`, outbox de e-mail e de relatório para ela (retry, VT e DLQ iguais); parar de reescrever `claim_agent_message_jobs` (7 versões)                                                                                                    | 📈🔧     | sim, pista a pista              |
| M9  | Alinhar o AGENTS.md com a prática (DEFINER é a regra em 91% das funções) ou fixar a regra e aplicá-la nas novas                                                                                                                                                                                     | 🔒🔧     | sim                             |

### Grande (depois; lista curta, só para registro)

- Baseline de migrations: depois da reconciliação prod × repo, consolidar as 382 migrations (190
  funções redefinidas, 122 arquivos só de função, 27 só de dados) num `schema.sql` de base + migrations
  novas. Só com ambiente de staging real.
- `process-message/index.ts` (2.517 linhas): quebrar em módulos em `_shared` quando houver testes de
  comportamento em volta; não antes.

- Fechar o legado `src/pages` (33 mil linhas, 100 `any`): a cada tela tocada, migrar para v11 e apagar a
  antiga; não migrar em bloco.
- `docs/eden` (430 arquivos): mover para um repositório de arquivo ou pasta `archive/` quando nenhum
  teste/script depender dele (depois de M2).

---

## 6. O que apagar (lista objetiva)

Já apagado em 16/10 (`d9a15398`): workflows `*-once`, scripts de materialização, ErpPage, Index,
CommercialManagementPage, 16 componentes shadcn, gates under10.

Seguro agora (sem dependência):

- `src/components/ui/sidebar.tsx`, `src/hooks/use-mobile.tsx` — PR #500.
- Testes órfãos (Q1): `tests/unit/{patient-cpf-entry,patient-finance-scoped,patient-login-otp-fallback,patient-otp-verification-recovery,patient-pf-pj-entry,patient-registration-native-session,patient-trial-entry}-release-scope.test.mjs`, `tests/unit/patient-whatsapp-readiness.test.mjs`, `tests/*.test.mjs` (4), `tests/sql/*.sql` (2), `tests/unit/*.test.sh` (2).
- Workflows manuais que não rodam há mais de 6 semanas (último disparo conferido via `gh run list`):
  `reconcile-central-smoke-login-once.yml` (10/08), `eva-unification-discovery.yml` e `-policy.yml`
  (12/08), `eden-production-host-fake-smoke.yml` e `eden-staging-fake-preflight.yml` (14/08),
  `eden-final-business-os-certify.yml` (18/08), `pr156-direct-validation.yml` (22/08, falhou),
  `vps-readonly-inventory.yml` (26/08, falhou), `diagnose-production-scheduler-credential.yml` (29/08),
  `eden-ci-format-repair.yml` e `eden-runtime-sync.yml` (01/09), `eden-production-vps-preflight.yml`
  (20/09); nunca rodaram: `deploy-production-ui-only-pr156.yml`, `rollback-production.yml` (só imprime
  "rollback desligado"). Total: 14 de 40 workflows.
- 17 dependências sem importador em `package.json` — PR #504.

Seguro depois do novo release (M1): `deploy-production.yml`, 55 JSONs `docs/eden/specs/*release*`,
`eva-pr156-backend-substrate-package-20260819.json`, `scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs`
e `run-pr156-reconciled-migration-release.sh`, 48 testes de YAML.

Seguro agora, provado pelo grafo de imports (nenhuma entrada de produção chega neles):

- `src/lib/orchestrator/` (17 arquivos), `src/config/orchestrator/` (3), `src/lib/eva/high-risk-guards.ts`,
  `src/lib/eva/unified/` (16), `src/lib/llm-gateway/` (8), `src/lib/eva/public-data/` (7),
  `src/lib/eva/v11/rules.ts`, `src/lib/eva/v11/insights.ts`, `src/lib/eva/notion-governance.ts`,
  `src/lib/eva/crm-shadow-evals.ts`, `src/lib/eva/security-screening/criminal-background.ts`,
  `src/lib/eva/live-map/telemetry-view.ts`, `src/lib/eva/lead-vault/{campaign-draft-plan,query-intent,segment-service}.ts`,
  `src/lib/eva/v11/{activation-readiness,finance-human-test}.ts`, `src/lib/eva/business-decisions.ts` e
  `product-identity.ts` (lidos só por `scripts/eden`), `src/lib/phoneMatch.ts`, `src/lib/eva/sidebar-context.ts`,
  `src/pages/v11/AutoModuleV11Page.tsx`, `src/components/clinic/NativePatientOnboardingSection.tsx`,
  `src/components/eva/unified/RoleCapabilityGuard.tsx`, `src/hooks/useEvaLlmChat.ts`,
  `src/integrations/supabase/{auth-middleware,client.server}.ts`, `src/assets/2m-digital-logo.png`.
- `workers/eva-queue/src/`: `dispatch-authority.ts`, `distribution-delivery-fake-*.ts` (4),
  `distribution-delivery-preparation.ts`, `distribution-persistent-fake-runner.ts`, `distribution-runtime.ts`,
  `providers/fake-provider.ts` (os 3 `*-smoke.ts` ficam enquanto `eva-queue-fake-only.yml` existir).
- Os 28 testes que só cobrem o acima (`tests/unit/eva-unified-*`, `llm-gateway-prebuild`, `orchestrator-*`,
  `sales-orchestrator-*`, `distribution-delivery-fake-*`, 9× `eva-pr156-*`, `public-data-core`, `lead-vault-*`,
  `notion-governance`, `criminal-background-*`, `eva-v11-insights`, `activation-readiness`,
  `finance-human-test-contract`, `crm-shadow-evals`, `eva-llm-retired-hook`, `native-patient-onboarding-ui`,
  `product-sidebar-context`, `phoneMatch`, `eva-v11-precompiled-foundation`, `whatsapp-open-invoice-contract`).
- `scripts/`: 16 arquivos sem referência nenhuma (8 `verify-*-local.mjs`, `infrastructure/validate-llm-node-*`,
  `rfb-incremental/ops/*`, `eden/reconcile-eva-finance-maximum-completeness-proof.mjs`) e
  `deploy/infrastructure/llm-node/` (15 arquivos da VPS de LLM aposentada).

Seguro com confirmação do dono (decisão de produto ou operação):

- Telas demo nunca ligadas: `LeadVaultPage` + `src/lib/eva/lead-vault/*` + `src/routes/api/lead-data/*`,
  `InfrastructureControlV11Page` + `src/lib/eva/infrastructure/*`, `EvaLiveMapV11Page`; chat privado em
  `server.ts:90-342`. Ou liga com dados reais, ou apaga (≈ 3.000 linhas).
- Edge functions sem chamador no repo (cada uma exige remover de `inventory.json`/`config.toml` **e**
  despublicar em prod): tombstones 410 `agent-runtime-diagnostics`, `clinic-test-connection`,
  `mobmedical-probe`, `uazapi-get-instance-token`, `commission-financial`; duplicata `blast-start`;
  `eva-revenda-commission-preview` + `_shared/mobimedical-reseller-policy.ts`; `advanced-agent-report`,
  `send-media`, `simulator-clinic-create`, `eva-voice-library-render`, `notion-governance`,
  `agent-handoff-worker`, `aiqfome-base-enrichment`. **Manter** (decisão de 16/10): `chip-warmup*`,
  `warmup-processor`, `asaas-*`, `salvy-*` (webhooks/produto).
- `scripts/eden`: 43 de 52 arquivos (~6.900 l) não são usados por `ci.yml` nem `deploy-production.yml`;
  dependem só dos workflows Éden parados. Sair junto com eles (M2).
- 23 scripts "docs-only" (`verify-*-local.mjs`, `bootstrap-vps.sh`, `rollback-vps.sh`…): são ferramentas
  locais; manter numa pasta `scripts/local/` ou apagar, mas tirar do caminho principal.

---

## 7. Redução estimada

| Fonte                                                                           | Linhas hoje | Depois | Redução                                                  | Confiança                   |
| ------------------------------------------------------------------------------- | ----------- | ------ | -------------------------------------------------------- | --------------------------- |
| `src`/`workers` inalcançáveis (grafo de imports)                                | 10.100      | 0      | −10.100                                                  | alta                        |
| Testes que só cobrem esse código morto                                          | 4.900       | 0      | −4.900                                                   | alta                        |
| Testes nunca executados (PR #510 já tira 1.100)                                 | 1.900       | 0      | −1.900                                                   | alta                        |
| Workflow de deploy + reconciliação + 48 testes de YAML + manifests + pacote     | ~12.000     | ~1.000 | −11.000                                                  | alta, após M1               |
| Telas demo nunca ligadas + chat privado morto                                   | ~3.000      | 0      | −3.000                                                   | média (decisão de produto)  |
| Edge functions sem chamador (fora as KEEP)                                      | ~1.500      | 0      | −1.500                                                   | média (exige despublicar)   |
| `scripts/` sem referência + `scripts/eden` fora do pipeline + workflows parados | ~9.000      | 0      | −9.000                                                   | média                       |
| Sidebar + 17 deps (PRs #500, #504)                                              | ~1.000      | 0      | −1.000                                                   | feito                       |
| Wrappers `rpc`, `corsHeaders`, `json()`, helpers de erro                        | ~600        | ~150   | −450                                                     | alta (refactor, não delete) |
| **Total**                                                                       |             |        | **≈ −43.000 linhas, 0 mudança de comportamento visível** |                             |

Isso é ~16% das 270 mil linhas de código próprio (sem `products/super-gestor`). Movendo
`products/super-gestor` (137 mil linhas) para o repositório dele, o repositório da Eva fica com
**menos da metade do tamanho atual**. Com o legado de `src/pages` migrado tela a tela (grande),
mais −15 mil.

Complexidade: o deploy sai de "10 lugares para editar" para "1 arquivo novo por release";
a suíte de testes de ~14 min para ~5; o número de workflows de 40 para ~15.

---

## Apêndice técnico

### A. Números medidos

- `deploy-production.yml`: 2.301 linhas; 151 `- name:`; seções: inputs 183 / guardas+select 1.083 /
  certificação 519 / trabalho 516. 92 commits no arquivo, 55 desde 01/10. 41 commits em outubro em
  `prepare-pr156-ephemeral-migration-reconciliation.mjs`.
- Testes: 542 arquivos / 64.398 linhas; 488 vitest (~2.569 `it`), 23 `.test.mjs`, 7 specs e2e;
  pgTAP em `supabase/tests/database`: 144 / 24.414. 48 lêem o YAML; 94 lêem fonte como texto.
- `any`: `supabase/functions` 137, `src/pages` 100 (`v11` 1), `workers` 12, `src/components` 7,
  `src/lib` 3, `src/server.ts` 0. Piores: `process-message/index.ts` 38, `AgentWizard.tsx` 32,
  `SimulatorPage.tsx` 21, `BlastDetailPage.tsx` 12, `advanced-agent-report/index.ts` 11.
- `catch` vazio: 54 de uma linha + ~67 blocos comentados ≈ 120.
- Dinheiro: 142 colunas `*_cents`; reais em `crm_leads.value` e `crm_erp_commercial_integration.amount`.
- Fuso: 91 `current_date` × 51 `at time zone` nas migrations.

### B. Achados de correção com arquivo:linha

| #   | Onde                                                                                                                  | Problema                                       | Estado  |
| --- | --------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------- | ------- |
| 1   | `src/pages/v11/FinanceMonthCloseControlV11Page.tsx:22-27`                                                             | `currentWeekStart` em UTC                      | PR #499 |
| 2   | `src/pages/v11/finance-operation/FinanceOperationPage.tsx:372`                                                        | competência/vencimento em UTC                  | PR #499 |
| 3   | `src/components/crm/lead-tabs/NativeSalePreparationSection.tsx:337-339`                                               | vencimento D+1 em UTC                          | PR #499 |
| 4   | `src/components/crm/lead-tabs/ConversationTab.tsx:40-68`                                                              | resposta atrasada sobrescreve lead atual       | PR #499 |
| 5   | `src/server.ts:363`                                                                                                   | `request.json()` sem limite sem Content-Length | PR #499 |
| 6   | `supabase/functions/erp-crm-command/index.ts:20`                                                                      | `amount` aceita `Infinity`                     | PR #499 |
| 7   | migrations `20260808160347:250,289-290`, `20260817144041:420,429`, `20260808160320:166,169`, `20260818190400:363,954` | `current_date` em UTC                          | Q4      |
| 8   | `src/lib/patient-auth-server.ts:942,1055`                                                                             | falha de RPC de tentativa engolida             | Q5      |
| 9   | `supabase/functions/_shared/request-security.ts:521-522`                                                              | token via query string                         | Q7      |
| 10  | `src/server.ts:87,196-208`                                                                                            | mapa de rate-limit sem poda                    | Q6      |
| 11  | `.github/workflows/ci.yml` lane `patient-fast`                                                                        | Playwright sem `EVA_E2E_NETWORK_ISOLATED`      | Q3      |
| 12  | `tests/unit/production-forward-only-deploy.test.ts`, `patient-otp-immediate-release.test.ts`                          | falham no Windows (symlink, `/bin/bash`)       | Q9      |

### C. Padrão do novo `validate.mjs` (esboço)

```js
// releases/<data>-<nome>.json → falha com código NO_GO_* antes de qualquer mutação
const r = JSON.parse(fs.readFileSync(file, "utf8"));
assertKeys(r, ["sha", "migrations", "edgeFunctions", "application", "operations"]);
assert(/^[0-9a-f]{40}$/.test(r.sha), "NO_GO_SHA");
for (const m of r.migrations)
  assert(fs.existsSync(`supabase/migrations/${m}`), `NO_GO_MIGRATION_MISSING:${m}`);
for (const f of r.edgeFunctions)
  assert(inventory[f] && fs.existsSync(`supabase/functions/${f}/index.ts`), `NO_GO_EDGE:${f}`);
for (const op of r.operations) assert(ALLOWED_OPERATIONS.has(op), `NO_GO_OPERATION:${op}`);
```

Um teste de tabela (`validate.test.ts`) com 10 JSONs bons e ruins substitui os 48 testes de YAML.

### D. Lógica financeira duplicada SQL × TS (pares exatos)

| Regra                                                     | SQL (vale em prod)                                                                                | Cópia TS                                                                                                                           | Estado                                                        |
| --------------------------------------------------------- | ------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| Comissão semanal progressiva por faixa                    | `private.eva_finance_weekly_commission_amount` (`20261015060400:70-72`)                           | `calculateEvaFinanceProgressiveCommissionCents` + faixas padrão (`src/lib/eva/v11/api.ts:440-490`)                                 | viva (prévia na tela) — duas implementações das mesmas faixas |
| Repasse franquia 30% × (recebido − imposto − reserva LSX) | `private.eva_franchise_accrue_share_for_payment` (`20261017000100:309`, `20261019130200:528,699`) | `calculateResellerShare` (`_shared/mobimedical-reseller-policy.ts:148`); `franchiseShareCents` em `rules.ts:67` é stub que lança   | só via edge órfã `eva-revenda-commission-preview`             |
| Comissão mensal do vendedor (3 parcelas / anual)          | `private.eva_revenda_seller_commission` (`20261019130200:842-905`), `20260808160915:242`          | `buildSellerPeriodCommission`/`buildInstallments` (reseller-policy `:214,305`), `splitAcrossFirstThreeReceivables` (`rules.ts:46`) | mortas; a UI usa `eva_seller_commission_preview` (SQL)        |
| Faixas R$10k / passo R$5k / +500 bps                      | defaults de tabela (`20260808160145:295-296`)                                                     | `commissionTierMultiplierBps` (`rules.ts:5`)                                                                                       | só teste                                                      |
| Pool de comissão de licitação ≤ 30%                       | check (`20260808160320:238`)                                                                      | `tenderCommissionPoolCents` (`rules.ts:89,101`)                                                                                    | só teste                                                      |
| Multa de cancelamento 30% × meses restantes               | `20261019140100:153`                                                                              | `patientCancellationFineCents` (`patient-contract-client.ts:211`)                                                                  | espelho intencional para prévia                               |

### E. Fontes

Relatórios das quatro frentes desta sessão (duplicação, correção, testes, banco/edge), o mapa de código
morto de 16/10 (`codigo-morto-MAPA.md`), o plano de organização (`organizar-codigo-plano.md`) e o
registro do CI do PR #426 na pasta de notas compartilhada.
