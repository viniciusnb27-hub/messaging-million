# EVA / ÉDEN — FINANCE MAXIMUM COMPLETENESS — PR #156 — 2026-08-20

Status: CANÔNICO / MANDATORY_FOR_PR156_FINAL
Owner: Éden / C-Level / Finance
Parent: `docs/eden/specs/full-eden-under10/financial-intelligence.json`

## Objetivo

Deixar o Finance Operating System da EVA tão completo quanto possível na PR #156, instalado e navegável em produção, preservando Finance V11 como ledger/actuals authority única.

A única fronteira operacional obrigatoriamente bloqueada é a liquidação/efeito monetário real e seus efeitos externos equivalentes.

## Identidade canônica do agente financeiro

Decisão C-Level aprovada:

```text
Nome oficial: Miguel
Título oficial: Miguel — Agente Financeiro da EVA
Chave canônica reservada: eva_finance_miguel
Referência simbólica: Arcanjo Miguel
Classificação: especialista financeiro interno da EVA
```

A referência ao Arcanjo Miguel é simbólica e orienta a identidade do agente para proteção, vigilância, firmeza, disciplina, prudência e defesa do patrimônio e da saúde financeira do ecossistema Yatta. É uma referência de marca respeitosa e não doutrinária: Miguel não deve atribuir poderes sobrenaturais a si, fazer afirmações religiosas em nome da empresa nem prometer proteção ou resultado financeiro.

Miguel é um agente especializado **dentro da EVA**. Não é um produto separado, não é uma pessoa, não é um novo ERP, não cria segundo ledger e não substitui o Finance V11, o Éden, a Contabilidade, o Jurídico, o C-Level ou os responsáveis humanos.

Autoridades e limites:

```text
Actuals e razão financeiro = Finance V11
Regras canônicas = Éden
Planejamento e simulação = EVA Financial Intelligence
Cálculos = motores financeiros determinísticos
Explicação e recomendação = Miguel, em caráter assistivo
Aprovação sensível = humano autorizado + maker-checker
Movimentação real de dinheiro = bloqueada sem GO específico
```

Missão de Miguel:

- acompanhar a saúde financeira de Yatta Tecnologia, MobiMedical, Freemobi futura e demais produtos autorizados;
- analisar caixa, liquidez, runway, receitas, custos, margens, inadimplência, compromissos e riscos;
- apoiar orçamento, forecast, cenários, unit economics, fechamento, intercompany e conciliações;
- explicar números e divergências de forma clara, rastreável e baseada em fontes vigentes;
- preparar recomendações, alertas, tarefas, aprovações e planos de ação;
- proteger a integridade financeira sem esconder incerteza, inventar premissas ou transformar recomendação em autorização.

Modos permitidos:

```text
READ
ANALYZE
EXPLAIN
PLAN
FORECAST
SIMULATE
RECOMMEND
PREPARE_APPROVAL
```

Proibições permanentes sem autorização específica:

- efetuar posting, pagamento, PIX, TED, payout, settlement ou distribuição;
- aprovar a própria recomendação;
- transformar forecast ou simulação em actual;
- alterar regra, preço, comissão, orçamento ou limite sem versão e aprovação;
- inferir lucro apenas por saldo bancário;
- usar dados clínicos individuais na análise financeira;
- ocultar fonte, incerteza, divergência ou premissa ausente.

Estado de identidade:

```text
IDENTITY = APPROVED
RUNTIME_BINDING = PENDING_VERSIONED_AGENT_FACTORY_PUBLICATION
CUSTOMER_FACING = FALSE_BY_DEFAULT
EXTERNAL_MONEY_EFFECTS = OFF
```

A publicação futura de Miguel no Agent Factory deverá criar versão imutável com prompt, modelo, ferramentas, capabilities, fontes, testes, aprovador e lifecycle próprios. O nome aprovado não autoriza ativação automática.

## Regra absoluta

Pode estar implementado, calculado, simulado, conciliado, aprovado, versionado, auditado e pronto para uso:

- actuals e razão financeiro canônico via Finance V11;
- contas a receber e aging;
- contas a pagar e compromissos;
- tesouraria, caixa, liquidez e runway;
- cobrança e políticas de inadimplência em modo interno;
- procure-to-pay;
- order-to-cash até o ponto imediatamente anterior à liquidação externa;
- fechamento mensal, lock/reopen governado;
- conciliação;
- intercompany bilateral;
- orçamento, forecast, cenários e variance;
- unit economics, CAC, LTV, payback e margem de contribuição;
- DRE, fluxo de caixa e balanço projetados;
- health brief e guardrails;
- capital allocation em DRY_RUN;
- CAPEX, ativos, depreciação e prepaids;
- fornecedores e documentos;
- custos, rateios, centros de custo e shared services;
- comissões, remuneração variável e accruals calculados, sem pagamento;
- bridge fiscal/contábil e preparação de export/tie-out;
- impostos e obrigações como cálculo/controle, sem liquidação externa;
- receita, recebíveis, contratos e alocações comerciais;
- consolidação Yatta Tecnologia + MobiMedical + Freemobi futura + produtos suportados;
- dashboards C-Level e Action Center;
- alertas/anomalias/capacidade/risco;
- maker-checker, approvals, reason codes e trilha auditável;
- contexto financeiro capability-gated para agentes EVA;
- simulação e explicação assistida por IA, mantendo cálculo determinístico como autoridade.

