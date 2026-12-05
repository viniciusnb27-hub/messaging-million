---
id: EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818
status: SEALED_PREBUILD_CERTIFIED
owner: Eden / Terra
priority: P0_REVENUE_AUTONOMY
created_at: 2026-08-18
machine_manifest: docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json
materializer: scripts/eden/materialize-eva-orchestrator-under10.mjs
contract_runner: scripts/eden/eva-orchestrator-under10.sh
final_runner: scripts/eden/eva-orchestrator-under10-final.sh
postbuild_normalizer: scripts/eden/normalize-eva-orchestrator-under10-postbuild.sh
final_direct_execution_target_minutes: 8
hard_ceiling_minutes: 10
measured_direct_execution_seconds: 74
certified_source_sha: 5338f1f426fabeea438a1ecfdf37bb97d4005937
certification_run_id: 32138148233
external_effects: OFF
production_agent_mutation: false
---

# EVA — Orquestra multiagente selada para execução Under-10

## 1. Decisão executiva

Toda descoberta, arquitetura, prompt, catálogo, contrato, roteamento, policy, máquina de estados, teste, migration e wiring previsível da Orquestra deve ser antecipado. A rodada final do Codex deixa de ser uma implementação aberta e passa a ser uma materialização determinística.

```text
ANTES
ler dezenas de documentos
→ reconciliar branches
→ escolher arquivos
→ programar
→ criar testes
→ corrigir conflitos
→ certificar

UNDER-10
verificar base e hashes
→ materializar overlay selado
→ executar checks dirigidos paralelos
→ normalizar outputs regenerados pelo build
→ refazer e verificar o selo
→ registrar evidência
```

Nada funcional foi retirado para atingir o orçamento. O tempo é reduzido deslocando todo trabalho intelectual e de codificação para o prebuild, preservando a suíte completa como pré-certificação do mesmo SHA.

## 2. Resultado pretendido

```text
EVA_ORCHESTRATOR_SEALED_PREBUILD_READY
+ ZERO_FINAL_SCOPE_DISCOVERY
+ ZERO_FINAL_AGENT_DESIGN
+ ZERO_FINAL_PROMPT_DESIGN
+ ZERO_FINAL_ROUTING_DESIGN
+ ZERO_FINAL_POLICY_DESIGN
+ ZERO_FINAL_MIGRATION_DESIGN
+ ZERO_FINAL_TEST_DESIGN
+ FINAL_DIRECT_EXECUTION_TARGET_8_MINUTES
+ FINAL_DIRECT_EXECUTION_HARD_CEILING_10_MINUTES
```

O resultado máximo sem GO externo é:

```text
SALES_AUTONOMY_SHADOW_READY
```

Isso não significa produção, canário real, pagamento real ou substituição do agente legado.

## 3. Conteúdo preservado integralmente

A cápsula referencia conteúdo imutável por commit Git e caminho. Dessa forma não há resumo destrutivo nem perda de conteúdo.

| Fonte                 | SHA imutável                               | Conteúdo preservado                                                                                  |
| --------------------- | ------------------------------------------ | ---------------------------------------------------------------------------------------------------- |
| Orquestra M0          | `00985eba6e2d726bb4e4ce44474b956bb8036ef6` | contratos, agentes, router, policies, state machine, broker, trace, replay, testes e documentação M0 |
| Orquestra M1 e Seller | `056a1f39a0c577c2a337a52e59588c85bb2d0245` | shadow bridge, readiness, runtime M1 e harvest seller/CRM                                            |
| Autonomia comercial   | `f0ff4642f3eb60ba6f47087313f22728d81a96de` | Constituição, catálogo de oito agentes, prompts, tools, estados e 45 evals                           |
| Base corrente selada  | `4bcf47d84f5764914dba3d8732d50f4482972db1` | `main` com guardas recentes de CI, formatação, segurança e Éden                                      |

O manifesto máquina contém a lista exata de arquivos copiados, renomeados, gerados e patchados.

## 4. Catálogo final da primeira Orquestra

```text
1. eva_orchestrator
2. eva_outbound_acquisition
3. eva_sales_b2c
4. eva_sales_b2b
5. eva_access_scheduling
6. eva_compliance_handoff
7. eva_sales_auditor_shadow
8. legacy_sales_monolith_v1
```

Regras permanentes:

