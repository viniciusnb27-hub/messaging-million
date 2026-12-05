# Financeiro

[← Índice](README.md) · Anterior: [Operação diária](operacao-diaria.md) · Próximo: [Tecnologia](tecnologia.md)

## 1. Como o dinheiro anda

```mermaid
flowchart LR
  Cli[Cliente] -- PIX / fatura --> As[Asaas: conta da MobiMedical]
  As -- webhook --> Eva[Eva: contas a receber, contratos, pagamentos]
  Eva --> Ext[Extratos: franquia 30%, comissão do vendedor, DRE, fluxo de caixa]
  As -- saque --> Banco[Conta bancária da MobiMedical]
  Banco -- NF + pagamento mensal --> LSX[LSX: custo por vida, mínimo mensal]
  Banco -- imposto --> Gov[Simples Nacional]
  Banco -- participação 30% --> Fr[Franquia]
  Banco -- fornecedores --> Forn[Supabase, Contabo, UAZAPI, Salvy, LLM, GitHub...]
```

- **Quem fatura o cliente:** MOBIMEDICAL LTDA. O cliente no Asaas é criado com CPF (pessoa física) ou CNPJ + razão social (empresa).
- **Gateway:** Asaas em modo **live** para a MobiMedical, com chave guardada no cofre do Supabase (`eva_asaas_api_key`) e webhook apontado para a Edge Function `asaas-webhook`.
- **Hoje a Eva não movimenta dinheiro.** Ela registra cobranças, recebe confirmações e calcula. Saques, estornos, pagamento da LSX, da franquia e de fornecedores são feitos fora (Asaas, banco).
- **Regra futura, atrás da flag `eva.bank_payouts` (desligada):** a Yatta paga a comissão do vendedor pela conta Paglog (obrigatória, com chave Pix) e desconta da franquia em tempo real, adiantando sem limite por enquanto. Comissão cancelada: quem recebeu perde o que recebeu, abatido das próximas comissões. Qualquer pessoa da Diretoria aprova. Comissão de CLT fica fora da folha por enquanto. O desconto usa os valores de referência de LSX e de nota. Detalhe em `docs/empresa/comissoes-e-franquia.md` §8.1. Nada disto está no ar.
- **Limite do C6:** o C6 não entra no pagamento automático, porque a API dele só agenda o pagamento e uma pessoa precisa aprovar no web banking.

## 2. Valores de referência (aprovados pelo dono)

| Item                     | Valor                                       | Onde está                                     | Observação                                                                                                                     |
| ------------------------ | ------------------------------------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| Imposto de referência    | **15,5%** do recebido                       | Gestão → Revendas → "Imposto de referência"   | Simples Nacional, Anexo V, 1ª faixa, Fator R abaixo de 28%. Aprovado em 16/10/2026. Muda com a faixa de faturamento.           |
| Custo LSX por vida       | **R$ 6,90** por vida/mês                    | Gestão → Revendas → "Referência LSX por vida" | Decisão do dono de 15/10/2026, válida abaixo de 500 vidas. O contrato LSX vai de R$ 6,90 a R$ 0,90 por vida conforme o volume. |
| Mínimo LSX               | **R$ 3.500 por mês**                        | Contrato LSX (fora do sistema)                | A diferença entre o mínimo e o custo real é custo da MobiMedical, não da franquia.                                             |
| Participação da franquia | **30%** de (recebido − imposto − custo LSX) | `external_share_bps = 3000` na unidade        | Congelada por pagamento.                                                                                                       |
| Comissão do vendedor     | 1 mensalidade em 3 parcelas                 | Prévia em Minhas vendas / Comissão            | Hoje paga pela franquia, fora da Eva.                                                                                          |
| Multa de cancelamento    | 30% × mensal × meses restantes              | Cotação no portal                             | Não gera comissão nem participação.                                                                                            |

> **Ponto de equilíbrio com a LSX:** com R$ 6,90 por vida e mínimo de R$ 3.500, o mínimo só é coberto a partir de cerca de **507 vidas ativas**. Até lá, a MobiMedical paga o mínimo. (Conta de referência; confirmar o contrato.)

## 3. O que entra, o que sai (por venda)

| Plano Individual R$ 39,90 (1 vida)                                  | Valor                                                       |
| ------------------------------------------------------------------- | ----------------------------------------------------------- |
| Recebido do cliente                                                 | R$ 39,90                                                    |
| Imposto de referência (15,5%)                                       | − R$ 6,18                                                   |
| Custo LSX (1 × 6,90)                                                | − R$ 6,90                                                   |
| Participação da franquia (30% de 26,82), se a venda for da franquia | − R$ 8,04                                                   |
| **Sobra para a MobiMedical**                                        | **R$ 18,78** (R$ 26,82 se a venda foi da Eva, sem franquia) |

