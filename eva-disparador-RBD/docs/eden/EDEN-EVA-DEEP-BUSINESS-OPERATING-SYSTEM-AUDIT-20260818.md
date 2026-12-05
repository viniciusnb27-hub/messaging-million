---
id: EDEN-EVA-DEEP-BUSINESS-OPERATING-SYSTEM-AUDIT-20260818
status: CANONICAL_SCOPE_AMENDMENT
parent_authority: EDEN-EVA-FINAL-IMPLEMENTATION-ALL-IN-20260818
owner: Eden / Terra
priority: P0_FINAL_COMPLETENESS
created_at: 2026-08-18
supersedes_missing_scope_by_omission: true
remaining_internal_functional_backlog_target: 0
---

# EVA — AUDITORIA PROFUNDA DO SISTEMA OPERACIONAL DO NEGÓCIO

## 1. Decisão executiva

A EVA não é apenas CRM, disparador, dashboard, ERP, central de agentes ou painel de integrações.

A EVA é o **Sistema Operacional do Negócio da Yatta**.

Sua função é transformar estratégia e regras aprovadas em operação controlada, observável, segura e mensurável:

```text
C-LEVEL DEFINE E APROVA
        ↓
ÉDEN PRESERVA A VERDADE, A REGRA, A FONTE E A DECISÃO
        ↓
EVA RESOLVE CONTEXTO, APLICA POLÍTICA E COORDENA O TRABALHO
        ↓
AGENTES + PESSOAS + WORKFLOWS + INTEGRAÇÕES EXECUTAM
        ↓
EVENTOS + RECIBOS + MÉTRICAS + RECONCILIAÇÃO PROVAM O RESULTADO
        ↓
C-LEVEL AJUSTA E A EVA MELHORA A OPERAÇÃO
```

A Implementação Final só pode ser considerada completa quando a EVA controlar os ciclos de aquisição, venda, entrega, ativação, relacionamento, cobrança, finanças, pessoas, produtos, unidades, agentes, integrações, segurança e melhoria contínua.

## 2. Objetivo do Éden

O Éden é o cérebro institucional e a memória canônica do ecossistema. Ele deve centralizar:

- regras de negócio;
- decisões e suas justificativas;
- owners e aprovadores;
- fontes, versões, vigências e hashes;
- arquitetura e autoridades únicas;
- contratos de dados, comandos, eventos e integrações;
- riscos, invariantes e stop conditions;
- backlog e estado real de implementação;
- evidências de teste, release e ambiente;
- histórico preservado sem permitir que documento antigo volte a ser autoridade.

O Éden **não executa efeitos externos** e não substitui o runtime. Ele governa a construção e impede que a EVA dependa de memória informal, prompt solto, hardcode, chat antigo ou documento sem vigência.

### 2.1 Estados obrigatórios de conhecimento

Todo item relevante deve possuir:

```text
DRAFT
→ REVIEWED
→ APPROVED
→ EFFECTIVE
→ SUPERSEDED | RETIRED
```

Documentos `DRAFT` ou `EM REVISÃO` não podem alimentar preço, cobertura, política, comissão, segurança, autorização ou regra financeira no runtime.

## 3. Objetivo operacional da EVA

A EVA opera um loop contínuo de sete etapas:

```text
1. SENSE      — recebe evento, pedido, dado, mensagem ou mudança
2. CONTEXT    — resolve pessoa, empresa, tenant, produto, consentimento e autoridade
3. DECIDE     — aplica policy, regra, orçamento, risco e capacidade
4. PLAN       — escolhe workflow, agente, humano, ferramenta e prazo
5. EXECUTE    — emite comando autoritativo e efeito controlado
6. RECONCILE  — confirma recibo, estado real, divergência e resultado
7. LEARN      — mede, alerta, cria tarefa, gap e proposta de melhoria
```

Uma tela ou automação que apenas lê dados não completa esse loop. Uma ação sem contexto, policy, command, evento, audit e reconciliação também não completa o loop.

