/**
 * Regras puras da vertical jurídica (sem rede). Os valores conferem com os
 * comandos SQL da migration 20261106151030 (command_legal_generate_installments
 * e command_legal_set_success_base): a tela só mostra a prévia, quem grava é o banco.
 */

export type LegalClientType = "PF" | "PJ";
export type LegalFeeType = "FIXED" | "INSTALLMENTS" | "SUCCESS";
export type LegalMatterStatus = "OPEN" | "ON_HOLD" | "CLOSED";
export type LegalPracticeArea =
  | "CIVEL"
  | "TRABALHISTA"
  | "TRIBUTARIO"
  | "FAMILIA"
  | "EMPRESARIAL"
  | "CRIMINAL"
  | "PREVIDENCIARIO"
  | "CONSUMIDOR"
  | "OUTRO";
export type LegalAdjustmentIndex = "IPCA" | "IGPM" | "INPC" | "SELIC" | "OUTRO";
export type LegalDocumentCategory =
  "CONTRATO_HONORARIOS" | "PROCURACAO" | "DOCUMENTO_PESSOAL" | "PETICAO" | "PROVA" | "OUTRO";

export const PRACTICE_AREA_LABELS: Readonly<Record<LegalPracticeArea, string>> = {
  CIVEL: "Cível",
  TRABALHISTA: "Trabalhista",
  TRIBUTARIO: "Tributário",
  FAMILIA: "Família",
  EMPRESARIAL: "Empresarial",
  CRIMINAL: "Criminal",
  PREVIDENCIARIO: "Previdenciário",
  CONSUMIDOR: "Consumidor",
  OUTRO: "Outro",
};

export const FEE_TYPE_LABELS: Readonly<Record<LegalFeeType, string>> = {
  FIXED: "Fixo",
  INSTALLMENTS: "Parcelado",
  SUCCESS: "Êxito",
};

export const MATTER_STATUS_LABELS: Readonly<Record<LegalMatterStatus, string>> = {
  OPEN: "Em andamento",
  ON_HOLD: "Suspenso",
  CLOSED: "Encerrado",
};

export const DOCUMENT_CATEGORY_LABELS: Readonly<Record<LegalDocumentCategory, string>> = {
  CONTRATO_HONORARIOS: "Contrato de honorários",
  PROCURACAO: "Procuração",
  DOCUMENTO_PESSOAL: "Documento pessoal",
  PETICAO: "Petição",
  PROVA: "Prova",
  OUTRO: "Outro",
};

export const ADJUSTMENT_INDEXES: readonly LegalAdjustmentIndex[] = [
  "IPCA",
  "IGPM",
  "INPC",
  "SELIC",
  "OUTRO",
];

const AGREEMENT_STATUS_LABELS: Readonly<Record<string, string>> = {
  DRAFT: "Sem parcelas",
  ACTIVE: "Ativo",
  COMPLETED: "Concluído",
  CANCELLED: "Cancelado",
};

const PAYMENT_STATUS_LABELS: Readonly<Record<string, string>> = {
  PLANNED: "Prevista",
  OPEN: "Em aberto",
  PARTIALLY_PAID: "Paga em parte",
  PAID: "Paga",
  OVERDUE: "Vencida",
  CANCELLED: "Cancelada",
  RENEGOTIATED: "Renegociada",
  WRITTEN_OFF: "Baixada",
};

export function agreementStatusLabel(status: string): string {
  return AGREEMENT_STATUS_LABELS[status] ?? "Situação desconhecida";
}

export function paymentStatusLabel(status: string | null): string {
  return status ? (PAYMENT_STATUS_LABELS[status] ?? "Situação desconhecida") : "Sem cobrança";
}

export function paymentStatusTone(
  status: string | null,
): "neutral" | "success" | "warning" | "danger" | "info" {
  if (status === "PAID") return "success";
  if (status === "OVERDUE") return "danger";
  if (status === "PARTIALLY_PAID") return "warning";
  if (status === "OPEN") return "info";
  return "neutral";
}

