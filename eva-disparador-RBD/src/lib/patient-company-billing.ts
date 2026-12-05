// Estado do faturado (pós-pago) de uma empresa no portal (/cliente/empresa).
// O plano é pré-pago por regra; o faturado só existe com autorização de um
// C-Level (20261031230000). O servidor decide; aqui só traduzimos o status.

export type PatientCompanyBillingStatus =
  | "NONE"
  | "REQUESTED"
  | "APPROVED"
  | "SCHEDULED"
  | "REJECTED"
  | "REVOKED"
  | "EXPIRED";

export type PatientCompanyBillingAuthorization = {
  status: PatientCompanyBillingStatus;
  maxLives: number | null;
  dueBusinessDay: number | null;
  validFrom: string | null;
  validUntil: string | null;
};

const STATUSES = new Set<PatientCompanyBillingStatus>([
  "NONE",
  "REQUESTED",
  "APPROVED",
  "SCHEDULED",
  "REJECTED",
  "REVOKED",
  "EXPIRED",
]);

const positiveInt = (value: unknown) =>
  typeof value === "number" && Number.isInteger(value) && value > 0 ? value : null;
const isoDate = (value: unknown) =>
  typeof value === "string" && /^\d{4}-\d{2}-\d{2}$/.test(value) ? value : null;

/** Lê o que o BFF mandou; qualquer coisa fora do formato vira null (não consultado). */
export function normalizePatientCompanyBilling(
  value: unknown,
): PatientCompanyBillingAuthorization | null {
  if (!value || typeof value !== "object") return null;
  const item = value as Record<string, unknown>;
  if (typeof item.status !== "string" || !STATUSES.has(item.status as PatientCompanyBillingStatus))
    return null;
  const approved = item.status === "APPROVED";
  return {
    status: item.status as PatientCompanyBillingStatus,
    maxLives: approved ? positiveInt(item.maxLives) : null,
    dueBusinessDay: approved ? positiveInt(item.dueBusinessDay) : null,
    validFrom: approved ? isoDate(item.validFrom) : null,
    validUntil: approved ? isoDate(item.validUntil) : null,
  };
}

const brDate = (iso: string) => iso.split("-").reverse().join("/");

/** Frase curta para o responsável. null = status não consultado. */
export function patientCompanyBillingText(
  billing: PatientCompanyBillingAuthorization | null,
): string {
  if (!billing) return "Forma de cobrança: pré-pago (PIX mensal).";
  switch (billing.status) {
    case "APPROVED": {
      const parts = ["Faturado autorizado"];
      if (billing.maxLives) parts.push(`até ${billing.maxLives} vidas`);
      if (billing.dueBusinessDay) parts.push(`vencimento no ${billing.dueBusinessDay}º dia útil`);
      if (billing.validUntil) parts.push(`válido até ${brDate(billing.validUntil)}`);
      return `${parts.join(", ")}.`;
    }
    case "SCHEDULED":
      return billing.validFrom
        ? `Faturado autorizado a partir de ${brDate(billing.validFrom)}.`
        : "Faturado autorizado, ainda não vigente.";
    case "REQUESTED":
      return "Faturado em análise pela diretoria. Até a decisão, a cobrança é pré-paga.";
    case "REJECTED":
      return "Faturado não autorizado. A cobrança é pré-paga (PIX mensal).";
    case "REVOKED":
    case "EXPIRED":
      return "Autorização de faturado encerrada. Novas vidas e novos contratos faturados dependem de nova autorização.";
    default:
      return "Forma de cobrança: pré-pago (PIX mensal).";
  }
}
