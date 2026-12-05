# Desenho do financeiro único da EVA

Reescrita do desenho do PR #594 ("Cobrança e BI unificados"), aprovado pelo dono em 29/10/2026 como guia.
A EVA é **uma plataforma só**: um núcleo financeiro serve todas as empresas e produtos. Não existe sistema
financeiro separado nem domínio novo. O **Asaas é o gateway principal** e o fluxo da MobiMedical não muda. A
**Paglog** é a alternativa, desligada até o sandbox. As regras de cobrança do dono estão no manual
`docs/empresa/financeiro.md` §4. Este documento diz **como** o banco as aplica: o que entrou no Trem 47 e o
que fica para depois de vender.

## 1. Regra das carteiras (quem cobra quem)

- Cada CNPJ que cobra tem uma **conta de cobrança** em `private.eva_billing_accounts` (`20261023130600`): uma
  conta pertence a exatamente uma empresa, guarda só o **nome** do segredo no Vault (nunca a chave) e diz o
  gateway (`asaas`; a F2 acrescenta `paglog`, desligada).
- O banco **recusa misturar carteiras**: um contrato só aponta para uma conta da própria empresa, e a caixa
  do Asaas, as correlações, as assinaturas e as cobranças recusam um `account_ref` de outra empresa ou
  diferente da conta do contrato (gatilho `eva_billing_account_ref_guard`).
- Contrato sem conta = conta legada da EVA, que é a que a MobiMedical usa hoje. Uma empresa com conta própria
  ativa não pode criar contrato sem conta.
- A configuração do gateway por empresa é **essa tabela**. A tela da Diretoria e o Vault são da F2. Não
  existe uma segunda tabela de gateway.

## 2. Caixa de eventos de pagamento (sem evento preso)

Duas caixas, com o mesmo comportamento:

| Caixa                                        | Para quê                                              | Estados                                              |
| -------------------------------------------- | ----------------------------------------------------- | ---------------------------------------------------- |
| `private.eva_finance_asaas_event_inbox`      | webhooks do Asaas (dinheiro)                          | `PENDING_PROCESSING → PROCESSED \| HELD \| IGNORED`  |
| `private.eva_event_inbox` (`20261023130700`) | eventos de produto (MobiPedidos, LSX) e provedor novo | `RECEIVED → PROCESSED \| WAITING \| IGNORED \| DEAD` |

Quem baixa dinheiro continua sendo **um só**: `public.eva_finance_asaas_payment_inbox_process`. Ele cuida da
correlação, do valor, da parcela, do imposto e da taxa, do recibo e do direito clínico. O seletor da
MobiMedical (`eva_finance_asaas_payment_inbox_process_scoped`) é o único chamador em produção. No Trem 47 ele
ganhou passos antes e depois do processador, cada um atrás da própria flag. Com as flags desligadas, o recibo é
o mesmo de antes, byte a byte.

### 2.1 O que entrou hoje (Trem 47)

1. **Evento que não é pagamento sai de "para revisão"** (`eva.asaas_eventos_informativos`):
   - `PAYMENT_CREATED`, `PAYMENT_OVERDUE`, `PAYMENT_DELETED` e visualizações que o processador já registrou
     viram `IGNORED`, com o motivo original guardado (`informational:<motivo>`).
   - `PAYMENT_RESTORED` e `PAYMENT_UPDATED` continuam HELD e geram o alerta `cobranca.travada`: podem
     reabrir a cobrança ou trocar valor e vencimento. As recusas do cartão ficam na caixa para a F10.
   - Vencido e apagado só saem depois de a marcação da parcela (`eva_finance_asaas_installment_events_apply`)
     ter lido o evento.
   - Pagamento e estorno nunca viram `IGNORED`.
   - O webhook aceita a reentrega de um evento `IGNORED` como duplicata (`asaas-event-inbox.ts`).
2. **Assinatura órfã (C8)** (`eva.asaas_assinatura_orfa`): o Asaas criou a assinatura, mas a EVA não gravou o
   id (o caso `sub_1b9sww5by67vwvgp`).
   - O evento é casado pelo `externalReference` exato da venda (`eva_sale:<contrato>:...`).
   - Só casa quando tudo confere:
     - mesma empresa, produto e conta do escopo do servidor;
     - assinatura EVA `UNKNOWN` sem id e intent `UNKNOWN`;
     - o contrato da referência, aberto;
     - o mesmo valor.
   - Quando casa, a EVA grava `provider_subscription_id`, `provider_customer_id` e `account_ref`, igual ao
     checkout. A partir daí segue o fluxo normal: períodos, lembretes, "não contratou" em 30 dias e cancelamento
     no Asaas.
