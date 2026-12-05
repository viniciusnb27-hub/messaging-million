---
id: EDEN-JURIDICO-LSX-TELEMEDICINA-20260819
status: CANONICAL_BUSINESS_DECISIONS_PENDING_CONTRACTUAL_FORMALIZATION
parent_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818
machine_contract: docs/eden/specs/lsx-telemedicina-commercial-legal-financial-20260819.yaml
owner: Eden / Jurídico / Financeiro / Produto MobiMedical
supplier: LSX MEDICAL LTDA
supplier_cnpj: 53.210.447/0001-51
contract_document_date: 2026-05-06
source_sha256: ea2edcb13a0d5424bc4c7a9881230ab0601e911ed8bd4d96e4db4358c40e2316
source_storage: EXTERNAL_SECURE_DOCUMENT_VAULT
created_at: 2026-08-19
runtime_eligibility: BLOCKED_PENDING_LSX_WRITTEN_ALIGNMENT_AND_APPROVAL
finance_posting: OFF
external_effects: OFF
---

# Jurídico, negócio e finanças — LSX Telemedicina

## 1. Finalidade e regra de verdade

Este documento centraliza a leitura do contrato de telemedicina LSX, as condições negociais confirmadas pelo C-Level da Yatta/MobiMedical, as divergências entre o contrato escrito e a negociação e os pontos que precisam ser formalizados com a LSX.

As informações são classificadas em quatro grupos:

```text
SOURCE_CONTRACT
= consta literalmente no PDF recebido

BUSINESS_OWNER_CONFIRMED
= decisão comercial/operacional confirmada pelo proprietário do negócio

PENDING_LSX_WRITTEN_ALIGNMENT
= negociado verbalmente ou operacionalmente, mas ainda precisa constar em aditivo,
  proposta comercial aceita, anexo operacional ou confirmação escrita da LSX

OPEN_BUSINESS_DECISION
= ainda precisa de resposta do C-Level, Jurídico, Financeiro, Contabilidade ou LSX
```

Nenhuma condição `PENDING_LSX_WRITTEN_ALIGNMENT` ou `OPEN_BUSINESS_DECISION` pode gerar cobrança, reconhecimento contábil, bloqueio definitivo, promessa ao consumidor ou efeito automático em produção sem versão aprovada, vigência e evidência.

## 2. Fonte contratual recebida

- Documento: `Contrato de Prestação de Serviços de Telemedicina — White Label`.
- Contratada: LSX Medical Ltda., CNPJ 53.210.447/0001-51.
- Data escrita: 6 de maio de 2026.
- Prazo: 12 meses a partir da assinatura.
- Objeto: telemedicina white label, pronto atendimento para casos de baixa complexidade e serviços adicionais.
- Contratante: mascarada na cópia recebida; a entidade jurídica exata precisa ser comprovada pela via assinada.
- Integridade do arquivo: SHA-256 `ea2edcb13a0d5424bc4c7a9881230ab0601e911ed8bd4d96e4db4358c40e2316`.
- O PDF original não deve ser versionado no Git; o Éden guarda hash, regras extraídas, riscos, decisões e referência ao cofre documental.

O contrato escrito prevê, entre outros pontos:

- atendimento remoto 24/7 e equipe de help desk;
- uso apenas para casos de baixa complexidade;
- encaminhamento presencial em situações graves ou suspeitas de média/alta gravidade;
- mínimo de 500 vidas ativas;
- tabela per capita de R$ 6,90 a R$ 0,90;
- cobrança adicional de NR-1, Psicologia, Nutrição e especialidades;
- medição mensal;
- multa de três mensalidades e aviso prévio de 90 dias;
- obrigação genérica de sigilo e LGPD.

## 3. Decisões de negócio confirmadas em 19/08/2026

