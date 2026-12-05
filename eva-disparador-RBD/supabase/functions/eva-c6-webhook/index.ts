import { createC6WebhookHandler, type C6WebhookService } from "../_shared/payments/c6-webhook.ts";
import { createServiceClient } from "../_shared/request-security.ts";

// C6 (gateway alternativo, desligado). Sem JWT nem CORS: o token por conta (na URL cadastrada no
// C6, que não envia cabeçalhos) é conferido em SQL pela RPC service-only eva_gateway_event_receive,
// que responde "desligado" enquanto a flag da empresa estiver desligada (404 aqui). O evento
// guardado é só gatilho: o C6 não assina o webhook.
Deno.serve(
  createC6WebhookHandler({
    service: createServiceClient() as unknown as C6WebhookService,
  }),
);
