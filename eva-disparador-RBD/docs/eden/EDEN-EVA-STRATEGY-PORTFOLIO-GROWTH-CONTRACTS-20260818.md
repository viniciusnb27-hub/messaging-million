---
id: EDEN-EVA-STRATEGY-PORTFOLIO-GROWTH-CONTRACTS-20260818
status: CANONICAL_SCOPE_AMENDMENT
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
owner: Eden / C-Level / Terra
priority: P0_BUSINESS_COMPLETENESS
---

# EVA — ESTRATÉGIA, PORTFÓLIO, AQUISIÇÃO E CONTRATOS

## 1. Motivo

O Éden centraliza projeto, escopo e decisão. A EVA deve transformar essa verdade em execução operacional, sem reduzir projetos a páginas soltas no Notion ou tarefas sem vínculo com resultado, orçamento e capacidade.

O material Yatta aprovado também prevê estratégia/mercado, projetos/sprints, aquisição/conteúdo, campanhas, parceiros, riscos, decisões e contratos. Esses ciclos entram na mesma Implementação Final.

## 2. Strategy-to-Execution

Ciclo canônico:

```text
TESE/OBJETIVO
→ KPI/RESULTADO-ALVO
→ INICIATIVA/PROJETO
→ OWNER/EQUIPE
→ ORÇAMENTO/CAPACIDADE
→ MARCOS/DEPENDÊNCIAS
→ RISCOS/DECISÕES
→ EXECUÇÃO/SPRINTS
→ RESULTADO/BENEFÍCIO
→ CONTINUAR, CORRIGIR, PAUSAR OU ENCERRAR
```

Nenhum projeto deve existir sem owner, objetivo, resultado esperado, prazo, status, dependências e fonte de decisão.

## 3. Estratégia e portfólio

### Rota `/gestao/estrategia`

- objetivos estratégicos;
- North Star e guardrails;
- temas/pilares;
- prioridades;
- premissas e cenários;
- decisões C-Level;
- riscos estratégicos;
- mapa produto/mercado/canal;
- review mensal/trimestral.

Ações:

- criar/editar draft;
- submeter/aprovar objetivo;
- definir owner/KPI/target/vigência;
- priorizar/pausar/encerrar;
- registrar decisão e hipótese;
- vincular iniciativa, orçamento e capacidade;
- revisar benefício realizado.

### Rota `/trabalho/projetos`

- portfolio;
- projetos/iniciativas;
- workstreams;
- sprints;
- marcos;
- tarefas;
- dependências;
- riscos/issues;
- decisões;
- orçamento e consumo;
- status e benefícios.

Comandos:

- create initiative/project/workstream/sprint/milestone/task;
- assign owner/team;
- link objective/product/unit/customer/vendor;
- allocate approved budget/capacity;
- update state/progress;
- raise risk/dependency/decision;
- approve scope change;
- close/cancel with reason;
- review benefits.

Lifecycle:

```text
IDEA → PROPOSED → APPROVED → PLANNED → IN_PROGRESS
→ BLOCKED | AT_RISK → COMPLETED → BENEFIT_REVIEWED | CANCELLED
```

Scope change exige diff, impacto em prazo/orçamento/capacidade e aprovação quando threshold/policy exigir.

## 4. Relação Éden, EVA e Notion

```text
ÉDEN = decisão, regra, escopo e arquitetura canônica
EVA = execução, commands, events, estados, orçamento, capacidade e métricas
NOTION = documentação e colaboração governada
```

Mudança estratégica sensível no Notion vira `CANDIDATE_CHANGE`, não altera projeto/policy automaticamente.

A EVA pode publicar status e documentação operacional no Notion; o runtime continua autoritativo para estados e efeitos.

## 5. Aquisição, conteúdo e experimentos

### Rota `/crm/aquisicao`

Workspace funcional para:

- planejamento de campanha;
- calendário de conteúdo;
- briefing;
- hipótese;
- audiência/segmento;
- oferta e CTA;
- orçamento;
- canais;
- criativos/versões;
- revisão brand/técnica/jurídica;
- landing/WhatsApp/QR/UTM;
- experimento e variante;
- approval/preflight/canary;
- métricas até lead, SQL, venda, ativação e receita.

Lifecycle:

```text
DRAFT → REVIEW → APPROVED → SCHEDULED → CANARY
→ ACTIVE → PAUSED → COMPLETED → ANALYZED → ARCHIVED
```

Ações:

