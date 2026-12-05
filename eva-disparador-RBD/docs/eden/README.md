---
id: EDEN-CANONICAL-INDEX
status: ACTIVE_CANONICAL_INDEX
owner: Eden / EVA
updated_at: 2026-08-21
execution_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
last_major_delivery_pr: 167
last_major_delivery_status: MERGED_2026-08-21
implementation_state: PR156_PR166_PR167_MERGED_CLEVEL_EDEN_MCP_UNDER30_PREBUILD_ACTIVE
proven_state_authority: docs/eden/evidence/full-eden-under10/PR156-PROVEN-STATE-20260819.json
deep_functional_audit: docs/eden/evidence/full-eden-under10/PR156-DEEP-FUNCTIONAL-AUDIT-20260819.json
production_ux_nav_audit: docs/eden/evidence/full-eden-under10/PR156-PRODUCTION-UX-NAV-AUDIT-20260819.json
live_posture_authority: docs/eden/evidence/full-eden-under10/W0-LIVE-READONLY-20260819.json
clevel_unified_experience_authority: docs/eden/EDEN-EVA-CLEVEL-UNIFIED-OPERATING-EXPERIENCE-20260821.md
clevel_unified_experience_machine_contract: docs/eden/specs/eva-clevel-unified-operating-experience-20260821.yaml
clevel_eden_mcp_under30_authority: docs/eden/EDEN-EVA-CLEVEL-EDEN-MCP-UNDER30-PREBUILD-20260821.md
clevel_eden_mcp_under30_machine_contract: docs/eden/specs/eva-clevel-eden-mcp-under30-prebuild-20260821.yaml
active_execution_handoff: docs/eden/EDEN-EVA-CLEVEL-EDEN-MCP-UNDER30-CODEX-EXECUTION-PROMPT-20260821.md
active_precomputed_fact_pack: docs/eden/evidence/clevel-unified-experience/CLEVEL-EDEN-MCP-PRECOMPUTED-FACT-PACK-20260821.json
clevel_unified_experience_planning_branch: eden/eva-clevel-unified-experience-20260821
clevel_unified_experience_planning_pr: 168
clevel_under30_final_execution_target_minutes: 30
clevel_unified_experience_external_effects: OFF
lsx_telemedicine_legal_authority: docs/eden/juridico/EDEN-JURIDICO-LSX-TELEMEDICINA-20260819.md
lsx_telemedicine_machine_contract: docs/eden/specs/lsx-telemedicina-commercial-legal-financial-20260819.yaml
---

# Jardim do Éden — índice canônico da EVA

O Éden é o cérebro institucional da Yatta e a memória canônica da EVA. Regras de negócio, arquitetura, decisões, escopo, riscos, melhorias, evidências e execução convergem para este diretório.

## Estado executivo atual

As fundações principais estão materializadas no `main`:

- PR #156, fundida em 20/08/2026: Business Operating System e Full Eden;
- PR #166, fundida em 21/08/2026: Éden e MCP ligados ao runtime e aos dados reais;
- PR #167, fundida em 21/08/2026: endpoint MCP autenticado habilitado no web runtime, mantendo o shutdown `MCP_ENABLED=false`.

A avaliação pós-merge do front confirmou que **capacidade materializada não equivale a experiência final unificada**.

O problema ativo agora é de arquitetura de produto e interação C-Level:

```text
FUNÇÕES HERDADAS + FUNÇÕES NOVAS EXISTEM
MAS AINDA CONVIVEM COMO ROTAS, MENUS, SHELLS E PÁGINAS CONCORRENTES
```

A execução ativa passa a unir, na mesma frente:

```text
EXPERIÊNCIA C-LEVEL UNIFICADA
+ ÉDEN FUNCIONAL COM DADOS REAIS
+ MCP AUTENTICADO, GOVERNADO E INTEGRADO
+ PRESERVAÇÃO TOTAL DAS FUNÇÕES
+ EXTERNAL EFFECTS OFF
```

Autoridades ativas:

```text
docs/eden/EDEN-EVA-CLEVEL-UNIFIED-OPERATING-EXPERIENCE-20260821.md
docs/eden/EDEN-EVA-CLEVEL-EDEN-MCP-UNDER30-PREBUILD-20260821.md
docs/eden/specs/eva-clevel-eden-mcp-under30-prebuild-20260821.yaml
docs/eden/EDEN-EVA-CLEVEL-EDEN-MCP-UNDER30-CODEX-EXECUTION-PROMPT-20260821.md
docs/eden/evidence/clevel-unified-experience/CLEVEL-EDEN-MCP-PRECOMPUTED-FACT-PACK-20260821.json
```

