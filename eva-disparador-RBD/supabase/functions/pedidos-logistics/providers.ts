// Camada de provedor da edge pedidos-logistics: uma interface, duas implementações (Freemobi e Foody).
// Os dois falam Open Delivery (Logistic Service); o que muda fica aqui, o resto é compartilhado em od.ts/core.ts.
// Sem dependência de Deno ou Node.
import {
  buildAvailabilityRequest,
  buildDeliveryOrder,
  parseAvailability,
  type AttemptContext,
  type Json,
  type QuoteInput,
} from "./od.ts";

// Cada operador logístico Open Delivery é uma linha de configuração (OD_PARTNERS); o código é um só.
// Freemobi e Foody entram pela mesma fábrica, com os mesmos valores de antes.
export interface OdPartnerConfig {
  id: string;
  label: string;
  // Variáveis de ambiente (as URLs nunca vêm da loja). Sem URL base = parceiro ainda sem credencial/doc: cai em plano B.
  baseUrlEnv: string;
  tokenUrlEnv: string;
  // Valores públicos documentados (referência para quem configura o ambiente; o código lê só o ambiente).
  docs: { baseUrl: string | null; sandboxUrl: string | null; note: string };
  // Flag própria em pedidos_private.runtime_flags (null = só a flag geral, caso da Freemobi).
  flagKey: string | null;
  availabilityAuth: boolean;
  maxTokenTtlSeconds: number;
  webhookTokenAllowed: boolean;
  // Legado: aceita o token também em ?token= (provedor cujo gatilho só aceita URL). Padrão: só header.
  webhookTokenInQuery: boolean;
  webhookAlways200: boolean;
}

const DEFAULT_PARTNER = {
  availabilityAuth: true,
  maxTokenTtlSeconds: 6 * 3600,
  webhookTokenAllowed: true,
  webhookTokenInQuery: false,
  webhookAlways200: true,
};

export const OD_PARTNERS = [
  {
    id: "freemobi",
    label: "Freemobi",
    baseUrlEnv: "FREEMOBI_OD_BASE_URL",
    tokenUrlEnv: "FREEMOBI_OD_TOKEN_URL",
    docs: { baseUrl: null, sandboxUrl: null, note: "Contrato da Freemobi." },
    flagKey: null,
    availabilityAuth: false, // comportamento original: cotação sem Bearer
    maxTokenTtlSeconds: 86_400,
    webhookTokenAllowed: false,
    webhookTokenInQuery: false,
    webhookAlways200: false,
  },
  {
    id: "foody",
    label: "Foody Delivery",
    baseUrlEnv: "FOODY_OD_BASE_URL",
    tokenUrlEnv: "FOODY_OD_TOKEN_URL",
    docs: { baseUrl: null, sandboxUrl: null, note: "Credencial no painel Foody (APIs e Hooks)." },
    flagKey: "foody_delivery_enabled",
    ...DEFAULT_PARTNER,
    webhookTokenInQuery: true, // o gatilho da Foody só configura URL
    // A Foody documenta 6 horas, mas o expires_in do exemplo vem como epoch.
  },
  {
    id: "husky",
    label: "Husky",
    baseUrlEnv: "HUSKY_OD_BASE_URL",
    tokenUrlEnv: "HUSKY_OD_TOKEN_URL",
    docs: {
      baseUrl: "https://opendelivery.gohusky.net/logistic",
      sandboxUrl: "https://sandbox.opendelivery.gohusky.net/logistic",
      note: "https://docs.gohusky.net/api-open-delivery/entregas/delivery. Token em {base}/oauth/token (form-urlencoded), validade 7 dias (604800 s, pode mudar). Sandbox por e-mail: suporte@gohusky.net. Assinatura do webhook não consta na doc: vale o token da loja na URL.",
    },
    flagKey: "husky_delivery_enabled",
    ...DEFAULT_PARTNER,
    maxTokenTtlSeconds: 7 * 86_400,
  },
  {
    id: "machine",
    label: "Machine",
    baseUrlEnv: "MACHINE_OD_BASE_URL",
    tokenUrlEnv: "MACHINE_OD_TOKEN_URL",
    docs: {
      baseUrl: null,
      sandboxUrl: null,
      note: "Sem doc pública: credencial por e-mail (parcerias@machine.global).",
    },
    flagKey: "machine_delivery_enabled",
    ...DEFAULT_PARTNER,
  },
  {
    id: "pickngo",
    label: "Pick n Go",
    baseUrlEnv: "PICKNGO_OD_BASE_URL",
    tokenUrlEnv: "PICKNGO_OD_TOKEN_URL",
    docs: {
      baseUrl: null,
      sandboxUrl: null,
      note: "Sem doc pública: credencial por e-mail (tecnologia@pickngo.online).",
    },
    flagKey: "pickngo_delivery_enabled",
    ...DEFAULT_PARTNER,
  },
  {
    id: "mottu",
    label: "Mottu",
    baseUrlEnv: "MOTTU_OD_BASE_URL",
    tokenUrlEnv: "MOTTU_OD_TOKEN_URL",
    docs: {
      baseUrl: null,
      sandboxUrl: null,
      note: "Sem doc pública: credencial por e-mail (entregas.integracao@mottu.com.br).",
    },
    flagKey: "mottu_delivery_enabled",
    ...DEFAULT_PARTNER,
  },
] as const satisfies readonly OdPartnerConfig[];

