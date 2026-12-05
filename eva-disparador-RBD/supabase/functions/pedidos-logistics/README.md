# pedidos-logistics

MobiPedidos x Freemobi e Foody Delivery pelo padrão Open Delivery, seção Logistics. O provedor é o Logistic
Service e o MobiPedidos é o Software Service. O provedor da loja é `delivery_profiles.provider` (`freemobi` ou `foody`);
a camada em `providers.ts` concentra o que muda entre eles. Nasce **desligado**: `EVA_PEDIDOS_LOGISTICS_ENABLED`
(edge), `pedidos_private.runtime_flags.od_logistics_enabled` (banco) e `delivery_profiles.enabled` (loja). A Foody tem ainda a flag própria
`runtime_flags.foody_delivery_enabled` (migration `20261110870000`), desligada.

## Rotas

| Rota                                                     | Quem                                  | O que faz                                                                                                                                                                                                                                                                   |
| -------------------------------------------------------- | ------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `POST /quote`                                            | público, rate limit por IP e por loja | `/logistics/availability`; grava `delivery_quote_id` (hash do endereço, sem PII); sem preço ou Freemobi fora do ar devolve `mode: zone` ou `pickup_only`                                                                                                                    |
| `GET /tracking/{token}`                                  | público                               | etapas da entrega externa; só o primeiro nome do motoboy                                                                                                                                                                                                                    |
| `POST /deliveryUpdate[/{restaurantId}]`                  | Logistic Service                      | `X-App-Signature` (HMAC SHA256 hex do corpo, chave = client secret da loja), `X-App-MerchantId` = id da loja; idempotente. Foody: também vale `?token=` (token do gatilho da loja, só para provedor que admite) e responde 200 a payload não reconhecido (teste do gatilho) |
| `POST /logistics/confirmationCode`                       | Logistic Service                      | mesma assinatura; 400 com `title` se o código não confere                                                                                                                                                                                                                   |
| `POST /dispatch` `/cancel` `/ready` `/problem` `/status` | usuário (JWT)                         | papéis dono, admin, gerente, operador; chama a Freemobi só depois de gravar a tentativa                                                                                                                                                                                     |
| `PUT /credentials`                                       | dono ou admin                         | grava `client_id` e `client_secret` no Vault (`provider` opcional, padrão `freemobi`); nunca devolve o segredo. Com `provider: "foody"` cria o `webhook_token` do gatilho (uma vez) e o devolve para o dono colar na URL                                                    |
| `POST /sweep`                                            | worker (`x-sweep-secret`)             | envia tentativas do modo automático, cancela, avisa "pronto", expira envios travados, apaga telefones vencidos                                                                                                                                                              |

Ambiente: `FREEMOBI_OD_BASE_URL` (com `/v1`), `FREEMOBI_OD_TOKEN_URL` (opcional, padrão `<origem>/oauth/token`),
`FOODY_OD_BASE_URL` (com `/v1`), `FOODY_OD_TOKEN_URL` (opcional), `PEDIDOS_APP_ORIGINS`,
`PEDIDOS_LOGISTICS_SWEEP_SECRET`. A URL nunca vem da loja.

## Parceiros OD Logistics genéricos (Husky, Machine, Pick n Go, Mottu)

Um provedor genérico: cada parceiro é uma linha de `OD_PARTNERS` em `providers.ts` (variáveis de ambiente, flag própria, teto do token,
quirks de webhook), sem código copiado. Freemobi e Foody passam pela mesma fábrica com os valores de antes. Escolha por loja em
`delivery_profiles.provider`; flag própria `runtime_flags.<provedor>_delivery_enabled` (todas desligadas, migration `20261110870000`).
Ambiente: `<ID>_OD_BASE_URL` (com `/v1`) e `<ID>_OD_TOKEN_URL` (opcional, padrão `<origem>/oauth/token`), com ID = HUSKY, MACHINE, PICKNGO, MOTTU.
Sem URL no ambiente a loja cai no plano B (zona/retirada); nunca usa a URL de outro provedor. Credencial gravada por `PUT /credentials`
com `provider`; devolve o `webhook_token` do gatilho (`?token=`), pois a assinatura dos hooks desses parceiros não está documentada.

