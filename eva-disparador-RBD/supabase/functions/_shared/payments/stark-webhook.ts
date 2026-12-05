import type { BankingConnection } from "./banking-provider.ts";
import type { GatewayEventAdapter } from "./gateway-event-processor.ts";
import {
  createGatewayWebhookHandler,
  type GatewayWebhookService,
  moveUrlTokenToHeader,
} from "./gateway-webhook.ts";
import {
  type StarkPublicKeySource,
  StarkPublicKeyUnavailableError,
  starkPublicKeys,
} from "./stark-client.ts";
import { StarkBlockedError, StarkProvider, StarkUnhandledEventError } from "./stark-provider.ts";

// eva-stark-webhook: recebe eventos da Stark (gateway alternativo, DESLIGADO).
//
// A entrada e o processamento são os genéricos de gateway. Aqui fica só o que é da Stark:
// - O cadastro de webhook da Stark só aceita `url` e `subscriptions`: não há cabeçalho próprio. O
//   token da conta vem então em ?token= e vira o cabeçalho que a entrada genérica confere em SQL.
//   Ele é só filtro de entrada. Quem prova a origem é a assinatura, e a URL com token não deve ir
//   para log nem para tela.
// - Pedido sem Digital-Signature legível nem chega ao banco. A conferência criptográfica é do
//   processador, por verifyWebhook, que recusa o evento antes de qualquer baixa.

export const STARK_PROVIDER_KEY = "stark";
const STARK_TOKEN_HEADER = "x-eva-stark-token";
const SIGNATURE_HEADER = "digital-signature";
const SIGNATURE_SHAPE = /^[A-Za-z0-9+/]{16,512}={0,2}$/;

export type StarkWebhookService = GatewayWebhookService;

const notFound = () =>
  new Response(JSON.stringify({ error: "not_found" }), {
    status: 404,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });

export function createStarkWebhookHandler(deps: { service: StarkWebhookService }) {
  const receive = createGatewayWebhookHandler({
    service: deps.service,
    providerKey: STARK_PROVIDER_KEY,
    tokenHeader: STARK_TOKEN_HEADER,
  });
  return async (request: Request): Promise<Response> => {
    const signature = request.headers.get(SIGNATURE_HEADER)?.trim() ?? "";
    if (request.method !== "POST" || !SIGNATURE_SHAPE.test(signature)) return notFound();
    return await receive(await moveUrlTokenToHeader(request, STARK_TOKEN_HEADER));
  };
}

/** Uma fonte de chave por ambiente: a do sandbox nunca valida evento de produção. */
export function starkPublicKeysByEnvironment(fetcher?: typeof fetch) {
  const sources = new Map<BankingConnection["environment"], StarkPublicKeySource>();
  return (environment: BankingConnection["environment"]): StarkPublicKeySource => {
    let source = sources.get(environment);
    if (!source) {
      source = starkPublicKeys({ environment, ...(fetcher ? { fetcher } : {}) });
      sources.set(environment, source);
    }
    return source;
  };
}

/**
 * A chave sai do ambiente da conta do evento, e o workspace assinado precisa ser o dessa conta. Sem
 * conta informada o adapter fica bloqueado e o evento espera, sem baixa. Evento assinado de tipo sem
 * tratamento e queda na leitura da chave também esperam: nenhum dos dois diz que o evento é falso.
 * Assinatura errada ou workspace de outra conta lançam outro erro, e o processador marca como morto.
 */
export function createStarkEventAdapter(
  publicKeysFor = starkPublicKeysByEnvironment(),
): GatewayEventAdapter {
  return {
    provider: new StarkProvider(undefined, publicKeysFor),
    isBlocked: (error) =>
      error instanceof StarkBlockedError ||
      error instanceof StarkPublicKeyUnavailableError ||
      error instanceof StarkUnhandledEventError,
  };
}

export const starkEventAdapter: GatewayEventAdapter = createStarkEventAdapter();
