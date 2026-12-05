import {
  createStarkWebhookHandler,
  type StarkWebhookService,
} from "../_shared/payments/stark-webhook.ts";
import { createServiceClient } from "../_shared/request-security.ts";

// Stark (gateway alternativo, desligado). Sem JWT nem CORS: o token por conta é conferido em SQL
// pela RPC service-only eva_gateway_event_receive, que responde "desligado" enquanto a flag
// eva.stark_gateway da empresa estiver desligada (404 aqui). A assinatura é conferida no processador.
Deno.serve(
  createStarkWebhookHandler({
    service: createServiceClient() as unknown as StarkWebhookService,
  }),
);
