/** Regras puras da tela Conversas (Comercial): rótulos, telefone mascarado e filtros ativos. */
import { FILTER_ALL } from "@/components/eva/ds/filter-options";

export type ConversationTone = "neutral" | "success" | "warning" | "danger" | "info";

export const CONVERSATION_STATUS: Record<string, { label: string; tone: ConversationTone }> = {
  active: { label: "Em andamento", tone: "success" },
  transferred: { label: "Com a equipe", tone: "info" },
  closed: { label: "Encerrada", tone: "neutral" },
  paused: { label: "Pausada", tone: "warning" },
};

export function conversationStatus(status: string) {
  return CONVERSATION_STATUS[status] ?? CONVERSATION_STATUS.active;
}

/** Mostra só o começo e o fim do número: +55 11 •••••-1234. Nunca expõe o número inteiro. */
export function maskPhone(raw: string | null | undefined): string {
  const digits = String(raw ?? "").replace(/\D/g, "");
  if (digits.length < 8) return digits ? "••••" : "—";
  const last4 = digits.slice(-4);
  const hasCountry = digits.length >= 12 && digits.startsWith("55");
  const area = hasCountry ? digits.slice(2, 4) : digits.length >= 10 ? digits.slice(0, 2) : "";
  return `${hasCountry ? "+55 " : ""}${area ? `${area} ` : ""}•••••-${last4}`;
}

/** Quantos filtros estão diferentes do padrão (número no botão "Filtrar"). */
export function activeFilterCount(filters: {
  agent: string;
  chip: string;
  status: string;
  period: string;
}): number {
  const isAll = (v: string) => v === "" || v === FILTER_ALL;
  return (
    [filters.agent, filters.chip, filters.status].filter((v) => !isAll(v)).length +
    (filters.period === "30d" ? 0 : 1)
  );
}
