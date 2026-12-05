# Produtos e preços

[← Índice](README.md) · Anterior: [Visão geral](visao-geral.md) · Próximo: [Regras comerciais](regras-comerciais.md)

Fonte dos valores: catálogo do portal do paciente (`src/lib/eva/mobimedical-patient-catalog-plans.ts`), pré-montagem do vendedor (`src/lib/eva/seller-sale.ts`) e o contexto de preços que a IA recebe do banco financeiro. Os preços são cadastrados na tela **Produtos → Planos MobiMedical** (`/produtos/mobimedical/planos`); o código só confere.

## Telemedicina MobiMedical — pessoa física

| Plano          | Para quem           | Valor mensal | Plano na LSX |
| -------------- | ------------------- | ------------ | ------------ |
| **Individual** | só o titular        | R$ 39,90     | 203          |
| **Duplo**      | titular + 1 pessoa  | R$ 59,90     | 204          |
| **Familiar**   | titular + 2 pessoas | R$ 89,90     | 206          |

- Pagamento: **PIX mensal, dentro do portal**. Fidelidade de 12 meses ([Regras comerciais](regras-comerciais.md)).
- Família com **mais de 3 pessoas**: Familiar + adicional por pessoa (R$ 19,00 por pessoa extra na regra de negócio). **O portal não vende isso sozinho:** a IA transfere para um consultor.
- Degustação: a Diretoria escolhe um modo por produto. O padrão é **1 consulta grátis por CPF** (plano LSX 207, a consulta vale 30 dias para ser usada); o outro modo é **7 dias de acesso** contados da ativação do portal. Chave `eva.clinic_trial`, ligada na MobiMedical. Detalhes em [Status do cliente](status-do-cliente.md).

> O plano **Duplo (R$ 59,90)** está ativo no catálogo e a IA o oferece, mas o guia de treinamento da franquia só lista Individual e Familiar. Manter ou não: a confirmar com o dono.

## Telemedicina MobiMedical — empresa (por vida)

"Vida" é cada pessoa coberta pelo plano da empresa.

| Vidas         | Valor por vida / mês | Total (exemplo)         | Como paga                                                  | Quem vende                 |
| ------------- | -------------------- | ----------------------- | ---------------------------------------------------------- | -------------------------- |
| 1             | R$ 39,90             | R$ 39,90                | PIX (pré-pago) no portal                                   | Eva (IA)                   |
| 2             | R$ 39,90             | R$ 79,80                | PIX (pré-pago) no portal                                   | Eva (IA)                   |
| 3             | R$ 39,90             | R$ 119,70               | PIX (pré-pago) no portal                                   | Eva (IA)                   |
| 4             | R$ 39,90             | R$ 159,60               | PIX (pré-pago) no portal                                   | Eva (IA)                   |
| 5 a 25        | R$ 24,90             | 10 vidas = R$ 249,00    | **Só fatura mensal (pós-pago)**, com aceite de faturamento | Vendedor humano (franquia) |
| 26 a 50       | R$ 21,90             | 30 vidas = R$ 657,00    | fatura mensal (pós-pago)                                   | Vendedor humano            |
| 51 a 500      | R$ 19,90             | 100 vidas = R$ 1.990,00 | fatura mensal (pós-pago)                                   | Vendedor humano            |
| 501 a 1.000   | R$ 12,90             |                         | fatura mensal (pós-pago)                                   | Vendedor humano            |
| mais de 1.000 | R$ 9,90              |                         | fatura mensal (pós-pago)                                   | Vendedor humano            |

- Os planos **Empresa 1 a 4 vidas** são ofertas próprias do catálogo (R$ 39,90 / 79,80 / 119,70 / 159,60), vinculadas ao plano LSX 203. Elas precisam existir e estar **ativas e vinculadas ao portal** na tela de Planos; se faltarem, o vendedor vê "Preço deste plano ainda não cadastrado".
- **A partir de 5 vidas** a venda é sempre de um vendedor humano, e o pagamento é só por fatura mensal. Fluxo pós-pago em [Fluxos](fluxos.md).
- **Empresa pré-paga com 5 vidas ou mais é recusada** pelo sistema: não existe cobrança PIX para as faixas por volume.
- O vendedor **não digita preço**: o sistema calcula e o servidor confere de novo ao salvar.