O handoff anterior `EDEN-EVA-CLEVEL-UNIFIED-UX-CODEX-EXECUTION-PROMPT-20260821.md` permanece histórico. O handoff ativo é o pacote Éden + MCP Under-30.

Estado correto da pré-construção:

```text
EVA_CLEVEL_EDEN_MCP_UNDER30_PREBUILD_SEALED
≠ IMPLEMENTAÇÃO FINAL EXECUTADA
≠ CANÁRIO
≠ GO LIVE
```

Nenhum efeito externo, provider, pagamento, campanha ou dispatch é autorizado por esta reorganização.

## Meta de execução final inferior a 30 minutos

A janela inferior a 30 minutos é a etapa final direta depois da pré-construção.

Para isso, o Éden antecipa:

- fact pack único;
- reaproveitamento obrigatório das PRs #156, #166 e #167;
- ledger rota/função;
- registry dos seis espaços;
- Entity 360 e Integration 360;
- adapters de domínio;
- tool packs MCP;
- scripts de validação;
- manifest de migrations/Functions exatas;
- sync incremental do Éden;
- templates de evidência;
- pre-certificação no mesmo SHA.

Não iniciar o cronômetro final com design aberto, discovery pendente ou código ainda por escrever. Se uma pré-condição faltar, o estado correto é `NO_GO_UNDER30_PRECONDITION_NOT_MET`, nunca redução silenciosa do escopo.

## Éden real e MCP integrado

### Éden

O Éden deve operar com:

- sessão Supabase real;
- empresa e capability reais;
- documentos do `main` sincronizados com path, SHA, hash, lifecycle e autoridade;
- FTS e busca híbrida com fallback governado;
- runtime facts com freshness/TTL;
- snapshots, confidence e query audit;
- regras críticas apenas `APPROVED|EFFECTIVE`;
- simulação `DRY_RUN_ONLY`;
- painel contextual em todos os seis espaços;
- zero fixture como estado final;
- zero segredo, PII indevida ou dado clínico comercial.

### MCP

O MCP continua sendo uma autoridade única e governada:

- endpoint `/mcp`;
- OAuth Supabase;
- JWT do usuário;
- empresa/produto/capability por tool;
- READ pack;
- COMMAND_ONLY pack interno via Command Bus;
- generic SQL proibido;
- tool desconhecida denied;
- service role nunca representa usuário;
- Event/Receipt/Trace;
- kill switch;
- external effects false.

O Éden fornece contexto e explicação. Policy e Command Bus continuam autorizando qualquer ação.

## Nova arquitetura C-Level

A EVA passa a ter seis espaços executivos como direção canônica de produto:

```text
COMANDO
CRESCIMENTO
OPERAÇÃO
PRODUTO
EMPRESA
SISTEMA EVA
```

Princípios:

- menos lugares para entrar;
- mais profundidade dentro do contexto;
- máximo de dois níveis necessários para o C-Level;
- busca e command palette encontram qualquer função autorizada;
- funções antigas continuam via visão integrada, drawer, deep link, alias ou atalho por papel;
- nenhuma função pode ser apagada por simplificação visual;
- toda informação crítica precisa explicar impacto e oferecer ajuste/ação governada;
- configurações pertencem ao domínio ou à entidade;
- toda integração recebe uma superfície Integration 360;
- o Éden permanece workspace profundo e também vira contexto disponível em cada decisão.

A matriz anterior de hubs e rotas continua como compatibilidade e autoridade histórica. Para a experiência C-Level futura, prevalecem os overlays de 21/08/2026, sempre subordinados às autoridades únicas e às regras de segurança do Business Operating System.

## Identidade oficial da EVA

Para clientes e mercado:

> **EVA é a IA proprietária da Yatta Tecnologia.**

Internamente:

```text
EVA = Business Operating System + AI Operating Layer
ÉDEN = cérebro institucional, memória, regras e autoridade canônica
```

“Proprietária” descreve o produto EVA — arquitetura, experiência, memória, regras, agentes, workflows, orquestração, inteligência e integrações desenvolvidas pela Yatta — e não afirma propriedade sobre foundation models ou serviços de terceiros.

“EVA controla o negócio” significa:

```text
SENSE → CONTEXT → DECIDE → PLAN → EXECUTE → RECONCILE → LEARN
```

Sempre sob C-Level, Capability/Policy, Command Bus e autoridades únicas. Controle nunca significa bypass de autorização.

## Autoridades únicas