## 4. Ciclos empresariais que a EVA deve controlar

### 4.1 Lead-to-Cash

```text
origem/UTM/consentimento
→ identidade única
→ lead
→ qualificação
→ oportunidade
→ proposta
→ negociação
→ contrato
→ ativação
→ recebível
→ pagamento conciliado
→ receita reconhecida conforme regra
```

### 4.2 Service-to-Value

```text
venda ganha
→ onboarding
→ cadastro/acesso
→ primeiro valor
→ adoção
→ suporte
→ Customer Success
→ saúde do cliente
→ renovação
→ expansão/indicação
→ churn/reactivação quando aplicável
```

### 4.3 Procure-to-Pay

```text
necessidade/despesa
→ solicitação
→ orçamento/fornecedor
→ aprovação
→ compromisso
→ documento/NF/evidência
→ conta a pagar
→ pagamento
→ conciliação
→ contabilização/exportação
```

### 4.4 Record-to-Report

```text
lançamentos e eventos financeiros
→ conciliações
→ competência/accruals
→ intercompany
→ impostos e documentos
→ fechamento
→ lock de período
→ DRE/caixa/balanço gerencial
→ distribuição apenas após gates
```

### 4.5 Hire-to-Perform

```text
cadastro
→ vínculo
→ empresa/unidade/produto
→ role/capability
→ Academy/certificação
→ metas
→ presença/capacidade
→ remuneração/fechamento
→ revisão de acesso
→ transferência/suspensão/offboarding
```

### 4.6 Product-to-Operate

```text
produto
→ entidade jurídica
→ oferta/preço/cobertura
→ acesso
→ integração
→ capacidade
→ operação
→ saúde
→ incidente
→ melhoria/versionamento
```

### 4.7 Govern-to-Improve

```text
problema/oportunidade
→ evidência
→ decisão
→ policy/workflow/agente em draft
→ avaliação
→ shadow
→ canário
→ ativo
→ métricas
→ promover, corrigir ou retirar
```

## 5. Diagnóstico do runtime atual

A base atual possui ativos importantes que devem ser preservados:

- Supabase Auth e isolamento por empresa;
- CRM, Inbox, campanhas, dispositivos e outbox;
- Finance V11 com contratos, recebimentos, despesas e aprovações internas;
- read models de DRE, caixa, dívida, orçamento e unidades;
- deploy imutável por SHA;
- idempotência e `delivery_unknown` bem estruturados;
- shells V11 e capability/feature-flag foundation.

Porém, a auditoria no código confirmou lacunas:

1. `AppLayout` ainda apresenta busca global como “em breve” e o sino não é uma Central de Notificações funcional.
2. `Dashboard` é informativo e não funciona como Command Center acionável.
3. `LeadSheet` ainda não é Customer360; possui detalhes, conversa, tarefas, ERP e histórico, mas não agrega lifecycle, jornadas, onboarding, suporte, CS, cobrança e saúde.
4. RH, Franquias, BI da unidade e Licitações ainda podem cair em `AutoModuleV11Page`, que transforma JSON genérico em cards.
5. Integrações e Orquestra atuais são readiness/read-only e declaram que não controlam o runtime.
6. Agents permite operações diretas e exclusão física; não possui lifecycle imutável de versão/publicação.
7. Academy ainda possui handoff externo no fluxo de navegação.
8. Escritas de negócio ainda aparecem diretamente no browser para tabelas como `crm_leads`, `profiles`, `blacklist` e `agents`, em vez de commands/RPCs autoritativos universais.
9. Não foi localizado runtime completo de Event Ledger, Workflow Studio, Customer Success, suporte, cobrança ou Universal Search.

## 6. Conteúdo recuperado das versões anteriores e das conversas Yatta

