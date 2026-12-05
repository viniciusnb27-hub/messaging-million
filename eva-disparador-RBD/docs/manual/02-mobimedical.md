---
titulo: MobiMedical
resumo: Planos, preços, fidelidade, multa, arrependimento, empresas e o custo da LSX.
icone: stethoscope
---

# MobiMedical (telemedicina)

A MobiMedical vende **assinatura de telemedicina**: o cliente faz consulta por vídeo a qualquer hora (pronto atendimento, o "PA"). Quem atende são profissionais de saúde na plataforma da **LSX**, parceira que opera consulta, prontuário e agenda. A MobiMedical (MOBIMEDICAL LTDA, CNPJ 67.043.320/0001-08, Curitiba/PR) é quem fatura o cliente e assina os Termos de Uso.

> [!ATENCAO]
> Telemedicina **não substitui urgência e emergência** (SAMU 192). Nunca prometa atestado, receita, exame ou especialidade. Não é plano de saúde nem seguro.

## Planos para pessoa física

| Plano            | Para quem           | Valor mensal                  | Plano na LSX |
| ---------------- | ------------------- | ----------------------------- | ------------ |
| **Individual**   | só o titular        | R$ 39,90                      | 203          |
| **Duplo**        | titular + 1 pessoa  | R$ 59,90                      | 204          |
| **Familiar**     | titular + 2 pessoas | R$ 89,90                      | 206          |
| **Familiar + 1** | titular + 3 pessoas | R$ 108,90 (89,90 + 19,00)     | 206          |
| **Familiar + 2** | titular + 4 pessoas | R$ 127,90 (89,90 + 2 × 19,00) | 206          |

Fonte: `src/lib/eva/mobimedical-patient-catalog-plans.ts` e a migration `20261023142100_eva_patient_plan_family_extra.sql`.

- **Sem taxa de adesão.** A primeira cobrança já é a mensalidade.
- **Pré-pago por PIX, dentro do portal do paciente** (`app.mobimedical.com.br`). O cliente paga sozinho.
- **Degustação antes de contratar**: a Diretoria escolhe um modo por produto. O padrão é **1 consulta grátis por CPF** (a consulta vale 30 dias para ser usada); o outro modo é **7 dias de acesso**. O prazo conta da ativação do portal. Plano LSX 207. A consulta de teste é custeada pela LSX, sem custo para a MobiMedical.

> [!PENDENTE]
> **Pessoa adicional (R$ 19,00) no Familiar.** Os planos Familiar + 1 e + 2 existem, mas duas chaves estão **desligadas**: `eva.patient_plan_family_extra` (o portal vende) e `eva.patient_plan_family_extra_lsx` (a LSX recebe a 4ª e a 5ª pessoa). O plano 206 da LSX aceita só 2 dependentes hoje. Ligar as duas **juntas**, e só depois de a LSX confirmar por escrito; senão o cliente paga R$ 19 por alguém que não consegue usar. Até lá, família com mais de 3 pessoas vai para um consultor.

> [!PENDENTE]
> Se o plano **Duplo** continua na tabela: ele está ativo e a IA oferece, mas o guia da franquia só cita Individual e Familiar.

## Planos para empresas (por vida)

"Vida" é cada pessoa coberta. Até 4 vidas a IA vende e o pagamento é PIX pré-pago; **a partir de 5 vidas a venda é sempre de um consultor** e o pagamento é por fatura mensal (pós-pago).

| Vidas         | Valor por vida/mês | Exemplo                 | Como paga                | Quem vende           |
| ------------- | ------------------ | ----------------------- | ------------------------ | -------------------- |
| 1 a 4         | R$ 39,90           | 4 vidas = R$ 159,60     | PIX pré-pago no portal   | EVA (IA)             |
| 5 a 25        | R$ 24,90           | 10 vidas = R$ 249,00    | fatura mensal (pós-pago) | Consultor (franquia) |
| 26 a 50       | R$ 21,90           | 30 vidas = R$ 657,00    | fatura mensal            | Consultor            |
| 51 a 500      | R$ 19,90           | 100 vidas = R$ 1.990,00 | fatura mensal            | Consultor            |
| 501 a 1.000   | R$ 12,90           |                         | fatura mensal            | Consultor            |
| mais de 1.000 | R$ 9,90            |                         | fatura mensal            | Consultor            |