- Identity: Supabase Auth.
- Context: EVA Context Engine.
- Customer/Lead: CRM existente estendido.
- Commands: EVA Command Bus server-side.
- Events: EVA Event Ledger append-only.
- Policy: Policy Arbiter.
- Agents/Workflows: registries versionados e runtime governado.
- Dispatch: autoridade única CAS/effect-lock/receipt.
- Finance actuals/ledger: Finance V11.
- Financial planning/forecast/simulation: EVA Financial Intelligence.
- MCP: EVA MCP Control Plane único.
- Product: Product Registry + Product Context.
- Applications/SSO launchers: registry histórico separado do Product Registry.
- Rules/Engineering: Éden/GitHub.
- Runtime projection/search: Supabase, sem virar segunda verdade.
- Notion: superfície governada; nunca segunda verdade.

## Regras permanentes

- Login/SSO/callback/session/reset/logout/deep links atuais são preservados.
- Empresa, membership, role, capability, produto, feature flag e RLS/RPC decidem acesso.
- C-Level não bypassa Policy Arbiter.
- Service role nunca é identidade de usuário no browser ou no MCP.
- Academy é interna no fluxo normal e precisa permitir learner flow completo pela própria EVA.
- Clínica/Portal Paciente podem ter UX própria, nunca auth paralelo.
- Produto != aplicação != tenant != empresa != cliente != franquia != unidade.
- Finance V11 é único ledger e única autoridade de actuals.
- Forecast nunca vira actual.
- Simulação/recomendação nunca vira autorização.
- Demonstrativo projetado sem premissa contábil aprovada fica N/D/fail-closed.
- Alocação de capital exige efeito operacional explícito; não aceita manipulação de caixa inicial.
- Financial Health usa apenas thresholds aprovados; threshold ausente permanece N/D.
- Identidade EVA pode chegar aos agentes autenticados; dados financeiros só chegam com capability adequada.
- Mudanças de WhatsApp, email, Salvy, banco/Pix/payout, telefonia, ClinicProvider real e demais efeitos reais exigem autorização específica.
- MCP interno, Notion, ChatGPT e Codex são alvos live/governed quando autorizados e comprovados.
- Dados clínicos não alimentam CRM comercial, scoring, mídia ou modelagem financeira individual.
- EVA não persiste áudio bruto.
- `UNKNOWN` nunca recebe blind retry em efeito sensível.
- Produção é forward-fix only.
- Remote Edge Functions inesperadas não são podadas automaticamente.
- Migration não é reaplicada por filename sem reconciliação.
- Nenhum item é concluído por estar apenas documentado/prebuilt.
- Nenhum domínio de controle termina como dashboard genérico/read-only quando o requisito é operação.
- Toda mutação sensível exige Context + Command + Capability/Policy + Event/Reason + Audit/Receipt + Reconciliation.
- Navegação global deve ter uma única autoridade visual; rotas legacy podem sobreviver como compatibilidade, nunca como segundo menu concorrente.
- Nenhuma retirada visual pode ocorrer antes do ledger de paridade rota/função.
- Para C-Level, a organização final é por seis espaços executivos, sem retirar atalhos próprios dos perfis operacionais.
- Toda configuração de negócio precisa ter owner e ficar no domínio ou entidade correta.
- Toda integração precisa expor conexão, scopes, mappings, bindings, webhooks, filas, limites, laboratório, segurança, rollout e histórico em uma superfície 360.
- Éden deve ser visível para admin/c_level e contextual às decisões; ausência do runtime produz readiness governado, não ocultação.
- MCP desconhecido, generic SQL e mutations fora do Command Bus permanecem denied.
- Tool MCP `COMMAND_ONLY` nunca autoriza efeito externo.

## Experiência operacional C-Level

### Comando

Prioridades, decisões, aprovações, exceções, pulso, metas, portfólio e histórico.

### Crescimento

Customer360, pipeline, aquisição, campanhas, propostas, parceiros, canais, ativação, retenção e expansão.

### Operação

Control Tower, conversas, filas, handoffs, entrega, pós-venda, suporte, cobrança operacional, readiness, incidentes e reconciliação.

### Produto

Portfólio, ofertas, preços, readiness, lançamentos, adoção, qualidade e operação dos produtos.

### Empresa

Estratégia, projetos, Finance, pessoas, Academy, capacidade, contratos, fornecedores, entidades, unidades e franquias.

### Sistema EVA

Éden, agentes, Orquestra, workflows, integrações, MCP, policies, dados, segurança, rollout, releases e evidências.

## Contrato de informação acionável

Uma tela C-Level não pode terminar em números sem sentido operacional.