Nos 3 primeiros meses de uma venda da franquia, a franquia ainda paga a comissão do vendedor do bolso dela; isso não passa pela MobiMedical.

## 4. Ciclos de cobrança (regras do dono, 29/10/2026)

**Princípio:** a Eva vende. Antes do primeiro pagamento não existe atraso: existe **não contratação**. A pessoa ainda é lead, não cliente, e nada é contabilizado como recebível futuro. O recebível só nasce no **primeiro pagamento** ou quando o faturamento é **aceito** (pós-pago autorizado).

### 4.1 Antes de contratar (lead)

- A **primeira consulta é uma degustação comercial completa** (passa pelo médico). É **uma por CPF** e só para o titular: **dependente não tem degustação**, porque alguém já paga por ele. Depois dela, para voltar a usar o pronto atendimento (PA) a pessoa precisa contratar um plano ou pagar uma consulta avulsa com especialista.
- Ao escolher o plano, a Eva gera o PIX. O PIX **vence no mínimo no dia seguinte (D+1)**, nunca no próprio dia. Mesmo vencido, a pessoa pode pagar dentro dos 30 dias.
- Enquanto não paga: o plano não é liberado, não há contrato ativo nem recebível. A Eva segue o fluxo comercial no Flow (igual ao de hoje antes do pagamento), com lembretes previstos nos dias **1, 7 e 25** (hoje o aviso não chega: o Asaas está com as notificações desligadas, `notificationDisabled: true`, e o WhatsApp transacional da Eva está em `test_mode`).
- Se não pagar em **30 dias**: a intenção de compra é encerrada como "não contratou" e a assinatura no Asaas é cancelada para não gerar novas cobranças. Não é cancelamento de cliente, não tem multa e não entra como inadimplência.

### 4.2 Pré-pago (padrão)

- Todo cliente é **pré-pago**: paga antes de usar, inclusive empresas e contas com muitas vidas (depois da consulta teste).
- O plano é liberado na hora do primeiro pagamento. A data desse pagamento vira o vencimento mensal.
- Está previsto a Eva avisar pelo WhatsApp antes do vencimento, com o PIX do mês (hoje o aviso não chega: o Asaas está com as notificações desligadas, `notificationDisabled: true`, e o WhatsApp transacional da Eva está em `test_mode`).

### 4.3 Pós-pago (faturamento) — só com autorização

- Só existe se o **supervisor ou o C-level autorizar** o faturamento para aquele cliente. Número de vidas não muda nada: sem autorização, é pré-pago.
- Vencimento sempre no **5º dia útil** do mês.
- **Primeiro mês proporcional:** calcula do início até o último dia do mês e emite para o 5º dia útil do mês seguinte.

### 4.4 Mensalidade vencida (cliente ativo)

| Situação                  | O que a Eva faz                                                                                                                                                                           |
| ------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Antes do vencimento       | Previsto: a Eva avisa com o PIX do mês (hoje não chega, ver 4.2).                                                                                                                         |
| Venceu e não pagou        | Previstos lembretes nos dias 1, 7 e 25 após o vencimento (hoje não chegam ao cliente). Com **3 dias de atraso** o plano aparece como **SUSPENSO** (sem PA).                               |
| Pagou durante a suspensão | **Libera na hora.** O cliente segue até o próximo vencimento normal (o dia do mês não muda).                                                                                              |
| 30 dias sem pagamento     | Sai de **SUSPENSO** para **CANCELADO**: cancela o contrato e a assinatura no Asaas, encerra dependentes; o aviso ao cliente está previsto, mas hoje não chega.                            |
| Pagou depois de cancelado | Reativa: a Eva pergunta qual o melhor dia de vencimento (padrão: 30 dias a partir do pagamento); a primeira cobrança é **proporcional por dia**, do dia do pagamento até o dia escolhido. |

- A Eva nunca cancela se houver qualquer sinal de pagamento (confirmado, recebido no Asaas ou em conciliação); na dúvida, abre alerta para revisão.
- Multa de fidelidade: a regra já estipulada na Eva vale também no cancelamento por falta de pagamento (30% do valor mensal × meses restantes da fidelidade), **sem carência**: no 30º dia de atraso cancela e a multa já entra (vencimento em 5 dias úteis).