| ID          | Regra confirmada                                                                                                           | Classificação                                                | Consequência para a EVA                                                                                                       |
| ----------- | -------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------- |
| LSX-DEC-001 | A primeira consulta usada no teste comercial é custeada pela LSX, sem custo para a MobiMedical                             | `BUSINESS_OWNER_CONFIRMED` + `PENDING_LSX_WRITTEN_ALIGNMENT` | custo padrão da primeira consulta de teste = R$ 0,00 para a MobiMedical, sempre com receipt e limite de uma consulta          |
| LSX-DEC-002 | A aplicação envia a flag literal `usuario_teste` para o usuário em teste                                                   | `BUSINESS_OWNER_CONFIRMED`                                   | estado de elegibilidade de teste; não significa prontuário, diagnóstico ou situação clínica                                   |
| LSX-DEC-003 | Depois da venda, a flag muda para `usuario_pagante`                                                                        | `BUSINESS_OWNER_CONFIRMED`                                   | a transição precisa de gatilho financeiro definido e auditado                                                                 |
| LSX-DEC-004 | Em caso de inadimplência, a flag muda para `usuario_suspenso`                                                              | `BUSINESS_OWNER_CONFIRMED`                                   | suspender novas utilizações conforme regra de carência ainda aberta, sem apagar histórico clínico                             |
| LSX-DEC-005 | O compromisso mínimo pago à LSX é R$ 3.500,00 por mês                                                                      | `BUSINESS_OWNER_CONFIRMED` + `PENDING_LSX_WRITTEN_ALIGNMENT` | criar `minimum_monthly_commitment_brl = 3500.00`; nunca modelar custo inicial apenas como R$ 6,90 por vida                    |
| LSX-DEC-006 | A tabela de valores de referência do contrato será tratada como sugestão comercial, não como autoridade única do custo LSX | `BUSINESS_OWNER_CONFIRMED`                                   | separar `supplier_cost`, `reference_price` e `retail_price`                                                                   |
| LSX-DEC-007 | A consulta avulsa ao cliente será vendida por R$ 149,90                                                                    | `BUSINESS_OWNER_CONFIRMED`                                   | preço de varejo por consulta; escopo exato de especialidades e compatibilidade contratual ainda abertos                       |
| LSX-DEC-008 | Para cliente com plano, a consulta será vendida por R$ 99,90                                                               | `BUSINESS_OWNER_CONFIRMED`                                   | preço de varejo por consulta para assinante elegível; não substituir preços já aprovados de Psicologia sem decisão específica |
| LSX-DEC-009 | A MobiMedical emite a nota fiscal ao cliente                                                                               | `BUSINESS_OWNER_CONFIRMED`                                   | MobiMedical é a frente comercial/fiscal perante o consumidor, pendente mapear a entidade jurídica/CNPJ exato                  |
| LSX-DEC-010 | A MobiMedical recebe o pagamento do cliente e depois paga a LSX                                                            | `BUSINESS_OWNER_CONFIRMED`                                   | fluxo `customer cash → MobiMedical → payable LSX`; receita, tributos e custo precisam ser registrados separadamente           |

## 4. Ciclo de elegibilidade e acesso

### 4.1 Estados confirmados

```text
usuario_teste
usuario_pagante
usuario_suspenso
```

Fluxo-base:

```text
cadastro comercial aprovado
→ usuario_teste
→ primeira consulta teste patrocinada pela LSX
→ venda + gatilho financeiro aprovado
→ usuario_pagante
→ inadimplência conforme policy
→ usuario_suspenso
→ pagamento reconciliado ou exceção aprovada
→ usuario_pagante
```

### 4.2 Regra importante de suspensão, reativação e revogação

A suspensão por inadimplência e a revogação definitiva não podem ser o mesmo ato.

```text
SUSPENSÃO
= reversível; bloqueia nova utilização conforme policy; preserva conta,
  identidade, contratos, recibos e registros clínicos mantidos pela LSX

REVOGAÇÃO
= encerra elegibilidade por cancelamento definitivo, fraude comprovada,
  duplicidade consolidada, encerramento contratual ou outra hipótese aprovada;
  nunca apaga prontuário ou evidência obrigatória
```

`usuario_revogado` é apenas um **estado candidato**, ainda não aprovado. Não criar enum, tabela ou autoridade paralela antes de responder à questão LSX-Q09 e reconciliar o modelo de status já existente na EVA/Clínica.

Toda suspensão, reativação ou revogação deve passar por:

```text
Context Engine
→ Command server-side
→ capability/policy
→ motivo versionado
→ idempotency key
→ state transition
→ evento e audit
→ chamada governada à LSX, quando aplicável
→ receipt/reconciliation
```

Invariantes:

- nenhum hard delete de prontuário, consentimento, nota, contrato, pagamento ou receipt;
- status comercial não altera conteúdo clínico;
- a EVA não recebe prontuário para decidir suspensão;
- a LSX precisa confirmar o estado aplicado e a data/hora por receipt ou relatório reconciliável;
- falha ou estado `UNKNOWN` bloqueia retry cego e abre reconciliação;
- aviso ao usuário deve explicar efeito, motivo, canal de regularização e atendimento presencial/emergencial quando necessário;
- a reativação precisa ser idempotente e não pode criar segunda conta de paciente.

## 5. Tabela de custos e preços para a modelagem financeira

