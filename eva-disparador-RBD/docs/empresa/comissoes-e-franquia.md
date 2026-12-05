# Comissões e franquia

[← Índice](README.md) · Anterior: [Regras comerciais](regras-comerciais.md) · Próximo: [Fluxos](fluxos.md)

Regras definidas pelo dono (16 a 18/10/2026) e implementadas no release `eva_franquia_vendas_20261018`. **Hoje a Eva só calcula e mostra:** ela não paga ninguém e não lança nada sozinha. Quem paga o vendedor é a franquia; quem paga a franquia é a Yatta, fora do sistema. O pagamento pela Eva é regra futura (§8.1) e ainda não está no ar.

## 1. O desenho geral

```mermaid
flowchart TB
  C[Cliente paga a mensalidade] --> Y[Eva / Yatta / MobiMedical]
  Y -- "30% do que sobra (participação)" --> F[Franquia]
  F -- "comissão, do bolso dos 30%" --> V[Vendedor MEI ou CLT]
```

## 2. Comissão do vendedor MEI

> **Uma mensalidade do plano vendido, paga em 3 parcelas mensais.**

1. Comissão = valor mensal do plano vendido (uma mensalidade).
2. Dividida em **3 parcelas iguais**, uma por mês, começando **no mês do primeiro pagamento do cliente**.
3. **Só conta venda paga.** Proposta enviada ou aceita sem pagamento não gera comissão. No pós-pago, conta quando a **primeira fatura for paga** (a comissão de empresa chega mais tarde que a de PIX).
4. MEI **não tem meta**: recebe em toda venda paga.

| Exemplo                       | Mensalidade | Parcelas                 |
| ----------------------------- | ----------- | ------------------------ |
| Individual                    | R$ 39,90    | 3 × R$ 13,30             |
| Familiar                      | R$ 89,90    | R$ 29,97 + 29,97 + 29,96 |
| Empresa 10 vidas (10 × 24,90) | R$ 249,00   | 3 × R$ 83,00             |
| Empresa 30 vidas (30 × 21,90) | R$ 657,00   | 3 × R$ 219,00            |

Três vendas pagas no mesmo mês (Individual + Duplo + empresa de 10 vidas = R$ 348,80 de mensalidades) geram **R$ 116,27 por mês durante 3 meses**.

## 3. Plano anual pago à vista

Comissão **não é parcelada**: sai de uma vez. O valor continua sendo **uma mensalidade** (valor anual ÷ 12). Exemplo: cliente paga R$ 1.200 pelo ano → mensalidade equivalente R$ 100 → comissão única de R$ 100.

## 4. Cliente que cancela

> **Cancelamento nos primeiros 3 meses cancela as parcelas que ainda faltam.**

A Eva cancela as parcelas que vencem **no mês do cancelamento e nos seguintes**; parcelas de meses anteriores ficam como estão.

| Plano de R$ 150, 1º pagamento em outubro. Cancela em… | Parcelas que valem | Comissão final |
| ----------------------------------------------------- | ------------------ | -------------- |
| outubro (ex.: desistiu em 7 dias)                     | nenhuma            | R$ 0,00        |
| novembro                                              | out                | R$ 50,00       |
| dezembro                                              | out, nov           | R$ 100,00      |
| janeiro ou depois                                     | as 3               | R$ 150,00      |

Passou de 3 meses, a comissão está garantida. **Multa de cancelamento não gera comissão.**

## 5. Vendedor CLT: só acima da meta

- Mesma regra (1 mensalidade), mas **só sobre o valor vendido que passar da meta do mês**.
- A **meta do mês** de cada CLT é definida pela franqueada em **/franquia → Equipe**.
- Conta o valor das vendas **pagas**, na ordem em que foram pagas. A venda que "cruza" a meta gera comissão só na parte que passou.
- **CLT sem meta no mês = comissão zero**, com aviso na tela. Vendedor **sem tipo definido** (nem MEI nem CLT) também fica em zero, com aviso.

| Meta R$ 5.000. Venda (ordem de pagamento) | Valor    | Acumulado | Comissão gerada |
| ----------------------------------------- | -------- | --------- | --------------- |
| 1ª                                        | R$ 3.990 | R$ 3.990  | R$ 0            |
| 2ª                                        | R$ 5.990 | R$ 9.980  | R$ 4.980        |
| 3ª                                        | R$ 3.990 | R$ 13.970 | R$ 3.990        |

O excedente do CLT sai em **3 parcelas**, como o MEI, e a **Diretoria aprova cada ordem** (decisão do dono).

## 6. Participação da franquia: 30% do que sobra