export const PROVIDER_IDS = OD_PARTNERS.map((p) => p.id) as unknown as readonly [
  (typeof OD_PARTNERS)[number]["id"],
  ...(typeof OD_PARTNERS)[number]["id"][],
];
export type ProviderId = (typeof OD_PARTNERS)[number]["id"];

export function isProviderId(v: unknown): v is ProviderId {
  return typeof v === "string" && (PROVIDER_IDS as readonly string[]).includes(v);
}

export interface Availability {
  feeCents: number;
  etaMinutes: number | null;
  vehicle: string | null;
}

export interface LogisticsProvider {
  id: ProviderId;
  config: OdPartnerConfig;
  // Cofre: canal em pedidos_private.channel_secret_* (mesmo nome do provedor).
  vaultChannel: ProviderId;
  // A cotação leva Bearer? Freemobi não (comportamento original); os demais sim.
  availabilityAuth: boolean;
  // Teto da validade do token em segundos.
  maxTokenTtlSeconds: number;
  // O webhook pode ser autenticado por token na URL quando não houver assinatura documentada.
  webhookTokenAllowed: boolean;
  webhookTokenInQuery: boolean;
  // Provedor que desativa o gatilho após erros seguidos quer 200 em todo hook recebido.
  webhookAlways200: boolean;
  buildAvailability(input: QuoteInput): Json;
  parseAvailability(data: unknown): Availability | null;
  buildDelivery(ctx: AttemptContext): Json;
}

function makeProvider(c: OdPartnerConfig & { id: ProviderId }): LogisticsProvider {
  return {
    id: c.id,
    config: c,
    vaultChannel: c.id,
    availabilityAuth: c.availabilityAuth,
    maxTokenTtlSeconds: c.maxTokenTtlSeconds,
    webhookTokenAllowed: c.webhookTokenAllowed,
    webhookTokenInQuery: c.webhookTokenInQuery,
    webhookAlways200: c.webhookAlways200,
    buildAvailability: buildAvailabilityRequest,
    parseAvailability,
    // Não pedimos orderPicked: a coleta chega pelo webhook ORDER_PICKED, evento do entregador.
    buildDelivery: buildDeliveryOrder,
  };
}

const REGISTRY = Object.fromEntries(OD_PARTNERS.map((c) => [c.id, makeProvider(c)])) as Record<
  ProviderId,
  LogisticsProvider
>;

export const freemobi = REGISTRY.freemobi;
export const foody = REGISTRY.foody;

// Provedor desconhecido cai em Freemobi: é o comportamento anterior à camada de provedor.
export function providerFor(id: unknown): LogisticsProvider {
  return isProviderId(id) ? REGISTRY[id] : freemobi;
}

// Quirk de cofre: provedores com token na URL recebem um webhook_token ao gravar a credencial.
export function usesWebhookToken(p: LogisticsProvider): boolean {
  return p.webhookTokenAllowed;
}