### 5.1 Compromisso mínimo

```text
minimum_monthly_commitment_brl = 3500.00
```

O contrato escrito combina mínimo de 500 vidas com R$ 6,90 por vida, o que resultaria em R$ 3.450,00. A diferença de R$ 50,00 para o mínimo negociado de R$ 3.500,00 não pode ser inferida como taxa de plataforma, arredondamento ou vida adicional; deve ser explicada por escrito pela LSX.

A fórmula candidata, ainda não efetiva, é:

```text
base_supplier_cost_month = max(3500.00, billable_active_lives × applicable_unit_rate)
```

Essa fórmula depende de confirmação sobre:

- definição de vida faturável;
- inclusão/exclusão de `usuario_teste` e `usuario_suspenso`;
- rateio/pró-rata no mês;
- método de faixa all-units ou progressivo;
- data de corte;
- regra para exatamente 30.000 vidas.

### 5.2 Consulta teste

```text
supplier_sponsor = LSX
mobimedical_direct_cost_brl = 0.00
max_included_consultations = 1
flag = usuario_teste
```

A consulta teste deve gerar evento e receipt próprios, pois custo zero não significa uso inexistente. É necessário medir conversão, abuso, no-show, capacidade e valor patrocinado pela LSX.

### 5.3 Especialidades — preço de venda confirmado

| Segmento do cliente         | Preço MobiMedical | Unidade assumida |
| --------------------------- | ----------------: | ---------------- |
| Consulta avulsa             |         R$ 149,90 | por consulta     |
| Assinante de plano elegível |          R$ 99,90 | por consulta     |

Os preços acima não substituem Psicologia a R$ 49,90 nem outras ofertas já aprovadas. O catálogo precisa mapear quais especialidades entram no preço padrão e quais possuem exceção, como Neurologia, Clínica Médica, Psicologia, Nutrição, Fisioterapia ou especialidades infantis.

### 5.4 Custo LSX de Psicologia e Nutrição

|     Volume mensal | Psicologia | Nutrição |
| ----------------: | ---------: | -------: |
| Até 100 consultas |   R$ 14,90 |  R$ 9,30 |
|         101 a 300 |   R$ 13,90 |  R$ 8,60 |
|      Acima de 300 |   R$ 12,90 |  R$ 8,06 |

A aplicação da nova faixa na fatura seguinte, a permanência/redução da faixa e o escopo de agregação precisam ser confirmados.

### 5.5 Custo LSX de especialidades

O contrato contém uma tabela por volume de R$ 70,00 a R$ 61,60 e outra tabela de valores de referência entre R$ 69,90 e R$ 180,00. Até confirmação escrita:

```text
volume_tier_table = CANDIDATE_SUPPLIER_COST
reference_by_specialty_table = SALES_REFERENCE_ONLY
retail_price = 149.90 standalone | 99.90 subscriber
```

Nenhuma margem de especialidade pode ser considerada definitiva enquanto a LSX não esclarecer:

- qual tabela é custo da MobiMedical;
- mínimo de 50 consultas;
- se o volume é global, por cliente ou por especialidade;
- custo de 1 a 49 consultas;
- exceções por especialidade;
- cancelamento, no-show, retorno e estorno.

### 5.6 NR-1

A tabela contratual possui lacunas nas faixas 50–99, 151–199 e 201–299, e não contém anexo técnico com entregáveis suficientes para afirmar conformidade integral. O serviço permanece `PENDING_SCOPE_AND_RATE_COMPLETION` até aditivo/anexo técnico.

## 6. Fluxo comercial, fiscal e financeiro

Fluxo confirmado:

```text
cliente compra da MobiMedical
→ MobiMedical emite nota fiscal ao cliente
→ MobiMedical recebe e concilia o pagamento
→ Finance V11 registra recebível/pagamento e a classificação aprovada
→ uso LSX gera medição e custo esperado
→ LSX emite documento fiscal/fatura para a contratante correta
→ MobiMedical registra payable/custo do fornecedor
→ aprovação e pagamento LSX
→ reconciliação contrato × uso × fatura × pagamento
```

Regras:

- valor recebido do cliente não é automaticamente lucro;
- custo LSX, tributos, gateway, estorno, inadimplência e comissão ficam separados;
- Finance V11 continua sendo o ledger único;
- a tabela LSX alimenta planejamento, orçamento, unit economics e conciliação esperada;
- `finance_posting`, pagamento real e fornecedor real continuam OFF até GO;
- a entidade jurídica emissora da NF e contratante da LSX precisa ser mapeada por ID e vigência;
- nenhuma nota ou pagamento pode ser gerado apenas com base neste documento em revisão.