Calculada **todo mês, sobre cada pagamento recebido**:

```
participação = 30% × ( recebido − imposto − custo LSX )
imposto   = 15,5% do recebido   (Simples Nacional, Anexo V, 1ª faixa, Fator R abaixo de 28%; referência aprovada pelo dono em 16/10/2026)
custo LSX = R$ 6,90 por vida × número de vidas × meses cobertos   (referência abaixo de 500 vidas; decisão do dono em 15/10/2026)
```

- **Meses cobertos** (decisão do dono, 26/10): o PIX do plano anual cobre 12 meses e desconta **12 meses** de LSX; mensalidade, pós-pago e upgrade descontam 1 mês. Exemplo, Individual anual de 1 vida: 30% × (383,04 − 59,37 − 82,80) = **R$ 72,26** pelo ano (antes, com 1 mês, saía R$ 95,03).

- As vidas vêm do contrato ou da proposta aceita; se faltarem, a Eva usa as vidas do plano vendido. Sem nenhuma das três, a linha fica "Sem nº de vidas" e não entra na prévia.
- A LSX tem um **mínimo mensal de R$ 3.500**. A diferença entre o mínimo e o custo real por vida é **custo da MobiMedical** e não sai dos 30% da franquia.
- Os dois valores de referência precisam estar **cadastrados pela diretoria no EVA Flow** em **Gestão → Revendas** (cartões "Imposto de referência" e "Referência LSX por vida"). Sem eles, a tela diz que "a participação fica bloqueada".
- A fórmula é **congelada no primeiro lançamento** de cada pagamento: mudar a referência depois não muda o passado.
- Multa de cancelamento **não entra** na base.

**Exemplo 1 — Individual (R$ 39,90), 1 vida**

| Item                   | Conta          | Valor             |
| ---------------------- | -------------- | ----------------- |
| Recebido               |                | R$ 39,90          |
| (−) Imposto            | 15,5% de 39,90 | R$ 6,18           |
| (−) Custo LSX          | 1 × R$ 6,90    | R$ 6,90           |
| Sobra                  |                | R$ 26,82          |
| **Participação (30%)** |                | **R$ 8,04 / mês** |

**Exemplo 2 — empresa com 10 vidas (R$ 249,00)**

| Item                   | Conta           | Valor              |
| ---------------------- | --------------- | ------------------ |
| Recebido               | 10 × R$ 24,90   | R$ 249,00          |
| (−) Imposto            | 15,5% de 249,00 | R$ 38,60           |
| (−) Custo LSX          | 10 × R$ 6,90    | R$ 69,00           |
| Sobra                  |                 | R$ 141,41          |
| **Participação (30%)** |                 | **R$ 42,42 / mês** |

(Valores arredondados ao centavo; a conta é feita sem arredondar no meio.)

## 7. O caixa da franquia nos 3 primeiros meses

A franquia paga **uma mensalidade inteira** ao vendedor (em 3 meses) e recebe **só 30% do lucro de cada mês**. Por isso ela paga mais do que recebe nos 3 primeiros meses e passa a ganhar do 4º em diante.

| Individual (R$ 39,90) | Franquia recebe | Paga ao MEI | Saldo          |
| --------------------- | --------------- | ----------- | -------------- |
| Meses 1 a 3           | R$ 8,04         | R$ 13,30    | − R$ 5,26      |
| Mês 4 em diante       | R$ 8,04         | —           | + R$ 8,04      |
| **Em 12 meses**       | R$ 96,54        | R$ 39,90    | **+ R$ 56,64** |

| Empresa 10 vidas (R$ 249) | Franquia recebe | Paga ao MEI | Saldo           |
| ------------------------- | --------------- | ----------- | --------------- |
| Meses 1 a 3               | R$ 42,42        | R$ 83,00    | − R$ 40,58      |
| Mês 4 em diante           | R$ 42,42        | —           | + R$ 42,42      |
| **Em 12 meses**           | R$ 509,06       | R$ 249,00   | **+ R$ 260,06** |

A venda se paga ao longo da fidelidade, mas o dinheiro sai rápido e entra devagar: franquia que vende muito no começo precisa de fôlego de caixa.

## 8. Repasse está pausado

- A Eva mostra **prévia** da participação e o extrato por pagamento (/franquia → Financeiro) com o selo **"Repasse pausado"**.
- Crédito em carteira, fechamento do mês e repasse ficam **travados** (migration `20261015065849`) até a conciliação da **nota fiscal da MobiMedical** e do **custo real da LSX**. Liberar é decisão do dono.
- Até lá, o pagamento da franquia e dos vendedores é feito **fora da Eva**, com base nas telas.

