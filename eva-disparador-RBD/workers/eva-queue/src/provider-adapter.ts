import {
  getInstanceStatus,
  ProviderError,
  sendText,
  type SendTextOptions,
  type WhatsAppDevice,
} from "../../../supabase/functions/_shared/whatsappProvider.ts";

export { getInstanceStatus, sendText, ProviderError };
export type { SendTextOptions, WhatsAppDevice };

/**
 * The queue speaks to this narrow adapter, never directly to a concrete
 * WhatsApp implementation.  Runtime still defaults to the current provider,
 * while fake/staging lanes can inject an internal implementation without
 * widening the external-effect boundary.
 */
export type OutboundDispatchProvider = {
  getInstanceStatus: (device: WhatsAppDevice) => ReturnType<typeof getInstanceStatus>;
  sendText: (
    device: WhatsAppDevice,
    number: string,
    text: string,
    options?: SendTextOptions,
  ) => ReturnType<typeof sendText>;
};

export const whatsappDispatchProvider: OutboundDispatchProvider = {
  getInstanceStatus,
  sendText,
};

/** The single worker egress call site, shared by production and fake lanes. */
export function dispatchTextThroughProvider(
  provider: OutboundDispatchProvider,
  device: WhatsAppDevice,
  number: string,
  text: string,
  options?: SendTextOptions,
) {
  return provider.sendText(device, number, text, options);
}

export type WorkerFailureCategory =
  | "validation"
  | "authentication"
  | "disconnected"
  | "rate_limit"
  | "unavailable"
  | "timeout"
  | "licensing"
  | "unknown";

export type WorkerProviderFailure = {
  status: number | null;
  code: string | null;
  category: WorkerFailureCategory;
  outcome: "rejected" | "unknown";
  safeMessage: string;
};

export function normalizeWorkerProviderFailure(error: unknown): WorkerProviderFailure {
  const structured = error as Error & {
    status?: number;
    providerCode?: string | null;
    code?: string | null;
    category?: string;
    outcome?: "rejected" | "unknown";
    safeMessage?: string;
  };
  const status = error instanceof ProviderError ? error.status : (structured.status ?? null);
  const code = structured.providerCode ?? structured.code ?? null;
  const message = error instanceof Error ? error.message : "";
  const normalized = `${code ?? ""} ${message}`.toLowerCase();
  const providerCategory = String(structured.category ?? "unknown");

  let category: WorkerFailureCategory =
    providerCategory === "auth"
      ? "authentication"
      : providerCategory === "validation"
        ? "validation"
        : providerCategory === "licensing"
          ? "licensing"
          : providerCategory === "disconnected"
            ? "disconnected"
            : providerCategory === "rate_limit"
              ? "rate_limit"
              : providerCategory === "timeout"
                ? "timeout"
                : providerCategory === "unavailable"
                  ? "unavailable"
                  : "unknown";

  if (category === "unknown") {
    if (normalized.includes("license")) category = "licensing";
    else if (normalized.includes("disconnect") || normalized.includes("not connected")) {
      category = "disconnected";
    } else if (status === 401 || status === 403) category = "authentication";
    else if (status === 429) category = "rate_limit";
    else if (status === 408 || normalized.includes("timeout") || normalized.includes("abort")) {
      category = "timeout";
    } else if (status !== null && [502, 503, 504].includes(status)) category = "unavailable";
    else if (status !== null && status >= 400 && status < 500) category = "validation";
  }

  const unknownDelivery =
    structured.outcome === "unknown" ||
    category === "timeout" ||
    (status !== null && [502, 503, 504].includes(status));

  const safeMessage =
    structured.safeMessage ??
    (category === "licensing"
      ? "Provider não ativado."
      : category === "disconnected"
        ? "Instância desconectada."
        : category === "authentication"
          ? "Credencial do provider rejeitada."
          : category === "rate_limit"
            ? "Limite temporário do provider."
            : category === "timeout"
              ? "O provider não confirmou o envio a tempo."
              : category === "unavailable"
                ? "Provider temporariamente indisponível."
                : category === "validation"
                  ? "O provider rejeitou os dados da mensagem."
                  : "Falha não classificada no provider.");

  return {
    status,
    code,
    category,
    outcome: unknownDelivery ? "unknown" : "rejected",
    safeMessage,
  };
}
