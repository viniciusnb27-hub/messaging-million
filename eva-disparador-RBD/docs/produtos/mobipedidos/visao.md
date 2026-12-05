# MobiPedidos — visão do produto

## Uma frase

Canal de venda próprio do restaurante, sem comissão por pedido: cardápio
digital com link e QR Code, pedido direto para a cozinha e para a entrega, PDV
de balcão no mesmo painel, mensalidade fixa.

## Para quem

- **Lojista principal:** restaurante, lanchonete, pizzaria ou hamburgueria de
  bairro, com 1 a 3 lojas, que já vende pelo WhatsApp e/ou iFood e paga de 12%
  a 28% de comissão no marketplace. Quer levar o cliente recorrente para um
  canal próprio.
- **Quem opera:** dono (contrata e configura), gerente e caixa (balcão e
  fechamento), cozinha (fila de preparo), entregador (rota), atendente (fila de
  pedidos).
- **Cliente final:** quem já conhece a loja e pede de novo; chega pelo link no
  Instagram/WhatsApp, pelo QR Code na mesa ou na embalagem.

Fora do foco por enquanto: redes grandes com ERP próprio, marketplace (achar
restaurantes novos) e dark kitchens que vivem só de iFood.

## Proposta de valor

1. **Sem comissão:** custo fixo mensal. Com ticket de R$ 50 e 300 pedidos/mês,
   12% de comissão são R$ 1.800; o Completo custa R$ 99,90.
2. **Cliente é da loja:** nome e telefone do cliente ficam com o lojista
   (LGPD: só os papéis que precisam veem os dados pessoais).
3. **Uma tela para a operação inteira:** pedidos online e de balcão na mesma
   fila, cozinha (KDS), entregas e caixa.
4. **Nasce dentro da EVA:** mesma conta, mesmo login, mesma cobrança e o
   vendedor da EVA pode vender junto com os outros produtos.

## Planos (aprovados pelo dono em 23/10/2026)

| Plano    | Preço         | Limite         | Observação                                                                                                          |
| -------- | ------------- | -------------- | ------------------------------------------------------------------------------------------------------------------- |
| Free     | R$ 0          | 50 pedidos/mês | Todos os recursos; pedidos de teste e pedidos recusados antes de confirmar não contam (correção em PR)              |
| Completo | R$ 99,90/mês  | ilimitado      | PIX mensal pelo Asaas, sem fidelidade e sem multa, adesão zero                                                      |
| IA       | R$ 199,00/mês | ilimitado      | Completo + IA que recebe pedidos pelo WhatsApp. **O módulo não existe ainda**: a tela mostra "em breve" e não vende |

O plano pago só liga depois que a EVA recebe o pagamento (evento
`PAYMENT_RECEIVED` do Asaas). Atraso, estorno ou cancelamento voltam a loja
para o Free.

## Concorrentes

Valores de referência pública, conferidos em 23/10/2026; confirmar no site de
cada um antes de usar em material comercial.

|                             | iFood                                                                                                   | Anota AI                                        | Goomer                                     | Cardápio Web                     | MobiPedidos                        |
| --------------------------- | ------------------------------------------------------------------------------------------------------- | ----------------------------------------------- | ------------------------------------------ | -------------------------------- | ---------------------------------- |
| Modelo                      | Marketplace com comissão                                                                                | Robô de WhatsApp + cardápio + gestor            | Cardápio digital, salão e delivery próprio | Cardápio digital, delivery e PDV | Canal próprio + operação           |
| Custo para a loja           | 12% (Básico) ou 23% (Entrega) + 3,2% do pagamento online + mensalidade R$ 110–150 acima de R$ 1.800/mês | Planos entre R$ 200 e R$ 350/mês (dado de 2022) | Tem plano grátis; pagos sob consulta       | Planos mensais (não confirmado)  | Free / R$ 99,90 / R$ 199           |
| Traz cliente novo           | Sim (força principal)                                                                                   | Não                                             | Pouco                                      | Não                              | Não                                |
| Dono do cliente             | iFood                                                                                                   | Loja                                            | Loja                                       | Loja                             | Loja                               |
| Pedido pelo WhatsApp com IA | Não                                                                                                     | Sim (força principal; empresa do grupo iFood)   | Pedido via WhatsApp                        | Robô                             | Plano IA, ainda não feito          |
| Pagamento online            | Sim                                                                                                     | Sim                                             | Sim (anúncio de 2026)                      | Sim                              | **Não** (paga na entrega/retirada) |
| Salão (mesa/comanda)        | Não                                                                                                     | Parcial                                         | Sim (força principal)                      | Sim                              | Só `dine_in` no PDV                |
| KDS / entregas / caixa      | Gestor de pedidos                                                                                       | Nos planos maiores                              | Sim                                        | Sim                              | Sim                                |
| Nota fiscal                 | Não                                                                                                     | Nos planos maiores                              | Parcial                                    | Sim                              | **Não**                            |
| Integração com iFood        | —                                                                                                       | Sim                                             | Sim                                        | Sim                              | **Não** (fora do escopo hoje)      |

### O que isso diz

- **Onde ganhamos:** preço (Free de verdade + R$ 99,90 sem comissão), operação
  completa num painel só, venda casada pela EVA (o vendedor da EVA já visita o
  comércio) e segurança/LGPD acima da média.
- **Onde perdemos hoje:** sem pagamento online (PIX no checkout é o padrão do
  mercado), sem robô de WhatsApp (o Anota AI define a categoria e é do iFood),
  sem impressão térmica automática, sem nota fiscal, sem cupom/fidelidade, sem
  receber os pedidos do iFood na mesma fila.
- **Posicionamento recomendado:** "o seu delivery sem comissão, pronto em uma
  tarde". Não competir com o iFood em descoberta; ser o canal para o cliente
  que já é da loja, e a fila única da cozinha.

Fontes: [Serasa — abrir loja no iFood](https://www.serasa.com.br/renda-extra/abrir-loja-no-ifood/),
[Saipos — planos iFood](https://saipos.com/integracoes/ifood/planos-ifood),
[Bling — precificar no iFood](https://blog.bling.com.br/?p=19386),
[Startups — iFood compra a Anota AI](https://startups.com.br/noticias/exclusivo-ifood-compra-a-anota-ai-para-oferecer-atendimento-pelo-whatsapp/),
[Baguete — iFood leva Anota AI](https://www.baguete.com.br/noticias/ifood-leva-anota-ai),
[Giro News — Goomer pagamento no cardápio](https://gironews.com/food-service/goomer-aposta-em-pagamento-no-cardapio-digital-para-agilizar-operacoes/),
[Saipos — Goomer](https://saipos.com/cardapio-digital/goomer).

## Métricas que importam

| Métrica                            | Por quê                       | Onde medir                                              |
| ---------------------------------- | ----------------------------- | ------------------------------------------------------- |
| Lojas com 1º pedido real em 7 dias | Ativação                      | `pedidos.orders` (não teste) por loja                   |
| Pedidos confirmados/loja/mês       | Uso e gatilho do upgrade      | `pedidos_private.order_billable_events`                 |
| Lojas Free que bateram 50 pedidos  | Funil de upgrade              | `pedidos.mobipedidos_plan_usage`                        |
| Conversão Free → Completo          | Receita                       | `private.eva_product_subscriptions`                     |
| Tempo novo → confirmado            | Qualidade da operação         | `pedidos.order_status_history`                          |
| Cancelamentos antes de confirmar   | Fraude/ruído e loja desatenta | `pedidos.orders` status `cancelled` sem evento cobrável |