- criar briefing/campanha/experimento;
- vincular produto/oferta/audience;
- definir budget/canal/CTA;
- anexar asset oficial;
- solicitar revisão técnica/jurídica/brand;
- aprovar/rejeitar;
- gerar tracking links/UTM;
- preflight e canary;
- pause/stop;
- analisar resultado e registrar aprendizado.

Regras:

- criativo e claim sem versão/aprovação não publica;
- campanha sem base/consentimento/policy não executa;
- orçamento aprovado e capacity gate obrigatórios;
- métrica final não para em clique/lead; liga a cliente/ativação/receita quando houver fonte;
- nenhuma promessa clínica/comercial fora de Offer/Knowledge/Brand Registry.

## 6. Contratos e obrigações

### Rota `/governanca/contratos`

Não substituir jurídico, contador ou assinatura eletrônica; controlar lifecycle, evidência e obrigações.

Abrange:

- clientes;
- fornecedores;
- parceiros;
- franquias;
- trabalho/PJ/serviços;
- tecnologia/providers;
- societário/intercompany;
- licitações/aditivos.

Lifecycle:

```text
DRAFT → REVIEW → APPROVED → SIGNATURE_PENDING → ACTIVE
→ RENEWAL_DUE → RENEWED | EXPIRED | TERMINATED | SUPERSEDED
```

Dados:

- partes/entidades jurídicas;
- tipo/template/version;
- owner/reviewer/approver;
- produto/unidade/projeto;
- início/fim/renovação/aviso;
- preço/reajuste/termos financeiros;
- SLA/obrigação/entregável;
- privacidade/segurança/compliance;
- anexos/hash/assinatura status;
- vínculo Finance/CRM/Partner/HR;
- riscos e pendências.

Comandos:

- create draft from approved template;
- request review/approval/signature;
- activate after evidence;
- register amendment;
- create obligation/milestone/notice;
- assign owner;
- acknowledge/complete obligation;
- renew/terminate/supersede;
- open risk/incident;
- reconcile contract x billing x delivery.

Assinatura externa e provider de e-sign permanecem `EXTERNAL_GATE`, mas o controle interno entra agora.

## 7. Contract Obligations Engine

Cada obrigação relevante cria item operacional:

```text
contract
→ obligation
→ owner
→ due/recurrence
→ evidence
→ state
→ notification/escalation
→ completion/breach
```

Estados:

```text
OPEN → DUE_SOON → DUE → COMPLETED | WAIVED_BY_APPROVAL | BREACHED
```

Obrigações financeiras integram Finance; entregáveis integram Projeto/CS/Support; segurança integra Security Center.

## 8. Relação com capacidade e orçamento

Projeto/campanha/contrato não deve ser aprovado sem verificar:

- orçamento;
- pessoas/capacidade;
- provider capacity;
- prazo/dependências;
- risco/compliance;
- produto/tenant;
- impacto no caixa;
- efeito externo necessário.

Capacity `STOP_REQUIRED` impede escala automática e pode bloquear aprovação conforme policy.

## 9. KPIs e benefícios

Projetos e campanhas precisam de baseline, target, fonte e benefício esperado.

Tipos:

- receita/margem;
- custo/eficiência;
- ativação/adoção;
- retenção/expansão;
- risco/compliance;
- qualidade/SLA;
- capacidade/confiabilidade.

Após conclusão, a EVA compara realizado x esperado. Benefício não comprovado não é marcado como realizado.

## 10. Testes

- projeto sem objetivo/owner/target negado;
- scope change sensível sem approval negado;
- budget/capacity exceeded bloqueia ou exige aprovação;
- campaign sem claim/asset/consent approval negada;
- tracking preserva attribution;
- campaign metric liga ao funnel sem duplicar customer;
- contract activation sem approval/evidence negada;
- obligation overdue gera notification/escalation;
- contract renewal creates workflow;
- finance terms tie to contract version;
- partner contract não concede tenant;
- Notion change não altera strategy/project/contract silenciosamente;
- signature provider unavailable mantém internal state consistente.

## 11. Definition of Done

```text
strategy objectives
+ portfolio/projects/sprints
+ budget/capacity/dependencies/risks
+ acquisition/content/experiments
+ contracts/obligations/renewals
+ commands/events/audit
+ links to Finance/CRM/Product/People/Security
+ functional screens
+ negative/E2E tests
```

Essas áreas entram na mesma execução final e não podem ser deixadas como “usar o Notion depois”.