## 7. Pontos jurídicos para conversar e alinhar com a LSX

### P0 — precisam de instrumento escrito antes de ativação econômica

1. **Via assinada e entidade contratante:** obter documento executado, representantes, testemunhas/assinatura eletrônica e CNPJ correto.
2. **Consulta teste patrocinada:** formalizar uma consulta por `usuario_teste`, custo zero para a MobiMedical, elegibilidade, duração, abuso, no-show e receipt.
3. **Flags e API:** anexar contrato técnico para `usuario_teste`, `usuario_pagante`, `usuario_suspenso`, reativação, revogação e idempotência.
4. **Mínimo de R$ 3.500,00:** definir composição, início, competência, tributos, eventual taxa fixa e relação com as 500 vidas.
5. **Vida faturável:** definir estados que contam, corte, pró-rata, inclusões, exclusões, suspensos e testes.
6. **Faixas per capita:** esclarecer all-units ou progressiva, mês de aplicação, queda de faixa e quantidade exata de 30.000 vidas.
7. **Consulta avulsa:** alterar a cláusula que proíbe avulsas ou criar SKU/plano pré-pago expressamente autorizado.
8. **Especialidades:** definir qual tabela é custo, qual é referência, mínimo de 50, agregação e especialidades excepcionadas.
9. **Seller of record:** reconhecer que a MobiMedical vende, emite NF, recebe do cliente e paga a LSX; disciplinar estorno, chargeback, cancelamento e contestação.
10. **Suspensão/reativação/revogação:** definir prazo, aviso, continuidade assistencial, agendamentos já existentes e efeito na cobrança.
11. **Consultas eletivas e preexistentes:** reconciliar as cláusulas contraditórias com a oferta de especialidades.
12. **Retorno:** definir retorno clínico, prazo, custo, especialidade, limite e quem assume o pagamento.
13. **Limites incluídos:** listar tudo o que está incluído na mensalidade-base e tudo o que gera adicional.
14. **NR-1:** preencher faixas e anexar escopo técnico, metodologia, responsáveis, evidências e entregáveis.

### P1 — segurança, privacidade, SLA e continuidade

15. **Papéis LGPD por finalidade:** controlador, operador ou controladores independentes para cadastro, prontuário, atendimento, faturamento e suporte.
16. **DPA e suboperadores:** nuvem, data centers, clínicas, profissionais, suporte, subprocessadores e transferências.
17. **Incidentes:** aviso da LSX à MobiMedical em prazo contratual interno curto, por exemplo 12 ou 24 horas, para permitir avaliação e cumprimento do prazo regulatório do controlador.
18. **Retenção e portabilidade:** exportação, devolução, retenção legal, encerramento, legal hold e eliminação segura.
19. **Segurança técnica:** SRES, assinatura, controle de acesso, logs, backup, continuidade, pentest e evidências.
20. **SLA:** disponibilidade, tempo de espera, tempo de restauração, suporte, incidentes, créditos e escalonamento.
21. **Responsabilidade médica e seguros:** responsabilidade profissional, cyber, indenização e defesa.
22. **White label e grupo econômico:** marca, domínio, UI, APIs, sublicenciamento, uso por MobiMedical, Yatta, Freemobi, franquias e clientes B2B.
23. **Não aliciamento e proteção comercial:** proibir abordagem direta da base, uso para marketing próprio e desintermediação.
24. **Rescisão:** esclarecer cumulação de multa de três mensalidades com 90 dias, base da mensalidade e transição/portabilidade.

### P2 — revisão formal e regulatória

25. Atualizar a referência do contrato à Resolução CFM nº 1.643/2002 e alinhar o texto à Resolução CFM nº 2.314/2022, à Lei nº 14.510/2022 e às normas supervenientes.
26. Avaliar a Resolução CFM nº 2.454/2026 nas funcionalidades de IA, mantendo a EVA no limite administrativo/comercial e sem decisão clínica autônoma.
27. Corrigir numeração, referências internas inexistentes, sobreposição de faixas e identificação dos anexos.
28. Revisar publicidade, consentimento, CDC, telessaúde, prontuário e enquadramento regulatório da oferta antes de claims definitivos.
29. Manter a oferta NR-1 alinhada ao texto vigente desde 26/05/2026, sem prometer conformidade completa quando o escopo contratado não a provar.

## 8. Limite clínico da EVA

