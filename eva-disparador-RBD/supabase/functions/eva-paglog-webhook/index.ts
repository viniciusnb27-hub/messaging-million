import {
  createPaglogWebhookHandler,
  type PaglogWebhookService,
} from "../_shared/payments/paglog-webhook.ts";
import { createServiceClient } from "../_shared/request-security.ts";

// Paglog (gateway alternativo, desligado). Sem JWT nem CORS: o token por conta é conferido em
// SQL pela RPC service-only eva_gateway_event_receive, que responde "desligado" enquanto a flag
// eva.paglog_gateway da empresa estiver desligada (404 aqui).
Deno.serve(
  createPaglogWebhookHandler({
    service: createServiceClient() as unknown as PaglogWebhookService,
  }),
);
