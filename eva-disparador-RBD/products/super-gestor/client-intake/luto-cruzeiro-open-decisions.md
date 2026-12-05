# Decisões finais — Luto Cruzeiro

Situação em 17/10/2026 (frente L4). A estrutura das regras está pronta e validada; os valores de negócio esperam as respostas da Cruzeiro do Sul.

- Perguntas para o cliente: `client-intake/luto-cruzeiro-questionario.md` (números entre parênteses abaixo).
- Onde cada resposta entra: `config/tenants/luto-cruzeiro/business-rules.json`, bloco `planRules` (cópia exata em `config/luto-cruzeiro/business-rules.v1.json`).
- Campos ainda sem resposta estão com `PENDENTE_CLIENTE`. O cálculo de preço recusa esses campos e lista todos de uma vez.
- Blocos `example` (rótulo `EXEMPLO_ILUSTRATIVO`) só mostram o formato e alimentam os testes. Não são valores do cliente.

Legenda: `[x]` decidido; `[ ]` pendente. "Pelo termo" quer dizer que o valor veio da frente do termo de adesão e ainda deve ser confirmado na reunião.

## Decisões do dono (já aprovadas)

- [x] Banco de dados: projeto Supabase próprio da Luto (testes agora, produção depois). Nesta fase nada é criado nem alterado em banco remoto.
- [x] Gateway: Asaas com conta própria no CNPJ da Luto; Paglog só se o cliente exigir (`planRules.paymentOptions.gateway`). Falta o aceite do cliente (13).
- [x] Telemedicina: a EVA fatura a Luto como empresa pós-paga por vidas ativas, via LSX, sem divisão automática no começo (`planRules.pricing.telemedicine.partnerBilling`). Falta o aceite do cliente (17).
- [x] Contrato na fase 1: registrar o termo assinado em papel (PDF + SHA-256) e levar o contrato a assinado; fornecedor de assinatura eletrônica depois (frente L13; pergunta 38).
- [x] Mensagens: receptor de WhatsApp e e-mail na EVA (frente L12; perguntas 40 e 41).
- [x] Endereço de testes: luto-teste.yattatecnologia.com.
- [x] Nunca ligar a conta Asaas de produção da MobiMedical a banco de testes.

## Plano funerário

| Situação | Item                                            | Pergunta | Onde fica em `planRules`                                                                                |
| -------- | ----------------------------------------------- | -------- | ------------------------------------------------------------------------------------------------------- |
| [ ]      | Titular entra na cobrança?                      | 1        | `pricing.billedPeople.primaryHolder`                                                                    |
| [ ]      | Segundo titular entra na cobrança?              | 1        | `pricing.billedPeople.secondaryHolder`                                                                  |
| [ ]      | Dependentes são cobrados individualmente?       | 1        | `pricing.billedPeople.dependents` = sim, pelo termo; confirmar                                          |
| [ ]      | Boleto por família ou por pessoa                | 1        | `pricing.invoiceGrouping`                                                                               |
| [ ]      | Valor por vida.                                 | 2        | `pricing.adhesion.perLifeCents`                                                                         |
| [ ]      | Quantidade de parcelas da adesão.               | 2        | `pricing.adhesion.installments`                                                                         |
| [ ]      | Primeiro vencimento.                            | 2, 4     | `pricing.adhesion.firstInstallmentWithFirstMonthly` e `pricing.dueDate`                                 |
| [ ]      | Manutenção começa junto com a adesão ou depois? | 3        | `pricing.maintenance.startsAt`                                                                          |
| [ ]      | Percentual e base da manutenção.                | 3        | `pricing.maintenance.basisPoints`; base = valor total da adesão, pelo termo                             |
| [ ]      | Carência.                                       | 5        | `waitingPeriods` (dias por benefício, início, dependente novo, efeito do atraso)                        |
| [ ]      | Reajuste.                                       | 8        | `annualAdjustment` (índice, mês, aviso, o que reajusta, índice negativo)                                |
| [ ]      | Área de cobertura.                              | 6        | `coverage.area`                                                                                         |
| [ ]      | Limite de translado.                            | 6        | `coverage.benefits.TRANSFER` (km, cidades, preço se for opcional)                                       |
| [ ]      | Regras de cremação.                             | 6        | `coverage.benefits.CREMATION`                                                                           |
| [ ]      | Regras de ossuário.                             | 6        | `coverage.benefits.OSSUARY`                                                                             |
| [ ]      | Regras de sepultamento/Pedro Fuss.              | 6        | `coverage.benefits.BURIAL` e `coverage.benefits.PEDRO_FUSS`                                             |
| [ ]      | Inclusão e exclusão de dependentes.             | 7        | `dependents` (parentescos, idade, quantidade, taxa de inclusão e de exclusão, CPF e data de nascimento) |
| [ ]      | Política por inadimplência.                     | 10       | `delinquencyPolicy` (dias para suspender telemedicina e funeral, dias para cancelar, óbito em atraso)   |
| [ ]      | Cancelamento e reativação.                      | 10, 11   | `cancellation` e `delinquencyPolicy.reactivation`                                                       |

## Telemedicina

