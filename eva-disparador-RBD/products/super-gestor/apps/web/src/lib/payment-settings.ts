import { gestorFunction, gestorFunctionUrl } from "./edge-functions";
import { env } from "./env";
import { supabase } from "./supabase";

/**
 * Configuração de recebimentos do parceiro (docs/28, seção 1).
 *
 * Lê a view `gestor.app_payment_settings`, que não expõe segredos, e escreve
 * só pelos comandos `command_set_payment_gateway` e
 * `command_store_org_asaas_key` (OWNER ou admin da plataforma). A chave de API do Asaas sai do navegador
 * uma única vez, no comando de gravação, e nunca volta: nenhuma função deste
 * módulo devolve, guarda ou registra a chave.
 */

/**
 * ASAAS emite Pix e boleto com baixa pelo webhook. MANUAL registra a cobrança
 * no sistema, sem gateway externo; a baixa é feita pela equipe.
 */
export type PaymentGateway = "ASAAS" | "MANUAL";
export type AsaasEnvironment = "SANDBOX" | "PRODUCTION";

export const paymentGateways: readonly PaymentGateway[] = ["ASAAS", "MANUAL"];
export const asaasEnvironments: readonly AsaasEnvironment[] = ["SANDBOX", "PRODUCTION"];

export const paymentGatewayLabels: Record<PaymentGateway, string> = {
  ASAAS: "Asaas",
  MANUAL: "Manual (sem gateway)",
};

export const asaasEnvironmentLabels: Record<AsaasEnvironment, string> = {
  SANDBOX: "Sandbox (testes)",
  PRODUCTION: "Produção",
};

export interface PaymentSettings {
  organizationId: string;
  gateway: PaymentGateway;
  asaasEnvironment: AsaasEnvironment;
  asaasKeyConfigured: boolean;
  asaasWebhookConfigured: boolean;
  updatedAt: string | null;
}

export interface SetPaymentGatewayInput {
  organizationId: string;
  gateway: PaymentGateway;
  asaasEnvironment: AsaasEnvironment;
}

export interface StoreAsaasCredentialsInput {
  organizationId: string;
  apiKey: string;
  webhookToken?: string;
}

export const PAYMENT_SETTINGS_VIEW = "app_payment_settings";
export const SET_PAYMENT_GATEWAY_RPC = "command_set_payment_gateway";
// Só o OWNER do parceiro ou o admin da plataforma (migration 20261106151020).
export const STORE_ASAAS_CREDENTIALS_RPC = "command_store_org_asaas_key";
export const ASAAS_WEBHOOK_FUNCTION = gestorFunction("asaas-webhook");

const MIN_API_KEY_LENGTH = 20;
const MIN_WEBHOOK_TOKEN_LENGTH = 32;

export function isPaymentGateway(value: unknown): value is PaymentGateway {
  return value === "ASAAS" || value === "MANUAL";
}

export function isAsaasEnvironment(value: unknown): value is AsaasEnvironment {
  return value === "SANDBOX" || value === "PRODUCTION";
}

export function defaultPaymentSettings(
  organizationId: string,
  gateway: PaymentGateway = "ASAAS",
): PaymentSettings {
  return {
    organizationId,
    gateway,
    asaasEnvironment: "SANDBOX",
    asaasKeyConfigured: false,
    asaasWebhookConfigured: false,
    updatedAt: null,
  };
}

/** Converte uma linha da view (snake_case) no formato da tela. */
export function mapPaymentSettingsRow(
  row: Record<string, unknown> | null | undefined,
  organizationId: string,
  fallbackGateway: PaymentGateway = "ASAAS",
): PaymentSettings {
  if (!row) return defaultPaymentSettings(organizationId, fallbackGateway);
  return {
    organizationId: typeof row.organization_id === "string" ? row.organization_id : organizationId,
    gateway: isPaymentGateway(row.gateway) ? row.gateway : fallbackGateway,
    asaasEnvironment: isAsaasEnvironment(row.asaas_environment) ? row.asaas_environment : "SANDBOX",
    asaasKeyConfigured: row.asaas_key_configured === true,
    asaasWebhookConfigured: row.asaas_webhook_configured === true,
    updatedAt: typeof row.updated_at === "string" ? row.updated_at : null,
  };
}

/** URL que o administrador cadastra no painel do Asaas. */
export function asaasWebhookUrl(supabaseUrl: string = env.supabaseUrl): string {
  return gestorFunctionUrl(supabaseUrl, "asaas-webhook");
}

/** Token aleatório (256 bits, hexadecimal) para o cabeçalho asaas-access-token. */
export function generateWebhookToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export function validateAsaasApiKey(apiKey: string): string | undefined {
  const value = apiKey.trim();
  if (!value) return "Cole a chave de API do Asaas.";
  if (/\s/.test(value)) return "A chave não pode ter espaços.";
  if (value.length < MIN_API_KEY_LENGTH)
    return "A chave parece incompleta. Copie de novo no Asaas.";
  return undefined;
}

/**
 * Ambiente sugerido pelo prefixo da chave ($aact_prod_ ou $aact_hmlg_).
 * Serve só para avisar; chaves antigas sem prefixo continuam aceitas.
 */
export function asaasKeyEnvironmentHint(apiKey: string): AsaasEnvironment | undefined {
  const value = apiKey.trim();
  if (value.startsWith("$aact_prod_")) return "PRODUCTION";
  if (value.startsWith("$aact_hmlg_")) return "SANDBOX";
  return undefined;
}

