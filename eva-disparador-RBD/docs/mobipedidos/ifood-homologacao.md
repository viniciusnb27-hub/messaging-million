# iFood no MobiPedidos: situação, checklist de homologação e worker

Atualizado em 06/11/2026. Modelo pretendido: Centralizado. Nada aqui foi para produção.

## 1. Situação

O núcleo de canais está pronto e provado. O adaptador iFood **parou de propósito**, porque o essencial de pedidos não foi confirmado na documentação oficial.

`developer.ifood.com.br` e `developermercado.ifood.com.br` respondem 403 com verificação anti-bot da Cloudflare, inclusive no navegador integrado. A verificação não foi contornada. Os itens abaixo vêm de trechos de busca que citam páginas oficiais, sem leitura integral.

Para destravar: uma pessoa com conta no portal abre as páginas da seção 2 e salva o conteúdo. O trabalho restante é escrever `supabase/functions/pedidos-channels/adapters/ifood.ts`, implementando `ChannelAdapter` de `ports.ts`, e registrar no mapa de adaptadores de `index.ts`.

## 2. O que falta confirmar

| Item                                            | Estado             | O que apareceu nos trechos                                                                                 | Página a ler                                                |
| ----------------------------------------------- | ------------------ | ---------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| Caminho do polling e do ack                     | **Conflito**       | Três versões: `/events/v1.0/events:polling`, `/order/v1.0/events:polling`, `/order/v1.0/orders:polling`    | `guides/modules/events/polling-overview`, `order/endpoints` |
| Estrutura completa do pedido                    | **Não confirmado** | Só `id`, `status`, `orderType`, `category`, `items`, `scheduling`, `total` no topo                         | "Complete order structure", ligada a `order/endpoints`      |
| Valores, pagamento e pré-pago                   | **Não confirmado** | `prepaid` e `pending` vêm de doc antiga; SDKs divergem                                                     | mesma página                                                |
| `externalCode` do item, ligação com nosso `sku` | **Não confirmado** | Nenhuma fonte                                                                                              | mesma página e módulo Catalog                               |
| Caminho de telefone e localizador               | **Não confirmado** | Glossário: localizador temporário de 8 dígitos; guia cita `phone.localizer`                                | `glossary`, `order/workflow`                                |
| Código curto do evento                          | **Conflito**       | `PLC` na tabela oficial, `COL` em SDK. Usar `fullCode`, que também varia (`CONFIRMED` e `ORDER_CONFIRMED`) | `guides/order/events`                                       |
| Assinatura do webhook                           | **Não confirmado** | Cabeçalho `X-IFood-Signature`. HMAC-SHA256 do corpo com o client secret só em código de terceiros          | guia de assinatura ligado a `webhook/request`               |
| Status da loja                                  | **Parcial**        | Endpoints de status e `interruptions` existem; contrato não lido                                           | `modules/merchant/endpoints`                                |
| Regra de ack                                    | **Conflito**       | Shipping diz imediato; Order diz após processar. Adotamos ack após persistir                               | `order/homologation`                                        |
| Termos de dados, LGPD, marca, retenção          | **Não lido**       | Nenhuma fonte. Os 7 dias de `channel_order_contacts` são escolha nossa                                     | termos do portal                                            |
| Módulo Catalog                                  | **Não lido**       | Nenhuma fonte                                                                                              | `modules/catalog`                                           |
| Disputa (`HANDSHAKE_DISPUTE`)                   | **Parcial**        | Exige resposta com prazo; canônico não trata ainda                                                         | `order/handshake-platform`                                  |
| Custo e prazo de homologação                    | **Não encontrado** | Nenhuma fonte                                                                                              | suporte do portal                                           |

Pontos que os trechos trouxeram de forma consistente, ainda sem leitura integral: `POST /orders/{id}/confirm`, `startPreparation`, `readyToPickup`, `dispatch`, `GET /orders/{id}/cancellationReasons`, `POST /orders/{id}/requestCancellation` com corpo `{"reason": "..."}` e resposta 202 assíncrona; prazo de 8 minutos para confirmar; polling a cada 30 s; `x-polling-merchants`; webhook sem ack, só no Centralizado, com polling recomendado como reserva; detalhe do pedido pode dar 404 logo após o evento, com retry por até 10 minutos.

## 3. Checklist de homologação

Marcado com **pronto** só o que está provado no núcleo, com fake da porta. Nada foi provado contra o iFood.

**Antes de agendar**

- [ ] Conta Profissional no portal, com CNPJ. Conta CPF não é aceita.
- [ ] App Centralizado criado; `client_id` e `client_secret` em secret da edge ou no Vault.
- [ ] Leitura da seção 2 concluída e adaptador escrito.
- [ ] Reprovação trava nova tentativa por 15 dias: agendar só com tudo abaixo testado.

**Eventos**

- [x] **pronto** Persistir antes do ack; sem gravar, o evento volta.
- [x] **pronto** Descartar evento duplicado por conexão e id.
- [x] **pronto** Retry com backoff e dead letter visível ao lojista.
- [ ] Polling real a cada 30 s (ver seção 4).
- [ ] Ack em lote no limite do iFood (trecho cita 2.000 ids; confirmar).

