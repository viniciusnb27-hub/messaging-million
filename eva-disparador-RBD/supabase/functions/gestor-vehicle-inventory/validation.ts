// Validação pura das entradas da Edge Function vehicle-inventory.
// Sem APIs do Deno, para rodar também nos testes.

export type InventoryAction =
  | "update-price"
  | "reserve"
  | "release"
  | "create-photo-upload"
  | "register-photo";

export const inventoryActions: readonly InventoryAction[] = [
  "update-price",
  "reserve",
  "release",
  "create-photo-upload",
  "register-photo",
];

export const VEHICLE_PHOTOS_BUCKET = "gestor-vehicle-photos";
export const MAX_PHOTO_BYTES = 10 * 1024 * 1024;
export const MAX_RESERVATION_DAYS = 30;

const photoExtensions: Record<string, string> = {
  "image/jpeg": "jpg",
  "image/png": "png",
  "image/webp": "webp",
};

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const datePattern = /^\d{4}-\d{2}-\d{2}$/;

export class ValidationError extends Error {}

export function isInventoryAction(value: unknown): value is InventoryAction {
  return typeof value === "string" && (inventoryActions as readonly string[]).includes(value);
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

export function dateField(body: Record<string, unknown>, field: string, required: boolean): string {
  const value = String(body[field] ?? "").trim();
  if (!value && !required) return "";
  if (!datePattern.test(value)) throw new ValidationError(`${field} inválida.`);
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== value) {
    throw new ValidationError(`${field} inválida.`);
  }
  return value;
}

/** Centavos como string de inteiro. Aceita número inteiro seguro ou string de dígitos. */
export function centsField(
  body: Record<string, unknown>,
  field: string,
  options: { required: boolean; positive: boolean },
): string | null {
  const raw = body[field];
  if (raw === undefined || raw === null || raw === "") {
    if (options.required) throw new ValidationError(`${field} é obrigatório.`);
    return null;
  }
  let text: string;
  if (typeof raw === "number") {
    if (!Number.isSafeInteger(raw)) throw new ValidationError(`${field} inválido.`);
    text = String(raw);
  } else if (typeof raw === "string") {
    text = raw.trim();
  } else {
    throw new ValidationError(`${field} inválido.`);
  }
  if (!/^\d{1,15}$/.test(text)) throw new ValidationError(`${field} inválido.`);
  const value = BigInt(text);
  if (options.positive && value <= 0n) throw new ValidationError(`${field} inválido.`);
  return value.toString();
}

export function addDays(isoDate: string, days: number): string {
  const time = Date.parse(`${isoDate}T00:00:00.000Z`);
  return new Date(time + days * 86_400_000).toISOString().slice(0, 10);
}

/** Hoje em America/Sao_Paulo (yyyy-mm-dd). */
export function todayInSaoPaulo(now: Date = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(now);
  const part = (type: string) => parts.find((item) => item.type === type)?.value ?? "";
  return `${part("year")}-${part("month")}-${part("day")}`;
}

export interface PriceInput {
  assetId: string;
  listedPriceCents: string;
  minimumPriceCents: string | null;
  purchasePriceCents: string | null;
  stockEntryDate: string;
  reason: string;
  /** Campos opcionais presentes no corpo; ausentes mantêm o valor gravado. */
  provided: { minimumPriceCents: boolean; purchasePriceCents: boolean };
}

export function parsePriceInput(body: Record<string, unknown>, today: string): PriceInput {
  const listed = centsField(body, "listedPriceCents", { required: true, positive: true });
  const minimum = centsField(body, "minimumPriceCents", { required: false, positive: true });
  const purchase = centsField(body, "purchasePriceCents", { required: false, positive: false });
  if (listed === null) throw new ValidationError("listedPriceCents é obrigatório.");
  if (minimum !== null && BigInt(minimum) > BigInt(listed)) {
    throw new ValidationError("Preço mínimo não pode passar do anunciado.");
  }
  const entry = dateField(body, "stockEntryDate", false);
  if (entry && entry > today) throw new ValidationError("stockEntryDate inválida.");
  return {
    assetId: uuidField(body, "assetId"),
    listedPriceCents: listed,
    minimumPriceCents: minimum,
    purchasePriceCents: purchase,
    stockEntryDate: entry,
    reason: optionalText(body, "reason", 200),
    provided: {
      minimumPriceCents: Object.prototype.hasOwnProperty.call(body, "minimumPriceCents"),
      purchasePriceCents: Object.prototype.hasOwnProperty.call(body, "purchasePriceCents"),
    },
  };
}