```text
A EVA pode:
- vender e explicar o serviço aprovado;
- verificar elegibilidade;
- criar trial e converter status;
- suspender/reativar acesso por command governado;
- agendar, rotear e reconciliar;
- calcular custo, margem e divergência;
- medir SLA e satisfação.

A EVA não pode:
- diagnosticar;
- prescrever;
- decidir conduta clínica;
- substituir o médico;
- apagar ou alterar prontuário;
- usar dado clínico em CRM, mídia, cobrança ou scoring;
- classificar emergência de forma autônoma;
- revogar acesso clínico sem policy, motivo, aviso e trilha.
```

## 9. Superfícies e autoridades na EVA

| Domínio                         | Superfície                                                                         | Autoridade                              |
| ------------------------------- | ---------------------------------------------------------------------------------- | --------------------------------------- |
| contrato, aditivo e obrigações  | `/governanca/contratos`                                                            | Contract/Obligations Engine             |
| pontos jurídicos e risco        | Governança/Jurídico                                                                | este documento + spec máquina           |
| fornecedor, documento e payable | `/financeiro/fornecedores`, `/financeiro/documentos`, `/financeiro/operacao/pagar` | Finance V11                             |
| custo, cenário e unit economics | `/financeiro/planejamento`                                                         | EVA Financial Intelligence; não actuals |
| elegibilidade e integração LSX  | `/clinica`                                                                         | Clinic Admin + Command Bus              |
| oferta e preço ao cliente       | Product/Offer Registry                                                             | versão aprovada, segmento e vigência    |
| incidentes e LGPD               | `/governanca/seguranca`                                                            | Security Center                         |

Entidades-alvo, sempre estendendo autoridades existentes:

```text
vendors
vendor_contracts
vendor_contract_versions
vendor_services
vendor_rate_cards
vendor_rate_tiers
vendor_minimum_commitments
vendor_usage_measurements
vendor_invoice_reconciliations
contract_obligations
clinic_access_state / mapeamento equivalente já existente
offer_price_versions
```

## 10. Critério de ativação

```text
BUSINESS_OWNER_CONFIRMED
+ LSX_WRITTEN_CONFIRMATION_OR_ADDENDUM
+ LEGAL_REVIEW_APPROVED
+ ACCOUNTING_AND_FISCAL_MAPPING_APPROVED
+ OFFER_VERSION_APPROVED
+ RATE_CARD_VERSION_APPROVED
+ STATUS_LIFECYCLE_APPROVED
+ COMMAND/RECEIPT/RECONCILIATION TESTS
= RUNTIME_ELIGIBLE
```

Até esse gate:

```text
Eden knowledge = ACTIVE
planning/scenario = ALLOWED_WITH_DISCLOSED_ASSUMPTIONS
supplier actual posting = OFF
automatic suspension/revocation = OFF
real LSX provider writes = OFF
commercial claim not supported by contract = BLOCKED
```

## 11. Fontes regulatórias oficiais para revisão jurídica

- Lei nº 14.510/2022 — disciplina a telessaúde: `https://planalto.gov.br/ccivil_03/_ato2019-2022/2022/lei/l14510.htm`.
- Resolução CFM nº 2.314/2022 — telemedicina: `https://www.sistemas.cfm.org.br/normas/visualizar/resolucoes/BR/2022/2314`.
- Resolução CFM nº 2.454/2026 — inteligência artificial na medicina: `https://sistemas.cfm.org.br/normas/visualizar/resolucoes/br/2026/2454`.
- Resolução CD/ANPD nº 15/2024 e canal atualizado de incidentes: `https://www.gov.br/anpd/pt-br/canais_atendimento/agente-de-tratamento/comunicado-de-incidente-de-seguranca-cis`.
- Diretrizes oficiais NR-1 e riscos psicossociais, vigentes desde 26/05/2026: `https://www.gov.br/fundacentro/pt-br/comunicacao/noticias/noticias/2026/maio/fundacentro-lanca-diretrizes-para-aplicar-nr-1-com-inclusao-dos-riscos-psicossociais`.

## 12. Estado deste pacote

```text
LSX_CONTRACT_SOURCE_REGISTERED = TRUE
LSX_BUSINESS_NEGOTIATION_REGISTERED = TRUE
LSX_MINIMUM_COMMITMENT_REGISTERED = TRUE
LSX_TRIAL_SPONSORSHIP_REGISTERED = TRUE
LSX_RETAIL_PRICES_REGISTERED = TRUE
LSX_LEGAL_ALIGNMENT_LEDGER_CREATED = TRUE
LSX_REVOCATION_RULE_OPEN = TRUE
LSX_RUNTIME_ACTIVATION = BLOCKED_PENDING_FORMALIZATION
```