### 4.6 Preços (coordenados pela Eva, vinculados ao produto MobiMedical)

- Especialidades: **duas tabelas padrão**, uma para quem é **pagante** e outra para quem **não é pagante**.
- Contratos especiais (ex.: empresa pública, licitação, grandes volumes): **preço por vida** (titular e dependentes) e **tabela própria de especialidades**, definidos por contrato.
- Quem define e aplica o preço de cada produto é a Eva; o valor fica ligado ao produto da MobiMedical.

### 4.5 Outros

| Tipo                                    | Quando cobra    | Vencimento   | Se atrasar                                                                      |
| --------------------------------------- | --------------- | ------------ | ------------------------------------------------------------------------------- |
| Multa de cancelamento (quando aplicada) | no cancelamento | 5 dias úteis | até 3 rodadas automáticas (+5 dias úteis cada); depois o financeiro cobra à mão |
| Plano anual à vista                     | uma vez         | —            | —                                                                               |

Rotina que emite as faturas pós-pagas: `eva_finance_postpaid_invoices_issue_daily` (emite uma vez por dia de São Paulo; chamar de novo no mesmo dia não faz nada). Quem chama:

- o job `postpaid-invoice-issue` do agendador (`scripts/eva-scheduler.mjs`), **desligado** até o dono ligar `EVA_POSTPAID_INVOICE_ISSUE_ENABLED=true` (intervalo: `EVA_POSTPAID_INVOICE_ISSUE_INTERVAL_MS`, padrão 1 h);
- o `asaas-payment-inbox-worker`, quando `EVA_ASAAS_INBOX_WORKER_ENABLED=true`.

A fatura é só uma linha no banco (`eva_finance_installments`, `legacy_source='eva_postpaid_invoice'`); o PIX no Asaas continua atrás da permissão de checkout. Conferir que o job está rodando antes do primeiro 5º dia útil com clientes pós-pagos.

### 4.7 Como a Eva aplica estas regras (Trem 47, tudo nasce desligado)

| Regra                                                                                                                                                                                  | Flag (por empresa)                                                                                                                   | Onde                                           |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------- |
| Não contratou em 30 dias, suspenso no 3º dia, cancelado no 30º com multa, pagou libera na hora (PA volta), PIX do plano em D+1, régua única (aviso 3 dias antes e lembretes 1, 7 e 25) | `eva.cobranca_regras_dono` (+ `eva.cobranca_cancelamento_automatico` para agir; `eva.diretoria_cancel_asaas` para cancelar no Asaas) | migrations `20261031230300` e `20261031230400` |
| Eventos do Asaas que não são pagamento saem de "para revisão"; alerta de cobrança travada (`cobranca.travada`)                                                                         | `eva.asaas_eventos_informativos`                                                                                                     | `20261031230200`                               |
| Assinatura que a EVA não reconhece é casada pela venda (`eva_sale:<contrato>:...`)                                                                                                     | `eva.asaas_assinatura_orfa`                                                                                                          | `20261031230200`                               |
| Cartão: `PAYMENT_CONFIRMED` libera o plano                                                                                                                                             | `eva.asaas_cartao_confirmado`                                                                                                        | `20261031230400`                               |
| Pós-pago só com autorização de supervisor ou C-level                                                                                                                                   | sempre (só afeta POSTPAID)                                                                                                           | `20261031230000`                               |

Antes de ligar: rodar `eva_billing_nonpayment_preview(empresa)` e conferir a lista. Desenho completo: `docs/eva-financeiro-unico.md`.

## 5. Conciliação

1. **Asaas → Eva:** todo evento de cobrança chega pelo webhook e vai para uma caixa de entrada (`asaas-payment-inbox-worker`), que casa o pagamento com a parcela do contrato e grava a correlação. Pendência que não casa fica na caixa para revisão.
2. **Eva → LSX:** ao ativar ou suspender um paciente, a Eva chama a LSX. Se a LSX recusar (403) ou se o modo for "revisão manual", a pendência fica em `eva_data_quality_issues` (OPEN) e some sozinha na próxima conciliação verificada.
3. **Mensal:** comparar o relatório do Asaas (recebidos do mês) com **Financeiro → Contas a receber** e com o **DRE**. Diferenças comuns: estornos, taxas do Asaas (não são descontadas na Eva), pagamento fora do portal.
4. **Franquia:** o extrato dos 30% (/franquia → Financeiro) é **prévia**. O repasse só sai depois que a NF da MobiMedical e o custo real da LSX do mês forem conciliados. Liberar o repasse é decisão do dono (hoje travado por migration).
5. **Nota fiscal:** a Eva emite a NFS-e pela BrasilNFe (pronta e **desligada**, flag `eva.nfse_emission`). É nota na entrada do dinheiro (decisão do dono, 26/10): todo pagamento confirmado de quem paga gera nota, inclusive de quem atrasou depois (pagou outubro e atrasou novembro: recebe a nota de outubro, mesmo se hoje estiver INADIMPLENTE, SUSPENSO ou CANCELADO). Nunca para cortesia, degustação, dependente ou valor zero; estorno cancela a nota. Passo a passo em [NFS-e BrasilNFe](../operations/nfse-brasilnfe.md).