- Empresa pré-paga com 5 vidas ou mais é **recusada** pelo sistema: não existe PIX para as faixas por volume.
- No pós-pago, um representante da empresa dá **uma única vez** o **aceite de faturamento** no portal. Sem esse aceite, nenhuma fatura é cobrada e o plano não ativa (trava no banco).
- A 1ª fatura é proporcional aos dias e vence no **5º dia útil do mês seguinte**; depois, uma por mês, sempre no 5º dia útil.

## Fidelidade de 12 meses

- Conta da **ativação**: primeiro pagamento confirmado (pré-pago) ou primeiro aceite de faturamento (pós-pago).
- Depois dos 12 meses, continua **mês a mês, sem nova fidelidade**.
- Mensalidade não paga: a cliente fica **inadimplente** por **10 dias** (a carência, que a Diretoria pode mudar de 0 a 60 dias). Depois disso vira **suspenso**: o acesso na LSX é cortado até pagar, e a fidelidade **continua contando**.
- Só tem fidelidade quem aceitou os Termos de Uso (versão `portal-paciente-termos-v3`, de 26/10/2026).

## Multa de cancelamento: 30% do que falta

```
multa = 30% × mensalidade × meses que faltam para completar 12
```

O mês em curso conta como **usado**. Exemplo dos Termos: plano de R$ 39,90 cancelado no 5º mês → faltam 7 → 30% × 39,90 × 7 = **R$ 83,79**.

- O portal mostra o valor exato antes de confirmar, e o banco recalcula na confirmação (RPC `eva_patient_plan_cancellation_quote`).
- A multa vira um PIX na aba Financeiro, com vencimento em **5 dias úteis**.
- **Sem multa** quando: a fidelidade acabou; a falha foi nossa; ou é desistência de pessoa física em até 7 dias.
- Multa **não gera comissão nem participação** da franquia.

> [!PENDENTE]
> **Cobrança da multa não paga.** Regra decidida em 22/10/2026: até 3 remarcações automáticas do mesmo PIX (5 dias úteis cada), depois vai para o financeiro cobrar à mão. A chave `eva.contract_fine_collection_retries` está **desligada**; desligada, a multa vencida vai direto para o financeiro. Ligar é decisão do dono.

## Arrependimento: 7 dias

Pessoa física pode desistir **em até 7 dias da ativação**, sem multa (art. 49 do Código de Defesa do Consumidor). O acesso termina na hora e a diretoria recebe a pendência **"reembolso de desistência"**; a devolução é feita à mão pelo financeiro, no Asaas.

> [!PENDENTE]
> O dono preferia não oferecer a desistência (o cliente já faz a consulta grátis antes). Mas o art. 49 vale para venda pela internet e WhatsApp e não pode ser afastado por contrato. Por isso a chave `eva.patient_plan_withdrawal_period` está **ligada** e só deve ser desligada depois do parecer do advogado **e** de uma nova versão dos Termos. Também falta definir o **prazo de devolução** do dinheiro. Parecer técnico: [arrependimento de 7 dias](../empresa/parecer-arrependimento-7-dias.md).

## Cancelamento

- O paciente cancela **sozinho no portal** (aba Financeiro), vê a multa e confirma.
- Cancelando pelo portal, o acesso (inclusive dos dependentes) **segue até o fim do ciclo já pago**. Só termina na hora quando a Diretoria cancela com corte imediato (decisão do dono, 26/10) ou na desistência de 7 dias; aí a LSX inativa. No pós-pago de empresa, as vidas seguem até o fim do mês em curso.
- A assinatura é apagada no Asaas por um robô, com novas tentativas; se falhar 10 vezes, vira pendência da diretoria.
- Não há devolução do ciclo pago (exceto nos 7 dias).

## Estados do paciente