export interface ReserveInput {
  assetId: string;
  counterpartyId: string;
  reservedUntil: string;
  notes: string;
}

export function parseReserveInput(body: Record<string, unknown>, today: string): ReserveInput {
  const reservedUntil = dateField(body, "reservedUntil", true);
  if (reservedUntil < today || reservedUntil > addDays(today, MAX_RESERVATION_DAYS)) {
    throw new ValidationError(
      `reservedUntil inválida: use de hoje até ${MAX_RESERVATION_DAYS} dias.`,
    );
  }
  return {
    assetId: uuidField(body, "assetId"),
    counterpartyId: uuidField(body, "counterpartyId"),
    reservedUntil,
    notes: optionalText(body, "notes", 500),
  };
}

export function photoExtension(mimeType: string): string {
  const extension = photoExtensions[mimeType.toLowerCase()];
  if (!extension) throw new ValidationError("mimeType inválido: use JPG, PNG ou WebP.");
  return extension;
}

export function byteSizeField(body: Record<string, unknown>): number {
  const raw = body.byteSize;
  const value = typeof raw === "number" ? raw : Number(String(raw ?? ""));
  if (!Number.isSafeInteger(value) || value <= 0 || value > MAX_PHOTO_BYTES) {
    throw new ValidationError("byteSize inválido: até 10 MB por foto.");
  }
  return value;
}

/** Nome exibido da foto: sem caminho, sem caracteres de controle, até 200 caracteres. */
export function safeFileName(value: unknown): string {
  const base = String(value ?? "")
    .split(/[\\/]/)
    .pop()
    // Remove de propósito os caracteres de controle do nome do arquivo.
    // eslint-disable-next-line no-control-regex
    ?.replace(/[\u0000-\u001f\u007f]/g, "")
    .trim();
  return (base || "foto").slice(0, 200);
}

/** <organization_id>/<asset_id>/<uuid>.<ext> — mesmo padrão de gestor_private.vehicle_photo_path_owner. */
export function buildPhotoPath(
  organizationId: string,
  assetId: string,
  fileId: string,
  extension: string,
): string {
  if (
    !uuidPattern.test(organizationId) ||
    !uuidPattern.test(assetId) ||
    !uuidPattern.test(fileId)
  ) {
    throw new ValidationError("Caminho de foto inválido.");
  }
  return `${organizationId.toLowerCase()}/${assetId.toLowerCase()}/${fileId.toLowerCase()}.${extension}`;
}

export function photoPathBelongsTo(path: string, organizationId: string, assetId: string): boolean {
  const pattern =
    /^([0-9a-f-]{36})\/([0-9a-f-]{36})\/[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.(jpe?g|png|webp)$/i;
  const match = pattern.exec(path);
  if (!match || path.includes("..")) return false;
  return (
    match[1]?.toLowerCase() === organizationId.toLowerCase() &&
    match[2]?.toLowerCase() === assetId.toLowerCase()
  );
}

export interface RegisterPhotoInput {
  assetId: string;
  objectPath: string;
  fileName: string;
  mimeType: string;
  byteSize: number;
  caption: string;
  isCover: boolean;
}

export function parseRegisterPhotoInput(
  body: Record<string, unknown>,
  organizationId: string,
): RegisterPhotoInput {
  const assetId = uuidField(body, "assetId");
  const objectPath = String(body.objectPath ?? "").trim();
  if (!photoPathBelongsTo(objectPath, organizationId, assetId)) {
    throw new ValidationError("objectPath inválido para este veículo.");
  }
  const mimeType = String(body.mimeType ?? "").toLowerCase();
  photoExtension(mimeType);
  return {
    assetId,
    objectPath,
    fileName: safeFileName(body.fileName),
    mimeType,
    byteSize: byteSizeField(body),
    caption: optionalText(body, "caption", 200),
    isCover: body.isCover === true,
  };
}

/** Status HTTP a partir da mensagem de erro (mesmo critério de asset-operations). */
export function statusForError(error: unknown): number {
  if (error instanceof ValidationError) return 422;
  const message = error instanceof Error ? error.message : "";
  if (message.includes("Sessão")) return 401;
  if (message.includes("permission") || message.includes("permiss") || message.includes("module")) {
    return 403;
  }
  if (message.includes("não encontr")) return 404;
  if (
    message.includes("obrigat") ||
    message.includes("inválid") ||
    message.includes("incompat") ||
    message.includes("não está disponível") ||
    message.includes("não tem reserva") ||
    message.includes("não aceita") ||
    message.includes("aguardando assinatura") ||
    message.includes("idempotency")
  ) {
    return 422;
  }
  return 500;
}
