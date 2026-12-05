import { C6BlockedError } from "./c6-client.ts";
import { C6Provider } from "./c6-provider.ts";
import type { GatewayEventAdapter } from "./gateway-event-processor.ts";
import {
  createGatewayWebhookHandler,
  type GatewayWebhookService,
  moveUrlTokenToHeader,
} from "./gateway-webhook.ts";

// Webhook do C6 (gateway alternativo, DESLIGADO). Fonte: webhook-api.yaml do portal do C6.
//
// O YAML diz que a notificação NÃO traz assinatura, cabeçalho de autenticação nem segredo
// compartilhado, e que deve ser tratada só como gatilho. O cadastro (POST /v1/webhooks/) aceita
// apenas { url, service }: o C6 não envia cabeçalho nosso. Por isso o token da conta da EVA vai na
// URL cadastrada (?conta=...&token=...), e esta entrada o repassa ao cabeçalho que o tratador
// genérico confere (sha256 em SQL). Isso só filtra tráfego aleatório: não prova que o C6 enviou.
// Por isso C6Provider.verifyWebhook fica bloqueado e o evento guardado nunca dá baixa; a baixa vem
// da sincronização, que lê a cobrança no C6 com credencial.

export const C6_PROVIDER_KEY = "c6";
const C6_TOKEN_HEADER = "x-eva-c6-token";

export type C6WebhookService = GatewayWebhookService;

export function createC6WebhookHandler(deps: { service: C6WebhookService }) {
  const inner = createGatewayWebhookHandler({
    service: deps.service,
    providerKey: C6_PROVIDER_KEY,
    tokenHeader: C6_TOKEN_HEADER,
  });
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST" || !new URL(request.url).searchParams.has("token")) {
      return await inner(request);
    }
    return await inner(await moveUrlTokenToHeader(request, C6_TOKEN_HEADER));
  };
}

export const c6EventAdapter: GatewayEventAdapter = {
  provider: new C6Provider(),
  isBlocked: (error) => error instanceof C6BlockedError,
};
