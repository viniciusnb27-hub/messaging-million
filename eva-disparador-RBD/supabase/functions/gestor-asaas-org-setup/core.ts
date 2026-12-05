// Trem GestorFlow multi-cliente (eva_trem_gf_20261103), frente gf-cobranca.
// Asaas do cliente: o OWNER da organização (ou o admin da plataforma) testa a
// conexão da chave guardada no Vault e registra o webhook da conta dele.
//
// Regras:
//   * flag eva.gestor_asaas_org_setup desligada = nada sai para o Asaas;
//   * a permissão é conferida no banco com o JWT do usuário
//     (command_asaas_setup_check); a chave sai do Vault só no servidor;
//   * instância desligada no registro central não fala com o Asaas;
//   * só Sandbox neste trem: chave de Produção recebe asaas_production_locked;
//   * o token do webhook é gerado aqui, vai para o Asaas e para o Vault, e nunca
//     volta na resposta. O gestor-asaas-webhook confere o header
//     asaas-access-token contra esse token da organização.
// Arquivo sem imports remotos para os testes rodarem sem rede.

import {
  AsaasError,
  type AsaasCredentials,
  type AsaasWebhookInput,
} from "../_shared/gestor/asaas-client.ts";

export const ASAAS_ORG_WEBHOOK_EVENTS = [
  "PAYMENT_CREATED",
  "PAYMENT_UPDATED",
  "PAYMENT_CONFIRMED",
  "PAYMENT_RECEIVED",
  "PAYMENT_OVERDUE",
  "PAYMENT_DELETED",
  "PAYMENT_RESTORED",
  "PAYMENT_REFUNDED",
  "PAYMENT_RECEIVED_IN_CASH_UNDONE",
  "PAYMENT_CHARGEBACK_REQUESTED",
  "PAYMENT_CHARGEBACK_DISPUTE",
] as const;

export type OrgSetupAction = "test" | "register_webhook";

export interface OrgSetupAccess {
  allowed: boolean;
  asaasEnvironment: "SANDBOX" | "PRODUCTION";
  asaasKeyConfigured: boolean;
  asaasConnectionStatus: "UNTESTED" | "OK" | "FAILED";
  /** Instância aberta no registro central; fechada não fala com o Asaas. */
  instanceOpen: boolean;
}

export interface OrgAsaasPort {
  checkConnection(): Promise<void>;
  upsertWebhook(input: AsaasWebhookInput): Promise<{ id: string; created: boolean }>;
}

export interface OrgSetupDeps {
  flagEnabled(): Promise<boolean>;
  /** Lança erro com code 42501 quando o usuário não pode. */
  checkAccess(organizationId: string): Promise<OrgSetupAccess>;
  credentials(organizationId: string): Promise<AsaasCredentials | null>;
  asaas(credentials: AsaasCredentials): OrgAsaasPort;
  recordTest(organizationId: string, ok: boolean, errorCode: string | null): Promise<void>;
  recordWebhook(organizationId: string, webhookId: string, token: string): Promise<void>;
  generateToken(): string;
  webhookUrl: string;
  log?(entry: { message: string; code: string; context: Record<string, unknown> }): void;
}

export interface OrgSetupResult {
  status: number;
  body: Record<string, unknown>;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

function fail(status: number, code: string, message: string): OrgSetupResult {
  return { status, body: { error: { code, message } } };
}

function isDenied(error: unknown): boolean {
  const code = error && typeof error === "object" && "code" in error ? String(error.code) : "";
  return code === "42501";
}

export function parseOrgSetupRequest(
  value: unknown,
): { organizationId: string; action: OrgSetupAction; notificationEmail: string | null } | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const body = value as Record<string, unknown>;
  const organizationId = typeof body.organizationId === "string" ? body.organizationId.trim() : "";
  const action = body.action;
  if (!UUID.test(organizationId)) return null;
  if (action !== "test" && action !== "register_webhook") return null;
  const email = typeof body.notificationEmail === "string" ? body.notificationEmail.trim() : "";
  return {
    organizationId: organizationId.toLowerCase(),
    action,
    notificationEmail: email || null,
  };
}

