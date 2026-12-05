# EVA / ÉDEN — PR #156 — EXECUÇÃO FINAL ÚNICA — META 5 MIN — 2026-08-19

Status: FINAL_EXECUTION_AUTHORITY
Owner: Éden / Product Owner
Branch única: `prep/eva-full-eden-under10-20260818`
PR: #156

## Missão

Concluir a PR #156 de ponta a ponta em uma única sessão, sem discovery repetido, sem enfraquecer testes e sem exigir intervenção humana entre pequenas correções.

Meta operacional: **5 minutos de execução direta** no caminho totalmente quente/limpo.
Janela desejada: **até 20 minutos** com correções pequenas e provas reais.

Esses tempos são metas de desempenho, não autorização para omitir prova. A certificação agregada final conserva teto próprio de 600s e o seal/drift conserva teto próprio de 300s; a janela de 1200s é a sessão total, incluindo pequenas correções.

## Organização multiagente

Use o máximo de agentes/lanes simultâneos que a plataforma permitir, respeitando independência de arquivos e autoridades.

### Sol — coordenador único

Sol coordena a execução completa e não disputa arquivos com workers. Responsabilidades:

- congelar HEAD e escopo;
- distribuir lanes;
- ler receipts compactos;
- rotear falhas para a menor causa raiz;
- serializar commits/correções que toquem arquivos compartilhados;
- reconciliar resultados no mesmo SHA;
- fechar evidence/proof ledgers;
- autorizar seal/merge/release somente com provas completas.

Sol não é uma lane de prova independente obrigatória. A antiga regra `SOL_REQUIRED=false` significa que deep escalation de Sol não é requisito para PASS; não proíbe Sol de coordenar. Autoridade: `docs/eden/evidence/PR156-SOL-COORDINATION-RECONCILIATION-20260820.json`.

### Terra — execução pesada

Use Terras disponíveis para lanes de infraestrutura/integração independentes, por exemplo:

- DB reset + migrations + pgTAP;
- backend substrate/reconciliação;
- Edge Functions/Deno;
- build/container/release;
- staging/produção/smoke após seal.

### Luna — testes e contratos independentes

Use Lunas disponíveis para lanes paralelas, por exemplo:

- format/typecheck/lint;
- unit/coverage;
- E2E/Playwright;
- Éden/contracts/product identity;
- finance/clinic/agent context;
- security/privacy;
- navigation/UI smoke.

Regra: nenhum agente altera arquivo compartilhado sem coordenação do Sol. Paralelismo é para provas independentes; correções conflitantes são serializadas.

## Finance — prioridade máxima de completude

Além do contrato `docs/eden/specs/full-eden-under10/financial-intelligence.json`, seguir obrigatoriamente:

- `docs/eden/EDEN-EVA-FINANCE-MAXIMUM-COMPLETENESS-PR156-20260820.md`
- `docs/eden/specs/full-eden-under10/financial-maximum-completeness-20260820.json`

Objetivo Finance da #156: `MAXIMUM_INTERNAL_COMPLETENESS_READY`.

Finance deve ficar o mais completo possível em produção, incluindo Finance V11 actuals, contas a pagar/receber, aging, tesouraria, caixa, liquidez, runway, procure-to-pay, order-to-cash pré-settlement, fechamento mensal, lock/reopen, conciliação, intercompany, orçamento, forecast, cenários, variance, unit economics, CAC/LTV/payback, DRE/caixa/balanço projetados, health brief, capital allocation DRY_RUN, CAPEX/ativos/depreciação/prepaids, fornecedores/documentos, centros de custo/rateios/shared services, comissões calculadas sem payout, bridge fiscal/contábil, controle de impostos sem pagamento, consolidação multiempresa, Action Center, maker-checker e contexto financeiro capability-gated para agentes.

Não simplificar Finance para apenas Financial Intelligence. Finance V11 continua sendo a autoridade única de actuals/ledger.

Finance pode calcular, reconciliar, fechar, aprovar, preparar settlement e registrar obrigação. Não pode executar dinheiro.

Bloqueios absolutos durante e após release desta #156:

- pagamento/PIX/TED/payout/settlement externo: OFF;
- pagamento de fornecedor: OFF;
- pagamento de comissão: OFF;
- distribuição de lucro real: OFF;
- recolhimento tributário automático: OFF;
- `finance_posting` externo não autorizado: OFF;
- simulação/recomendação/aprovação nunca promove automaticamente para pagamento.

## Conhecimento já adquirido — NÃO REDESCOBRIR

Os testes reais no Mac/Docker revelaram e já direcionaram correções para:

- migration de period lock com identificador PL/pgSQL ambíguo;
- portal anon hardening incompatível com replay limpo;
- pgTAP apontando autoridade financeira errada;
- portal privilege assertion incompatível com função ausente;
- application catalog test dependente de histórico inexistente;
- capital guard validator invertido;
- Product Identity com claims proibidos;
- preflight com greps silenciosos ausentes;
- harvest PR147 interpretando descrição como path;
- Playwright cache macOS;
- `final-200-decisions-runtime-overlay.yaml` inválido;
- `CalendarLock` incompatível;
- quatro rotas MCP fora do formato esperado;
- coverage V8 falhando quando `node` era um shim para Bun;
- UI-only build mode não encaminhado ao Vite;
- rollback UI sem verificação pública;
- release/staging com `--include-all` excessivo;
- Edge deploy amplo em vez de manifest-driven;
- pacote de Backend Substrate incompleto frente ao delta pós-W0;
- seal dependente somente de IDs de GitHub Actions;
- política antiga `Sol forbidden` conflitante com coordenação final;
- drift pós-prova não mecanicamente limitado a evidências;
- detailed gates passíveis de inferência indevida a partir de coverage geral.

Não repetir investigação dessas causas. Apenas validar o estado atual e corrigir nova falha observada.

## Evidência real já obtida durante a preparação

Em SHAs anteriores da mesma branch foram provados:

- Supabase local funcional via Docker;
- replay completo de migrations;
- `PR156_DB_PGTAP_PASS`;
- 993 testes DB verdes após correções;
- domain static validators verdes;
- Product Identity contract verde;
- Finance Intelligence/Health verdes;
- Agent Context verde;
- Clinic/Operating Core alcançados no preflight;
- Playwright/Chromium disponível;
- execução chegou ao `CERTIFY_FULL` paralelo.

Essas evidências servem como histórico de diagnóstico, mas NÃO substituem a certificação final same-SHA.

## Pré-condições obrigatórias — antes das lanes pesadas

1. `git fetch origin prep/eva-full-eden-under10-20260818`.
2. Checkout detached do HEAD remoto exato.
3. Registrar SHA de 40 caracteres.
4. Nenhum outro agente/processo altera a branch durante a certificação final.
5. Node real 22.x disponível para Vitest coverage.
6. Proibir `node -> bun` como runtime de `@vitest/coverage-v8`.
7. Docker pronto.
8. Supabase CLI 2.111.0 compatível.
9. Deno e Bun disponíveis.
10. Playwright Chromium warm.
11. Rodar primeiro, fail-closed:

```bash
node scripts/eden/eva-pr156-final-static-preflight.mjs
bash scripts/eden/eva-pr156-node22-runtime-check.sh
```

Se qualquer um falhar, corrigir antes de gastar a janela pesada.

## Plano de execução — janela paralela principal

Depois do preflight barato, disparar em paralelo lanes independentes.

### LANE APP

- release planes validator;
- prebuild/contracts;
- edge inventory static validation;
- `format:check`;
- `typecheck`;
- `typecheck:workers`;
- `lint`;
- final Business OS static gate.

### LANE TESTS

- `test:coverage` em Node 22 real;
- testes unitários necessários;
- Deno check de todas as Edge Functions.

### LANE DB

- Supabase local warm;
- `db reset --local --no-seed`;
- pgTAP completo;
- nenhuma produção usada como substituto.

### LANE E2E

- build Linux;
- Playwright E2E;
- login atual sem regressão;
- navegação/hubs principais;
- telas críticas sem white screen;
- capability pendente deve falhar fechada;
- Finance workspaces críticos devem ser navegáveis sem white screen.