| Situação | Item                        | Pergunta | Onde fica em `planRules`                                                                   |
| -------- | --------------------------- | -------- | ------------------------------------------------------------------------------------------ |
| [ ]      | Preço do canal funerária.   | 17       | `pricing.telemedicine.partnerBilling` (modelo decidido pelo dono; valor por vida pendente) |
| [ ]      | Valor por vida.             | 16       | `pricing.telemedicine.customerPricePerLifeCents`                                           |
| [ ]      | Quantidade máxima de vidas. | 16       | `pricing.telemedicine.maxLivesPerContract`                                                 |
| [ ]      | Quem tem direito            | 16       | `pricing.telemedicine.eligibleRoles` e `pricing.telemedicine.offering`                     |
| [ ]      | Momento de ativação.        | 18       | Fora da L4 (frente L26). Hoje: ativa depois do pagamento (`vertical.telemedicine`)         |
| [ ]      | Suspensão e reativação.     | 10       | `delinquencyPolicy.suspendTelemedicineAfterDays` e `delinquencyPolicy.reactivation`        |
| [ ]      | Reajuste.                   | 8        | `annualAdjustment.appliesTo` (TELEMEDICINE)                                                |
| [ ]      | Cancelamento parcial.       | 11       | `cancellation.partialTelemedicineCancellation`                                             |

## Financeiro

| Situação | Item                               | Pergunta | Onde fica em `planRules`                                                              |
| -------- | ---------------------------------- | -------- | ------------------------------------------------------------------------------------- |
| [x]      | Split funeral.                     | 20       | `split`: desligado no começo (decisão do dono)                                        |
| [x]      | Split telemedicina.                | 17, 20   | `split`: desligado; a EVA cobra a Luto à parte (decisão do dono)                      |
| [ ]      | Responsável pelas taxas.           | 20       | `split.feesPaidBy`                                                                    |
| [ ]      | Multa, juros e desconto.           | 9        | `lateCharges`; sugestão: multa 2% (teto do CDC) e juros de 1% a.m., aguardando aceite |
| [ ]      | Comissão funeral.                  | 21       | `commission.byProduct.FUNERAL`                                                        |
| [ ]      | Comissão telemedicina.             | 21       | `commission.byProduct.TELEMEDICINE`                                                   |
| [ ]      | Comissão de supervisor.            | 21       | `commission.supervisor`                                                               |
| [ ]      | Fechamento e pagamento.            | 21       | `commission.payout` e `commission.reversal`                                           |
| [ ]      | Formas de pagamento aceitas        | 12       | `paymentOptions.accepted` (o sistema hoje faz só Pix e boleto)                        |
| [ ]      | Conta Asaas da Luto                | 13       | `paymentOptions.gateway.clientConfirmed` e `accountReady`                             |
| [ ]      | Cobranças avulsas                  | 14       | `paymentOptions.standaloneCharges`                                                    |
| [ ]      | Nota fiscal de serviço             | 15       | `paymentOptions.issuesServiceInvoice`                                                 |
| [ ]      | Avisos do próprio Asaas ao cliente | 41       | `paymentOptions.gatewayNotifiesCustomer`                                              |

## Documentos

Fora da L4 (frentes L13 e jurídico). Ficam aqui para não perder o controle.

| Situação | Item                             | Pergunta |
| -------- | -------------------------------- | -------- |
| [ ]      | Verso do termo.                  | 37       |
| [ ]      | Regulamento.                     | 37       |
| [ ]      | Anexos.                          | 37       |
| [ ]      | Aprovação jurídica.              | 37       |
| [ ]      | Aviso de privacidade.            | 39       |
| [ ]      | Autorização de compartilhamento. | 39       |
| [x]      | Assinatura na fase 1             | 38       |

## Como registrar uma resposta

1. Em `config/tenants/luto-cruzeiro/business-rules.json`, troque o `PENDENTE_CLIENTE` do campo pelo valor (dinheiro em centavos, percentual em pontos-base: 1% = 100).
2. Atualize o resumo antigo do mesmo arquivo (`vertical`, `delinquency`, `commissions`, `split`) quando o teste pedir. Resumos de política usam `DEFINIDO_EM_PLANRULES` depois de respondidos.
3. Copie o bloco `planRules` inteiro para `config/luto-cruzeiro/business-rules.v1.json` e ajuste os resumos de lá.
4. Escreva uma linha nova em `planRules.changelog`.
5. Preencha `expectedFirstCycleCents` e `expectedRecurringCents` em `config/luto-cruzeiro/golden-pricing-cases.json` com as contas conferidas pela Luto.
6. Rode `pnpm -C packages/domain test` e marque o item aqui.
7. `productionBlocked` só pode virar `false` quando não houver mais pendências nas regras usadas para cobrar.

## O que o sistema já confere sozinho

- O esquema `config/business-rules-v2.schema.json` aceita só `PENDENTE_CLIENTE` ou um valor do tipo certo, recusa nome de campo errado e recusa multa acima de 2%.
- O teste `packages/domain/tests/plan-rules-config.test.ts` confere: todos os tenants contra o esquema (Celomar e EVA Flow sem mudança), os dois arquivos da Luto iguais, os resumos antigos batendo com `planRules`, produção bloqueada enquanto houver pendência, nada da Cruzeiro nas regras de outros clientes e os casos dourados (exemplos agora, valores reais quando chegarem).