Quando aplicável, toda informação precisa mostrar:

```text
ESTADO
MUDANÇA
EXPLICAÇÃO
IMPACTO
RECOMENDAÇÃO
AJUSTES POSSÍVEIS
PRÉVIA DO EFEITO
APROVAÇÃO
OWNER E PRAZO
FONTE E FRESHNESS
EVIDÊNCIA
```

Sem fonte, o valor permanece `N/D`; nunca é convertido em zero por conveniência visual.

## Contrato de preservação funcional

Antes da retirada de qualquer autoridade visual, o Codex deve gerar:

```text
docs/eden/evidence/clevel-unified-experience/ROUTE-FUNCTION-PARITY-LEDGER.json
```

Classificações autorizadas:

```text
KEEP_SPECIALIZED
EMBED_AS_VIEW
OPEN_IN_CONTEXT_DRAWER
REDIRECT_ALIAS
ROLE_SHORTCUT
ARCHIVE_VISUAL_AUTHORITY
```

`DELETE_FUNCTION` é proibido nesta reorganização.

## LSX Telemedicina — contrato, jurídico e custo

A negociação e a análise do fornecedor LSX têm autoridade própria no Éden:

```text
docs/eden/juridico/EDEN-JURIDICO-LSX-TELEMEDICINA-20260819.md
docs/eden/specs/lsx-telemedicina-commercial-legal-financial-20260819.yaml
```

Fatos de negócio registrados:

- primeira consulta de teste patrocinada pela LSX, com flag `usuario_teste`;
- conversão para `usuario_pagante` e suspensão por inadimplência como `usuario_suspenso`;
- compromisso mínimo mensal de R$ 3.500,00;
- MobiMedical emite nota, recebe do cliente e paga a LSX;
- consulta de especialidade a R$ 149,90 avulsa e R$ 99,90 para assinante, com escopo exato ainda a mapear;
- tabela de referência do contrato é sugestão comercial, não custo definitivo;
- regra de suspensão, reativação e revogação precisa ser concluída e formalizada.

Esses fatos podem alimentar conhecimento e cenários com premissas visíveis. Efeito no provider, suspensão automática, revogação, posting de fornecedor e pagamento real permanecem bloqueados até aditivo/confirmação escrita, revisão jurídica/fiscal, versão de preço/custo e testes.

## Capacidade funcional materializada

Existe fundação de código para: Éden Runtime Brain, Context Engine, Command Bus, Event Ledger/Reason Codes, Product Registry, Cockpit executivo, Customer360, Academy backend/native route, Clinic, Agent Factory, Workflow Studio, MCP Control Plane, Action Center/Search, Control Tower, Strategy/Projects, RH/Franchise/BI/Tenders/Security, Finance V11, Financial Intelligence, projected statements, capital allocation, Financial Health, Month Close, Intercompany e Accounting Bridge.

As PRs #166 e #167 elevaram especificamente Éden e MCP para leitura do runtime/dados reais e endpoint autenticado. A reorganização C-Level deve reutilizar essa fundação. Ela não autoriza reimplementar os mesmos motores nem criar autoridades paralelas.

## Estado de execução e certificação

A autoridade de release continua sendo a evidência observada no SHA e ambiente correspondentes. Documentos históricos não são prova automática do estado vivo atual.

Para esta frente:

```text
ARQUITETURA E CONTRATOS: PREPARADOS
ÉDEN/MCP BASE NO MAIN: MATERIALIZADA
PREBUILD UNDER-30: ATIVO
CÓDIGO DA REORGANIZAÇÃO C-LEVEL: A MATERIALIZAR/SELAR
CANÁRIO C-LEVEL: NÃO INICIADO
EXTERNAL EFFECTS: OFF
```

O futuro aceite exige, no mesmo SHA:

```text
100% ROTAS CLASSIFICADAS
ZERO FUNÇÃO PERDIDA
SEIS ESPAÇOS C-LEVEL
MÁXIMO DE DOIS NÍVEIS NECESSÁRIOS
BUSCA/COMMAND PALETTE FUNCIONAL
INFORMATION-TO-DECISION PASS
ENTITY 360 E INTEGRATION 360 PASS
ÉDEN REAL + CONTEXTUAL PASS
MCP READ + COMMAND_ONLY PASS
MOBILE/ACESSIBILIDADE PASS
AUTH/CAPABILITY/RLS NÃO REGRESSIVOS
ROLLBACK POR FEATURE FLAG
EVIDÊNCIAS FECHADAS NO MESMO SHA
EXTERNAL EFFECTS FALSE
```