### 8.1 Regra futura: pagamento pela conta Paglog (flag `eva.bank_payouts`, desligada)

Decisões do dono. **Nada disto está no ar:** só vale quando a flag for ligada, e até lá vale o que está acima.

- **Pagamento pela Yatta.** A Yatta paga o vendedor e desconta da franquia em tempo real. Por enquanto a Yatta adianta o valor sem limite.
- **Comissão cancelada.** Quem recebeu uma comissão que foi cancelada perde o que recebeu. O valor entra na hora no saldo do vendedor, como negativo, com a venda cancelada à vista, e é abatido das próximas comissões dele. Se o pagamento ainda estava em envio e falhar, o valor sai do saldo.
- **Aprovação.** Qualquer pessoa da Diretoria aprova o pagamento.
- **Conta.** A conta Paglog é obrigatória, com chave Pix cadastrada.
- **CLT.** A comissão de CLT fica fora da folha por enquanto.
- **Desconto da franquia.** Usa os valores de referência de LSX e de nota (imposto) já cadastrados pela diretoria (§6).
- **Controle do saldo (06/11/2026).** Quem controla o saldo é a Eva. O vendedor vê o saldo a liberar em três caixinhas (este mês, próximo mês e terceiro mês) e o saldo liberado para saque.
- **Liberação (06/11/2026).** Depois que o pagamento entra na conta, a Eva confere o gatilho do tipo de contratação. Liberar é uma transferência interna da conta do negócio para a conta Paglog do vendedor.
- **Nascimento da comissão (06/11/2026).** No primeiro pagamento do contrato de franquia, a Eva congela as parcelas da regra acima (MEI e PJ sem mínimo, CLT acima do gatilho, anual em 1 parcela). Cada pagamento solta a próxima parcela para a carteira, e a ordem espera a aprovação. Contrato com primeiro pagamento antes da flag não entra.
- **Split (06/11/2026).** Cada pagamento de venda de franquia registra imposto, LSX, vendedor, franquia e Yatta, somando o recebido. A parte da franquia é líquida da comissão e pode ficar negativa nos 3 primeiros meses. O split é registro: não solta a trava do §8.
- **Chave Pix.** Fica no Perfil. A home do vendedor avisa quando falta.

## 9. Onde cada um vê

| Quem                 | Onde                       | O que mostra                                                                    |
| -------------------- | -------------------------- | ------------------------------------------------------------------------------- |
| Vendedor             | **Minhas vendas**          | Propostas, vendas pagas, comissão do mês, parcelas futuras, parcelas canceladas |
| Franqueada           | **/franquia → Comissão**   | Quanto a franquia deve a cada vendedor, total do mês, cancelado, próximos meses |
| Franqueada           | **/franquia → Equipe**     | Vendedores ativos, tipo (CLT/MEI), meta do CLT, vendas pagas e recebido do mês  |
| Franqueada           | **/franquia → Financeiro** | Extrato dos 30% por pagamento, "Repasse pausado"                                |
| Diretoria (EVA Flow) | **Gestão → Revendas**      | Revendas, vendedores, liberar/suspender vendas, referências de imposto e LSX    |
| Diretoria (EVA Flow) | **Gestão → BI executivo**  | Resultado consolidado da Eva e das revendas                                     |

## 10. Pontos em aberto (a confirmar com o dono)

1. **Dia de pagamento** da comissão ao vendedor e da participação à franquia.
2. **Parcela já paga e depois cancelada**: o sistema cancela só parcelas futuras. Quem arca se a franquia já pagou?
3. **Acima de 500 vidas**: o custo LSX por vida muda (o contrato LSX vai de R$ 6,90 a R$ 0,90 por vida); as referências precisam ser refeitas.
4. **Contrato da franquia** (modelo `mobimedical_revenda_20261004`, 30% = `external_share_bps 3000`): cópia assinada e prazo, fora do sistema.

## Apêndice técnico

- Release e migration: `docs/releases/franquia-vendas-20261018.md`, `20261019130200_eva_revenda_team_leads_share_statement.sql`.
- Unidade de negócio da franquia: `private.eva_business_units` (`unit_type = franchise_external`, `commercial_model`, `external_share_bps`, `revenda_sales_ready`). Time: `commercial_teams`; fila: fila de entrada da equipe.
- Prévia de comissão do vendedor: RPC `eva_sales_preview_seller_period` e Edge Function `eva-revenda-commission-preview`.
- Participação congelada por pagamento: funções `eva_franchise_*` (PR #430); só lança com a chave `finance_posting` ligada.
