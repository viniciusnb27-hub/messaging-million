---
titulo: Dinheiro e comissões
resumo: Comissão MEI e CLT, participação de 30% das franquias, contas feitas e o que está pausado.
icone: coins
---

# Dinheiro e comissões

Regras definidas pelo dono entre 16 e 18/10/2026 e implementadas no release `eva_franquia_vendas_20261018`. **A EVA só calcula e mostra.** Ela não paga ninguém e não lança nada sozinha: quem paga o vendedor é a franquia; quem paga a franquia é a Yatta, fora do sistema.

```mermaid
flowchart TD
  C([Cliente paga a mensalidade]) --> Y[EVA / Yatta / MobiMedical]
  Y -- "30% do que sobra" --> F[Franquia]
  F -- "comissão, dos 30%" --> V([Vendedor MEI ou CLT])
```

## Comissão do vendedor MEI

> [!DICA]
> Regra de bolso: **uma mensalidade do plano vendido, paga em 3 parcelas mensais**, só em venda paga.

1. Comissão = 1 mensalidade do plano vendido.
2. Dividida em **3 parcelas iguais**, a partir do mês do **primeiro pagamento** do cliente.
3. **Só conta venda paga.** Proposta enviada ou aceita sem pagamento não gera nada. No pós-pago, conta quando a 1ª fatura é paga.
4. MEI **não tem meta**.

| Venda                         | Mensalidade | Parcelas                 |
| ----------------------------- | ----------- | ------------------------ |
| Individual                    | R$ 39,90    | 3 × R$ 13,30             |
| Familiar                      | R$ 89,90    | R$ 29,97 + 29,97 + 29,96 |
| Empresa 10 vidas (10 × 24,90) | R$ 249,00   | 3 × R$ 83,00             |
| Empresa 30 vidas (30 × 21,90) | R$ 657,00   | 3 × R$ 219,00            |

**Plano anual pago à vista:** a comissão sai de uma vez, no valor de uma mensalidade (anual ÷ 12).

## Cliente que cancela nos 3 primeiros meses

A EVA cancela as parcelas que vencem **no mês do cancelamento e nos seguintes**. Parcelas de meses anteriores ficam.

| Plano de R$ 150, 1º pagamento em outubro. Cancela em… | Parcelas que valem | Comissão final |
| ----------------------------------------------------- | ------------------ | -------------- |
| outubro (ex.: desistiu em 7 dias)                     | nenhuma            | R$ 0,00        |
| novembro                                              | out                | R$ 50,00       |
| dezembro                                              | out, nov           | R$ 100,00      |
| janeiro ou depois                                     | as 3               | R$ 150,00      |

## Vendedor CLT: só acima da meta

- Mesma regra (1 mensalidade), mas **só sobre o valor vendido que passar da meta do mês**.
- A meta é definida pela franqueada em **/franquia → Equipe**.
- Conta o valor das vendas **pagas**, na ordem em que foram pagas. A venda que cruza a meta gera comissão só na parte que passou.
- **CLT sem meta = comissão zero**, com aviso na tela. Vendedor sem tipo (nem MEI nem CLT) também fica em zero.

| Meta R$ 5.000. Venda (ordem de pagamento) | Valor    | Acumulado | Comissão gerada |
| ----------------------------------------- | -------- | --------- | --------------- |
| 1ª                                        | R$ 3.990 | R$ 3.990  | R$ 0            |
| 2ª                                        | R$ 5.990 | R$ 9.980  | R$ 4.980        |
| 3ª                                        | R$ 3.990 | R$ 13.970 | R$ 3.990        |

O excedente do CLT sai em **3 parcelas**, como o MEI, e a **Diretoria aprova cada ordem** (decisão do dono).

## Participação da franquia: 30% do que sobra

Calculada **todo mês, sobre cada pagamento recebido**:

```
participação = 30% × (recebido − imposto − custo LSX)
imposto   = 15,5% do recebido
custo LSX = R$ 6,90 × número de vidas × meses que o pagamento cobre
```

- **15,5%** é a referência do Simples Nacional, Anexo V, 1ª faixa, Fator R abaixo de 28% (aprovada em 16/10/2026).
- **R$ 6,90 por vida** é a referência abaixo de 500 vidas (decisão de 15/10/2026). Tabela completa da LSX: [MobiMedical](mobimedical.md).
- As duas referências são cadastradas pela diretoria em **Empresa → Revendas** (cartões "Imposto de referência" e "Referência LSX por vida"). Sem elas, a tela diz que a participação está bloqueada.
- A conta é **congelada no primeiro lançamento** de cada pagamento: mudar a referência depois não muda o passado.
- **Plano anual** (decisão do dono, 26/10): o PIX anual cobre 12 meses, então desconta **12 meses** de LSX; mensalidade, pós-pago e upgrade descontam 1 mês (migration `20261026751000`).
- Multa de cancelamento não entra na base.
- O contrato modelo da franquia é `mobimedical_revenda_20261004` (30% = `external_share_bps 3000` no banco).