A auditoria cruzou o Éden atual, backlog máquina, código, documentos históricos, arquivos do projeto e Notion Yatta. Os itens abaixo estavam aprovados ou repetidamente especificados, mas não estavam integralmente absorvidos pelo escopo final.

### 6.1 Context Engine único

Criar um resolvedor canônico, reutilizado por UI, commands, workers, agents e MCP:

```text
actor/user
+ empresa/tenant
+ business unit/franchise
+ product
+ role/capability
+ consent/suppression
+ feature/effect state
+ policy version
+ request/trace/correlation
```

Nenhuma rota, agent tool ou RPC deve reconstruir esse contexto por lógica própria.

### 6.2 Command Bus autoritativo

Toda mutação de negócio deve passar por command server-side:

```text
COMMAND
→ validate context
→ capability/policy
→ idempotency
→ transaction/CAS
→ state transition
→ event
→ audit/receipt
→ async effect when applicable
```

A UI não pode escrever diretamente em tabela de domínio sensível.

### 6.3 Event Ledger canônico

Implementar envelope versionado append-only:

```text
event_id
 event_type/version
 occurred_at
 empresa_id/product_id
 aggregate_type/id/version
 actor_type/id
 trace_id/correlation_id/causation_id
 source
 reason_code
 payload minimizado
 idempotency_key
```

Eventos mínimos incluem campanhas, mensagens, leads, funil, handoff, trial, consulta, proposta, contrato, pagamento, onboarding, CS, suporte, cobrança, agentes, workflows, políticas, integrações e incidentes.

### 6.4 Reason Code Registry

Reason codes não podem nascer em prompt ou UI. Devem ser registrados, versionados e testados, incluindo:

- qualificação concluída;
- humano solicitado;
- baixa confiança;
- exceção comercial/clínica/compliance;
- opt-out;
- contato errado/duplicado;
- campanha não aprovada;
- efeito bloqueado;
- capacidade indisponível;
- delivery unknown;
- SLA expirado;
- pagamento confirmado/atrasado/disputado;
- retorno a nurture;
- risco de churn.

### 6.5 Customer360 e Timeline universal

Estender `LeadSheet`; não criar CRM paralelo.

A visão deve agregar conforme capability:

- identidade e aliases multicanal;
- origem, UTM, parceiro e campanha;
- consentimento e supressão;
- lifecycle macro e jornadas simultâneas;
- oportunidade, score, NBA, next action e SLA;
- conversas, handoffs e controle IA/humano;
- tarefas e timeline de eventos;
- proposta, contrato, recebíveis e pagamentos;
- onboarding e ativação;
- suporte, CS, cobrança, renovação e upsell;
- trial/agendamento apenas em formato operacional, sem prontuário ou relato clínico.

### 6.6 Customer Success, suporte, cobrança e expansão

Implementar jornadas simultâneas e versionadas.

Customer Success:

```text
D+1  acesso, ativação e primeiro valor
D+7  uso, dúvidas e satisfação
D+30 resultado e plano de ação
trimestral saúde, renovação e expansão
```

Estados:

```text
ONBOARDING
ACTIVATING
ACTIVE_HEALTHY
ACTIVE_AT_RISK
RENEWAL_DUE
RENEWED
CHURN_RISK
CHURNED
REACTIVATION
```

Suporte:

- ticket/caso;
- categoria, prioridade, SLA e owner;
- agente de suporte com knowledge allowlist;
- fallback humano;
- vínculo com cliente, produto, contrato e incidente;
- nenhuma informação clínica no CRM de suporte além do mínimo operacional autorizado.

Cobrança:

```text
D-5 → D+1 → D+3 → D+7 → D+15
```

- policy versionada;
- worker primeiro em shadow;
- pagamento confirmado cancela contatos futuros;
- disputa pausa cobrança automática;
- idempotência por parcela/etapa/policy;
- efeito real depende de canal/GO.

Upsell/expansão:

- somente com elegibilidade e valor demonstrado;
- nunca alterar contrato silenciosamente;
- nova oportunidade com motivo, escopo, vidas, decisor, proposta e aprovação.

### 6.7 Workflow Studio

Criar `/agentes/workflows` com:

- editor visual/estruturado;
- catálogo fechado de nodes;
- validator;
- simulator;
- version history imutável;
- diff;
- Publish com capability;
- shadow/canary;
- run console;
- retry/fallback/circuit/deadline;
- métricas e hard stops.

Lifecycle:

```text
DRAFT → TESTED → APPROVED → SHADOW → CANARY → ACTIVE → RETIRED
                       ↘ REJECTED
```

Publicação não altera conversas em andamento. Binding de runtime deve ser fixado por conversa/workflow run.

### 6.8 Agent Factory e avaliação

A área Agents deve suportar:

- agente lógico separado de versão;
- draft/test/approve/publish/retire;
- owner e purpose;
- schema de entrada/saída;
- modelo/provider e budgets;
- tools/capabilities;
- knowledge/memory scopes;
- product/tenant scopes;
- eval datasets e graders;
- comparação champion/challenger;
- rollout 1-5-10-25-50-100;
- rollback por flag para versão anterior;
- proibição de hard delete de agente/version usada.

### 6.9 Universal Search, Command Palette e Notification Center

`AppLayout` deve possuir busca real e Command Palette contextual:

- clientes, leads, conversas, tarefas, pessoas, unidades, produtos, contratos, pagamentos, workflows, agents, integrações, políticas e documentos;
- resultados filtrados por capability/tenant/produto;
- ações rápidas que chamam commands autoritativos;
- nenhuma pesquisa ampla de PII sem finalidade e capability.

Notification Center:

- approval pendente;
- SLA/handoff;
- integração degradada;
- incidente;
- secret expirando;
- STOP_REQUIRED;
- divergência financeira;
- cobrança/renovação;
- candidate change Notion;
- knowledge gap;
- falha de workflow/dispatch.

Cada notificação deve ter owner, severidade, prazo, CTA, estado e dedupe.

### 6.10 Control Tower completo

Rota `/operacao` com tabs:

```text
overview
funnel
queues
agents
workflows
handoffs
post-sale
billing
readiness
incidents
events
```

A cadeia deve medir:

```text
selecionado → suprimido → queued → in-flight → accepted → delivered → read
→ replied → engaged → qualified → trial → consulta → handoff → proposta
→ won/customer → activated → active life → revenue → renewal/expansion
```

Para cada estado: volume, entradas, saídas, média, mediana, p75, p95, aging, SLA e amostra. Dados sem fonte devem aparecer `N/D`, não zero.

### 6.11 Parceiros, campo e aquisição

Adicionar workspace funcional dentro de Comercial:

- partner/channel registry;
- contrato/programa e produto autorizado;
- assets e claims aprovados;
- QR/link/UTM por parceiro/rota;
- leads retornam ao mesmo CRM;
- performance e qualidade por parceiro;
- auditoria de mensagens/promessas;
- nenhuma partnership concede tenant access;
- campanha possui briefing, audience, consentimento/base, oferta, criativo versionado, revisão técnica/jurídica, UTM, orçamento, aprovação, preflight, canário e métricas.

### 6.12 Data Quality e Entity Resolution

Criar `/governanca/dados`:

- identidade CPF/e-mail/telefone/CNPJ normalizada;
- aliases e merge review;
- duplicidades e conflitos;
- origem e confiança;
- contratos de qualidade;
- freshness/completude;
- reconciliação entre CRM, Finance, Clínica, Notion e providers;
- merge sem perda de lineage;
- dados clínicos nunca usados em scoring comercial.

### 6.13 Feature/Effect Switchboard

Criar control plane de rollout:

```text
CODE_READY → CONFIG_READY → HEALTHY → CANARY_READY → GO_APPROVED
→ LIVE → DEGRADED | DISABLED
```