3. **Espera crescente, falha visível e reprocessar**:
   - Um evento órfão sem venda espera 1, 2, 4... minutos, até 6 h (`private.eva_finance_asaas_inbox_waits`).
   - Depois de 7 dias ou 40 tentativas, vira `DEAD`, com um alerta `asaas_evento_orfao`.
   - A Diretoria lista os eventos parados (`eva_finance_asaas_event_waits`) e manda reprocessar
     (`eva_finance_asaas_event_retry`, com motivo e evento no ledger). Um evento `PROCESSED` nunca volta.
4. **Alerta de cobrança travada**: um item travado gera uma vez só a issue `cobranca_travada` e o evento
   `cobranca.travada` no `eva_event_ledger`. A F14 lê esse evento para avisar o C-level. Contam como travados:
   - órfão `DEAD`;
   - revisão do cancelamento automático;
   - pagamento `HELD` que pede uma pessoa.
5. **Cartão confirmado** (`eva.asaas_cartao_confirmado`, para a F10):
   - O `PAYMENT_CONFIRMED` do cartão é baixado com as mesmas regras do `PAYMENT_RECEIVED`.
   - O `PAYMENT_RECEIVED` que chega depois vira `IGNORED`, nunca uma segunda baixa.
   - O PIX não manda `CONFIRMED`: nada muda para a MobiMedical.

### 2.2 Fica para depois

- Tirar o processador do Asaas da trava global e processar em lote paralelo (`FOR UPDATE SKIP LOCKED` por
  evento, como a caixa de produto). Hoje são 25 eventos por minuto, o que basta para o MVP.
- Juntar as duas caixas numa tabela só. Por ora o painel do C-Level (`eva_event_inbox_summary`) já mostra as
  duas.
- Normalizar o `billingType` do Asaas no webhook. Isso permite distinguir cartão de boleto no `CONFIRMED` sem
  depender da flag.

## 3. Cobrança do plano (regras do dono, atrás de `eva.cobranca_regras_dono`)

O motor é o cancelamento automático da S7 (`20261031210000`, já em produção e desligado), ajustado por
`20261031230300` e `20261031230400`. O motor só age com `eva.cobranca_cancelamento_automatico` ligada. Cancelar
no Asaas exige `eva.diretoria_cancel_asaas`: sem ela, o caso vira revisão.

| Situação                                 | O banco faz                                                                                                                                                                                                               |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Antes do 1º pagamento, 30 dias sem pagar | "Não contratou": cancela a assinatura EVA e a do Asaas (fila existente), contrato `NOT_CONTRACTED`, sem multa, lead com `loss_reason_code = NAO_CONTRATOU` (funil em Perdido); o status do cliente **não** vira CANCELADO |
| Mensalidade no 3º dia de atraso          | SUSPENSO: carência do status = 2 dias e o PA é cortado (o corte fica registrado)                                                                                                                                          |
| Pagou                                    | Libera na hora: o seletor do worker encerra a suspensão logo depois da baixa e o PA cortado volta                                                                                                                         |
| 30º dia de atraso                        | CANCELADO, com a multa de fidelidade (30% × mensalidade × meses restantes, `eva_finance_contract_fidelity_quote`), sem carência; a parcela da multa vence em 5 dias úteis                                                 |
| Pagou depois de cancelado                | `eva_billing_reactivation_quote`: vencimento escolhido (padrão 30 dias) e 1ª cobrança proporcional por dia (mensalidade × dias / 30)                                                                                      |
| PIX do plano                             | Vence no mínimo em D+1 (nunca no próprio dia; foi a causa do S6)                                                                                                                                                          |
| Qualquer sinal de pagamento              | Não age: pagamento confirmado, período RECEIVED, PIX na caixa ainda não baixado ou RECEIVED na conciliação                                                                                                                |

- **Régua única**: o aviso 3 dias antes do vencimento e os lembretes nos dias 1, 7 e 25 são da régua
  `eva_billing_dunning`, só para contrato ativo.
  - Com a flag do dono, os passos antigos D0, D+3 e aviso de suspensão deixam de valer.
  - O envio pede a faixa transacional da F7 (`eva.whatsapp_transacional`, motivo `cobranca`, origem `regua`).
  - Antes do 1º pagamento quem fala é o Flow do CRM (F5b). As duas não se repetem.
