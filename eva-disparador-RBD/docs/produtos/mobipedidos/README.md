# MobiPedidos

Cardápio digital, pedidos e operação de loja para restaurantes. É um produto
da EVA, como a MobiMedical, mas evolui separado: código do aplicativo no
repositório `ederson-junior/pedidosfreemobi`, dados no banco da EVA (schemas
`pedidos` e `pedidos_private`), venda e cobrança pela EVA.

Estado em 23/10/2026: banco e edge `pedidos-order-core` já estão em produção,
desligados por flag; o site ainda não está no ar; a cobrança dos planos (#706)
não foi mesclada. Só existem dados de teste.

| Documento                                        | Para quê                                                                                                 |
| ------------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| [visao.md](visao.md)                             | O que é, para quem, planos, posicionamento contra iFood, Anota AI, Goomer e Cardápio Web                 |
| [jornada.md](jornada.md)                         | Jornada do lojista e do cliente final; loja, PDV, cozinha, entrega, pagamento e WhatsApp como estão hoje |
| [gaps.md](gaps.md)                               | O que falta ou está frágil (produto e engenharia), com evidência                                         |
| [roadmap.md](roadmap.md)                         | Prioridades em ondas, com critério de pronto                                                             |
| [go-live.md](go-live.md)                         | Checklist para ligar: DNS, secrets, flags, migrations e deploy na VPS                                    |
| [runbook-loja-piloto.md](runbook-loja-piloto.md) | Passo a passo da primeira loja: provisionar, configurar, testar e gravar o receipt                       |

O MobiPedidos não faz parte dos documentos da licitação.

## Onde está cada peça

| Peça                                                      | Onde                                                                                                                                 |
| --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| Aplicativo (loja pública, painel, PDV, cozinha, entregas) | `ederson-junior/pedidosfreemobi` (React + Vite)                                                                                      |
| Banco                                                     | `supabase/migrations/20261023143*_eva_pedidos_*.sql`, `20261023152*` (catálogo, planos, limite do Free)                              |
| Edge da loja pública                                      | `supabase/functions/pedidos-order-core` (vitrine, checkout, acompanhamento)                                                          |
| Cobrança dos planos                                       | PR #706: `eva-product-checkout` + passo no `asaas-payment-inbox-worker`                                                              |
| Deploy do site                                            | `.github/workflows/deploy-mobipedidos-web.yml`, `scripts/deploy-mobipedidos-web-vps.sh`, `deploy/traefik-mobipedidos-production.yml` |
| Testes de banco                                           | `supabase/tests/database/pedidos_*.test.sql`, `eva_product_checkout_*.test.sql`                                                      |