## 6. Relatórios que existem no CRM

| Tela                                | Caminho                                             | Para quê                                                |
| ----------------------------------- | --------------------------------------------------- | ------------------------------------------------------- |
| Gestão financeira                   | `/financeiro/gestao`                                | Resultado do mês, caixa previsto, compromissos, alertas |
| DRE                                 | `/financeiro/dre`                                   | Receita, margem e resultado gerencial                   |
| Fluxo de caixa                      | `/financeiro/fluxo-caixa`                           | Entradas, saídas e projeção                             |
| Saldos                              | `/financeiro/saldos`                                | Saldo das contas conectadas (Asaas)                     |
| Contas a receber / a pagar          | `/financeiro/operacao/receber`, `/pagar`            | Parcelas, recebíveis, vencimentos                       |
| Aprovações financeiras              | `/financeiro/operacao/aprovacoes`                   | Fila de aprovação de pagamentos                         |
| Contratos                           | `/financeiro/operacao/contratos`                    | Contratos e parcelas, fidelidade                        |
| Fechamento e contabilidade          | `/financeiro/fechamento`                            | Fechamento semanal/mensal, comissões                    |
| Orçamento e Inteligência financeira | `/financeiro/orcamento`, `/financeiro/planejamento` | Orçado × realizado, cenários                            |
| Relatórios comerciais               | `/reports`                                          | Conversão, canais, metas                                |
| BI executivo                        | `/gestao/bi`                                        | Resultado consolidado da Eva e das revendas             |
| Vendas                              | `/crm/vendas`                                       | Vendas e comissão do período                            |

Observações do QA de 17/10/2026: a tela de gestão mostrava R$ 501,50 vencidos (a confirmar com o dono se é real) e margem "0.0%"; parte das telas só abre com a **empresa MobiMedical selecionada** e as chaves de recurso ligadas.

## 7. Custos fixos conhecidos (sem valores)

Supabase (plano do projeto), Contabo (VPS), UAZAPI (instâncias de WhatsApp), Salvy (números virtuais), provedores de IA (OpenAI, Gemini, DeepSeek), GitHub (organização), Asaas (taxas por cobrança), LSX (mínimo mensal). Valores e vencimentos: a confirmar com o dono; recomenda-se cadastrar em **Contas a pagar** e **Fornecedores**.

## 8. Checklist de fechamento do mês

1. Conferir recebidos do Asaas × Contas a receber × DRE.
2. Emitir/receber NF da LSX e NF da MobiMedical (fora da Eva).
3. Conferir vidas ativas na LSX × PAGANTE na Eva (base do custo LSX).
4. Calcular a participação da franquia pelo extrato (prévia) e pagar fora da Eva até o dia combinado (a confirmar com o dono).
5. Conferir as comissões devidas pela franquia (/franquia → Comissão) e avisar a franqueada.
6. Rodar o **Fechamento** (`/financeiro/fechamento`) e guardar os relatórios.
7. Registrar impostos do Simples (fora da Eva).

## Apêndice técnico

- Autoridade financeira única (Finance V11): `eva_finance_contracts`, `eva_finance_payments`, `eva_finance_receivables`, `eva_finance_payables`, `eva_finance_sales_allocations`, `eva_finance_commission_rules`, `eva_finance_franchise_programs`. Não criar segundo ledger.
- Correlação Asaas: `eva_finance_asaas_payment_correlations`; Edge Functions `asaas-webhook`, `asaas-payment-inbox-worker`, `eva-finance-asaas-correlation`, `asaas-balance-read`, `asaas-nominal-pix`.
- Ativação financeira do paciente: workflow `activate-patient-finance.yml` (com atestação do dono sobre a inativação na LSX).
- Chave do Asaas: cofre do Supabase (Vault), nunca em arquivo. Token do webhook: `runtime.env` da VPS.
