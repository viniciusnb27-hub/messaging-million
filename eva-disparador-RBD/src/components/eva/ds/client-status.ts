/**
 * Os 8 status do cliente (função `eva_client_status`, única fonte; o filtro, o selo e o
 * mapa da LSX usam esta mesma lista).
 * Sem acento no valor; o rótulo é o que a pessoa lê. A cor vem dos tokens
 * `--eva-status-*` em styles.css, nunca de cor solta.
 */
export const CLIENT_STATUSES = [
  "DEGUSTACAO",
  "CORTESIA",
  "PAGANTE",
  "DEPENDENTE",
  "INADIMPLENTE",
  "SUSPENSO",
  "CANCELADO",
  "OPORTUNIDADE",
] as const;

export type ClientStatus = (typeof CLIENT_STATUSES)[number];

export const CLIENT_STATUS_LABEL: Record<ClientStatus, string> = {
  DEGUSTACAO: "Degustação",
  CORTESIA: "Cortesia",
  PAGANTE: "Pagante",
  DEPENDENTE: "Dependente",
  INADIMPLENTE: "Inadimplente",
  SUSPENSO: "Suspenso",
  CANCELADO: "Cancelado",
  OPORTUNIDADE: "Oportunidade",
};

export const CLIENT_STATUS_CLASS: Record<ClientStatus, string> = {
  DEGUSTACAO: "eva-status-degustacao",
  CORTESIA: "eva-status-cortesia",
  PAGANTE: "eva-status-pagante",
  DEPENDENTE: "eva-status-dependente",
  INADIMPLENTE: "eva-status-inadimplente",
  SUSPENSO: "eva-status-suspenso",
  CANCELADO: "eva-status-cancelado",
  OPORTUNIDADE: "eva-status-oportunidade",
};

/** Tom do StatusBadge (primitives) para cada status do cliente. */
export const CLIENT_STATUS_TONE: Record<
  ClientStatus,
  "neutral" | "info" | "success" | "warning" | "danger"
> = {
  DEGUSTACAO: "info",
  CORTESIA: "info",
  PAGANTE: "success",
  DEPENDENTE: "info",
  INADIMPLENTE: "danger",
  SUSPENSO: "warning",
  CANCELADO: "neutral",
  OPORTUNIDADE: "warning",
};

export function isClientStatus(value: unknown): value is ClientStatus {
  return typeof value === "string" && (CLIENT_STATUSES as readonly string[]).includes(value);
}
