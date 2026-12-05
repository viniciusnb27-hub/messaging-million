# pedidos-od-ordering

MobiPedidos como **Ordering Application** do Open Delivery v1.7.1: PDVs e integradores (PDV Legal, OnPDV,
Suitable, LETS Delivery, Cardápio Web, ConnectPlug, Base4, Retorne app) consomem os pedidos da loja.
Nasce **desligado**: `EVA_PEDIDOS_OD_ORDERING_ENABLED` (edge) e `pedidos_private.runtime_flags.od_ordering_enabled` (banco).

## Rotas

| Rota                                                                                                                      | O que faz                                                                                                                                                                         |
| ------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `POST /oauth/token`                                                                                                       | client_credentials (form, JSON ou Basic). Rate limit por IP; 10 erros de segredo em 15 min freiam só a combinação credencial + origem (o client_id sozinho nunca bloqueia a loja) |
| `GET /v1/events:polling`                                                                                                  | eventos não confirmados da loja do token (`eventType` filtra; fora do filtro é confirmado e omitido)                                                                              |
| `POST /v1/events/acknowledgment`                                                                                          | confirma até 100 eventos; id de outra loja é ignorado                                                                                                                             |
| `GET /v1/orders/{id}`                                                                                                     | Order da spec. Pedido de outra loja = 404                                                                                                                                         |
| `POST /v1/orders/{id}/confirm`, `preparing`, `readyForPickup`, `dispatch`, `pickedUp`, `delivered`, `requestCancellation` | 202; muda status por `mobipedidos_apply_order_transition` (grava `order_status_history`). Parceiro CRM (`retorne_app`) só lê                                                      |
| `POST /webhook-sweep`                                                                                                     | worker (`x-sweep-secret`): envia `Event` ao `webhook_url` do parceiro, `X-App-Signature` = HMAC SHA256 hex do corpo com o client secret, e faz a retenção                         |

## Segurança

- A loja vem do token, resolvida no banco (`od_ordering_auth`); nenhuma rota aceita loja do cliente.
- Credencial por loja e parceiro: `client_id` + secret (só sha256 na tabela; cópia no Vault apenas para assinar o webhook, apagada na revogação). O segredo aparece uma vez, em `mobipedidos_od_credential_create`.
- Token de 1 h (sha256), revogação derruba tokens, 300 req/min por credencial, log de acesso sem corpo (30 dias).
- Pedido visível: canal `own_site`, fora de `awaiting_payment`, `is_test` = ambiente sandbox. Telefone só em entrega e por até 24 h.
- Webhook: https, host com nome, DNS resolvido antes do envio e recusado se algum endereço for privado, loopback, link-local ou metadata (IPv4 e IPv6), sem seguir redirect, timeout 5 s, 10 tentativas com backoff. Limite: o fetch resolve o nome de novo, então rebinding entre a checagem e o envio não é coberto.

## Lojista (RPC, `authenticated`, dono/admin; gerente lê)

`mobipedidos_od_credential_create`, `_list`, `_revoke`, `_set_webhook`, `mobipedidos_od_access_log`. O front fica em outro repo.

## Ambiente

`EVA_PEDIDOS_OD_ORDERING_ENABLED`, `PEDIDOS_OD_ORDERING_SWEEP_SECRET`, `PEDIDOS_OD_ORDERING_PUBLIC_URL` (base pública, com `/functions/v1/pedidos-od-ordering`).
O sweep precisa de agendador (não incluído nesta frente).

## Divergências e pendências

- A spec exige `coordinates` no endereço: vai 0/0 quando o pedido não tem.
- Merchant API (cardápio e loja): **não feita**, fica para depois.
- `PREPARATION_REQUESTED`, `PICKUP_AREA_ASSIGNED` e aceite/negação de cancelamento não existem; `requestCancellation` cancela direto.
- Registro no trem (pacote PR156, spec `eva-trem-*`) é da coordenação.