| Parceiro  | Situação                                                                                                                                                                                                                                                      |
| --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Husky     | doc pública (docs.gohusky.net/api-open-delivery): produção `https://opendelivery.gohusky.net/logistic`, sandbox `https://sandbox.opendelivery.gohusky.net/logistic`, token em `/oauth/token` (form, validade 7 dias). Sandbox/credencial: suporte@gohusky.net |
| Machine   | sem doc pública; credencial por e-mail (parcerias@machine.global)                                                                                                                                                                                             |
| Pick n Go | sem doc pública; credencial por e-mail (tecnologia@pickngo.online)                                                                                                                                                                                            |
| Mottu     | sem doc pública; credencial por e-mail (entregas.integracao@mottu.com.br)                                                                                                                                                                                     |

**Token do gatilho:** vale o header `x-webhook-token`. A query `?token=` é legado, aceita só onde o parceiro não manda header (hoje a Foody, `webhookTokenInQuery`), e a URL nunca vai para o log. Rotação: `POST /webhook-token/rotate` (dono ou admin, `{restaurant_id, provider, grace_seconds?}`) devolve o token novo; o anterior segue válido na janela (padrão 24 h, de 60 s a 7 dias).

Nenhum e-mail foi enviado. Quando chegar a credencial, só se preenche o ambiente e a flag; confirmar assinatura do webhook, taxa e ETA no sandbox do parceiro.

## Foody Delivery

Credencial Open Delivery criada pelo lojista em Minha conta > APIs e Hooks (clientId, clientSecret, baseUrl). Token OAuth em
`{baseUrl}/oauth/token`, validade de 6 h (o cliente limita o `expires_in`, que a doc mostra como epoch). A taxa da cotação
vem em `orderDeliveryFee`. A coleta só vale com o pedido Aceito na Foody: o MobiPedidos não chama `orderPicked`; a coleta
chega pelo evento `ORDER_PICKED`. Integração não é bidirecional com outro integrador ao mesmo tempo (um integrador por conta).
Gatilho: URL `.../pedidos-logistics/deliveryUpdate/{restaurantId}?token={webhook_token}`; erro seguido (>10) desativa o gatilho,
por isso payload não reconhecido volta 200.

## Banco

Migrations `20261110120000` (esquema, cofre `pedidos_private.channel_secret_*`, contatos privados) e
`20261110121000` (funções). Pontos de encaixe do contrato: `pedidos_private.mobipedidos_resolve_delivery_fee`
e `pedidos_private.mobipedidos_after_order_created` (o Pix precisa chamá-los no `create_order`).
Despacho automático: trigger `orders_od_auto_dispatch` cria a tentativa no status configurado; o envio é pós-commit.

## Prova

`tests/unit/pedidos-logistics.test.ts` (fake em `fake.ts`, os 13 eventos), `tests/unit/pedidos-logistics-foody.test.ts` (`FakeFoodyService`) e
`supabase/tests/database/pedidos_od_logistics.test.sql` (pgTAP).

## Rollback

Desligar as flags. Para remover: `drop trigger orders_od_auto_dispatch on pedidos.orders`, apagar as funções
`pedidos.od_service_*`, `pedidos.mobipedidos_od_*`, `pedidos_private.od_*` e `channel_secret_*`, as tabelas
`delivery_*` novas e `pedidos_private.order_contacts`; recriar os dois pontos de encaixe com o corpo padrão do Pix.

## Simulador contra a spec

`fake.ts` é o Logistic Service simulado. Com a opção `validate`, valida contra os schemas do
Open Delivery v1.7.1 (`tests/fixtures/open-delivery-1.7.1-logistics.json`, extraído de `openapi.yaml`)
todo corpo que recebe e todo evento que envia. Erros saem como `application/problem+json`
(`title` + `status`). Prova em `tests/unit/pedidos-logistics-spec.test.ts`.

## Divergências conhecidas da spec (a confirmar com a Freemobi)

O webhook de eventos aparece com três nomes no `openapi.yaml`: tabela de endpoints `/deliveryUpdate`,
texto dos parâmetros `POST {baseURL}/deliveryEvent` e operação `/v1/newLogisticEvent`. O código de
confirmação aparece como `/logistics/confirmationCode` (tabela) e `/v1/confirmationCode` (operação).
Servimos `/deliveryUpdate` e `/logistics/confirmationCode`.

## Loja sem zona

Entrega exige zona ativa. `create_order` já recusa (`MP-ORDER-422-DELIVERY_ZONE`) antes de resolver a
taxa, então não precisa de migration. `/quote` com `zone_fee_cents` nulo responde
`{mode: "pickup_only", reason: "no_zone"}` sem chamar a Freemobi.
