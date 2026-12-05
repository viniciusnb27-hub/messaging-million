# MobiPedidos — jornadas

Estado do código em 23/10/2026 (pedidosfreemobi PRs #30–#33 + tela de plano;
EVA main + #706). ✅ existe, ⚠️ existe com limitação, ❌ não existe.

## Jornada do lojista

| Etapa                                               | Como é hoje                                                                                                                                                                     | Estado                                                                             |
| --------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| Conhecer e contratar                                | Vendedor da EVA vende; a EVA provisiona a loja (`pedidos.mobipedidos_apply_eva_provision`): empresa, loja, dono, entitlement no Free                                            | ⚠️ Não há cadastro sozinho pelo site (`/onboarding` manda para a fila em modo EVA) |
| Entrar                                              | Login único da EVA (mesmo e-mail e senha), escolhe a loja se tiver mais de uma                                                                                                  | ✅                                                                                 |
| Montar o cardápio                                   | Editor com rascunho e publicação; categorias, produtos, preço, grupos de opções (mín/máx, obrigatório), disponibilidade                                                         | ✅ Sem foto de produto e sem importação do iFood                                   |
| Configurar a loja                                   | Horários por dia (passa da meia-noite), aceitar pedidos, pedido mínimo, preparo médio, retirada/entrega, formas de pagamento, zonas por prefixo de CEP com taxa, mínimo e prazo | ✅                                                                                 |
| Divulgar                                            | Link `/store/<slug>`                                                                                                                                                            | ⚠️ Sem gerador de QR Code nem kit de divulgação no painel                          |
| Receber pedidos                                     | Fila em `/ops/orders` com realtime por loja; confirmar, preparar, pronto, despachar, concluir, cancelar com motivo                                                              | ✅ Sem alerta sonoro configurável nem impressão automática                         |
| Cozinha                                             | KDS `/ops/kitchen` (tela cheia em `/ops/kitchen/display`)                                                                                                                       | ✅                                                                                 |
| Entregas                                            | Despacho, entregadores, rota                                                                                                                                                    | ⚠️ `/entregador/:token` "em breve"; sem mapa                                       |
| Balcão (PDV)                                        | `/admin/pdv`: venda no balcão, retirada/mesa/entrega, troco, recibo imprimível                                                                                                  | ✅ Mesa é só rótulo (sem comanda)                                                  |
| Caixa                                               | Abertura/fechamento por caixa, sangria/suprimento, conferência                                                                                                                  | ✅                                                                                 |
| Equipe                                              | Papéis (dono, administrador, gerente, operador, caixa, cozinha, entregador, leitura); pessoas vêm da EVA                                                                        | ✅ Convite de pessoa nova só pela EVA                                              |
| Plano                                               | `/admin/plano`: plano atual, uso do mês, assinar Completo por PIX, acompanhar pagamento, cancelar                                                                               | ✅ (PR nesta entrega)                                                              |
| Relatórios, histórico, clientes, cupons, avaliações | Rotas reservadas                                                                                                                                                                | ❌ "em breve"                                                                      |

### Momentos críticos do lojista

1. **Primeiro pedido real.** Depende de: cardápio publicado, horário certo,
   entitlement ativo, edge `pedidos-order-core` ligada. Hoje não há checklist
   de "loja pronta" no painel; o lojista não sabe por que a loja aparece
   fechada.
2. **Pedido chegando com a cozinha cheia.** Sem som/alerta configurável e sem
   impressão automática, o pedido pode ficar parado na fila.
3. **Bater 50 pedidos no Free.** A loja para de receber pedidos online no meio
   do mês. A tela de plano mostra o aviso, mas não há e-mail nem aviso antes
   (ex.: aos 80%).

## Jornada do cliente final

| Etapa           | Como é hoje                                                                                                                              | Estado                                                          |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------- |
| Chegar          | Link da loja (Instagram, WhatsApp, QR)                                                                                                   | ✅                                                              |
| Ver o cardápio  | Categorias, produtos, opções, "aberta/fechada", horários, pedido mínimo                                                                  | ✅ Sem fotos; sem busca                                         |
| Montar o pedido | Carrinho com opções e observações; o carrinho acompanha o cardápio republicado (correção nesta entrega)                                  | ✅ Carrinho some ao recarregar a página                         |
| Finalizar       | Retirada ou entrega (CEP precisa cair numa zona), nome, telefone, forma de pagamento (dinheiro, PIX, cartão — pagos na entrega/retirada) | ⚠️ Sem pagamento online; sem endereço por CEP automático        |
| Acompanhar      | Página `/pedido/<token>` atualizada a cada 15 s                                                                                          | ⚠️ Sem aviso por WhatsApp/SMS; o cliente precisa guardar o link |
| Pedir de novo   | —                                                                                                                                        | ❌ Sem conta, histórico ou "repetir pedido"                     |

## Operação

### Fluxo do pedido

```
novo ──confirmar──▶ confirmado ──preparar──▶ preparando ──pronto──▶ pronto
  │                    │                                           │
  └──cancelar──▶ cancelado ◀──cancelar (estorna o evento cobrável)─┤
                                                     despachar/concluir
```

- Pedido de balcão (PDV) entra na mesma fila.
- O evento cobrável nasce na confirmação (`order_billable_events`); cancelar
  depois de confirmar gera o estorno do evento.
- Pedidos de loja em modo de teste não cobram nem contam no limite.

### Pagamentos

- **Do cliente para a loja:** só fora do aplicativo (dinheiro, maquininha,
  PIX da loja). O enum já tem `online` e `payment_status`, mas não há
  integração de pagamento no checkout.
- **Da loja para a Yatta:** assinatura mensal PIX no Asaas pela EVA (#706),
  sem lançamento no razão financeiro da EVA ainda (evento fica retido com
  motivo `product_subscription_recorded_no_financial_posting`).

### WhatsApp

- O telefone do cliente é pedido como "Telefone (WhatsApp)", mas nada é
  enviado.
- O plano IA promete "IA que recebe pedidos pelo WhatsApp": o módulo não
  existe. A EVA já tem a infraestrutura de chips/WhatsApp e agente (usada na
  MobiMedical); é o caminho natural para o módulo (ver roadmap).