Separar obrigatoriamente:

- feature disponível;
- capability autorizada;
- provider configurado;
- efeito externo aprovado;
- tenant/produto allowlisted;
- rollout/canary;
- kill switch.

## 7. Arquitetura de informação final

A navegação deve ser agrupada por trabalho e decisão, não por tabela ou tecnologia.

### 7.1 Hubs globais C-Level

| Hub                 | Rota canônica        | Conteúdo                                                                                        |
| ------------------- | -------------------- | ----------------------------------------------------------------------------------------------- |
| Início              | `/gestao`            | Command Center executivo e prioridades                                                          |
| Trabalho            | `/trabalho`          | aprovações, tarefas, handoffs, notificações e exceções                                          |
| Clientes & Vendas   | `/crm`               | Customer360, pipeline, propostas, campanhas, parceiros e seller                                 |
| Operação            | `/operacao`          | Control Tower, filas, agentes, workflows, pós-venda, billing, readiness e incidentes            |
| Financeiro          | `/financeiro/gestao` | operação, treasury, planejamento, cobrança, fechamento e relatórios                             |
| Pessoas             | `/pessoas`           | equipe, RH, Academy, metas e acessos                                                            |
| Produtos & Unidades | `/produtos`          | catálogo, ofertas, acessos, integrações, franquias e readiness                                  |
| Governança          | `/governanca`        | policies, knowledge, offers, brand, agents, workflows, integrações, dados, segurança e releases |

As rotas atuais permanecem como deep links ou redirects para evitar regressão. O sidebar global não deve repetir todas as subrotas; cada hub possui navegação interna própria.

### 7.2 Perfis

- C-Level: todos os hubs autorizados e decisões sensíveis.
- Admin: operação delegada conforme capability; sem poder global implícito.
- Finance: Financeiro e aprovações financeiras.
- Supervisor/Sales Manager: Clientes & Vendas, equipe e metas.
- Seller: Meu Dia, CRM próprio, Inbox, tarefas, Academy e financeiro pessoal autorizado.
- Franchise Manager: Minha Unidade, clientes, equipe, financeiro e BI own-scope.
- Patient: Portal separado, identidade Supabase, sem backoffice EVA.

## 8. Telas: manter, elevar, substituir e criar

### 8.1 Manter e elevar

- Dashboard/`/gestao`: transformar em Command Center acionável.
- CRM: preservar pipeline e componentes atuais; adicionar commands, Customer360 e configuração.
- LeadSheet: estender para Customer360.
- Inbox/Transfers: completar handoff lifecycle e controle IA/humano.
- Campaigns/Blasts/Channels: unir à governança de aquisição, approval/preflight e attribution.
- Finance operation: preservar comandos internos existentes e ampliar o ciclo financeiro.
- Finance management/cash/DRE: preservar read models e adicionar close/scenario/actions.
- Agents/AgentWizard: preservar UX útil, substituir hard delete e configuração sem versão.

### 8.2 Substituir como destino final

- `AutoModuleV11Page` para RH, Franquias, BI e Licitações.
- `/admin/integracoes` read-only.
- `/connect` isolado.
- Orquestra read-only.
- Academy externa no fluxo normal.
- Settings como local de controles empresariais.

### 8.3 Criar ou materializar

- `/trabalho` — Action Center.
- Customer360 deep link `/crm/clientes/:id` mantendo LeadSheet.
- `/crm/propostas` e lifecycle de proposta/contrato, reutilizando Finance contracts.
- `/crm/parceiros` e aquisição/campo.
- `/operacao` completo e Event Ledger.
- `/operacao/pos-venda`, suporte e jornadas.
- `/agentes/workflows`.
- `/governanca/dados`, `/governanca/seguranca`, `/governanca/rollout`.
- `/notificacoes` integrado ao Action Center.
- Finance: fornecedores/documentos, cobrança, fechamento, intercompany e cenários.