- **"Coberto até" encadeado** (`20261031230100`, #607): atrás de `eva.cobertura_paga_encadeada`. Desligado,
  o estado é o de hoje e nada novo vai à clínica.
- **Cancelar tira a vida da LSX (C7)**:
  - O cancelamento muda o contrato.
  - O gatilho `eva_clinic_financial_sync_touch` marca o titular e os beneficiários.
  - A sincronia clínica existente vê o estado CANCELADO e inativa o paciente na LSX (modo
    `EVA_CLINIC_SUSPENSION_MODE`).
- **Pós-pago**:
  - Só com autorização de supervisor ou C-level (`20261031230000`). O C-level aprova na hora; o
    supervisor só decide pedido de outra pessoa.
  - Vencimento no 5º dia útil e 1º mês proporcional (`eva_finance_postpaid_issue_invoice`).
  - Fatura emitida pelo job `postpaid-invoice-issue` (desligado: `EVA_POSTPAID_INVOICE_ISSUE_ENABLED`).

## 4. O que fica no desenho, para depois de vender

- **Proposta → contrato → assinatura genéricos**: hoje o plano do paciente tem tabelas próprias. Um produto
  novo (MobiPedidos, Freemobi) reaproveita o núcleo `eva_finance_contracts/installments/payments` com o próprio
  "catálogo" e a própria correlação.
- **Comissão e repasse por produto em tabela**: regra por produto e por franquia, com gatilho no recebimento.
  Hoje a comissão de franquia é da F8.
- **BI único do C-Level**: separar receita da Yatta de volume do cliente (GMV) e de dinheiro de cliente que
  cobra pela própria conta.
- **Renegociação e 2ª via com OTP**: trazer do Super Gestor (congelado) quando houver demanda.
- **Cobrança avulsa de provedor sem webhook** (`20261107130200`, desligada): `issueGatewayCharge` reserva a
  cobrança em `private.eva_gateway_charges` antes do envio. Resultado incerto vira `REVIEW` com o alerta
  `cobranca_travada` e nunca repete. A Edge `eva-gateway-charge-sync` consulta as abertas e entrega evento na
  caixa de eventos; a baixa fica em `eva_gateway_charge_settlements` e abre o alerta
  `gateway_settlement_unlinked`, porque não há vínculo seguro com a parcela e a consulta não traz o líquido.
  Assinatura segue recusada (`product_checkout_provider_recurrence_unsupported`): a API não tem recorrência.
- **Saída humana** (`20261107130300`, sem depender das flags): a Diretoria resolve a ordem travada (`eva_payout_resolve`,
  `paid` com id do banco ou `failed`) e a cobrança em `REVIEW` (`eva_gateway_charge_review_resolve`, `OPEN` com id externo
  ou `FAILED`), com motivo e auditoria, no cartão de aprovações, que aparece com a flag desligada se houver item aberto.
  Nada é reenviado. `failed` com a comissão viva devolve o saldo e mantém o abatimento na mesma comissão; com a comissão
  cancelada no envio, desfaz saldo, razão e abatimento. Ordem aberta há 72 horas vira trava pelo relógio, sem flag, conta ou
  conexão. `failed` que o banco ainda pode concluir pede confirmação e segura ordem nova até o prazo. Ordem `failed` ou
  `approved` parada volta como nova ordem (`eva_payout_reopen`), e a Diretoria registra a carteira da pessoa
  (`eva_bank_person_wallet_set`) enquanto a abertura pela API não existe. Ordem com chave só fica `paid` com o id do banco.
- **Paglog real** (cobrança, e também o pagamento de comissão por trás da flag `eva.bank_payouts`, desligada, com conta e chave Pix do vendedor): só com o sandbox do Jean (F2), pela mesma conta de cobrança e por uma fonte própria na
  caixa de eventos. Falta do Jean: API oficial (OpenAPI ou Postman), URLs e credenciais de sandbox, assinatura
  de webhook, idempotência, estados, estorno, reversão de split, chargeback, liquidação e limites. O pedido
  completo está em `products/super-gestor/external-specs/paglog/REQUEST_TO_JEAN.md`; os casos de homologação,
  em `ACCEPTANCE_CASES.md` e `acceptance-cases.json` (mesma pasta), rodados por
  `tests/unit/paglog-acceptance.test.ts`; o Jean preenche `STATUS_MAPPING_TEMPLATE.csv`. Sem isso, nenhum
  endpoint, header ou status é inventado.
- **Reativação completa**: criar a nova assinatura no Asaas com a 1ª cobrança proporcional. Hoje só existe a
  prévia; a reativação é feita pela Diretoria.
- **PIX avulso em D+1**: o upgrade, o anual e a consulta paga ainda vencem no dia.

## 5. Como ligar (dono, uma flag por vez, depois do deploy)

1. `eva.asaas_eventos_informativos`: os HELD informativos somem do painel. Os alertas `cobranca.travada`
   aparecem.
2. `eva.asaas_assinatura_orfa`: resolve `sub_1b9sww5by67vwvgp` no próximo ciclo do worker (cerca de 60 s).
3. `eva_billing_nonpayment_preview(empresa)`: conferir a lista; depois ligar `eva.cobranca_regras_dono`,
   `eva.cobranca_cancelamento_automatico`, `eva.diretoria_cancel_asaas` e o env
   `EVA_BILLING_NONPAYMENT_WORKER_ENABLED`.
4. `eva.asaas_cartao_confirmado`: só quando o checkout por cartão (F10) for ao ar.
