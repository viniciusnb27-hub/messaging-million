import { gestorFunction } from "./edge-functions";
import { env } from "./env";
import { supabase } from "./supabase";

/**
 * Configuração automática do Asaas do parceiro (trem GestorFlow multi-cliente).
 *
 * Lê a view `gestor.app_org_asaas_setup`, que não expõe segredo nem o id do
 * webhook, e chama a Edge Function `gestor-asaas-org-setup` para testar a
 * conexão (Sandbox) e registrar o webhook. A chave fica no cofre do servidor e o
 * token do webhook é gerado lá: nada disso passa por este módulo.
 */

export type AsaasConnectionStatus = "UNTESTED" | "OK" | "FAILED";
export type AsaasOrgSetupAction = "test" | "register_webhook";

export interface AsaasOrgSetupStatus {
  organizationId: string;
  asaasEnvironment: "SANDBOX" | "PRODUCTION";
  asaasKeyConfigured: boolean;
  connectionStatus: AsaasConnectionStatus;
  connectionTestedAt: string | null;
  webhookRegistered: boolean;
  webhookRegisteredAt: string | null;
  webhookConfigured: boolean;
}

export const ASAAS_ORG_SETUP_VIEW = "app_org_asaas_setup";
export const ASAAS_ORG_SETUP_FUNCTION = gestorFunction("asaas-org-setup");

const errorMessages: Record<string, string> = {
  asaas_org_setup_disabled: "A configuração automática do Asaas ainda não foi liberada pela Yatta.",
  asaas_org_setup_forbidden: "Só o proprietário da empresa ou a equipe Yatta pode fazer isso.",
  asaas_production_locked: "Por enquanto só o ambiente Sandbox pode ser configurado por aqui.",
  asaas_key_missing: "Cadastre a chave de API do Asaas antes.",
  asaas_connection_not_tested: "Teste a conexão com o Asaas antes de registrar o webhook.",
  asaas_webhook_email_invalid: "Informe o e-mail que recebe os avisos do webhook.",
  asaas_unauthorized: "O Asaas recusou a chave. Confira se ela é do Sandbox e cole de novo.",
};

export function asaasOrgSetupErrorMessage(code: string | undefined): string {
  return (
    (code && errorMessages[code]) || "Não foi possível falar com o Asaas agora. Tente novamente."
  );
}

function isConnectionStatus(value: unknown): value is AsaasConnectionStatus {
  return value === "UNTESTED" || value === "OK" || value === "FAILED";
}

/** Converte uma linha da view (snake_case) no formato da tela. */
export function mapAsaasOrgSetupRow(
  row: Record<string, unknown> | null | undefined,
  organizationId: string,
): AsaasOrgSetupStatus {
  return {
    organizationId,
    asaasEnvironment: row?.asaas_environment === "PRODUCTION" ? "PRODUCTION" : "SANDBOX",
    asaasKeyConfigured: row?.asaas_key_configured === true,
    connectionStatus: isConnectionStatus(row?.asaas_connection_status)
      ? row.asaas_connection_status
      : "UNTESTED",
    connectionTestedAt:
      typeof row?.asaas_connection_tested_at === "string" ? row.asaas_connection_tested_at : null,
    webhookRegistered: row?.asaas_webhook_registered === true,
    webhookRegisteredAt:
      typeof row?.asaas_webhook_registered_at === "string" ? row.asaas_webhook_registered_at : null,
    webhookConfigured: row?.asaas_webhook_configured === true,
  };
}

const mockStore = new Map<string, AsaasOrgSetupStatus>();

/** Só para testes e para o reset da demonstração. */
export function resetMockAsaasOrgSetup() {
  mockStore.clear();
}

export async function fetchAsaasOrgSetup(organizationId: string): Promise<AsaasOrgSetupStatus> {
  if (env.useMocks) {
    return mockStore.get(organizationId) ?? mapAsaasOrgSetupRow(null, organizationId);
  }
  const { data, error } = await supabase
    .from(ASAAS_ORG_SETUP_VIEW)
    .select(
      "asaas_environment, asaas_key_configured, asaas_connection_status, asaas_connection_tested_at, asaas_webhook_registered, asaas_webhook_registered_at, asaas_webhook_configured",
    )
    .eq("organization_id", organizationId)
    .maybeSingle();
  if (error) throw new Error("Não foi possível carregar a configuração do Asaas.");
  return mapAsaasOrgSetupRow(data, organizationId);
}

export interface RunAsaasOrgSetupInput {
  organizationId: string;
  action: AsaasOrgSetupAction;
  notificationEmail?: string;
}

/** Devolve a mensagem de sucesso para a tela; lança erro já traduzido. */
export async function runAsaasOrgSetup(input: RunAsaasOrgSetupInput): Promise<string> {
  const email = input.notificationEmail?.trim();
  if (
    input.action === "register_webhook" &&
    (!email || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email))
  ) {
    throw new Error(asaasOrgSetupErrorMessage("asaas_webhook_email_invalid"));
  }
  if (env.useMocks) {
    const current =
      mockStore.get(input.organizationId) ?? mapAsaasOrgSetupRow(null, input.organizationId);
    const now = new Date().toISOString();
    mockStore.set(
      input.organizationId,
      input.action === "test"
        ? { ...current, connectionStatus: "OK", connectionTestedAt: now }
        : { ...current, webhookRegistered: true, webhookRegisteredAt: now },
    );
    return input.action === "test"
      ? "Conexão com o Asaas confirmada."
      : "Webhook registrado no Asaas.";
  }

  const response = await supabase.functions.invoke(ASAAS_ORG_SETUP_FUNCTION, {
    body: {
      organizationId: input.organizationId,
      action: input.action,
      ...(email ? { notificationEmail: email } : {}),
    },
  });
  const body = (response.data ?? null) as Record<string, unknown> | null;
  if (response.error || !body) {
    let code: string | undefined;
    const context = (response.error as { context?: unknown } | null)?.context;
    if (context instanceof Response) {
      const payload = (await context.json().catch(() => null)) as {
        error?: { code?: string };
        errorCode?: string;
      } | null;
      code = payload?.error?.code ?? payload?.errorCode;
    }
    throw new Error(asaasOrgSetupErrorMessage(code));
  }
  if (input.action === "test") {
    if (body.ok !== true) {
      throw new Error(
        asaasOrgSetupErrorMessage(typeof body.errorCode === "string" ? body.errorCode : undefined),
      );
    }
    return "Conexão com o Asaas confirmada.";
  }
  if (body.registered !== true) throw new Error(asaasOrgSetupErrorMessage(undefined));
  return "Webhook registrado no Asaas.";
}