```text
customer_facing_agent_limit = 1 por turno
auditor_customer_effect = false
legacy_agent_remains_sovereign = true até rollout explícito
```

O M0 legado utiliza nomes anteriores. A cápsula gera uma camada de alias canônica sem apagar os testes e contratos já provados:

```text
eva_reception_router  → eva_orchestrator
eva_b2c_sales         → eva_sales_b2c
eva_b2b_sales         → eva_sales_b2b
eva_access_scheduling → eva_access_scheduling
eva_compliance_handoff→ eva_compliance_handoff
legacy_specialist     → legacy_sales_monolith_v1
```

Outbound e Auditor são acrescentados como agentes canônicos, sem alterar o fluxo legado.

## 5. Agente legado congelado

```text
id: 6bffe308-48d7-45d6-84ab-883035fe3231
name: Agente IA 2 - Vendas SPIN
prompt_chars: 28371
prompt_md5: aa500f93f0a92232bad00a53ada8ff2e
```

A cápsula não edita esse agente, não altera seu binding e não muda o prompt ativo. O novo runtime somente observa em `shadow` e sempre retorna:

```text
shouldAffectLegacyFlow = false
```

## 6. O que fica pré-codificado

### Núcleo da Orquestra

- Context Envelope;
- classificação;
- Policy Engine;
- roteamento determinístico;
- precedência Safety > Privacy > Security > Business;
- allowlist de tools;
- anti-loop;
- limite de hops;
- fake Tool Broker;
- idempotência;
- efeito `UNKNOWN` sem retry cego;
- trace e replay;
- shadow hook;
- M1 bridge;
- readiness.

### Autonomia comercial

- Constituição compartilhada;
- prompts separados por especialista;
- catálogo e versões;
- B2C;
- B2B;
- outbound;
- acesso/agendamento;
- compliance/handoff;
- auditor shadow;
- fallback legado;
- máquina de estados até `PAID_AND_ACTIVATED`;
- tool/capability matrix;
- adapter dos marcadores legados;
- 45 evals.

### Persistência pré-construída

A materialização gera uma migration aditiva para:

- versões de agentes;
- bindings e rollout;
- traces shadow;
- eventos de estado comercial;
- resultados de eval;
- RLS;
- grants fail-closed;
- índices e invariantes de zero efeito.

A migration é criada no Git para validação e aplicação governada posterior. Nenhuma migration remota é executada pela preparação.

### Worker já preparado

A cápsula aplica um patch determinístico no `process-message-worker`:

```text
mensagem recebida
→ EVA_SALES_AUTONOMY_MODE
→ shadow router
→ trace sem conteúdo bruto
→ tentativa de persistência do trace
→ fluxo legado continua exatamente como antes
```

Falha do shadow é `fail-open` apenas em relação ao fluxo legado, porque o shadow não pode derrubar o atendimento existente. Ela continua registrada como finding operacional.

## 7. Prompts e custo

O prompt monolítico não é apagado. Ele permanece baseline e fallback.

O novo runtime gera:

```text
Constituição compartilhada
+ prompt somente do especialista escolhido
+ Context Envelope
+ offer/knowledge snapshot
+ tools permitidas
+ estado persistido
```

Preços, URLs, telefones, segredos, campanhas e SLAs voláteis não entram em prompt novo.

## 8. Modos e gates

```text
off     = somente legado
shadow  = nova Orquestra observa; zero efeito
fake    = Orquestra e tools simuladas
canary  = código preparado, execução bloqueada sem GO
active  = código preparado, execução bloqueada sem GO
```

Sem autorização separada, somente `off`, `shadow` e `fake` são permitidos.

Continuam OFF:

- WhatsApp real pelos novos agentes;
- email;
- Salvy;
- voz;
- checkout/provider real;
- Pix;
- finance posting;
- sales commission;
- mutação do agente de produção;
- deploy remoto;
- aplicação remota de migration.

## 9. Materialização determinística

Validação do contrato:

```bash
bash scripts/eden/eva-orchestrator-under10.sh check
```

Materialização local controlada:

```bash
bash scripts/eden/eva-orchestrator-under10.sh materialize
```

Execução final única, após a pré-certificação do mesmo SHA:

```bash
bash scripts/eden/eva-orchestrator-under10-final.sh execute
```

O materializador:

1. confirma o SHA da `main`;
2. confirma que não houve drift nos hotspots;
3. busca os três commits imutáveis;
4. copia os arquivos exatos;
5. gera prompt registry TypeScript;
6. gera alias da Orquestra canônica;
7. gera shadow router para Edge Function;
8. gera migration e pgTAP;
9. patcha package, env, ponteiros do Éden, manifesto superior, runner e worker;
10. gera seal SHA-256 de cada arquivo.

O runner final acrescenta a normalização delimitada das quatro rotas MCP regeneradas pelo build e refaz o selo antes do gate final.

Não há escolha livre de arquivo ou implementação durante a rodada final.

## 10. Pré-certificação e execução final

A suíte completa é executada antes e vinculada ao SHA da cápsula. A rodada final executa somente o delta dirigido em paralelo:

```text
Lane A: TypeScript
Lane B: 66 testes da Orquestra e autonomia comercial
Lane C: build
→ normalização pós-build das quatro rotas MCP
→ selo final e verificação de 94 arquivos
→ 45 evals e sales package gate
→ superior Eden gate
→ formato integral
→ patch portátil e evidência por hash
```

O runner mede o tempo direto e falha quando excede 600 segundos:

```text
NO_GO_TIME_BUDGET_EXCEEDED
```

A meta operacional permanece de 6 a 9 minutos; o teto absoluto é 10 minutos.

## 11. Prova observada

A pré-certificação integral foi executada sobre o código selado `5338f1f426fabeea438a1ecfdf37bb97d4005937`.

```text
run_id: 32138148233
result: PASS
direct_execution_seconds: 74
hard_ceiling_seconds: 600
agents: 8
prompts: 8
evals: 45
orchestrator_tests: 66
typecheck: PASS
build: PASS
sales_package_gate: PASS
superior_eden_gate: PASS
full_format_check: PASS
external_effects: false
legacy_agent_mutated: false
```

Hashes da cápsula certificada:

```text
patch_sha256: 84726a0e6fee6ff1c4878a78da0e746772afd7a0d06fe50280589b7de8e9321e
seal_sha256: 533a6a8edc95abe586c14ea647f0b9758c76bb926f08ac49d1b7ec980bf2264e
outside_baseline_sha256: 140e1da2c25822dd42988d712dd4f69ff4d55d3cb83c006235acb15e5ad85f4d
```

A evidência de CI fica fora do hash recursivo do código selado. Ela referencia os hashes do patch e do selo; alterar a evidência não altera a implementação certificada.

## 12. Fail-closed

Interromper sem improvisar quando houver:

- `main` diferente do SHA selado;
- hotspot modificado depois do selo;
- commit fonte indisponível;
- arquivo fonte ausente;
- hash legado divergente;
- efeito externo habilitado;
- auditor com efeito;
- segundo agente customer-facing no mesmo turno;
- migration ou teste falhando;
- CI completo não pré-certificado;
- duração superior a dez minutos.

Saídas possíveis:

```text
SALES_AUTONOMY_SHADOW_READY
NO_GO_CAPSULE_DRIFT
NO_GO_LEGACY_AGENT_CHANGED
NO_GO_SOURCE_COMMIT_UNAVAILABLE
NO_GO_TEST_FAILURE
NO_GO_TIME_BUDGET_EXCEEDED
```

## 13. O que ainda depende de GO externo

Depois do shadow provado:

- ligação real de provider;
- checkout e pagamento reais;
- canário com contatos autorizados;
- número/WhatsApp;
- credenciais;
- homologação bancária;
- rollout progressivo;
- decisão de substituir o binding legado.

Esses itens não exigem nova arquitetura. A cápsula prepara o código e os gates, mas respeita a autoridade humana para efeitos reais.

## 14. Estado desta preparação

```text
EVA_ORCHESTRATOR_UNDER10_SEALED_PREBUILD_CERTIFIED
+ FINAL_DIRECT_EXECUTION_PROVED_AT_74_SECONDS
+ FINAL_RUNNER_READY
+ PORTABLE_PATCH_READY
+ SALES_AUTONOMY_SHADOW_READY_AS_MAXIMUM_AUTHORIZED_RESULT
```

Não chamar de:

```text
PRODUCTION_READY
GO_LIVE
REAL_SEND_ENABLED
REAL_PAYMENT_ENABLED
```