## 9. Correções financeiras obrigatórias

O Finance V11 permanece ledger único. Não criar segundo ERP, ledger, wallet writer ou DRE concorrente.

Adicionar ao escopo final:

1. **Master data financeiro:** contraparte, fornecedor, cliente, colaborador, sócio, entidade jurídica, conta bancária/treasury, plano de contas, centro, unidade, produto, projeto e categoria fiscal.
2. **Procure-to-pay:** solicitação, aprovação, compromisso, fornecedor, documento/NF, payable, pagamento e reconciliação.
3. **Order-to-cash:** proposta, contrato, cobrança, invoice/receivable, pagamento, refund/chargeback, collections e cancelamento.
4. **Fechamento mensal:** checklist, banco, receber, pagar, accrual/deferral, folha/comissões, impostos, intercompany, DRE, lock e assinatura.
5. **Documentos e fiscal:** repositório de NF/comprovantes/contratos, calendário de obrigações, exportação para contabilidade e tie-out; EVA não precisa substituir contador, mas deve produzir evidência íntegra.
6. **Intercompany:** due-to/due-from espelhado entre Yatta, MobiMedical, MobiPedidos e demais entidades; eliminação em visão consolidada; nenhuma transferência sem dois lados conciliados.
7. **Budget/forecast/scenario:** orçamento versionado, forecast, premissas, cenários base/downside/upside e variação explicada.
8. **Liquidez:** free cash, committed cash, runway, reserva mínima, stress e alerts.
9. **Revenue/margin:** distinguir caixa, recebido, receita reconhecida, lucro contábil, lucro distribuível e caixa distribuível.
10. **Unit economics:** MRR/ARR quando aplicável, churn, retenção, margem por produto/unidade/canal, CAC, payback, LTV, custo por vida ativa e custo de atendimento.
11. **Distribuição:** fechamento + impostos + obrigações + reserva + dívida antes de profit pool; maker-checker; snapshot de participação vigente.
12. **Termos pendentes:** remuneração variável de Michael e financiamento de R$ 40 mil permanecem configuráveis e fail-closed até definição aprovada de base, vigência, owner e documento; nunca hardcode ou lançamento por estimativa.

## 10. Segurança e funcionamento

### 10.1 Banco e autorização

- revisar `SECURITY DEFINER` função por função;
- `REVOKE EXECUTE` por padrão; grant explícito somente à role necessária;
- `auth.uid`, empresa, membership, capability e `search_path` fixo;
- tabela `private` não é automaticamente vulnerável: classificar exposição, grants, Data API e RPC; RLS ou isolamento equivalente comprovado;
- testes negativos anon/authenticated/cross-tenant/cross-product.

### 10.2 Commands e browser

- service role nunca no browser;
- C-Level não bypassa policy;
- remover escrita direta de domínio sensível do frontend;
- commands possuem idempotency, reason, audit e compensating action;
- hard delete proibido para entidades referenciadas; usar retire/archive/soft delete.

### 10.3 Segredos e webhooks

- segredo somente em secret store/cofre;
- zero token em query string;
- assinatura, timestamp, nonce/replay, dedupe e rate limit;
- rotação, owner, expiry e reauth observáveis;
- teste falha se segredo aparecer em tabela pública, log, trace ou UI.

### 10.4 Aplicação e infraestrutura

- CSP sem `unsafe-eval` em produção; reduzir `unsafe-inline` por nonce/hash;
- documentos sensíveis servidos por backend/storage com URL assinada curta;
- containers non-root, read-only quando possível, `no-new-privileges`, `cap_drop`, limites e redes segmentadas;
- SBOM, secret scan, dependency audit e provenance por SHA;
- workflows históricos não podem reintroduzir Portal, ERP ou provider antigo.

### 10.5 Security Center

Criar `/governanca/seguranca` com:

- acessos privilegiados e revisões periódicas;
- RLS/grants/SECURITY DEFINER coverage;
- secrets/rotation;
- webhook posture;
- vulnerabilities/dependencies;
- backup/restore/RPO/RTO;
- incidents e tabletop;
- data retention/privacy requests;
- risk owner, due date, evidence e status.

## 11. Melhorias de usabilidade

- role-based home e prioridades, não dashboard igual para todos;
- Action Center único para o que exige decisão;
- Universal Search e Command Palette;
- Customer360 e timeline universal;
- saved views, URL filters e compartilhamento de contexto;
- bulk actions com preview/dry-run, limite e confirmação;
- reason code e “por que” em toda decisão/bloqueio;
- estados zero/loading/error/stale/partial/N-D distintos;
- autosave/draft em configurações longas;
- diff antes de publicar policy, workflow, agent ou preço;
- accessibility, teclado, contraste e mobile 320px+;
- ajuda contextual ligada à Academy e ao Éden/Knowledge Registry;
- notificações deduplicadas e acionáveis;
- nenhuma tela mostra `HEALTHY` ou `ATIVO` sem prova runtime-backed.

## 12. Regras de negócio preservadas

- vendedores atuais Home Office PJ sob Juliana, salvo correção formal de vínculo individual;
- round-robin igualitário, presença/capacidade/SLA e transferência auditada;
- lead permanece com owner até ganho, perda ou transferência autorizada;
- desconto exige supervisão; vendedor não aprova o próprio pedido;
- produto inicial comercial MobiMedical; Freemobi/Cardápio permanecem gates comerciais;
- trial: conta + uma consulta de pronto atendimento conforme regra vigente;
- consulta avulsa pré-paga;
- pronto atendimento médico 24/7; não ampliar a todas as especialidades;
- Psicologia R$ 49,90 por consulta para assinante do plano de R$ 39,90/mês;
- Nutrição sem preço enquanto não houver fonte aprovada;
- retorno gratuito por 30 dias somente quando recomendado clinicamente no pronto atendimento;
- não prometer atestado, receita ou resultado clínico;
- MobiMedical não é white label;
- dados clínicos separados do CRM;
- áudio bruto não persistido pela EVA; transcript textual conforme retenção vigente;
- finance posting e comissão real permanecem OFF até GO formal e auditado;
- comissão por produto somente após pagamento conciliado; estorno compensatório;
- Yatta 75/25; MobiPedidos 2/3 Yatta e 1/3 Michael; dívida histórica de R$ 10 mil à Yatta com prioridade conforme regra vigente;
- C-Level pode acionar kill switch, sempre auditado.

## 13. Definition of Done ampliada

A implementação final não termina sem:

```text
Context Engine único
+ Command Bus autoritativo
+ Event/Reason Registry
+ Customer360 e Timeline
+ Search/Command Palette/Notifications
+ Control Tower completo
+ Workflow Studio
+ Agent Factory versionada/evals/canary
+ CS/Support/Billing/Upsell
+ Partner/Field/Acquisition governance
+ Data Quality/Entity Resolution
+ Security Center
+ Finance close/procurement/fiscal/intercompany/scenario
+ telas funcionais com commands
+ authorities únicas
+ testes negativos e E2E
+ evidence index por SHA
```

Estado final:

```text
EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS
```

Esse estado é compatível e mais específico que `EVA_FINAL_RUNTIME_READY_FOR_REAL_TESTS`; não significa produção nem GO LIVE.

## 14. Veredito

A organização anterior estava forte em módulos e infraestrutura, mas incompleta como sistema operacional do negócio. Esta auditoria restaura os elos que conectam:

```text
estratégia → execução → cliente → valor → caixa → aprendizado
```

Depois da incorporação deste amendment e do manifesto máquina correspondente, não é permitido classificar Customer360, pós-venda, Workflow Studio, Event Ledger, Search, Notifications, Data Quality, Security Center ou fechamento financeiro como melhoria futura. Todos entram na mesma Implementação Final.
