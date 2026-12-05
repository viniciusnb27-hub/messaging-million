# Dono e meio do lead

[← Índice](README.md) · Anterior: [Status do cliente](status-do-cliente.md) · Próximo: [Captação por anúncio, landing page e site](captacao-por-anuncio.md)

Decisões do dono em 25/10/2026. Todo lead tem **um meio** (de onde veio) e **um dono** (quem responde por ele). Os dois definem quem atende, se há comissão e em que centro de custo o resultado cai. Complementa [Comissões e franquia](comissoes-e-franquia.md) e [Regras comerciais](regras-comerciais.md).

**Legenda:** ✅ em produção · 🔨 em construção (não está na main) · ❓ a confirmar.

## 1. Meio (canal de origem)

| Meio                            | Exemplos                                   | Estado                                                                            |
| ------------------------------- | ------------------------------------------ | --------------------------------------------------------------------------------- |
| Campanha de disparo da Eva      | base de leads, piloto Mobi                 | ✅                                                                                |
| Formulário, site e landing page | mobimedical.com.br e a landing da campanha | ✅ o site leva ao WhatsApp do chip 01. 🔨 landing ligada à Eva com origem gravada |
| Anúncio pago                    | Meta (Facebook, Instagram) e Google        | 🔨 ver [Captação](captacao-por-anuncio.md)                                        |
| Indicação                       | cliente, parceiro, colaborador             | ✅ entra pela Eva                                                                 |
| Cadastro manual                 | vendedor da revenda cadastra à mão         | ✅ entra na fila da revenda                                                       |
| Entrada direta no WhatsApp      | alguém chama o chip sem campanha           | ✅ (as correções do G5 foram para outro trem; o #800 foi fechado)                 |

🔨 **O meio fica gravado no lead** até a venda, para comparar resultado por canal e por campanha. Os códigos de canal são: `ANUNCIO_META`, `ANUNCIO_GOOGLE`, `SITE`, `LANDING`, `REDES`, `WHATSAPP`, `INDICACAO`, `IMPORTACAO_LSX`, `VENDEDOR`, `REVENDA` e `FRANQUIA`. Também ficam gravados UTM (origem, mídia, campanha, conteúdo, termo), a campanha, o centro de custo e se a venda gera comissão e para quem. Os nomes das tabelas ainda não foram publicados pela frente de painéis.

**Dono do lead** (código): `EVA_INTERNO`, `VENDEDOR:<usuário>`, `REVENDA:<id>` ou `FRANQUIA:<id>`.

## 2. Dono do lead

```mermaid
flowchart TD
  L[Lead entra] --> E[Eva atende primeiro]
  E -->|fecha sozinha| V[Venda direta Yatta]
  E -->|5+ vidas, pede pessoa, impasse| R[Rodízio]
  R --> F[Franquia liberada]
  F --> S[Vendedor da franquia]
```

1. ✅ **Eva primeiro.** Toda entrada é atendida pela Eva. Se ela fechar sozinha, o dono é a **Yatta** (venda direta).
2. ✅ **Fluxo interno: Eva ou vendedor.** A Eva passa para uma pessoa só em 3 casos: empresa com **5 vidas ou mais**, cliente que **pede uma pessoa**, ou **impasse**. Depois do repasse a IA **para de responder** a conversa.
3. ✅ **Repasse para franquia.** Rodízio em dois níveis: entre as franquias liberadas para vender e depois entre os vendedores ativos (quem está "disponível" vem antes). O lead fica **marcado como da franquia** e a venda carimba a origem no contrato. Hoje só existe a franquia da Juliana.
4. ✅ Lead cadastrado à mão por vendedor da franquia **é da franquia**.
5. 🔨 Painel do dono do lead: Diretoria vê todos; franquia e vendedor só o seu. (G4, carteira por vendedor, entrou no trem 12; a segurança entre perfis, G6 #801, está em PR aberto.)

## 3. Quando há comissão e quando não há

| Situação                                        | Comissão do vendedor                                                 | Participação da revenda | Estado                                |
| ----------------------------------------------- | -------------------------------------------------------------------- | ----------------------- | ------------------------------------- |
| Venda **paga** de lead da revenda               | **Sim**: 1 mensalidade em 3 parcelas (MEI) ou só acima da meta (CLT) | **Sim**                 | ✅                                    |
| Venda direta da Yatta, fechada pela Eva sozinha | Não                                                                  | Não (não é da revenda)  | ✅                                    |
| Proposta enviada ou aceita **sem pagamento**    | Não                                                                  | Não                     | ✅                                    |
| DEGUSTAÇÃO, CORTESIA, DEPENDENTE                | Não                                                                  | Não                     | ✅                                    |
| Multa de cancelamento                           | Não                                                                  | Não                     | ✅                                    |
| Cancelou nos 3 primeiros meses                  | Só as parcelas já vencidas                                           | Segue o pagamento       | ✅                                    |
| Lead de anúncio fechado por vendedor da revenda | Sim, mesma regra                                                     | Sim                     | 🔨 depende do meio e do dono gravados |

**Participação da revenda:**

```
participação = 30% × ( recebido − imposto − custo LSX )
```

Imposto (referência 15,5%) e custo LSX (R$ 6,90 por vida, abaixo de 500 vidas) são cadastrados pela Diretoria em Gestão → Revendas. Exemplos e o caixa dos 3 primeiros meses: [Comissões e franquia](comissoes-e-franquia.md). O **repasse está pausado**: a Eva mostra a prévia e quem paga é a Yatta, fora do sistema.

## 4. Centro de custo

- ✅ O contrato guarda a empresa (MobiMedical) e a **unidade de negócio** (Yatta direta ou a franquia); o consolidado está em Gestão → BI executivo.
- 🔨 O **centro de custo do lead** acompanha o dono e o meio: custo de anúncio, de disparo e de comissão entram no centro de quem trouxe o lead, para a Diretoria ver o retorno por campanha.
- ❓ Quem arca com o custo do anúncio quando o lead vai para a revenda: Yatta ou revenda.

## Pontos em aberto

1. ❓ Venda direta por vendedor interno da Yatta (nem Eva sozinha, nem franquia): há comissão? Qual centro de custo?
2. ❓ Lead da revenda que volta meses depois por outro canal: continua da revenda?
3. ❓ Custo de anúncio de lead repassado à revenda: quem paga.