| Exemplo: Individual, 1 vida | Conta          | Valor               |
| --------------------------- | -------------- | ------------------- |
| Recebido                    |                | R$ 39,90            |
| (−) Imposto                 | 15,5% de 39,90 | R$ 6,18             |
| (−) Custo LSX               | 1 × 6,90       | R$ 6,90             |
| Sobra                       |                | R$ 26,82            |
| **Participação (30%)**      |                | **R$ 8,04 por mês** |

| Exemplo: empresa, 10 vidas | Conta           | Valor                |
| -------------------------- | --------------- | -------------------- |
| Recebido                   | 10 × 24,90      | R$ 249,00            |
| (−) Imposto                | 15,5% de 249,00 | R$ 38,60             |
| (−) Custo LSX              | 10 × 6,90       | R$ 69,00             |
| Sobra                      |                 | R$ 141,41            |
| **Participação (30%)**     |                 | **R$ 42,42 por mês** |

| Exemplo: Individual anual, 1 vida | Conta               | Valor                      |
| --------------------------------- | ------------------- | -------------------------- |
| Recebido (PIX anual)              | 12 × 39,90 × 0,8    | R$ 383,04                  |
| (−) Imposto                       | 15,5% de 383,04     | R$ 59,37                   |
| (−) Custo LSX                     | 1 × 6,90 × 12 meses | R$ 82,80                   |
| Sobra                             |                     | R$ 240,87                  |
| **Participação (30%)**            |                     | **R$ 72,26 pelo ano todo** |

## O caixa da franquia nos primeiros meses

A franquia paga ao vendedor **uma mensalidade inteira em 3 meses**, mas recebe só **30% do lucro de cada mês**. Ela fica no vermelho nos 3 primeiros meses e passa a ganhar do 4º em diante.

| Individual (R$ 39,90) | Franquia recebe | Paga ao MEI | Saldo          |
| --------------------- | --------------- | ----------- | -------------- |
| Meses 1 a 3           | R$ 8,04         | R$ 13,30    | − R$ 5,26      |
| Mês 4 em diante       | R$ 8,04         | —           | + R$ 8,04      |
| **Em 12 meses**       | R$ 96,54        | R$ 39,90    | **+ R$ 56,64** |

> [!DICA]
> Franquia que vende muito no começo precisa de fôlego de caixa. Use este quadro para conversar com franqueados novos.

## O repasse está pausado

A EVA mostra a **prévia** e o extrato por pagamento (/franquia → Financeiro) com o selo **"Repasse pausado"**. Crédito em carteira, fechamento do mês e repasse ficam travados (migration `20261015065849`) até a conciliação da nota fiscal da MobiMedical e do custo real da LSX. Até lá, franquias e vendedores são pagos **fora da EVA**, com base nas telas.

> [!PENDENTE]
> Liberar o repasse automático. Antes: conciliar a nota fiscal da MobiMedical e a fatura real da LSX.

> [!PENDENTE]
> **Dia do pagamento** da comissão ao vendedor e da participação à franquia.

> [!PENDENTE]
> **Parcela já paga e depois cancelada:** o sistema só cancela parcelas futuras. Se a franquia já pagou a parcela do mês e o cliente cancela, quem arca?

## Onde cada um vê o dinheiro

| Quem       | Onde                               | O que mostra                                                                 |
| ---------- | ---------------------------------- | ---------------------------------------------------------------------------- |
| Vendedor   | **Minhas vendas**                  | Propostas, vendas pagas, comissão do mês, parcelas futuras e canceladas      |
| Franqueada | **/franquia → Comissão**           | Quanto deve a cada vendedor, total do mês, próximos meses                    |
| Franqueada | **/franquia → Equipe**             | Vendedores, tipo (CLT/MEI), meta do CLT                                      |
| Franqueada | **/franquia → Financeiro**         | Extrato dos 30% por pagamento, "Repasse pausado"                             |
| Diretoria  | **Empresa → Revendas**             | Revendas, vendedores, liberar/suspender vendas, referências de imposto e LSX |
| Diretoria  | **Empresa → BI executivo**         | Resultado consolidado da EVA e das revendas                                  |
| Diretoria  | **Financeiro → Gestão financeira** | Resultado, caixa previsto e compromissos                                     |

## Franquias e revendas

- Uma **franquia** (na tela de gestão, "revenda") é uma unidade de negócio externa que vende a marca com equipe própria. Hoje existe uma: **Franquia — Juliana** (Curitiba), com vendedores MEI.
- A diretoria **libera ou suspende** a venda de cada revenda em **Empresa → Revendas**. Se a unidade não estiver "Liberada para vender", a venda de lead da fila dela é **recusada**.
- A venda carimba a origem no contrato (gatilho `eva_revenda_capture_contract_origin`), então o BI sabe de que franquia veio cada cliente.

```mermaid
flowchart TD
  A[Dono cria o usuário em Usuários] --> B{Franquia nova?}
  B -- sim --> C[Empresa → Revendas → Nova revenda]
  C --> D[Vendedor entra como CLT ou MEI]
  B -- não --> D
  D --> E[Franqueada define meta do CLT]
  E --> F[Academy: Guia do Vendedor]
  F --> G[Diretoria libera para vender]
  G --> H([Leads da IA caem no rodízio])
```