| Estado       | Significa                                                            | Tem PA?                                  |
| ------------ | -------------------------------------------------------------------- | ---------------------------------------- |
| DEGUSTAÇÃO   | teste grátis (padrão 1 consulta; ou 7 dias, se a Diretoria escolher) | só o teste                               |
| PAGANTE      | plano ativo e em dia                                                 | **sim, ilimitado** até o fim da validade |
| CORTESIA     | plano dado pela Diretoria                                            | sim, enquanto durar                      |
| INADIMPLENTE | fatura vencida, dentro da carência de 10 dias                        | sim, até a carência acabar               |
| SUSPENSO     | fatura vencida há mais de 10 dias                                    | não                                      |
| CANCELADO    | cancelou o plano pago; não recebe nada até nova decisão do dono      | não                                      |
| OPORTUNIDADE | degustação ou cortesia que acabou sem pagamento                      | não                                      |

O status é calculado pelo sistema. Veja [Status do cliente](../empresa/status-do-cliente.md), que é a regra completa.

## Quanto custa a LSX (o nosso custo)

A MobiMedical paga a LSX **por vida ativa**, com **mínimo de R$ 3.500 por mês**. A tabela do contrato (`docs/eden/specs/lsx-telemedicina-commercial-legal-financial-20260819.yaml`) desce com o volume:

| Vidas ativas    | Custo por vida/mês |
| --------------- | ------------------ |
| 500 a 999       | R$ 6,90            |
| 1.000 a 2.999   | R$ 5,90            |
| 3.000 a 5.999   | R$ 5,49            |
| 6.000 a 8.999   | R$ 4,90            |
| 9.000 a 11.999  | R$ 4,49            |
| 12.000 a 14.999 | R$ 3,90            |
| 15.000 a 17.999 | R$ 3,49            |
| 18.000 a 20.999 | R$ 2,90            |
| 21.000 a 23.999 | R$ 2,49            |
| 24.000 a 26.999 | R$ 1,90            |
| 27.000 a 29.999 | R$ 1,49            |
| acima de 30.000 | R$ 0,90            |

Para calcular a participação das franquias, a EVA usa hoje a **referência fixa de R$ 6,90 por vida** (decisão de 15/10/2026, válida abaixo de 500 vidas). A diferença entre o mínimo de R$ 3.500 e o custo real por vida é custo da MobiMedical, não da franquia.

> [!PENDENTE]
> Como a LSX aplica a tabela: **todas as vidas** pelo preço da faixa atingida, ou **progressivo** por faixa? E o que vale exatamente com 30.000 vidas (o contrato pula de 29.999 para "acima de 30.000")? A resposta muda a margem e precisa vir por escrito da LSX. Quando o volume passar de 500 vidas, a referência de R$ 6,90 da participação precisa ser refeita.

## Reajuste

Pelos Termos, o valor pode ser reajustado **a cada 12 meses, com aviso de 30 dias**. O sistema não reajusta sozinho.

> [!PENDENTE]
> Índice de reajuste (IPCA, IGP-M ou outro) e como aplicar em contratos já ativos.

## Cortesia para a equipe

Todo colaborador e vendedor (da EVA e das franquias, CLT ou MEI) pode ganhar o plano **como cortesia**: só o titular, sem dependentes, sem receita, comissão ou participação (decisão de 17/10/2026). Quem concede e revoga é a diretoria, no cartão **"Cortesia — equipe interna"** do CRM, na empresa MobiMedical.

## App no celular

O paciente também terá um aplicativo (cadastro, PIX e pronto atendimento no celular). O código está pronto, mas **sem deploy e desligado**. Veja [App MobiMedical](app-mobimedical.md).

## Onde mudar um preço

1. **Produtos → MobiMedical (planos)**: criar o plano novo pausado, com motivo.
2. Ativar com uma versão e um motivo; **o dono aprova a oferta** (`eva_finance_approve_patient_plan_offer`).
3. Vincular ao portal do paciente (cada oferta tem um só plano vinculado).
4. Só depois disso a IA e o portal passam a usar o preço novo.