**Pedidos**

- [x] **pronto** Pedido repetido não duplica; idempotência por loja, canal e id externo.
- [x] **pronto** Detalhe ainda indisponível volta para a fila.
- [x] **pronto** Pago no canal não entra no caixa da loja.
- [x] **pronto** Pedido entra na mesma fila e na cozinha.
- [x] **pronto** Prazo de confirmação com contagem na tela.
- [ ] Mapear itens, adicionais, descontos, taxas e agendamento do formato real.
- [ ] Impressão: confirmar se é exigida e o que o comprovante deve conter.

**Status e cancelamento**

- [x] **pronto** Status local vira comando de saída, fora do caminho crítico.
- [x] **pronto** Status do canal não ecoa, não volta atrás e vence corrida com operador.
- [x] **pronto** Cancelamento externo em qualquer estado não final, com pedido pago.
- [x] **pronto** Motivos só da lista do canal; operador não cancela sem eles.
- [x] **pronto** Falha do pedido de cancelamento vira revisão.
- [ ] Testar `/cancellationReasons` e `/requestCancellation` reais com pedido de teste.
- [ ] Responder disputa dentro do prazo.

**Loja e catálogo**

- [x] **pronto** Tela mostra estado da loja e última leitura.
- [ ] Ler status, pausar e reabrir pelos endpoints reais.
- [ ] Decidir cardápio: gerido no portal ou enviado por nós. `sku` estável já existe.

## 4. Onde o worker roda

**Proposta: Supabase, sem tocar a VPS.** `pg_cron` a cada 30 s chama `POST /functions/v1/pedidos-channels/tick` por `pg_net`, com o cabeçalho `x-channels-secret`.

- Sem carga na VPS de produção e sem serviço novo: a edge já faz a rodada inteira e o banco é o mesmo.
- O segredo fica no Vault e a migration do cron não leva URL nem chave, pela regra de `docs/SUPABASE_CRON.md` do MobiPedidos.
- `pg_cron` aceita intervalo em segundos a partir da versão 1.5. **Conferir a versão no projeto** antes de publicar. Sem isso, o plano B é um agendamento de 1 minuto que faz duas rodadas com 30 s de intervalo.
- O lease nas filas evita rodada dupla se uma execução demorar. Limite de 50 itens por fila em cada rodada.
- Risco: o tempo máximo da edge com muitas lojas. Medir antes de passar de algumas dezenas. Se apertar, dividir a rodada por canal ou mover para um worker dedicado fora da VPS de produção.

O cron **não foi criado**. Ele entra com a publicação, junto das flags.

## 5. Ligar, quando houver autorização

1. Aplicar as migrations `20261110140000` e `20261110140100`.
2. Publicar a edge `pedidos-channels` e definir `PEDIDOS_CHANNELS_CRON_SECRET`.
3. Registrar o adaptador iFood.
4. Ligar `channels_ingest_enabled` e `channels_connect_enabled`, `EVA_PEDIDOS_CHANNELS_ENABLED=true` e, no MP, `VITE_MOBIPEDIDOS_CHANNELS_ENABLED=true`.
5. Criar o cron. Conexão nasce `pending_approval`: fica fora do polling e não recebe pedido.
6. Aprovar cada conexão com evidência de posse do merchant: botão Aprovar no detalhe da loja na Gestão (`eva_mobipedidos_backoffice_channel_approve`), que chama `pedidos.mobipedidos_channel_approve_connection(id, evidencia)`. Ela vai para `sandbox`, e pedido de `sandbox` é sempre de teste. Trocar o merchant volta para `pending_approval`; conexão `active` não troca.
7. Ir para `active` só depois de aprovado na homologação.

## Avaliações (Review API) — não provado contra o iFood real

- Código: `supabase/functions/pedidos-channels/reviews.ts` (motor), `adapters/ifood-reviews.ts` (cliente), migration `20261110805000_eva_pedidos_channel_reviews.sql`.
- Caminhos usados (do pedido do dono, sem confirmação na página oficial): `GET /merchants/{id}/reviews`, `GET /merchants/{id}/summary`, `POST /merchants/{id}/reviews/{reviewId}/answers`. Conferir base da URL, nomes de campo (`id`, `orderId`, `score`, `comment`, `createdAt`, `answer`), paginação e limite de texto da resposta.
- Token: o mesmo do adaptador de pedidos (`ChannelTokenProvider`); não há fluxo de auth próprio. O cliente não é registrado em `index.ts` enquanto o adaptador de pedidos estiver parado.
- Flag `pedidos_private.a flag V11 eva.integration_mobipedidos_ifood_reviews` (desligada) além de `channels_ingest_enabled`.
- Nota <= 2 grava `audit_log` com ação `review.low_rating`; nenhuma mensagem sai.
- Back-office: RPCs `mobipedidos_channel_reviews_list` e `mobipedidos_channel_review_reply` prontas; a tela não está neste repositório.