/** Token de 256 bits em hexadecimal para o header asaas-access-token. */
export function randomWebhookToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export async function handleOrgSetup(deps: OrgSetupDeps, raw: unknown): Promise<OrgSetupResult> {
  const request = parseOrgSetupRequest(raw);
  if (!request) {
    return fail(400, "asaas_org_setup_invalid_request", "Pedido inválido.");
  }
  if (!(await deps.flagEnabled())) {
    return fail(
      503,
      "asaas_org_setup_disabled",
      "A configuração automática do Asaas ainda não foi liberada.",
    );
  }

  let access: OrgSetupAccess;
  try {
    access = await deps.checkAccess(request.organizationId);
  } catch (error) {
    if (isDenied(error)) {
      return fail(
        403,
        "asaas_org_setup_forbidden",
        "Só o proprietário da empresa ou a equipe Yatta pode fazer isso.",
      );
    }
    throw error;
  }
  if (!access.allowed) {
    return fail(
      403,
      "asaas_org_setup_forbidden",
      "Só o proprietário da empresa ou a equipe Yatta pode fazer isso.",
    );
  }
  if (access.instanceOpen !== true) {
    return fail(409, "asaas_tenant_closed", "Esta instância está desligada.");
  }
  if (access.asaasEnvironment !== "SANDBOX") {
    return fail(
      409,
      "asaas_production_locked",
      "Por enquanto só o ambiente Sandbox pode ser configurado por aqui.",
    );
  }
  if (!access.asaasKeyConfigured) {
    return fail(409, "asaas_key_missing", "Cadastre a chave de API do Asaas antes.");
  }
  if (request.action === "register_webhook") {
    if (access.asaasConnectionStatus !== "OK") {
      return fail(
        409,
        "asaas_connection_not_tested",
        "Teste a conexão com o Asaas antes de registrar o webhook.",
      );
    }
    if (!request.notificationEmail || !EMAIL.test(request.notificationEmail)) {
      return fail(
        400,
        "asaas_webhook_email_invalid",
        "Informe o e-mail que recebe os avisos do webhook.",
      );
    }
  }

  const credentials = await deps.credentials(request.organizationId);
  if (!credentials || credentials.environment !== "SANDBOX") {
    return fail(409, "asaas_key_missing", "Cadastre a chave de API do Asaas antes.");
  }
  const asaas = deps.asaas(credentials);

  if (request.action === "test") {
    try {
      await asaas.checkConnection();
    } catch (error) {
      if (!(error instanceof AsaasError)) throw error;
      await deps.recordTest(request.organizationId, false, error.code);
      deps.log?.({
        message: "O Asaas recusou o teste de conexão da chave do cliente.",
        code: "asaas_org_connection_failed",
        context: {
          organizationId: request.organizationId,
          providerCode: error.code,
          httpStatus: error.httpStatus,
        },
      });
      return {
        status: 200,
        body: { ok: false, asaasConnectionStatus: "FAILED", errorCode: error.code },
      };
    }
    await deps.recordTest(request.organizationId, true, null);
    return { status: 200, body: { ok: true, asaasConnectionStatus: "OK" } };
  }

  const token = deps.generateToken();
  let webhook: { id: string; created: boolean };
  try {
    webhook = await asaas.upsertWebhook({
      name: "GestorFlow (EVA)",
      url: deps.webhookUrl,
      email: request.notificationEmail!,
      authToken: token,
      events: ASAAS_ORG_WEBHOOK_EVENTS,
    });
  } catch (error) {
    if (!(error instanceof AsaasError)) throw error;
    deps.log?.({
      message: "Não consegui registrar o webhook na conta Asaas do cliente.",
      code: "asaas_org_webhook_failed",
      context: {
        organizationId: request.organizationId,
        providerCode: error.code,
        httpStatus: error.httpStatus,
      },
    });
    return { status: 502, body: { registered: false, errorCode: error.code } };
  }
  try {
    await deps.recordWebhook(request.organizationId, webhook.id, token);
  } catch {
    // O Asaas já recebeu o token novo; sem ele no Vault os eventos são recusados.
    // Chamar de novo gera outro token e sobrescreve os dois lados.
    deps.log?.({
      message: "Webhook registrado no Asaas, mas o token não foi gravado. Repita o registro.",
      code: "asaas_org_webhook_store_failed",
      context: { organizationId: request.organizationId },
    });
    return { status: 500, body: { registered: false, errorCode: "webhook_store_failed" } };
  }
  return { status: 200, body: { registered: true, created: webhook.created } };
}
