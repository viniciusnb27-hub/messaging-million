import type { GatewayEventAdapter } from "./gateway-event-processor.ts";
import { createGatewayWebhookHandler, type GatewayWebhookService } from "./gateway-webhook.ts";
import { PaglogBlockedError, PaglogProvider } from "./paglog-provider.ts";

// eva-paglog-webhook: recebe eventos da Paglog (gateway alternativo, DESLIGADO).
//
// A entrada e o processamento são os genéricos de gateway. Aqui ficam só o que é da Paglog: a
// chave do provedor, o cabeçalho do token e o adapter, bloqueado até a documentação e o sandbox
// do Jean. Enquanto isso, o evento guardado fica pendente e nunca dá baixa.

export const PAGLOG_PROVIDER_KEY = "paglog";
const PAGLOG_TOKEN_HEADER = "x-eva-paglog-token";

export type PaglogWebhookService = GatewayWebhookService;

export function createPaglogWebhookHandler(deps: { service: PaglogWebhookService }) {
  return createGatewayWebhookHandler({
    service: deps.service,
    providerKey: PAGLOG_PROVIDER_KEY,
    tokenHeader: PAGLOG_TOKEN_HEADER,
  });
}

export const paglogEventAdapter: GatewayEventAdapter = {
  provider: new PaglogProvider(),
  isBlocked: (error) => error instanceof PaglogBlockedError,
};
