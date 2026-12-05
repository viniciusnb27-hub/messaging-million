// Leitura tolerante do retorno de pedidos.mobipedidos_od_logistics_status (jsonb).
export const LOGISTICA_PROVIDER_LABELS: Record<string, string> = {
  freemobi: "Freemobi",
  foody: "Foody Delivery",
  husky: "Husky",
  machine: "Machine",
  pickngo: "Pick n Go",
  mottu: "Mottu",
};

export type LogisticaProviderStatus = {
  provider: string;
  label: string;
  selected: boolean;
  flagEnabled: boolean;
  hasCredentials: boolean;
  clientIdMasked: string | null;
  lastSuccessAt: string | null;
  lastErrorAt: string | null;
  lastErrorCode: string | null;
  consecutiveFailures: number;
};

export type LogisticaStatus = {
  integrationEnabled: boolean;
  moduleEnabled: boolean;
  selectedProvider: string | null;
  profileEnabled: boolean;
  providers: LogisticaProviderStatus[];
};

const rec = (v: unknown): Record<string, unknown> =>
  v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : {};
const str = (v: unknown): string | null => (typeof v === "string" && v ? v : null);

export function parseLogisticaStatus(input: unknown): LogisticaStatus {
  const root = rec(input);
  const list = Array.isArray(root.providers) ? root.providers : [];
  return {
    integrationEnabled: root.integration_enabled === true,
    moduleEnabled: root.module_enabled === true,
    selectedProvider: str(root.selected_provider),
    profileEnabled: root.profile_enabled === true,
    providers: list.map((raw) => {
      const p = rec(raw);
      const id = str(p.provider) ?? "";
      return {
        provider: id,
        label: LOGISTICA_PROVIDER_LABELS[id] ?? id,
        selected: p.selected === true,
        flagEnabled: p.flag_enabled === true,
        hasCredentials: p.has_credentials === true,
        clientIdMasked: str(p.client_id_masked),
        lastSuccessAt: str(p.last_success_at),
        lastErrorAt: str(p.last_error_at),
        lastErrorCode: str(p.last_error_code),
        consecutiveFailures:
          typeof p.consecutive_failures === "number" ? p.consecutive_failures : 0,
      };
    }),
  };
}

export type ProviderTone = "success" | "warning" | "danger" | "neutral";

/** Resumo do provedor: o que aparece no selo do card. */
export function providerHealth(p: LogisticaProviderStatus): { tone: ProviderTone; label: string } {
  if (!p.flagEnabled) return { tone: "neutral", label: "Desligado" };
  if (!p.hasCredentials) return { tone: "warning", label: "Sem credencial" };
  if (p.consecutiveFailures >= 3) return { tone: "danger", label: "Falhando" };
  if (p.consecutiveFailures > 0) return { tone: "warning", label: "Instável" };
  return { tone: "success", label: p.lastSuccessAt ? "Funcionando" : "Pronto" };
}

const ERROR_LABELS: Record<string, string> = {
  UNAVAILABLE: "Parceiro fora do ar",
  AUTH: "Credencial recusada",
  REJECTED: "Pedido recusado pelo parceiro",
  REJECTED_422: "Pedido recusado pelo parceiro",
  INVALID_REQUEST: "Pedido inválido",
  BAD_RESPONSE: "Resposta inesperada do parceiro",
  NO_CREDENTIALS_OR_BASE_URL: "Credencial ou endereço do parceiro não configurado",
  TIMEOUT: "Parceiro demorou a responder",
  ERROR: "Falha sem detalhe",
};

/** Rótulo em português para o código de erro guardado; nunca mostra o código cru. */
export function errorLabel(code: string | null): string | null {
  if (!code) return null;
  return ERROR_LABELS[code.toUpperCase()] ?? "Falha no parceiro";
}

/** Erro de permissão: 42501 do Postgres ou a recusa do próprio módulo (papel da loja). */
export function isForbiddenError(error: unknown): boolean {
  const e = error as { code?: unknown; message?: unknown } | null;
  return e?.code === "42501" || String(e?.message ?? "").includes("MP-DELIVERY-403");
}
