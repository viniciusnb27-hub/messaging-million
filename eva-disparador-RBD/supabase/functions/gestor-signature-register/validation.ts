// Validação pura da Edge Function signature-register (termo assinado em papel).
// Sem APIs do Deno, para rodar também nos testes.

export type SignatureRegisterAction = "create-upload" | "register";

export const signatureRegisterActions: readonly SignatureRegisterAction[] = [
  "create-upload",
  "register",
];

export const CONTRACT_DOCUMENTS_BUCKET = "gestor-contract-documents";
export const MAX_PDF_BYTES = 10 * 1024 * 1024;
export const MAX_JSON_BYTES = 16_384;
/** Folga para os campos do formulário multipart além do PDF. */
export const MAX_MULTIPART_BYTES = MAX_PDF_BYTES + 64 * 1024;
export const PDF_MIME_TYPE = "application/pdf";
/** Módulos de planos e benefícios (Luto Cruzeiro do Sul). Veículos não usam este registro. */
export const PLAN_MODULES = ["funeral_assistance", "telemedicine"] as const;

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const datePattern = /^\d{4}-\d{2}-\d{2}$/;
const dateTimePattern = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,6})?)?(Z|[+-]\d{2}:\d{2})$/;
const MIN_SIGNED_AT = Date.parse("2000-01-01T00:00:00Z");
const FUTURE_TOLERANCE_MS = 5 * 60 * 1000;

export class ValidationError extends Error {}

export function isSignatureRegisterAction(value: unknown): value is SignatureRegisterAction {
  return (
    typeof value === "string" && (signatureRegisterActions as readonly string[]).includes(value)
  );
}

export function uuidField(body: Record<string, unknown>, field: string): string {
  const value = String(body[field] ?? "").trim();
  if (!uuidPattern.test(value)) throw new ValidationError(`${field} inválido.`);
  return value.toLowerCase();
}

export function optionalText(body: Record<string, unknown>, field: string, max: number): string {
  const raw = body[field];
  if (raw === undefined || raw === null) return "";
  if (typeof raw !== "string") throw new ValidationError(`${field} inválido.`);
  const value = raw.trim();
  if (value.length > max) throw new ValidationError(`${field} muito longo.`);
  return value;
}

/** Nome exibido do arquivo: sem pastas e sem caracteres de controle. */
export function safeFileName(value: unknown): string {
  const raw = typeof value === "string" ? value : "";
  const base = raw.split(/[\\/]/).pop() ?? "";
  // deno-lint-ignore no-control-regex
  const cleaned = base
    // eslint-disable-next-line no-control-regex
    .replace(/[\u0000-\u001f\u007f]/g, "")
    .trim()
    .slice(0, 200);
  return cleaned || "termo-assinado.pdf";
}

export function byteSizeField(body: Record<string, unknown>): number {
  const raw = body.byteSize;
  const value = typeof raw === "string" && /^\d+$/.test(raw.trim()) ? Number(raw) : raw;
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value <= 0) {
    throw new ValidationError("byteSize inválido.");
  }
  if (value > MAX_PDF_BYTES) throw new ValidationError("PDF muito grande (máximo 10 MB).");
  return value;
}

export function pdfMimeField(value: unknown): string {
  const mime = String(value ?? "")
    .trim()
    .toLowerCase();
  if (mime !== PDF_MIME_TYPE) throw new ValidationError("O arquivo precisa ser PDF.");
  return mime;
}

export function buildDocumentPath(
  organizationId: string,
  contractId: string,
  fileId: string,
): string {
  for (const [label, value] of [
    ["organizationId", organizationId],
    ["contractId", contractId],
    ["fileId", fileId],
  ]) {
    if (!uuidPattern.test(value ?? "")) throw new ValidationError(`${label} inválido.`);
  }
  return `${organizationId.toLowerCase()}/${contractId.toLowerCase()}/${fileId.toLowerCase()}.pdf`;
}