/** Cobrança só sai de parcela com saldo (mesma regra de command_create_universal_charge). */
export function canIssueCharge(status: string | null): boolean {
  return status === "OPEN" || status === "OVERDUE" || status === "PARTIALLY_PAID";
}

export interface InstallmentPreview {
  sequence: number;
  dueDate: string;
  amountCents: bigint;
}

function addMonths(isoDate: string, months: number): string {
  const [year, month, day] = isoDate.split("-").map(Number);
  const target = new Date(Date.UTC(year ?? 0, (month ?? 1) - 1 + months, 1));
  const lastDay = new Date(
    Date.UTC(target.getUTCFullYear(), target.getUTCMonth() + 1, 0),
  ).getUTCDate();
  target.setUTCDate(Math.min(day ?? 1, lastDay));
  return target.toISOString().slice(0, 10);
}

/** Divide o total em parcelas mensais; o centavo que sobra vai na primeira. */
export function previewInstallments(
  totalCents: bigint,
  count: number,
  firstDueDate: string,
): InstallmentPreview[] {
  if (totalCents <= 0n || !Number.isInteger(count) || count < 1 || count > 120) return [];
  if (!/^\d{4}-\d{2}-\d{2}$/.test(firstDueDate)) return [];
  const base = totalCents / BigInt(count);
  if (base <= 0n) return [];
  const remainder = totalCents - base * BigInt(count);
  return Array.from({ length: count }, (_, index) => ({
    sequence: index + 1,
    dueDate: addMonths(firstDueDate, index),
    amountCents: base + (index === 0 ? remainder : 0n),
  }));
}

/** Êxito = base × percentual (pontos-base), arredondado como o round() do Postgres. */
export function successFeeCents(baseCents: bigint, basisPoints: number): bigint {
  if (baseCents <= 0n || !Number.isInteger(basisPoints) || basisPoints <= 0) return 0n;
  return (baseCents * BigInt(basisPoints) + 5000n) / 10000n;
}

/** "20" ou "12,5" (%) → pontos-base (2000, 1250). Inválido → null. */
export function percentToBasisPoints(value: string): number | null {
  const normalized = value.trim().replace("%", "").replace(",", ".");
  if (!/^\d{1,3}(?:\.\d{1,2})?$/.test(normalized)) return null;
  const basisPoints = Math.round(Number(normalized) * 100);
  return basisPoints >= 1 && basisPoints <= 10000 ? basisPoints : null;
}

export function basisPointsToPercent(basisPoints: number | null): string {
  if (basisPoints === null) return "—";
  return `${(basisPoints / 100).toLocaleString("pt-BR", { maximumFractionDigits: 2 })}%`;
}

/** Nome de arquivo seguro para o caminho do Storage (o banco recusa o resto). */
export function safeDocumentFileName(name: string, now = Date.now()): string | null {
  const match = /\.(pdf|jpe?g|png|docx)$/i.exec(name.trim());
  if (!match) return null;
  const extension = (match[1] ?? "").toLowerCase();
  const stem = name
    .trim()
    .slice(0, -match[0].length)
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/[^A-Za-z0-9._-]+/g, "-")
    .replace(/^[^A-Za-z0-9]+/, "")
    .replace(/\.+/g, ".")
    .slice(0, 80);
  return `${now}-${stem || "documento"}.${extension}`;
}

export const ACCEPTED_DOCUMENT_TYPES = [
  "application/pdf",
  "image/jpeg",
  "image/png",
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
] as const;
export const MAX_DOCUMENT_BYTES = 20 * 1024 * 1024;

export function validateDocumentFile(file: { type: string; size: number }): string | null {
  if (!(ACCEPTED_DOCUMENT_TYPES as readonly string[]).includes(file.type)) {
    return "Envie PDF, JPG, PNG ou DOCX.";
  }
  if (file.size <= 0 || file.size > MAX_DOCUMENT_BYTES) return "Cada arquivo pode ter até 20 MB.";
  return null;
}