### LANE EDEN/SECURITY

- Product Identity;
- release planes;
- Activation Registry;
- Clinic/Finance/Agent Context;
- Finance Maximum Completeness authority;
- external effects default false;
- nenhum segredo/PII novo;
- nenhuma autoridade duplicada;
- provas suplementares obrigatórias descritas em `docs/eden/specs/full-eden-under10/pr156-final-supplemental-proof-gates-20260820.json`.

## Provas suplementares — NÃO INFERIR

Antes de fechar ledgers, executar e registrar explicitamente:

- reconciliação de secret scan;
- full Gitleaks do delta;
- dependency audit de produção;
- superior Business OS gate;
- mapeamento de testes executados para `securityNegativeSuite`;
- mapeamento de testes executados para `crossTenantProductCapability`;
- mapeamento de testes executados para `concurrencyRaceLoad`;
- mapeamento explícito dos 8 business cycles;
- mapeamento explícito dos proofs de `financial-maximum-completeness-20260820.json`.

Se um gate detalhado não tiver teste executado que realmente prove o invariante, criar o menor teste dirigido faltante. É proibido marcar PASS apenas porque `test:coverage` ou `CERTIFY_FULL` passou no topo.

Artefato esperado:
`.artifacts/pr156-validate/full-<SHA>/supplemental-proof-map.json`.

## Política de falha

Quando uma lane falhar:

1. outras lanes independentes continuam;
2. Sol lê somente receipt/log dirigido da lane;
3. usar `docs/eden/specs/full-eden-under10/codex-failure-router-20260819.json` quando houver rota;
4. corrigir a menor causa raiz;
5. não enfraquecer teste, threshold, RLS, gate ou regra de negócio;
6. repetir somente a lane afetada primeiro;
7. quando todas estiverem verdes, executar UMA certificação final agregada same-SHA.

Não reiniciar toda a bateria a cada erro local se a correção puder ser provada dirigida antes.

## Congelamento final de SHA

Depois da última correção:

- congelar novo HEAD;
- nenhuma mudança de implementação adicional;
- executar certificação agregada no SHA final;
- gerar receipt/evidence pack nesse mesmo SHA;
- gerar supplemental-proof-map no mesmo SHA.

Se qualquer commit de implementação ocorrer depois, a autoridade de seal anterior fica inválida.

## Proof ledgers, provenance e seal

No SHA final verde, reconciliar sem reexecutar provas desnecessárias:

- QA results;
- Lane Ledger;
- Hotspot Merge Ledger;
- Clinic proof;
- Finance proof;
- Finance Maximum Completeness proof mapping;
- Final State;
- evidence pack;
- supplemental proof map;
- hashes/log tails necessários.

Mapa: `docs/eden/specs/full-eden-under10/pr156-proof-ledger-closure-map-20260819.json`.

Para execução Codex/local, gerar evidence pack com `scripts/eden/eva-pr156-build-evidence-pack.mjs`. Ele cria `evidenceSource=LOCAL_CONTENT_ADDRESSED`, `executionId` e `artifactDigest`. No `fullPrecertificationRun`, mapear `runId=executionId` e `artifactId=evidencePackPath` somente como aliases explícitos de compatibilidade — nunca fingir IDs de GitHub Actions.

Usar `scripts/eden/verify-eva-full-eden-under10-seal-v2.mjs`, que valida a provenance local/GitHub e depois executa integralmente o verifier legado. Se houver commit posterior ao SHA testado, apenas `docs/eden/evidence/**` pode mudar; qualquer drift de código/script/config invalida o seal.

Só registrar `SEALED_FULL_EDEN_PREBUILD_CERTIFIED` se tudo apontar para o mesmo SHA testado e não houver P0/P1 conhecido bloqueante.

## Release planes

Autoridade: `docs/eden/EDEN-EVA-RELEASE-PLANES-20260819.md`.

### Frontend

Pode ser publicado independentemente, mas no fechamento definitivo da #156 deve corresponder ao código do SHA final certificado.

### Backend Substrate

Pacote: `docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json`.

Antes de produção:

- reconciliation com baseline W0 `20260817144519`;
- o pacote deve cobrir 100% das migrations locais pós-baseline;
- `supabase migration list --linked`;
- `supabase db push --linked --dry-run`;
- aplicar apenas pending migrations normais; `--include-all` é proibido;
- nunca reaplicar W0/históricas por simples presença no harvest;
- Edge Functions via `scripts/deploy-edge-functions-manifest.mjs`, somente funções do manifesto;
- não prune de funções remotas não relacionadas;
- provider/effect gates OFF.

### Activation

Não faz parte implicitamente do deploy de frontend/backend. Finance interno pode ser ativado/governado integralmente; qualquer liquidação monetária ou payout continua bloqueado. Demais módulos externos seguem seus gates específicos.

## Postura de efeitos externos durante fechamento

Até autorização específica:

- WhatsApp/dispatch real: OFF;
- Salvy real: OFF;
- email: OFF;
- voz/provider calls: OFF;
- campanhas reais: OFF;
- ERP writes: OFF;
- `finance_posting` externo: OFF;
- comissão: cálculo/apuração/fechamento permitidos; payout OFF;
- pagamentos externos/PIX/TED/payout: OFF;
- pagamentos de fornecedor: OFF;
- recolhimento tributário automático: OFF;
- distribuição de lucro real: OFF;
- MCP mutável externo: OFF;
- novos scheduler effects externos: OFF.

`EXTERNAL_EFFECTS=false` é requisito institucional de fechamento. Marcadores de env/UI não substituem gates reais de backend.

## Merge e produção

Somente depois do seal same-SHA:

1. confirmar PR mergeable/checks;
2. marcar ready e mergear #156;
3. capturar SHA exato da main resultante;
4. confirmar que o merge introduziu apenas o SHA certificado + evidências permitidas;
5. Backend Substrate: migration list + dry-run + pending push sem include-all;
6. Edge Functions: manifest-driven, sem pruning;
7. application/frontend/scheduler no SHA exato da main conforme plano aprovado;
8. smoke público;
9. confirmar login/session/navigation/hubs e release header;
10. confirmar Finance Maximum Internal Completeness em produção;
11. advisor pós-DDL;
12. confirmar rollback;
13. confirmar disparos externos e pagamentos continuam OFF.

## Critério de DONE

Não parar em `build passou` ou `PR mergeada`.
DONE exige:

- HEAD final same-SHA certificado;
- supplemental proof map PASS;
- Finance Maximum Internal Completeness READY;
- proof ledgers fechados;
- seal v2 + legado válidos;
- PR #156 mergeada;
- main exata implantada conforme plano aprovado;
- smoke de produção verde;
- rollback conhecido;
- Backend Substrate reconciliado/aplicado apenas no escopo autorizado;
- Activation Registry coerente;
- disparos externos OFF;
- pagamentos/settlements/payouts OFF;
- Éden atualizado como fonte canônica.

## Saída compacta obrigatória

Ao final, devolver somente:

```text
PR156_FINAL_SHA=<sha>
CERTIFY_FULL=<PASS|FAIL>
DB_PGTAP=<PASS|FAIL>
COVERAGE=<PASS|FAIL>
E2E=<PASS|FAIL>
EDGE_CHECK=<PASS|FAIL>
FINANCE_MAXIMUM_COMPLETENESS=<PASS|FAIL>
SUPPLEMENTAL_PROOF_MAP=<PASS|FAIL>
PROOF_LEDGERS=<CLOSED|OPEN>
SEALED_FULL_EDEN_PREBUILD_CERTIFIED=<true|false>
MERGED=<true|false>
MAIN_SHA=<sha|none>
FRONTEND_PRODUCTION=<PASS|NOT_RUN|FAIL>
BACKEND_SUBSTRATE=<APPLIED_EXACT|NOT_APPLIED|FAIL>
EXTERNAL_DISPATCH=<OFF|ON>
PAYMENTS_SETTLEMENT=<OFF|ON>
ROLLBACK_READY=<true|false>
TOTAL_EXECUTION_SECONDS=<n>
```

Se falhar definitivamente, devolver somente a menor causa ainda bloqueante + receipt correspondente.