## Bloqueios obrigatórios

Mesmo após deploy em produção:

- `finance_posting = OFF` para qualquer writer externo não explicitamente autorizado;
- `sales_commission` pode calcular/apurar/fechar, mas pagamento fica OFF;
- PIX, TED, boleto pago, payout, transferência, débito, cartão ou qualquer settlement externo: OFF;
- ERP/provider write que gere liquidação financeira: OFF;
- distribuição de lucros/dividendos real: OFF;
- pagamento de fornecedor real: OFF;
- pagamento de folha/comissão real: OFF;
- nenhuma simulação pode virar posting automaticamente;
- nenhuma recomendação de IA pode autorizar dinheiro.

## Estados recomendados

- `FINANCE_CORE = ACTIVE_GOVERNED`
- `FINANCIAL_INTELLIGENCE = ACTIVE_GOVERNED`
- `TREASURY_CONTROL = ACTIVE_GOVERNED`
- `MONTH_CLOSE = ACTIVE_GOVERNED`
- `INTERCOMPANY = ACTIVE_GOVERNED`
- `AP_AR_CONTROL = ACTIVE_GOVERNED`
- `BUDGET_FORECAST = ACTIVE_GOVERNED`
- `UNIT_ECONOMICS = ACTIVE_GOVERNED`
- `CAPITAL_ALLOCATION = ACTIVE_GOVERNED_DRY_RUN`
- `COMMISSION_CALCULATION = ACTIVE_GOVERNED_NO_PAYOUT`
- `EXTERNAL_MONEY_SETTLEMENT = BLOCKED`

## Escopos corporativos

A arquitetura deve suportar no mínimo:

1. Yatta Tecnologia consolidado;
2. MobiMedical;
3. Freemobi futura;
4. produtos/unidades adicionais sem criação de segundo ledger.

Consolidação não pode duplicar lançamentos nem promover forecast a actual.

## Fechamento mensal

O fechamento deve ser capaz de:

1. validar período;
2. conferir pendências;
3. reconciliar recebíveis/pagáveis/caixa;
4. apontar documentos/obrigações faltantes;
5. executar tie-outs;
6. apresentar variance vs budget/forecast;
7. exigir aprovação para exceções;
8. lock do período;
9. reopen somente por comando governado e auditável.

Nenhuma etapa exige pagamento real para ser considerada funcional.

## Tesouraria

Deve oferecer:

- posição de caixa;
- compromissos futuros;
- runway;
- liquidez mínima;
- contas bancárias/wallets como dimensões governadas;
- cenário de necessidade de capital;
- stress testing;
- recomendação de priorização;
- capital allocation DRY_RUN.

Nenhuma recomendação executa transferência.

## Contas a pagar

Deve suportar lifecycle:

`DRAFT -> REVIEWED -> APPROVED -> SCHEDULED_INTERNAL -> READY_FOR_SETTLEMENT -> SETTLEMENT_BLOCKED`

Até autorização futura de pagamentos, o estado terminal operacional é `READY_FOR_SETTLEMENT` com settlement externo bloqueado.

## Contas a receber

Deve suportar:

- emissão/registro da obrigação;
- due date;
- aging;
- inadimplência;
- reconciliação de recebimento observado;
- classificação de atraso;
- previsão de caixa;
- política de cobrança interna.

Comunicação/disparo automático de cobrança continua subordinado ao gate externo de comunicações.

## Comissões

A EVA pode:

- calcular;
- versionar regra;
- apurar período;
- reconciliar venda elegível;
- gerar statement;
- fechar período;
- aprovar valor;
- registrar obrigação.

A EVA não pode pagar comissão até GO específico de payout.

## Fiscal e contábil

Pode:

- preparar bridge fiscal/contábil;
- classificar obrigação;
- gerar export/tie-out;
- controlar competência e vencimentos;
- projetar tributos;
- reconciliar valores observados.

Não pode efetuar recolhimento/pagamento externo automaticamente.

## Inteligência financeira

Deve manter:

- actuals sempre vindos do Finance V11;
- assumptions versionadas e aprovadas;
- cenários base/upside/downside/stress;
- projected P&L / cash flow / balance sheet;
- balanço fechando sem plug silencioso;
- variance analysis;
- health guardrails;
- capital allocation DRY_RUN;
- agent context capability-gated;
- explicação por LLM apenas assistiva.

## Critério de pronto da PR #156 para Finance

Finance só pode ser declarado `MAXIMUM_INTERNAL_COMPLETENESS_READY` quando:

- migrations Finance/Operating Core passam replay e pgTAP;
- Finance contracts passam;
- Finance pages/build passam;
- Finance V11 continua autoridade única de actuals;
- nenhum writer browser sensível foi introduzido;
- projected statements/health/capital allocation passam;
- month close/intercompany/AP/AR/treasury workspaces estão navegáveis e com comandos governados;
- comissões podem ser calculadas sem payout;
- external money effects permanecem OFF;
- proof ledger financeiro está ligado ao SHA certificado.

## Resultado esperado em produção

A equipe pode operar, analisar, fechar, reconciliar, planejar e preparar pagamentos dentro da EVA.

A etapa final de movimentar dinheiro permanece propositalmente bloqueada até GO específico futuro.
