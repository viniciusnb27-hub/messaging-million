import type { ImportType } from "./schemas.js";
import type { ValidationResult } from "./validator.js";

/**
 * Local import reports and the database record must never carry personal data
 * in clear text (CPF, phone, e-mail, names, addresses). Everything that leaves
 * memory goes through the helpers below: only counts, row numbers, field names,
 * messages and masked values are kept.
 */

const MASK = "***";

/** Fields whose values are operational codes, enums, amounts or dates (never personal data). */
const SAFE_FIELD_PATTERNS: RegExp[] = [
  /^(status|party_type|identifier_type|sale_mode|frequency|rental_frequency|usage_type)$/,
  /^(property_type|guarantee_type|adjustment_mode|adjustment_reference|fuel|color|make|model|trim)$/,
  /^(state|city|relationship|funeral_covered|telemedicine_covered|furnished|ride_hailing_platform)$/,
  /_responsibility$/,
  /(_cents|_basis_points|_count|_days|_day|_year|_rows)$/,
  /^(sequence|mileage|start_mileage|mileage_limit_per_period|area_square_meters)$/,
  /^(bedrooms|bathrooms|parking_spaces)$/,
  /^(external_id|asset_code|agreement_number|invoice_number|external_contract_number)$/,
  /^(legacy_contract_number|seller_code|referral_code|team_code|source_invoice_number)$/,
  /_external_id$/,
  /(_date|_at)$/,
];

/** Fields that are always personal data, even when they look like a code. */
const PERSONAL_FIELDS = new Set(["birth_date"]);

const EMAIL_PATTERN = /[^\s@;,]+@[^\s@;,]+\.[^\s@;,]+/g;
const DOCUMENT_PATTERN = /\d{3}\.?\d{3}\.?\d{3}-?\d{2}|\d{2}\.?\d{3}\.?\d{3}\/?\d{4}-?\d{2}/g;
const LONG_DIGITS_PATTERN = /\d{10,}/g;

function isSafeField(field: string): boolean {
  if (PERSONAL_FIELDS.has(field)) return false;
  return SAFE_FIELD_PATTERNS.some((pattern) => pattern.test(field));
}

function maskDigits(digits: string): string {
  if (digits.length >= 11) return `${digits.slice(0, 3)}${MASK}${digits.slice(-2)}`;
  if (digits.length > 4) return `${MASK}${digits.slice(-4)}`;
  return MASK;
}

export function maskEmail(value: string): string {
  const [local = "", domain = ""] = value.split("@");
  return `${local.slice(0, 1)}${MASK}@${domain}`;
}

function looksLikeDocumentOrPhone(value: string): boolean {
  const digits = value.replace(/\D/g, "");
  return digits.length >= 10 && digits.length / Math.max(value.replace(/\s/g, "").length, 1) > 0.7;
}

/** Masks a single CSV value according to its column. Unknown columns are masked by default. */
export function maskValue(field: string | undefined, value: unknown): string {
  if (value === undefined || value === null) return "";
  const text = typeof value === "string" ? value : JSON.stringify(value);
  if (text.trim() === "") return "";
  const name = (field ?? "").trim().toLowerCase();

  if (text.includes("@")) return maskEmail(text.trim());
  if (/(cpf|cnpj|identifier|document|phone|telefone|celular|whatsapp)/.test(name)) {
    return maskDigits(text.replace(/\D/g, ""));
  }
  // A code column filled with a CPF/CNPJ/phone is still personal data.
  if (looksLikeDocumentOrPhone(text)) return maskDigits(text.replace(/\D/g, ""));
  if (name && isSafeField(name)) return text.length > 60 ? `${text.slice(0, 60)}…` : text;
  return `${text.slice(0, 1)}${MASK}`;
}

/** Removes CPF, CNPJ, long digit sequences and e-mails from free text (e.g. parser messages). */
export function scrubText(message: string): string {
  return message
    .replace(EMAIL_PATTERN, (match) => maskEmail(match))
    .replace(DOCUMENT_PATTERN, (match) => maskDigits(match.replace(/\D/g, "")))
    .replace(LONG_DIGITS_PATTERN, (match) => maskDigits(match));
}