## NR-1 (riscos psicossociais) — "em breve"

Existem ofertas antigas no catálogo (NR-1 Saúde Mental R$ 29,90 por vida; P.A. + NR-1 R$ 49,90 por vida), mas **não há produto NR-1 na Eva, nem entrega, nem venda pelo portal**. O campo "NR-1" na proposta do vendedor aparece desabilitado como "Em breve". Interesse de cliente: anotar nas observações do lead. Lançar NR-1 é um projeto próprio (preço por vida, faixas, combo e entrega).

## O que o cliente recebe

| Item                                  | Como funciona                                                                                                                                                                                                                                          |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Acesso à clínica (LSX)**            | Depois do pagamento confirmado (ou do aceite de faturamento, no pós-pago), a Eva ativa o paciente na plataforma clínica da LSX, que opera consulta, prontuário e agenda.                                                                               |
| **Pronto Atendimento (PA) por vídeo** | Consulta por vídeo a qualquer hora, iniciada pelo portal do paciente. A Eva libera o PA para quem está **PAGANTE**, em **cortesia** ou em **degustação** ativa. No plano pago o PA é **ilimitado** (sem limite de uso) até o fim da validade do plano. |
| **Dependentes**                       | O titular inclui os dependentes (pelo CPF de cada um) até o número de vidas do plano. Dependente tem acesso próprio ao portal, mas não vê o Financeiro do titular.                                                                                     |
| **Empresa pós-paga**                  | O responsável cadastra as vidas (CPFs) no portal, até o número contratado. Cada pessoa é uma vida; remover uma vida corta o acesso na hora.                                                                                                            |
| **Quem atende**                       | Profissionais de saúde habilitados, pela plataforma da LSX. Telemedicina **não substitui urgência e emergência** (SAMU 192).                                                                                                                           |
| **Nunca prometer**                    | Atestado, receita, exame ou especialidade específica. Não é plano de saúde nem seguro.                                                                                                                                                                 |

Estados do paciente na Eva: **DEGUSTAÇÃO** (teste grátis), **PAGANTE** (plano ativo), **INADIMPLENTE** (fatura vencida, dentro da carência de 10 dias), **SUSPENSO / CANCELADO**. Só PAGANTE tem PA.

## Cortesia para a equipe interna

Todo colaborador e vendedor (da Eva e das franquias, CLT ou MEI) pode ganhar o plano de telemedicina **como cortesia** ("Cortesia — equipe interna", migration `20261019210000`). Quem concede e revoga é a **diretoria, no EVA Flow, na empresa MobiMedical**, pelo cartão "Cortesia — equipe interna" no CRM (há um botão para conceder a todos que estiverem prontos e ações por pessoa). A cortesia vale **só para o titular, sem dependentes**, e não gera receita, comissão nem participação (decisão do dono, 17/10/2026). Passo a passo em [Operação diária](operacao-diaria.md).

## Reajuste

Pelos Termos de Uso, o valor pode ser reajustado **a cada 12 meses, com aviso de 30 dias**. Índice de reajuste: a confirmar com o dono.

## Onde mudar um preço

1. **Produtos → Planos MobiMedical** no CRM: criar o plano novo (nome, preço, mensal, motivo) como pausado → ativar com uma versão e um motivo → **vincular ao portal do paciente** (cada oferta só pode ter um plano vinculado).
2. O valor **só vale para a IA e para o portal depois de ativo e vinculado**. Preço escrito à mão no prompt de um agente antigo (ex.: "Familiar R$ 99") é erro e deve ser removido do prompt.
3. Mudança de preço em contrato já ativo segue a regra de reajuste; o sistema não reajusta sozinho (como será feito: a confirmar com o dono).
