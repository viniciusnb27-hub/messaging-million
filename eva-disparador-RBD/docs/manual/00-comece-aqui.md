---
titulo: Comece aqui
resumo: O que é a EVA, como o grupo ganha dinheiro e por onde ler este manual.
icone: compass
---

# Comece aqui

Este manual é para a **diretoria (EVA Flow)**: o Ederson (dono) e as outras pessoas da diretoria, como o Daniel e o Michael. Ele explica a EVA e todos os produtos do Grupo Yatta para que a empresa continue andando **se o dono se ausentar**. É técnico onde precisa ser, mas escrito para quem não programa.

> [!DICA]
> Use a busca no topo (atalho: tecla `/`). Ela ignora acentos: "comissao" acha "comissão". O botão **Imprimir / PDF** gera o manual inteiro, com capa e diagramas, pronto para salvar em PDF.

## A EVA em uma frase

A EVA é o **sistema interno do Grupo Yatta**: CRM com WhatsApp e inteligência artificial, financeiro, franquias e revendas, Academy (treinamento), banco de leads (Cofre), portal do paciente da MobiMedical e a base de conhecimento Éden. Tudo num lugar só, em `crm.yattatecnologia.com`.

## A ideia central do negócio

1. **Todo lead passa primeiro pela EVA (a IA).** Ela conversa no WhatsApp, explica, tira dúvidas e fecha sozinha o que conseguir.
2. **Pessoas entram só quando a IA não fecha:** empresa com 5 vidas ou mais, cliente que pede uma pessoa ou conversa que empacou. Aí o lead vai, em rodízio, para uma franquia.
3. **O cliente paga por PIX, no portal ou pelo link de cobrança.** O vendedor pode mandar a cobrança padrão pelo WhatsApp (botão "Mandar link de pagamento" no CRM). Valor e plano vêm do sistema; PIX copia e cola, QR Code e boleto avulso por WhatsApp continuam proibidos.
4. **A EVA calcula o dinheiro, mas não paga ninguém.** Comissões e participação das franquias são conferidas na tela e pagas fora do sistema.
5. **Tudo que sai da EVA nasce desligado.** WhatsApp, e-mail, cobrança, compra de número e fila só ligam quando o dono manda.

```mermaid
flowchart LR
  C([Cliente]) -- mensalidade --> M[MobiMedical / Yatta]
  M -- custo por vida --> L[LSX: plataforma clínica]
  M -- imposto --> G[Governo]
  M -- "30% do que sobra" --> F[Franquia]
  F -- comissão --> V([Vendedor MEI ou CLT])
```

## Os produtos, num relance

| Produto             | O que é                                                                            | Situação (atualizada em 04/11/2026)                   |
| ------------------- | ---------------------------------------------------------------------------------- | ----------------------------------------------------- |
| **MobiMedical**     | Telemedicina por assinatura (pronto atendimento por vídeo 24h)                     | **Em venda** desde 19/10/2026                         |
| **MobiPedidos**     | Cardápio digital e pedidos para restaurantes                                       | Planos aprovados; venda desligada                     |
| **FreeMobi**        | Produto da empresa Freemobi                                                        | Depois                                                |
| **Cruzeiro Life**   | Plano de assistência funeral da Luto Cruzeiro do Sul, rodando no GestorFlow        | Piloto; tudo desligado                                |
| **GestorFlow**      | Motor de gestão de clientes, contratos e cobrança (Celomar, Luto, vários clientes) | Multi-cliente pronto, sem deploy; clientes desligados |
| **App MobiMedical** | Aplicativo do paciente no celular, sobre o mesmo servidor do portal                | Código pronto, sem deploy; tudo desligado             |
| **Academy**         | Treinamento e certificação de vendedores                                           | Produto interno da EVA                                |

Detalhes e cartões de cada um: [Produtos](produtos.md).

## Por onde ler

| Se você precisa…                        | Leia                                                                                  |
| --------------------------------------- | ------------------------------------------------------------------------------------- |
| Entender o negócio em 15 minutos        | este capítulo → [Produtos](produtos.md) → [Jornada do cliente](jornada-do-cliente.md) |
| Responder a um cliente ou a um vendedor | [MobiMedical](mobimedical.md) → [Perguntas frequentes](perguntas-frequentes.md)       |
| Fechar o mês e pagar franquias          | [Dinheiro e comissões](dinheiro-e-comissoes.md)                                       |
| Resolver um problema agora              | [O que fazer se…](o-que-fazer-se.md)                                                  |
| Decidir algo que só o dono decidia      | [Decisões pendentes](decisoes-pendentes.md)                                           |
| Falar com quem cuida da tecnologia      | [Operação e tecnologia](operacao-e-tecnologia.md)                                     |
| Saber como uma versão chega à produção  | [Release por trens](release-por-trens.md)                                             |
| Saber o que está ligado ou desligado    | [Chaves e estado dos trens](flags-e-estado-dos-trens.md)                              |
| Entender o app do paciente no celular   | [App MobiMedical](app-mobimedical.md)                                                 |

## Os 10 minutos de todo dia

1. Abra `crm.yattatecnologia.com/readyz`: precisa responder `ok`.
2. **Sistema EVA → Visão do sistema**: agentes ativos e nenhum chip bloqueado.
3. **Comercial → Inbox**: conversas transferidas pela IA têm resposta do vendedor no mesmo dia.
4. **Financeiro → Contas**: pagamentos de ontem conciliados.
5. **Financeiro → Aprovações financeiras**: nada esperando a sua decisão.

O roteiro completo está na [Operação diária](../empresa/operacao-diaria.md) da documentação detalhada.

## Como este manual se mantém

- Cada capítulo é um arquivo em `docs/manual/` no GitHub. Mudou uma regra? Altere o arquivo e abra um PR pequeno; a tela muda na próxima versão publicada.
- Fatos vêm do código e do banco. O que ainda depende do dono aparece em caixas amarelas **"Decisão pendente do dono"** e é juntado no capítulo [Decisões pendentes](decisoes-pendentes.md).
- Segredos (senhas, chaves, tokens) nunca entram aqui: só o **nome** e **onde** eles moram.
- A [documentação detalhada](/sistema/manual?aba=documentacao) (`docs/empresa`) continua sendo a referência completa; este manual é o guia de leitura.
