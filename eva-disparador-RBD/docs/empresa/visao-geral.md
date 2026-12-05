# Visão geral — Grupo Yatta e Eva

[← Índice](README.md) · Próximo: [Produtos e preços](produtos-e-precos.md)

## O que é o Grupo Yatta

O Grupo Yatta é um grupo de empresas de tecnologia de Curitiba (PR). A holding é a **Yatta Tecnologia** (dona do domínio `yattatecnologia.com` e do sistema Eva). As empresas e marcas do grupo:

| Empresa / marca | O que faz                                                                                                                                 | Situação em outubro/2026                                                                                  |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| **MobiMedical** | Telemedicina por assinatura (consulta médica por vídeo, pronto atendimento 24/7). MOBIMEDICAL LTDA, CNPJ 67.043.320/0001-08, Curitiba/PR. | **Produto em venda.** É quem fatura o cliente e quem assina os Termos de Uso e a Política de Privacidade. |
| **Freemobi**    | Produto de mobilidade (escopo do produto: a confirmar com o dono).                                                                        | Cadastrada como empresa na Eva; produto para depois.                                                      |
| **Mondri**      | Marca do grupo (escopo: a confirmar com o dono).                                                                                          | Sem operação na Eva hoje.                                                                                 |
| **Yatta**       | Holding e dona da tecnologia (Eva, Academy, Cofre).                                                                                       | Paga a participação das franquias; contrata fornecedores.                                                 |

> **A confirmar com o dono:** CNPJ e papel exato de Yatta, Freemobi e Mondri no faturamento. Hoje só a MobiMedical vende pela Eva.

## Produtos

| Produto                         | O que é                                                                                     | Quando                               |
| ------------------------------- | ------------------------------------------------------------------------------------------- | ------------------------------------ |
| **Telemedicina MobiMedical**    | Assinatura mensal de consulta médica por vídeo, para pessoa física e para empresas (vidas). | **Agora** (vendas desde 19/10/2026). |
| **MobiPedidos**                 | Cardápio digital para restaurantes (no CRM aparece como "Cardápio Digital").                | Depois.                              |
| **FreeMobi**                    | Produto da empresa Freemobi.                                                                | Depois.                              |
| **NR-1 (riscos psicossociais)** | Módulo de saúde mental ocupacional para empresas.                                           | "Em breve": **não vender ainda**.    |

Preços e o que o cliente recebe: [Produtos e preços](produtos-e-precos.md).

## A missão: a Eva vende sozinha, pessoas cuidam do B2B

A **Eva** é o sistema interno do grupo: CRM com WhatsApp, financeiro, gestão de franquias, Academy (treinamento), banco de leads (Cofre) e o portal do paciente. A ideia central do negócio:

1. **Todo lead passa primeiro pela Eva (a inteligência artificial).** Ela conversa no WhatsApp, explica o produto, tira dúvidas e fecha sozinha tudo o que conseguir, mandando o cliente para o portal do paciente, onde ele mesmo aceita os Termos e paga.
2. **Pessoas entram só quando a Eva não fecha:** empresa com 5 vidas ou mais (B2B), cliente que pede para falar com alguém, ou conversa que empacou. Nesses casos o lead vai, em rodízio, para a equipe de uma **franquia** (revenda) liberada para vender.
3. **O cliente paga por PIX, no portal ou pelo link de cobrança.** O vendedor monta a proposta e pode mandar a cobrança padrão pelo WhatsApp; link ou PIX montado à mão continua proibido.
4. **A Eva calcula e mostra o dinheiro, mas não paga ninguém.** Comissões de vendedor e participação da franquia são conferidas na tela e pagas fora do sistema.

O objetivo do dono é que a empresa opere sem ele: quando o faturamento passar de R$ 200 mil por mês, ele pretende tirar um ano sabático. Esta documentação existe para isso.

## Quem é quem (outubro/2026)

| Pessoa                       | Papel                                                                                                                                                                            |
| ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Ederson Junior**           | Dono, única pessoa da diretoria (EVA Flow) da MobiMedical na Eva, Encarregado de dados (DPO). Advogado, não programador.                                                         |
| **Juliana**                  | Franqueada (revenda "Franquia — Juliana", Curitiba). Recebe os leads B2B da Eva e paga os vendedores. Entra no rodízio, mas não tem tipo de comissão (ganha os 30% da franquia). |
| **Ingrid, Marcos, Angélica** | Vendedores MEI da franquia da Juliana (confirmado pelo dono em 17/10/2026).                                                                                                      |
| **Codex / Claude**           | Ferramentas de IA que escreveram a maior parte do código e desta documentação.                                                                                                   |

> Não há equipe de TI contratada. Quem assumir a TI precisa ler [Tecnologia](tecnologia.md) e [Operação diária](operacao-diaria.md).

## Os sistemas, em uma frase cada

| Sistema                    | Endereço                                      | Para quem                                                |
| -------------------------- | --------------------------------------------- | -------------------------------------------------------- |
| **CRM Eva**                | `crm.yattatecnologia.com`                     | Dono, gestores, franquias, vendedores.                   |
| **Portal do paciente**     | `paciente.yattatecnologia.com`                | Clientes (titular, dependentes, responsável da empresa). |
| **Plataforma clínica LSX** | `portal.mobimedical.com.br`                   | Onde a consulta acontece. Operada pela LSX, parceira.    |
| **Asaas**                  | painel do Asaas                               | Cobrança (PIX, boleto, cartão) e extrato.                |
| **Supabase**               | painel do Supabase                            | Banco de dados, login e funções do sistema.              |
| **GitHub**                 | `github.com/YattaTecnologiaTI/eva-disparador` | Código, releases e esta documentação.                    |

Detalhes de cada fornecedor: [Contatos e fornecedores](contatos-e-fornecedores.md). Termos: [Glossário](glossario.md).

## Como a empresa ganha dinheiro

- O cliente paga a **mensalidade** à MobiMedical (PIX, pelo portal; empresas com 5+ vidas pagam por fatura mensal).
- A MobiMedical paga a **LSX** por vida ativa (referência R$ 6,90 por vida, com mínimo mensal; ver [Financeiro](financeiro.md)).
- A Yatta paga à **franquia** 30% do que sobra depois de imposto e custo LSX ([Comissões e franquia](comissoes-e-franquia.md)).
- A **franquia** paga os vendedores do bolso dela.

```mermaid
flowchart LR
  C[Cliente] -- mensalidade --> M[MobiMedical / Yatta]
  M -- custo por vida --> L[LSX, plataforma clínica]
  M -- imposto --> G[Governo]
  M -- 30% do que sobra --> F[Franquia]
  F -- comissão --> V[Vendedor MEI ou CLT]
```