export function validateWebhookToken(token: string): string | undefined {
  const value = token.trim();
  if (!value) return undefined;
  if (/\s/.test(value)) return "O token não pode ter espaços.";
  if (value.length < MIN_WEBHOOK_TOKEN_LENGTH) {
    return `Use um token com pelo menos ${MIN_WEBHOOK_TOKEN_LENGTH} caracteres.`;
  }
  return undefined;
}

/**
 * Erro seguro para a tela: tira qualquer segredo da mensagem antes de exibir
 * e traduz a recusa de permissão do banco.
 */
export function toSafeError(value: unknown, secrets: readonly string[], fallback: string): Error {
  let message =
    value instanceof Error
      ? value.message
      : value && typeof value === "object" && "message" in value
        ? String(value.message)
        : "";
  const code = value && typeof value === "object" && "code" in value ? String(value.code) : "";
  for (const secret of secrets) {
    if (secret) message = message.split(secret).join("[oculto]");
  }
  if (code === "42501" || /permission|forbidden|not allowed|administrador/i.test(message)) {
    return new Error("Só o administrador do parceiro pode alterar os recebimentos.");
  }
  return new Error(message.trim() ? message : fallback);
}

// ---------------------------------------------------------------------------
// Modo demonstração (env.useMocks): estado em memória, sem guardar segredos.
// ---------------------------------------------------------------------------

const mockStore = new Map<string, PaymentSettings>();

function mockDelay() {
  return new Promise((resolve) => setTimeout(resolve, 150));
}

/** Só para testes e para o reset da demonstração. */
export function resetMockPaymentSettings() {
  mockStore.clear();
}

function mockSettings(organizationId: string, fallbackGateway: PaymentGateway) {
  const current = mockStore.get(organizationId);
  if (current) return current;
  const created = defaultPaymentSettings(organizationId, fallbackGateway);
  mockStore.set(organizationId, created);
  return created;
}

// ---------------------------------------------------------------------------
// API
// ---------------------------------------------------------------------------

export async function resolveOrganizationId(tenantSlug: string): Promise<string> {
  if (env.useMocks) return `demo:${tenantSlug}`;
  const { data, error } = await supabase
    .from("organizations")
    .select("id")
    .eq("slug", tenantSlug)
    .maybeSingle();
  if (error) throw toSafeError(error, [], "Não foi possível identificar o parceiro.");
  const organization = data as { id?: unknown } | null;
  if (!organization || typeof organization.id !== "string") {
    throw new Error("Parceiro não encontrado para este ambiente.");
  }
  return organization.id;
}

export async function fetchPaymentSettings(
  organizationId: string,
  fallbackGateway: PaymentGateway = "ASAAS",
): Promise<PaymentSettings> {
  if (env.useMocks) {
    await mockDelay();
    return { ...mockSettings(organizationId, fallbackGateway) };
  }
  const { data, error } = await supabase
    .from(PAYMENT_SETTINGS_VIEW)
    .select(
      "organization_id, gateway, asaas_environment, asaas_key_configured, asaas_webhook_configured, updated_at",
    )
    .eq("organization_id", organizationId)
    .maybeSingle();
  if (error) throw toSafeError(error, [], "Não foi possível carregar os recebimentos.");
  return mapPaymentSettingsRow(data, organizationId, fallbackGateway);
}

export async function setPaymentGateway(input: SetPaymentGatewayInput): Promise<void> {
  if (!isPaymentGateway(input.gateway)) throw new Error("Escolha Asaas ou Manual.");
  if (!isAsaasEnvironment(input.asaasEnvironment)) {
    throw new Error("Escolha Sandbox ou Produção.");
  }
  if (env.useMocks) {
    await mockDelay();
    const current = mockSettings(input.organizationId, input.gateway);
    mockStore.set(input.organizationId, {
      ...current,
      gateway: input.gateway,
      asaasEnvironment: input.asaasEnvironment,
      updatedAt: new Date().toISOString(),
    });
    return;
  }
  const { error } = await supabase.rpc(SET_PAYMENT_GATEWAY_RPC, {
    input: {
      organizationId: input.organizationId,
      gateway: input.gateway,
      asaasEnvironment: input.asaasEnvironment,
    },
  });
  if (error) throw toSafeError(error, [], "Não foi possível salvar o gateway.");
}

export async function storeAsaasCredentials(input: StoreAsaasCredentialsInput): Promise<void> {
  const apiKey = input.apiKey.trim();
  const webhookToken = input.webhookToken?.trim() || undefined;
  const secrets = [apiKey, webhookToken ?? ""];
  const keyError = validateAsaasApiKey(apiKey);
  if (keyError) throw new Error(keyError);
  const tokenError = webhookToken ? validateWebhookToken(webhookToken) : undefined;
  if (tokenError) throw new Error(tokenError);

  if (env.useMocks) {
    await mockDelay();
    const current = mockSettings(input.organizationId, "ASAAS");
    // A demonstração só registra que existe chave; o valor é descartado.
    mockStore.set(input.organizationId, {
      ...current,
      asaasKeyConfigured: true,
      asaasWebhookConfigured: current.asaasWebhookConfigured || Boolean(webhookToken),
      updatedAt: new Date().toISOString(),
    });
    return;
  }

  try {
    const { error } = await supabase.rpc(STORE_ASAAS_CREDENTIALS_RPC, {
      input: {
        organizationId: input.organizationId,
        apiKey,
        ...(webhookToken ? { webhookToken } : {}),
      },
    });
    if (error) throw error;
  } catch (error) {
    throw toSafeError(error, secrets, "Não foi possível salvar a chave do Asaas.");
  }
}
