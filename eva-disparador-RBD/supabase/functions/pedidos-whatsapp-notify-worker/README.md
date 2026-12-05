# pedidos-whatsapp-notify-worker

Avisos de pedido do MobiPedidos por WhatsApp (Trem 1). Desligado até `EVA_PEDIDOS_WHATSAPP_ENABLED=true`.

## Chamada

`POST /functions/v1/pedidos-whatsapp-notify-worker` com credencial de serviço
(`Authorization: Bearer <service role>` ou `x-eva-scheduler-secret`). Sem corpo.

Cada chamada é um ciclo:

1. `pedidos.whatsapp_purge_expired()`.
2. `pedidos.whatsapp_notify_claim(20)`.
3. Por instância, em fila: envio pelo `deliverTextMessage` (idempotência `mpwa:<event_id>`), pausa
   aleatória de 2 a 6 s entre mensagens, no máximo 20 por minuto.
4. `pedidos.whatsapp_notify_finish(event_id, ok, erro)`; o erro é só um código `MP-WA-...`, sem PII.

Orçamento do ciclo: 100 s. O que não couber volta para retentativa (`MP-WA-429-RATE_DEFERRED` ou
`MP-WA-503-BUDGET`).

## Cadência sugerida para o agendador

- A cada 60 s (uma chamada por minuto). Como o claim traz no máximo 20 itens, uma instância nunca passa de
  20 mensagens por ciclo.
- Não sobrepor ciclos: se a chamada anterior ainda estiver em andamento, pular a seguinte.
- Resposta: `{claimed, sent, failed, deferred, purged}`. Alertar se `claimed` ficar em 20 por muitos ciclos
  seguidos (fila crescendo) ou se `purged` vier `false`.
- O agendador (`scripts/eva-scheduler.mjs`) fica para o PR de trem da coordenação.

## Atenção

O envio passa pelas barreiras de sempre do `messageDelivery` (efeito externo `whatsapp`, destino permitido e
faixa transacional `eva.whatsapp_transacional`). Com elas fechadas o aviso falha com código de provedor e
tenta de novo até 5 vezes.