export interface LocalReportError {
  row: number;
  field?: string;
  message: string;
  maskedValue?: string;
}

export interface LocalImportReport {
  reportVersion: 2;
  generatedAt: string;
  tenantSlug: string;
  importType: ImportType;
  /** SHA-256 of the source file: the only reference to the file that is kept. */
  fileHash: string;
  counts: {
    totalRows: number;
    validRows: number;
    invalidRows: number;
    errors: number;
    duplicateKeys: number;
  };
  errors: LocalReportError[];
  duplicates: Array<{ maskedKey: string; rows: number[] }>;
  privacy: string;
}

export function invalidRowCount<T>(result: ValidationResult<T>): number {
  return new Set(result.errors.filter((error) => error.row > 0).map((error) => error.row)).size;
}

export function buildLocalReport<T>(input: {
  result: ValidationResult<T>;
  tenantSlug: string;
  importType: ImportType;
  now?: Date;
}): LocalImportReport {
  const { result } = input;
  return {
    reportVersion: 2,
    generatedAt: (input.now ?? new Date()).toISOString(),
    tenantSlug: input.tenantSlug,
    importType: input.importType,
    fileHash: result.fileHash,
    counts: {
      totalRows: result.totalRows,
      validRows: result.validRows.length,
      invalidRows: invalidRowCount(result),
      errors: result.errors.length,
      duplicateKeys: result.duplicates.length,
    },
    errors: result.errors.map((error) => {
      const entry: LocalReportError = { row: error.row, message: scrubText(error.message) };
      if (error.field) {
        entry.field = error.field;
        const masked = maskValue(error.field, error.raw[error.field]);
        if (masked) entry.maskedValue = masked;
      }
      return entry;
    }),
    duplicates: result.duplicates.map((duplicate) => ({
      maskedKey: maskValue("external_id", duplicate.key),
      rows: duplicate.rows,
    })),
    privacy:
      "Relatório sem dados pessoais: só contagens, números de linha, campos e valores mascarados.",
  };
}

export interface ImportOperator {
  profileId: string;
  osUser?: string;
}

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/**
 * The operator who runs import:apply must be identified by the profile id (gestor.profiles.id)
 * so that imports.requested_by is always filled.
 */
export function resolveOperator(input: {
  argument?: string;
  environment?: string;
  osUser?: string;
}): ImportOperator {
  const profileId = (input.argument ?? input.environment ?? "").trim();
  if (!profileId) {
    throw new Error(
      "Informe quem está rodando a importação: --operator <id do perfil> ou IMPORT_OPERATOR_PROFILE_ID.",
    );
  }
  if (!UUID_PATTERN.test(profileId)) {
    throw new Error("O id do operador precisa ser o UUID do perfil (gestor.profiles.id).");
  }
  const operator: ImportOperator = { profileId: profileId.toLowerCase() };
  if (input.osUser) operator.osUser = input.osUser;
  return operator;
}

/** Database row for gestor.imports: file hash, counts and who ran it. No rows, no file path. */
export function buildImportRecord<T>(input: {
  result: ValidationResult<T>;
  organizationId: string;
  tenantSlug: string;
  importType: ImportType;
  operator: ImportOperator;
}) {
  const { result } = input;
  return {
    organization_id: input.organizationId,
    import_type: input.importType.toUpperCase().replaceAll("-", "_"),
    file_hash: result.fileHash,
    status: "PROCESSING",
    total_rows: result.totalRows,
    valid_rows: result.validRows.length,
    error_rows: invalidRowCount(result),
    requested_by: input.operator.profileId,
    metadata: {
      tenantSlug: input.tenantSlug,
      importType: input.importType,
      source: "tools/importer",
      operator: input.operator,
      counts: {
        totalRows: result.totalRows,
        validRows: result.validRows.length,
        invalidRows: invalidRowCount(result),
        duplicateKeys: result.duplicates.length,
      },
      privacy: "Linhas não armazenadas: reenvie o arquivo original (mesmo SHA-256) ao aplicar.",
    },
  };
}