/** Mesmo padrão de gestor_private.contract_document_path_owner (migration 202610180040). */
export function documentPathBelongsTo(
  path: string,
  organizationId: string,
  contractId: string,
): boolean {
  const pattern = /^([0-9a-f-]{36})\/([0-9a-f-]{36})\/[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.pdf$/i;
  const match = pattern.exec(path);
  if (!match || path.includes("..")) return false;
  return (
    match[1]?.toLowerCase() === organizationId.toLowerCase() &&
    match[2]?.toLowerCase() === contractId.toLowerCase()
  );
}

/**
 * Data da assinatura em papel. Aceita data (AAAA-MM-DD, lida como meio-dia em
 * São Paulo, para não virar o dia anterior) ou data e hora com fuso. Vazio usa
 * o momento do registro. Não aceita data no futuro.
 */
export function parseSignedAt(value: unknown, now: Date = new Date()): string {
  const raw = typeof value === "string" ? value.trim() : "";
  if (value !== undefined && value !== null && typeof value !== "string") {
    throw new ValidationError("signedAt inválida.");
  }
  if (!raw) return now.toISOString();

  let iso: string;
  if (datePattern.test(raw)) {
    const check = new Date(`${raw}T00:00:00.000Z`);
    if (Number.isNaN(check.getTime()) || check.toISOString().slice(0, 10) !== raw) {
      throw new ValidationError("signedAt inválida.");
    }
    iso = `${raw}T12:00:00-03:00`;
  } else if (dateTimePattern.test(raw)) {
    iso = raw;
  } else {
    throw new ValidationError("signedAt inválida.");
  }

  const time = Date.parse(iso);
  if (Number.isNaN(time) || time < MIN_SIGNED_AT) throw new ValidationError("signedAt inválida.");
  if (time > now.getTime() + FUTURE_TOLERANCE_MS) {
    throw new ValidationError("A data da assinatura não pode estar no futuro.");
  }
  return new Date(time).toISOString();
}

/** Confere a assinatura de arquivo PDF ("%PDF-") no começo do arquivo. */
export function looksLikePdf(bytes: Uint8Array): boolean {
  const limit = Math.min(bytes.length, 1024);
  for (let i = 0; i + 4 < limit; i++) {
    if (
      bytes[i] === 0x25 &&
      bytes[i + 1] === 0x50 &&
      bytes[i + 2] === 0x44 &&
      bytes[i + 3] === 0x46 &&
      bytes[i + 4] === 0x2d
    ) {
      return true;
    }
  }
  return false;
}

export function assertPdfBytes(bytes: Uint8Array): void {
  if (bytes.length === 0) throw new ValidationError("Arquivo vazio.");
  if (bytes.length > MAX_PDF_BYTES) throw new ValidationError("PDF muito grande (máximo 10 MB).");
  if (!looksLikePdf(bytes)) throw new ValidationError("O arquivo precisa ser PDF.");
}

export async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const copy = new Uint8Array(bytes.byteLength);
  copy.set(bytes);
  const digest = await crypto.subtle.digest("SHA-256", copy.buffer);
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

export interface CreateUploadInput {
  contractId: string;
  byteSize: number;
  mimeType: string;
  fileName: string;
}

export function parseCreateUploadInput(body: Record<string, unknown>): CreateUploadInput {
  return {
    contractId: uuidField(body, "contractId"),
    byteSize: byteSizeField(body),
    mimeType: pdfMimeField(body.mimeType),
    fileName: safeFileName(body.fileName),
  };
}

export interface RegisterInput {
  contractId: string;
  objectPath: string;
  fileName: string;
  signedAt: string;
  notes: string;
}

/** Registro de um PDF já enviado ao bucket (JSON com objectPath). */
export function parseRegisterInput(
  body: Record<string, unknown>,
  organizationId: string,
  now: Date = new Date(),
): RegisterInput {
  const contractId = uuidField(body, "contractId");
  const objectPath = String(body.objectPath ?? "").trim();
  if (!documentPathBelongsTo(objectPath, organizationId, contractId)) {
    throw new ValidationError("objectPath inválido para este contrato.");
  }
  return {
    contractId,
    objectPath,
    fileName: safeFileName(body.fileName ?? objectPath),
    signedAt: parseSignedAt(body.signedAt, now),
    notes: optionalText(body, "notes", 500),
  };
}

/** Contrato que pode receber o termo: de plano (com pedido) e aguardando assinatura. */
export function assertContractAwaitingSignature(
  contract: { status?: unknown; order_id?: unknown } | null,
): void {
  if (!contract) throw new Error("Contrato não encontrado.");
  if (!contract.order_id) throw new ValidationError("Contrato de ativos não usa este registro.");
  if (contract.status !== "AWAITING_SIGNATURE") {
    throw new ValidationError("Contrato não está aguardando assinatura.");
  }
}

/** Status HTTP a partir da mensagem de erro (mesmo critério de vehicle-inventory). */
export function statusForError(error: unknown): number {
  if (error instanceof ValidationError) return 422;
  const message = (error instanceof Error ? error.message : "").toLowerCase();
  if (message.includes("sessão")) return 401;
  if (message.includes("permission") || message.includes("permiss") || message.includes("módulo")) {
    return 403;
  }
  if (message.includes("não encontr")) return 404;
  if (
    message.includes("obrigat") ||
    message.includes("inválid") ||
    message.includes("incompat") ||
    message.includes("já tem termo") ||
    message.includes("não está aguardando") ||
    message.includes("diferente") ||
    message.includes("futuro") ||
    message.includes("precisa ser pdf") ||
    message.includes("muito grande") ||
    message.includes("contrato de ativos")
  ) {
    return 422;
  }
  return 500;
}
